# Usage: make -C tb BLOCK=<module>                    (block tests, e.g. alu)
#        make -C tb BLOCK=soc_sc    HEX=/abs/prog.hex  (run a program)
#        make -C tb BLOCK=soc_pipe  HEX=/abs/prog.hex [HAZARD=0]
#        make -C tb BLOCK=soc_cache HEX=/abs/prog.hex [PARAMS="ICACHE_BYTES=256 MEM_LATENCY=20"]
#        ... [EXT_IRQ=seed:min:max]  (random external interrupts, see tb/soc_check.py)
# BLOCK, not MODULE: cocotb already uses MODULE for something else.
BLOCK ?= alu
SIM ?= icarus
TOPLEVEL_LANG = verilog
VERILOG_SOURCES = $(wildcard $(shell pwd)/../rtl/*.v)
COCOTB_TOPLEVEL = $(BLOCK)
COCOTB_TEST_MODULES = test_$(BLOCK)
# A separate build folder for every parameter set
SIM_BUILD = sim_build_$(BLOCK)$(if $(HAZARD),_hz$(HAZARD))$(if $(PARAMS),_$(subst =,-,$(subst $() ,_,$(strip $(PARAMS)))))
ifneq ($(HEX),)
PLUSARGS += +HEX=$(HEX)
endif
ifneq ($(EXT_IRQ),)
PLUSARGS += +EXT_IRQ=$(EXT_IRQ)
endif
ifneq ($(HAZARD),)
COMPILE_ARGS += -P$(BLOCK).HAZARD_UNIT=$(HAZARD)
endif
COMPILE_ARGS += $(foreach p,$(PARAMS),-P$(BLOCK).$(p))
COMPILE_ARGS += -DASSERTIONS
include $(shell cocotb-config --makefiles)/Makefile.sim
