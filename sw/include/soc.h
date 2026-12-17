// Memory map of soc_top (see docs/spec.md). Usable from C and assembly.
#ifndef SOC_H
#define SOC_H

#define UART_TX_ADDR      0x10000000   // write: send a byte (waits while busy)
#define UART_STATUS_ADDR  0x10000004   // read: bit 0 = busy
#define GPIO_ADDR         0x10001000   // 8-bit output register
#define TOHOST_ADDR       0x10002000   // test finisher (simulation)

#ifndef __ASSEMBLER__
#include <stdint.h>
#define REG32(addr) (*(volatile uint32_t *)(addr))
#define UART_TX     REG32(UART_TX_ADDR)
#define UART_STATUS REG32(UART_STATUS_ADDR)
#define GPIO        REG32(GPIO_ADDR)
#endif

#endif
