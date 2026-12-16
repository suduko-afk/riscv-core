# Usage: make -C tb BLOCK=<module>                    (block tests, e.g. alu)
#        make -C tb BLOCK=soc_sc   HEX=/abs/prog.hex   (run a program)
#        make -C tb BLOCK=soc_pipe HEX=/abs/prog.hex [HAZARD=0]
# BLOCK, not MODULE: cocotb already uses MODULE for something else.
BLOCK ?= alu
SIM ?= icarus
TOPLEVEL_LANG = verilog
VERILOG_SOURCES = $(wildcard $(shell pwd)/../rtl/*.v)
COCOTB_TOPLEVEL = $(BLOCK)
COCOTB_TEST_MODULES = test_$(BLOCK)
SIM_BUILD = sim_build_$(BLOCK)$(if $(HAZARD),_hz$(HAZARD))
ifneq ($(HEX),)
PLUSARGS += +HEX=$(HEX)
endif
ifneq ($(HAZARD),)
COMPILE_ARGS += -P$(BLOCK).HAZARD_UNIT=$(HAZARD)
endif
COMPILE_ARGS += -DASSERTIONS
include $(shell cocotb-config --makefiles)/Makefile.sim
