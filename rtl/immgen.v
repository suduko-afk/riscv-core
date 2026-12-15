// RV32I immediate generator: purely combinational.
// Picks the immediate format from the opcode. Unused opcodes give 0.
module immgen (
    input  wire [31:0] instr,
    output reg  [31:0] imm
);
    localparam OP_LOAD   = 7'b0000011;
    localparam OP_IMM    = 7'b0010011;
    localparam OP_AUIPC  = 7'b0010111;
    localparam OP_STORE  = 7'b0100011;
    localparam OP_LUI    = 7'b0110111;
    localparam OP_BRANCH = 7'b1100011;
    localparam OP_JALR   = 7'b1100111;
    localparam OP_JAL    = 7'b1101111;

    always @(*) begin
        case (instr[6:0])
            // I-type: loads, ALU-immediate, JALR
            OP_LOAD, OP_IMM, OP_JALR:
                imm = {{20{instr[31]}}, instr[31:20]};
            // S-type: stores
            OP_STORE:
                imm = {{20{instr[31]}}, instr[31:25], instr[11:7]};
            // B-type: branches (bit 0 is always 0)
            OP_BRANCH:
                imm = {{19{instr[31]}}, instr[31], instr[7], instr[30:25], instr[11:8], 1'b0};
            // U-type: LUI, AUIPC
            OP_LUI, OP_AUIPC:
                imm = {instr[31:12], 12'b0};
            // J-type: JAL (bit 0 is always 0)
            OP_JAL:
                imm = {{11{instr[31]}}, instr[31], instr[19:12], instr[20], instr[30:21], 1'b0};
            default:
                imm = 32'd0;
        endcase
    end
endmodule
