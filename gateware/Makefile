# Build the self-test bitstream:  make        (needs yosys, nextpnr-ice40, icepack)
# Flash it over USB-C #1:          make prog   (needs iceprog)
# The YoWASP builds work too:      make YOSYS=yowasp-yosys NEXTPNR=yowasp-nextpnr-ice40 ICEPACK=yowasp-icepack
TOP     ?= selftest
YOSYS   ?= yosys
NEXTPNR ?= nextpnr-ice40
ICEPACK ?= icepack
ICEPROG ?= iceprog
# idresp.v reply override, e.g. RESP=7520001000000092 (DCSD serial); default = USB cable ID
RESP    ?=

all: $(TOP).bin

$(TOP).json: $(TOP).v
	$(YOSYS) -q -p "read_verilog $<; $(if $(RESP),chparam -set RESP 64'h$(RESP) $(TOP);) synth_ice40 -top $(TOP) -json $@"

$(TOP).asc: $(TOP).json lightning_debug.pcf
	$(NEXTPNR) -q --up5k --package sg48 --freq 12 --pcf lightning_debug.pcf --json $< --asc $@ --report $(TOP).report.json

$(TOP).bin: $(TOP).asc
	$(ICEPACK) $< $@

prog: $(TOP).bin  # or: python3 flash.py $(TOP).bin (pyftdi, no iceprog needed)
	$(ICEPROG) $<

# ---- the same with reticle (github.com/KarpelesLab/reticle), no other tool needed ----
#   make rt TOP=explore        build build/explore.bin
#   make load TOP=explore      load it into the FPGA (gone at power-off; the flash is untouched)
#   make rtflash TOP=explore   write it to the flash
#   make test                  simulate explore.v and check explore.py's decoding of it
# reticle needs registers that start at zero: explore.v builds, the three older designs do not.
RETICLE ?= $(shell command -v reticle || echo $(HOME)/projects/reticle/target/release/reticle)

build/$(TOP).bin: $(TOP).v lightning_debug.rcf
	mkdir -p build
	$(RETICLE) fpga $< --device ice40-up5k-sg48 --constraints lightning_debug.rcf --output-dir build --bitstream $@

rt: build/$(TOP).bin

load: build/$(TOP).bin
	$(RETICLE) program --ice40 $<

rtflash: build/$(TOP).bin
	$(RETICLE) program --ice40 --write-flash $<

test:
	RETICLE=$(RETICLE) python3 explore_test.py

clean:
	rm -rf $(TOP).json $(TOP).asc $(TOP).bin $(TOP).report.json build

.PHONY: all prog clean rt load rtflash test
