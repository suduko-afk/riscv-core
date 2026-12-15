import random
import cocotb
from cocotb.triggers import Timer

MASK = 0xFFFFFFFF


def is_misaligned(f3, lo):
    size = f3 & 3
    return (size == 1 and (lo & 1) == 1) or (size == 2 and lo != 0)


def expect_load(f3, lo, word):
    if f3 in (3, 6, 7) or is_misaligned(f3, lo):
        return 0
    byte = (word >> (8 * lo)) & 0xFF
    half = (word >> (8 * (lo & 2))) & 0xFFFF
    if f3 == 0:
        return (byte - 0x100 if byte & 0x80 else byte) & MASK
    if f3 == 1:
        return (half - 0x10000 if half & 0x8000 else half) & MASK
    if f3 == 2:
        return word
    if f3 == 4:
        return byte
    return half  # f3 == 5


def expect_store(f3, lo, data, old):
    """Memory word after the store, or None if nothing may be written."""
    if f3 > 2 or is_misaligned(f3, lo):
        return None
    if f3 == 0:
        sh = 8 * lo
        return (old & ~(0xFF << sh) & MASK) | ((data & 0xFF) << sh)
    if f3 == 1:
        sh = 8 * lo
        return (old & ~(0xFFFF << sh) & MASK) | ((data & 0xFFFF) << sh)
    return data


async def drive(dut, f3, lo, data, word):
    dut.funct3.value = f3
    dut.addr_lo.value = lo
    dut.store_data.value = data
    dut.rdata.value = word
    await Timer(1, "ns")


@cocotb.test()
async def test_loads(dut):
    random.seed(8)
    fixed = [0, 0xFFFFFFFF, 0x80808080, 0x7F7F7F7F, 0x12345678, 0x8765432F]
    for f3 in range(8):
        for lo in range(4):
            for word in fixed + [random.getrandbits(32) for _ in range(300)]:
                await drive(dut, f3, lo, 0, word)
                got = int(dut.load_data.value)
                exp = expect_load(f3, lo, word)
                assert got == exp, (
                    f"load funct3={f3} lo={lo} word={word:#010x}: "
                    f"got {got:#010x}, expected {exp:#010x}"
                )
                assert int(dut.misaligned.value) == int(is_misaligned(f3, lo))


@cocotb.test()
async def test_stores(dut):
    random.seed(9)
    for f3 in range(8):
        for lo in range(4):
            for _ in range(300):
                data = random.getrandbits(32)
                old = random.getrandbits(32)
                await drive(dut, f3, lo, data, 0)
                wstrb = int(dut.wstrb.value)
                wdata = int(dut.wdata.value)
                exp = expect_store(f3, lo, data, old)
                if exp is None:
                    assert wstrb == 0, f"funct3={f3} lo={lo}: wstrb={wstrb:#x}, expected 0"
                    continue
                assert wstrb != 0, f"funct3={f3} lo={lo}: no strobe set"
                merged = old     # what a byte-enabled memory would end up holding
                for lane in range(4):
                    if (wstrb >> lane) & 1:
                        m = 0xFF << (8 * lane)
                        merged = (merged & ~m & MASK) | (wdata & m)
                assert merged == exp, (
                    f"store funct3={f3} lo={lo} data={data:#010x}: "
                    f"memory would hold {merged:#010x}, expected {exp:#010x}"
                )
