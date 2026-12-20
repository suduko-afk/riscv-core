#!/usr/bin/env python3
"""Summarise a nextpnr --report JSON: Fmax, resources and the critical path.
    python3 tools/synth_report.py syn/build/core_pipe/report.json core_pipe 171
(the last number = flip-flops in the out-of-context wrapper, subtracted). Also writes syn/build/<core>/summary.json for the results table."""
import json
import re
import sys
from pathlib import Path


def clean(name):
    """u_core.ex_rdata2_TRELLIS_FF_Q_17 -> ex_rdata2 (readable signal names)."""
    name = re.sub(r"^u_core\.", "", name)
    name = re.sub(r"(_TRELLIS|_LUT4|_CCU2C|_L6MUX21|_PFUMX|_DPR16X4|\$).*", "", name)
    return re.sub(r"\[\d+\]$", "", name)


def main():
    rep, core = Path(sys.argv[1]), sys.argv[2]
    wrap_ff = int(sys.argv[3]) if len(sys.argv) > 3 else 0
    r = json.loads(rep.read_text())
    clk = next(k for k in r["fmax"] if "clk" in k)
    fmax = r["fmax"][clk]["achieved"]
    target = r["fmax"][clk]["constraint"]
    u = r["utilization"]
    used = lambda k: u.get(k, {}).get("used", 0)
    avail = lambda k: u.get(k, {}).get("available", 0)

    # the register-to-register critical path (clock domain to itself)
    path = next(p for p in r["critical_paths"] if p["from"] == p["to"])["path"]
    total = sum(s["delay"] for s in path)
    logic = sum(s["delay"] for s in path if s["type"] == "logic")
    levels = sum(1 for s in path if s["type"] == "logic")
    start = clean(path[0]["to"]["cell"])
    nets = []
    for s in path:
        if s["type"] == "routing":
            n = clean(s["net"])
            if n and (not nets or nets[-1] != n):
                nets.append(n)
    end = clean(path[-1]["to"]["cell"]) + "." + path[-1]["to"]["port"]

    print(f"Fmax          : {fmax:.1f} MHz   (target {target:.0f} MHz: "
          f"{'met' if fmax >= target else 'NOT met'})")
    print(f"LUT4 (logic)  : {used('TRELLIS_COMB')} / {avail('TRELLIS_COMB')}")
    print(f"Flip-flops    : {used('TRELLIS_FF') - wrap_ff} in the core "
          f"(+ {wrap_ff} in the test wrapper) / {avail('TRELLIS_FF')}")
    print(f"LUT RAM       : {used('TRELLIS_RAMW')} / {avail('TRELLIS_RAMW')}   (register file)")
    print(f"Block RAM     : {used('DP16KD')} / {avail('DP16KD')}")
    print(f"DSP (18x18)   : {used('MULT18X18D')} / {avail('MULT18X18D')}")
    print(f"Critical path : {total:.2f} ns = {logic:.2f} ns logic ({levels} levels) "
          f"+ {total - logic:.2f} ns routing")
    print(f"  from {start}")
    for n in nets:
        print(f"   -> {n}")
    print(f"  to   {end}")

    (rep.parent / "summary.json").write_text(json.dumps({
        "core": core, "fmax_mhz": round(fmax, 1), "target_mhz": target,
        "luts": used("TRELLIS_COMB"), "ffs": used("TRELLIS_FF") - wrap_ff,
        "lutram": used("TRELLIS_RAMW"), "bram": used("DP16KD"), "dsp": used("MULT18X18D"),
        "critical_ns": round(total, 2), "logic_levels": levels,
        "critical_from": start, "critical_to": end, "critical_nets": nets}, indent=1) + "\n")


if __name__ == "__main__":
    main()
