/* verilator lint_off UNUSEDSIGNAL */
// Same as soc_sc, but with the 5-stage pipelined core.
// RAM at 0x0000_0000 (16 KB), CLINT at 0x0200_0000 (stretch goal C). A store to 0x1000_2000 (the test finisher,
// see docs/spec.md) is captured in `result` and sets `done`: test programs use it
// to report 1 = pass, or (source line << 1) | 1 = fail.
module soc_pipe #(
    parameter HAZARD_UNIT   = 1,
    parameter LATE_REDIRECT = 1,
    parameter FWD_REG       = 1,
    parameter BPRED         = 1,
    parameter MEXT          = 1,
    parameter MUL_PIPE      = 2,
    parameter ZICSR         = 1
) (
    input  wire        clk,
    input  wire        rst,
    output reg         done,
    output reg  [31:0] result,
    output wire [31:0] dbg_pc,
    output wire        trap,
    input  wire        irq_ext       // external interrupt (asynchronous, active high)
);
    wire [31:0] imem_addr, imem_rdata, dmem_addr, dmem_wdata, ram_rdata, dmem_rdata;
    wire [3:0]  dmem_wstrb;
    wire        dmem_re, imem_req, dmem_req;    // requests unused: RAM is always ready

    core_pipe #(.HAZARD_UNIT(HAZARD_UNIT), .LATE_REDIRECT(LATE_REDIRECT), .FWD_REG(FWD_REG), .BPRED(BPRED), .MEXT(MEXT), .MUL_PIPE(MUL_PIPE), .ZICSR(ZICSR)) u_core (
        .clk(clk), .rst(rst),
        .imem_addr(imem_addr), .imem_req(imem_req), .imem_ready(1'b1), .imem_rdata(imem_rdata),
        .dmem_addr(dmem_addr), .dmem_wdata(dmem_wdata), .dmem_wstrb(dmem_wstrb),
        .dmem_re(dmem_re), .dmem_req(dmem_req), .dmem_ready(1'b1), .dmem_rdata(dmem_rdata),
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


    wire       in_ram     = (dmem_addr[31:14] == 18'd0);
    wire [3:0] ram_wstrb  = in_ram ? dmem_wstrb : 4'b0000;

    ram #(.WORDS(4096)) u_ram (
        .clk(clk),
        .iaddr(imem_addr), .irdata(imem_rdata),
        .daddr(dmem_addr), .dwdata(dmem_wdata), .dwstrb(ram_wstrb),
        .drdata(ram_rdata)
    );
    assign dmem_rdata = sel_clint ? clint_rdata : ram_rdata;

    wire tohost_we = (dmem_wstrb != 4'b0000) && (dmem_addr == 32'h1000_2000);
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
