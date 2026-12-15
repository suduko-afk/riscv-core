#!/bin/bash
# Lints every rtl/*.v and runs every tb/test_*.py; prints one line each.
cd "$(dirname "$0")"
fail=0
for f in rtl/*.v; do
  out=$(verilator --lint-only -Wall "$f" 2>&1 | grep -E "%Warning|%Error")
  if [ -n "$out" ]; then echo "LINT FAIL  $f"; echo "$out"; fail=1
  else echo "lint ok    $f"; fi
done
for t in tb/test_*.py; do
  b=$(basename "$t" .py); b=${b#test_}
  line=$(make -C tb BLOCK=$b 2>&1 | sed 's/\x1b\[[0-9;]*m//g' | grep "TESTS=" | tr -d '*' | awk '{print $1,$2,$3,$4}')
  echo "test $b: ${line:-did not run}"
  case "$line" in *"FAIL=0"*) ;; *) fail=1 ;; esac
done
if [ $fail -eq 0 ]; then echo "ALL GREEN"; else echo "SOMETHING FAILED"; fi
