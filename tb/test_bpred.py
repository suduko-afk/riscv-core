"""Block test for rtl/bpred.v: a Python model of the same BTB + 2-bit counters
predicts every lookup; the RTL must agree on every cycle.
    make -C tb BLOCK=bpred [PARAMS="ENTRIES=4"]
"""
import os
import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge, Timer


def entries():
    for p in os.environ.get("PARAMS", "").split():
        if p.startswith("ENTRIES="):
            return int(p.split("=")[1])
    return 16


class Model:
    def __init__(self, n):
        self.n = n
        self.btb = {}                       # index -> [pc, target, counter]

    def lookup(self, pc):
        e = self.btb.get((pc >> 2) % self.n)
        if e and e[0] == pc and e[2] >= 2:
            return True, e[1]
        return False, None

    def update(self, pc, jump, taken, target):
        i = (pc >> 2) % self.n
        e = self.btb.get(i)
        hit = e is not None and e[0] == pc
        if taken:
            if hit:
                e[1] = target
                e[2] = min(3, e[2] + 1)
            else:
                self.btb[i] = [pc, target, 3 if jump else 2]
        elif hit:
            e[2] = max(0, e[2] - 1)


async def setup(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.rst.value = 1
    dut.upd_valid.value = 0
    dut.if_pc.value = 0
    dut.upd_pc.value = 0
    dut.upd_jump.value = 0
    dut.upd_taken.value = 0
    dut.upd_target.value = 0
    for _ in range(2):
        await RisingEdge(dut.clk)
    dut.rst.value = 0
    await FallingEdge(dut.clk)


async def check(dut, model, pc, what=""):
    dut.if_pc.value = pc
    await Timer(1, unit="ns")
    taken, target = model.lookup(pc)
    got = int(dut.pred_taken.value)
    assert got == taken, f"{what} pc={pc:#x}: predicted taken={got}, model says {taken}"
    if taken:
        assert int(dut.pred_target.value) == target, (
            f"{what} pc={pc:#x}: target {int(dut.pred_target.value):#x}, model {target:#x}")


async def update(dut, model, pc, jump, taken, target):
    dut.upd_valid.value = 1
    dut.upd_pc.value = pc
    dut.upd_jump.value = int(jump)
    dut.upd_taken.value = int(taken)
    dut.upd_target.value = target
    model.update(pc, jump, taken, target)
    await FallingEdge(dut.clk)
    dut.upd_valid.value = 0


@cocotb.test()
async def directed(dut):
    """The counter's four states, a jump, and two branches on the same index."""
    n = entries()
    m = Model(n)
    await setup(dut)
    b, t = 0x100, 0x40
    await check(dut, m, b, "cold BTB")                      # miss: not taken
    await update(dut, m, b, False, True, t)                 # allocate, counter 2
    await check(dut, m, b, "after 1 taken")
    assert int(dut.pred_taken.value) == 1
    await update(dut, m, b, False, False, 0)                # 1: not taken now
    await check(dut, m, b, "after taken, not taken")
    assert int(dut.pred_taken.value) == 0
    for _ in range(3):
        await update(dut, m, b, False, True, t)             # up to 3 (saturates)
    await update(dut, m, b, False, False, 0)                # 2: still taken
    await check(dut, m, b, "strongly taken, 1 not taken")
    assert int(dut.pred_taken.value) == 1
    j = 0x200
    await update(dut, m, j, True, True, 0x80)               # jump: counter 3
    await update(dut, m, j, False, False, 0)
    await check(dut, m, j, "jump")
    assert int(dut.pred_taken.value) == 1
    alias = b + 4 * n                                       # same index, other tag
    await check(dut, m, alias, "alias, before")
    assert int(dut.pred_taken.value) == 0
    await update(dut, m, alias, False, True, 0x300)         # replaces b's entry
    await check(dut, m, b, "replaced entry")
    assert int(dut.pred_taken.value) == 0


@cocotb.test()
async def random_stream(dut):
    """20,000 random lookups and updates over a small set of branch PCs, so
    entries alias, get replaced and move through every counter state."""
    n = entries()
    m = Model(n)
    rng = random.Random(1)
    await setup(dut)
    pcs = [4 * rng.randrange(0, 4 * n) for _ in range(3 * n)]
    bias = {pc: rng.choice([0.05, 0.5, 0.95]) for pc in pcs}
    jumps = set(rng.sample(pcs, n // 2))
    for i in range(20_000):
        await check(dut, m, rng.choice(pcs), f"step {i}")
        pc = rng.choice(pcs)
        jump = pc in jumps
        taken = jump or rng.random() < bias[pc]
        target = 4 * rng.randrange(0, 1 << 20) if rng.random() < 0.1 else (pc * 7) & 0xFFFC
        await update(dut, m, pc, jump, taken, target if taken else 0)
    dut._log.info(f"PASS: 20000 lookups match the model ({n} entries)")
