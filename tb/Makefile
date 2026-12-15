# Usage: make BLOCK=alu   or   make BLOCK=regfile
BLOCK ?= alu
SIM ?= icarus
TOPLEVEL_LANG = verilog
VERILOG_SOURCES = $(shell pwd)/../rtl/$(BLOCK).v
COCOTB_TOPLEVEL = $(BLOCK)
COCOTB_TEST_MODULES = test_$(BLOCK)
SIM_BUILD = sim_build_$(BLOCK)
include $(shell cocotb-config --makefiles)/Makefile.sim
