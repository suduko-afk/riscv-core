"""Phase 5 SoC (core + RAM + UART + GPIO): run a program, check every register
write against the ISA model, decode the uart_tx pin like a USB-serial adapter
would, and check the text and the GPIO pins against the model too.
Run: make -C tb BLOCK=soc_top HEX=/abs/path/prog.hex"""
import cocotb
from cocotb.triggers import ClockCycles, FallingEdge, RisingEdge
from soc_check import pipe_events, pipe_rf_write, run_and_compare, val

CLK_HZ, BAUD = 50_000_000, 115_200      # soc_top's defaults
CPB = CLK_HZ // BAUD                    # clock cycles per bit: 434


async def uart_receiver(dut, received):
    """Decode 8N1 frames on uart_tx: sample each bit in its middle."""
    while True:
        await FallingEdge(dut.uart_tx)              # start bit begins
        await ClockCycles(dut.clk, CPB // 2)        # middle of the start bit
        if val(dut.uart_tx) != 0:
            continue                                # a glitch, not a start bit
        byte = 0
        for i in range(8):
            await ClockCycles(dut.clk, CPB)
            byte |= (val(dut.uart_tx) or 0) << i
        await ClockCycles(dut.clk, CPB)
        assert val(dut.uart_tx) == 1, "UART framing error: stop bit is 0"
        received.append(byte)


@cocotb.test()
async def run_program(dut):
    received = bytearray()
    cocotb.start_soon(uart_receiver(dut, received))
    ref = await run_and_compare(dut, pipe_rf_write, lambda core: val(core.mem_pc), pipe_events)

    # The program finishes while the last character is still on the wire.
    while val(dut.u_uart.busy):
        await RisingEdge(dut.clk)
    await ClockCycles(dut.clk, CPB)

    got, want = bytes(received), bytes(ref.uart)
    assert got == want, (f"UART sent {got.decode(errors='replace')!r}, "
                         f"model printed {want.decode(errors='replace')!r}")
    assert val(dut.gpio_out) == ref.gpio, (
        f"GPIO pins = {val(dut.gpio_out):#04x}, model = {ref.gpio:#04x}")
    if got:
        dut._log.info("UART: " + got.decode(errors="replace").rstrip("\n"))
