#!/bin/bash
# Synthesis + place-and-route for a Lattice ECP5 LFE5U-25F (CABGA256, speed 6),
# using Yosys and nextpnr from the OSS CAD Suite. No board needed.
# Usage: syn/synth.sh [core_pipe|core_sc] [target MHz, default 50]
# Results: syn/build/<core>/{yosys.log,pnr.log,report.json}; summary printed.
set -e
cd "$(dirname "$0")"
CORE=${1:-core_pipe}; MHZ=${2:-50}
case "$CORE" in                     # WRAP_FF = flip-flops in the wrapper, not the core
    core_pipe) TOP=core_ooc;    WRAP_FF=171 ;;
    core_sc)   TOP=core_sc_ooc; WRAP_FF=167 ;;
    *) echo "unknown core: $CORE"; exit 1 ;;
esac
OUT=build/$CORE; mkdir -p $OUT
SRC="../rtl/$CORE.v ../rtl/alu.v ../rtl/decoder.v ../rtl/immgen.v ../rtl/regfile.v ../rtl/branch_cmp.v ../rtl/lsu.v $TOP.v"
echo "== $CORE: Yosys synthesis (synth_ecp5)"
yosys -q -l $OUT/yosys.log -p "read_verilog -sv $SRC; synth_ecp5 -top $TOP -json $OUT/$TOP.json"
echo "== $CORE: nextpnr place and route, target $MHZ MHz"
nextpnr-ecp5 --25k --package CABGA256 --speed 6 --freq $MHZ --timing-allow-fail --seed 1 \
    --lpf-allow-unconstrained \
    --json $OUT/$TOP.json --report $OUT/report.json > $OUT/pnr.log 2>&1 \
    || { tail -20 $OUT/pnr.log; exit 1; }
python3 ../tools/synth_report.py $OUT/report.json $CORE $WRAP_FF
