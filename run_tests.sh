#!/bin/bash
# Lints rtl/*.v, runs every block test, then assembles and runs every
# program in sw/tests on the single-cycle SoC. One line each.
cd "$(dirname "$0")"
strip() { sed 's/\x1b\[[0-9;]*m//g'; }
fail=0
for f in rtl/*.v; do
  out=$(verilator --lint-only -Wall -y rtl "$f" 2>&1 | grep -E "%Warning|%Error")
  if [ -n "$out" ]; then echo "LINT FAIL  $f"; echo "$out"; fail=1
  else echo "lint ok    $f"; fi
done
for t in tb/test_*.py; do
  b=$(basename "$t" .py); b=${b#test_}
  [ "$b" = "soc_sc" ] && continue
  rm -f tb/results.xml
  line=$(make -C tb BLOCK=$b 2>&1 | strip | grep "TESTS=" | tr -d '*' | awk '{print $1,$2,$3,$4}')
  echo "test $b: ${line:-did not run}"
  case "$line" in *"FAIL=0"*) ;; *) fail=1 ;; esac
done
mkdir -p sw/build
for s in sw/tests/*.S; do
  n=$(basename "$s" .S)
  if ! sw/build.sh "$s" > "sw/build/$n.log" 2>&1; then
    echo "asm  $n: BUILD FAILED"; tail -5 "sw/build/$n.log"; fail=1; continue
  fi
  rm -f tb/results.xml
  res=$(make -C tb BLOCK=soc_sc HEX="$PWD/sw/build/$n.hex" 2>&1 | strip)
  line=$(echo "$res" | grep "TESTS=" | tr -d '*' | awk '{print $1,$2,$3,$4}')
  echo "asm  $n: ${line:-did not run}"
  case "$line" in *"FAIL=0"*) ;; *) echo "$res" | grep -E "Error|assert|FAIL at|pc=" | head -5; fail=1 ;; esac
done
for c in sw/c/*.c; do
    [ -e "$c" ] || continue
    n=$(basename "$c" .c)
    if ! sw/build_c.sh "$c" > "sw/build/$n.log" 2>&1; then
        echo "c    $n: BUILD FAILED"; tail -5 "sw/build/$n.log"; fail=1; continue
    fi
    rm -f tb/results.xml
    res=$(make -C tb BLOCK=soc_sc HEX="$PWD/sw/build/$n.hex" 2>&1 | strip)
    line=$(echo "$res" | grep "TESTS=" | tr -d '*' | awk '{print $1,$2,$3,$4}')
    echo "c    $n: ${line:-did not run}"
    case "$line" in *"FAIL=0"*) ;; *) echo "$res" | grep -E "Error|differs|core :|model:|pc=" | head -6; fail=1 ;; esac
done
if [ $fail -eq 0 ]; then echo "ALL GREEN"; else echo "SOMETHING FAILED"; fi
