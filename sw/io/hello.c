// Phase 5 checkpoint: print over the UART and drive the GPIO pins.
// On soc_top the testbench decodes the uart_tx pin at 115200 baud and checks
// the text against the ISA model. Programs in sw/io/ run only on soc_top.
#include <stdint.h>
#include "soc.h"

static void uart_putc(char c)
{
    UART_TX = (uint8_t)c;            // the store waits until the UART is free
}

static void uart_puts(const char *s)
{
    while (*s) uart_putc(*s++);
}

int main(void)
{
    uart_puts("Hello from RISC-V\n");

    for (uint32_t i = 0; i < 8; i++) {   // walk a 1 across the 8 GPIO pins
        GPIO = 1u << i;
        if (GPIO != (1u << i)) return 1; // read back what we wrote
    }
    GPIO = 0xA5;                         // leave a recognisable pattern
    return 0;
}
