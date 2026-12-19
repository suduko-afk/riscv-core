#!/bin/bash
# Usage: sw/build.sh sw/tests/foo.S  ->  sw/build/foo.{o,elf,bin,dis,hex}
set -e
src="$1"; name=$(basename "$src" .S)
dir="$(cd "$(dirname "$0")" && pwd)/build"; mkdir -p "$dir"; out="$dir/$name"
P=riscv64-unknown-elf
$P-gcc -march=${MARCH:-rv32i} -mabi=ilp32 -mno-relax -nostdlib -nostartfiles -c "$src" -o "$out.o"
$P-ld -m elf32lriscv -Ttext=0x0 -o "$out.elf" "$out.o"
$P-objcopy -O binary "$out.elf" "$out.bin"
$P-objdump -d "$out.elf" > "$out.dis"
python3 - "$out.bin" "$out.hex" << 'PY'
import sys
data = open(sys.argv[1], "rb").read()
data += b"\0" * (-len(data) % 4)
with open(sys.argv[2], "w") as f:
    for i in range(0, len(data), 4):
        f.write("%08x\n" % int.from_bytes(data[i:i+4], "little"))
PY
