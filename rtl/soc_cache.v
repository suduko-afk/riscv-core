/* verilator lint_off UNUSEDSIGNAL */
// Phase 4 SoC: pipelined core + I-cache + D-cache + slow main memory.
// WBUF_DEPTH > 0 puts a write buffer between the D-cache and memory (stretch
// goal): stores no longer wait for memory. WBUF_DEPTH = 0: no write buffer.
// Addresses below 16 KB go through the caches to mem_model. A store to
// 0x1000_2000 (uncached) is captured in `result` and sets `done`: test
// programs use it to report 1 = pass, or (source line << 1) | 1 = fail.
module soc_cache #(
    parameter HAZARD_UNIT  = 1,
    parameter ICACHE_BYTES = 1024,
    parameter DCACHE_BYTES = 1024,
    parameter LINE_BYTES   = 16,
    parameter MEM_LATENCY  = 10,
    parameter WBUF_DEPTH   = 2
) (
    input  wire        clk,
    input  wire        rst,
    output reg         done,
    output reg  [31:0] result,
    output wire [31:0] dbg_pc,
    output wire        trap,
    input  wire        irq_ext       // external interrupt (asynchronous, active high)
);
    wire [31:0] imem_addr, imem_rdata, dmem_addr, dmem_wdata, dmem_rdata;
    wire [3:0]  dmem_wstrb;
    wire        dmem_re, imem_req, imem_ready, dmem_req, dmem_ready;

    core_pipe #(.HAZARD_UNIT(HAZARD_UNIT)) u_core (
        .clk(clk), .rst(rst),
        .imem_addr(imem_addr), .imem_req(imem_req), .imem_ready(imem_ready), .imem_rdata(imem_rdata),
        .dmem_addr(dmem_addr), .dmem_wdata(dmem_wdata), .dmem_wstrb(dmem_wstrb),
        .dmem_re(dmem_re), .dmem_req(dmem_req), .dmem_ready(dmem_ready), .dmem_rdata(dmem_rdata),
        .trap(trap),
        .irq_soft(irq_soft), .irq_timer(irq_timer), .irq_ext(irq_ext_sync[1]), .mtime(mtime)
    );

    // ---- CLINT (timer + software interrupt) and the external interrupt pin ----
    wire        sel_clint = (dmem_addr[31:16] == 16'h0200);   // 0x0200_0000 - 0x0200_FFFF
    wire [31:0] clint_rdata;
    wire        irq_soft, irq_timer;
    wire [63:0] mtime;
    clint u_clint (
        .clk(clk), .rst(rst), .sel(sel_clint), .addr(dmem_addr[15:0]),
        .we(dmem_wstrb != 4'b0000), .wdata(dmem_wdata), .rdata(clint_rdata),
        .irq_soft(irq_soft), .irq_timer(irq_timer), .mtime(mtime)
    );
    reg [1:0] irq_ext_sync;                 // the pin is asynchronous: 2-flop synchronizer
    always @(posedge clk) irq_ext_sync <= rst ? 2'b00 : {irq_ext_sync[0], irq_ext};


    // ---- instruction side ----
    wire                    im_req_valid, im_req_ready, im_resp_valid;
    wire [31:0]             im_req_addr;
    wire [LINE_BYTES*8-1:0] im_resp_data;
    icache #(.SIZE_BYTES(ICACHE_BYTES), .LINE_BYTES(LINE_BYTES)) u_icache (
        .clk(clk), .rst(rst),
        .req(imem_req), .addr(imem_addr), .ready(imem_ready), .rdata(imem_rdata),
        .mem_req_valid(im_req_valid), .mem_req_ready(im_req_ready), .mem_req_addr(im_req_addr),
        .mem_resp_valid(im_resp_valid), .mem_resp_data(im_resp_data)
    );

    // ---- data side: RAM addresses are cached, everything else is I/O ----
    wire        in_ram = (dmem_addr[31:14] == 18'd0);
    wire        dc_ready;
    wire [31:0] dc_rdata;
    wire                    dm_req_valid, dm_req_ready, dm_req_we, dm_resp_valid;
    wire [31:0]             dm_req_addr, dm_req_wdata;
    wire [3:0]              dm_req_wstrb;
    wire [LINE_BYTES*8-1:0] dm_resp_data;
    dcache #(.SIZE_BYTES(DCACHE_BYTES), .LINE_BYTES(LINE_BYTES)) u_dcache (
        .clk(clk), .rst(rst),
        .req(dmem_req && in_ram), .we(!dmem_re), .addr(dmem_addr),
        .wdata(dmem_wdata), .wstrb(dmem_wstrb), .ready(dc_ready), .rdata(dc_rdata),
        .mem_req_valid(dm_req_valid), .mem_req_ready(dm_req_ready), .mem_req_we(dm_req_we),
        .mem_req_addr(dm_req_addr), .mem_req_wdata(dm_req_wdata), .mem_req_wstrb(dm_req_wstrb),
        .mem_resp_valid(dm_resp_valid), .mem_resp_data(dm_resp_data)
    );
    assign dmem_ready = in_ram ? dc_ready : 1'b1;     // I/O completes at once
    assign dmem_rdata = in_ram ? dc_rdata : sel_clint ? clint_rdata : 32'd0;

    // ---- optional write buffer between the D-cache and memory ----
    wire                    mm_req_valid, mm_req_ready, mm_req_we, mm_resp_valid;
    wire [31:0]             mm_req_addr, mm_req_wdata;
    wire [3:0]              mm_req_wstrb;
    wire [LINE_BYTES*8-1:0] mm_resp_data;
    generate
        if (WBUF_DEPTH > 0) begin : g_wbuf
            wbuf #(.DEPTH(WBUF_DEPTH), .LINE_BYTES(LINE_BYTES)) u_wbuf (
                .clk(clk), .rst(rst),
                .up_req_valid(dm_req_valid), .up_req_ready(dm_req_ready), .up_req_we(dm_req_we),
                .up_req_addr(dm_req_addr), .up_req_wdata(dm_req_wdata), .up_req_wstrb(dm_req_wstrb),
                .up_resp_valid(dm_resp_valid), .up_resp_data(dm_resp_data),
                .dn_req_valid(mm_req_valid), .dn_req_ready(mm_req_ready), .dn_req_we(mm_req_we),
                .dn_req_addr(mm_req_addr), .dn_req_wdata(mm_req_wdata), .dn_req_wstrb(mm_req_wstrb),
                .dn_resp_valid(mm_resp_valid), .dn_resp_data(mm_resp_data)
            );
        end else begin : g_direct
            assign mm_req_valid  = dm_req_valid;
            assign dm_req_ready  = mm_req_ready;
            assign mm_req_we     = dm_req_we;
            assign mm_req_addr   = dm_req_addr;
            assign mm_req_wdata  = dm_req_wdata;
            assign mm_req_wstrb  = dm_req_wstrb;
            assign dm_resp_valid = mm_resp_valid;
            assign dm_resp_data  = mm_resp_data;
        end
    endgenerate

    mem_model #(.WORDS(4096), .LINE_BYTES(LINE_BYTES), .LATENCY(MEM_LATENCY)) u_mem (
        .clk(clk), .rst(rst),
        .i_req_valid(im_req_valid), .i_req_ready(im_req_ready), .i_req_addr(im_req_addr),
        .i_resp_valid(im_resp_valid), .i_resp_data(im_resp_data),
        .d_req_valid(mm_req_valid), .d_req_ready(mm_req_ready), .d_req_we(mm_req_we),
        .d_req_addr(mm_req_addr), .d_req_wdata(mm_req_wdata), .d_req_wstrb(mm_req_wstrb),
        .d_resp_valid(mm_resp_valid), .d_resp_data(mm_resp_data)
    );

    // ---- test result register ("tohost") ----
    wire tohost_we = dmem_req && !in_ram && (dmem_wstrb != 4'b0000) &&
                     (dmem_addr == 32'h1000_2000);
    always @(posedge clk) begin
        if (rst) begin
            done   <= 1'b0;
            result <= 32'd0;
        end else if (tohost_we && !done) begin
            done   <= 1'b1;
            result <= dmem_wdata;
        end
    end

    assign dbg_pc = imem_addr;
endmodule
