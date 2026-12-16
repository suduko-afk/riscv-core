#!/bin/bash
# One command for everything:
#   1. lint every rtl/*.v (verilator -Wall)
#   2. run every block test (tb/test_<block>.py)
#   3. build every program (sw/tests/*.S, sw/c/*.c) and run it on each SoC,
#      checking every register write against the Python ISA model
#   4. run the NOP demos (sw/demo/*.S) on the pipeline with the hazard unit OFF
# Prints one line each and ends with ALL GREEN or SOMETHING FAILED.
cd "$(dirname "$0")"
SOCS="soc_sc soc_pipe"
fail=0
strip() { sed 's/\x1b\[[0-9;]*m//g'; }

for f in rtl/*.v; do
    out=$(verilator --lint-only -Wall -Irtl "$f" 2>&1 | grep -E "%Warning|%Error")
    if [ -n "$out" ]; then echo "LINT FAIL $f"; echo "$out"; fail=1
    else echo "lint ok $f"; fi
done

for t in tb/test_*.py; do
    b=$(basename "$t" .py); b=${b#test_}
    case "$b" in soc_*) continue ;; esac          # SoCs need a program: see below
    rm -f tb/results.xml
    line=$(make -C tb BLOCK=$b 2>&1 | strip | grep "TESTS=" | tr -d '*' | awk '{print $1,$2,$3,$4}')
    echo "test $b: ${line:-did not run}"
    case "$line" in *"FAIL=0"*) ;; *) fail=1 ;; esac
done

# run <label> <hex> <soc> [make options]: one program on one SoC
run() {
    rm -f tb/results.xml
    res=$(make -C tb BLOCK=$3 HEX="$PWD/$2" $4 2>&1 | strip)
    line=$(echo "$res" | grep "TESTS=" | tr -d '*' | awk '{print $1,$2,$3,$4}')
    cpi=$(echo "$res" | grep -oE "CPI [0-9.]+")
    printf "%-16s %-18s %s  %s\n" "$1" "$3 $4" "${line:-did not run}" "$cpi"
    case "$line" in *"FAIL=0"*) ;; *)
        echo "$res" | grep -E "Error|differs|core :|model:|trap|timeout" | head -6; fail=1 ;; esac
}

mkdir -p sw/build
for s in sw/tests/*.S sw/c/*.c sw/demo/*.S; do
    [ -e "$s" ] || continue
    n=$(basename "${s%.*}")
    case "$s" in *.c) build=sw/build_c.sh; kind=c ;; *) build=sw/build.sh; kind=asm ;; esac
    if ! $build "$s" > "sw/build/$n.log" 2>&1; then
        echo "$kind $n: BUILD FAILED"; tail -5 "sw/build/$n.log"; fail=1; continue
    fi
    case "$s" in
        sw/demo/*) run "demo $n" "sw/build/$n.hex" soc_pipe HAZARD=0 ;;
        *) for soc in $SOCS; do run "$kind $n" "sw/build/$n.hex" $soc; done ;;
    esac
done

if [ $fail -eq 0 ]; then echo "ALL GREEN"; else echo "SOMETHING FAILED"; fi
