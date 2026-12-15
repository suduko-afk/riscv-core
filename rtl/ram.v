/* verilator lint_off UNUSEDSIGNAL */
// Unified RAM, asynchronous reads (fine for the single-cycle core).
// The program is loaded in simulation with +HEX=<file> ($readmemh format).
module ram #(
    parameter WORDS = 4096
) (
    input  wire        clk,
    input  wire [31:0] iaddr,
    output wire [31:0] irdata,
    input  wire [31:0] daddr,
    input  wire [31:0] dwdata,
    input  wire [3:0]  dwstrb,
    output wire [31:0] drdata
);
    localparam AW = $clog2(WORDS);
    reg [31:0] mem [0:WORDS-1];
    reg [8*256-1:0] hexfile;

    integer i;
    initial begin
        for (i = 0; i < WORDS; i = i + 1) mem[i] = 32'd0;
        if ($value$plusargs("HEX=%s", hexfile)) $readmemh(hexfile, mem);
    end

    wire [AW-1:0] iw = iaddr[AW+1:2];
    wire [AW-1:0] dw = daddr[AW+1:2];
    assign irdata = mem[iw];
    assign drdata = mem[dw];

    wire [31:0] old    = mem[dw];
    wire [31:0] merged = { dwstrb[3] ? dwdata[31:24] : old[31:24],
                           dwstrb[2] ? dwdata[23:16] : old[23:16],
                           dwstrb[1] ? dwdata[15:8]  : old[15:8],
                           dwstrb[0] ? dwdata[7:0]   : old[7:0] };
    always @(posedge clk) begin
        if (dwstrb != 4'b0000) mem[dw] <= merged;
    end
endmodule
