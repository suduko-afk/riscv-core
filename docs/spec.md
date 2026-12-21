# RV32I 5-Stage Core: Spec v0.1

## Goal
A 5-stage pipelined RV32I core with direct-mapped I/D caches, a memory-mapped
UART TX and a GPIO register. It runs a C program compiled with riscv64-unknown-elf-gcc,
verified in simulation (Verilator + cocotb) and synthesized for an FPGA target
with Yosys + nextpnr (no physical board).

## ISA
- RV32I base integer ISA, 37 user-level instructions (FENCE/ECALL/EBREAK skipped at first)
- Little-endian, x0 hard-wired to 0, reset PC = 0x0000_0000
- No exceptions or interrupts in v0.1

## Parameters
| Name | Default | Meaning |
|---|---|---|
| XLEN | 32 | Register / datapath width |
| RESET_PC | 0x00000000 | PC after reset |
| RAM_WORDS | 4096 | Block RAM size in 32-bit words (16 KB) |
| ICACHE_BYTES / DCACHE_BYTES | 1024 | Direct-mapped cache size (Phase 4) |
| LINE_BYTES | 16 | Cache line size (Phase 4) |
| CLK_HZ / BAUD | set at top | UART divider = CLK_HZ / BAUD (115200) |
| GPIO_WIDTH | 8 | LED outputs |

## Interfaces
Top level: `clk`, `rst` (synchronous, active high), `uart_tx`, `gpio_out[GPIO_WIDTH-1:0]`.

Core instruction port: `imem_addr[31:0]` out, `imem_rdata[31:0]` in.
Core data port: `dmem_addr[31:0]`, `dmem_wdata[31:0]`, `dmem_wstrb[3:0]`,
`dmem_re`, `dmem_rdata[31:0]`.
From Phase 4, the cache-to-memory side uses valid/ready handshakes
(`req_valid`, `req_ready`, `resp_valid`). Every streaming interface uses valid/ready.

## Memory map
| Range | Device |
|---|---|
| 0x0000_0000 - 0x0000_3FFF | Instruction + data RAM (16 KB) |
| 0x1000_0000 | UART TXDATA (write a byte) |
| 0x1000_0004 | UART STATUS (bit 0 = busy, read-only) |
| 0x1000_1000 | GPIO output register |
| 0x1000_2000 | Test finisher ("tohost", simulation only): 1 = pass, anything else = fail |
| 0x1000_3000 | IRQ_ACK (simulation only): the testbench drops `irq_ext` on a store here |
| 0x0200_0000 - 0x0200_FFFF | CLINT: msip, mtimecmp, mtime (stretch goal C, below) |

## Latency and throughput targets
- Phase 1 (single-cycle): CPI = 1
- Phase 3 (pipelined): up to 1 instruction per cycle, 5-cycle fill
  - Forwarding EX->EX and MEM->EX removes most data stalls
  - Load-use hazard: 1-cycle stall
  - Taken branch/jump: 2-cycle flush (branch resolved in EX)
- Target CPI on a benchmark: below 1.3 after Phase 3. Fmax is measured, not promised.

## Verification plan
- Python ISA model as golden reference; compare every register-file write
- riscv-tests rv32ui suite; randomized instruction streams (ALU-only first)
- SVA: "x0 is never written", "a stalled stage holds its value"
- `verilator -lint-only -Wall` clean on every commit

## Out of scope (stretch)
Branch predictor + BTB, M extension, CSRs/interrupts, 2-way set-associative D-cache.
(The first three are done: see docs/bpred.md, docs/mext.md and the section below.)

## Stretch goal C: CSRs, traps and interrupts (spec v0.2)

Machine mode only (no S or U mode, no PMP, no delegation). Implemented in the
pipelined core; the single-cycle core stays RV32I (CSR instructions are illegal
there). Every decision below is mirrored in the ISA model (`tools/iss.py`).

### Instructions
Zicsr: CSRRW, CSRRS, CSRRC, CSRRWI, CSRRSI, CSRRCI. CSRRW with rd = x0 does not
read; CSRRS/CSRRC with rs1 = x0 (or zimm = 0) do not write, so reading a
read-only CSR that way is legal. ECALL, EBREAK, MRET. WFI waits until an
interrupt is pending in `mip & mie` (it may also return early: the spec allows
a no-op). FENCE stays a no-op.

### CSRs
| CSR | Address | Reset | Access |
|---|---|---|---|
| mstatus | 0x300 | MPP = 3, MIE = MPIE = 0 | MIE (bit 3), MPIE (bit 7) writable; MPP reads 3 |
| misa | 0x301 | 0x4000_1100 (RV32, I, M) | writes ignored |
| mie | 0x304 | 0 | MSIE (3), MTIE (7), MEIE (11) |
| mtvec | 0x305 | 0 | BASE + MODE (0 direct, 1 vectored); bit 1 reads 0 |
| mscratch | 0x340 | 0 | read/write |
| mepc | 0x341 | 0 | bits 1:0 read 0 |
| mcause | 0x342 | 0 | read/write |
| mtval | 0x343 | 0 | read/write |
| mip | 0x344 | - | MSIP, MTIP, MEIP read-only (from the CLINT and the pin) |
| mcycle(h), minstret(h) | 0xB00/0xB80, 0xB02/0xB82 | 0 | read/write; a write to minstret(h) suppresses that instruction's own increment |
| cycle(h), time(h), instret(h) | 0xC00/0xC80, 0xC01/0xC81, 0xC02/0xC82 | - | read-only |
| mvendorid, marchid, mimpid, mhartid, mconfigptr | 0xF11-0xF15 | 0 | read-only |

Any other CSR, or a write to a read-only CSR (address bits 11:10 = 3), is an
illegal instruction.

### Exceptions
| mcause | Exception | mtval | Detected in |
|---|---|---|---|
| 0 | instruction address misaligned (taken branch/JAL/JALR to a target that is not 4-aligned) | target | EX (the jump traps; it does not write rd) |
| 2 | illegal instruction (incl. unknown CSR, write to a read-only CSR) | the instruction | ID / MEM |
| 3 | breakpoint (EBREAK) | pc | ID |
| 4 / 6 | misaligned load / store | address | MEM |
| 11 | ECALL from M mode | 0 | ID |

A trapping instruction has no side effects (no register write, no store, no
CSR write) and does not retire (minstret unchanged). Trap entry: mepc = pc,
mcause, mtval, MPIE = MIE, MIE = 0, pc = mtvec BASE (vectored mode: BASE +
4 x cause, for interrupts only). MRET: pc = mepc, MIE = MPIE, MPIE = 1.

### Interrupts
| Interrupt | mcause | Source |
|---|---|---|
| software | 0x8000_0003 | CLINT `msip` |
| timer | 0x8000_0007 | CLINT `mtime >= mtimecmp` |
| external | 0x8000_000B | the SoC's `irq_ext` input pin (level) |

Taken when mstatus.MIE = 1 and `mip & mie != 0`; priority external > software
> timer. `irq_ext` is asynchronous, so the SoC passes it through a 2-flop
synchronizer; `mip.MEIP` follows the pin 2 cycles late, and a handler of a
level-triggered source must wait for MEIP to drop before MRET. CLINT at the standard SiFive addresses, 32-bit accesses only:

| Address | Register |
|---|---|
| 0x0200_0000 | msip (bit 0) |
| 0x0200_4000 / 0x0200_4004 | mtimecmp low / high |
| 0x0200_BFF8 / 0x0200_BFFC | mtime low / high (counts clock cycles) |

### Pipeline (core_pipe)
- **Commit point = MEM.** Exceptions found in ID or EX travel with the
  instruction; in MEM the instruction either commits (store, CSR write, MRET,
  minstret + 1) or traps. Only one instruction is in MEM, so traps are precise:
  everything older has committed, everything younger (EX, ID, IF) is flushed.
- **CSRs are read and written in MEM.** The read value goes to WB like load
  data, so an instruction that uses it right away stalls one cycle (the
  load-use logic, extended to CSR reads).
- **Trap and MRET redirect from MEM** (one cycle later than a branch from EX:
  rare, so not worth a faster path).
- **Interrupts are taken on the instruction in MEM**, in its first MEM cycle,
  before its memory request: it does not execute and mepc = its pc. When MEM
  holds a bubble (divide, cache miss) the interrupt waits for the next
  instruction.
- **WFI** waits in MEM (the whole pipeline holds, like a memory stall) until
  `mip & mie != 0`, even with MIE = 0. It is never interrupted itself: it
  completes and the interrupt is taken on the next instruction (mepc =
  WFI + 4), as the spec describes.
- **Forward progress:** after an MRET, one instruction commits before the next
  interrupt can be taken. Without this, an interrupt that returns faster than
  the pipeline refills hits the same instruction for ever (found by the
  interrupt-storm test, EXT_IRQ=seed:1:3).

### Verification plan
- ISA model first: the official rv32mi tests (except `breakpoint`, which needs
  debug triggers, and `pmpaddr`, which needs PMP) and two directed tests,
  `sw/csr/traps.S` (mepc/mcause/mtval of every exception, MIE/MPIE, minstret)
  and `sw/csr/irq.S` (software and timer interrupts, vectored mtvec, priority,
  masking, WFI), with expected values written from the spec.
- **Lock-step co-simulation** with the RTL: cycle counters, `time`, `mip` and
  `mtime` reads depend on timing, so the testbench copies the RTL's value into
  the model for those reads, and injects each interrupt into the model at the
  instruction where the RTL took it. Everything else must match exactly.
- Random interrupts (the external pin toggled at random) during random
  instruction streams; assertions (a trapping instruction never writes a
  register or memory, a trap flushes every younger instruction); planted bugs.
