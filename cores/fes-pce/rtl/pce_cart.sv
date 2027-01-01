// SPDX-License-Identifier: GPL-2.0-or-later
// Halfword download and byte-wide cartridge reads on a 64-bit DDR port.
// A cache line is one beat. There is at most one outstanding read.
// Accepts the two common variants of a card dump: a 512-byte copier header
// in front, and a US card read with its data lines in reverse order.
module pce_cart (
    input  logic clk, reset, download, load_wr,
    input  logic [26:0] load_addr,
    input  logic [15:0] load_word,
    output logic load_wait, loaded,
    output logic usa,               // the card only runs on a US console
    output logic [21:0] size,       // without the copier header
    input  logic [21:0] addr,
    input  logic req,
    output logic ready,
    output logic [7:0] data,
    input  logic busy, read_valid,
    input  logic [63:0] read_data,
    output logic rd, wr,
    output logic [28:0] ddr_addr,
    output logic [63:0] write_data,
    output logic [7:0] byte_en
);
    logic [73:0] cache [0:511];
    logic [511:0] present;
    logic [73:0] line;
    logic [18:0] lookup, miss;
    logic reading, writing, loading, bad;
    logic [21:1] dest;
    logic [15:0] word_in;
    logic header, reversed;
    logic [7:0] page_plain, page_header;
    logic [31:0] tail;
    logic lock, lock_reversed;

    function automatic logic [7:0] flip(input logic [7:0] b);
        flip = {b[0],b[1],b[2],b[3],b[4],b[5],b[6],b[7]};
    endfunction
    function automatic logic [63:0] flip_line(input logic [63:0] l);
        for (int i = 0; i < 8; ++i) flip_line[8*i +: 8] = flip(l[8*i +: 8]);
    endfunction

    // At reset only page 7 is mapped, so a reset vector points to $E000 or
    // above. A card that does so only with its bits reversed is reversed.
    // $FF reads the same in both orders, so the console check counts too.
    wire [7:0] vector_page = header ? page_header : page_plain;
    wire backwards = (vector_page < 8'he0 && flip(vector_page) >= 8'he0) ||
                     lock_reversed;

    // US cards test the console with LDA $1000, AND #$40. Look for these
    // five bytes at both alignments and in both bit orders. Only US cards
    // are read out reversed.
    localparam logic [39:0] LOCK = 40'hAD_00_10_29_40;
    localparam logic [39:0] LOCK_REVERSED = 40'hB5_00_08_94_02;
    wire [47:0] recent = {loading ? tail : 32'd0,load_word[7:0],load_word[15:8]};

    wire [63:0] filled = reversed ? flip_line(read_data) : read_data;
    // The header is a whole number of beats, so it only moves the line.
    wire [18:0] fetch = miss + (header ? 19'd64 : 19'd0);

    assign load_wait = writing || reading || rd;
    assign ddr_addr = {10'h0c0, writing ? dest[21:3] : fetch};
    assign write_data = {4{word_in}};
    assign byte_en = writing ? (8'h03 << {dest[2:1],1'b0}) : 8'hff;
    assign wr = writing;
    assign ready = !reset && loaded && !download && lookup == addr[21:3] &&
                   present[lookup[8:0]] && line[73:64] == lookup[18:9];
    assign data = line[{1'b0,addr[2:0],3'b0} +: 8];

    always_ff @(posedge clk) begin
        lookup <= addr[21:3];
        line <= reading && read_valid && miss == addr[21:3] ? {miss[18:9],filled} : cache[addr[11:3]];
        if (reading && read_valid)
            cache[miss[8:0]] <= {miss[18:9], filled};
        if (reset) begin
            reading <= 0;
            writing <= 0;
            loading <= 0;
            loaded <= 0;
            bad <= 0;
            size <= 0;
            present <= 0;
            rd <= 0;
            usa <= 0;
            header <= 0;
            reversed <= 0;
            lock <= 0;
            lock_reversed <= 0;
            page_plain <= 0;
            page_header <= 0;
        end else begin
            if (writing && !busy) writing <= 0;
            if (rd && !busy) begin
                rd <= 0;
                reading <= 1;
            end
            if (reading && read_valid) begin
                reading <= 0;
                if (!download && loaded) present[miss[8:0]] <= 1;
            end
            if (download) begin
                loaded <= 0;
                present <= 0;
                loading <= 1;
                if (!loading) begin
                    bad <= 0;
                    tail <= 0;
                    size <= 0;
                    usa <= 0;
                    header <= 0;
                    reversed <= 0;
                    lock <= 0;
                    lock_reversed <= 0;
                end
                if (load_wr) begin
                    if (load_addr != (loading ? {5'd0,size} : 27'd0) ||
                        load_addr >= 27'h280200 || writing || rd || reading)
                        bad <= 1;
                    else begin
                        writing <= 1;
                        dest <= load_addr[21:1];
                        word_in <= load_word;
                        size <= load_addr[21:0] + 22'd2;
                        tail <= recent[31:0];
                        if (recent[47:8] == LOCK || recent[39:0] == LOCK) lock <= 1;
                        if (recent[47:8] == LOCK_REVERSED || recent[39:0] == LOCK_REVERSED)
                            lock_reversed <= 1;
                        if (load_addr == 27'h1ffe) page_plain <= load_word[15:8];
                        if (load_addr == 27'h21fe) page_header <= load_word[15:8];
                    end
                end
            end else if (loading && !writing && !reading && !rd && !header && size[12:0] == 13'h200) begin
                // Drop the header first. Admission then sees the card's size.
                header <= 1;
                size <= size - 22'h200;
            end else if (loading && !writing && !reading && !rd) begin
                loading <= 0;
                reversed <= backwards;
                usa <= backwards || lock;
                loaded <= !bad && ((size >= 22'h2000 && size <= 22'h100000 &&
                          (size & (size - 1'b1)) == 0) || size == 22'h060000 ||
                          size == 22'h0c0000 || size == 22'h280000);
            end else if (req && loaded && !rd && !reading && !ready && lookup == addr[21:3]) begin
                rd <= 1;
                miss <= addr[21:3];
            end
        end
    end
endmodule
