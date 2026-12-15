// RV32I register file: 2 combinational read ports, 1 clocked write port.
// x0 is hard-wired to zero.
// BYPASS=1: same-cycle write-through (needed by the 5-stage pipeline, WB->ID)
// BYPASS=0: reads return the old value (needed by the single-cycle core,
//           otherwise "addi x1,x1,1" would form a combinational loop)
module regfile #(
    parameter XLEN   = 32,
    parameter BYPASS = 1
) (
    input  wire            clk,
    input  wire            we,
    input  wire [4:0]      waddr,
    input  wire [XLEN-1:0] wdata,
    input  wire [4:0]      raddr1,
    output wire [XLEN-1:0] rdata1,
    input  wire [4:0]      raddr2,
    output wire [XLEN-1:0] rdata2
);
    reg [XLEN-1:0] regs [0:31];

    integer i;
    initial begin
        for (i = 0; i < 32; i = i + 1) regs[i] = {XLEN{1'b0}};
    end

    always @(posedge clk) begin
        if (we && waddr != 5'd0)
            regs[waddr] <= wdata;
    end

    generate
        if (BYPASS != 0) begin : g_bypass
            assign rdata1 = (raddr1 == 5'd0)        ? {XLEN{1'b0}} :
                            (we && waddr == raddr1) ? wdata        : regs[raddr1];
            assign rdata2 = (raddr2 == 5'd0)        ? {XLEN{1'b0}} :
                            (we && waddr == raddr2) ? wdata        : regs[raddr2];
        end else begin : g_plain
            assign rdata1 = (raddr1 == 5'd0) ? {XLEN{1'b0}} : regs[raddr1];
            assign rdata2 = (raddr2 == 5'd0) ? {XLEN{1'b0}} : regs[raddr2];
        end
    endgenerate
endmodule
