// RV32I register file: 2 read ports (combinational), 1 write port (clocked).
// x0 is hard-wired to zero. Same-cycle write-through: if a register is being
// written and read in the same cycle, the read returns the new value
// (this is what the 5-stage pipeline needs later, WB -> ID).
module regfile #(
    parameter XLEN = 32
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

    assign rdata1 = (raddr1 == 5'd0)         ? {XLEN{1'b0}} :
                    (we && waddr == raddr1)  ? wdata        : regs[raddr1];
    assign rdata2 = (raddr2 == 5'd0)         ? {XLEN{1'b0}} :
                    (we && waddr == raddr2)  ? wdata        : regs[raddr2];
endmodule
