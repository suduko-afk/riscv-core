// Direct-mapped data cache (Phase 4): write-through, no-write-allocate.
//   load hit : ready in the same cycle
//   load miss: refill the line from memory, then hit
//   store    : always written to memory (the core waits for the ack); if the
//              line is in the cache it is updated too, otherwise left alone
// Core side:   req / we / ready. ready = this access completes this cycle.
// Memory side: valid/ready request (line read, or one word write with byte
//              strobes), then resp_valid.
module dcache #(
    parameter SIZE_BYTES = 1024,
    parameter LINE_BYTES = 16
) (
    input  wire                    clk,
    input  wire                    rst,
    // core side
    input  wire                    req,
    input  wire                    we,         // 1 = store, 0 = load
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire [31:0]             addr,       // bits [1:0]: handled by the core's LSU
    /* verilator lint_on UNUSEDSIGNAL */
    input  wire [31:0]             wdata,
    input  wire [3:0]              wstrb,
    output wire                    ready,
    output wire [31:0]             rdata,
    // memory side
    output wire                    mem_req_valid,
    input  wire                    mem_req_ready,
    output wire                    mem_req_we,
    output wire [31:0]             mem_req_addr,
    output wire [31:0]             mem_req_wdata,
    output wire [3:0]              mem_req_wstrb,
    input  wire                    mem_resp_valid,
    input  wire [LINE_BYTES*8-1:0] mem_resp_data
);
    localparam LINES  = SIZE_BYTES / LINE_BYTES;
    localparam OFF_W  = $clog2(LINE_BYTES);
    localparam IDX_W  = $clog2(LINES);
    localparam TAG_W  = 32 - OFF_W - IDX_W;
    localparam WORD_W = OFF_W - 2;

    localparam IDLE = 3'd0, RREQ = 3'd1, RWAIT = 3'd2, WREQ = 3'd3, WWAIT = 3'd4;

    reg [LINE_BYTES*8-1:0] data_q [0:LINES-1];
    reg [TAG_W-1:0]        tag_q  [0:LINES-1];
    reg [LINES-1:0]        valid_q;
    reg [2:0]              state;
    /* verilator lint_off UNUSEDSIGNAL */
    reg [31:0]             op_addr;            // address of the miss / store in progress
    /* verilator lint_on UNUSEDSIGNAL */
    reg [31:0]             op_wdata;
    reg [3:0]              op_wstrb;

    // ---- lookup for the core's current access (combinational) ----
    wire [IDX_W-1:0]        idx  = addr[OFF_W +: IDX_W];
    wire [TAG_W-1:0]        tag  = addr[31 -: TAG_W];
    wire [WORD_W-1:0]       word = addr[2 +: WORD_W];
    wire                    hit  = valid_q[idx] && (tag_q[idx] == tag);
    wire [LINE_BYTES*8-1:0] line = data_q[idx];
    assign rdata = line[32*word +: 32];

    assign ready = req && ((!we && state == IDLE && hit) ||          // load hit
                           ( we && state == WWAIT && mem_resp_valid)); // store acked

    // ---- line being refilled or written ----
    wire [IDX_W-1:0]  op_idx  = op_addr[OFF_W +: IDX_W];
    wire [TAG_W-1:0]  op_tag  = op_addr[31 -: TAG_W];
    wire [WORD_W-1:0] op_word = op_addr[2 +: WORD_W];
    wire              op_hit  = valid_q[op_idx] && (tag_q[op_idx] == op_tag);

    reg [LINE_BYTES*8-1:0] merged;              // cached line with the store applied
    integer b;
    always @(*) begin
        merged = data_q[op_idx];
        for (b = 0; b < 4; b = b + 1)
            if (op_wstrb[b]) merged[32*op_word + 8*b +: 8] = op_wdata[8*b +: 8];
    end

    assign mem_req_valid = (state == RREQ) || (state == WREQ);
    assign mem_req_we    = (state == WREQ);
    assign mem_req_addr  = (state == RREQ) ? {op_addr[31:OFF_W], {OFF_W{1'b0}}}
                                           : {op_addr[31:2], 2'b00};
    assign mem_req_wdata = op_wdata;
    assign mem_req_wstrb = op_wstrb;

    always @(posedge clk) begin
        if (rst) begin
            state   <= IDLE;
            valid_q <= {LINES{1'b0}};
        end else begin
            case (state)
                IDLE: if (req) begin
                    op_addr  <= addr;
                    op_wdata <= wdata;
                    op_wstrb <= wstrb;
                    if (we)        state <= WREQ;   // every store goes to memory
                    else if (!hit) state <= RREQ;   // load miss
                end
                RREQ:  if (mem_req_ready) state <= RWAIT;
                RWAIT: if (mem_resp_valid) begin
                    data_q[op_idx]  <= mem_resp_data;
                    tag_q[op_idx]   <= op_tag;
                    valid_q[op_idx] <= 1'b1;
                    state           <= IDLE;
                end
                WREQ:  if (mem_req_ready) state <= WWAIT;
                WWAIT: if (mem_resp_valid) begin
                    if (op_hit) data_q[op_idx] <= merged;   // keep the cached copy current
                    state <= IDLE;
                end
                default: state <= IDLE;
            endcase
        end
    end

`ifndef SYNTHESIS
    // Performance counters, read by the testbench (simulation only).
    /* verilator lint_off UNUSEDSIGNAL */
    reg [31:0] perf_load, perf_load_miss, perf_store;
    /* verilator lint_on UNUSEDSIGNAL */
    always @(posedge clk) begin
        if (rst) begin
            perf_load      <= 32'd0;
            perf_load_miss <= 32'd0;
            perf_store     <= 32'd0;
        end else begin
            if (ready && !we)                        perf_load      <= perf_load + 32'd1;
            if (ready &&  we)                        perf_store     <= perf_store + 32'd1;
            if (state == IDLE && req && !we && !hit) perf_load_miss <= perf_load_miss + 32'd1;
        end
    end
`endif

`ifdef ASSERTIONS
    // Both sides follow valid/ready: a request stays up, unchanged, until taken.
    reg        p_ok, p_core_wait, p_mem_wait, p_we;
    reg [31:0] p_addr, p_mem_addr;
    always @(posedge clk) begin
        p_ok        <= !rst;
        p_core_wait <= req && !ready;
        p_we        <= we;
        p_addr      <= addr;
        p_mem_wait  <= mem_req_valid && !mem_req_ready;
        p_mem_addr  <= mem_req_addr;
        if (!rst && p_ok) begin
            if (p_core_wait)
                assert (req && we == p_we && addr == p_addr)
                    else $fatal(1, "SVA: core dropped or changed a data request before ready");
            if (p_mem_wait)
                assert (mem_req_valid && mem_req_addr == p_mem_addr)
                    else $fatal(1, "SVA: dcache dropped or changed a memory request");
        end
    end
`endif
endmodule
