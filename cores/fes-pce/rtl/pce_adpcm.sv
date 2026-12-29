// SPDX-License-Identifier: GPL-2.0-or-later
// PC Engine CD ADPCM RAM, host port and 4-bit differential decoder.
// The RAM has independent synchronous read and write ports. Resetting the
// decoder never erases sample data. See CD.md for the register model.
module pce_adpcm (
    input  logic clk, reset, ce,
    input  logic sel, we,
    input  logic [3:0] addr,
    input  logic [7:0] wdata,
    output logic [7:0] rdata,
    input  logic dma_push,
    input  logic [7:0] dma_data,
    output logic dma_ready,
    output logic half_irq, end_irq,
    output logic signed [15:0] audio
);
    logic [7:0] ram [0:65535];
    logic [15:0] latch_addr;
    logic [16:0] wr_ptr, rd_ptr;
    logic [17:0] length;
    logic [7:0] control, read_buf, fetched, write_buf;
    logic [1:0] wr_left, rd_left;
    logic [3:0] rd_setup;
    logic [3:0] speed, prescale;
    logic [4:0] slot_index;
    logic [24:0] fraction;
    logic playing, running, stopping;
    logic signed [11:0] predictor;
    logic [5:0] step_index;

    wire port_read = sel && !we && addr == 4'ha;
    wire port_write = sel && we && addr == 4'ha;
    wire set_control = sel && we && addr == 4'hd;
    wire soft_reset = set_control && wdata[7];
    assign dma_ready = wr_left == 0 && !control[7] &&
                       !port_write && !port_read && !set_control;
    wire push = (port_write && !control[7]) || dma_push;
    wire fetch = port_read && !control[7];

    // The sample clock free-runs through resets of the ADPCM controller.
    // A sample period contains 18 groups of (16 - speed) memory slots.
    localparam logic [24:0] MASTER = 25'd21477270;
    wire slot = ce && fraction >= MASTER - 25'd576000;
    wire tick = slot && prescale == 0;
    wire sample_tick = tick && slot_index == 0;
    wire run_sample = control[5] && !(control[6] && end_irq);
    wire decode = running && sample_tick && run_sample;
    wire store = slot && wr_left != 0;
    wire read_half = slot && rd_left != 0 && rd_setup == 0 && !store && !decode;
    wire counted = store || read_half || decode;
    wire [16:0] base = {latch_addr, 1'b0};
    wire [3:0] nibble = rd_ptr[0] ? fetched[3:0] : fetched[7:4];

    // Keep the byte array synchronous. Separate byte enables allow either
    // nibble to be updated without a read-modify-write.
    wire [3:0] part = wr_left == 2 ? write_buf[7:4] : write_buf[3:0];
    always_ff @(posedge clk) begin
        if (!reset && store) begin
            if (wr_ptr[0])
                ram[wr_ptr[16:1]][3:0] <= part;
            else
                ram[wr_ptr[16:1]][7:4] <= part;
        end
        fetched <= ram[rd_ptr[16:1]];
    end

    // Pointer strobes act on falling hold edges. The read latch takes
    // the previous select, whereas the write latch takes the new select.
    always_ff @(posedge clk) begin
        if (reset || soft_reset) begin
            rd_ptr <= 0;
            wr_ptr <= 0;
        end else begin
            if ((decode || read_half) && !control[2])
                rd_ptr <= control[3] ? base : rd_ptr + 1'b1;
            if (store && !control[0])
                wr_ptr <= control[1] ? base : wr_ptr + 1'b1;
            if (set_control && control[2] && !wdata[2])
                rd_ptr <= (control[3] ? base : rd_ptr) + {16'b0, !wdata[3]};
            if (set_control && control[0] && !wdata[0])
                wr_ptr <= wdata[1] ? base : wr_ptr + 1'b1;
        end
    end

    // OKI step size = floor(16 * 1.1^index). Only integer shifts enter
    // the predictor. Rounding each term separately matters at small steps.
    function automatic logic [11:0] step_size(input logic [5:0] index);
        case (index)
            6'd0: step_size = 12'd16;
            6'd1: step_size = 12'd17;
            6'd2: step_size = 12'd19;
            6'd3: step_size = 12'd21;
            6'd4: step_size = 12'd23;
            6'd5: step_size = 12'd25;
            6'd6: step_size = 12'd28;
            6'd7: step_size = 12'd31;
            6'd8: step_size = 12'd34;
            6'd9: step_size = 12'd37;
            6'd10: step_size = 12'd41;
            6'd11: step_size = 12'd45;
            6'd12: step_size = 12'd50;
            6'd13: step_size = 12'd55;
            6'd14: step_size = 12'd60;
            6'd15: step_size = 12'd66;
            6'd16: step_size = 12'd73;
            6'd17: step_size = 12'd80;
            6'd18: step_size = 12'd88;
            6'd19: step_size = 12'd97;
            6'd20: step_size = 12'd107;
            6'd21: step_size = 12'd118;
            6'd22: step_size = 12'd130;
            6'd23: step_size = 12'd143;
            6'd24: step_size = 12'd157;
            6'd25: step_size = 12'd173;
            6'd26: step_size = 12'd190;
            6'd27: step_size = 12'd209;
            6'd28: step_size = 12'd230;
            6'd29: step_size = 12'd253;
            6'd30: step_size = 12'd279;
            6'd31: step_size = 12'd307;
            6'd32: step_size = 12'd337;
            6'd33: step_size = 12'd371;
            6'd34: step_size = 12'd408;
            6'd35: step_size = 12'd449;
            6'd36: step_size = 12'd494;
            6'd37: step_size = 12'd544;
            6'd38: step_size = 12'd598;
            6'd39: step_size = 12'd658;
            6'd40: step_size = 12'd724;
            6'd41: step_size = 12'd796;
            6'd42: step_size = 12'd876;
            6'd43: step_size = 12'd963;
            6'd44: step_size = 12'd1060;
            6'd45: step_size = 12'd1166;
            6'd46: step_size = 12'd1282;
            6'd47: step_size = 12'd1411;
            6'd48: step_size = 12'd1552;
            default: step_size = 12'd1552;
        endcase
    endfunction

    wire [3:0] code = nibble;
    wire [11:0] step = step_size(step_index);
    wire [11:0] delta = (step >> 3) + (code[0] ? step >> 2 : 12'd0)
                      + (code[1] ? step >> 1 : 12'd0) + (code[2] ? step : 12'd0);
    wire signed [13:0] diff = $signed({2'b00, delta});
    wire signed [13:0] decoded = {{2{predictor[11]}}, predictor} +
                                 (code[3] ? -diff : diff);
    wire [5:0] raised_index = step_index + {3'b0, code[1:0], 1'b0} + 6'd2;
    assign audio = playing ? {predictor, 4'b0} : 16'sd0;

    always_comb begin
        case (addr)
            4'ha: rdata = read_buf;
            4'hc: rdata = {|rd_left, 3'b000, playing, |wr_left, 1'b0, end_irq};
            4'hd: rdata = control;
            default: rdata = 8'hff;
        endcase
    end

    wire hold_length = set_control ? wdata[4] : control[4];
    always_ff @(posedge clk) begin
        if (reset) begin
            speed <= 0;
            fraction <= 0;
            slot_index <= 0;
            prescale <= 0;
        end else begin
            if (sel && we && addr == 4'he)
                speed <= wdata[3:0];
            if (ce)
                fraction <= fraction + 25'd576000 - (slot ? MASTER : 25'd0);
            if (slot)
                prescale <= tick ? ~speed : prescale - 1'b1;
            if (tick)
                slot_index <= sample_tick ? 5'd17 : slot_index - 1'b1;
        end
    end

    always_ff @(posedge clk) begin
        if (reset || soft_reset) begin
            latch_addr <= 0;
            control <= reset ? 8'h00 : 8'h80;
            wr_left <= 0;
            rd_left <= 0;
            rd_setup <= 0;
            read_buf <= 0;
            write_buf <= 0;
            length <= 0;
            half_irq <= 0;
            end_irq <= 0;
            playing <= 0;
            running <= 0;
            stopping <= 0;
            predictor <= 0;
            step_index <= 0;
        end else begin
            if (set_control) control <= wdata;
            if (sel && we && addr == 8) latch_addr[7:0] <= wdata;
            if (sel && we && addr == 9) latch_addr[15:8] <= wdata;
            if (store) wr_left <= wr_left - 1'b1;
            if (push) begin
                write_buf <= dma_push ? dma_data : wdata;
                wr_left <= 2;
            end
            if (ce && rd_setup != 0)
                rd_setup <= rd_setup - 1'b1;
            if (read_half) begin
                // The host can see the new high nibble before the low
                // nibble arrives, even though read busy is still asserted.
                if (rd_left == 2) read_buf[7:4] <= nibble;
                else read_buf[3:0] <= nibble;
                rd_left <= rd_left - 1'b1;
            end
            // Allow four fast CPU cycles for read setup, then two slots.
            // A second request before completion sees the shift register
            // but cannot reserve another pair of slots.
            if (fetch && rd_left == 0) begin
                rd_left <= 2;
                rd_setup <= 12;
            end

            // Both flags sample the count before the nibble is consumed.
            // Zero underflows once, then the end latch inhibits subtraction.
            if (counted)
                half_irq <= length < 18'h10000;
            if (hold_length) begin
                length <= {1'b0,base};
                end_irq <= 0;
                if (sel && we && addr == 8) length[8:1] <= wdata;
                if (sel && we && addr == 9) length[16:9] <= wdata;
            end else if (counted) begin
                if (length == 0) end_irq <= 1;
                // Concurrent playback and a RAM write advance both
                // pointers but have no net effect on a live counter.
                if (store && (!decode || end_irq)) length <= length + 1'b1;
                else if (!store && !end_irq) length <= length - 1'b1;
            end

            if (sample_tick) begin
                running <= run_sample;
                stopping <= !run_sample && !running;
                if (run_sample) playing <= 1;
                if (!running) begin
                    predictor <= 0;
                    step_index <= 0;
                end
            end
            if (tick && slot_index == 9 && stopping)
                playing <= 0;
            if (decode) begin
                if (decoded > 14'sd2047)
                    predictor <= 12'sh7ff;
                else if (decoded < -14'sd2048)
                    predictor <= 12'sh800;
                else
                    predictor <= decoded[11:0];
                if (code[2])
                    step_index <= raised_index > 48 ? 6'd48 : raised_index;
                else if (step_index != 0)
                    step_index <= step_index - 1'b1;
            end
        end
    end
endmodule
