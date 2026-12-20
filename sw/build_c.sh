#!/bin/bash
# Usage: sw/build_c.sh sw/c/foo.c  ->  sw/build/foo.{elf,bin,dis,hex}
# Optional: MARCH=rv32im (default rv32i), OUT_NAME=<output name>, CFLAGS=<extra flags>.
# libgcc is linked for the software multiply/divide routines that rv32i code calls.
set -e
SW=$(dirname "$0"); OUT=$SW/build; P=riscv64-unknown-elf-
n=${OUT_NAME:-$(basename "$1" .c)}; mkdir -p "$OUT"     # not NAME: WSL sets NAME to the hostname
${P}gcc -march=${MARCH:-rv32i} -mabi=ilp32 -O2 -Wall -Wextra \
    ${CFLAGS:-} -ffreestanding -nostdlib -nostartfiles -fno-builtin \
    -fno-tree-loop-distribute-patterns -fno-asynchronous-unwind-tables \
    -mno-relax -Wl,--no-warn-rwx-segments -I "$SW/include" -T "$SW/link.ld" -o "$OUT/$n.elf" "$SW/crt0.S" "$1" -lgcc
${P}objdump -d "$OUT/$n.elf" > "$OUT/$n.dis"
${P}objcopy -O binary "$OUT/$n.elf" "$OUT/$n.bin"
python3 -c '
import sys, struct
b = open(sys.argv[1], "rb").read(); b += bytes(-len(b) % 4)
for (w,) in struct.iter_unpack("<I", b): print(f"{w:08x}")
' "$OUT/$n.bin" > "$OUT/$n.hex"
${P}size "$OUT/$n.elf" | tail -1 | awk -v n="$n" '{print n": text="$1" data="$2" bss="$3" bytes"}'
