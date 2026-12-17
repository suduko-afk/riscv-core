// Out-of-context wrapper for the single-cycle core (same idea as core_ooc.v):
// registered inputs from a serial chain, registered outputs XOR-folded to dout.
module core_sc_ooc (
    input  wire clk,
    input  wire rst,
    input  wire din,
    output reg  dout
);
    localparam IN_W  = 32 + 32;                     // imem_rdata, dmem_rdata
    localparam OUT_W = 32 + 32 + 32 + 4 + 2;        // addrs, wdata, wstrb, re, trap

    reg  [IN_W-1:0]  in_q;
    reg  [OUT_W-1:0] out_q;
    wire [31:0] imem_addr, dmem_addr, dmem_wdata;
    wire [3:0]  dmem_wstrb;
    wire        dmem_re, trap;

    always @(posedge clk) begin
        in_q  <= {in_q[IN_W-2:0], din};
        out_q <= {imem_addr, dmem_addr, dmem_wdata, dmem_wstrb, dmem_re, trap};
        dout  <= ^out_q;
    end

    core_sc u_core (
        .clk(clk), .rst(rst),
        .imem_addr(imem_addr), .imem_rdata(in_q[31:0]),
        .dmem_addr(dmem_addr), .dmem_wdata(dmem_wdata), .dmem_wstrb(dmem_wstrb),
        .dmem_re(dmem_re), .dmem_rdata(in_q[63:32]), .trap(trap)
    );
endmodule
