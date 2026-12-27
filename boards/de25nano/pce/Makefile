# SPDX-License-Identifier: GPL-2.0-or-later
# The FES checkout is read-only. Only the board tests use it.
BUILD ?= .build
OUT := $(abspath $(BUILD))
PORT := $(abspath ../../..)
CORE := $(PORT)/cores/fes-pce
VERILATOR ?= verilator
JOBS ?= 2
MISTEROSS := $(abspath $(FES_DIR))/sources/misteross
SHELL_DIR := $(MISTEROSS)/boards/de25nano/mister_shell
SCRIPTS := $(MISTEROSS)/scripts
# Select exactly the portable files in the QIP for staging and simulation.
RTL := $(shell awk '$$3 == "SYSTEMVERILOG_FILE" {print $$4}' $(PORT)/files.qip)

.PHONY: test check-fes diagnostic shell-test
test: diagnostic shell-test disc-test

ifeq ($(wildcard $(SHELL_DIR)/build.py),)
$(error Set FES_DIR to the root of a FES checkout as described in README.md)
endif

$(OUT):
	mkdir -p "$@"
	printf 'owner: %s / PC Engine DE25\npurpose: staged port and simulations\nwhen: checks complete\n' "$$USER" > "$@/OWNER"

check-fes:
	python3 -B "$(SCRIPTS)/port_licenses.py" check --tree "$(PORT)" --project PCE
	python3 -B "$(SHELL_DIR)/build.py" check --port "$(PORT)"
	python3 -B "$(SHELL_DIR)/build.py" plan --port "$(PORT)"

$(OUT)/backup.pce: $(SCRIPTS)/mister_pce_diagnostic.py $(MISTEROSS)/diagnostics/mister-pce/hucard.s \
                   $(MISTEROSS)/diagnostics/mister-pce/hucard.cfg | $(OUT)
	python3 -B "$<" --backup "$@"

diagnostic: $(OUT)/backup.pce
	$(MAKE) -C "$(CORE)" BUILD="$(OUT)" "$(OUT)/console/Vpce_console"
	"$(OUT)/console/Vpce_console" "$<"

shell-test: check-fes $(OUT)/backup.pce
	mkdir -p "$(OUT)/shell"
	cp "$(OUT)/OWNER" "$(OUT)/shell/"
	$(VERILATOR) --cc --exe --build -j $(JOBS) --Mdir "$(OUT)/shell" --top-module shell_top \
	    -Wno-PINMISSING -I"$(SHELL_DIR)" -CFLAGS "-I$(CORE)/sim" sim/shell.vlt sim/shell_top.sv \
	    $(addprefix $(PORT)/,$(RTL)) "$(SHELL_DIR)/sys/hps_io.sv" "$(CURDIR)/sim/shell_test.cpp"
	"$(OUT)/shell/Vshell_top" "$(OUT)/backup.pce"

.PHONY: disc-test
disc-test: | $(OUT)
	mkdir -p "$(OUT)/disc"
	cp "$(OUT)/OWNER" "$(OUT)/disc/"
	$(VERILATOR) --cc --exe --build -j $(JOBS) --Mdir "$(OUT)/disc" --top-module pce_sd_disc \
	    -Wall "$(PORT)/rtl/pce_sd_disc.sv" "$(CURDIR)/sim/disc_test.cpp"
	"$(OUT)/disc/Vpce_sd_disc"
