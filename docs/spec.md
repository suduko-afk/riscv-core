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
