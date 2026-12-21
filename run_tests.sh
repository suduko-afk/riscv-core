#!/bin/bash
# One command for everything:
#   1. lint every rtl/*.v (verilator -Wall)
#   2. run every block test (tb/test_<block>.py)
#   3. build every program (sw/tests/*.S, sw/c/*.c) and run it on each SoC,
#      checking every register write against the Python ISA model
#   4. run the NOP demos (sw/demo/*.S) on the pipeline with the hazard unit OFF
#   5. M extension: sw/mext/*.S and random streams (tools/gen_mrandom.py), built
#      for rv32im, on the pipelined SoCs (the single-cycle core is RV32I only)
#   6. the official riscv-tests: rv32ui on every SoC, rv32um on the pipelined ones
#   7. CSRs, traps and interrupts (stretch goal C): sw/csr/*.S, random programs
#      with random external interrupts (lock-step with the model), and the
#      official rv32mi tests, on the pipelined SoCs
# Prints one line each and ends with ALL GREEN or SOMETHING FAILED.
cd "$(dirname "$0")"
SOCS="soc_sc soc_pipe soc_cache soc_top"
MSOCS="soc_pipe soc_cache soc_top"            # SoCs with the M extension (MEXT=1)
MSEEDS="1 2 3"                                # random M-extension programs
ISEEDS="1 2 3"                                # random programs + random interrupts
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
for p in 0 1; do                                # the other multiplier versions (default 2)
    rm -f tb/results.xml
    line=$(make -C tb BLOCK=muldiv PARAMS=MUL_PIPE=$p 2>&1 | strip | grep "TESTS=" | tr -d '*' | awk '{print $1,$2,$3,$4}')
    echo "test muldiv MUL_PIPE=$p: ${line:-did not run}"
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
for seed in $MSEEDS; do
    python3 tools/gen_mrandom.py --seed "$seed" -o "sw/build/mrandom$seed.S"
done
for s in sw/tests/*.S sw/c/*.c sw/io/*.c sw/demo/*.S sw/mext/*.S sw/build/mrandom[0-9]*.S; do
    [ -e "$s" ] || continue
    n=$(basename "${s%.*}")
    case "$s" in *.c) build=sw/build_c.sh; kind=c ;; *) build=sw/build.sh; kind=asm ;; esac
    march=rv32i
    case "$s" in sw/mext/*|sw/build/mrandom[0-9]*) march=rv32im; kind=m ;; esac
    if ! MARCH=$march $build "$s" > "sw/build/$n.log" 2>&1; then
        echo "$kind $n: BUILD FAILED"; tail -5 "sw/build/$n.log"; fail=1; continue
    fi
    case "$s" in
        sw/demo/*) run "demo $n" "sw/build/$n.hex" soc_pipe HAZARD=0 ;;
        sw/io/*)   run "io $n" "sw/build/$n.hex" soc_top ;;    # needs the UART and GPIO
        sw/mext/*|sw/build/mrandom[0-9]*)
            for soc in $MSOCS; do run "$kind $n" "sw/build/$n.hex" $soc; done ;;
        *) for soc in $SOCS; do run "$kind $n" "sw/build/$n.hex" $soc; done ;;
    esac
done

# C programs that multiply and divide, built again for rv32im (stretch goal B):
# the rv32i build above uses libgcc's software routines, this one the M unit.
for s in sw/c/mbench.c; do
    n=$(basename "${s%.c}")_m
    if ! MARCH=rv32im OUT_NAME=$n sw/build_c.sh "$s" > "sw/build/$n.log" 2>&1; then
        echo "c $n: BUILD FAILED"; tail -5 "sw/build/$n.log"; fail=1; continue
    fi
    for soc in $MSOCS; do run "c $n" "sw/build/$n.hex" $soc; done
done

# Phase 6 versions of the pipeline (non-default parameters) stay tested too.
for v in "FWD_REG=0" "LATE_REDIRECT=0" "BPRED=0 LATE_REDIRECT=0"; do
    for n in hazards fib bench muldiv mrandom1; do
        [ -f "sw/build/$n.hex" ] && run "var $n" "sw/build/$n.hex" soc_pipe "PARAMS=$v"
    done
done
for v in "MUL_PIPE=0" "MUL_PIPE=1"; do  # the other multiplier versions
    for n in muldiv mrandom1; do
        [ -f "sw/build/$n.hex" ] && run "var $n" "sw/build/$n.hex" soc_pipe "PARAMS=$v"
    done
done
for n in hazards fib bench; do          # RV32I-only pipeline (no muldiv unit)
    [ -f "sw/build/$n.hex" ] && run "var $n" "sw/build/$n.hex" soc_pipe "PARAMS=MEXT=0"
done
for n in wbuf bench mrandom1; do        # caches without the write buffer: stores stall
    [ -f "sw/build/$n.hex" ] && run "var $n" "sw/build/$n.hex" soc_cache "PARAMS=WBUF_DEPTH=0"
done

# Official riscv-tests, checked against the ISA model:
#   rv32ui on every SoC; skipped on purpose: fence_i (needs Zifencei) and
#   ma_data (misaligned accesses trap by design, see docs/spec.md)
#   rv32um (M extension) on the pipelined SoCs
# suite <name> <march> <socs> [tests to skip]
RVT=${RISCV_TESTS:-$HOME/riscv-tests}
suite() {
    local name=$1 march=$2 socs=$3 skip=${4:-}
    if [ ! -d "$RVT/isa/$name" ]; then
        echo "$name suite: SKIPPED ($RVT not found)"; fail=1; return
    fi
    local tests t soc pass total res
    tests=$(ls "$RVT/isa/$name"/*.S | xargs -n1 basename | sed 's/\.S$//')
    for t in $skip; do tests=$(echo "$tests" | grep -vx "$t"); done
    for t in $tests; do
        rm -f "sw/build/$name-$t.hex"
        if ! SUITE=$name MARCH=$march sw/build_rvtest.sh "$t" > "sw/build/$name-$t.log" 2>&1; then
            echo "$name $t: BUILD FAILED"; tail -3 "sw/build/$name-$t.log"; fail=1
        fi
    done
    for soc in $socs; do
        pass=0; total=0
        for t in $tests; do
            [ -f "sw/build/$name-$t.hex" ] || continue
            total=$((total + 1)); rm -f tb/results.xml
            res=$(make -C tb BLOCK=$soc HEX="$PWD/sw/build/$name-$t.hex" 2>&1 | strip)
            if echo "$res" | grep -q "FAIL=0"; then pass=$((pass + 1))
            else
                echo "$name $t on $soc FAILED:"
                echo "$res" | grep -E "SVA|differs|core :|model:|trap|reported|timeout" | head -4; fail=1
            fi
        done
        printf "%-16s %-18s %s\n" "$name suite" "$soc" "$pass/$total passed"
    done
}
suite rv32ui rv32i  "$SOCS"  "fence_i ma_data"
suite rv32um rv32im "$MSOCS"

# Stretch goal C: CSRs, traps and interrupts on the pipelined SoCs (the
# single-cycle core has no CSRs). mirq<seed>: a random program (tools/
# gen_mrandom.py --irq) while the testbench raises irq_ext at random times.
for seed in $ISEEDS; do
    python3 tools/gen_mrandom.py --seed "$seed" --irq -o "sw/build/mirq$seed.S"
done
for s in sw/csr/*.S sw/build/mirq[0-9]*.S; do
    n=$(basename "${s%.S}")
    if ! MARCH=rv32im_zicsr sw/build.sh "$s" > "sw/build/$n.log" 2>&1; then
        echo "csr $n: BUILD FAILED"; tail -5 "sw/build/$n.log"; fail=1; continue
    fi
    case "$n" in
        mirq*) for soc in $MSOCS; do run "irq $n" "sw/build/$n.hex" $soc "EXT_IRQ=${n#mirq}:20:300"; done ;;
        *)     for soc in $MSOCS; do run "csr $n" "sw/build/$n.hex" $soc; done ;;
    esac
done
for v in "FWD_REG=0" "LATE_REDIRECT=0" "BPRED=0 LATE_REDIRECT=0" "MUL_PIPE=0"; do
    for n in traps irq; do
        [ -f "sw/build/$n.hex" ] && run "var $n" "sw/build/$n.hex" soc_pipe "PARAMS=$v"
    done
    [ -f sw/build/mirq1.hex ] && run "var mirq1" sw/build/mirq1.hex soc_pipe "PARAMS=$v" EXT_IRQ=1:20:300
done
for n in traps irq; do                  # stores wait for memory: interrupts meet stalls
    [ -f "sw/build/$n.hex" ] && run "var $n" "sw/build/$n.hex" soc_cache "PARAMS=WBUF_DEPTH=0"
done
[ -f sw/build/mirq1.hex ] && run "var mirq1" sw/build/mirq1.hex soc_cache "PARAMS=WBUF_DEPTH=0" EXT_IRQ=1:5:60
for soc in soc_pipe soc_cache; do       # interrupt storm: the pin comes back after 1-3 cycles
    [ -f sw/build/mirq3.hex ] && run "storm mirq3" sw/build/mirq3.hex $soc EXT_IRQ=3:1:3
done
for n in hazards fib bench mbench; do   # no CSRs at all (RV32IM only)
    [ -f "sw/build/$n.hex" ] && run "var $n" "sw/build/$n.hex" soc_pipe "PARAMS=ZICSR=0"
done
# skipped on purpose: breakpoint (needs debug triggers), pmpaddr (needs PMP)
suite rv32mi rv32im_zicsr "$MSOCS" "breakpoint pmpaddr"

if [ $fail -eq 0 ]; then echo "ALL GREEN"; else echo "SOMETHING FAILED"; fi
