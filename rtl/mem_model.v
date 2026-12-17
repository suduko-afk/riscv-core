// Main memory model (Phase 4): WORDS x 32-bit, loaded from +HEX=<file>.
// Two independent ports, I (read-only) and D. Each port takes one request at
// a time (valid/ready) and answers LATENCY cycles later with resp_valid:
//   read : resp_data = the whole LINE_BYTES line containing req_addr
//   write: one 32-bit word with byte strobes, done when resp_valid is high
module mem_model #(
    parameter WORDS      = 4096,               // 16 KB
    parameter LINE_BYTES = 16,
    parameter LATENCY    = 10                  // cycles, >= 1
) (
    input  wire                    clk,
    input  wire                    rst,
    // instruction port (line reads)
    input  wire                    i_req_valid,
    output wire                    i_req_ready,
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire [31:0]             i_req_addr,
    input  wire [31:0]             d_req_addr,
    /* verilator lint_on UNUSEDSIGNAL */
    output reg                     i_resp_valid,
    output wire [LINE_BYTES*8-1:0] i_resp_data,
    // data port (line reads, word writes)
    input  wire                    d_req_valid,
    output wire                    d_req_ready,
    input  wire                    d_req_we,
    input  wire [31:0]             d_req_wdata,
    input  wire [3:0]              d_req_wstrb,
    output reg                     d_resp_valid,
    output wire [LINE_BYTES*8-1:0] d_resp_data
);
    localparam AW     = $clog2(WORDS);         // word-address bits
    localparam WPL    = LINE_BYTES / 4;        // words per line
    localparam WORD_W = $clog2(WPL);
    localparam CW     = $clog2(LATENCY + 1);

    reg [31:0] mem [0:WORDS-1];
    reg [1023:0] hex_file;
    integer k, b;
    initial begin
        for (k = 0; k < WORDS; k = k + 1) mem[k] = 32'd0;
        if ($value$plusargs("HEX=%s", hex_file)) $readmemh(hex_file, mem);
    end

    // ---- per-port request state ----
    reg          i_busy, d_busy, d_we_q;
    reg [CW-1:0] i_cnt, d_cnt;
    /* verilator lint_off UNUSEDSIGNAL */
    reg [AW-1:0] i_word;                       // word address of the request
    /* verilator lint_on UNUSEDSIGNAL */
    reg [AW-1:0] d_word;
    reg [31:0]   d_wdata_q;
    reg [3:0]    d_wstrb_q;

    assign i_req_ready = !i_busy;
    assign d_req_ready = !d_busy;

    // Line containing the request (word 0 in the low bits).
    wire [AW-1:0] i_base = {i_word[AW-1:WORD_W], {WORD_W{1'b0}}};
    wire [AW-1:0] d_base = {d_word[AW-1:WORD_W], {WORD_W{1'b0}}};
    genvar w;
    generate
        for (w = 0; w < WPL; w = w + 1) begin : g_line
            assign i_resp_data[32*w +: 32] = mem[i_base + w];
            assign d_resp_data[32*w +: 32] = mem[d_base + w];
        end
    endgenerate

    always @(posedge clk) begin
        if (rst) begin
            i_busy <= 1'b0; i_resp_valid <= 1'b0;
            d_busy <= 1'b0; d_resp_valid <= 1'b0;
        end else begin
            // ---- I port ----
            i_resp_valid <= 1'b0;
            if (!i_busy && i_req_valid) begin
                i_busy <= 1'b1;
                i_word <= i_req_addr[AW+1:2];
                i_cnt  <= LATENCY[CW-1:0];
            end else if (i_busy) begin
                i_cnt <= i_cnt - 1'b1;
                if (i_cnt == 1) begin
                    i_busy       <= 1'b0;
                    i_resp_valid <= 1'b1;
                end
            end
            // ---- D port ----
            d_resp_valid <= 1'b0;
            if (!d_busy && d_req_valid) begin
                d_busy    <= 1'b1;
                d_we_q    <= d_req_we;
                d_word    <= d_req_addr[AW+1:2];
                d_wdata_q <= d_req_wdata;
                d_wstrb_q <= d_req_wstrb;
                d_cnt     <= LATENCY[CW-1:0];
            end else if (d_busy) begin
                d_cnt <= d_cnt - 1'b1;
                if (d_cnt == 1) begin
                    d_busy       <= 1'b0;
                    d_resp_valid <= 1'b1;
                    if (d_we_q)
                        for (b = 0; b < 4; b = b + 1)
                            if (d_wstrb_q[b]) mem[d_word][8*b +: 8] <= d_wdata_q[8*b +: 8];
                end
            end
        end
    end
endmodule
