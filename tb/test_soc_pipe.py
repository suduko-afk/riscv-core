"""Pipelined SoC: run a program, check every register write against the ISA model.
Run: make -C tb BLOCK=soc_pipe HEX=/abs/path/prog.hex [HAZARD=0]"""
import cocotb
from soc_check import pipe_events, pipe_rf_write, run_and_compare, val


@cocotb.test()
async def run_program(dut):
    await run_and_compare(dut, pipe_rf_write, lambda core: val(core.mem_pc), pipe_events)
