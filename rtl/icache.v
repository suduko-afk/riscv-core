// Direct-mapped instruction cache (Phase 4). Read-only.
// Core side:   req / ready. ready = hit: rdata is valid this cycle.
// Memory side: valid/ready request for one line, then resp_valid with the line.
// Tag and data arrays are read asynchronously (LUT RAM or flops).
module icache #(
    parameter SIZE_BYTES = 1024,
    parameter LINE_BYTES = 16
) (
    input  wire                    clk,
    input  wire                    rst,
    // core side
    input  wire                    req,
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire [31:0]             addr,       // bits [1:0] unused (word fetch)
    /* verilator lint_on UNUSEDSIGNAL */
    output wire                    ready,
    output wire [31:0]             rdata,
    // memory side
    output wire                    mem_req_valid,
    input  wire                    mem_req_ready,
    output wire [31:0]             mem_req_addr,
    input  wire                    mem_resp_valid,
    input  wire [LINE_BYTES*8-1:0] mem_resp_data
);
    localparam LINES  = SIZE_BYTES / LINE_BYTES;
    localparam OFF_W  = $clog2(LINE_BYTES);
    localparam IDX_W  = $clog2(LINES);
    localparam TAG_W  = 32 - OFF_W - IDX_W;
    localparam WORD_W = OFF_W - 2;

    localparam IDLE = 2'd0, REQ = 2'd1, WAIT = 2'd2;

    reg [LINE_BYTES*8-1:0] data_q [0:LINES-1];
    reg [TAG_W-1:0]        tag_q  [0:LINES-1];
    reg [LINES-1:0]        valid_q;
    reg [1:0]              state;
    reg [31:0]             miss_addr;          // line-aligned

    // ---- lookup (combinational) ----
    wire [IDX_W-1:0]       idx  = addr[OFF_W +: IDX_W];
    wire [TAG_W-1:0]       tag  = addr[31 -: TAG_W];
    wire [WORD_W-1:0]      word = addr[2 +: WORD_W];
    wire                   hit  = valid_q[idx] && (tag_q[idx] == tag);
    wire [LINE_BYTES*8-1:0] line = data_q[idx];

    assign ready         = req && (state == IDLE) && hit;
    assign rdata         = line[32*word +: 32];
    assign mem_req_valid = (state == REQ);
    assign mem_req_addr  = miss_addr;

    wire [IDX_W-1:0] fill_idx = miss_addr[OFF_W +: IDX_W];
    wire [TAG_W-1:0] fill_tag = miss_addr[31 -: TAG_W];

    // ---- miss handling ----
    always @(posedge clk) begin
        if (rst) begin
            state   <= IDLE;
            valid_q <= {LINES{1'b0}};
        end else begin
            case (state)
                IDLE: if (req && !hit) begin
                    miss_addr <= {addr[31:OFF_W], {OFF_W{1'b0}}};
                    state     <= REQ;
                end
                REQ:  if (mem_req_ready) state <= WAIT;
                WAIT: if (mem_resp_valid) begin
                    data_q[fill_idx]  <= mem_resp_data;
                    tag_q[fill_idx]   <= fill_tag;
                    valid_q[fill_idx] <= 1'b1;
                    state             <= IDLE;
                end
                default: state <= IDLE;
            endcase
        end
    end

`ifndef SYNTHESIS
    // Performance counters, read by the testbench (simulation only).
    /* verilator lint_off UNUSEDSIGNAL */
    reg [31:0] perf_access, perf_miss;
    /* verilator lint_on UNUSEDSIGNAL */
    always @(posedge clk) begin
        if (rst) begin
            perf_access <= 32'd0;
            perf_miss   <= 32'd0;
        end else begin
            if (ready)                          perf_access <= perf_access + 32'd1;
            if (state == IDLE && req && !hit)   perf_miss   <= perf_miss + 32'd1;
        end
    end
`endif

`ifdef ASSERTIONS
    // Memory side follows valid/ready: a request stays up, unchanged, until taken.
    reg p_ok, p_wait;
    reg [31:0] p_addr;
    always @(posedge clk) begin
        p_ok   <= !rst;
        p_wait <= mem_req_valid && !mem_req_ready;
        p_addr <= mem_req_addr;
        if (!rst && p_ok && p_wait)
            assert (mem_req_valid && mem_req_addr == p_addr)
                else $fatal(1, "SVA: icache dropped or changed a memory request");
    end
`endif
endmodule
