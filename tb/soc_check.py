"""Shared SoC test: run a program on the core and check it against the ISA model.

Every register write the core makes (pc, rd, value) must equal the model's,
in the same order. The first difference fails the test and names the
instruction. Every trap the core takes (pc, mcause) must equal the model's
too (stretch goal C); a core without CSRs (or a program without a trap
handler) must take none. The model runs in lock-step with the core (class
Lockstep): interrupts are injected where the core took them, and reads whose
value depends on timing (cycle counters, time, mip, mtime) take the core's
value. Used by test_soc_sc.py and test_soc_pipe.py.
"""
import json
import os
import sys
from pathlib import Path

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge, RisingEdge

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
            "dcache_stall_cycles": val(core.dmem_busy),
            "wfi_cycles": val(core.wfi_wait),           # ZICSR: WFI waiting for an interrupt
            "late_redirect_kills": val(core.lr_kill),   # LATE_REDIRECT: +1 cycle per taken branch
            "muldiv_stall_cycles": val(core.md_wait)}   # MEXT: multiply 1 + MUL_PIPE, divide 34


class Lockstep:
    """The ISA model, stepped along with the core (stretch goal C).

    The model runs only as far as the core has committed. Each register write
    of the core is matched with the model's next one; each trap the core takes
    is matched with the model's. An interrupt is injected into the model at
    the instruction where the core took it, and a timing-dependent read (cycle
    counters, time, mip, mtime) gets the core's value. Everything else must be
    equal: same instructions, same order, same values."""

    LIMIT = 100_000         # model steps allowed between two events of the core

    def __init__(self, prog):
        self.prog = prog
        self.m = RV32I(load_hex(prog), auto_irq=False)

    def _step(self):
        try:
            self.m.step()
        except Trap as e:
            assert False, f"the ISA model stopped, so the program is wrong: {e}"

    def _until(self, cond, what):
        for _ in range(self.LIMIT):
            if cond():
                return
            if self.m.tohost is not None:
                break
            self._step()
        assert cond(), f"the ISA model never got to {what} (pc {self.m.pc:#x})"

    def write(self, i, w):
        """The core's register write #i: returns the model's, after patching a
        timing-dependent value with the core's."""
        m = self.m
        if m.tohost is None:
            self._until(lambda: len(m.trace) > i or m.tohost is not None, f"register write #{i}")
        if len(m.trace) <= i:
            return None
        exp = m.trace[i]
        if i in m.nondet and w[:2] == exp[:2] and w[2] is not None and len(m.trace) == i + 1:
            m.patch(w[2])
            return m.trace[i]
        return exp

    def trap(self, k, pc, cause, n_writes):
        """The core's trap #k at pc: returns the model's (pc, mcause), or None."""
        m = self.m
        if cause is not None and cause >> 31:                   # interrupt
            self._until(lambda: m.pc == pc, f"the interrupted instruction at {pc:#x}")
            assert len(m.trace) == n_writes, (
                f"interrupt at pc={pc:#x}: the model made {len(m.trace)} register writes "
                f"before it, the core {n_writes}")
            try:
                m.interrupt(cause & 0x1F)
            except AssertionError as e:
                assert False, f"core took interrupt {cause:#x}: {e}"
        else:
            self._until(lambda: len(m.traps) > k or m.tohost is not None, f"trap #{k}")
        return m.traps[k][:2] if len(m.traps) > k else None

    def finish(self):
        self._until(lambda: self.m.tohost is not None, "the TOHOST store")
        return self.m


IRQ_ACK = 0x1000_3000


async def ext_irq_driver(dut, core, spec):
    """Drive the irq_ext pin: EXT_IRQ=seed:min:max raises it after a random
    delay of min..max cycles and drops it when the program stores to IRQ_ACK
    (0x1000_3000), then starts over. Without EXT_IRQ the pin stays low."""
    import random
    dut.irq_ext.value = 0
    if not spec:
        return
    seed, lo, hi = (int(x) for x in spec.split(":"))
    rng = random.Random(seed)
    while True:
        await ClockCycles(dut.clk, rng.randint(lo, hi))
        dut.irq_ext.value = 1
        while True:
            await FallingEdge(dut.clk)
            if val(core.dmem_wstrb) and val(core.dmem_addr) == IRQ_ACK:
                break
        await RisingEdge(dut.clk)
        dut.irq_ext.value = 0


async def run_and_compare(dut, rf_write, trap_pc, events=None, final_stats=None):
    """rf_write(core) -> (pc, rd, value) of the register write that lands at the
    next rising edge, or None. trap_pc(core) -> pc of a trapping instruction.
    events(core) -> {name: 0/1} for this cycle (e.g. stalls); counted for the
    CPI table and saved to sw/build/<prog>.<soc>[.<PARAMS>].perf.json.
    final_stats(dut) -> {name: number} read once at the end (e.g. cache counters)."""
    prog = hex_path()

    # 1. Run the model on its own once: it must not stop on an error (a bug in
    # the program), and its length sets the timeout. A program that waits for
    # external interrupts may not finish on its own: that is fine.
    ext = cocotb.plusargs.get("EXT_IRQ") or os.environ.get("EXT_IRQ")
    pre = RV32I(load_hex(prog))
    try:
        pre.run(2_000_000)
    except Trap as e:
        if "no TOHOST write" not in str(e):
            assert False, f"the ISA model itself trapped, so the program is wrong: {e}"
    timeout = 20 * pre.steps + 5000            # generous: slow memory, tiny caches
    timeout += 20_000 * len(pre.uart)          # each UART byte takes ~4,340 cycles
    if ext:
        timeout += 500_000
    ls = Lockstep(prog)
    expected = ls.m.trace                      # grows as the model steps

    # 2. Reset the core and run it, comparing every register write.
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.rst.value = 1
    for _ in range(3):
        await RisingEdge(dut.clk)
    dut.rst.value = 0

    core = dut.u_core
    try:
        dut.irq_ext                             # SoCs with interrupts have the pin
    except AttributeError:
        assert not ext, "this SoC has no irq_ext pin"
    else:
        cocotb.start_soon(ext_irq_driver(dut, core, ext))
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
        # The write in WB belongs to an older instruction than a trap in MEM.
        w = rf_write(core)
        if w is not None:
            got.append(w)
            i = len(got) - 1
            exp = ls.write(i, w)
            if w != exp:
                save_traces(prog, got, expected)
                assert False, (
                    f"register write #{i} differs, at pc={hx(w[0])}: {disasm(prog, w[0])}\n"
                    f"  core : {fmt(w)}\n"
                    f"  model: {fmt(exp) if exp else 'no more writes'}\n"
                    f"  full traces: {prog.with_suffix('.rtl.trace')} and .iss.trace")
        if val(dut.trap) != 0:
            pc = trap_pc(core)
            cause = val(cause_sig) if cause_sig is not None else None
            k = len(traps)
            traps.append((pc, cause))
            want = ls.trap(k, pc, cause, len(got))
            if want is None or pc != want[0] or (cause is not None and cause != want[1]):
                save_traces(prog, got, expected)
                c = "" if cause is None else f", mcause {cause:#x}"
                assert False, (f"trap #{k} at pc={hx(pc)}{c}: {disasm(prog, pc)}\n"
                               f"  model: " + (f"trap at pc={want[0]:#x}, mcause {want[1]:#x}"
                                              if want else "no more traps"))
    else:
        save_traces(prog, got, expected)
        last = ", ".join(f"{pc:#x}/{c:#x}" if c is not None else f"{pc:#x}"
                         for pc, c in traps[-4:])
        assert False, (f"timeout: no result after {timeout} cycles; {len(got)} register "
                       f"writes, {len(traps)} traps" + (f" (last: {last})" if traps else ""))

    # 3. Same number of writes and traps, same result, and the program says PASS.
    ref = ls.finish()
    ref_result = ref.tohost
    save_traces(prog, got, expected)
    res = val(dut.result)
    assert len(got) == len(expected), (
        f"core made {len(got)} register writes, model made {len(expected)}")
    assert len(traps) == len(ref.traps), (
        f"core took {len(traps)} traps, model took {len(ref.traps)}")
    assert res == ref_result, f"core reported {hx(res)}, model reported {ref_result:#x}"
    assert res == 1, f"program reported FAIL: code / source line {res >> 1} (tohost={res:#x})"
    params = os.environ.get("PARAMS", "").strip()   # e.g. "ICACHE_BYTES=256 ..."
    perf = {"program": prog.stem, "soc": dut._name, "params": params,
            "instructions": ref.count, "cycles": cycle, **counts,
            **(final_stats(dut) if final_stats else {})}
    tag = "." + params.replace(" ", "_").replace("=", "-") if params else ""
    prog.with_name(f"{prog.stem}.{dut._name}{tag}.perf.json").write_text(json.dumps(perf) + "\n")
    dut._log.info(f"PASS: {len(got)} register writes"
                  + (f" and {len(traps)} traps ({sum(c >> 31 for _, c in traps if c)} interrupts)"
                     if traps else "") + " match the ISA model; "
                  f"{ref.count} instructions in {cycle} cycles (CPI {cycle / ref.count:.2f})")
    return ref
