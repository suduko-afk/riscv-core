"""Pipeline + caches + slow memory: run a program, check every register write
against the ISA model, and record cache hit rates.
Run: make -C tb BLOCK=soc_cache HEX=/abs/path/prog.hex
         [PARAMS="ICACHE_BYTES=256 DCACHE_BYTES=256 MEM_LATENCY=10"]"""
import cocotb
from soc_check import pipe_events, pipe_rf_write, run_and_compare, val


def cache_stats(dut):
    i, d = dut.u_icache, dut.u_dcache
    return {"icache_access": val(i.perf_access), "icache_miss": val(i.perf_miss),
            "dcache_load": val(d.perf_load), "dcache_load_miss": val(d.perf_load_miss),
            "dcache_store": val(d.perf_store)}


@cocotb.test()
async def run_program(dut):
    await run_and_compare(dut, pipe_rf_write, lambda core: val(core.mem_pc),
                          pipe_events, cache_stats)
