// RV32I decoder / control unit: purely combinational.
// Inputs are the instruction's opcode, funct3 and funct7 fields.
// Illegal or unsupported instructions (including ECALL/EBREAK for now)
// raise `illegal` and turn off every side effect.
// MEXT=1 also decodes the M extension (OP with funct7 = 0000001): is_muldiv
// tells the core to take the result from the multiply/divide unit. MEXT=0
// (the default, used by the single-cycle core) keeps those illegal.
module decoder #(
    parameter MEXT = 0
) (
    input  wire [6:0] opcode,
    input  wire [2:0] funct3,
    input  wire [6:0] funct7,
    output reg  [3:0] alu_op,     // same encoding as alu.v
    output reg  [1:0] a_sel,      // ALU operand A: rs1 / pc / zero
    output reg        b_imm,      // ALU operand B: 1 = immediate, 0 = rs2
    output reg        reg_we,     // write the register file
    output reg  [1:0] wb_sel,     // write-back data: alu / load data / pc+4
    output reg        mem_re,     // data memory read (load)
    output reg        mem_we,     // data memory write (store)
    output reg        is_branch,
    output reg        is_jal,
    output reg        is_jalr,
    output reg        is_muldiv,  // M extension: result comes from muldiv.v
    output wire       illegal
);
    localparam [6:0] OP_LOAD   = 7'b0000011;
    localparam [6:0] OP_MISC   = 7'b0001111;  // FENCE: treated as a no-op
    localparam [6:0] OP_IMM    = 7'b0010011;
    localparam [6:0] OP_AUIPC  = 7'b0010111;
    localparam [6:0] OP_STORE  = 7'b0100011;
    localparam [6:0] OP_REG    = 7'b0110011;
    localparam [6:0] OP_LUI    = 7'b0110111;
    localparam [6:0] OP_BRANCH = 7'b1100011;
    localparam [6:0] OP_JALR   = 7'b1100111;
    localparam [6:0] OP_JAL    = 7'b1101111;

    localparam [3:0] ALU_ADD  = 4'd0;
    localparam [3:0] ALU_SUB  = 4'd1;
    localparam [3:0] ALU_SLL  = 4'd2;
    localparam [3:0] ALU_SLT  = 4'd3;
    localparam [3:0] ALU_SLTU = 4'd4;
    localparam [3:0] ALU_XOR  = 4'd5;
    localparam [3:0] ALU_SRL  = 4'd6;
    localparam [3:0] ALU_SRA  = 4'd7;
    localparam [3:0] ALU_OR   = 4'd8;
    localparam [3:0] ALU_AND  = 4'd9;

    localparam [1:0] A_RS1 = 2'd0, A_PC = 2'd1, A_ZERO = 2'd2;
    localparam [1:0] WB_ALU = 2'd0, WB_MEM = 2'd1, WB_PC4 = 2'd2;

    reg bad;
    assign illegal = bad;

    always @(*) begin
        alu_op = ALU_ADD;  a_sel = A_RS1;  b_imm = 1'b0;
        reg_we = 1'b0;     wb_sel = WB_ALU;
        mem_re = 1'b0;     mem_we = 1'b0;
        is_branch = 1'b0;  is_jal = 1'b0;  is_jalr = 1'b0;
        is_muldiv = 1'b0;
        bad = 1'b0;

        case (opcode)
            OP_REG: begin
                reg_we = 1'b1;
                case (funct3)
                    3'b000:  alu_op = funct7[5] ? ALU_SUB : ALU_ADD;
                    3'b001:  alu_op = ALU_SLL;
                    3'b010:  alu_op = ALU_SLT;
                    3'b011:  alu_op = ALU_SLTU;
                    3'b100:  alu_op = ALU_XOR;
                    3'b101:  alu_op = funct7[5] ? ALU_SRA : ALU_SRL;
                    3'b110:  alu_op = ALU_OR;
                    default: alu_op = ALU_AND;
                endcase
                if (MEXT != 0 && funct7 == 7'b0000001)
                    is_muldiv = 1'b1;             // all 8 funct3 values are defined
                else if (funct3 == 3'b000 || funct3 == 3'b101)
                    bad = (funct7 != 7'b0000000) && (funct7 != 7'b0100000);
                else
                    bad = (funct7 != 7'b0000000);
            end

            OP_IMM: begin
                reg_we = 1'b1;
                b_imm  = 1'b1;
                case (funct3)
                    3'b000:  alu_op = ALU_ADD;
                    3'b001:  alu_op = ALU_SLL;
                    3'b010:  alu_op = ALU_SLT;
                    3'b011:  alu_op = ALU_SLTU;
                    3'b100:  alu_op = ALU_XOR;
                    3'b101:  alu_op = funct7[5] ? ALU_SRA : ALU_SRL;
                    3'b110:  alu_op = ALU_OR;
                    default: alu_op = ALU_AND;
                endcase
                // For shifts, funct7 is part of the encoding; otherwise it is
                // just upper immediate bits.
                if (funct3 == 3'b001)
                    bad = (funct7 != 7'b0000000);
                else if (funct3 == 3'b101)
                    bad = (funct7 != 7'b0000000) && (funct7 != 7'b0100000);
            end

            OP_LOAD: begin
                reg_we = 1'b1;  b_imm = 1'b1;
                mem_re = 1'b1;  wb_sel = WB_MEM;
                bad = (funct3 != 3'b000) && (funct3 != 3'b001) && (funct3 != 3'b010)
                   && (funct3 != 3'b100) && (funct3 != 3'b101);
            end

            OP_STORE: begin
                b_imm  = 1'b1;
                mem_we = 1'b1;
                bad = (funct3 != 3'b000) && (funct3 != 3'b001) && (funct3 != 3'b010);
            end

            OP_BRANCH: begin   // ALU computes the target: pc + imm
                a_sel = A_PC;  b_imm = 1'b1;
                is_branch = 1'b1;
                bad = (funct3 == 3'b010) || (funct3 == 3'b011);
            end

            OP_JAL: begin      // target = pc + imm, link = pc + 4
                a_sel = A_PC;  b_imm = 1'b1;
                reg_we = 1'b1; wb_sel = WB_PC4;
                is_jal = 1'b1;
            end

            OP_JALR: begin     // target = rs1 + imm, link = pc + 4
                b_imm = 1'b1;
                reg_we = 1'b1; wb_sel = WB_PC4;
                is_jalr = 1'b1;
                bad = (funct3 != 3'b000);
            end

            OP_LUI: begin      // 0 + imm
                a_sel = A_ZERO; b_imm = 1'b1; reg_we = 1'b1;
            end

            OP_AUIPC: begin    // pc + imm
                a_sel = A_PC;   b_imm = 1'b1; reg_we = 1'b1;
            end

            OP_MISC: bad = (funct3 != 3'b000);

            default: bad = 1'b1;
        endcase

        // An illegal instruction must change nothing.
        if (bad) begin
            alu_op = ALU_ADD;  a_sel = A_RS1;  b_imm = 1'b0;
            reg_we = 1'b0;     wb_sel = WB_ALU;
            mem_re = 1'b0;     mem_we = 1'b0;
            is_branch = 1'b0;  is_jal = 1'b0;  is_jalr = 1'b0;
            is_muldiv = 1'b0;
        end
    end
endmodule
