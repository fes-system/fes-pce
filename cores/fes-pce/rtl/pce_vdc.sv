// SPDX-License-Identifier: GPL-2.0-or-later
// HuC6270-compatible display controller. Both ports of VRAM are synchronous.
// Port A serves the CPU and DMA, port B fetches tiles and sprite patterns.
module pce_vdc #(parameter bit SINGLE_READ_VRAM = 0) (
    input  logic clk, reset, ce, draw, start_line, end_line, last_line,
    input  logic [1:0] phase, last_phase,
    input  logic [9:0] dot,
    input  logic [8:0] line,
    input  logic sel, we,
    input  logic [1:0] addr,
    input  logic [7:0] wdata,
    output logic [7:0] rdata,
    output logic irq, active, stall,
    output logic [8:0] color,
    output logic [9:0] xpos
);
    localparam logic [4:0] MAWR=0, MARR=1, VWR=2, CR=5, RCR=6, BXR=7,
        BYR=8, MWR=9, HSR=10, HDR=11, VSR=12, VDR=13, VCR=14, DCR=15,
        SOUR=16, DESR=17, LENR=18, SATB=19;
    logic [4:0] index;
    logic [15:0] maw, mar;
    logic [7:0] write_lo;
    logic [1:0] step;
    logic [1:0] layers;
    logic [3:0] controls;
    logic [9:0] compare_line, scroll_x;
    logic [8:0] scroll_y;
    logic [2:0] map_size;
    logic [3:0] plane_mask;
    logic [4:0] hsw, vsw;
    logic [6:0] hds, hdw;
    logic [7:0] vds, vcr;
    logic [6:0] hde;
    logic [8:0] vdw;
    logic [4:0] dma_ctrl;
    logic [15:0] source, dest, length;
    logic [14:0] sat_base;
    logic [5:0] status;
    logic [15:0] stride;
    always_comb begin
        case (step)
            0: stride = 1;
            1: stride = 32;
            2: stride = 64;
            3: stride = 128;
        endcase
    end

    // External sync fixes the delay origin. A pixel leaves the
    // display pipeline 31 dots after the display-width latch.
    wire [10:0] left = {1'b0,hds,3'b0} + (last_phase == 2 ? 11'd56 : 11'd48);
    wire [8:0] top = {1'b0,vds} + {4'd0,vsw} + 9'd2;
    wire [8:0] ypos = line - top;
    wire in_frame = line >= top && ypos <= vdw;
    assign xpos = dot - left[9:0];
    assign active = in_frame && {1'b0,dot} >= left && xpos[9:3] <= hdw;
    // The VDC counts characters independently of the VCE scanline.
    // External sync realigns its character clock, even mid-display.
    typedef enum logic [1:0] {H_DELAY, H_DISPLAY, H_END, H_SYNC} hpart_t;
    typedef enum logic [1:0] {V_SYNC, V_DELAY, V_DISPLAY, V_END} vpart_t;
    hpart_t horizontal;
    vpart_t vertical;
    logic [2:0] subdot;
    logic [6:0] chars_left;
    logic [8:0] rows_left;
    logic [9:0] raster_row;
    logic [4:0] compare_delay;
    logic [2:0] blank_delay;
    logic match, new_frame, restart_ready, forced_blank;
    logic [6:0] sampled_end_char, sampled_start, sampled_width;
    logic [8:0] sampled_height;
    logic [7:0] sampled_delay, sampled_end;
    logic [4:0] sampled_sync;
    // Restart at a character boundary. A three-clock line leaves
    // seven dots over and therefore needs another character of sync.
    wire [9:0] restart_dot = last_phase == 2 ? 10'd16 : 10'd8;
    wire restart = dot == restart_dot;
    wire boundary = subdot == 7 && dot != 0;
    wire change_part = boundary && chars_left == 0;
    wire start_width = !restart && change_part && horizontal == H_DELAY;
    wire finish_width = horizontal == H_DISPLAY && (restart || change_part);
    wire [9:0] next_raster = restart_ready ?
                             10'd64 : raster_row + 1'b1;
    // The compare samples RCR two master clocks before the dot
    // boundary. The pixel divider does not scale this setup window.
    logic [9:0] sampled_compare, buffered_compare;
    always_ff @(posedge clk) begin
        if (reset) begin
            sampled_compare <= 0;
            buffered_compare <= 0;
        end else if (ce) begin
            sampled_compare <= compare_line;
            buffered_compare <= sampled_compare;
        end
    end
    wire raster = match && draw;
    wire vblank = draw && blank_delay == 1;

    always_ff @(posedge clk) begin
        if (reset) begin
            horizontal <= H_SYNC;
            vertical <= V_SYNC;
            chars_left <= 0;
            rows_left <= 0;
            subdot <= 0;
            raster_row <= 0;
            compare_delay <= 0;
            blank_delay <= 0;
            new_frame <= 1;
            match <= 0;
            restart_ready <= 0;
            sampled_height <= 0;
            sampled_delay <= 0;
            sampled_sync <= 0;
            sampled_end <= 0;
            sampled_end_char <= 0;
            sampled_start <= 0;
            sampled_width <= 0;
            forced_blank <= 0;
        end else if (draw) begin
            subdot <= dot == 0 ? 0 : subdot + 1'b1;
            // The fast path loads the HDS sample from the preceding dot.
            // Keep sampling through sync up to that setup edge.
            if (!restart)
                sampled_start <= hds;
            sampled_width <= hdw;
            if (subdot == 6) sampled_end_char <= hde;
            if (restart) begin
                horizontal <= H_DELAY;
                chars_left <= last_phase == 1 ? sampled_start : hds;
            end else if (boundary) begin
                if (chars_left != 0)
                    chars_left <= chars_left - 1'b1;
                else case (horizontal)
                    H_DELAY: begin horizontal <= H_DISPLAY; chars_left <= last_phase == 1 ? sampled_width : hdw; end
                    H_DISPLAY: begin horizontal <= H_END; chars_left <= sampled_end_char; end
                    H_END: begin horizontal <= H_SYNC; chars_left <= {2'b0,hsw}; end
                    H_SYNC: begin horizontal <= H_DELAY; chars_left <= last_phase == 1 ? sampled_start : hds; end
                endcase
            end

            // Each width start advances one vertical unit. A short
            // horizontal period can therefore count multiple rows.
            if (dot == 0 && last_line) begin
                new_frame <= 1;
                forced_blank <= vertical == V_DISPLAY;
                restart_ready <= 0;
            end
            if (horizontal == H_DELAY && chars_left == 0 && subdot == 6) begin
                sampled_sync <= vsw;
                sampled_delay <= vds;
                sampled_height <= vdw;
                sampled_end <= vcr;
            end
            if (blank_delay != 0) blank_delay <= blank_delay - 1'b1;
            if (start_width) begin
                if (new_frame) begin
                    new_frame <= 0;
                    vertical <= V_SYNC;
                    rows_left <= {4'b0,sampled_sync};
                end else if (rows_left != 0)
                    rows_left <= rows_left - 1'b1;
                else case (vertical)
                    V_SYNC: begin vertical <= V_DELAY; rows_left <= {1'b0,sampled_delay}; end
                    V_DELAY: begin vertical <= V_DISPLAY; rows_left <= sampled_height; end
                    V_DISPLAY: begin vertical <= V_END; rows_left <= {1'b0,sampled_end}; end
                    V_END: begin vertical <= V_SYNC; rows_left <= {4'b0,sampled_sync}; end
                endcase
                if ((!new_frame && vertical == V_END && rows_left == {1'b0,vcr}) ||
                    (forced_blank && line == 0)) begin
                    forced_blank <= 0;
                    blank_delay <= 6;
                end
            end

            // A new display cancels an unfinished comparison. A cut
            // display starts the same delay as a normal width end.
            match <= 0;
            if (finish_width)
                // In two-clock mode the control and pixel edges are
                // one master clock apart. The registered comparison
                // reaches the next pixel edge at the fastest rate.
                compare_delay <= last_phase == 1 ? 5'd17 : 5'd16;
            else if (start_width && compare_delay != 1)
                compare_delay <= 0;
            else if (compare_delay != 0) begin
                compare_delay <= compare_delay - 1'b1;
                if (compare_delay == 1) begin
                    restart_ready <= vertical == V_DELAY && rows_left == 0;
                    raster_row <= next_raster;
                    match <= next_raster == buffered_compare;
                end
            end
        end
    end

    wire reg_lo = sel && we && addr == 2;
    wire reg_hi = sel && we && addr == 3;
    wire put = reg_hi && index == VWR;
    wire get = sel && !we && addr == 3 && index == VWR;
    wire prefetch = (reg_hi && index == MARR) || get;
    wire [15:0] next_mar = get ? mar : {wdata,mar[7:0]};
    wire acknowledge = sel && !we && addr == 0;
    wire length_busy;
    wire start_copy = reg_hi && index == LENR && !length_busy;
    logic [4:0] cancel_wait;
    wire dma_start = start_copy && cancel_wait == 0;
    wire request_sat = reg_hi && index == SATB;
    logic dma_running, sat_pending, sat_running, store_phase;
    logic [7:0] sat_offset;
    logic [4:0] sat_setup;
    logic [14:0] sat_pointer;
    logic [3:0] completion;
    logic [2:0] copy_setup;
    logic draining;
    logic immediate_copy;
    wire display_deadline = draw && compare_delay == 1 &&
                            vertical == V_DISPLAY && rows_left == sampled_height && !burst;
    wire [2:0] half_word = access_mode == 3 ? 4 : 2;
    logic sat_completion;
    logic [15:0] posted_data;
    logic [14:0] posted_address;
    logic posted;
    // The CPU posts a VRAM request, then only another memory-port
    // access waits for it. The status port can poll the request.
    logic [1:0] access_mode, next_access_mode;
    logic [1:0] sprite_mode, next_sprite_mode;
    logic [8:0] sprite_dots;
    logic queued, reading;
    logic [3:0] work_left;
    logic [2:0] release_delay;
    logic burst, display_period;
    always_ff @(posedge clk) begin
        if (reset) display_period <= 0;
        else if (start_width) display_period <= vertical == V_DISPLAY;
    end
    wire dma_bus;
    wire watched_port = addr[1] && (we ? index <= VWR : index == VWR);
    wire busy = queued || work_left != 0 || release_delay != 0;
    assign stall = watched_port && busy;
    wire [9:0] last_idle = last_phase == 3 ? 10'd6 :
                           last_phase == 2 ? 10'd8 : 10'd3;
    wire active_dot = dot < 2 || dot > last_idle;
    wire background_bus = in_frame && !burst &&
        ((horizontal == H_DISPLAY && (chars_left != hdw || subdot >= 2)) ||
         (compare_delay != 0) || match);
    // A request already blocked by the display has had time
    // to register its command before the first available bus slot.
    logic bus_wait;
    always_ff @(posedge clk) begin
        if (reset || !queued)
            bus_wait <= 0;
        else if (draw && active_dot && (sprite_dots != 0 || background_bus))
            bus_wait <= 1;
    end
    wire cpu_slot = sprite_dots == 0 && (access_mode == 3 ? subdot[1:0] == 2 && !background_bus :
                access_mode != 0 && background_bus ? subdot == 6 : !subdot[0]);

    wire sat_turnaround = sat_running && sat_setup >= (last_phase == 3 ? 9 : 7);
    wire defer_write = ce && put && dma_bus && !sat_turnaround;
    wire drain_write = posted && draw && !dma_bus && active_dot && cpu_slot;
    wire cpu_put = (put && !defer_write) || drain_write;

    always_ff @(posedge clk) begin
        if (reset) begin
            posted <= 0;
            posted_data <= 0;
            posted_address <= 0;
        end else if (defer_write) begin
            posted <= !maw[15];
            posted_data <= {wdata,write_lo};
            posted_address <= maw[14:0];
        end else if (drain_write)
            posted <= 0;
    end

    always_ff @(posedge clk) begin
        if (reset) begin
            queued <= 0;
            reading <= 0;
            work_left <= 0;
            release_delay <= 0;
            burst <= 1;
            access_mode <= 0;
            sprite_mode <= 0;
        end else if (ce) begin
            // Layer enables and VM have different deadlines. The VDC
            // keeps both bus allocations through the following display.
            if (draw && horizontal == H_DELAY && chars_left == 0 &&
                subdot == 6 && (new_frame ? sampled_sync < 2 :
                vertical == V_SYNC && rows_left == 1))
                burst <= layers == 0;
            if (draw && blank_delay == 2) begin
                access_mode <= next_access_mode;
                sprite_mode <= next_sprite_mode;
            end
            if (release_delay != 0)
                release_delay <= release_delay - 1'b1;
            if (draw && active_dot) begin
                if (queued && cpu_slot && !dma_bus) begin
                    queued <= 0;
                    case (access_mode)
                        0: work_left <= reading ? 4 : 3;
                        3: work_left <= (reading ? 9 : 7) - {3'd0,bus_wait};
                        default: work_left <= reading ? 5 : 3;
                    endcase
                end else if (work_left != 0) begin
                    work_left <= work_left - 1'b1;
                    if (work_left == 1) release_delay <= 5;
                end
            end
            if (put || prefetch) begin
                queued <= 1;
                reading <= prefetch;
            end
        end
    end

    // SAT and VRAM DMA share a two-phase word cycle. SAT takes
    // priority in blank and the pending copy then rereads its source.
    wire enter_blank = start_width && ((!new_frame && vertical == V_END &&
                       rows_left == {1'b0,vcr}) || (forced_blank && line == 0));
    // The SAT request closes before the table address is sampled.
    wire begin_sat = enter_blank && (sat_pending || dma_ctrl[4]);
    assign dma_bus = sat_running || (dma_running && (burst || !display_period || enter_blank || draining));
    wire half_slot = access_mode == 3 ? subdot[1:0] == 0 : !subdot[0];
    // The dot counter realigns at the end of dot zero. Dot one
    // resumes the interrupted character, not a second slot zero.
    wire dma_slot = draw && active_dot && (dot != 1 || last_phase == 1 || (sat_running && access_mode != 3)) && half_slot && !begin_sat &&
                    dma_bus && sat_setup == 0 && (sat_running || copy_setup == 0) && !cpu_put && !prefetch;
    wire dma_store = dma_slot && store_phase;
    wire sat_store = dma_store && sat_running;
    wire copy_store = dma_store && !sat_running;
    wire sat_done = sat_store && sat_offset == 255;
    wire copy_done = copy_store && length == 0;
    // DMA owns each address during its half of a VRAM word. The
    // CPU can update the next address on the writeback edge.
    wire copying = dma_bus && !sat_running && copy_setup == 0;
    // The address counters have separate writeback intervals. LENR
    // spans both updates and opens at the source-slot boundary.
    wire wide_word = access_mode == 3;
    // A word has a source half and a destination half. The CPU
    // cannot replace an address in its last dot of writeback.
    wire address_busy = copying && (wide_word ?
                        subdot[1:0] != 0 && (subdot[1:0] != 3 || !draw) :
                        !half_slot && !draw);
    wire source_busy = address_busy && store_phase;
    wire dest_busy = address_busy && !store_phase;
    wire count_open = half_slot || (draw && (!wide_word || subdot[1:0] == 3));
    assign length_busy = copying && !(count_open && !store_phase);
    wire source_overwrite = (reg_lo || reg_hi) && index == SOUR && copying && store_phase && !source_busy;
    logic source_replaced;
    always_ff @(posedge clk) begin
        if (reset || dma_start || dma_slot || begin_sat)
            source_replaced <= 0;
        else if (source_overwrite)
            source_replaced <= 1;
    end
    wire [14:0] next_source = !source_busy && index == SOUR ?
        (reg_lo ? {source[14:8],wdata} : reg_hi ? {wdata[6:0],source[7:0]} :
         source[14:0]) : source[14:0];
    wire [15:0] next_dest = !dest_busy && index == DESR ?
        (reg_lo ? {dest[15:8],wdata} : reg_hi ? {wdata,dest[7:0]} : dest) : dest;
    wire transfer_irq = draw && active_dot && completion == 1;
    wire sat_irq = transfer_irq && sat_completion;
    wire copy_irq = transfer_irq && !sat_completion;

    // CPU has priority. If a prefetch displaced the DMA's read result,
    // the sequencer retries that source before committing the destination.
    logic [14:0] port_a, port_b;
    logic [15:0] a_data, b_data, read_buffer;
    logic cpu_result;
    wire [15:0] read_word = cpu_result ? a_data : read_buffer;
    wire vram_write = (put && !defer_write && !maw[15]) || drain_write || (copy_store && !next_dest[15]);
    always_comb begin
        if (drain_write)
            port_a = posted_address;
        else if (put && !defer_write)
            port_a = maw[14:0];
        else if (prefetch)
            port_a = next_mar[14:0];
        else if (sat_running)
            port_a = sat_pointer + {7'd0,sat_offset};
        else
            port_a = store_phase ? next_dest[14:0] : next_source;
    end
    wire read_a = prefetch || (dma_slot && !store_phase);
    logic [15:0] vram [0:32767];
    always_ff @(posedge clk)
        if (!reset && vram_write)
            vram[port_a] <= drain_write ? posted_data :
                            put && !defer_write ? {wdata,write_lo} : a_data;

    // In the single-read configuration, follow each ce with a clock
    // without ce or sel. When the two clients read together the CPU or
    // DMA gets the first cycle. Retain the display address for the spare
    // cycle. Both clients have their original result at the next ce.
    // A write does not use the read port, so a simultaneous display
    // fetch still sees the old word at the original address.
    if (SINGLE_READ_VRAM) begin : shared_read
        logic pending_b, last_a;
        logic [14:0] pending_addr;
        logic [15:0] q, hold_a, hold_b;
        wire [14:0] fetch = read_a ? port_a : pending_b ? pending_addr : port_b;
        always_ff @(posedge clk) begin
            pending_b <= !reset && ce && read_a;
            if (ce && read_a)
                pending_addr <= port_b;
            if (ce || read_a || pending_b) begin
                q <= vram[fetch];
                last_a <= read_a;
            end
            if (last_a) hold_a <= q;
            else hold_b <= q;
        end
        assign a_data = last_a ? q : hold_a;
        assign b_data = last_a ? hold_b : q;
    end else begin : parallel_reads
        always_ff @(posedge clk) begin
            if (read_a)
                a_data <= vram[port_a];
            if (ce)
                b_data <= vram[port_b];
        end
    end
    always_ff @(posedge clk) begin
        if (reset) begin
            cpu_result <= 0;
            read_buffer <= 0;
        end else begin
            cpu_result <= prefetch;
            if (cpu_result)
                read_buffer <= a_data;
        end
    end
    always_comb begin
        case (addr)
            0: rdata = {1'b0,busy,status};
            2: rdata = read_word[7:0];
            3: rdata = read_word[15:8];
            default: rdata = 8'h00; // $0001 drives no bits
        endcase
    end

    always_ff @(posedge clk) begin
        if (reset) begin
            index <= 0;
            maw <= 0;
            mar <= 0;
            next_access_mode <= 0;
            next_sprite_mode <= 0;
            write_lo <= 0;
            step <= 0;
            layers <= 0;
            controls <= 0;
            compare_line <= 0;
            scroll_x <= 0;
            scroll_y <= 0;
            map_size <= 0;
            plane_mask <= 4'hf;
            hsw <= 2;
            hds <= 2;
            hdw <= 31;
            vsw <= 2;
            vds <= 15;
            vdw <= 223;
            vcr <= 255;
            hde <= 3;
            dma_ctrl <= 0;
            source <= 0;
            dest <= 0;
            length <= 0;
            sat_base <= 0;
        end else begin
            if (sel && we && addr == 0)
                index <= wdata[4:0];
            if (put)
                maw <= maw + stride;
            if (prefetch)
                mar <= next_mar + stride;
            if (copy_store) begin
                if (!source_replaced) source <= dma_ctrl[2] ? source - 1'b1 : source + 1'b1;
                dest <= dma_ctrl[3] ? next_dest - 1'b1 : next_dest + 1'b1;
                length <= length - 1'b1;
            end
            if (reg_lo) begin
                case (index)
                    MAWR: maw[7:0] <= wdata;
                    MARR: mar[7:0] <= wdata;
                    VWR: write_lo <= wdata;
                    CR: begin
                        layers <= wdata[7:6];
                        controls <= wdata[3:0];
                    end
                    RCR: compare_line[7:0] <= wdata;
                    BXR: scroll_x[7:0] <= wdata;
                    BYR: scroll_y[7:0] <= wdata;
                    MWR: begin
                        next_access_mode <= wdata[1:0];
                        next_sprite_mode <= wdata[3:2];
                        map_size <= wdata[6:4];
                        plane_mask <= wdata[1:0] == 3 ?
                                      (wdata[7] ? 4'hc : 4'h3) : 4'hf;
                    end
                    HSR: hsw <= wdata[4:0];
                    HDR: hdw <= wdata[6:0];
                    VSR: vsw <= wdata[4:0];
                    VDR: vdw[7:0] <= wdata;
                    VCR: vcr <= wdata;
                    DCR: dma_ctrl <= wdata[4:0];
                    SOUR: if (!source_busy) source[7:0] <= wdata;
                    DESR: if (!dest_busy && !copy_store) dest[7:0] <= wdata;
                    LENR: if (!length_busy) length[7:0] <= wdata;
                    SATB: sat_base[7:0] <= wdata;
                    default: ;
                endcase
            end
            if (reg_hi) begin
                case (index)
                    MAWR: maw[15:8] <= wdata;
                    CR: step <= wdata[4:3];
                    RCR: compare_line[9:8] <= wdata[1:0];
                    BXR: scroll_x[9:8] <= wdata[1:0];
                    BYR: scroll_y[8] <= wdata[0];
                    HSR: hds <= wdata[6:0];
                    HDR: hde <= wdata[6:0];
                    VSR: vds <= wdata;
                    VDR: vdw[8] <= wdata[0];
                    SOUR: if (!source_busy) source[15:8] <= wdata;
                    DESR: if (!dest_busy && !copy_store) dest[15:8] <= wdata;
                    LENR: if (!length_busy) length[15:8] <= wdata;
                    SATB: sat_base[14:8] <= wdata[6:0];
                    default: ;
                endcase
            end
        end
    end

    // Shared two-phase engine. SATB transfers have priority at vertical
    // blank. A pending VRAM copy resumes with a fresh source read.
    always_ff @(posedge clk) begin
        if (reset) begin
            cancel_wait <= 0;
            dma_running <= 0;
            store_phase <= 0;
            sat_pending <= 0;
            sat_running <= 0;
            sat_offset <= 0;
            sat_setup <= 0;
            sat_pointer <= 0;
            completion <= 0;
            sat_completion <= 0;
            immediate_copy <= 0;
            copy_setup <= 0;
            draining <= 0;
        end else begin
            if (enter_blank || sat_done)
                immediate_copy <= 0;
            else if (dma_start)
                immediate_copy <= !display_period;
            // Count the table setup before arbitration for a full
            // read/write pair. The VCE divider controls address timing.
            if (begin_sat) begin
                case (last_phase)
                    3: sat_setup <= wide_word ? 8 : 10;
                    1: sat_setup <= wide_word ? 14 : 4;
                    default: sat_setup <= 8;
                endcase
            end else if (draw && sat_setup != 0) begin
                sat_setup <= sat_setup - 1'b1;
                if (sat_setup == (last_phase == 3 ? 3 : 1)) sat_pointer <= sat_base;
            end
            if (sat_done || copy_done) begin
                sat_completion <= sat_done;
                completion <= access_mode == 3 ? (sat_done && last_phase != 1 ? 2 : 6) :
                              (copy_done && immediate_copy ? 6 : 4);
            end else if (draw && active_dot && completion != 0)
                completion <= completion - 1'b1;
            // No new word can start after E+16 of the last delay
            // row. Complete an in-flight write, leaving the following
            // addresses intact for a subsequent copy.
            if (draw && active_dot && copy_setup != 0)
                copy_setup <= copy_setup - 1'b1;
            if (((enter_blank || sat_done) && dma_running) || (dma_start && !display_period))
                copy_setup <= sat_done ? half_word + 3'd2 :
                              enter_blank ? 3'd3 : half_word + (phase == 0 ? 3'd1 : 3'd2);
            if (display_deadline && !copy_done)
                cancel_wait <= 16;
            else if (draw && cancel_wait != 0)
                cancel_wait <= cancel_wait - 1'b1;
            if (display_deadline && (dma_running || dma_start)) begin
                draining <= !copy_store && copy_setup < half_word;
                dma_running <= !copy_store && copy_setup < half_word;
            end
            if (copy_done || (copy_store && draining)) begin
                dma_running <= 0;
                draining <= 0;
            end
            if (dma_start) begin
                dma_running <= 1;
                draining <= 0;
            end
            if (begin_sat) begin
                sat_pending <= 0;
                sat_running <= 1;
                sat_offset <= 0;
            end else if (sat_store) begin
                sat_offset <= sat_offset + 1'b1;
                if (sat_done)
                    sat_running <= 0;
            end
            if (request_sat)
                sat_pending <= 1;
            if (begin_sat || prefetch || (dma_start && !sat_running))
                store_phase <= 0;
            else if (dma_slot)
                store_phase <= !store_phase;
        end
    end

    // Background plane. A BYR write reloads the scroll counter on the
    // next scanline. An eight-pixel tile needs one BAT and two pattern
    // reads. Start four dots ahead and alternate two tile latches so the
    // old tile is still available through its rightmost pixel.
    logic [9:0] line_scroll;
    logic [8:0] row;
    logic reload_row;
    logic [1:0] enabled;
    always_ff @(posedge clk) begin
        if (reset) begin
            line_scroll <= 0;
            row <= 0;
            reload_row <= 0;
            enabled <= 0;
        end else begin
            if (draw && horizontal == H_DELAY && chars_left == 0 && subdot == 6)
                enabled <= layers;
            if (start_line) begin
                line_scroll <= scroll_x;
                row <= (!in_frame || ypos == 0 || reload_row) ? scroll_y : row + 1'b1;
                reload_row <= 0;
            end
            if ((reg_lo || reg_hi) && index == BYR)
                reload_row <= 1;
        end
    end
    wire [9:0] column = xpos + line_scroll;
    wire [9:0] lookahead = column + 10'd4;
    wire [5:0] map_row = {map_size[2] && row[8],row[7:3]};
    logic [14:0] bat;
    always_comb begin
        case (map_size[1:0])
            0: bat = {4'd0,map_row,lookahead[7:3]};
            1: bat = {3'd0,map_row,lookahead[8:3]};
            default: bat = {2'd0,map_row,lookahead[9:3]};
        endcase
    end
    typedef enum logic [1:0] {IDLE, ATTRIBUTE, LOWER, UPPER} bg_state_t;
    bg_state_t bg_state;
    logic [10:0] tile;
    logic slot;
    logic [3:0] palette [0:1];
    logic [15:0] low_planes [0:1], high_planes [0:1];
    wire start_tile = draw && in_frame && enabled[1] && lookahead[2:0] == 0;
    wire bg_fetch = start_tile || bg_state == ATTRIBUTE || bg_state == LOWER;
    logic [14:0] sprite_address;
    always_comb begin
        if (start_tile)
            port_b = bat;
        else if (bg_state == ATTRIBUTE)
            port_b = {b_data[10:0],1'b0,row[2:0]};
        else if (bg_state == LOWER)
            port_b = {tile,1'b1,row[2:0]};
        else
            port_b = sprite_address;
    end
    always_ff @(posedge clk) begin
        if (reset || end_line) begin
            bg_state <= IDLE;
            slot <= 0;
            tile <= 0;
        end else if (ce) begin
            case (bg_state)
                IDLE: if (start_tile) begin
                    slot <= lookahead[3];
                    bg_state <= ATTRIBUTE;
                end
                ATTRIBUTE: begin
                    palette[slot] <= b_data[15:12];
                    tile <= b_data[10:0];
                    bg_state <= LOWER;
                end
                LOWER: begin
                    low_planes[slot] <= b_data;
                    bg_state <= UPPER;
                end
                UPPER: begin
                    high_planes[slot] <= b_data;
                    bg_state <= IDLE;
                end
            endcase
        end
    end
    wire [2:0] bit_x = ~column[2:0];
    wire [15:0] lo = low_planes[column[3]];
    wire [15:0] hi = high_planes[column[3]];
    wire [3:0] pen = plane_mask & {hi[{1'b1,bit_x}], hi[{1'b0,bit_x}],
                                   lo[{1'b1,bit_x}], lo[{1'b0,bit_x}]};
    wire [7:0] background = enabled[1] && (|pen) ? {palette[column[3]],pen} : 0;

    // Assemble the four words of each SAT entry before publishing it.
    logic [63:0] sat [0:63];
    logic [47:0] sat_words;
    logic [63:0] entry;
    // Padding and unused pattern bits in the 64-bit SAT format.
    wire _unused = &{1'b0,entry[62],entry[58:57],entry[54:52],
                     entry[47:42],entry[32:26],entry[15:10]};
    logic sat_valid;
    logic [10:0] tick;
    always_ff @(posedge clk) begin
        if (sat_store && !reset) begin
            case (sat_offset[1:0])
                0: sat_words[15:0] <= a_data;
                1: sat_words[31:16] <= a_data;
                2: sat_words[47:32] <= a_data;
                3: sat[sat_offset[7:2]] <= {a_data,sat_words};
            endcase
        end
        if (ce)
            entry <= sat[tick[7:2]];
    end
    always_ff @(posedge clk) begin
        if (reset) begin
            sat_valid <= 0;
            tick <= 0;
        end else begin
            if (sat_done)
                sat_valid <= 1;
            if (ce)
                tick <= end_line ? 0 : tick + 1'b1;
        end
    end

    // Evaluate the next scanline while clearing its buffer. Each 16-dot
    // column uses one of 16 slots. Walk in SAT order for overflow, then
    // paint in reverse so a lower SAT index wins even behind the BG.
    wire [9:0] next_y = {1'b0,line} + 10'd1;
    wire [9:0] next_row = next_y - {1'b0,top};
    wire [9:0] dy = next_row + 10'd64 - entry[9:0];
    wire [1:0] height = entry[61:60];
    wire tall = |height;
    wire wide = entry[56];
    wire flip_x = entry[59];
    wire right = tick[1];
    wire [5:0] sy = dy[5:0] ^ {6{entry[63]}};
    wire [8:0] pattern = {entry[41:36],
                          height[1] ? sy[5] : entry[35],
                          tall ? sy[4] : entry[34],
                          wide ? (right ^ flip_x) : entry[33]};
    wire [9:0] sx = entry[25:16] - (right ? 10'd16 : 10'd32);
    wire on_row = dy < (height[1] ? 10'd64 : tall ? 10'd32 : 10'd16);
    wire evaluate = tick < 256 && sat_valid && next_row <= {1'b0,vdw} &&
                    on_row && (tick[1:0] == 1 || (wide && tick[1:0] == 2));
    logic [30:0] slots [0:15];
    // Sprite patterns can only use complete character clocks left
    // after the background. Each 16-dot cell consumes 4, 8 or 16 dots.
    wire [7:0] line_chars = last_phase == 3 ? 42 : last_phase == 2 ? 56 : 85;
    wire [7:0] required_chars = {1'b0,hdw} + 3;
    wire [7:0] spare_chars = required_chars >= line_chars ? 0 :
                             line_chars - required_chars;
    wire [7:0] capacity = sprite_mode == 3 ? spare_chars >> 1 :
                          sprite_mode == 2 ? spare_chars : spare_chars << 1;
    wire [4:0] cell_limit = capacity >= 16 ? 16 : capacity[4:0];
    logic [4:0] count, evaluated_cells;
    always_ff @(posedge clk) begin
        if (reset) evaluated_cells <= 0;
        else if (ce && tick == 256) evaluated_cells <= count;
    end
    logic excess, row_overflow;
    always_ff @(posedge clk) begin
        if (reset) row_overflow <= 0;
        else if (start_line) row_overflow <= excess;
    end
    // The evaluator includes transparent and horizontally hidden cells.
    // The VRAM bus reserves fetch time for them even on a hidden layer.
    always_ff @(posedge clk) begin
        if (reset) sprite_dots <= 0;
        else if (draw) begin
            if (compare_delay == 2 && !burst && in_frame) begin
                case (sprite_mode)
                    2: sprite_dots <= {1'b0,evaluated_cells,3'b0};
                    3: sprite_dots <= {evaluated_cells,4'b0};
                    default: sprite_dots <= {2'b0,evaluated_cells,2'b0};
                endcase
            end else if (sprite_dots != 0 && active_dot)
                sprite_dots <= sprite_dots - 1'b1;
        end
    end
    wire [30:0] cell_data = slots[count[3:0] - 1'b1];
    wire [9:0] cell_x = cell_data[28:19];
    wire [4:0] cell_attr = cell_data[17:13];

    // At divide-by-two the longest possible scanline has 682 whole
    // dots. Clearing 684 entries leaves 681 master clocks for painting.
    // The BG can reserve three consecutive reads per eight dots.
    wire clear_line = tick < 684;
    logic [2:0] plane;
    logic fetch_pending, painting;
    logic [3:0] offset;
    logic [15:0] planes [0:3];
    wire fetch_sprite = !clear_line && count != 0 && !painting &&
                        plane < 4 && !bg_fetch;
    assign sprite_address = {cell_data[12:4],plane[1:0],cell_data[3:0]};
    always_ff @(posedge clk) begin
        if (reset || end_line) begin
            count <= 0;
            painting <= 0;
            fetch_pending <= 0;
            plane <= 0;
            offset <= 0;
        end else if (ce) begin
            if (evaluate && count < cell_limit) begin
                slots[count[3:0]] <= {entry[32],tick[7:2] == 0,sx,flip_x,
                                      entry[55],entry[51:48],pattern,sy[3:0]};
                count <= count + 1'b1;
            end
            fetch_pending <= fetch_sprite;
            if (fetch_sprite)
                plane <= plane + 1'b1;
            if (fetch_pending) begin
                planes[plane[1:0] - 1'b1] <= b_data;
                if (plane == 4)
                    painting <= 1;
            end
            if (painting) begin
                offset <= offset + 1'b1;
                if (offset == 15) begin
                    count <= count - 1'b1;
                    painting <= 0;
                    plane <= 0;
                end
            end
        end
    end
    always_ff @(posedge clk) begin
        if (reset || start_line)
            excess <= 0;
        else if (ce && evaluate && count == cell_limit)
            excess <= 1;
    end

    // One bank feeds the display, the other is being drawn. Read the
    // previous pixel a clock before overwriting it to retain collisions
    // involving sprite zero without depending on RAM read-during-write.
    logic [9:0] pixels_a [0:1023], pixels_b [0:1023];
    logic [9:0] pixel_a, pixel_b;
    logic bank, stamp, zero;
    logic [9:0] stamp_x;
    logic [8:0] stamp_data;
    wire [3:0] bit_s = cell_data[18] ? offset : ~offset;
    wire [3:0] four_planes = {planes[3][bit_s],planes[2][bit_s],
                      planes[1][bit_s],planes[0][bit_s]};
    // In two-plane mode the low bit of the SAT pattern word
    // selects one of the two pictures sharing the same address.
    wire [3:0] ink = sprite_mode != 1 ? four_planes :
                     cell_data[30] ? {2'b0,four_planes[3:2]} : {2'b0,four_planes[1:0]};
    wire [9:0] paint_x = clear_line ? tick[9:0] : cell_x + {6'd0,offset};
    wire [3:0] previous = bank ? pixel_a[3:0] : pixel_b[3:0];
    wire [9:0] sprite = bank ? pixel_b : pixel_a;
    wire [9:0] stamp_pixel = {zero && (|previous),stamp_data};
    always_ff @(posedge clk) begin
        if (reset) begin
            bank <= 0;
            stamp <= 0;
            zero <= 0;
            stamp_x <= 0;
            stamp_data <= 0;
        end else if (ce) begin
            if (end_line)
                bank <= !bank;
            stamp <= clear_line || (painting && (|ink));
            stamp_x <= paint_x;
            stamp_data <= clear_line ? 9'd0 : {cell_attr,ink};
            zero <= painting && cell_data[29];
        end
    end
    always_ff @(posedge clk) begin
        if (ce) begin
            pixel_a <= pixels_a[bank ? paint_x : xpos];
            pixel_b <= pixels_b[bank ? xpos : paint_x];
            if (stamp && !reset) begin
                if (bank)
                    pixels_a[stamp_x] <= stamp_pixel;
                else
                    pixels_b[stamp_x] <= stamp_pixel;
            end
        end
    end

    wire opaque_sprite = sat_valid && enabled[0] && (|sprite[3:0]);
    always_comb begin
        if (!active || enabled == 0)
            color = 9'h100;
        else if (opaque_sprite && (sprite[8] || background == 0))
            color = {1'b1,sprite[7:0]};
        else
            color = {1'b0,background};
    end

    // A read that sees a collision holds its clear through the
    // current pixel. Leave the first contact pending if status was
    // previously clear. The enable is sampled at the pixel boundary.
    logic collision_clear;
    logic contact_mask;
    always_ff @(posedge clk) begin
        if (reset) begin
            collision_clear <= 0;
            contact_mask <= 0;
        end else begin
            if (acknowledge && status[0]) collision_clear <= 1;
            else if (draw) collision_clear <= 0;
            if (draw) contact_mask <= controls[0];
        end
    end
    wire collision = !collision_clear && draw && active && opaque_sprite && sprite[9];
    // The overflow check follows L by nine dots even if HDW
    // describes only one character and the width has already ended.
    logic [3:0] overflow_delay;
    always_ff @(posedge clk) begin
        if (reset) overflow_delay <= 0;
        else if (start_width) overflow_delay <= 9;
        else if (draw && overflow_delay != 0)
            overflow_delay <= overflow_delay - 1'b1;
    end
    wire overflow = draw && overflow_delay == 1 && enabled[0] &&
                    row_overflow && in_frame;
    wire [5:0] events = {vblank,copy_irq,sat_irq,raster,overflow,collision};
    // RC remains sensitive to an enable write through the request dot.
    wire rc_enable = controls[2] || (reg_lo && index == CR && wdata[2]);
    wire blank_enable = reg_lo && index == CR ? wdata[3] : controls[3];
    wire [5:0] masks = {blank_enable,dma_ctrl[1:0],rc_enable,controls[1],contact_mask};
    assign irq = |status;
    always_ff @(posedge clk) begin
        if (reset)
            status <= 0;
        else
            status <= (acknowledge ? 6'd0 : status) | (events & masks);
    end
endmodule
