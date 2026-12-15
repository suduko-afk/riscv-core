// Load/store unit: purely combinational.
// Memory is organised as 32-bit words with byte-enable strobes.
//   Store side: places the store data in the right byte lanes and sets wstrb.
//   Load side:  picks the right byte/half out of the word, then sign- or
//               zero-extends it.
// A misaligned access raises `misaligned`; a misaligned store writes nothing
// and a misaligned load returns 0. funct3 follows the RISC-V encoding:
//   000 byte, 001 half, 010 word, 100 byte unsigned, 101 half unsigned.
module lsu (
    input  wire [2:0]  funct3,
    input  wire [1:0]  addr_lo,      // low two bits of the byte address
    input  wire [31:0] store_data,   // rs2
    output reg  [31:0] wdata,
    output reg  [3:0]  wstrb,
    input  wire [31:0] rdata,        // word read from memory
    output reg  [31:0] load_data,
    output wire        misaligned
);
    wire [1:0] size = funct3[1:0];
    assign misaligned = ((size == 2'd1) && addr_lo[0])
                     || ((size == 2'd2) && (addr_lo != 2'd0));

    // ---- store side ----
    always @(*) begin
        wdata = store_data;
        wstrb = 4'b0000;
        if (!misaligned && !funct3[2]) begin
            case (size)
                2'd0: begin
                    wdata = {4{store_data[7:0]}};
                    wstrb = 4'b0001 << addr_lo;
                end
                2'd1: begin
                    wdata = {2{store_data[15:0]}};
                    wstrb = addr_lo[1] ? 4'b1100 : 4'b0011;
                end
                2'd2: begin
                    wdata = store_data;
                    wstrb = 4'b1111;
                end
                default: wstrb = 4'b0000;
            endcase
        end
    end

    // ---- load side ----
    reg [7:0]  byte_v;
    reg [15:0] half_v;

    always @(*) begin
        case (addr_lo)
            2'd0:    byte_v = rdata[7:0];
            2'd1:    byte_v = rdata[15:8];
            2'd2:    byte_v = rdata[23:16];
            default: byte_v = rdata[31:24];
        endcase
        half_v = addr_lo[1] ? rdata[31:16] : rdata[15:0];

        load_data = 32'd0;
        if (!misaligned) begin
            case (funct3)
                3'b000:  load_data = {{24{byte_v[7]}}, byte_v};
                3'b001:  load_data = {{16{half_v[15]}}, half_v};
                3'b010:  load_data = rdata;
                3'b100:  load_data = {24'd0, byte_v};
                3'b101:  load_data = {16'd0, half_v};
                default: load_data = 32'd0;
            endcase
        end
    end
endmodule
