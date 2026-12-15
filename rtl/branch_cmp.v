// Branch comparator: purely combinational.
// `taken` depends only on funct3 and the two operands; the top level
// combines it with is_branch from the decoder.
module branch_cmp (
    input  wire [31:0] a,
    input  wire [31:0] b,
    input  wire [2:0]  funct3,
    output reg         taken
);
    always @(*) begin
        case (funct3)
            3'b000:  taken = (a == b);                    // beq
            3'b001:  taken = (a != b);                    // bne
            3'b100:  taken = ($signed(a) <  $signed(b));  // blt
            3'b101:  taken = ($signed(a) >= $signed(b));  // bge
            3'b110:  taken = (a <  b);                    // bltu
            3'b111:  taken = (a >= b);                    // bgeu
            default: taken = 1'b0;
        endcase
    end
endmodule
