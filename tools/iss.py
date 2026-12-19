#!/usr/bin/env python3
"""Golden reference model of an RV32I CPU (the Phase 2 "ISA model"), plus the
M extension (multiply/divide, stretch goal B).

Runs a program .hex file the way the RTL does (reset PC 0, 16 KB RAM,
stop on a store to TOHOST) and records every register write as
(pc, rd, value). Phase 2 compares this trace with the RTL's trace.

  python3 tools/iss.py sw/build/fib.hex                 # run, print PASS/FAIL
  python3 tools/iss.py sw/build/fib.hex --trace fib.iss # also save the trace
"""
import argparse
import sys

XLEN = 32
MASK = (1 << XLEN) - 1
RAM_BYTES = 16 * 1024
TOHOST = 0x1000_2000         # test finisher: 1 = pass, (n << 1) | 1 = fail
UART_TX = 0x1000_0000        # write: send the low byte
UART_STATUS = 0x1000_0004    # read: bit 0 = busy (always 0 here: the model is instant)
GPIO = 0x1000_1000           # 8-bit output register, read/write
RESET_PC = 0x0000_0000


class Trap(Exception):
    """Something the core would flag with `trap` (illegal, misaligned, ...)."""


def sext(value, bits):
    value &= (1 << bits) - 1
    return value - (1 << bits) if value >> (bits - 1) else value


def signed(x):
    return sext(x, XLEN)


def alu(f3, alt, a, b):
    """funct3-encoded ALU op; alt = the funct7 bit 30 variant (SUB, SRA)."""
    sh = b & (XLEN - 1)
    if f3 == 0:
        return (a - b if alt else a + b) & MASK
    if f3 == 1:
        return (a << sh) & MASK
    if f3 == 2:
        return int(signed(a) < signed(b))
    if f3 == 3:
        return int(a < b)
    if f3 == 4:
        return a ^ b
    if f3 == 5:
        return (signed(a) >> sh) & MASK if alt else a >> sh
    if f3 == 6:
        return a | b
    return a & b


def muldiv(f3, a, b):
    """M extension, funct3-encoded: MUL MULH MULHSU MULHU DIV DIVU REM REMU.
    Nothing traps: division by zero gives quotient -1 (all ones) and
    remainder = dividend; -2^31 / -1 overflows to -2^31 with remainder 0."""
    sa, sb = signed(a), signed(b)
    if f3 == 0:
        return (a * b) & MASK
    if f3 == 1:
        return ((sa * sb) >> XLEN) & MASK
    if f3 == 2:
        return ((sa * b) >> XLEN) & MASK
    if f3 == 3:
        return (a * b) >> XLEN
    if f3 == 4:                                   # DIV: rounds toward zero
        if b == 0:
            return MASK
        if sa == -(1 << 31) and sb == -1:
            return a
        q = abs(sa) // abs(sb)
        return (-q if (sa < 0) != (sb < 0) else q) & MASK
    if f3 == 5:                                   # DIVU
        return MASK if b == 0 else a // b
    if f3 == 6:                                   # REM: sign of the dividend
        if b == 0:
            return a
        if sa == -(1 << 31) and sb == -1:
            return 0
        r = abs(sa) % abs(sb)
        return (-r if sa < 0 else r) & MASK
    return a if b == 0 else a % b                 # REMU


def load_hex(path):
    """Read a $readmemh file of 32-bit words into a little-endian byte array."""
    mem = bytearray(RAM_BYTES)
    word = 0
    with open(path) as f:
        for line in f:
            for tok in line.split("//")[0].split():
                if tok.startswith("@"):
                    word = int(tok[1:], 16)
                    continue
                if word * 4 + 4 > RAM_BYTES:
                    raise ValueError(f"{path}: program is bigger than {RAM_BYTES} bytes")
                mem[word * 4:word * 4 + 4] = int(tok, 16).to_bytes(4, "little")
                word += 1
    return mem


class RV32I:
    def __init__(self, mem):
        self.mem = mem
        self.x = [0] * 32
        self.pc = RESET_PC
        self.trace = []      # (pc, rd, value) for every register write
        self.count = 0       # instructions retired
        self.tohost = None
        self.uart = bytearray()  # everything the program sent to the UART
        self.gpio = 0

    # ---- memory ----------------------------------------------------------
    def _check(self, addr, size, what):
        if addr % size:
            raise Trap(f"misaligned {what} at {addr:#010x} (pc {self.pc:#010x})")
        if addr + size > RAM_BYTES:
            raise Trap(f"{what} outside RAM at {addr:#010x} (pc {self.pc:#010x})")

    def load(self, addr, size, is_signed):
        if addr >= RAM_BYTES:                       # memory-mapped I/O
            word = {UART_STATUS: 0, GPIO: self.gpio}.get(addr & ~3)
            if word is None or addr % size:
                raise Trap(f"load from unmapped address {addr:#010x} (pc {self.pc:#010x})")
            v = (word >> (8 * (addr & 3))) & ((1 << 8 * size) - 1)
            return sext(v, 8 * size) & MASK if is_signed else v
        self._check(addr, size, "load")
        v = int.from_bytes(self.mem[addr:addr + size], "little")
        return sext(v, 8 * size) & MASK if is_signed else v

    def store(self, addr, size, value):
        value &= (1 << 8 * size) - 1
        if addr == TOHOST:
            self.tohost = value
            return
        if addr == UART_TX:
            self.uart.append(value & 0xFF)
            return
        if addr == GPIO:
            self.gpio = value & 0xFF
            return
        self._check(addr, size, "store")
        self.mem[addr:addr + size] = value.to_bytes(size, "little")

    # ---- one instruction -------------------------------------------------
    def step(self):
        pc = self.pc
        self._check(pc, 4, "fetch")
        ins = int.from_bytes(self.mem[pc:pc + 4], "little")
        op, rd, f3 = ins & 0x7F, (ins >> 7) & 31, (ins >> 12) & 7
        rs1, rs2, f7 = (ins >> 15) & 31, (ins >> 20) & 31, ins >> 25
        a, b = self.x[rs1], self.x[rs2]

        imm_i = sext(ins >> 20, 12) & MASK
        imm_s = sext((f7 << 5) | rd, 12) & MASK
        imm_b = sext(((ins >> 31) << 12) | (((ins >> 7) & 1) << 11)
                     | (((ins >> 25) & 0x3F) << 5) | (((ins >> 8) & 0xF) << 1), 13) & MASK
        imm_u = ins & 0xFFFFF000
        imm_j = sext(((ins >> 31) << 20) | (((ins >> 12) & 0xFF) << 12)
                     | (((ins >> 20) & 1) << 11) | (((ins >> 21) & 0x3FF) << 1), 21) & MASK

        def illegal():
            return Trap(f"illegal instruction {ins:#010x} at pc {pc:#010x}")

        next_pc = (pc + 4) & MASK
        result = None                     # value for rd, if one is written

        if op == 0b0110111:               # LUI
            result = imm_u
        elif op == 0b0010111:             # AUIPC
            result = (pc + imm_u) & MASK
        elif op == 0b1101111:             # JAL
            result, next_pc = next_pc, (pc + imm_j) & MASK
        elif op == 0b1100111:             # JALR
            if f3 != 0:
                raise illegal()
            result, next_pc = next_pc, (a + imm_i) & MASK & ~1
        elif op == 0b1100011:             # BEQ BNE BLT BGE BLTU BGEU
            taken = {0: a == b, 1: a != b,
                     4: signed(a) < signed(b), 5: signed(a) >= signed(b),
                     6: a < b, 7: a >= b}.get(f3)
            if taken is None:
                raise illegal()
            if taken:
                next_pc = (pc + imm_b) & MASK
        elif op == 0b0000011:             # LB LH LW LBU LHU
            kind = {0: (1, True), 1: (2, True), 2: (4, False),
                    4: (1, False), 5: (2, False)}.get(f3)
            if kind is None:
                raise illegal()
            result = self.load((a + imm_i) & MASK, *kind)
        elif op == 0b0100011:             # SB SH SW
            size = {0: 1, 1: 2, 2: 4}.get(f3)
            if size is None:
                raise illegal()
            self.store((a + imm_s) & MASK, size, b)
        elif op == 0b0010011:             # ADDI SLTI ... SRAI
            if f3 == 1 and f7 != 0:
                raise illegal()
            if f3 == 5 and f7 not in (0, 0x20):
                raise illegal()
            result = alu(f3, f3 == 5 and f7 == 0x20, a, imm_i)
        elif op == 0b0110011 and f7 == 1:  # MUL ... REMU (M extension)
            result = muldiv(f3, a, b)
        elif op == 0b0110011:             # ADD SUB ... AND
            if not (f7 == 0 or (f7 == 0x20 and f3 in (0, 5))):
                raise illegal()
            result = alu(f3, f7 == 0x20, a, b)
        elif op == 0b0001111 and f3 == 0:  # FENCE: no-op
            pass
        else:                             # includes ECALL/EBREAK (as in the spec)
            raise illegal()

        if result is not None and rd != 0:
            self.x[rd] = result & MASK
            self.trace.append((pc, rd, self.x[rd]))
        self.pc = next_pc
        self.count += 1

    def run(self, max_steps):
        while self.tohost is None:
            if self.count >= max_steps:
                raise Trap(f"no TOHOST write after {max_steps} instructions (pc {self.pc:#010x})")
            self.step()
        return self.tohost


def format_trace(trace):
    return "".join(f"{pc:08x} x{rd:02d} {val:08x}\n" for pc, rd, val in trace)


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("hex")
    p.add_argument("--trace", help="write 'pc rd value' lines to this file")
    p.add_argument("--max", type=int, default=2_000_000, help="instruction limit")
    args = p.parse_args()

    cpu = RV32I(load_hex(args.hex))
    try:
        tohost = cpu.run(args.max)
    except Trap as e:
        print(f"ISS TRAP: {e}")
        sys.exit(1)
    finally:
        if args.trace:
            with open(args.trace, "w") as f:
                f.write(format_trace(cpu.trace))

    info = f"{cpu.count} instructions, {len(cpu.trace)} register writes"
    if cpu.uart:
        print("UART: " + cpu.uart.decode(errors="replace").rstrip("\n"))
    if tohost == 1:
        print(f"ISS PASS: {info}")
    else:
        print(f"ISS FAIL: TOHOST={tohost:#x} -> error code / source line {tohost >> 1}; {info}")
        sys.exit(1)


if __name__ == "__main__":
    main()
