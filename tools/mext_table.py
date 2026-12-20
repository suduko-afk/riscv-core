#!/usr/bin/env python3
"""Stretch goal B: what the M extension is worth, measured. Saves docs/mext.md.

1. Speedup: builds sw/c/mbench.c twice from the same source, -march=rv32i
   (software multiply/divide from libgcc) and -march=rv32im (MUL/DIV
   instructions), for each kernel on its own and for all four together, and
   runs every build on soc_pipe (ideal memory).
2. Cost (with --synth): synthesizes core_pipe without the M unit and with each
   multiplier version (MUL_PIPE=0/1/2) for 3 seeds, and compares Fmax, area,
   the critical path and the run time of mbench (cycles / Fmax).
    python3 tools/mext_table.py [--synth] [--seeds 1 2 3]
Without --synth the synthesis section already in docs/mext.md is kept.
"""
import argparse
import json
import os
import re
import statistics
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BUILD = ROOT / "sw" / "build"
SRC = ROOT / "sw" / "c" / "mbench.c"
DOC = ROOT / "docs" / "mext.md"
SOC = "soc_pipe"
KERNELS = [(1, "matmul: 8x8 matrix multiply"),
           (2, "range: (x * n) >> 32"),
           (4, "utoa: print in decimal (/ and % by 10)"),
           (8, "gcd + signed averages (% and / by a variable)"),
           (15, "all four (mbench)")]
M_OPS = ["mul", "mulh", "mulhsu", "mulhu", "div", "divu", "rem", "remu"]
# (label, core parameters, program): MEXT=0 runs the rv32i build of mbench
SYNTH = [("RV32I only (`MEXT=0`)", "MEXT=0", "rv32i"),
         ("`MUL_PIPE=0`: product straight into EX/MEM (1 stall)", "MUL_PIPE=0", "rv32im"),
         ("`MUL_PIPE=1`: product registered (2 stalls)", "MUL_PIPE=1", "rv32im"),
         ("**`MUL_PIPE=2`: partial products registered (3 stalls, default)**", "MUL_PIPE=2",
          "rv32im")]
SYNTH_HEAD = "## Cost: synthesis"


def m_ops(name):
    """The M instructions the compiler actually used (from the disassembly)."""
    dis = (BUILD / f"{name}.dis").read_text()
    used = {m.group(1) for m in re.finditer(r"^\s+[0-9a-f]+:\s+[0-9a-f]{8}\s+(\w+)\s", dis, re.M)}
    return [op for op in M_OPS if op in used]


def build(name, march, mask):
    env = dict(os.environ, MARCH=march, OUT_NAME=name, CFLAGS=f"-DKERNELS={mask}")
    out = subprocess.run([str(ROOT / "sw" / "build_c.sh"), str(SRC)], env=env,
                         capture_output=True, text=True, check=True).stdout
    return int(re.search(r"text=(\d+)", out).group(1))


def run(name, params=""):
    hexf = BUILD / f"{name}.hex"
    cmd = ["make", "-C", str(ROOT / "tb"), f"BLOCK={SOC}", f"HEX={hexf}"]
    tag = ""
    if params:
        cmd.append(f"PARAMS={params}")
        tag = "." + params.replace(" ", "_").replace("=", "-")
    out = subprocess.run(cmd, capture_output=True, text=True).stdout
    assert "FAIL=0" in out, f"{name} {params} on {SOC} failed:\n{out[-2000:]}"
    perf_file = BUILD / f"{name}.{SOC}{tag}.perf.json"
    perf = json.loads(perf_file.read_text())
    perf_file.unlink()              # keep these out of tools/cpi_table.py
    return perf


def synth(params, seed):
    env = dict(os.environ, SEED=str(seed))
    r = subprocess.run([str(ROOT / "syn" / "synth.sh"), "core_pipe", "50", *params.split()],
                       capture_output=True, text=True, env=env)
    assert r.returncode == 0, r.stdout[-2000:] + r.stderr[-2000:]
    name = "core_pipe_" + params.replace(" ", "_").replace("=", "-")
    return json.loads((ROOT / "syn" / "build" / name / "summary.json").read_text())


def speedup_section():
    gcc = subprocess.run(["riscv64-unknown-elf-gcc", "--version"], capture_output=True,
                         text=True).stdout.splitlines()[0]
    rows = ["| Kernel | M instructions used | rv32i: instructions / cycles | "
            "rv32im: instructions / cycles | rv32im CPI | mul/div stall cycles | "
            "code size i / im (bytes) | Speedup |",
            "|---|---|---:|---:|---:|---:|---:|---:|"]
    share, utoa_divides = 0.0, False
    for mask, what in KERNELS:
        res = {}
        for march in ("rv32i", "rv32im"):
            name = f"mbench_k{mask}_{march}"
            size = build(name, march, mask)
            res[march] = (run(name), size)
            print(f"  {name}: {res[march][0]['cycles']} cycles", flush=True)
        (pi, si), (pm, sm) = res["rv32i"], res["rv32im"]
        ops = ", ".join(op.upper() for op in m_ops(f"mbench_k{mask}_rv32im"))
        if mask == 4:
            utoa_divides = "DIVU" in ops
        m = pm.get("muldiv_stall_cycles", 0)
        bold = "**" if mask == 15 else ""
        share = m / pm["cycles"]                    # the last row (all kernels) is used below
        rows.append(f"| {bold}{what}{bold} | {ops} | {pi['instructions']} / {pi['cycles']} | "
                    f"{pm['instructions']} / {pm['cycles']} | "
                    f"{pm['cycles'] / pm['instructions']:.2f} | "
                    f"{m} ({m / pm['cycles']:.0%}) | {si} / {sm} | "
                    f"{bold}{pi['cycles'] / pm['cycles']:.2f}x{bold} |")
    return (
        "## Speedup: the same C program with and without M\n\n"
        "The same C source (`sw/c/mbench.c`) is compiled with `-march=rv32i`, where GCC calls "
        "libgcc's software routines (`__mulsi3`, `__divsi3`, `__umodsi3`, ...) for every `*`, `/` "
        "and `%`, and with `-march=rv32im`, where it uses the instructions. Each kernel also runs "
        f"on its own (`-DKERNELS=<mask>`). Compiler: `{gcc}`. Core: `{SOC}` (ideal 1-cycle "
        "memory), default `MUL_PIPE=2`: multiply = 3 stall cycles, divide = 34. Every run is "
        "checked against the ISA model.\n\n"
        + "\n".join(rows) + "\n\n"
        "* CPI goes up with the M extension (a divide holds EX for 34 cycles), but the "
        "number of instructions falls much more, so the run time falls.\n"
        f"* In `mbench` the multiply/divide unit holds EX for {share:.0%} of all cycles, "
        "almost all of it in divides, so the divider is the next thing to speed up (2 bits per "
        "cycle, or an early exit when the dividend is small).\n"
        + ("* `utoa` divides by the constant 10, which a compiler can replace with "
           "MULHU + shift; this compiler keeps DIVU/REMU, so the kernel waits on the "
           "34-cycle divider (GCC 13 does this; newer GCC versions may use MULHU).\n"
           if utoa_divides else
           "* `utoa` divides by the constant 10: the compiler replaced the division "
           "with MULHU + shift, so it needs no divider (GCC 13 keeps DIVU/REMU "
           "and is much slower on this core).\n"))


def synth_section(seeds):
    for march in ("rv32i", "rv32im"):
        build(f"mbench_all_{march}", march, 15)
    rows = ["| Version | Fmax MHz, median (range) | LUT4 | Flip-flops | DSP 18x18 | "
            "mbench cycles | mbench run time (µs) | vs RV32I |",
            "|---|---:|---:|---:|---:|---:|---:|---:|"]
    paths, base, res = [], None, {}
    for label, params, march in SYNTH:
        runs = []
        for seed in seeds:
            runs.append(synth(params, seed))
            print(f"  {params} seed {seed}: {runs[-1]['fmax_mhz']:.1f} MHz", flush=True)
        f = [r["fmax_mhz"] for r in runs]
        med = statistics.median(f)
        s = min(runs, key=lambda x: abs(x["fmax_mhz"] - med))     # the median run
        cycles = run(f"mbench_all_{march}", params)["cycles"]
        us = cycles / med
        base = base or us
        res[params] = (med, us, "u_md" in json.dumps(s))   # muldiv on the critical path?
        rows.append(f"| {label} | {med:.1f} ({min(f):.1f}-{max(f):.1f}) | {s['luts']} | "
                    f"{s['ffs']} | {s.get('dsp', 0)} | {cycles} | {us:.0f} | "
                    f"{base / us:.2f}x |")
        paths.append(f"- **{params}**: {s['critical_ns']} ns, `{s['critical_from']}` -> "
                     + " -> ".join(f"`{n}`" for n in s["critical_nets"])
                     + f" -> `{s['critical_to']}`")
    gap = 1 - res["MUL_PIPE=2"][0] / res["MEXT=0"][0]      # Fmax lost to the M unit
    fastest = min((p for p in res if p != "MEXT=0"), key=lambda p: res[p][1])
    return (
        f"{SYNTH_HEAD} (`python3 tools/mext_table.py --synth`)\n\n"
        "`core_pipe` out of context on the ECP5-25F (`syn/synth.sh`), Fmax = median of "
        f"{len(seeds)} place-and-route seeds. Run time = `mbench` cycles on `{SOC}` / Fmax "
        "(the RV32I row runs the rv32i build, with software multiply/divide).\n\n"
        + "\n".join(rows) + "\n\n"
        "Critical path of the median run:\n\n" + "\n".join(paths) + "\n\n"
        "* `MUL_PIPE=0`: the 33 x 33 multiply (4 DSP blocks plus the adder chain that "
        "combines their outputs) feeds the EX/MEM register in the same cycle and becomes "
        "the critical path of the whole core.\n"
        "* `MUL_PIPE=1` registers the product, but the multiplier itself is still one long "
        "path (DSP blocks -> adder chain -> register), so Fmax improves only a little.\n"
        + "* `MUL_PIPE=2` registers the four 17 x 17 partial products (one DSP block each) and "
        "adds them in the next cycle: two short paths instead of one long one. Each multiply "
        f"costs 2 more stall cycles than `MUL_PIPE=0`, but Fmax is {res['MUL_PIPE=2'][0]:.1f} "
        f"instead of {res['MUL_PIPE=0'][0]:.1f} MHz, "
        + (f"within {gap:.0%} of the RV32I core's" if gap > 0.005 else
           "as high as the RV32I core's")
        + ("; the multiply/divide unit is still on the critical path.\n" if res["MUL_PIPE=2"][2]
           else "; the critical path is back in the core's own logic (forwarding into EX), "
                "not the multiplier. What is left of the cost is mostly the extra input on "
                "the EX result mux and the larger, more crowded placement.\n")
        + f"* Fastest `mbench` run: **{fastest}** ({res[fastest][1]:.0f} µs). Which version wins "
        "depends on how often the program multiplies: each multiply pays the extra stalls, "
        "every instruction gets the higher clock.\n")


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--synth", action="store_true", help="also run the synthesis comparison")
    ap.add_argument("--seeds", type=int, nargs="+", default=[1, 2, 3])
    args = ap.parse_args()

    if args.synth:
        synth_text = synth_section(args.seeds)
    else:
        old = DOC.read_text() if DOC.exists() else ""
        synth_text = old[old.index(SYNTH_HEAD):] if SYNTH_HEAD in old else ""
    text = ("# M extension (stretch goal B)\n\n"
            "Generated by `python3 tools/mext_table.py` (add `--synth` for the cost section).\n\n"
            + speedup_section() + ("\n" + synth_text if synth_text else ""))
    DOC.write_text(text)
    print(text)
    print(f"saved {DOC.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
