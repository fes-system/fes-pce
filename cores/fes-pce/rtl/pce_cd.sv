// SPDX-License-Identifier: GPL-2.0-or-later
// PC Engine CD interface and logical drive. See CD.md for media framing,
// command coverage and timing assumptions. All interfaces share clk.
module pce_cd #(
    parameter bit SUPER_CD = 1
) (
    input  logic clk, reset, ce, usa,
    input  logic sel, we,
    input  logic [9:0] addr,
    input  logic [7:0] wdata,
    output logic [7:0] rdata,
    output logic irq, bram_enable,

    input  logic toc_we,
    input  logic [6:0] toc_track,
    input  logic [20:0] toc_lba,
    input  logic toc_data,
    output logic [20:0] lba,
    output logic request, audio_sector,
    input  logic [7:0] sector_data,
    input  logic sector_valid,
    output logic sector_ready,
    output logic signed [15:0] audio_l, audio_r
);
    typedef enum logic [3:0] {
        FREE, COMMAND, FIND_TRACK, FORMAT_TIME, FILL, WAIT_FRAME,
        DATA_IN, REPLY, STATUS, MESSAGE, PLAY_WAIT, SEEK, SPIN_UP, WAIT_Q, SERVICE
    } phase_t;
    phase_t phase;
    // A D9 service interval holds the sample clock like a seek, but
    // dropping request would rewind the provider's partial sector.
    wire hold_audio = phase == SEEK || phase == SERVICE;

    wire wr = sel && we;
    wire rd = sel && !we;
    wire select_drive = wr && addr == 0;
    wire mask_write = wr && addr == 2;
    logic [7:0] mask, reset_reg, host_byte;
    logic [2:0] select_bits;
    logic meter_channel, meter_pending, meter_side;
    logic [24:0] meter_fraction;
    logic [15:0] meter;
    wire cancel = reset || toc_we || reset_reg[1] || (wr && addr == 4 && wdata[1]);

    // The host supplies ordered binary track numbers, starting with a
    // special track 0 write carrying the exclusive end of the last track.
    logic [21:0] tracks [0:127];
    logic [20:0] leadout;
    logic [6:0] last_track;
    // Keep INDEX 01 addressing independent of the subcode timeline.
    // Optional records follow the track they describe (see CD.md).
    typedef struct packed {
        logic [20:0] first, origin;
        logic [6:0] track, number;
        logic data, emphasis;
    } position_t;
    position_t positions [0:127];
    logic [7:0] position_count;
    logic [6:0] pending_index;
    logic pending_position, pending_pre, last_data;
    logic [20:0] last_start;
    always_ff @(posedge clk) begin
        if (reset) begin
            leadout <= 0;
            last_track <= 0;
            position_count <= 0;
            pending_position <= 0;
            pending_index <= 0;
            pending_pre <= 0;
            last_start <= 0;
            last_data <= 0;
        end else if (toc_we) begin
            pending_position <= 0;
            if (toc_track == 0) begin
                position_count <= 0;
                leadout <= toc_lba;
                last_track <= 0;
            end else if (toc_track == last_track + 1'b1 && toc_track <= 99 &&
                         toc_lba < leadout && position_count < 128) begin
                tracks[toc_track] <= {toc_data, toc_lba};
                last_track <= toc_track;
                last_start <= toc_lba;
                last_data <= toc_data;
                positions[position_count[6:0]] <= {toc_lba, toc_lba, toc_track, 7'd1, toc_data, 1'b0};
                position_count <= position_count + 1'b1;
            end else if (toc_track == 126 && last_track != 0 && toc_lba <= 99) begin
                pending_position <= 1;
                pending_index <= toc_lba[6:0];
                pending_pre <= toc_data;
            end else if (toc_track == 127 && pending_position && toc_lba < leadout &&
                         position_count < 128 && (pending_index == 0 ? toc_lba < last_start :
                         pending_index == 1 ? toc_lba == last_start : toc_lba > last_start)) begin
                positions[position_count[6:0]] <= {toc_lba, last_start, last_track,
                                                    pending_index, last_data, pending_pre};
                position_count <= position_count + 1'b1;
            end
        end
    end

    // BCD is confined to the command and response bytes.
    function automatic logic [7:0] binary(input logic [7:0] packed_bcd);
        binary = packed_bcd[7:4] * 8'd10 + {4'd0, packed_bcd[3:0]};
    endfunction
    function automatic logic [7:0] bcd(input logic [6:0] value);
        bcd = {4'(value / 7'd10), 4'(value % 7'd10)};
    endfunction
    function automatic logic [7:0] bcd_inc(input logic [7:0] value);
        bcd_inc = value + (value[3:0] == 9 ? 8'd7 : 8'd1);
    endfunction
    function automatic logic valid_bcd(input logic [7:0] value);
        valid_bcd = value[7:4] <= 9 && value[3:0] <= 9;
    endfunction

    logic [3:0] cmd_index;
    logic [7:0] opcode, arg1, arg2, arg3, arg4, arg5;
    logic [1:0] position_mode;
    wire [3:0] last_cmd_index = opcode[7:5] == 0 ? 4'd5 :
                                opcode[7:5] == 5 ? 4'd11 : 4'd9;
    wire [20:0] read_start = {arg1[4:0], arg2, arg3};
    wire [8:0] read_count = {arg4 == 0, arg4};
    logic [8:0] sectors_left;
    logic [22:0] frame_delay;
    logic missed_frame;
    logic [19:0] q_delay;
    logic [3:0] cue_distance;
    // Approximate the increasing turn length of the spiral in radial bands.
    wire outer_turn = lba >= 21'd28000;
    wire [3:0] backstep = outer_turn ? 4'd15 : 4'd14;
    logic [7:0] sense_key, sense_code;
    logic failed, ack_held, transfer_done;
    logic [19:0] seek_delay;
    logic [19:0] pause_delay;
    logic pause_complete;
    logic [143:0] reply;
    logic [4:0] reply_count;
    logic [7:0] scsi_data;
    wire data_phase = phase == DATA_IN || phase == REPLY;
    wire request_bit = !mask[7] && (phase == COMMAND || data_phase ||
                                   phase == STATUS || phase == MESSAGE);
    wire accept = mask_write && wdata[7] && request_bit;
    wire advance = mask_write && !wdata[7] && ack_held;
    wire burst_read = rd && addr == 8 && request_bit && data_phase;

    // Data reads fill a whole sector before exposing REQ. Once REQ appears
    // the CPU can execute a block transfer without media wait states.
    logic [7:0] buffer [0:2047];
    logic [10:0] offset;
    logic [7:0] buffered;
    logic [7:0] dma, adpcm_data;
    logic [9:0] dma_tail;
    logic dma_ready, adpcm_half, adpcm_end;
    logic signed [15:0] adpcm;
    wire dma_push = ce && phase == DATA_IN && request_bit && |dma[1:0] &&
                    dma_ready && !cancel && !mask_write && !burst_read &&
                    !select_drive && !(wr && addr == 11);
    wire consume = advance || burst_read || dma_push;
    wire [10:0] next_offset = phase == DATA_IN ? offset + {10'd0, consume} : 11'd0;
    always_ff @(posedge clk) begin
        if (phase == FILL && sector_ready && sector_valid)
            buffer[offset] <= sector_data;
        buffered <= buffer[next_offset];
    end

    pce_adpcm decoder (
        .clk, .reset, .ce, .sel(sel && addr[9:4] == 0), .we, .addr(addr[3:0]),
        .wdata, .rdata(adpcm_data), .dma_push, .dma_data(buffered), .dma_ready,
        .half_irq(adpcm_half), .end_irq(adpcm_end), .audio(adpcm)
    );

    wire [7:0] track_number = arg2 == 0 ? 8'd1 : binary(arg2);
    logic [21:0] entry;
    always_ff @(posedge clk)
        entry <= tracks[track_number[6:0]];
    wire track_valid = valid_bcd(arg2) && track_number <= {1'b0, last_track};
    wire [20:0] msf_frame = 21'(binary(arg2)) * 21'd4500 +
                            21'(binary(arg3)) * 21'd75 + 21'(binary(arg4));
    logic [20:0] target;
    logic target_valid;
    always_comb begin
        case (position_mode)
            2'b00: begin
                target = {arg3[4:0], arg4, arg5};
                target_valid = arg3[7:5] == 0;
            end
            2'b01: begin
                target = msf_frame - 21'd150;
                target_valid = valid_bcd(arg2) && valid_bcd(arg3) && valid_bcd(arg4) &&
                               arg3 < 8'h60 && arg4 < 8'h75 && msf_frame >= 150;
            end
            2'b10: begin
                target = arg2 == 8'haa ? leadout : entry[20:0];
                target_valid = track_valid || arg2 == 8'haa;
            end
            default: begin
                target = 0;
                target_valid = 0;
            end
        endcase
    end
    logic [20:0] snapshot, remaining;
    logic [7:0] minutes, seconds, q_state;
    logic relative_time, directory_data;
    wire [23:0] msf = {minutes, seconds, bcd(remaining[6:0])};

    // Check the type of the current track before asking the host for
    // bytes. A scan runs in parallel with the bus, including while a
    // sub-Q reply is in flight. Two clocks per track still leave over
    // half a stereo sample interval for a 99-track disc.
    logic [6:0] scan_track, candidate_track;
    logic data_track;
    logic [21:0] candidate;
    always_ff @(posedge clk) begin
        candidate <= tracks[scan_track];
        candidate_track <= scan_track;
    end

    // CD-DA and Mode 1 reads share the disc position. A stereo frame
    // stages four little-endian bytes and waits for its 44.1 kHz deadline.
    logic playing, paused, end_mark;
    logic [20:0] play_start, play_end;
    logic [1:0] play_mode, byte_index;
    logic [9:0] sample_index;
    logic [24:0] fraction;
    logic [31:0] stereo;
    logic sample_ready;
    logic signed [15:0] pcm_l, pcm_r;
    localparam logic [24:0] MASTER = 25'd21477270;
    wire pcm_tick = ce && !hold_audio && fraction >= MASTER - 25'd44100;
    wire wait_audio = phase == PLAY_WAIT;
    logic [22:0] turn_left;
    logic returning;
    wire audio_finished = playing && !returning && pcm_tick && scan_track == 0 &&
                          (sample_ready || data_track) && sample_index == 587 &&
                          lba + 1'b1 >= play_end && play_mode != 1;
    assign request = !cancel && scan_track == 0 &&
                     ((phase == FILL && data_track) ||
                      (playing && !returning && phase != SEEK && !data_track && !(sample_ready && sample_index == 587)));
    assign audio_sector = playing && request;
    assign sector_ready = request && (!playing || !sample_ready);

    // The subcode clock is independent of audio output and the command
    // bus. Reconstruct position Q for the index-1 TOC supplied by the host.
    // The serial CRC covers the 80 payload bits, MSB first, excluding sync.
    logic [24:0] sub_fraction;
    logic [6:0] sub_index;
    logic [7:0] sub_byte;
    logic sub_pending;
    logic [79:0] q_bits;
    logic [15:0] q_crc;
    position_t best_position, item;
    logic [7:0] cursor;
    logic [20:0] search_lba;
    logic position_valid;
    wire [20:0] query_lba = phase == FIND_TRACK ? snapshot : lba;
    wire position_ready = position_valid && query_lba == search_lba;
    wire [7:0] control_q = {1'b0, best_position.data, 1'b0, best_position.emphasis, 4'h1};
    wire [23:0] identity_q = {control_q, bcd(best_position.track), bcd(best_position.number)};
    wire [20:0] elapsed_q = search_lba >= best_position.origin ?
                            search_lba - best_position.origin : best_position.origin - search_lba;
    // Keep an independent committed frame for the serial bus. A $DD
    // snapshot can briefly move the lookup away from the playing LBA.
    logic [23:0] live_identity, serial_identity;
    logic [20:0] live_absolute, live_relative;
    always_ff @(posedge clk) begin
        if (cancel) begin
            live_identity <= 24'h010001;
            live_absolute <= 150;
            live_relative <= 0;
        end else if (position_ready && search_lba == lba) begin
            live_identity <= identity_q;
            live_absolute <= search_lba + 21'd150;
            live_relative <= elapsed_q;
        end
    end
    logic [20:0] relative_frames, absolute_frames;
    logic [7:0] relative_min, relative_sec, absolute_min, absolute_sec;
    wire sub_tick = ce && sub_fraction >= 25'd21477270 - 25'd7350;
    wire [23:0] relative_msf = {relative_min, relative_sec, bcd(relative_frames[6:0])};
    wire [23:0] absolute_msf = {absolute_min, absolute_sec, bcd(absolute_frames[6:0])};
    // A pregap can be supplied after its track start. Choose the most
    // recent applicable transition, with later writes breaking ties.
    // Use a registered RAM port and commit the complete result atomically.
    always_ff @(posedge clk) begin
        item <= positions[cursor[6:0]];
        if (cancel || query_lba != search_lba) begin
            position_valid <= 0;
            search_lba <= query_lba;
            cursor <= 0;
            best_position <= 0;
        end else if (!position_valid) begin
            if (cursor != 0 && cursor <= position_count &&
                item.first <= search_lba && item.first >= best_position.first)
                best_position <= item;
            if (cursor <= position_count)
                cursor <= cursor + 1'b1;
            else position_valid <= 1;
        end
    end

    // Convert by repeated subtraction between frames. Even a full-length
    // disc takes fewer clocks than one subcode byte.
    always_ff @(posedge clk) begin
        if (reset || (sub_tick && sub_index == 97)) begin
            serial_identity <= reset ? 24'h010001 : live_identity;
            absolute_frames <= reset ? 21'd150 : live_absolute;
            relative_frames <= reset ? 21'd0 : live_relative;
            absolute_min <= 0;
            absolute_sec <= 0;
            relative_min <= 0;
            relative_sec <= 0;
        end else if (ce) begin
            if (absolute_frames >= 4500) begin
                absolute_frames <= absolute_frames - 21'd4500;
                absolute_min <= bcd_inc(absolute_min);
            end else if (absolute_frames >= 75) begin
                absolute_frames <= absolute_frames - 21'd75;
                absolute_sec <= bcd_inc(absolute_sec);
            end
            if (relative_frames >= 4500) begin
                relative_frames <= relative_frames - 21'd4500;
                relative_min <= bcd_inc(relative_min);
            end else if (relative_frames >= 75) begin
                relative_frames <= relative_frames - 21'd75;
                relative_sec <= bcd_inc(relative_sec);
            end
        end
    end

    always_ff @(posedge clk) begin
        if (reset) begin
            sub_fraction <= 0;
            sub_index <= 0;
            sub_pending <= 0;
            sub_byte <= 0;
            q_crc <= 0;
            q_bits <= 0;
        end else begin
            if (ce)
                sub_fraction <= sub_fraction + 25'd7350 - (sub_tick ? 25'd21477270 : 25'd0);
            if (rd && addr == 7) sub_pending <= 0;
            if (sub_tick) begin
                sub_pending <= 1;
                sub_index <= sub_index == 97 ? 0 : sub_index + 1'b1;
                if (sub_index == 0) begin
                    sub_byte <= 8'h1f;
                    q_bits <= {serial_identity, relative_msf, 8'h00, absolute_msf};
                    q_crc <= 0;
                end else if (sub_index == 1)
                    sub_byte <= 8'hfd;
                else if (sub_index < 82) begin
                    sub_byte <= {1'b0,q_bits[79],6'd0};
                    q_bits <= {q_bits[78:0],1'b0};
                    q_crc <= {q_crc[14:0],1'b0} ^
                             (q_bits[79] ^ q_crc[15] ? 16'h1021 : 16'h0000);
                end else begin
                    sub_byte <= {1'b0,!q_crc[15],6'd0};
                    q_crc <= {q_crc[14:0],1'b0};
                end
            end
        end
    end

    logic interrupted_reply;
    wire status_phase = phase == STATUS || phase == MESSAGE;
    wire [7:0] irq_status = {1'b0, data_phase, transfer_done || (end_mark && phase == FREE) || status_phase,
                             sub_pending,
                             adpcm_end, adpcm_half, meter_channel, 1'b1};
    assign irq = |(irq_status & mask & 8'h7c);
    always_comb begin
        case (phase)
            DATA_IN: scsi_data = buffered;
            REPLY: scsi_data = reply[143:136];
            STATUS: scsi_data = interrupted_reply ? reply[143:136] : failed ? 8'h02 : 8'h00;
            MESSAGE: scsi_data = 0;
            default: scsi_data = host_byte;
        endcase
        case (addr)
            10'h000: rdata = {phase != FREE, request_bit, phase == MESSAGE,
                              phase == COMMAND || phase == STATUS || phase == MESSAGE,
                              phase != FREE && phase != COMMAND && phase != PLAY_WAIT &&
                              !hold_audio && phase != SPIN_UP, select_bits};
            10'h001, 10'h008: rdata = scsi_data;
            10'h002: rdata = mask;
            10'h003: rdata = irq_status;
            10'h004: rdata = reset_reg;
            10'h005: rdata = meter[7:0];
            10'h006: rdata = meter[15:8];
            10'h007: rdata = sub_byte;
            10'h00a, 10'h00c, 10'h00d: rdata = adpcm_data;
            10'h00b: rdata = dma;
            10'h0c1: rdata = SUPER_CD ? 8'haa : 8'hff;
            10'h0c2: rdata = SUPER_CD ? 8'h55 : 8'hff;
            10'h0c3: rdata = SUPER_CD ? 8'h00 : 8'hff;
            10'h0c5: rdata = SUPER_CD ? (usa ? 8'haa : 8'h55) : 8'hff;
            10'h0c6: rdata = SUPER_CD ? (usa ? 8'h55 : 8'haa) : 8'hff;
            10'h0c7: rdata = SUPER_CD ? 8'h03 : 8'hff;
            default: rdata = 8'hff;
        endcase
    end
    always_ff @(posedge clk) begin
        if (reset) begin
            host_byte <= 0;
            mask <= 0;
            bram_enable <= 0;
            select_bits <= 0;
            meter_channel <= 0;
            meter_pending <= 0;
            meter_side <= 0;
            meter_fraction <= 0;
            meter <= 0;
            reset_reg <= 0;
        end else begin
            if (wr) begin
                case (addr)
                    10'h000: select_bits <= wdata[2:0];
                    10'h001: host_byte <= wdata;
                    10'h002: mask <= wdata;
                    10'h004: reset_reg <= wdata;
                    10'h005: meter_pending <= 1;
                    10'h007: begin
                        if (wdata[7]) bram_enable <= 1;
                    end
                    default: ;
                endcase
            end
            if (rd && addr == 3) bram_enable <= 0;
            // Each edge of the free-running 88.2 kHz meter clock selects
            // the other channel. Hold the selected pair across CPU reads.
            if (ce) begin
                if (meter_fraction >= MASTER - 25'd176400) begin
                    meter_fraction <= meter_fraction + 25'd176400 - MASTER;
                    meter_side <= !meter_side;
                    if (meter_pending) begin
                        meter_pending <= wr && addr == 5;
                        meter_channel <= meter_side;
                        meter <= meter_side ? pcm_l : pcm_r;
                    end
                end else meter_fraction <= meter_fraction + 25'd176400;
            end
        end
    end

    // A check condition retains the reason until REQUEST SENSE.
    task automatic check_condition(input logic [7:0] key, input logic [7:0] code);
        begin
            phase <= STATUS;
            failed <= 1;
            dma[1:0] <= 0;
            sense_key <= key;
            sense_code <= code;
        end
    endtask
    task automatic rewind_audio;
        begin
            returning <= 0;
            turn_left <= 0;
            sample_index <= 0;
            byte_index <= 0;
            sample_ready <= 0;
            fraction <= 0;
            pcm_l <= 0;
            pcm_r <= 0;
        end
    endtask
    task automatic format_msf(input logic [20:0] frames);
        begin
            remaining <= frames;
            minutes <= 0;
            seconds <= 0;
            phase <= FORMAT_TIME;
        end
    endtask

    always_ff @(posedge clk) begin
        if (cancel) begin
            phase <= FREE;
            ack_held <= 0;
            cmd_index <= 0;
            opcode <= 0;
            arg1 <= 0;
            arg2 <= 0;
            arg3 <= 0;
            arg4 <= 0;
            arg5 <= 0;
            position_mode <= 0;
            sense_key <= 0;
            sense_code <= 0;
            failed <= 0;
            transfer_done <= 0;
            reply <= 0;
            reply_count <= 0;
            offset <= 0;
            sectors_left <= 0;
            frame_delay <= 0;
            seek_delay <= 0;
            pause_delay <= 0;
            pause_complete <= 0;
            dma <= 0;
            dma_tail <= 0;
            snapshot <= 0;
            interrupted_reply <= 0;
            missed_frame <= 0;
            q_delay <= 0;
            cue_distance <= 0;
            remaining <= 0;
            minutes <= 0;
            seconds <= 0;
            relative_time <= 0;
            directory_data <= 0;
            q_state <= 0;
            lba <= 0;
            playing <= 0;
            paused <= 0;
            scan_track <= 0;
            data_track <= 0;
            play_start <= 0;
            play_end <= 0;
            play_mode <= 0;
            end_mark <= 0;
            stereo <= 0;
            rewind_audio();
        end else begin
            if (scan_track != 0 && candidate_track == scan_track) begin
                if (candidate[20:0] <= lba || scan_track == 1) begin
                    scan_track <= 0;
                    data_track <= candidate[21];
                end else scan_track <= scan_track - 1'b1;
            end

            // Hold the final sample through its full playback interval.
            if (ce && !hold_audio && (playing || pcm_l != 0 || pcm_r != 0))
                fraction <= fraction + 25'd44100 - (pcm_tick ? MASTER : 25'd0);
            // The spindle keeps rotating across passes. Let the pickup
            // settle for at least one revolution before replaying.
            if (ce && playing && !hold_audio) begin
                if (turn_left == 0) begin
                    turn_left <= outer_turn ? 23'd3221590 : 23'd3114203;
                    returning <= 0;
                end else turn_left <= turn_left - 1'b1;
            end
            if (playing && !returning && phase != SEEK) begin
                if (sector_ready && sector_valid) begin
                    stereo[8*byte_index +: 8] <= sector_data;
                    byte_index <= byte_index + 1'b1;
                    if (byte_index == 3) sample_ready <= 1;
                end
                if (pcm_tick && scan_track == 0 && (sample_ready || data_track)) begin
                    pcm_l <= data_track ? 16'd0 : stereo[15:0];
                    pcm_r <= data_track ? 16'd0 : stereo[31:16];
                    sample_ready <= 0;
                    if (sample_index == 587) begin
                        sample_index <= 0;
                        scan_track <= last_track;
                        if (lba + 1'b1 < play_end)
                            lba <= lba + 1'b1;
                        else if (play_mode == 1) begin
                            lba <= play_start;
                            returning <= 1;
                            turn_left <= turn_left + (outer_turn ? 23'd3221590 : 23'd3114203);
                            if (wait_audio) begin
                                reply <= 0;
                                reply_count <= 1;
                                phase <= REPLY;
                            end
                        end
                        else begin
                            playing <= 0;
                            end_mark <= play_mode == 2;
                        end
                    end else sample_index <= sample_index + 1'b1;
                end
            end else if (pcm_tick) begin
                pcm_l <= 0;
                pcm_r <= 0;
            end

            if (ce && seek_delay != 0) seek_delay <= seek_delay - 1'b1;
            if (ce && pause_delay != 0) begin
                pause_delay <= pause_delay - 1'b1;
                if (pause_delay == 1) pause_complete <= 1;
            end
            // A sector that still needs more than the trailing pair of
            // bytes at 12 ms misses the pickup. Retry two turns later.
            if (ce && frame_delay != 0) begin
                if (phase == DATA_IN && sectors_left > 1 && !missed_frame &&
                    frame_delay == 28636 && offset < 2046) begin
                    missed_frame <= 1;
                    frame_delay <= outer_turn ? 23'd6614990 : 23'd5750000;
                end else frame_delay <= frame_delay - 1'b1;
            end
            if (ce && q_delay != 0) q_delay <= q_delay - 1'b1;
            // Bit zero covers one sector. Allow the last byte to settle
            // before releasing it. Bit one stays set until software stops it.
            if (ce && dma_tail != 0) begin
                dma_tail <= dma_tail - 1'b1;
                if (dma_tail == 1) dma[0] <= 0;
            end
            if (wr && addr == 11) begin
                dma <= wdata;
                // Single-sector DMA only arms while the drive offers
                // bytes. Between sectors the idle timeout clears bit 0.
                dma_tail <= wdata[0] && phase != DATA_IN ? 10'd528 : 10'd0;
            end
            if (select_drive) begin
                transfer_done <= 0;
                end_mark <= 0;
                dma <= 0;
            end
            if (accept) ack_held <= 1;
            if (advance) ack_held <= 0;
            case (phase)
                // Selection takes ownership of the bus, not the audio
                // transport. Position requests can preempt an outstanding
                // play command without canceling the pending completion.
                FREE, PLAY_WAIT, SEEK, SERVICE: if (select_drive) begin
                    phase <= COMMAND;
                    failed <= 0;
                    cmd_index <= 0;
                end else if ((audio_finished && play_mode == 2) || end_mark) begin
                    phase <= STATUS;
                end else if (hold_audio && seek_delay == 0) begin
                    phase <= STATUS;
                end
                COMMAND: begin
                    // Sample the initiator's byte on ACK assertion. Drop
                    // REQ until ACK release, then advance exactly once.
                    if (accept) begin
                        case (cmd_index)
                            0: opcode <= host_byte;
                            1: arg1 <= host_byte;
                            2: arg2 <= host_byte;
                            3: arg3 <= host_byte;
                            4: arg4 <= host_byte;
                            5: arg5 <= host_byte;
                            9: position_mode <= host_byte[7:6];
                            default: ;
                        endcase
                    end
                    if (advance && cmd_index != last_cmd_index)
                        cmd_index <= cmd_index + 1'b1;
                    if (advance && cmd_index == last_cmd_index) begin
                        phase <= STATUS;
                        if (opcode == 8'h03) begin // REQUEST SENSE
                            // The console drive has a ten-byte sense block.
                            // The additional code occupies its last byte.
                            reply <= {8'h70, 8'h00, sense_key, 32'd0, 8'd2,
                                      8'h00, sense_code, 64'd0};
                            reply_count <= arg4 > 10 ? 5'd10 : arg4[4:0];
                            if (arg4 != 0) phase <= REPLY;
                            sense_key <= 0;
                            sense_code <= 0;
                        end else if (last_track == 0) begin
                            check_condition(8'h02, 8'h0b); // no medium
                        end else case (opcode)
                            8'h00: ; // TEST UNIT READY
                            8'h08: begin // READ(6)
                                if ({1'b0, read_start} + 22'(read_count) > {1'b0, leadout})
                                    check_condition(8'h05, 8'h21);
                                else begin
                                    rewind_audio();
                                    playing <= 0;
                                    paused <= 0;
                                    pause_complete <= 0;
                                    pause_delay <= 0;
                                    lba <= read_start;
                                    scan_track <= last_track;
                                    sectors_left <= read_count;
                                    offset <= 0;
                                    frame_delay <= 0;
                                    seek_delay <= 20'd111000;
                                    phase <= SPIN_UP;
                                end
                            end
                            8'hd8: begin // audio start
                                if (!target_valid || target >= leadout)
                                    check_condition(8'h05, 8'h24);
                                else begin
                                    rewind_audio();
                                    pause_complete <= 0;
                                    pause_delay <= 0;
                                    play_start <= target;
                                    play_end <= leadout;
                                    lba <= target;
                                    scan_track <= last_track;
                                    play_mode <= arg1[1] ? 2'd2 : 2'd3;
                                    playing <= |arg1[1:0];
                                    phase <= SEEK;
                                    // A cue settles before the requested frame. A
                                    // new selection can interrupt the seek.
                                    seek_delay <= |arg1[1:0] ? 20'd111000 : 20'd429545;
                                    cue_distance <= 4'd6;
                                    q_delay <= 0;
                                    paused <= !(|arg1[1:0]);
                                end
                            end
                            8'hd9: begin // audio end
                                if (arg1[1:0] == 0) begin
                                    rewind_audio();
                                    playing <= 0;
                                    paused <= 0;
                                end else if (!playing && !paused)
                                    check_condition(8'h05, 8'h2c);
                                else if (!target_valid || target > leadout || target < lba)
                                    check_condition(8'h05, 8'h24);
                                else begin
                                    // D9 names the last audible sector, while
                                    // the table supplies an exclusive lead-out.
                                    play_end <= target >= leadout ? leadout : target + 1'b1;
                                    if (arg1[1:0] == 2 || arg1[1:0] == 1)
                                        phase <= PLAY_WAIT;
                                    else begin
                                        // Immediate mode still needs a controller service interval.
                                        seek_delay <= 20'd4295;
                                        phase <= SERVICE;
                                    end
                                    q_delay <= 0;
                                    play_mode <= arg1[1:0];
                                    paused <= 0;
                                    playing <= 1;
                                end
                            end
                            8'hda: begin // halt; resuming requires a fresh D8
                                if (!playing)
                                    check_condition(8'h05, 8'h2c);
                                else begin
                                    rewind_audio();
                                    paused <= 0;
                                    playing <= 0;
                                    pause_delay <= 20'd536932;
                                    pause_complete <= 0;
                                end
                            end
                            8'hdd: begin // READ SUBCHANNEL Q
                                snapshot <= lba;
                                q_state <= paused && seek_delay != 0 ? 8'd3 :
                                           playing ? 8'd0 : paused ? 8'd2 :
                                           pause_complete ? 8'd1 : 8'd3;
                                // Playing subchannel reports are refreshed at
                                // the sector cadence, independently of SCSI ACK.
                                if (paused || (playing && q_delay != 0))
                                    phase <= WAIT_Q;
                                else begin
                                    phase <= FIND_TRACK;
                                    if (playing) q_delay <= 20'd286363;
                                end
                            end
                            8'hde: case (arg1) // GET DIRECTORY
                                0: begin
                                    reply <= {8'h01, bcd(last_track), 128'd0};
                                    reply_count <= 4;
                                    phase <= REPLY;
                                end
                                1: begin
                                    directory_data <= 0;
                                    format_msf(leadout + 21'd150);
                                    reply_count <= 4;
                                end
                                2: begin
                                    if (!track_valid || arg2 == 0)
                                        check_condition(8'h05, 8'h21);
                                    else begin
                                        format_msf(entry[20:0] + 21'd150);
                                        directory_data <= entry[21];
                                        reply_count <= 4;
                                    end
                                end
                                default: check_condition(8'h05, 8'h24);
                            endcase
                            default: check_condition(8'h05, 8'h20);
                        endcase
                    end
                end
                // While cued the pickup scans up to five frames before
                // the target and jumps back one revolution. Consecutive
                // subchannel requests wait for a fresh Q frame.
                WAIT_Q: if (q_delay == 0 || (!paused && !playing)) begin
                    if (paused) begin
                        snapshot <= lba >= {17'd0, cue_distance} ?
                                    lba - {17'd0, cue_distance} : 21'd0;
                        cue_distance <= cue_distance == 5 ? backstep : cue_distance - 1'b1;
                        q_delay <= cue_distance == 5 ? 20'd536932 : 20'd286363;
                    end else begin
                        snapshot <= lba;
                        q_delay <= 20'd286363;
                        if (!playing) q_state <= 3;
                    end
                    phase <= FIND_TRACK;
                end
                FIND_TRACK: if (position_ready) begin
                    reply <= {q_state, identity_q, 112'd0};
                    relative_time <= 1;
                    format_msf(elapsed_q);
                end
                FORMAT_TIME: begin
                    // Share a sequential converter between TOC and sub-Q.
                    if (remaining >= 4500) begin
                        remaining <= remaining - 21'd4500;
                        minutes <= bcd_inc(minutes);
                    end else if (remaining >= 75) begin
                        remaining <= remaining - 21'd75;
                        seconds <= bcd_inc(seconds);
                    end else if (opcode == 8'hdd && relative_time) begin
                        reply[111:88] <= msf;
                        relative_time <= 0;
                        format_msf(snapshot + 21'd150);
                    end else begin
                        if (opcode == 8'hdd) begin
                            reply[87:64] <= msf;
                            reply_count <= 10;
                        end else reply <= {msf, directory_data ? 8'd4 : 8'd0, 112'd0};
                        phase <= REPLY;
                    end
                end
                SPIN_UP: if (seek_delay == 0) phase <= FILL;
                FILL: begin
                    if (scan_track == 0 && !data_track)
                        check_condition(8'h05, 8'h64); // illegal mode for track
                    else if (sector_ready && sector_valid) begin
                        offset <= offset + 1'b1;
                        if (&offset) phase <= WAIT_FRAME;
                    end
                end
                WAIT_FRAME: if (frame_delay == 0) begin
                    phase <= DATA_IN;
                    frame_delay <= 23'd286363;
                    missed_frame <= 0;
                end
                DATA_IN: if (consume) begin
                    offset <= next_offset;
                    if (&offset) begin
                        if (dma_push && dma[0]) dma_tail <= 10'd528;
                        sectors_left <= sectors_left - 1'b1;
                        if (sectors_left == 1) begin
                            phase <= STATUS;
                            transfer_done <= 1;
                        end else begin
                            lba <= lba + 1'b1;
                            scan_track <= last_track;
                            phase <= FILL;
                        end
                    end
                end
                REPLY: if (playing && play_mode == 1 && opcode == 8'hd9) begin
                    // A repeat request can be preempted before the byte
                    // is taken. Complete the next pass without looping.
                    if (select_drive) begin
                        phase <= COMMAND;
                        cmd_index <= 0;
                        failed <= 0;
                        play_mode <= 3;
                    end else if (consume) phase <= PLAY_WAIT;
                end else if (consume) begin
                    reply <= {reply[135:0], 8'h00};
                    reply_count <= reply_count - 1'b1;
                    if (reply_count == 1) begin
                        phase <= STATUS;
                        transfer_done <= 1;
                    end
                end
                STATUS: if (advance) begin
                    interrupted_reply <= 0;
                    end_mark <= 0;
                    if (!interrupted_reply) phase <= MESSAGE;
                end
                MESSAGE: if (advance) begin
                    phase <= FREE;
                    transfer_done <= 0;
                end
                default: phase <= FREE;
            endcase
            // Mode 2 can complete while the Q response is being built.
            // Retain a bus byte only when REQ has actually exposed it.
            if (opcode == 8'hdd && audio_finished && play_mode == 2 &&
                (phase == WAIT_Q || phase == FIND_TRACK ||
                 phase == FORMAT_TIME || phase == REPLY)) begin
                interrupted_reply <= phase == REPLY && !consume;
                phase <= STATUS;
            end
        end
    end

    // A single linear fader can attenuate either source. Use a nine-bit
    // gain so unity is exact and the accumulator reaches digital silence.
    logic [3:1] fade;
    logic [8:0] gain;
    logic [19:0] divider;
    always_ff @(posedge clk) begin
        if (reset || (wr && addr == 15 && !wdata[3])) begin
            fade <= 0;
            gain <= 9'd256;
            divider <= 0;
        end else if (wr && addr == 15)
            fade <= wdata[3:1];
        else if (ce && fade[3] && gain != 0) begin
            if (divider >= (fade[2] ? 20'd167790 : 20'd671164)) begin
                gain <= gain - 1'b1;
                divider <= 0;
            end else divider <= divider + 1'b1;
        end
    end
    function automatic logic signed [15:0] mix(
        input logic signed [15:0] pcm,
        input logic signed [15:0] voice
    );
        logic signed [25:0] scaled;
        logic signed [17:0] sum;
        begin
            scaled = (fade[1] ? 26'(voice) : 26'(pcm)) * $signed({1'b0, gain});
            sum = 18'(scaled >>> 8) + (fade[1] ? 18'(pcm) : 18'(voice));
            if (sum > 32767) mix = 16'sh7fff;
            else if (sum < -32768) mix = 16'sh8000;
            else mix = sum[15:0];
        end
    endfunction
    assign audio_l = mix(pcm_l, adpcm);
    assign audio_r = mix(pcm_r, adpcm);
endmodule
