// Out-of-context wrapper for synthesis: measures core_pipe on its own.
// Every core input comes from a register fed by a serial shift chain (din),
// and every core output goes into a register that is XOR-folded into dout.
// This keeps all of the core's logic (nothing can be optimised away), needs
// only 4 pins, and makes the memory ports registered, like synchronous
// block RAMs. So the timing measures the core's own register-to-register paths.
module core_ooc (
    input  wire clk,
    input  wire rst,
    input  wire din,
    output reg  dout
);
    localparam IN_W  = 32 + 32 + 2;                 // imem_rdata, dmem_rdata, 2 readys
    localparam OUT_W = 32 + 32 + 32 + 4 + 4;        // addrs, wdata, wstrb, re/req x2/trap

    reg  [IN_W-1:0]  in_q;
    reg  [OUT_W-1:0] out_q;
    wire [31:0] imem_addr, dmem_addr, dmem_wdata;
    wire [3:0]  dmem_wstrb;
    wire        imem_req, dmem_re, dmem_req, trap;

    always @(posedge clk) begin
        in_q  <= {in_q[IN_W-2:0], din};
        out_q <= {imem_addr, dmem_addr, dmem_wdata, dmem_wstrb, imem_req, dmem_re, dmem_req, trap};
        dout  <= ^out_q;
    end

    core_pipe u_core (
        .clk(clk), .rst(rst),
        .imem_addr(imem_addr), .imem_req(imem_req), .imem_ready(in_q[65]), .imem_rdata(in_q[31:0]),
        .dmem_addr(dmem_addr), .dmem_wdata(dmem_wdata), .dmem_wstrb(dmem_wstrb),
        .dmem_re(dmem_re), .dmem_req(dmem_req), .dmem_ready(in_q[64]), .dmem_rdata(in_q[63:32]),
        .trap(trap)
    );
endmodule
