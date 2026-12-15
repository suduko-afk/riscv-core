import cocotb
from cocotb.triggers import Timer

ADD, SUB, SLL, SLT, SLTU, XOR, SRL, SRA, OR, AND = range(10)
A_RS1, A_PC, A_ZERO = 0, 1, 2
WB_ALU, WB_MEM, WB_PC4 = 0, 1, 2

LOAD, MISC, IMM, AUIPC = 0b0000011, 0b0001111, 0b0010011, 0b0010111
STORE, REG, LUI = 0b0100011, 0b0110011, 0b0110111
BRANCH, JALR, JAL = 0b1100011, 0b1100111, 0b1101111

SIGNALS = ["alu_op", "a_sel", "b_imm", "reg_we", "wb_sel", "mem_re",
           "mem_we", "is_branch", "is_jal", "is_jalr", "illegal"]
SAFE = dict(alu_op=ADD, a_sel=A_RS1, b_imm=0, reg_we=0, wb_sel=WB_ALU,
            mem_re=0, mem_we=0, is_branch=0, is_jal=0, is_jalr=0, illegal=0)
ARITH = {0: ADD, 1: SLL, 2: SLT, 3: SLTU, 4: XOR, 5: SRL, 6: OR, 7: AND}


def ctl(**kw):
    d = dict(SAFE)
    d.update(kw)
    return d


def model(op, f3, f7):
    """Golden model of the decoder, written from the RISC-V spec tables."""
    illegal = dict(SAFE, illegal=1)
    if op == REG:
        if f3 in (0, 5):
            if f7 not in (0x00, 0x20):
                return illegal
        elif f7 != 0:
            return illegal
        alu = ARITH[f3]
        if f7 == 0x20:
            alu = SUB if f3 == 0 else SRA
        return ctl(alu_op=alu, reg_we=1)
    if op == IMM:
        if f3 == 1 and f7 != 0:
            return illegal
        if f3 == 5 and f7 not in (0x00, 0x20):
            return illegal
        alu = ARITH[f3]
        if f3 == 5 and f7 == 0x20:
            alu = SRA
        return ctl(alu_op=alu, b_imm=1, reg_we=1)
    if op == LOAD:
        if f3 not in (0, 1, 2, 4, 5):
            return illegal
        return ctl(b_imm=1, reg_we=1, wb_sel=WB_MEM, mem_re=1)
    if op == STORE:
        if f3 not in (0, 1, 2):
            return illegal
        return ctl(b_imm=1, mem_we=1)
    if op == BRANCH:
        if f3 in (2, 3):
            return illegal
        return ctl(a_sel=A_PC, b_imm=1, is_branch=1)
    if op == JAL:
        return ctl(a_sel=A_PC, b_imm=1, reg_we=1, wb_sel=WB_PC4, is_jal=1)
    if op == JALR:
        if f3 != 0:
            return illegal
        return ctl(b_imm=1, reg_we=1, wb_sel=WB_PC4, is_jalr=1)
    if op == LUI:
        return ctl(a_sel=A_ZERO, b_imm=1, reg_we=1)
    if op == AUIPC:
        return ctl(a_sel=A_PC, b_imm=1, reg_we=1)
    if op == MISC:
        return ctl() if f3 == 0 else illegal
    return illegal


async def apply(dut, op, f3, f7):
    dut.opcode.value = op
    dut.funct3.value = f3
    dut.funct7.value = f7
    await Timer(1, "ns")
    return {s: int(getattr(dut, s).value) for s in SIGNALS}


# Real instruction words (assembled by hand) with hand-written expectations.
DIRECTED = [
    ("add  x1,x2,x3",   0x003100B3, ctl(alu_op=ADD, reg_we=1)),
    ("sub  x1,x2,x3",   0x403100B3, ctl(alu_op=SUB, reg_we=1)),
    ("addi x1,x2,5",    0x00510093, ctl(alu_op=ADD, b_imm=1, reg_we=1)),
    ("srai x1,x2,3",    0x40315093, ctl(alu_op=SRA, b_imm=1, reg_we=1)),
    ("lw   x1,0(x2)",   0x00012083, ctl(b_imm=1, reg_we=1, wb_sel=WB_MEM, mem_re=1)),
    ("sw   x1,0(x2)",   0x00112023, ctl(b_imm=1, mem_we=1)),
    ("beq  x1,x2,8",    0x00208463, ctl(a_sel=A_PC, b_imm=1, is_branch=1)),
    ("jal  x1,8",       0x008000EF, ctl(a_sel=A_PC, b_imm=1, reg_we=1, wb_sel=WB_PC4, is_jal=1)),
    ("jalr x1,0(x2)",   0x000100E7, ctl(b_imm=1, reg_we=1, wb_sel=WB_PC4, is_jalr=1)),
    ("lui  x1,0x12345", 0x123450B7, ctl(a_sel=A_ZERO, b_imm=1, reg_we=1)),
    ("auipc x1,0",      0x00000097, ctl(a_sel=A_PC, b_imm=1, reg_we=1)),
    ("ecall",           0x00000073, ctl(illegal=1)),
]


@cocotb.test()
async def test_directed(dut):
    for name, word, exp in DIRECTED:
        got = await apply(dut, word & 0x7F, (word >> 12) & 7, word >> 25)
        assert got == exp, f"{name} ({word:#010x}): got {got}, expected {exp}"


@cocotb.test()
async def test_exhaustive(dut):
    """Every opcode x funct3 x funct7 combination (131,072 cases)."""
    for op in range(128):
        for f3 in range(8):
            for f7 in range(128):
                got = await apply(dut, op, f3, f7)
                exp = model(op, f3, f7)
                assert got == exp, (
                    f"opcode={op:07b} funct3={f3:03b} funct7={f7:07b}: "
                    f"got {got}, expected {exp}"
                )
                if got["illegal"]:  # an illegal instruction changes nothing
                    assert not (got["reg_we"] or got["mem_re"] or got["mem_we"]
                                or got["is_branch"] or got["is_jal"] or got["is_jalr"])
