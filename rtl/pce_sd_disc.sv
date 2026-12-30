// SPDX-License-Identifier: GPL-2.0-or-later
// DE25 S0 read-only disc. ISO stores consecutive 2048-byte sectors.
// PCD starts with one 512-byte directory, then 8 SD blocks per CD sector.
// A sector's payload is either 2048 data bytes or 2352 stereo PCM bytes.
module pce_sd_disc (
    input  logic clk, hard_reset, reset,
    input  logic [20:0] sectors,
    input  logic mixed,
    output logic mounted, toc_we, toc_data,
    output logic [6:0] toc_track,
    output logic [20:0] toc_lba,
    input  logic request, audio_sector,
    input  logic [20:0] lba,
    output logic [7:0] sector_data,
    output logic sector_valid,
    input  logic sector_ready,
    output logic [31:0] sd_lba,
    output logic [5:0] sd_blk_cnt,
    output logic sd_rd,
    input  logic sd_ack, sd_wr,
    input  logic [12:0] sd_addr,
    input  logic [15:0] sd_data
);
    typedef enum logic [2:0] {START, DIRECTORY, EMIT, INDEX, ADDRESS, READY, RECEIVE, ISO} state_t;
    state_t state;
    // The verified runtime supplies the leadout and track count in word
    // zero, then one little-endian 32-bit start LBA per track (bit 31=data).
    logic [31:0] directory [0:127];
    logic [31:0] entry;
    logic [15:0] low;
    // A verified directory may attach up to 28 Q transitions to the
    // tracks. Count them in bits 30:24. Position words start at 100.
    logic [6:0] last_track, track, left;
    logic [7:0] point;
    wire [6:0] extra = track != 0 ? entry[30:24] : 7'd0;
    wire [7:0] after_points = point + {1'b0, extra};
    wire [6:0] next_track = track + 1'b1;
    logic [6:0] lookup;
    always_comb begin
        lookup = 0;
        if (state == EMIT)
            lookup = extra == 0 ? next_track : point[6:0];
        else if (state == INDEX)
            lookup = point[6:0];
        else if (state == ADDRESS)
            lookup = left > 1 ? point[6:0] + 1'b1 : next_track;
    end
    assign toc_we = !reset && (state == ISO || state == EMIT || state == INDEX || state == ADDRESS);
    assign toc_track = state == INDEX ? 7'd126 : state == ADDRESS ? 7'd127 : track;
    assign toc_lba = state == INDEX ? {14'd0, entry[30:24]} :
                     state == ISO ? (track == 0 ? sectors : 21'd0) : entry[20:0];
    assign toc_data = state == ISO || entry[31];
    assign mounted = state == READY || state == RECEIVE;

    // Consecutive LBAs alternate RAM banks. Begin fetching the next
    // sector while streaming this one. Data drains into the controller
    // in a burst, leaving the CPU transfer interval for the SD reply.
    logic [15:0] buffer [0:4095];
    logic [15:0] sample_word;
    logic [20:0] tag [0:1];
    logic [1:0] valid, full_audio;
    logic [20:0] reading, serving;
    logic streaming, sending_audio;
    logic [11:0] pos;
    wire wanted = request && lba < sectors && (mixed || !audio_sector);
    wire hit = valid[lba[0]] && tag[lba[0]] == lba && (!audio_sector || full_audio[lba[0]]);
    assign sector_valid = streaming && wanted && serving == lba &&
                          sending_audio == audio_sector && !reset;
    wire take = sector_valid && sector_ready;
    wire [11:0] next_pos = sector_valid ? pos + {11'd0,take} : 12'd0;
    assign sector_data = pos[0] ? sample_word[15:8] : sample_word[7:0];
    wire [20:0] following = lba + 1'b1;
    wire prefetch = sector_valid && following < sectors &&
                    !(valid[following[0]] && tag[following[0]] == following &&
                      (!audio_sector || full_audio[following[0]]));
    wire [20:0] target = prefetch ? following : lba;

    // Only commit a reply after an ordered burst of exactly the advertised
    // length. A cancelled request stays on the bus until ACK rises and falls.
    logic [12:0] words;
    wire [12:0] expected = {sd_blk_cnt[4:0] + 5'd1,8'd0};
    wire complete = !sd_rd && !sd_ack;
    always_ff @(posedge clk) begin
        entry <= directory[lookup];
        sample_word <= buffer[{lba[0],next_pos[11:1]}];
        if (sd_ack && sd_wr) begin
            if (state == DIRECTORY) begin
                if (!sd_addr[0]) low <= sd_data;
                else directory[sd_addr[7:1]] <= {sd_data,low};
            end
            if (state == RECEIVE)
                buffer[{reading[0],sd_addr[10:0]}] <= sd_data;
        end
    end

    always_ff @(posedge clk) begin
        if (sd_ack) sd_rd <= 0;
        if (sd_rd && !sd_ack) words <= 0;
        if (sd_ack && sd_wr)
            words <= words == sd_addr && words < expected ? words + 1'b1 : '1;
        if (hard_reset) sd_rd <= 0;
        if (reset || hard_reset) begin
            state <= START;
            valid <= 0;
            streaming <= 0;
            track <= 0;
            point <= 100;
            left <= 0;
            last_track <= 1;
            pos <= 0;
        end else begin
            pos <= next_pos;
            if (!sector_valid) begin
                streaming <= mounted && wanted && hit;
                serving <= lba;
                sending_audio <= audio_sector;
            end else if (take && pos == (sending_audio ? 12'd2351 : 12'd2047))
                streaming <= 0;

            case (state)
                START: if (complete) begin
                    track <= 0;
                    point <= 100;
                    if (sectors == 0) state <= READY;
                    else if (!mixed) state <= ISO;
                    else begin
                        sd_rd <= 1;
                        sd_lba <= 0;
                        sd_blk_cnt <= 0;
                        words <= 0;
                        state <= DIRECTORY;
                    end
                end
                // Emit the two synthetic ISO records without routing the
                // mount format through the CUE transition counter.
                ISO: begin
                    if (track == 0) track <= 1;
                    else state <= READY;
                end
                DIRECTORY: if (complete) begin
                    if (words == expected && entry[23:0] == {3'd0,sectors} &&
                        entry[31:24] >= 1 && entry[31:24] <= 99) begin
                        last_track <= entry[30:24];
                        state <= EMIT;
                    end else state <= START;
                end
                EMIT: begin
                    if (after_points > 128) state <= START;
                    else if (extra != 0) begin
                        left <= extra;
                        state <= INDEX;
                    end else if (track == last_track) state <= READY;
                    else track <= next_track;
                end
                INDEX: state <= ADDRESS;
                ADDRESS: begin
                    point <= point + 1'b1;
                    left <= left - 1'b1;
                    if (left > 1) state <= INDEX;
                    else if (track == last_track) state <= READY;
                    else begin
                        track <= next_track;
                        state <= EMIT;
                    end
                end
                READY: if (complete && ((wanted && !hit) || prefetch)) begin
                    reading <= target;
                    valid[target[0]] <= 0;
                    sd_rd <= 1;
                    sd_lba <= mixed ? {8'd0,target,3'd1} : {9'd0,target,2'd0};
                    sd_blk_cnt <= audio_sector ? 6'd4 : 6'd3;
                    words <= 0;
                    state <= RECEIVE;
                end
                RECEIVE: if (complete) begin
                    if (words == expected) begin
                        valid[reading[0]] <= 1;
                        tag[reading[0]] <= reading;
                        full_audio[reading[0]] <= sd_blk_cnt == 4;
                    end
                    state <= READY;
                end
                default: state <= START;
            endcase
        end
    end
endmodule
