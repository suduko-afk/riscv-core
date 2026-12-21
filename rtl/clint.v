// Core-local interruptor (stretch goal C): machine timer and software
// interrupt, at the standard SiFive CLINT offsets (base 0x0200_0000):
//   +0x0000  msip        bit 0: software interrupt pending (read/write)
//   +0x4000  mtimecmp    low word   (read/write)
//   +0x4004  mtimecmp    high word
//   +0xBFF8  mtime       low word   (read/write; counts clock cycles)
//   +0xBFFC  mtime       high word
// 32-bit accesses: any store writes the whole word. mtimecmp resets to the
// largest value, so the timer interrupt stays off until software sets it.
// irq_timer = (mtime >= mtimecmp), registered: the 64-bit compare gets a
// cycle of its own and the core sees a clean flip-flop output.
module clint (
    input  wire        clk,
    input  wire        rst,
    input  wire        sel,          // the address is in 0x0200_0000 - 0x0200_FFFF
    input  wire [15:0] addr,
    input  wire        we,
    input  wire [31:0] wdata,
    output reg  [31:0] rdata,
    output reg         irq_soft,
    output reg         irq_timer,
    output reg  [63:0] mtime
);
    reg [63:0] mtimecmp;

    wire wr = sel && we;
    always @(*) begin
        case (addr & 16'hFFFC)
            16'h0000: rdata = {31'd0, irq_soft};
            16'h4000: rdata = mtimecmp[31:0];
            16'h4004: rdata = mtimecmp[63:32];
            16'hBFF8: rdata = mtime[31:0];
            16'hBFFC: rdata = mtime[63:32];
            default:  rdata = 32'd0;
        endcase
    end

    always @(posedge clk) begin
        if (rst) begin
            irq_soft  <= 1'b0;
            irq_timer <= 1'b0;
            mtime     <= 64'd0;
            mtimecmp  <= {64{1'b1}};
        end else begin
            mtime <= mtime + 64'd1;
            if (wr) begin
                case (addr & 16'hFFFC)
                    16'h0000: irq_soft         <= wdata[0];
                    16'h4000: mtimecmp[31:0]   <= wdata;
                    16'h4004: mtimecmp[63:32]  <= wdata;
                    16'hBFF8: mtime[31:0]      <= wdata;
                    16'hBFFC: mtime[63:32]     <= wdata;
                    default: ;
                endcase
            end
            irq_timer <= (mtime >= mtimecmp);
        end
    end
endmodule
