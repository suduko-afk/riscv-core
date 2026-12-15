import random
import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, Timer

XLEN = 32
MASK = (1 << XLEN) - 1


async def start(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.we.value = 0
    dut.waddr.value = 0
    dut.wdata.value = 0
    dut.raddr1.value = 0
    dut.raddr2.value = 0
    await Timer(1, "ns")
    # The DUT keeps its state between tests, so clear it first.
    for i in range(1, 32):
        dut.we.value = 1
        dut.waddr.value = i
        dut.wdata.value = 0
        await RisingEdge(dut.clk)
    dut.we.value = 0
    await Timer(1, "ns")
    return [0] * 32  # golden model: register contents


async def step(dut, regs, we=0, waddr=0, wdata=0, r1=0, r2=0):
    """Apply one cycle, check both read ports, then clock in the write."""
    dut.we.value = we
    dut.waddr.value = waddr
    dut.wdata.value = wdata
    dut.raddr1.value = r1
    dut.raddr2.value = r2
    await Timer(1, "ns")
    for name, port, r in (("rdata1", dut.rdata1, r1), ("rdata2", dut.rdata2, r2)):
        if r == 0:
            exp = 0
        elif we and waddr == r:
            exp = wdata          # write-through
        else:
            exp = regs[r]
        got = int(port.value)
        assert got == exp, (
            f"{name}: x{r} got {got:#010x}, expected {exp:#010x} "
            f"(we={we} waddr={waddr})"
        )
    await RisingEdge(dut.clk)
    if we and waddr != 0:        # model: x0 is never written
        regs[waddr] = wdata & MASK
    await Timer(1, "ns")


@cocotb.test()
async def test_x0_is_zero(dut):
    regs = await start(dut)
    await step(dut, regs, we=1, waddr=0, wdata=0xDEADBEEF, r1=0, r2=0)
    await step(dut, regs, r1=0, r2=0)


@cocotb.test()
async def test_write_then_read_all(dut):
    regs = await start(dut)
    random.seed(2)
    for i in range(1, 32):
        await step(dut, regs, we=1, waddr=i, wdata=random.getrandbits(XLEN))
    for i in range(1, 32):
        await step(dut, regs, r1=i, r2=(i * 7) % 32)


@cocotb.test()
async def test_same_cycle_write_through(dut):
    regs = await start(dut)
    await step(dut, regs, we=1, waddr=5, wdata=0x1234, r1=5, r2=5)
    await step(dut, regs, r1=5, r2=0)


@cocotb.test()
async def test_random(dut):
    regs = await start(dut)
    random.seed(3)
    for _ in range(20000):
        await step(
            dut, regs,
            we=random.randrange(2),
            waddr=random.randrange(32),
            wdata=random.getrandbits(XLEN),
            r1=random.randrange(32),
            r2=random.randrange(32),
        )
