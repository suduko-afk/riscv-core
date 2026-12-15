import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge

TIMEOUT_CYCLES = 50000


@cocotb.test()
async def run_program(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.rst.value = 1
    for _ in range(3):
        await RisingEdge(dut.clk)
    dut.rst.value = 0
    pc = 0
    for cycle in range(TIMEOUT_CYCLES):
        await RisingEdge(dut.clk)
        pc = int(dut.dbg_pc.value)
        assert int(dut.trap.value) == 0, (
            f"illegal instruction or misaligned access at pc={pc:#x} (cycle {cycle})")
        if int(dut.done.value):
            res = int(dut.result.value)
            assert res == 1, (
                f"program reported FAIL at source line {res >> 1} (tohost={res:#x})")
            dut._log.info(f"PASS after {cycle} cycles")
            return
    assert False, f"timeout: no result after {TIMEOUT_CYCLES} cycles (pc={pc:#x})"
