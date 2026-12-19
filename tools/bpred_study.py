#!/usr/bin/env python3
"""Branch predictor study (stretch goal A, step 1): measure before building.

Runs each program on the ISA model, records every branch and jump, and
simulates predictors on that stream. Today the pipeline predicts "not taken"
and pays 2 cycles for every taken branch or jump (resolved in EX). With a
BTB + 2-bit counters in IF, a correct "taken" guess costs 0 cycles and a wrong
guess still costs 2. The estimated CPI starts from the measured soc_pipe cycles.
    python3 tools/bpred_study.py [--entries 8 16 32 64]
"""
import argparse
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
from iss import RV32I, load_hex  # noqa: E402

BUILD = ROOT / "sw" / "build"
PROGRAMS = ["hazards", "fib", "bench", "cachebench"]
PENALTY = 2


def control_flow(prog):
    """[(pc, kind, taken, target)] for every branch/jump, kind in B, JAL, JALR."""
    cpu = RV32I(load_hex(BUILD / f"{prog}.hex"))
    events = []
    while cpu.tohost is None:
        pc = cpu.pc
        op = int.from_bytes(cpu.mem[pc:pc + 4], "little") & 0x7F
        cpu.step()
        kind = {0x63: "B", 0x6F: "JAL", 0x67: "JALR"}.get(op)
        if kind:
            events.append((pc, kind, cpu.pc != pc + 4, cpu.pc))
    return cpu.count, events


def mispredicts(events, entries):
    """Direct-mapped BTB (tag = full pc) with a 2-bit counter per entry.
    Predict taken (to the stored target) on a hit with counter >= 2."""
    if entries == 0:                       # today: always not taken
        return sum(t for _, _, t, _ in events)
    btb = {}                               # index -> [pc, target, counter]
    bad = 0
    for pc, kind, taken, target in events:
        idx = (pc >> 2) % entries
        e = btb.get(idx)
        hit = e is not None and e[0] == pc
        pred_taken = hit and e[2] >= 2
        pred_target = e[1] if hit else None
        if pred_taken != taken or (taken and pred_target != target):
            bad += 1
        if taken:                          # allocate / update on taken only
            if not hit:
                btb[idx] = [pc, target, 3 if kind != "B" else 2]
            else:
                e[1] = target
                e[2] = min(3, e[2] + 1)
        elif hit:
            e[2] = max(0, e[2] - 1)
    return bad


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--entries", type=int, nargs="+", default=[8, 16, 32, 64])
    args = ap.parse_args()

    print("| Program | Instr | Branches (taken) | JAL | JALR | Today: penalty cycles | CPI |")
    print("|---|---:|---:|---:|---:|---:|---:|")
    rows = []
    for prog in PROGRAMS:
        n, ev = control_flow(prog)
        perf = json.loads((BUILD / f"{prog}.soc_pipe.perf.json").read_text())
        br = [e for e in ev if e[1] == "B"]
        today = mispredicts(ev, 0)
        print(f"| {prog} | {n} | {len(br)} ({sum(e[2] for e in br)}) | "
              f"{sum(e[1] == 'JAL' for e in ev)} | {sum(e[1] == 'JALR' for e in ev)} | "
              f"{PENALTY * today} | {perf['cycles'] / n:.2f} |")
        rows.append((prog, n, ev, perf["cycles"], today))

    print("\nEstimated with a BTB + 2-bit counters (mispredicts, accuracy, CPI):\n")
    print("| Program | " + " | ".join(f"{e} entries" for e in args.entries) + " |")
    print("|---|" + "---:|" * len(args.entries))
    for prog, n, ev, cycles, today in rows:
        cells = []
        for entries in args.entries:
            bad = mispredicts(ev, entries)
            cpi = (cycles - PENALTY * (today - bad)) / n
            cells.append(f"{bad} ({100 * (1 - bad / len(ev)):.0f}%) CPI {cpi:.2f}")
        print(f"| {prog} | " + " | ".join(cells) + " |")


if __name__ == "__main__":
    main()
