// Single-cycle RV32I core (Phase 1). No memory inside: it exposes an
// instruction port and a data port.
module core_sc #(
    parameter [31:0] RESET_PC = 32'h0000_0000
) (
    input  wire        clk,
    input  wire        rst,
    output wire [31:0] imem_addr,
    input  wire [31:0] imem_rdata,
    output wire [31:0] dmem_addr,
    output wire [31:0] dmem_wdata,
    output wire [3:0]  dmem_wstrb,
    output wire        dmem_re,
    input  wire [31:0] dmem_rdata,
    output wire        trap          // illegal instruction or misaligned access
);
    reg  [31:0] pc;
    wire [31:0] instr = imem_rdata;
    assign imem_addr = pc;

    wire [4:0] rs1    = instr[19:15];
    wire [4:0] rs2    = instr[24:20];
    wire [4:0] rd     = instr[11:7];
    wire [2:0] funct3 = instr[14:12];
    wire [6:0] funct7 = instr[31:25];

    // ---- decode ----
    wire [3:0] alu_op;
    wire [1:0] a_sel, wb_sel;
    wire       b_imm, reg_we, mem_re, mem_we, is_branch, is_jal, is_jalr, illegal;
    /* verilator lint_off UNUSEDSIGNAL */
    wire       is_muldiv;           // always 0: the single-cycle core is RV32I only (MEXT=0)
    /* verilator lint_on UNUSEDSIGNAL */
    decoder u_dec (
        .opcode(instr[6:0]), .funct3(funct3), .funct7(funct7),
        .alu_op(alu_op), .a_sel(a_sel), .b_imm(b_imm), .reg_we(reg_we),
        .wb_sel(wb_sel), .mem_re(mem_re), .mem_we(mem_we),
        .is_branch(is_branch), .is_jal(is_jal), .is_jalr(is_jalr),
        .is_muldiv(is_muldiv), .illegal(illegal)
    );

    wire [31:0] imm;
    immgen u_imm (.instr(instr), .imm(imm));

    // ---- register file ----
    wire [31:0] rdata1, rdata2, wb_data;
    regfile #(.BYPASS(0)) u_rf (
        .clk(clk), .we(reg_we), .waddr(rd), .wdata(wb_data),
        .raddr1(rs1), .rdata1(rdata1), .raddr2(rs2), .rdata2(rdata2)
    );

    // ---- ALU ----
    reg [31:0] alu_a;
    always @(*) begin
        case (a_sel)
            2'd1:    alu_a = pc;
            2'd2:    alu_a = 32'd0;
            default: alu_a = rdata1;
        endcase
    end
    wire [31:0] alu_b = b_imm ? imm : rdata2;
    wire [31:0] alu_y;
    alu u_alu (.a(alu_a), .b(alu_b), .op(alu_op), .y(alu_y));

    // ---- branch ----
    wire taken;
    branch_cmp u_br (.a(rdata1), .b(rdata2), .funct3(funct3), .taken(taken));
    wire take_branch = is_branch & taken;

    // ---- data memory interface ----
    wire [31:0] lsu_wdata, load_data;
    wire [3:0]  lsu_wstrb;
    wire        misaligned;
    lsu u_lsu (
        .funct3(funct3), .addr_lo(alu_y[1:0]), .store_data(rdata2),
        .wdata(lsu_wdata), .wstrb(lsu_wstrb),
        .rdata(dmem_rdata), .load_data(load_data), .misaligned(misaligned)
    );
    assign dmem_addr  = alu_y;
    assign dmem_wdata = lsu_wdata;
    assign dmem_wstrb = mem_we ? lsu_wstrb : 4'b0000;
    assign dmem_re    = mem_re;

    assign trap = illegal | ((mem_re | mem_we) & misaligned);

    // ---- write-back and next PC ----
    wire [31:0] pc_plus4 = pc + 32'd4;
    assign wb_data = (wb_sel == 2'd1) ? load_data :
                     (wb_sel == 2'd2) ? pc_plus4  : alu_y;

    wire [31:0] jalr_target = {alu_y[31:1], 1'b0};
    wire [31:0] next_pc = (is_jal | take_branch) ? alu_y :
                          is_jalr                ? jalr_target : pc_plus4;

    always @(posedge clk) begin
        if (rst) pc <= RESET_PC;
        else     pc <= next_pc;
    end
endmodule
