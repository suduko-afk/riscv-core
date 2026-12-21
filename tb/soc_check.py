"""Shared SoC test: run a program on the core and check it against the ISA model.

Every register write the core makes (pc, rd, value) must equal the model's,
in the same order. The first difference fails the test and names the
instruction. Every trap the core takes (pc, mcause) must equal the model's
too (stretch goal C); a core without CSRs (or a program without a trap
handler) must take none. Register writes whose value depends on timing
(cycle counters, time, mip: listed by the model in `nondet`) are compared by
pc and rd only. Used by test_soc_sc.py and test_soc_pipe.py.
"""
import json
import os
import sys
from pathlib import Path

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))
from iss import RV32I, Trap, format_trace, load_hex  # noqa: E402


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
    return f"pc={hx(pc)} x{rd} = " + hx(v)


def hex_path():
    p = cocotb.plusargs.get("HEX") or os.environ.get("HEX")
    assert p, "no program given: run with HEX=/abs/path/prog.hex"
    return Path(p)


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


def pipe_rf_write(core):
    """Pipelined cores write the register file in WB (rf_we includes stalls)."""
    rd = val(core.wb_rd)
    if val(core.rf_we) and rd != 0:
        return (val(core.wb_pc), rd, val(core.wb_value))
    return None


def pipe_events(core):
    """Per-cycle stall reasons of a pipelined core, for the CPI tables."""
    return {"load_use_stalls": val(core.lu_stall),       # 1 cycle each
            "taken_branches_jumps": val(core.flush),     # 2 cycles each
            "icache_stall_cycles": val(core.if_bubble),
            "dcache_stall_cycles": val(core.mem_busy),
            "late_redirect_kills": val(core.lr_kill),   # LATE_REDIRECT: +1 cycle per taken branch
            "muldiv_stall_cycles": val(core.md_wait)}   # MEXT: multiply 1 + MUL_PIPE, divide 34


async def run_and_compare(dut, rf_write, trap_pc, events=None, final_stats=None):
    """rf_write(core) -> (pc, rd, value) of the register write that lands at the
    next rising edge, or None. trap_pc(core) -> pc of a trapping instruction.
    events(core) -> {name: 0/1} for this cycle (e.g. stalls); counted for the
    CPI table and saved to sw/build/<prog>.<soc>[.<PARAMS>].perf.json.
    final_stats(dut) -> {name: number} read once at the end (e.g. cache counters)."""
    prog = hex_path()

    # 1. Run the golden model first: it gives the expected register writes.
    ref = RV32I(load_hex(prog))
    try:
        ref_result = ref.run(2_000_000)
    except Trap as e:
        assert False, f"the ISA model itself trapped, so the program is wrong: {e}"
    expected = ref.trace
    exp_traps = [(pc, cause) for pc, cause, _ in ref.traps]
    timeout = 20 * ref.count + 5000            # generous: slow memory, tiny caches
    timeout += 20_000 * len(ref.uart)          # each UART byte takes ~4,340 cycles

    # 2. Reset the core and run it, comparing every register write.
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.rst.value = 1
    for _ in range(3):
        await RisingEdge(dut.clk)
    dut.rst.value = 0

    core = dut.u_core
    got = []
    traps = []
    try:
        cause_sig = core.trap_cause             # cores with CSRs
    except AttributeError:
        cause_sig = None
    counts = {}
    for cycle in range(timeout):
        # Mid-cycle: all signals have settled, and the register write we
        # see now lands at the next rising edge.
        await FallingEdge(dut.clk)
        if val(dut.done):
            break
        if events:
            for name, on in events(core).items():
                counts[name] = counts.get(name, 0) + (1 if on else 0)
        if val(dut.trap) != 0:
            pc = trap_pc(core)
            cause = val(cause_sig) if cause_sig is not None else None
            k = len(traps)
            traps.append((pc, cause))
            want = exp_traps[k] if k < len(exp_traps) else None
            if want is None or pc != want[0] or (cause is not None and cause != want[1]):
                save_traces(prog, got, expected)
                c = "" if cause is None else f", mcause {cause:#x}"
                assert False, (f"trap #{k} at pc={hx(pc)}{c}: {disasm(prog, pc)}\n"
                               f"  model: " + (f"trap at pc={want[0]:#x}, mcause {want[1]:#x}"
                                              if want else "no more traps"))
        w = rf_write(core)
        if w is None:
            continue
        got.append(w)
        i = len(got) - 1
        exp = expected[i] if i < len(expected) else None
        if exp and i in ref.nondet and w[:2] == exp[:2]:
            continue                            # timing-dependent value: any is fine
        if w != exp:
            save_traces(prog, got, expected)
            assert False, (
                f"register write #{i} differs, at pc={hx(w[0])}: {disasm(prog, w[0])}\n"
                f"  core : {fmt(w)}\n"
                f"  model: {fmt(exp) if exp else 'no more writes'}\n"
                f"  full traces: {prog.with_suffix('.rtl.trace')} and .iss.trace")
    else:
        save_traces(prog, got, expected)
        assert False, f"timeout: no result after {timeout} cycles"

    # 3. Same number of writes, same result, and the program says PASS.
    save_traces(prog, got, expected)
    res = val(dut.result)
    assert len(got) == len(expected), (
        f"core made {len(got)} register writes, model made {len(expected)}")
    assert len(traps) == len(exp_traps), (
        f"core took {len(traps)} traps, model took {len(exp_traps)}")
    assert res == ref_result, f"core reported {hx(res)}, model reported {ref_result:#x}"
    assert res == 1, f"program reported FAIL: code / source line {res >> 1} (tohost={res:#x})"
    params = os.environ.get("PARAMS", "").strip()   # e.g. "ICACHE_BYTES=256 ..."
    perf = {"program": prog.stem, "soc": dut._name, "params": params,
            "instructions": ref.count, "cycles": cycle, **counts,
            **(final_stats(dut) if final_stats else {})}
    tag = "." + params.replace(" ", "_").replace("=", "-") if params else ""
    prog.with_name(f"{prog.stem}.{dut._name}{tag}.perf.json").write_text(json.dumps(perf) + "\n")
    dut._log.info(f"PASS: {len(got)} register writes match the ISA model; "
                  f"{ref.count} instructions in {cycle} cycles (CPI {cycle / ref.count:.2f})")
    return ref
