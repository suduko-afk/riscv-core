import random
import cocotb
from cocotb.triggers import Timer

XLEN = 32
MASK = (1 << XLEN) - 1
ADD, SUB, SLL, SLT, SLTU, XOR, SRL, SRA, OR, AND = range(10)


def to_signed(x):
    return x - (1 << XLEN) if x >> (XLEN - 1) else x


def model(op, a, b):
    """Golden model of the ALU."""
    sh = b & (XLEN - 1)
    if op == ADD:    r = a + b
    elif op == SUB:  r = a - b
    elif op == SLL:  r = a << sh
    elif op == SLT:  r = int(to_signed(a) < to_signed(b))
    elif op == SLTU: r = int(a < b)
    elif op == XOR:  r = a ^ b
    elif op == SRL:  r = a >> sh
    elif op == SRA:  r = to_signed(a) >> sh
    elif op == OR:   r = a | b
    elif op == AND:  r = a & b
    else:            r = 0
    return r & MASK


async def check(dut, op, a, b):
    dut.op.value = op
    dut.a.value = a
    dut.b.value = b
    await Timer(1, "ns")
    got = int(dut.y.value)
    exp = model(op, a, b)
    assert got == exp, (
        f"op={op} a={a:#010x} b={b:#010x}: got {got:#010x}, expected {exp:#010x}"
    )


@cocotb.test()
async def test_corner_cases(dut):
    vals = [0, 1, 2, 31, 32, 0x7FFFFFFF, 0x80000000, 0xFFFFFFFF, 0xDEADBEEF]
    for op in range(10):
        for a in vals:
            for b in vals:
                await check(dut, op, a, b)


@cocotb.test()
async def test_random(dut):
    random.seed(1)
    for _ in range(20000):
        await check(dut, random.randrange(10),
                    random.getrandbits(XLEN), random.getrandbits(XLEN))
