"""Block test for rtl/muldiv.v against the ISA model's muldiv() (tools/iss.py).
The test drives the unit the way the pipeline does: req held until ready,
ack sometimes late (memory stall), operands changing after the first cycle
(forwarding moves on), and sometimes the instruction cancelled mid-divide.
    make -C tb BLOCK=muldiv
"""
import random
import sys
from pathlib import Path

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge, Timer

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))
from iss import muldiv  # noqa: E402

NAMES = ["mul", "mulh", "mulhsu", "mulhu", "div", "divu", "rem", "remu"]
CORNER = [0, 1, 2, 3, 7, 0x7FFFFFFF, 0x80000000, 0x80000001, 0xFFFFFFFF, 0xFFFFFFFE, 0x55555555]


def operand(rng):
    r = rng.random()
    if r < 0.3:
        return rng.choice(CORNER)
    if r < 0.5:
        return rng.randrange(0, 1 << rng.randrange(1, 33))        # small and medium
    if r < 0.6:
        return (-rng.randrange(1, 1000)) & 0xFFFFFFFF             # small negative
    return rng.getrandbits(32)


async def setup(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.rst.value = 1
    dut.req.value = 0
    dut.ack.value = 0
    dut.funct3.value = 0
    dut.a.value = 0
    dut.b.value = 0
    for _ in range(2):
        await RisingEdge(dut.clk)
    dut.rst.value = 0
    await FallingEdge(dut.clk)


async def run_one(dut, rng, f3, a, b, ack_p=1.0, abort_p=0.0):
    """One instruction. Returns cycles until the result was taken, or None if aborted."""
    dut.req.value = 1
    dut.funct3.value = f3
    dut.a.value = a
    dut.b.value = b
    cycles = 0
    while True:
        await Timer(1, unit="ns")
        cycles += 1
        assert cycles < 100, f"{NAMES[f3]} {a:#x}, {b:#x}: no result after 100 cycles"
        if int(dut.ready.value):
            got, exp = int(dut.result.value), muldiv(f3, a, b)
            assert got == exp, (f"{NAMES[f3]} {a:#x}, {b:#x}: got {got:#x}, expected {exp:#x} "
                                f"(cycle {cycles})")
            take = rng.random() < ack_p
            dut.ack.value = int(take)
            await FallingEdge(dut.clk)
            dut.ack.value = 0
            if take:
                return cycles
        else:
            if cycles > 1 and rng.random() < abort_p:             # instruction cancelled
                dut.req.value = 0
                await FallingEdge(dut.clk)
                return None
            await FallingEdge(dut.clk)
        # after the first cycle the operand inputs no longer matter
        dut.a.value = rng.getrandbits(32)
        dut.b.value = rng.getrandbits(32)
        dut.funct3.value = rng.randrange(8)


@cocotb.test()
async def corners_and_latency(dut):
    """Every operation on every pair of corner values; checks the cycle counts."""
    rng = random.Random(1)
    await setup(dut)
    mul_cycles = 2 + int(dut.MUL_PIPE.value)
    for f3 in range(8):
        for a in CORNER:
            for b in CORNER:
                n = await run_one(dut, rng, f3, a, b)
                if f3 < 4:
                    assert n == mul_cycles, f"{NAMES[f3]} took {n} cycles, expected {mul_cycles}"
                elif b == 0 or (f3 in (4, 6) and a == 0x80000000 and b == 0xFFFFFFFF):
                    assert n == 3, f"{NAMES[f3]} special case took {n} cycles, expected 3"
                else:
                    assert n == 35, f"{NAMES[f3]} took {n} cycles, expected 35"
    dut._log.info(f"PASS: {8 * len(CORNER) ** 2} corner cases; "
                  f"multiply {mul_cycles} cycles, divide 35")


@cocotb.test()
async def random_pipeline_like(dut):
    """5,000 random instructions, back-to-back or with gaps, late acks and aborts."""
    rng = random.Random(2)
    await setup(dut)
    done = aborted = 0
    for _ in range(5000):
        if rng.random() < 0.3:                                    # a bubble between them
            dut.req.value = 0
            await FallingEdge(dut.clk)
        r = await run_one(dut, rng, rng.randrange(8), operand(rng), operand(rng),
                          ack_p=0.7, abort_p=0.005)
        if r is None:
            aborted += 1
        else:
            done += 1
    dut._log.info(f"PASS: {done} results match the model, {aborted} cancelled mid-way")
