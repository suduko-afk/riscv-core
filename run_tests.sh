#!/bin/bash
# One command for everything:
#   1. lint every rtl/*.v (verilator -Wall)
#   2. run every block test (tb/test_<block>.py)
#   3. build every program (sw/tests/*.S, sw/c/*.c) and run it on each SoC,
#      checking every register write against the Python ISA model
#   4. run the NOP demos (sw/demo/*.S) on the pipeline with the hazard unit OFF
# Prints one line each and ends with ALL GREEN or SOMETHING FAILED.
cd "$(dirname "$0")"
SOCS="soc_sc soc_pipe soc_cache soc_top"
fail=0
strip() { sed 's/\x1b\[[0-9;]*m//g'; }

for f in rtl/*.v; do
    out=$(verilator --lint-only -Wall -Irtl -DASSERTIONS "$f" 2>&1 | grep -E "%Warning|%Error")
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
    res=$(make -C tb BLOCK=$3 HEX="$PWD/$2" "${@:4}" 2>&1 | strip)   # keeps "PARAMS=A=1 B=0" one word
    line=$(echo "$res" | grep "TESTS=" | tr -d '*' | awk '{print $1,$2,$3,$4}')
    cpi=$(echo "$res" | grep -oE "CPI [0-9.]+")
    printf "%-16s %-18s %s  %s\n" "$1" "$3 $4" "${line:-did not run}" "$cpi"
    echo "$res" | grep -o "UART: .*" | sed 's/^/                 /' 
    case "$line" in *"FAIL=0"*) ;; *)
        echo "$res" | grep -E "SVA|Error|differs|core :|model:|trap|timeout|UART|GPIO" | head -6; fail=1 ;; esac
}

mkdir -p sw/build
for s in sw/tests/*.S sw/c/*.c sw/io/*.c sw/demo/*.S; do
    [ -e "$s" ] || continue
    n=$(basename "${s%.*}")
    case "$s" in *.c) build=sw/build_c.sh; kind=c ;; *) build=sw/build.sh; kind=asm ;; esac
    if ! $build "$s" > "sw/build/$n.log" 2>&1; then
        echo "$kind $n: BUILD FAILED"; tail -5 "sw/build/$n.log"; fail=1; continue
    fi
    case "$s" in
        sw/demo/*) run "demo $n" "sw/build/$n.hex" soc_pipe HAZARD=0 ;;
        sw/io/*)   run "io $n" "sw/build/$n.hex" soc_top ;;    # needs the UART and GPIO
        *) for soc in $SOCS; do run "$kind $n" "sw/build/$n.hex" $soc; done ;;
    esac
done

# Phase 6 versions of the pipeline (non-default parameters) stay tested too.
for v in "FWD_REG=0" "LATE_REDIRECT=0" "BPRED=0 LATE_REDIRECT=0"; do
    for n in hazards fib bench; do
        [ -f "sw/build/$n.hex" ] && run "var $n" "sw/build/$n.hex" soc_pipe "PARAMS=$v"
    done
done
for n in wbuf bench; do                 # caches without the write buffer
    [ -f "sw/build/$n.hex" ] && run "var $n" "sw/build/$n.hex" soc_cache "PARAMS=WBUF_DEPTH=0"
done

# Official riscv-tests rv32ui suite on every SoC, checked against the ISA model.
# Skipped on purpose: fence_i (needs Zifencei) and ma_data (misaligned
# accesses trap by design, see docs/spec.md).
RVT=${RISCV_TESTS:-$HOME/riscv-tests}
if [ -d "$RVT/isa/rv32ui" ]; then
    rvtests=$(ls "$RVT"/isa/rv32ui/*.S | xargs -n1 basename | sed 's/\.S$//' | grep -vx -e fence_i -e ma_data)
    for t in $rvtests; do
        rm -f "sw/build/rv32ui-$t.hex"
        if ! sw/build_rvtest.sh "$t" > "sw/build/rv32ui-$t.log" 2>&1; then
            echo "rv32ui $t: BUILD FAILED"; tail -3 "sw/build/rv32ui-$t.log"; fail=1
        fi
    done
    for soc in $SOCS; do
        pass=0; total=0
        for t in $rvtests; do
            [ -f "sw/build/rv32ui-$t.hex" ] || continue
            total=$((total + 1)); rm -f tb/results.xml
            res=$(make -C tb BLOCK=$soc HEX="$PWD/sw/build/rv32ui-$t.hex" 2>&1 | strip)
            if echo "$res" | grep -q "FAIL=0"; then pass=$((pass + 1))
            else
                echo "rv32ui $t on $soc FAILED:"
                echo "$res" | grep -E "SVA|differs|core :|model:|trap|reported|timeout" | head -4; fail=1
            fi
        done
        printf "%-16s %-18s %s\n" "rv32ui suite" "$soc" "$pass/$total passed"
    done
else
    echo "rv32ui suite: SKIPPED ($RVT not found)"; fail=1
fi

if [ $fail -eq 0 ]; then echo "ALL GREEN"; else echo "SOMETHING FAILED"; fi
