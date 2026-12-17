// UART transmitter, 8N1 (1 start bit, 8 data bits LSB first, 1 stop bit).
// valid/ready: a byte is taken when valid && ready; ready = !busy.
// Each bit lasts CLK_HZ / BAUD clock cycles (434 at 50 MHz, 115200 baud).
module uart_tx #(
    parameter CLK_HZ = 50_000_000,
    parameter BAUD   = 115_200
) (
    input  wire       clk,
    input  wire       rst,
    input  wire       valid,
    input  wire [7:0] data,
    output wire       ready,
    output wire       busy,
    output reg        tx            // idles high
);
    localparam CLKS_PER_BIT = CLK_HZ / BAUD;
    localparam CW = $clog2(CLKS_PER_BIT);
    localparam integer  LAST_I = CLKS_PER_BIT - 1;
    localparam [CW-1:0] LAST = LAST_I[CW-1:0];  // count value for one bit time

    reg [8:0]    shift;             // {stop, data[7:0]}: sent from bit 0 after the start bit
    reg [3:0]    bits_left;         // bits still to send, including the one on tx
    reg [CW-1:0] count;             // cycles left in the current bit

    assign busy  = (bits_left != 4'd0);
    assign ready = !busy;

    always @(posedge clk) begin
        if (rst) begin
            tx        <= 1'b1;
            bits_left <= 4'd0;
        end else if (!busy) begin
            if (valid) begin
                shift     <= {1'b1, data};
                tx        <= 1'b0;                       // start bit
                bits_left <= 4'd10;
                count     <= LAST;
            end
        end else if (count != 0) begin
            count <= count - 1'b1;
        end else begin                                   // next bit
            shift     <= {1'b1, shift[8:1]};
            tx        <= shift[0];                       // data bits, stop bit, then idle 1
            bits_left <= bits_left - 1'b1;
            count     <= LAST;
        end
    end

`ifdef ASSERTIONS
    // Protocol: the line is high whenever the transmitter is idle.
    always @(posedge clk)
        if (!rst && !busy)
            assert (tx == 1'b1) else $fatal(1, "SVA: UART line low while idle");
`endif
endmodule
