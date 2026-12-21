#!/bin/bash
# Synthesis + place-and-route for a Lattice ECP5 LFE5U-25F (CABGA256, speed 6),
# using Yosys and nextpnr from the OSS CAD Suite. No board needed.
# Usage: syn/synth.sh [core_pipe|core_sc] [target MHz, default 50] [PARAM=value ...]
#   e.g. syn/synth.sh core_pipe 50 LATE_REDIRECT=1      (SEED=2 syn/synth.sh ... for another seed)
# Results: syn/build/<core>[_<params>]/{yosys.log,pnr.log,report.json}; summary printed.
set -e
cd "$(dirname "$0")"
CORE=${1:-core_pipe}; MHZ=${2:-50}; SEED=${SEED:-1}; shift 2 2>/dev/null || shift $#
CHPARAM=""; NAME=$CORE
for p in "$@"; do                   # parameters of the core, e.g. LATE_REDIRECT=1
    CHPARAM="$CHPARAM chparam -set ${p%%=*} ${p#*=} $CORE;"; NAME="${NAME}_${p/=/-}"
done
case "$CORE" in                     # WRAP_FF = flip-flops in the wrapper, not the core
    core_pipe) TOP=core_ooc;    WRAP_FF=171 ;;
    core_sc)   TOP=core_sc_ooc; WRAP_FF=167 ;;
    *) echo "unknown core: $CORE"; exit 1 ;;
esac
OUT=build/$NAME; mkdir -p $OUT
SRC="../rtl/$CORE.v ../rtl/alu.v ../rtl/decoder.v ../rtl/immgen.v ../rtl/regfile.v ../rtl/branch_cmp.v ../rtl/lsu.v ../rtl/bpred.v ../rtl/muldiv.v ../rtl/csr.v $TOP.v"
echo "== $NAME: Yosys synthesis (synth_ecp5)"
yosys -q -l $OUT/yosys.log -p "read_verilog -sv $SRC; $CHPARAM synth_ecp5 -top $TOP -json $OUT/$TOP.json"
echo "== $NAME: nextpnr place and route, target $MHZ MHz"
nextpnr-ecp5 --25k --package CABGA256 --speed 6 --freq $MHZ --timing-allow-fail --seed $SEED \
    --lpf-allow-unconstrained \
    --json $OUT/$TOP.json --report $OUT/report.json > $OUT/pnr.log 2>&1 \
    || { tail -20 $OUT/pnr.log; exit 1; }
python3 ../tools/synth_report.py $OUT/report.json $NAME $WRAP_FF
