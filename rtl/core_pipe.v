// 5-stage pipelined RV32I core (Phase 3): IF -> ID -> EX -> MEM -> WB.
// Same ports and the same blocks as core_sc.
//
// Hazard handling (HAZARD_UNIT=1):
//   - forwarding into EX from MEM (EX/MEM register) and from WB (MEM/WB register)
//   - WB -> ID through the register file's same-cycle write-through (BYPASS=1)
//   - load-use: 1-cycle stall (hold PC and IF/ID, bubble into EX)
//   - taken branch / JAL / JALR: resolved in EX, the 2 younger instructions
//     in IF and ID are flushed (2-cycle penalty)
// HAZARD_UNIT=0 turns all of that off, to show what goes wrong without it.
module core_pipe #(
    parameter [31:0] RESET_PC    = 32'h0000_0000,
    parameter        HAZARD_UNIT = 1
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
    localparam HZ = (HAZARD_UNIT != 0);

    // =====================================================================
    // Pipeline registers (all written in the one always block at the end)
    // =====================================================================
    reg  [31:0] pc;
    // IF/ID
    reg         id_valid;
    reg  [31:0] id_pc, id_instr;
    // ID/EX
    reg         ex_valid;
    reg  [31:0] ex_pc, ex_rdata1, ex_rdata2, ex_imm;
    reg  [4:0]  ex_rs1, ex_rs2, ex_rd;
    reg  [2:0]  ex_funct3;
    reg  [3:0]  ex_alu_op;
    reg  [1:0]  ex_a_sel, ex_wb_sel;
    reg         ex_b_imm, ex_reg_we, ex_mem_re, ex_mem_we;
    reg         ex_is_branch, ex_is_jal, ex_is_jalr, ex_illegal;
    // EX/MEM
    reg         mem_valid;
    reg  [31:0] mem_alu_y, mem_result, mem_store_data;
    reg  [4:0]  mem_rd;
    reg  [2:0]  mem_funct3;
    reg  [1:0]  mem_wb_sel;
    reg         mem_reg_we, mem_mem_re, mem_mem_we, mem_illegal;
    // MEM/WB
    reg         wb_valid;
    reg  [31:0] wb_value;
    reg  [4:0]  wb_rd;
    reg         wb_reg_we;
    /* verilator lint_off UNUSEDSIGNAL */
    reg  [31:0] mem_pc, wb_pc;          // only for the testbench and debugging
    /* verilator lint_on UNUSEDSIGNAL */

    // =====================================================================
    // IF
    // =====================================================================
    assign imem_addr = pc;

    // =====================================================================
    // ID: decode, immediates, register read, load-use detection
    // =====================================================================
    wire [4:0] id_rs1 = id_instr[19:15];
    wire [4:0] id_rs2 = id_instr[24:20];
    wire [4:0] id_rd  = id_instr[11:7];
    wire [6:0] id_op  = id_instr[6:0];

    wire [3:0] d_alu_op;
    wire [1:0] d_a_sel, d_wb_sel;
    wire       d_b_imm, d_reg_we, d_mem_re, d_mem_we;
    wire       d_is_branch, d_is_jal, d_is_jalr, d_illegal;
    decoder u_dec (
        .opcode(id_op), .funct3(id_instr[14:12]), .funct7(id_instr[31:25]),
        .alu_op(d_alu_op), .a_sel(d_a_sel), .b_imm(d_b_imm), .reg_we(d_reg_we),
        .wb_sel(d_wb_sel), .mem_re(d_mem_re), .mem_we(d_mem_we),
        .is_branch(d_is_branch), .is_jal(d_is_jal), .is_jalr(d_is_jalr),
        .illegal(d_illegal)
    );

    wire [31:0] d_imm;
    immgen u_imm (.instr(id_instr), .imm(d_imm));

    wire        rf_we = wb_valid & wb_reg_we;
    wire [31:0] rf_rdata1, rf_rdata2;
    regfile #(.BYPASS(1)) u_rf (
        .clk(clk), .we(rf_we), .waddr(wb_rd), .wdata(wb_value),
        .raddr1(id_rs1), .rdata1(rf_rdata1), .raddr2(id_rs2), .rdata2(rf_rdata2)
    );

    // Which source registers this instruction really reads (avoids false stalls).
    wire uses_rs1 = !(id_op == 7'b0110111 || id_op == 7'b0010111 || id_op == 7'b1101111);
    wire uses_rs2 =   id_op == 7'b0110011 || id_op == 7'b0100011 || id_op == 7'b1100011;

    // Load in EX, and the instruction in ID needs its result: wait one cycle.
    wire load_use = HZ && id_valid && ex_valid && ex_mem_re && (ex_rd != 5'd0) &&
                    ((uses_rs1 && ex_rd == id_rs1) || (uses_rs2 && ex_rd == id_rs2));

    // =====================================================================
    // EX: forwarding, ALU, branch decision
    // =====================================================================
    // MEM-stage value that is ready now (loads are not: the load-use stall
    // guarantees no instruction in EX needs a load that is still in MEM).
    wire mem_fwd = HZ && mem_valid && mem_reg_we && (mem_rd != 5'd0) && (mem_wb_sel != 2'd1);
    wire wb_fwd  = HZ && wb_valid  && wb_reg_we  && (wb_rd  != 5'd0);

    reg [31:0] fwd_a, fwd_b;
    always @(*) begin
        if      (mem_fwd && mem_rd == ex_rs1) fwd_a = mem_result;   // newest value wins
        else if (wb_fwd  && wb_rd  == ex_rs1) fwd_a = wb_value;
        else                                  fwd_a = ex_rdata1;
        if      (mem_fwd && mem_rd == ex_rs2) fwd_b = mem_result;
        else if (wb_fwd  && wb_rd  == ex_rs2) fwd_b = wb_value;
        else                                  fwd_b = ex_rdata2;
    end

    reg [31:0] alu_a;
    always @(*) begin
        case (ex_a_sel)
            2'd1:    alu_a = ex_pc;
            2'd2:    alu_a = 32'd0;
            default: alu_a = fwd_a;
        endcase
    end
    wire [31:0] alu_b = ex_b_imm ? ex_imm : fwd_b;
    wire [31:0] alu_y;
    alu u_alu (.a(alu_a), .b(alu_b), .op(ex_alu_op), .y(alu_y));

    wire taken;
    branch_cmp u_br (.a(fwd_a), .b(fwd_b), .funct3(ex_funct3), .taken(taken));

    wire        redirect  = ex_valid && (ex_is_jal || ex_is_jalr || (ex_is_branch && taken));
    wire [31:0] ex_target = ex_is_jalr ? {alu_y[31:1], 1'b0} : alu_y;
    wire [31:0] ex_link   = ex_pc + 32'd4;
    wire [31:0] ex_result = (ex_wb_sel == 2'd2) ? ex_link : alu_y;   // value for rd (non-load)
    wire        flush     = HZ && redirect;

    // =====================================================================
    // MEM: data memory access
    // =====================================================================
    wire [31:0] lsu_wdata, load_data;
    wire [3:0]  lsu_wstrb;
    wire        misaligned;
    lsu u_lsu (
        .funct3(mem_funct3), .addr_lo(mem_alu_y[1:0]), .store_data(mem_store_data),
        .wdata(lsu_wdata), .wstrb(lsu_wstrb),
        .rdata(dmem_rdata), .load_data(load_data), .misaligned(misaligned)
    );
    assign dmem_addr  = mem_alu_y;
    assign dmem_wdata = lsu_wdata;
    assign dmem_wstrb = (mem_valid && mem_mem_we) ? lsu_wstrb : 4'b0000;
    assign dmem_re    = mem_valid && mem_mem_re;
    assign trap       = mem_valid && (mem_illegal || ((mem_mem_re || mem_mem_we) && misaligned));

    wire [31:0] mem_value = (mem_wb_sel == 2'd1) ? load_data : mem_result;

    // =====================================================================
    // Sequential: PC and the four pipeline registers
    // =====================================================================
    always @(posedge clk) begin
        if (rst) begin
            pc        <= RESET_PC;
            id_valid  <= 1'b0;
            ex_valid  <= 1'b0;
            mem_valid <= 1'b0;
            wb_valid  <= 1'b0;
        end else begin
            // ---- PC + IF/ID ----
            if (redirect) begin
                pc       <= ex_target;
                id_valid <= !HZ;            // flush (or, with no hazard unit, keep going)
                id_pc    <= pc;
                id_instr <= imem_rdata;
            end else if (!load_use) begin
                pc       <= pc + 32'd4;
                id_valid <= 1'b1;
                id_pc    <= pc;
                id_instr <= imem_rdata;
            end                             // load_use: hold PC and IF/ID

            // ---- ID/EX ----
            ex_valid     <= id_valid && !load_use && !flush;
            ex_pc        <= id_pc;
            ex_rs1       <= id_rs1;
            ex_rs2       <= id_rs2;
            ex_rd        <= id_rd;
            ex_rdata1    <= rf_rdata1;
            ex_rdata2    <= rf_rdata2;
            ex_imm       <= d_imm;
            ex_funct3    <= id_instr[14:12];
            ex_alu_op    <= d_alu_op;
            ex_a_sel     <= d_a_sel;
            ex_b_imm     <= d_b_imm;
            ex_wb_sel    <= d_wb_sel;
            ex_reg_we    <= d_reg_we;
            ex_mem_re    <= d_mem_re;
            ex_mem_we    <= d_mem_we;
            ex_is_branch <= d_is_branch;
            ex_is_jal    <= d_is_jal;
            ex_is_jalr   <= d_is_jalr;
            ex_illegal   <= d_illegal;

            // ---- EX/MEM ----
            mem_valid      <= ex_valid;
            mem_pc         <= ex_pc;
            mem_rd         <= ex_rd;
            mem_alu_y      <= alu_y;
            mem_result     <= ex_result;
            mem_store_data <= fwd_b;
            mem_funct3     <= ex_funct3;
            mem_wb_sel     <= ex_wb_sel;
            mem_reg_we     <= ex_reg_we;
            mem_mem_re     <= ex_mem_re;
            mem_mem_we     <= ex_mem_we;
            mem_illegal    <= ex_illegal;

            // ---- MEM/WB ----
            wb_valid  <= mem_valid;
            wb_pc     <= mem_pc;
            wb_rd     <= mem_rd;
            wb_reg_we <= mem_reg_we;
            wb_value  <= mem_value;
        end
    end

`ifdef ASSERTIONS
    // =====================================================================
    // Assertions: SystemVerilog immediate assertions, checked at every clock
    // edge in every simulation (the tb Makefile defines ASSERTIONS). A failure
    // stops the simulation with $fatal. p_* = the value one cycle earlier.
    // =====================================================================
    reg        p_ok, p_load_use, p_flush;
    reg [31:0] p_pc, p_id_pc, p_id_instr, p_target;
    always @(posedge clk) begin
        p_ok       <= !rst;
        p_load_use <= load_use;
        p_flush    <= flush;
        p_pc       <= pc;
        p_id_pc    <= id_pc;
        p_id_instr <= id_instr;
        p_target   <= ex_target;
    end

    always @(posedge clk) begin
        if (!rst) begin
            // x0 always reads as 0: from the register file (even while WB
            // writes x0 through the bypass) and through the forwarding muxes.
            if (id_valid) begin
                assert (id_rs1 != 5'd0 || rf_rdata1 == 32'd0)
                    else $fatal(1, "SVA: x0 read as %h (rs1, pc %h)", rf_rdata1, id_pc);
                assert (id_rs2 != 5'd0 || rf_rdata2 == 32'd0)
                    else $fatal(1, "SVA: x0 read as %h (rs2, pc %h)", rf_rdata2, id_pc);
            end
            if (ex_valid) begin
                assert (ex_rs1 != 5'd0 || fwd_a == 32'd0)
                    else $fatal(1, "SVA: x0 forwarded as %h (rs1, pc %h)", fwd_a, ex_pc);
                assert (ex_rs2 != 5'd0 || fwd_b == 32'd0)
                    else $fatal(1, "SVA: x0 forwarded as %h (rs2, pc %h)", fwd_b, ex_pc);
            end
            // A stall and a redirect never happen together (only one is in EX).
            assert (!(load_use && redirect))
                else $fatal(1, "SVA: load-use stall and redirect in the same cycle");
            // Bubbles have no side effects; fetch is always word-aligned.
            assert (mem_valid || (dmem_wstrb == 4'b0000 && !dmem_re))
                else $fatal(1, "SVA: memory access from a bubble");
            assert (wb_valid || !rf_we)
                else $fatal(1, "SVA: register write from a bubble");
            assert (pc[1:0] == 2'b00)
                else $fatal(1, "SVA: misaligned fetch address %h", pc);
        end
        if (!rst && p_ok) begin
            // A stalled stage holds its value, and a bubble goes into EX.
            if (p_load_use) begin
                assert (pc == p_pc && id_pc == p_id_pc && id_instr == p_id_instr)
                    else $fatal(1, "SVA: IF/ID changed during a load-use stall (pc %h)", p_id_pc);
                assert (!ex_valid)
                    else $fatal(1, "SVA: no bubble in EX after a load-use stall (pc %h)", p_id_pc);
            end
            // A taken branch/jump empties IF and ID and fetches its target next.
            if (p_flush) begin
                assert (!id_valid && !ex_valid)
                    else $fatal(1, "SVA: wrong-path instruction survived a flush");
                assert (pc == p_target)
                    else $fatal(1, "SVA: fetched %h after a jump to %h", pc, p_target);
            end
        end
    end
`endif
endmodule
