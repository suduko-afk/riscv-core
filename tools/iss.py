#!/usr/bin/env python3
"""Golden reference model of an RV32I CPU (the Phase 2 "ISA model"), plus the
M extension (multiply/divide, stretch goal B) and, for stretch goal C,
Zicsr + machine-mode traps and interrupts:

  * CSRs: mstatus (MIE, MPIE; MPP reads 3), misa, mie, mip, mtvec (direct or
    vectored), mscratch, mepc, mcause, mtval, mcycle(h), minstret(h), the
    read-only cycle/time/instret(h) and mvendorid/marchid/mimpid/mhartid/
    mconfigptr. Any other CSR, or a write to a read-only one, is illegal.
  * Exceptions: misaligned fetch (0, a jump/branch to a target that is not
    4-aligned), illegal instruction (2, mtval = the instruction), breakpoint
    (3, mtval = pc), misaligned load (4) / store (6) (mtval = the address),
    ECALL (11). A trapping instruction does not retire (minstret unchanged).
  * MRET; WFI does not wait (allowed by the spec); on its own the model
    moves mtime forward to the timer's next match instead.
  * Interrupts: software (msip), timer (mtime >= mtimecmp) and external (a
    pin), from a CLINT at the standard SiFive addresses.

Strict mode (the default): an exception before the program has written mtvec
is a bug in the test, so the model stops with Trap instead of jumping to
address 0. That keeps the old behaviour for every RV32I program.

Timing-dependent values (cycle counters, time, mip, the CLINT's mtime) cannot
be predicted by an instruction-level model. On its own the model counts one
cycle and one mtime tick per step and takes interrupts itself (auto_irq).
In lock-step with the RTL (tb/soc_check.py) the testbench turns auto_irq off,
injects each interrupt where the RTL took it (interrupt()), and copies the
RTL's value into the register for every read the model lists in `nondet`
(patch()).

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
IRQ_ACK = 0x1000_3000        # simulation only: the testbench drops irq_ext on a store here
CLINT_MSIP = 0x0200_0000     # bit 0 = software interrupt pending
CLINT_MTIMECMP = 0x0200_4000  # 64 bits (low word, then high word)
CLINT_MTIME = 0x0200_BFF8    # 64 bits, counts clock cycles
RESET_PC = 0x0000_0000
MISA = (1 << 30) | (1 << 12) | (1 << 8)        # RV32, M, I

# mcause values
CAUSE_MISALIGNED_FETCH, CAUSE_ILLEGAL, CAUSE_BREAKPOINT = 0, 2, 3
CAUSE_MISALIGNED_LOAD, CAUSE_MISALIGNED_STORE, CAUSE_ECALL_M = 4, 6, 11
IRQ_SOFT, IRQ_TIMER, IRQ_EXT = 3, 7, 11        # interrupt numbers = mie/mip bits
INTERRUPT = 1 << 31


class Trap(Exception):
    """The model cannot go on: a bug in the program, not an architectural trap
    (exception with no handler installed, unmapped address, no TOHOST write)."""


class Exc(Exception):
    """An architectural exception: the instruction traps to mtvec."""
    def __init__(self, cause, tval, why):
        super().__init__(why)
        self.cause, self.tval = cause, tval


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
    def __init__(self, mem, strict=True, auto_irq=True):
        self.mem = mem
        self.x = [0] * 32
        self.pc = RESET_PC
        self.trace = []      # (pc, rd, value) for every register write
        self.nondet = set()  # trace indices whose value depends on timing
        self.count = 0       # instructions retired
        self.steps = 0
        self.tohost = None
        self.uart = bytearray()  # everything the program sent to the UART
        self.gpio = 0
        self.strict, self.auto_irq = strict, auto_irq
        self.traps = []      # (pc, mcause, mtval) for every trap taken
        # CSRs
        self.mie_bit = self.mpie = 0              # mstatus.MIE, mstatus.MPIE
        self.mie = 0                              # interrupt enables (bits 3, 7, 11)
        self.mtvec = self.mscratch = self.mepc = self.mcause = self.mtval = 0
        self.mtvec_written = False
        self.mcycle = self.minstret = 0           # 64-bit counters
        # CLINT and the external interrupt pin
        self.msip, self.mtime, self.mtimecmp, self.ext_irq = 0, 0, (1 << 64) - 1, 0

    # ---- memory ----------------------------------------------------------
    def _check(self, addr, size, what):
        if addr % size:
            cause = {"load": CAUSE_MISALIGNED_LOAD, "store": CAUSE_MISALIGNED_STORE}[what]
            raise Exc(cause, addr, f"misaligned {what} at {addr:#010x} (pc {self.pc:#010x})")
        if addr + size > RAM_BYTES:
            raise Trap(f"{what} outside RAM at {addr:#010x} (pc {self.pc:#010x})")

    def load(self, addr, size, is_signed):
        if addr >= RAM_BYTES:                       # memory-mapped I/O
            if addr % size:
                raise Exc(CAUSE_MISALIGNED_LOAD, addr, f"misaligned load at {addr:#010x}")
            word = {UART_STATUS: 0, GPIO: self.gpio, CLINT_MSIP: self.msip,
                    CLINT_MTIMECMP: self.mtimecmp & MASK, CLINT_MTIMECMP + 4: self.mtimecmp >> 32,
                    CLINT_MTIME: self.mtime & MASK, CLINT_MTIME + 4: self.mtime >> 32}.get(addr & ~3)
            if (addr & ~3) in (CLINT_MTIME, CLINT_MTIME + 4):
                self._nondet = True                 # depends on cycles
            if word is None:
                raise Trap(f"load from unmapped address {addr:#010x} (pc {self.pc:#010x})")
            v = (word >> (8 * (addr & 3))) & ((1 << 8 * size) - 1)
            return sext(v, 8 * size) & MASK if is_signed else v
        self._check(addr, size, "load")
        v = int.from_bytes(self.mem[addr:addr + size], "little")
        return sext(v, 8 * size) & MASK if is_signed else v

    def store(self, addr, size, value):
        value &= (1 << 8 * size) - 1
        if addr % size:
            raise Exc(CAUSE_MISALIGNED_STORE, addr, f"misaligned store at {addr:#010x}")
        if addr == TOHOST:
            self.tohost = value
            return
        if addr == UART_TX:
            self.uart.append(value & 0xFF)
            return
        if addr == GPIO:
            self.gpio = value & 0xFF
            return
        if size == 4 and self._clint_store(addr, value):
            return
        if addr == IRQ_ACK:
            return
        self._check(addr, size, "store")
        self.mem[addr:addr + size] = value.to_bytes(size, "little")

    def _clint_store(self, addr, value):
        if addr == CLINT_MSIP:
            self.msip = value & 1
        elif addr == CLINT_MTIMECMP:
            self.mtimecmp = (self.mtimecmp & ~MASK) | value
        elif addr == CLINT_MTIMECMP + 4:
            self.mtimecmp = (self.mtimecmp & MASK) | (value << 32)
        elif addr == CLINT_MTIME:
            self.mtime = (self.mtime & ~MASK) | value
        elif addr == CLINT_MTIME + 4:
            self.mtime = (self.mtime & MASK) | (value << 32)
        else:
            return False
        return True

    # ---- CSRs ---------------------------------------------------------------
    def mip(self):
        return ((self.msip << IRQ_SOFT) | (int(self.mtime >= self.mtimecmp) << IRQ_TIMER)
                | (self.ext_irq << IRQ_EXT))

    def csr_read(self, n):
        """Value of CSR n, or None if it does not exist."""
        if n in (0xB00, 0xC00, 0xB80, 0xC80, 0xC01, 0xC81, 0x344):
            self._nondet = True                     # cycles, time, pending interrupts
        return {
            0x300: (self.mie_bit << 3) | (self.mpie << 7) | (3 << 11),   # mstatus
            0x301: MISA, 0x304: self.mie, 0x305: self.mtvec, 0x340: self.mscratch,
            0x341: self.mepc, 0x342: self.mcause, 0x343: self.mtval, 0x344: self.mip(),
            0xB00: self.mcycle & MASK, 0xB80: self.mcycle >> 32,
            0xB02: self.minstret & MASK, 0xB82: self.minstret >> 32,
            0xC00: self.mcycle & MASK, 0xC80: self.mcycle >> 32,
            0xC01: self.mtime & MASK, 0xC81: self.mtime >> 32,
            0xC02: self.minstret & MASK, 0xC82: self.minstret >> 32,
            0xF11: 0, 0xF12: 0, 0xF13: 0, 0xF14: 0, 0xF15: 0,
        }.get(n)

    def csr_write(self, n, v):
        """Write CSR n (the caller checked that it exists and is writable)."""
        if n == 0x300:
            self.mie_bit, self.mpie = (v >> 3) & 1, (v >> 7) & 1
        elif n == 0x304:
            self.mie = v & ((1 << IRQ_SOFT) | (1 << IRQ_TIMER) | (1 << IRQ_EXT))
        elif n == 0x305:
            self.mtvec = v & ~2 & MASK              # MODE 0 direct, 1 vectored
            self.mtvec_written = True
        elif n == 0x340:
            self.mscratch = v
        elif n == 0x341:
            self.mepc = v & ~3
        elif n == 0x342:
            self.mcause = v
        elif n == 0x343:
            self.mtval = v
        elif n == 0xB00:
            self.mcycle = (self.mcycle & ~MASK) | v
        elif n == 0xB80:
            self.mcycle = (self.mcycle & MASK) | (v << 32)
        elif n == 0xB02:
            self.minstret = (self.minstret & ~MASK) | v
            self._instret_written = True
        elif n == 0xB82:
            self.minstret = (self.minstret & MASK) | (v << 32)
            self._instret_written = True
        # misa and mip: writes are ignored (WARL / read-only bits in M-mode only)

    # ---- traps ----------------------------------------------------------------
    def take_trap(self, cause, tval):
        """Enter the trap handler: the instruction at self.pc does not execute."""
        self.traps.append((self.pc, cause, tval))
        self.mepc, self.mcause, self.mtval = self.pc, cause, tval & MASK
        self.mpie, self.mie_bit = self.mie_bit, 0
        base = self.mtvec & ~3
        vectored = (self.mtvec & 1) and (cause & INTERRUPT)
        self.pc = (base + 4 * (cause & 0x1F)) & MASK if vectored else base

    def pending_irq(self):
        """The interrupt to take now, if any (external > software > timer)."""
        if not self.mie_bit:
            return None
        ready = self.mip() & self.mie
        for n in (IRQ_EXT, IRQ_SOFT, IRQ_TIMER):
            if ready >> n & 1:
                return n
        return None

    def interrupt(self, n):
        """Lock-step mode: the RTL took interrupt n before the instruction at self.pc."""
        assert self.mie_bit and (self.mie >> n) & 1, \
            f"interrupt {n} taken at pc {self.pc:#010x} while disabled in the model"
        self.take_trap(INTERRUPT | n, 0)

    def patch(self, value):
        """Lock-step mode: the last register write read a timing-dependent value;
        use the RTL's value instead (the model has no clock)."""
        pc, rd, _ = self.trace[-1]
        self.x[rd] = value & MASK
        self.trace[-1] = (pc, rd, value & MASK)

    # ---- one instruction -------------------------------------------------
    def step(self):
        """Execute one instruction, or take one interrupt (auto_irq)."""
        self.steps += 1
        self.mcycle = (self.mcycle + 1) & ((1 << 64) - 1)
        self.mtime = (self.mtime + 1) & ((1 << 64) - 1)
        if self.auto_irq:
            n = self.pending_irq()
            if n is not None:
                self.take_trap(INTERRUPT | n, 0)
                return
        self._nondet = False
        self._instret_written = False
        try:
            self._execute()
        except Exc as e:
            if self.strict and not self.mtvec_written:
                raise Trap(f"{e} (no trap handler: mtvec was never written)") from None
            self.take_trap(e.cause, e.tval)
            return
        if not self._instret_written:
            self.minstret = (self.minstret + 1) & ((1 << 64) - 1)
        self.count += 1

    def _execute(self):
        pc = self.pc
        if pc % 4:
            raise Exc(CAUSE_MISALIGNED_FETCH, pc, f"misaligned fetch at {pc:#010x}")
        if pc + 4 > RAM_BYTES:
            raise Trap(f"fetch outside RAM at {pc:#010x}")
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
            return Exc(CAUSE_ILLEGAL, ins, f"illegal instruction {ins:#010x} at pc {pc:#010x}")

        def jump(target):
            if target % 4:
                raise Exc(CAUSE_MISALIGNED_FETCH, target,
                          f"jump to misaligned {target:#010x} at pc {pc:#010x}")
            return target

        next_pc = (pc + 4) & MASK
        result = None                     # value for rd, if one is written

        if op == 0b0110111:               # LUI
            result = imm_u
        elif op == 0b0010111:             # AUIPC
            result = (pc + imm_u) & MASK
        elif op == 0b1101111:             # JAL
            next_pc, result = jump((pc + imm_j) & MASK), next_pc
        elif op == 0b1100111:             # JALR
            if f3 != 0:
                raise illegal()
            next_pc, result = jump((a + imm_i) & MASK & ~1), next_pc
        elif op == 0b1100011:             # BEQ BNE BLT BGE BLTU BGEU
            taken = {0: a == b, 1: a != b,
                     4: signed(a) < signed(b), 5: signed(a) >= signed(b),
                     6: a < b, 7: a >= b}.get(f3)
            if taken is None:
                raise illegal()
            if taken:
                next_pc = jump((pc + imm_b) & MASK)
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
        elif op == 0b1110011 and f3 == 0:  # ECALL EBREAK MRET WFI
            if ins == 0x00000073:
                raise Exc(CAUSE_ECALL_M, 0, f"ecall at pc {pc:#010x}")
            if ins == 0x00100073:
                raise Exc(CAUSE_BREAKPOINT, pc, f"ebreak at pc {pc:#010x}")
            if ins == 0x30200073:            # MRET
                next_pc = self.mepc
                self.mie_bit, self.mpie = self.mpie, 1
            elif ins == 0x10500073:          # WFI: no clock here, so when only the
                if (self.auto_irq and not (self.mip() & self.mie)   # timer can wake us,
                        and self.mie >> IRQ_TIMER & 1):             # skip time to it
                    self.mtime = max(self.mtime, self.mtimecmp)
            else:
                raise illegal()
        elif op == 0b1110011 and f3 in (1, 2, 3, 5, 6, 7):   # CSRRW/S/C, CSRRWI/SI/CI
            n = ins >> 20
            src = rs1 if f3 >= 5 else a               # zimm or rs1's value
            writes = f3 & 3 == 1 or rs1 != 0          # CSRRS/C with x0 or zimm 0: no write
            old = self.csr_read(n)
            if old is None or (writes and n >> 10 == 3):
                raise illegal()                       # no such CSR, or read-only
            if writes:
                new = {1: src, 2: old | src, 3: old & ~src}[f3 & 3]
                self.csr_write(n, new & MASK)
            if rd != 0 or f3 & 3 != 1:                # CSRRW with rd = x0 does not read
                result = old
        else:                                         # any other opcode
            raise illegal()

        if result is not None and rd != 0:
            self.x[rd] = result & MASK
            if self._nondet:
                self.nondet.add(len(self.trace))
            self.trace.append((pc, rd, self.x[rd]))
        self.pc = next_pc

    def run(self, max_steps):
        while self.tohost is None:
            if self.steps >= max_steps:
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
