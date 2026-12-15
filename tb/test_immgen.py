import random
import cocotb
from cocotb.triggers import Timer

MASK = 0xFFFFFFFF

OP_LOAD, OP_IMM, OP_AUIPC, OP_STORE = 0b0000011, 0b0010011, 0b0010111, 0b0100011
OP_REG, OP_LUI, OP_BRANCH = 0b0110011, 0b0110111, 0b1100011
OP_JALR, OP_JAL = 0b1100111, 0b1101111


# Encoders: build a real instruction word from an immediate, following the
# RISC-V spec field by field. They are written independently of the RTL, so
# the test checks "encode, then decode, gives the same immediate back".
def enc_i(op, imm, rs1, rd, f3, **_):
    return ((imm & 0xFFF) << 20) | (rs1 << 15) | (f3 << 12) | (rd << 7) | op


def enc_s(op, imm, rs1, rs2, f3, **_):
    return (((imm >> 5) & 0x7F) << 25) | (rs2 << 20) | (rs1 << 15) \
        | (f3 << 12) | ((imm & 0x1F) << 7) | op


def enc_b(op, imm, rs1, rs2, f3, **_):
    return (((imm >> 12) & 1) << 31) | (((imm >> 5) & 0x3F) << 25) \
        | (rs2 << 20) | (rs1 << 15) | (f3 << 12) \
        | (((imm >> 1) & 0xF) << 8) | (((imm >> 11) & 1) << 7) | op


def enc_u(op, imm, rd, **_):
    return ((imm & 0xFFFFF) << 12) | (rd << 7) | op


def enc_j(op, imm, rd, **_):
    return (((imm >> 20) & 1) << 31) | (((imm >> 1) & 0x3FF) << 21) \
        | (((imm >> 11) & 1) << 20) | (((imm >> 12) & 0xFF) << 12) \
        | (rd << 7) | op


def signed_expect(v):
    return v & MASK


def upper_expect(v):
    return (v << 12) & MASK


# name, opcode, encoder, lowest, highest, step, expected-value function
CASES = [
    ("I  OP-IMM", OP_IMM,    enc_i, -2048,     2047,     1, signed_expect),
    ("I  LOAD",   OP_LOAD,   enc_i, -2048,     2047,     1, signed_expect),
    ("I  JALR",   OP_JALR,   enc_i, -2048,     2047,     1, signed_expect),
    ("S  STORE",  OP_STORE,  enc_s, -2048,     2047,     1, signed_expect),
    ("B  BRANCH", OP_BRANCH, enc_b, -4096,     4094,     2, signed_expect),
    ("U  LUI",    OP_LUI,    enc_u, 0,         0xFFFFF,  1, upper_expect),
    ("U  AUIPC",  OP_AUIPC,  enc_u, 0,         0xFFFFF,  1, upper_expect),
    ("J  JAL",    OP_JAL,    enc_j, -1048576,  1048574,  2, signed_expect),
]


def random_fields():
    return dict(rs1=random.randrange(32), rs2=random.randrange(32),
                rd=random.randrange(32), f3=random.randrange(8))


async def check(dut, instr, exp, what):
    dut.instr.value = instr
    await Timer(1, "ns")
    got = int(dut.imm.value)
    assert got == exp, (
        f"{what}: instr={instr:#010x} got {got:#010x}, expected {exp:#010x}"
    )


@cocotb.test()
async def test_corner_values(dut):
    random.seed(4)
    for name, op, enc, lo, hi, step, expect in CASES:
        corners = sorted({c for c in (lo, lo + step, -step, 0, step, hi - step, hi)
                          if lo <= c <= hi})
        for v in corners:
            for _ in range(8):  # other fields must not change the immediate
                await check(dut, enc(op, v, **random_fields()), expect(v),
                            f"{name} imm={v}")


@cocotb.test()
async def test_random_values(dut):
    random.seed(5)
    for name, op, enc, lo, hi, step, expect in CASES:
        n = (hi - lo) // step + 1
        for _ in range(5000):
            v = lo + step * random.randrange(n)
            await check(dut, enc(op, v, **random_fields()), expect(v),
                        f"{name} imm={v}")


@cocotb.test()
async def test_other_opcodes_give_zero(dut):
    random.seed(6)
    for op in (OP_REG, 0b1110011, 0b0001111, 0b0000000):
        for _ in range(1000):
            instr = (random.getrandbits(25) << 7) | op
            await check(dut, instr, 0, f"opcode {op:07b}")
