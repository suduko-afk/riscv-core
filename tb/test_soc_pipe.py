"""Pipelined SoC: run a program, check every register write against the ISA model.
Run: make -C tb BLOCK=soc_pipe HEX=/abs/path/prog.hex [HAZARD=0]"""
import cocotb
from soc_check import run_and_compare, val


def rf_write(core):
    # Register writes happen in WB, so watch the MEM/WB pipeline register.
    rd = val(core.wb_rd)
    if val(core.wb_valid) and val(core.wb_reg_we) and rd != 0:
        return (val(core.wb_pc), rd, val(core.wb_value))
    return None


def events(core):
    # Counted every cycle for the CPI table: a load-use stall costs 1 cycle,
    # a taken branch/jump (flush) costs 2.
    return {"load_use_stalls": val(core.load_use), "taken_branches_jumps": val(core.flush)}


@cocotb.test()
async def run_program(dut):
    await run_and_compare(dut, rf_write, lambda core: val(core.mem_pc), events)
