// 5-stage pipelined RV32I core (Phases 3-4): IF -> ID -> EX -> MEM -> WB.
// Same ports and the same blocks as core_sc.
//
// Hazard handling (HAZARD_UNIT=1):
//   - forwarding into EX from MEM (EX/MEM register) and from WB (MEM/WB register)
//   - WB -> ID through the register file's same-cycle write-through (BYPASS=1)
//   - load-use: 1-cycle stall (hold PC and IF/ID, bubble into EX)
//   - taken branch / JAL / JALR: resolved in EX, the 2 younger instructions
//     in IF and ID are flushed (2-cycle penalty)
// HAZARD_UNIT=0 turns all of that off, to show what goes wrong without it.
//
// LATE_REDIRECT=1 (the default since the branch predictor): the redirect decided in EX
// is registered and steers the PC one cycle later. This removes the longest
// path (forwarding -> branch compare -> PC and IF/ID enables) at the cost of
// a 3-cycle instead of 2-cycle redirect: the instruction that entered EX
// behind the branch is cancelled too. Phase 6 measured it as a loss (every
// taken branch paid); with BPRED only mispredictions pay, and it wins
// (docs/bpred.md).
//
// FWD_REG=1 (Phase 6 optimization, the default): the forwarding decision (which stage has
// the newest value of rs1/rs2) is made one cycle early in ID and stored in
// the ID/EX register, so EX only has a 3:1 mux in front of the ALU instead of
// register-number comparisons. Same behaviour, same CPI, shorter EX path.
//
// BPRED=1 (stretch goal A, the default): a 16-entry BTB with 2-bit counters
// (bpred.v) predicts branches and JALs in IF. A correct guess costs nothing; a
// wrong one is found in EX and costs the same 2 cycles as before. JALR is not
// predicted (it always redirects from EX). BPRED=0: always "not taken".
//
// MEXT=1 (stretch goal B, the default): the M extension. MUL/MULH/MULHSU/MULHU
// and DIV/DIVU/REM/REMU run in muldiv.v next to the ALU in EX. The
// instruction stays in EX until the unit is ready (multiply: 1 + MUL_PIPE
// stall cycles, 3 by default; divide: 34): PC, IF/ID and ID/EX hold, and bubbles go into MEM, so the
// older instructions drain normally. muldiv copies its operands in the first
// cycle, when the forwarding muxes are still correct for this instruction.
// The result then goes down the pipeline like an ALU result and is forwarded
// from MEM and WB as usual. MEXT=0: those encodings are illegal (RV32I).
//
// ZICSR=1 (stretch goal C, the default): CSRs and machine-mode traps
// (docs/spec.md). The commit point is MEM: exceptions found in ID (illegal,
// ECALL, EBREAK) or EX (jump to a misaligned target) travel with the
// instruction, and in MEM it either commits or traps, together with a
// misaligned load/store found there. A trap saves mepc/mcause/mtval in csr.v,
// flushes the younger instructions in IF, ID and EX and fetches from mtvec;
// the trapping instruction writes nothing. CSR instructions read and write in
// MEM; their result reaches the register file through WB like load data, so
// the next instruction waits one cycle if it needs it (the load-use stall).
// MRET also acts in MEM. ZICSR=0: SYSTEM instructions are illegal (RV32IM).
// Interrupts (software, timer, external: inputs from the CLINT and the SoC)
// are taken on the instruction in MEM in its first cycle there, before its
// memory request: it does not execute and mepc points at it. WFI waits in
// MEM (the whole pipeline holds, like a memory stall) until an interrupt is
// pending in mip & mie; the interrupt is then taken on the next instruction.
//
// Memory stalls (Phase 4, for caches; tie imem_ready/dmem_ready to 1 for
// plain RAM):
//   - imem_ready=0 (I-cache miss): PC holds, a bubble goes into ID
//   - dmem_req && !dmem_ready (D-cache miss or write-through store): the
//     whole pipeline freezes, including the register-file write
module core_pipe #(
    parameter [31:0] RESET_PC    = 32'h0000_0000,
    parameter        HAZARD_UNIT = 1,
    parameter        LATE_REDIRECT = 1,
    parameter        FWD_REG       = 1,
    parameter        BPRED         = 1,
    parameter        BTB_ENTRIES   = 16,
    parameter        MEXT          = 1,
    parameter        MUL_PIPE      = 2,     // MEXT: multiplier pipelining (muldiv.v); stalls = 1 + MUL_PIPE
    parameter        ZICSR         = 1
) (
    input  wire        clk,
    input  wire        rst,
    output wire [31:0] imem_addr,
    output wire        imem_req,      // IF takes an instruction this cycle
    input  wire        imem_ready,    // imem_rdata is valid (cache hit)
    input  wire [31:0] imem_rdata,
    output wire [31:0] dmem_addr,
    output wire [31:0] dmem_wdata,
    output wire [3:0]  dmem_wstrb,
    output wire        dmem_re,
    output wire        dmem_req,      // MEM stage has a load or store
    input  wire        dmem_ready,    // ...and it completes this cycle
    input  wire [31:0] dmem_rdata,
    output wire        trap,         // a trap is taken this cycle (the instruction in MEM)
    input  wire        irq_soft,     // ZICSR: interrupt sources (level, synchronous)
    input  wire        irq_timer,
    input  wire        irq_ext,
    input  wire [63:0] mtime         // the CLINT's timer, for the `time` CSR
);
    localparam HZ = (HAZARD_UNIT != 0);
    localparam LR = (LATE_REDIRECT != 0) && HZ;    // needs the hazard unit
    localparam FR = (FWD_REG != 0);
    localparam BP = (BPRED != 0) && HZ;            // needs the flush logic
    localparam MD = (MEXT != 0);
    localparam ZC = (ZICSR != 0);

    // =====================================================================
    // Pipeline registers (all written in the one always block at the end)
    // =====================================================================
    reg  [31:0] pc;
    // IF/ID
    reg         id_valid;
    reg  [31:0] id_pc, id_instr;
    reg         id_pred;                // IF predicted taken (BPRED)
    reg  [31:0] id_pred_target;
    // ID/EX
    reg         ex_valid;
    reg  [31:0] ex_pc, ex_rdata1, ex_rdata2, ex_imm;
    reg  [4:0]  ex_rs1, ex_rs2, ex_rd;
    reg  [2:0]  ex_funct3;
    reg  [3:0]  ex_alu_op;
    reg  [1:0]  ex_a_sel, ex_wb_sel;
    reg         ex_b_imm, ex_reg_we, ex_mem_re, ex_mem_we;
    reg         ex_is_branch, ex_is_jal, ex_is_jalr;
    reg         ex_exc;                                    // ZICSR: exception found in ID
    reg  [3:0]  ex_cause;                                  //   ...its mcause (mtval is in ex_imm)
    reg         ex_is_csr, ex_csr_wr, ex_is_mret, ex_is_wfi;  // ZICSR
    reg         ex_fa_mem, ex_fa_wb, ex_fb_mem, ex_fb_wb;  // FWD_REG: forwarding selects
    reg         ex_pred;                                   // BPRED: IF went to the target
    reg         ex_is_md;                                  // MEXT: multiply/divide
    reg         ex_stale;   // EX was held for muldiv while MEM/WB moved on: its
                            // FWD_REG selects are out of date (only for an assertion)
    /* verilator lint_off UNUSEDSIGNAL */
    reg  [31:0] ex_pred_target;                            // only for an assertion
    /* verilator lint_on UNUSEDSIGNAL */
    // EX/MEM
    reg         mem_valid;
    reg  [31:0] mem_alu_y, mem_result, mem_store_data;
    reg  [4:0]  mem_rd;
    reg  [2:0]  mem_funct3;
    reg  [1:0]  mem_wb_sel;
    reg         mem_reg_we, mem_mem_re, mem_mem_we;
    reg         mem_exc;                                   // ZICSR: exception found in ID or EX
    reg  [3:0]  mem_cause;
    reg  [31:0] mem_tval;
    reg         mem_is_csr, mem_csr_wr, mem_is_mret, mem_is_wfi;
    reg         mem_first;                                 // first cycle of this instruction in MEM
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

    // BPRED: guess the next PC from the BTB (else pc + 4).
    wire        bp_taken;
    wire [31:0] bp_target;
    wire        if_pred = BP && bp_taken;
    wire [31:0] if_next = if_pred ? bp_target : pc + 32'd4;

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
    wire       d_is_branch, d_is_jal, d_is_jalr, d_is_md, d_illegal;
    decoder #(.MEXT(MD)) u_dec (
        .opcode(id_op), .funct3(id_instr[14:12]), .funct7(id_instr[31:25]),
        .alu_op(d_alu_op), .a_sel(d_a_sel), .b_imm(d_b_imm), .reg_we(d_reg_we),
        .wb_sel(d_wb_sel), .mem_re(d_mem_re), .mem_we(d_mem_we),
        .is_branch(d_is_branch), .is_jal(d_is_jal), .is_jalr(d_is_jalr),
        .is_muldiv(d_is_md), .illegal(d_illegal)
    );

    wire [31:0] d_imm;
    immgen u_imm (.instr(id_instr), .imm(d_imm));

    // ZICSR: SYSTEM instructions (the decoder calls them illegal).
    wire [2:0]  id_f3     = id_instr[14:12];
    wire        id_sys    = ZC && id_op == 7'b1110011;
    wire        id_csr    = id_sys && id_f3 != 3'b000 && id_f3 != 3'b100;
    wire        id_ecall  = id_sys && id_instr == 32'h0000_0073;
    wire        id_ebreak = id_sys && id_instr == 32'h0010_0073;
    wire        id_mret   = id_sys && id_instr == 32'h3020_0073;
    wire        id_wfi    = id_sys && id_instr == 32'h1050_0073;
    // CSRRW always writes; CSRRS/CSRRC only with rs1 (or zimm) != 0
    wire        id_csr_wr = id_f3[1:0] == 2'b01 || id_rs1 != 5'd0;
    wire        csr_exists;
    wire        id_csr_ok = csr_exists && !(id_csr_wr && id_instr[31:30] == 2'b11);  // no write to read-only
    wire        id_bad    = id_sys ? !((id_csr && id_csr_ok) || id_ecall || id_ebreak || id_mret || id_wfi)
                                   : d_illegal;
    wire        id_exc    = id_bad || id_ecall || id_ebreak;
    wire [3:0]  id_cause  = id_bad ? 4'd2 : id_ecall ? 4'd11 : 4'd3;
    // The immediate slot carries mtval for an exception, the CSR number for a CSR op.
    wire [31:0] id_imm    = id_bad    ? id_instr :
                            id_ebreak ? id_pc :
                            id_sys    ? {{20{id_instr[31]}}, id_instr[31:20]} : d_imm;
    wire        id_csr_go = id_csr && id_csr_ok;

    wire        dmem_busy = dmem_req && !dmem_ready;  // D-side stall: freeze everything
    wire        wfi_wait;                             // ZICSR: WFI in MEM (defined there)
    wire        mem_busy = dmem_busy || wfi_wait;
    wire        rf_we    = wb_valid && wb_reg_we && !mem_busy;
    wire [31:0] rf_rdata1, rf_rdata2;
    regfile #(.BYPASS(1)) u_rf (
        .clk(clk), .we(rf_we), .waddr(wb_rd), .wdata(wb_value),
        .raddr1(id_rs1), .rdata1(rf_rdata1), .raddr2(id_rs2), .rdata2(rf_rdata2)
    );

    // Which source registers this instruction really reads (avoids false stalls).
    wire uses_rs1 = !(id_op == 7'b0110111 || id_op == 7'b0010111 || id_op == 7'b1101111);
    wire uses_rs2 =   id_op == 7'b0110011 || id_op == 7'b0100011 || id_op == 7'b1100011;

    // LATE_REDIRECT: a registered redirect is being applied this cycle, so the
    // instruction now in EX came in behind a taken branch: cancel it.
    reg         redirect_q;
    reg  [31:0] target_q;
    wire        kill_ex = LR && redirect_q;
    wire        exc_flush;              // ZICSR: trap or MRET in MEM (defined there)

    // Load (or CSR read: also ready only after MEM) in EX, and the instruction
    // in ID needs its result: wait one cycle.
    wire load_use = HZ && id_valid && ex_valid && !kill_ex && (ex_mem_re || ex_is_csr) && (ex_rd != 5'd0) &&
                    ((uses_rs1 && ex_rd == id_rs1) || (uses_rs2 && ex_rd == id_rs2));

    // =====================================================================
    // EX: forwarding, ALU, branch decision
    // =====================================================================
    // MEM-stage value that is ready now (loads are not: the load-use stall
    // guarantees no instruction in EX needs a load that is still in MEM).
    wire mem_fwd = HZ && mem_valid && mem_reg_we && (mem_rd != 5'd0) && (mem_wb_sel != 2'd1);
    wire wb_fwd  = HZ && wb_valid  && wb_reg_we  && (wb_rd  != 5'd0);

    // Forwarding selects, computed now (EX) or taken from ID/EX (FWD_REG=1).
    wire sel_a_mem = FR ? ex_fa_mem : (mem_fwd && mem_rd == ex_rs1);
    wire sel_a_wb  = FR ? ex_fa_wb  : (wb_fwd  && wb_rd  == ex_rs1);
    wire sel_b_mem = FR ? ex_fb_mem : (mem_fwd && mem_rd == ex_rs2);
    wire sel_b_wb  = FR ? ex_fb_wb  : (wb_fwd  && wb_rd  == ex_rs2);

    reg [31:0] fwd_a, fwd_b;
    always @(*) begin
        if      (sel_a_mem) fwd_a = mem_result;                     // newest value wins
        else if (sel_a_wb)  fwd_a = wb_value;
        else                fwd_a = ex_rdata1;
        if      (sel_b_mem) fwd_b = mem_result;
        else if (sel_b_wb)  fwd_b = wb_value;
        else                fwd_b = ex_rdata2;
    end

    // FWD_REG: decide in ID where the operands will come from next cycle. The
    // instruction now in EX will be in MEM, the one now in MEM will be in WB.
    wire nx_mem_fwd = HZ && ex_valid && !kill_ex && ex_reg_we && (ex_rd != 5'd0) && (ex_wb_sel != 2'd1);
    wire nx_wb_fwd  = HZ && mem_valid && mem_reg_we && (mem_rd != 5'd0);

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

    // MEXT: multiply/divide unit. req is held while the instruction is in EX;
    // it leaves EX (ack) when the result is ready and memory is not stalling.
    wire        md_req = MD && ex_valid && !kill_ex && ex_is_md;
    wire        md_ready;
    wire [31:0] md_result;
    generate if (MD) begin : g_md
        muldiv #(.MUL_PIPE(MUL_PIPE)) u_md (
            .clk(clk), .rst(rst), .req(md_req), .funct3(ex_funct3),
            .a(fwd_a), .b(fwd_b), .ack(md_ready && !mem_busy),
            .ready(md_ready), .result(md_result)
        );
    end else begin : g_no_md
        assign md_ready  = 1'b0;
        assign md_result = 32'd0;
    end endgenerate
    wire        md_stall = md_req && !md_ready;     // hold IF, ID and EX; bubble into MEM

    wire [31:0] ex_target   = ex_is_jalr ? {alu_y[31:1], 1'b0} : alu_y;

    wire taken;
    branch_cmp u_br (.a(fwd_a), .b(fwd_b), .funct3(ex_funct3), .taken(taken));

    // ex_taken: the PC really goes to ex_target. Without BPRED, IF always
    // guessed "not taken"; with it, IF guessed ex_pred (and for a branch or JAL
    // a BTB hit always holds this instruction's own, fixed target).
    wire        ex_jumps    = ex_is_jal || ex_is_jalr || (ex_is_branch && taken);
    // ZICSR: a jump to a target that is not 4-aligned traps (in MEM) instead of jumping.
    wire        ex_misfetch = ZC && ex_jumps && ex_target[1];
    wire        ex_taken    = ex_jumps && !ex_misfetch;
    wire        ex_guess    = BP && ex_pred;
    wire        ex_redirect = ex_valid && !kill_ex && (ex_taken != ex_guess);
    wire [31:0] ex_fix_pc   = ex_taken ? ex_target : ex_pc + 32'd4;   // where IF should be

    // BPRED: train the BTB with every branch and JAL as it leaves EX.
    // The update is registered (stretch goal C, step 4): it used to go straight
    // from EX (forwarding -> ALU -> target -> misaligned check) into the BTB's
    // write enable, the core's critical path. A branch now trains the BTB one
    // cycle later, which costs nothing measurable in CPI.
    reg         bp_upd_valid, bp_upd_jump, bp_upd_taken;
    reg  [31:0] bp_upd_pc, bp_upd_target;
    always @(posedge clk) begin
        bp_upd_valid  <= !rst && BP && ex_valid && !kill_ex && !mem_busy && !exc_flush &&
                         !ex_misfetch && (ex_is_branch || ex_is_jal);
        bp_upd_pc     <= ex_pc;
        bp_upd_jump   <= ex_is_jal;
        bp_upd_taken  <= ex_taken;
        bp_upd_target <= ex_target;
    end
    bpred #(.ENTRIES(BTB_ENTRIES)) u_bp (
        .clk(clk), .rst(rst),
        .if_pc(pc), .pred_taken(bp_taken), .pred_target(bp_target),
        .upd_valid(bp_upd_valid),
        .upd_pc(bp_upd_pc), .upd_jump(bp_upd_jump), .upd_taken(bp_upd_taken), .upd_target(bp_upd_target)
    );
    // What steers the PC this cycle: EX's decision now, or last cycle's (registered).
    wire        redirect    = LR ? redirect_q : ex_redirect;
    wire [31:0] redir_pc    = LR ? target_q   : ex_fix_pc;
    wire [31:0] ex_link   = ex_pc + 32'd4;
    wire [31:0] ex_result = ex_is_md          ? md_result :          // value for rd (non-load)
                            (ex_wb_sel == 2'd2) ? ex_link : alu_y;
    wire        flush     = HZ && redirect && !mem_busy;

    // Stall reasons, for the testbench's performance counters and the assertions.
    /* verilator lint_off UNUSEDSIGNAL */
    wire        lu_stall  = load_use && !mem_busy;
    wire        if_bubble = !imem_ready && imem_req && !redirect;
    wire        lr_kill   = kill_ex && ex_valid && !mem_busy;   // extra cycle of LATE_REDIRECT
    wire        md_wait   = md_stall && !mem_busy;               // a muldiv stall cycle
    /* verilator lint_on UNUSEDSIGNAL */
    assign      imem_req  = !mem_busy && !load_use && !md_stall;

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
    // A load/store goes to memory only if this instruction does not trap.
    wire        mem_misal = (mem_mem_re || mem_mem_we) && misaligned;
    wire        irq_take;                             // an interrupt, taken on this instruction
    wire        mem_go    = mem_valid && !mem_exc && !misaligned && !irq_take;
    assign dmem_addr  = mem_alu_y;
    assign dmem_wdata = lsu_wdata;
    assign dmem_wstrb = (mem_go && mem_mem_we) ? lsu_wstrb : 4'b0000;
    assign dmem_re    = mem_go && mem_mem_re;
    assign dmem_req   = mem_go && (mem_mem_re || mem_mem_we);

    // ---- commit point: trap, MRET, CSR access, instret (ZICSR) ----
    // A trapping instruction makes no memory request, so mem_busy is 0 then.
    wire        st_mie;                               // mstatus.MIE
    wire [31:0] mie_v, mip_v;
    wire [31:0] irq_en   = mip_v & mie_v;             // pending and enabled in mie
    wire        irq_any  = ZC && (irq_en != 32'd0);   // wakes WFI, even with MIE = 0
    wire [3:0]  irq_code = irq_en[11] ? 4'd11 : irq_en[3] ? 4'd3 : 4'd7;  // ext > soft > timer
    // irq_hold: after an MRET, one instruction commits before the next interrupt.
    // Without it, an interrupt that comes back faster than the pipeline refills
    // (an "interrupt storm") hits the same instruction again and again and the
    // program never moves (tb: EXT_IRQ=1:2:10 livelocked before this).
    reg         irq_hold;
    assign      irq_take = ZC && st_mie && irq_any && mem_valid && mem_first && !mem_is_wfi && !irq_hold;
    assign      wfi_wait = ZC && mem_valid && mem_is_wfi && !irq_any;
    wire        exc_take = mem_valid && (mem_exc || mem_misal) && !irq_take;
    wire        trap_take = exc_take || irq_take;
    wire [31:0] trap_cause = irq_take ? {1'b1, 27'd0, irq_code}
                                      : {28'd0, mem_exc ? mem_cause : (mem_mem_re ? 4'd4 : 4'd6)};
    wire [31:0] trap_tval  = irq_take ? 32'd0 :
                             mem_exc  ? mem_tval : mem_alu_y;   // misaligned: the address
    wire        mret_take = ZC && mem_valid && mem_is_mret && !irq_take;
    assign      exc_flush = trap_take || mret_take;           // redirect from MEM
    assign      trap      = trap_take;

    wire [31:0] csr_rdata, mepc;
    /* verilator lint_off UNUSEDSIGNAL */
    wire [31:0] mtvec;                  // bit 1 always reads 0
    /* verilator lint_on UNUSEDSIGNAL */
    wire        csr_we = ZC && mem_valid && mem_is_csr && mem_csr_wr && !trap_take;
    generate if (ZC) begin : g_csr
        csr u_csr (
            .clk(clk), .rst(rst),
            .addr(mem_alu_y[11:0]), .rdata(csr_rdata),
            .we(csr_we), .op(mem_funct3[1:0]), .src(mem_store_data),
            .chk_addr(id_instr[31:20]), .chk_ok(csr_exists),
            .trap(trap_take), .trap_pc(mem_pc), .trap_cause(trap_cause), .trap_tval(trap_tval),
            .mret(mret_take), .instret_inc(mem_valid && !trap_take && !mem_busy),
            .irq_soft(irq_soft), .irq_timer(irq_timer), .irq_ext(irq_ext), .mtime(mtime),
            .mtvec_o(mtvec), .mepc_o(mepc), .mstatus_mie(st_mie), .mie_o(mie_v), .mip_o(mip_v)
        );
    end else begin : g_no_csr
        assign csr_rdata  = 32'd0;
        assign mtvec      = 32'd0;
        assign mepc       = 32'd0;
        assign csr_exists = 1'b0;
        assign st_mie     = 1'b0;
        assign mie_v      = 32'd0;
        assign mip_v      = 32'd0;
    end endgenerate
    // mtvec MODE 1 (vectored): interrupts go to BASE + 4 x cause, exceptions to BASE
    wire [31:0] trap_vec = {mtvec[31:2], 2'b00} + ((irq_take && mtvec[0]) ? {26'd0, irq_code, 2'b00} : 32'd0);
    wire [31:0] exc_pc   = trap_take ? trap_vec : mepc;

    wire [31:0] mem_value = mem_is_csr ? csr_rdata :
                            (mem_wb_sel == 2'd1) ? load_data : mem_result;

    // =====================================================================
    // Sequential: PC and the four pipeline registers
    // =====================================================================
    always @(posedge clk) begin
        if (rst) begin
            pc        <= RESET_PC;
            redirect_q <= 1'b0;
            ex_stale  <= 1'b0;
            id_valid  <= 1'b0;
            ex_valid  <= 1'b0;
            mem_valid <= 1'b0;
            wb_valid  <= 1'b0;
            mem_first <= 1'b0;
            irq_hold  <= 1'b0;
        end else if (!mem_busy) begin       // mem_busy: every stage holds
            redirect_q <= LR && ex_redirect;  // only used when LATE_REDIRECT=1
            target_q   <= ex_fix_pc;
            // ---- PC + IF/ID ----
            if (redirect) begin
                pc       <= redir_pc;
                id_valid <= !HZ && imem_ready;  // flush (no hazard unit: keep going)
                id_pc    <= pc;
                id_instr <= imem_rdata;
            end else if (!load_use && !md_stall) begin
                if (imem_ready) begin
                    pc       <= if_next;
                    id_valid <= 1'b1;
                    id_pc    <= pc;
                    id_instr <= imem_rdata;
                    id_pred  <= if_pred;
                    id_pred_target <= bp_target;
                end else begin
                    id_valid <= 1'b0;       // I-cache miss: PC holds, bubble into ID
                end
            end                             // load_use, md_stall: hold PC and IF/ID

            // ---- ID/EX (md_stall: the multiply/divide stays in EX) ----
            ex_stale <= md_stall;
            if (!md_stall) begin
                ex_valid     <= id_valid && !load_use && !flush;
                ex_pc        <= id_pc;
                ex_rs1       <= id_rs1;
                ex_rs2       <= id_rs2;
                ex_rd        <= id_rd;
                ex_rdata1    <= rf_rdata1;
                ex_rdata2    <= rf_rdata2;
                ex_imm       <= id_imm;
                ex_funct3    <= id_instr[14:12];
                ex_alu_op    <= d_alu_op;                     // CSR: 0 + imm = the CSR number
                ex_a_sel     <= id_sys ? 2'd2 : d_a_sel;
                ex_b_imm     <= d_b_imm || id_sys;
                ex_wb_sel    <= id_csr_go ? 2'd1 : d_wb_sel;   // CSR value: like load data
                ex_reg_we    <= d_reg_we || id_csr_go;
                ex_mem_re    <= d_mem_re;
                ex_mem_we    <= d_mem_we;
                ex_is_branch <= d_is_branch;
                ex_is_jal    <= d_is_jal;
                ex_is_jalr   <= d_is_jalr;
                ex_exc       <= id_exc;
                ex_cause     <= id_cause;
                ex_is_csr    <= id_csr_go;
                ex_csr_wr    <= id_csr_wr;
                ex_is_mret   <= id_mret;
                ex_is_wfi    <= id_wfi;
                ex_pred      <= id_pred;
                ex_pred_target <= id_pred_target;
                ex_is_md     <= d_is_md;
                ex_fa_mem    <= nx_mem_fwd && ex_rd  == id_rs1;
                ex_fa_wb     <= nx_wb_fwd  && mem_rd == id_rs1;
                ex_fb_mem    <= nx_mem_fwd && ex_rd  == id_rs2;
                ex_fb_wb     <= nx_wb_fwd  && mem_rd == id_rs2;
            end

            // ---- EX/MEM ----
            mem_valid      <= ex_valid && !kill_ex && !md_stall;
            mem_pc         <= ex_pc;
            mem_rd         <= ex_rd;
            mem_alu_y      <= alu_y;
            mem_result     <= ex_result;
            // CSR source: zimm (CSRRxI) or rs1, else the store data (rs2)
            mem_store_data <= !ex_is_csr ? fwd_b : ex_funct3[2] ? {27'd0, ex_rs1} : fwd_a;
            mem_funct3     <= ex_funct3;
            mem_wb_sel     <= ex_wb_sel;
            mem_reg_we     <= ex_reg_we;
            mem_mem_re     <= ex_mem_re;
            mem_mem_we     <= ex_mem_we;
            mem_exc        <= ex_exc || ex_misfetch;
            mem_cause      <= ex_exc ? ex_cause : 4'd0;
            mem_tval       <= ex_misfetch ? ex_target : ex_imm;
            mem_is_csr     <= ex_is_csr;
            mem_csr_wr     <= ex_csr_wr;
            mem_is_mret    <= ex_is_mret;
            mem_is_wfi     <= ex_is_wfi;
            mem_first      <= 1'b1;

            // ---- MEM/WB ----
            wb_valid  <= mem_valid;
            wb_pc     <= mem_pc;
            wb_rd     <= mem_rd;
            wb_reg_we <= mem_reg_we && !trap_take;   // a trapping instruction writes nothing
            wb_value  <= mem_value;

            if (mret_take)
                irq_hold <= 1'b1;
            else if (mem_valid && !trap_take)
                irq_hold <= 1'b0;           // an instruction committed

            // ---- ZICSR: trap or MRET in MEM: flush IF, ID, EX; go to mtvec / mepc ----
            if (exc_flush) begin
                pc         <= exc_pc;
                id_valid   <= 1'b0;
                ex_valid   <= 1'b0;
                mem_valid  <= 1'b0;
                redirect_q <= 1'b0;
            end
        end else begin
            mem_first <= 1'b0;              // the instruction in MEM is still waiting
        end
    end

`ifdef ASSERTIONS
    // =====================================================================
    // Assertions: SystemVerilog immediate assertions, checked at every clock
    // edge in every simulation (the tb Makefile defines ASSERTIONS). A failure
    // stops the simulation with $fatal. p_* = the value one cycle earlier.
    // =====================================================================
    reg        p_ok, p_load_use, p_flush, p_mem_busy, p_if_bubble, p_lr_kill, p_md_wait;
    reg        p_exc_flush, p_trap;
    reg [31:0] p_exc_pc;
    reg        p_id_valid, p_ex_valid, p_mem_valid, p_wb_valid;
    reg [31:0] p_pc, p_id_pc, p_id_instr, p_target, p_ex_pc, p_mem_alu_y, p_wb_value;
    always @(posedge clk) begin
        p_ok        <= !rst;
        // (a trap or MRET in MEM overrides every other stall or redirect)
        p_load_use  <= lu_stall && !exc_flush;
        p_flush     <= flush && !exc_flush;
        p_mem_busy  <= mem_busy;
        p_if_bubble <= if_bubble && !load_use && !mem_busy && !exc_flush;
        p_lr_kill   <= lr_kill && !exc_flush;
        p_md_wait   <= md_wait && !exc_flush;
        p_exc_flush <= exc_flush;
        p_exc_pc    <= exc_pc;
        p_trap      <= trap_take;
        p_id_valid  <= id_valid;
        p_ex_valid  <= ex_valid;
        p_mem_valid <= mem_valid;
        p_wb_valid  <= wb_valid;
        p_ex_pc     <= ex_pc;
        p_mem_alu_y <= mem_alu_y;
        p_wb_value  <= wb_value;
        p_pc        <= pc;
        p_id_pc     <= id_pc;
        p_id_instr  <= id_instr;
        p_target    <= redir_pc;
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
            // FWD_REG: the selects decided in ID match what EX would decide now.
            if (FR && ex_valid && !ex_stale) begin
                assert (ex_fa_mem == (mem_fwd && mem_rd == ex_rs1) && ex_fa_wb == (wb_fwd && wb_rd == ex_rs1) &&
                        ex_fb_mem == (mem_fwd && mem_rd == ex_rs2) && ex_fb_wb == (wb_fwd && wb_rd == ex_rs2))
                    else $fatal(1, "SVA: precomputed forwarding select is wrong (pc %h)", ex_pc);
            end
            // BPRED: a correct "taken" guess went to the right address.
            if (BP && ex_valid && !kill_ex && ex_pred && ex_taken) begin
                assert (ex_pred_target == ex_target)
                    else $fatal(1, "SVA: predicted target %h, real target %h (pc %h)",
                                ex_pred_target, ex_target, ex_pc);
            end
            // A stall and a redirect never happen together (only one is in EX).
            assert (!(load_use && redirect))
                else $fatal(1, "SVA: load-use stall and redirect in the same cycle");
            // MEXT: a multiply/divide in EX is never a load and never redirects.
            assert (!(md_stall && (load_use || redirect)))
                else $fatal(1, "SVA: muldiv stall together with a load-use stall or redirect");
            assert (MD || !ex_valid || !ex_is_md)
                else $fatal(1, "SVA: muldiv instruction in EX with MEXT=0 (pc %h)", ex_pc);
            // Bubbles have no side effects; fetch is always word-aligned.
            assert (mem_valid || (dmem_wstrb == 4'b0000 && !dmem_re))
                else $fatal(1, "SVA: memory access from a bubble");
            assert (wb_valid || !rf_we)
                else $fatal(1, "SVA: register write from a bubble");
            assert (mem_valid || !dmem_req)
                else $fatal(1, "SVA: memory request from a bubble");
            assert (pc[1:0] == 2'b00)
                else $fatal(1, "SVA: misaligned fetch address %h", pc);
            // ZICSR: a trapping instruction touches neither memory nor a CSR, and
            // a trap or MRET never comes with a memory stall or a late redirect.
            if (trap_take) begin
                assert (!dmem_req && dmem_wstrb == 4'b0000 && !csr_we)
                    else $fatal(1, "SVA: trapping instruction accessed memory or a CSR (pc %h)", mem_pc);
            end
            // (an interrupt may cancel a mispredicted branch: it runs again after MRET)
            assert (!(exc_flush && mem_busy) && !((exc_take || mret_take) && redirect_q))
                else $fatal(1, "SVA: trap/MRET with a memory stall or a pending redirect (pc %h)", mem_pc);
            // An interrupt is only taken when enabled, and never on a WFI.
            if (irq_take) begin
                assert (st_mie && (mip_v & mie_v) != 32'd0 && !mem_is_wfi && mem_first)
                    else $fatal(1, "SVA: interrupt taken while disabled or on a WFI (pc %h)", mem_pc);
            end
        end
        if (!rst && p_ok) begin
            // A stalled stage holds its value, and a bubble goes into EX.
            if (p_load_use) begin
                assert (pc === p_pc && id_pc === p_id_pc && id_instr === p_id_instr)
                    else $fatal(1, "SVA: IF/ID changed during a load-use stall (pc %h)", p_id_pc);
                assert (!ex_valid)
                    else $fatal(1, "SVA: no bubble in EX after a load-use stall (pc %h)", p_id_pc);
            end
            // A D-side memory stall freezes every pipeline register.
            if (p_mem_busy) begin
                // === so that a register still holding X (nothing written yet) counts as held
                assert (pc === p_pc && id_pc === p_id_pc && id_instr === p_id_instr &&
                        ex_pc === p_ex_pc && mem_alu_y === p_mem_alu_y && wb_value === p_wb_value &&
                        id_valid === p_id_valid && ex_valid === p_ex_valid &&
                        mem_valid === p_mem_valid && wb_valid === p_wb_valid)
                    else $fatal(1, "SVA: pipeline moved during a memory stall (pc %h)", p_pc);
            end
            // An I-cache miss holds the PC and puts a bubble into ID.
            if (p_if_bubble) begin
                assert (pc == p_pc && !id_valid)
                    else $fatal(1, "SVA: I-cache miss did not hold the PC (pc %h)", p_pc);
            end
            // MEXT: while muldiv works, IF, ID and EX hold and a bubble goes into MEM.
            if (p_md_wait) begin
                assert (pc === p_pc && id_pc === p_id_pc && id_instr === p_id_instr &&
                        id_valid === p_id_valid && ex_pc === p_ex_pc && ex_valid)
                    else $fatal(1, "SVA: front of the pipeline moved during a muldiv stall (pc %h)", p_ex_pc);
                assert (!mem_valid)
                    else $fatal(1, "SVA: no bubble in MEM during a muldiv stall (pc %h)", p_ex_pc);
            end
            // ZICSR: after a trap or MRET, IF/ID/EX/MEM are empty, the PC is the
            // handler (or mepc), and the trapping instruction wrote no register.
            if (p_exc_flush) begin
                assert (!id_valid && !ex_valid && !mem_valid && pc == p_exc_pc)
                    else $fatal(1, "SVA: younger instruction survived a trap/MRET, or pc %h != %h", pc, p_exc_pc);
            end
            if (p_trap) begin
                assert (!(wb_valid && wb_reg_we))
                    else $fatal(1, "SVA: trapping instruction writes x%0d", wb_rd);
            end
            // LATE_REDIRECT: the instruction behind the branch never reaches MEM.
            if (p_lr_kill) begin
                assert (!mem_valid)
                    else $fatal(1, "SVA: wrong-path instruction in EX was not cancelled");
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
