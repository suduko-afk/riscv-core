#!/bin/bash
# Usage: sw/build_rvtest.sh add  ->  sw/build/rv32ui-add.{elf,bin,dis,hex}
# Builds one official riscv-tests test with our environment: sw/rvtest (no CSRs)
# for rv32ui/rv32um, sw/rvtest_m (machine mode, traps) for rv32mi.
# SUITE=rv32um MARCH=rv32im, SUITE=rv32mi MARCH=rv32im_zicsr
set -e
SW=$(dirname "$0"); OUT=$SW/build; P=riscv64-unknown-elf-
RVT=${RISCV_TESTS:-$HOME/riscv-tests}
S=${SUITE:-rv32ui}; n=$S-$1; mkdir -p "$OUT"
ENV=$SW/rvtest; case "$S" in *mi) ENV=$SW/rvtest_m ;; esac
${P}gcc -march=${MARCH:-rv32i} -mabi=ilp32 -nostdlib -nostartfiles -mno-relax \
    -Wl,--no-warn-rwx-segments -I "$ENV" -I "$RVT/isa/macros/scalar" \
    -T "$SW/link.ld" -o "$OUT/$n.elf" "$RVT/isa/$S/$1.S"
${P}objdump -d "$OUT/$n.elf" > "$OUT/$n.dis"
${P}objcopy -O binary "$OUT/$n.elf" "$OUT/$n.bin"
python3 -c '
import sys, struct
b = open(sys.argv[1], "rb").read(); b += bytes(-len(b) % 4)
for (w,) in struct.iter_unpack("<I", b): print(f"{w:08x}")
' "$OUT/$n.bin" > "$OUT/$n.hex"
