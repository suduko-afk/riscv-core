import random
import cocotb
from cocotb.triggers import Timer


def to_signed(x):
    return x - (1 << 32) if x >> 31 else x


def model(f3, a, b):
    sa, sb = to_signed(a), to_signed(b)
    return int({0: a == b, 1: a != b, 4: sa < sb, 5: sa >= sb,
                6: a < b, 7: a >= b}.get(f3, False))


async def check(dut, f3, a, b):
    dut.funct3.value = f3
    dut.a.value = a
    dut.b.value = b
    await Timer(1, "ns")
    got = int(dut.taken.value)
    exp = model(f3, a, b)
    assert got == exp, f"funct3={f3} a={a:#010x} b={b:#010x}: got {got}, expected {exp}"


@cocotb.test()
async def test_corner_cases(dut):
    vals = [0, 1, 2, 0x7FFFFFFF, 0x80000000, 0x80000001, 0xFFFFFFFE, 0xFFFFFFFF]
    for f3 in range(8):
        for a in vals:
            for b in vals:
                await check(dut, f3, a, b)


@cocotb.test()
async def test_random(dut):
    random.seed(7)
    for _ in range(20000):
        a = random.getrandbits(32)
        # Make equal operands and near-equal operands common.
        b = random.choice([a, a ^ 1, random.getrandbits(32)])
        await check(dut, random.randrange(8), a, b)
