# Usage: make BLOCK=alu   |   make BLOCK=soc_sc HEX=/abs/path/prog.hex
BLOCK ?= alu
SIM ?= icarus
TOPLEVEL_LANG = verilog
VERILOG_SOURCES = $(wildcard $(shell pwd)/../rtl/*.v)
COCOTB_TOPLEVEL = $(BLOCK)
COCOTB_TEST_MODULES = test_$(BLOCK)
SIM_BUILD = sim_build_$(BLOCK)
ifneq ($(HEX),)
PLUSARGS += +HEX=$(HEX)
endif
include $(shell cocotb-config --makefiles)/Makefile.sim
