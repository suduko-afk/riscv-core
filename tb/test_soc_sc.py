"""Single-cycle SoC: run a program, check every register write against the ISA model.
Run: make -C tb BLOCK=soc_sc HEX=/abs/path/prog.hex"""
import cocotb
from soc_check import run_and_compare, val


def rf_write(core):
    # One instruction per cycle: the current instruction writes at the next edge.
    rd = val(core.rd)
    if val(core.reg_we) and rd != 0:
        return (val(core.pc), rd, val(core.wb_data))
    return None


@cocotb.test()
async def run_program(dut):
    await run_and_compare(dut, rf_write, lambda core: val(core.pc))
