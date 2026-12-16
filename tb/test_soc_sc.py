"""Runs a program on soc_sc and checks it against the Python ISA model.

Every register write the core makes (pc, rd, value) must equal the
model's, in the same order. The first difference fails the test and
names the instruction. Run: make -C tb BLOCK=soc_sc HEX=/abs/path/prog.hex
"""
import os
import sys
from pathlib import Path

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))
from iss import RV32I, Trap, format_trace, load_hex  # noqa: E402


def hex_path():
    p = cocotb.plusargs.get("HEX") or os.environ.get("HEX")
    assert p, "no program given: run with HEX=/abs/path/prog.hex"
    return Path(p)


def val(sig):
    """Signal value as an int, or None if it holds X or Z."""
    try:
        return int(sig.value)
    except ValueError:
        return None


def hx(v):
    return "X" if v is None else f"{v:#x}"


def fmt(w):
    pc, rd, v = w
    return f"pc={pc:#010x} x{rd} = " + ("X" if v is None else f"{v:#010x}")


def disasm(prog, pc):
    """The objdump line for pc, if a .dis file sits next to the .hex."""
    dis = prog.with_suffix(".dis")
    if pc is not None and dis.exists():
        for line in dis.read_text().splitlines():
            head, sep, rest = line.partition(":")
            head = head.strip()
            if sep and head and all(c in "0123456789abcdef" for c in head):
                if int(head, 16) == pc:
                    return " ".join(rest.split())
    return "?"


def save_traces(prog, got, expected):
    prog.with_suffix(".rtl.trace").write_text(
        "".join(f"{pc:08x} x{rd:02d} " + ("xxxxxxxx" if v is None else f"{v:08x}") + "\n"
                for pc, rd, v in got))
    prog.with_suffix(".iss.trace").write_text(format_trace(expected))


@cocotb.test()
async def run_program(dut):
    prog = hex_path()

    # 1. Run the golden model first: it gives the expected register writes.
    ref = RV32I(load_hex(prog))
    try:
        ref_result = ref.run(2_000_000)
    except Trap as e:
        assert False, f"the ISA model itself trapped, so the program is wrong: {e}"
    expected = ref.trace
    timeout = 4 * ref.count + 1000

    # 2. Reset the core and run it, comparing every register write.
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.rst.value = 1
    for _ in range(3):
        await RisingEdge(dut.clk)
    dut.rst.value = 0

    core = dut.u_core
    got = []
    pc = None
    for cycle in range(timeout):
        # Mid-cycle: the current instruction's signals have settled, and its
        # register write lands at the next rising edge.
        await FallingEdge(dut.clk)
        if val(dut.done):
            break
        pc = val(core.pc)
        assert val(dut.trap) == 0, (
            f"trap (illegal instruction or misaligned access) at pc={hx(pc)}: {disasm(prog, pc)}")
        rd = val(core.rd)
        if val(core.reg_we) and rd != 0:
            w = (pc, rd, val(core.wb_data))
            got.append(w)
            i = len(got) - 1
            exp = expected[i] if i < len(expected) else None
            if w != exp:
                save_traces(prog, got, expected)
                assert False, (
                    f"register write #{i} differs, at pc={hx(pc)}: {disasm(prog, pc)}\n"
                    f"  core : {fmt(w)}\n"
                    f"  model: {fmt(exp) if exp else 'no more writes'}\n"
                    f"  full traces: {prog.with_suffix('.rtl.trace')} and .iss.trace")
    else:
        save_traces(prog, got, expected)
        assert False, f"timeout: no result after {timeout} cycles (pc={hx(pc)})"

    # 3. Same number of writes, same result, and the program says PASS.
    save_traces(prog, got, expected)
    res = val(dut.result)
    assert len(got) == len(expected), (
        f"core made {len(got)} register writes, model made {len(expected)}")
    assert res == ref_result, f"core reported {hx(res)}, model reported {ref_result:#x}"
    assert res == 1, f"program reported FAIL: code / source line {res >> 1} (tohost={res:#x})"
    dut._log.info(f"PASS: {len(got)} register writes match the ISA model; "
                  f"{ref.count} instructions in {cycle} cycles (CPI {cycle / ref.count:.2f})")
