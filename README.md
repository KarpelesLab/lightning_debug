# Lightning debug board

A carrier board for an eLabGuy Lightning **male** breakout, for poking at (early)
iPhones from Linux. Plug a phone into the breakout and you get:

- **An FPGA on every Lightning signal pin.** All 12 data/ID contacts (both sides
  of the plug) go to an iCE40UP5K. It can sniff, emulate an accessory/cable chip
  (ID0/ID1), or drive a UART on the data lanes and stream it to the host.
- **USB-C #1 (DEBUG)** to the host. An FT2232H programs the FPGA's flash
  (`iceprog`) and gives a second channel (UART up to 12 Mbaud, or 30 MHz MPSSE)
  for log streaming. This port also powers the board.
- **USB-C #2 (PHONE)** for the phone's own USB. Analog switches connect the
  phone's USB lane straight through to a second host at full 480 Mb/s, or hand
  the lane to the FPGA instead. The FPGA also switches the phone's power (VBUS
  from this port, current-limited to 1 A).

KiCad 10 project: `lightning_debug.kicad_pro`. Board status: **routed, DRC
clean, fab files in `fab/release/`** (see [Status](#status) for what to check
before ordering).

![3D render, isometric](renders/iso.png)

| Top | Bottom |
|-----|--------|
| ![top](renders/top.png) | ![bottom](renders/bottom.png) |

*KiCad's stock libraries have no 3D models for the HRO USB-C receptacles or the
ASE oscillator, so those show only their pads. The breakout itself (J3/J4) is
drawn as its outline.*

## Architecture

```
 USB-C #1 (debug) ──► FT2232H ──ch.A (MPSSE/SPI)──► W25Q128 flash + iCE40 CRESET/CDONE   (iceprog)
       │                  └────ch.B (UART/MPSSE)──► iCE40UP5K bank 1
       └─ 5V ─► AP2112K 3.3 / 1.2 / 1.8

 USB-C #2 (phone) ─D+/D-─► FSUSB42 mux A ─► Lightning side A L0
                       └─► FSUSB42 mux B ─► Lightning side B L0
                                │ (other mux port = FPGA)
                VBUS2 ─► TPS2065C (FPGA PWR_EN, 1A) ─► Lightning PWR (pins 5/12)

 iCE40 bank 0 (VCCIO0, JP2: 3.3V default / 1.8V): L0 A/B (via the muxes), L1 A/B, EXP0-3, EXP5
 iCE40 bank 2 (1.8V):                             ID0/ID1 A/B, button, PWR fault, VBUS2 detect, EXP6
 iCE40 bank 1 (3.3V):                             SPI flash, 12 MHz clock, FT2232H ch.B, mux/power control
```

- **Both sides of the plug go to the FPGA,** so gateware handles orientation.
  GND (pins 1/16) and PWR (pins 5/12) are hard-wired.
- **Lightning pin map** (same on both breakouts):
  - Side A: 1 GND, 2 L0p, 3 L0n, 4 ID0, 5 PWR, 6 L1n, 7 L1p, 8 ID1.
  - Side B is mirrored: pin 17‑k carries the same signal as pin k (16 GND, 15 L0p, 14 L0n, 13 ID0, 12 PWR, 11 L1n, 10 L1p, 9 ID1).
- **Logic levels.** ID0/ID1 are 1.8 V (bank 2). The lanes' level isn't
  documented, so bank 0 is jumper-selectable: 3.3 V by default, 1.8 V via JP2.
- **USB passthrough** goes through analog muxes, not the FPGA, so it keeps
  480 Mb/s. Each mux works like this:

  | OE#  | SEL | Lightning L0 connected to |
  |------|-----|---------------------------|
  | 1    | x   | nothing (power-up default: 10k pull-up) |
  | 0    | 0   | FPGA (HSD1, rated for UART/USB) |
  | 0    | 1   | USB-C #2 (HSD2, USB only) |

  Enable at most one mux toward USB-C #2 at a time: the side the phone is touching.
- **Phone power** comes from USB-C #2 VBUS through the load switch. It is off
  by default (100k pull-down on PWR_EN). Bridge JP1 on 2‑3 instead of 1‑2 to
  power the phone from port 1.
- **33 Ω series resistors** sit on every FPGA ↔ Lightning line. Pull-ups on the
  ID lines are footprinted but not fitted.
- **User I/O:** button SW1, RGB LED (FPGA's constant-current sinks, `SB_RGBA_DRV`),
  and the 10-pin header J5. J5 pinout: 1 GND, 2 VCCIO0, 3–6 EXP0–3, 7 GND,
  8 EXP5, 9 EXP6, 10 +1V8. EXP4 was dropped: FPGA pin 42 could not be routed out
  past its neighbours, so it is left unconnected and J5 pin 7 is an extra GND.

### Solder jumpers

| JP  | default (1-2) | 2-3 |
|-----|---------------|-----|
| JP1 | phone PWR from USB-C #2 VBUS | from USB-C #1 (+5V) |
| JP2 | bank 0 (lanes) at 3.3V | bank 0 at 1.8V |

## Breakout install points (fit only ONE)

The two eLabGuy breakouts have mirrored pinouts, so each has its own footprint:

- **J3: APPLE-LM-BO-V1AV** (vertical plug). Top row is pins 1→8, bottom row 9→16.
- **J4: APPLE-LM-BO-V2A** (horizontal plug). Top row is 9→16, bottom row is
  8→1 with pin 1 at the bottom right. The plug hangs 10.7 mm past the board's
  left edge.

The footprints come from the drawings in `docs/` and are seen from the top,
with the breakout's silkscreen readable. **Before ordering, check one against a
real breakout:** print the PCB 1:1 and confirm the pin‑1 square pad position
and the plug direction. Both footprints have M3/M2 NPTH holes that line up with
the breakouts' own holes, for standoffs.

## Software

- Program the flash: `iceprog top.bin` (FT2232H default VID/PID 0403:6010; the
  EEPROM is optional).
- Logs: channel B shows up as `/dev/ttyUSB1`. UART runs up to 12 Mbaud, with
  RTS/CTS on BDBUS2/3. For more bandwidth, put channel B in MPSSE mode (SPI-like,
  30 MHz) on the same 4 pins.
- Pin constraints for nextpnr: `gateware/lightning_debug.pcf` (for reticle:
  `gateware/lightning_debug.rcf`, the same pins).
- **Bring-up gateware:** `gateware/selftest.v` (`make -C gateware`, then
  `make -C gateware prog`). It uses every pin in the `.pcf`:
  - RGB LED cycles R → G → B.
  - J5 EXP pins output a slow binary count, so each header pin can be checked.
  - `/dev/ttyUSB1` at 115200 8N1 is a console. Any key prints a status line
    (ID lines, L1 and L0 lanes, button, VBUS2, power fault, power and mux
    state). `p` toggles Lightning power, `a`/`b` cycle mux A/B through
    off → FPGA → USB-C #2.
  - Holding the button forces Lightning power off.
  Without iceprog: `python3 gateware/flash.py gateware/selftest.bin` (pyftdi)
  writes, verifies and boots it; `python3 gateware/console.py s` talks to the console.
  It builds with yosys + nextpnr-ice40 (or the pip-installable YoWASP builds, see
  the Makefile): no warnings, 233 LCs, 47 MHz achieved against the 12 MHz clock.

## Lightning ID protocol (as observed)

Captured with `gateware/idcap.v` and decoded with `gateware/sdq.py`. The phone is
the host on its ID pin. An external 10 kΩ pulls the line up to 1.8 V, and both
sides drive it open-drain.

- **Bits:** each bit is a low pulse on a 10.08 µs period, sent LSB first.
  1 = 1.67 µs low, 0 = 6.92 µs low. Each byte is followed by 15.67 µs high.
- **Transactions:** each one starts with a ~13.8 µs low break.
- **Before Lightning power is on:** the phone sends `72 71` every ~100 ms.
- **With power on:** the phone sends `74 18 09 a5` on ID0 and
  `74 98 09 8a` on ID1, alternating between the two pins. After each request
  it sends another break, and the accessory replies after that break.
- **Checksum:** the last byte is CRC-8/Maxim with initial value 0xFF.
- **The reply that works:** `idresp.v` sends `75 10 0c 00 00 00 00 66`
  (the Lightning-to-USB cable ID), with the same bit timing, starting 8 µs
  after that break. The phone then connects USB on the L0 pair of that side.

Gateware in `gateware/` (build any of them with `make TOP=<name>`):

| Design | What it does |
|--------|--------------|
| `selftest.v` | bring-up console (see Software) |
| `idcap.v` | streams every edge on the 4 ID lines and 4 L1 lanes at 12 Mbaud on ttyUSB1. Read it with `idcap.py [secs] --raw f.bin`, decode with `sdq.py f.bin B_ID0` |
| `uartdec.py` | decodes 8N1 UART from an `idcap` raw capture: `uartdec.py f.bin L1B_P 115200` |
| `idresp.v` | `idcap.v` plus a cable-ID responder on all 4 ID lines. It routes the side that answered to USB-C #2. LED: green = power on, blue = replied |
| `explore.v` | capture of the ID lines, L1 and L0, plus a responder whose replies, power and muxes the host sets at run time with `explore.py` (see [Exploring](#exploring-the-protocol-explorev)) |

## Exploring the protocol (`explore.v`)

One bitstream for trying things on a phone without rebuilding. It powers up
with everything off, and `gateware/explore.py` drives it over the same serial
port that carries the capture:

```
make -C gateware load TOP=explore        # into the FPGA only; `rtflash` writes the flash
cd gateware
./explore.py status
./explore.py watch --cycle -t 10         # power-cycle Lightning, decode what the phone does
./explore.py watch --id usb --cycle      # the same, answering 0x74 with the USB cable ID
./explore.py id 20:00:10:00:00:00        # any ID: 6 bytes after the 0x75, CRC appended
./explore.py reply 76 "77 01 02"         # answer another request (first byte 76), CRC appended
./explore.py clear                       # empty the reply table, responder off
./explore.py power off;  ./explore.py mux a fpga
./explore.py watch --id usb --replug     # arm the reply, fake an unplug + replug, watch the phone start over
./explore.py hold b                      # only pull side B's ID lines low for 1 s
./explore.py watch --raw f.bin;  ./explore.py replay f.bin
```

- **What `watch` prints:** each frame on an ID line (who sent it, the bytes,
  the CRC check, how long after the break it started), 115200 baud UART text
  on the lanes named by `--uart` (default L1A_P and L1B_P), and every change
  of the board's state. A frame that repeats the previous one on its line is
  counted, not printed (`--every` prints them all). It ends with the number
  of edges seen on each signal, which is how activity on a lane shows up
  before anything decodes it.
- **The reply table** has 8 slots. A request is the bytes between two
  breaks. If its first byte equals a slot's key, the slot's bytes go back on
  the line that asked, 8 µs after the second break. `id` fills slot 0 for
  key 0x74.
- **L0** is captured too, but the FPGA only sees a side's L0 pair while that
  side's mux is in the `fpga` position.
- **Stream and command formats** are in the header of `explore.v`. The host
  sends commands on the 12 Mbaud line as pulse widths, one byte per bit,
  because the FPGA samples at 12 MHz; each register write is acknowledged in
  the stream.
- **Building:** `explore.v` builds with [reticle](https://github.com/KarpelesLab/reticle)
  (`make rt` / `load` / `rtflash`, pins in `lightning_debug.rcf`). It is
  plain Verilog written for the yosys flow above as well, but that build has
  not been run. `make test` simulates it against a model of the host and
  the phone and checks what `explore.py` decodes.
- **A fake replug** (`explore.py replug`, `watch --replug`). A running phone
  whose ID was answered does not ask again, and switching Lightning power
  off and on does not change that: the ID line's pull-up tells it the
  accessory is still there. What it takes for a replug: the ID lines of its
  side held low with Lightning power off for 2 s, power on, and the ID lines
  released 0.3 s later. It then asks `74 ...`, takes the reply, and with the
  USB cable ID is back on USB within 2 s. Checked on 2026-12-19 on a freshly
  erased phone at its welcome screen that sends the SE 3's requests (it
  enumerates as `05ac:12a8` on a Mac).
  - **Holding the ID lines low alone is not enough** (`hold b`, power left
    as it is). The phone asks again and accepts the reply, but it neither
    charges nor attaches USB: its L0 lines stay low. That was so with the
    reply on ID0 or on ID1 (`--on b_id0`), and with Lightning power on or
    off during the hold.
  - **After an accepted ID the phone sends `72 71`** (`71` is the CRC of
    `72`) about every 103 ms: 13 times when USB then comes up, 16 to 40
    times when it does not. Nothing answers it.
- **iBoot log, live.** With the debug-serial ID active
  (`watch --id dcsd --replug`), force-restarting the phone prints both boot
  stages on L1+ of its side as they happen. Each stage starts with
  `Start of iBoot serial output`; between the two (1.5 s after the first
  stage's last line) the phone asks `74 18 09 a5` again and the responder
  answers again (whether the second stage would print without that answer
  was not tried). Captured on
  2026-12-19: 11 116 bytes, 2 framing errors, banner `iBoot for d49`,
  `Board 0x10 (d49ap)`, `BUILD_TAG: mBoot-18000.122.4`, `CPID:8110`. After
  `End of iBoot serial output` the phone sent `72 71` 80 times, 317 ms
  apart, and nothing more on L1.
- **Power fault on a Mac.** macOS grants an iPhone 2.4 A
  (`UsbPowerSinkAllocation = 2400`). The TPS2065C passes 1 A, so with the
  phone charging through USB-C #2 from a Mac, `pwr_flt_n` goes low for 40 to
  700 ms every few seconds. Seen on 2026-12-19; charging and USB carried on.
- **Second device (2026-12-19): an iPhone XR** (`iPhone11,8`, n841ap,
  CPID 8020, as it later reported itself over USB in DFU mode,
  `SRTG:[iBoot-3865.0.0.4.7]`, on the other board, with the debug-serial ID
  answered). During the observations below its screen was black and it was
  taken for a switched-off phone; it may have been in DFU mode all along.
  On side A. Seen with
  `explore.py`, on a different board from the one above:
  - Its request is `74 00 07 20` (the SE 3 above sends `74 18 09 a5` /
    `74 98 09 8a`), alternating between ID0 and ID1 every 3.75 ms. While it
    asks on one line it holds the other low. Unanswered, it asked 654 times
    on each line in 4.9 s and then stopped.
  - With Lightning power off there is no traffic at all: no `72 71`.
  - Switching Lightning power off for 1 s and on again makes it ask again,
    15 ms after power-on. No replug is needed.
  - It accepts both the USB cable ID and the debug-serial ID: after one
    reply it stops asking, for at least 90 s.
  - After that, nothing: no edge on L1 in 90 s with the debug-serial ID, and
    none on L0 in 15 s with mux A toward the FPGA. Whether the device was
    booted is not known, and USB-C #2 was not on the capturing computer, so
    USB enumeration was not checked.
  - Side B's pins float with nothing touching them: B_ID1 and L1B_P read
    high, L1B_N changes now and then.
- **Ports:** `explore.py` needs pyserial. It uses `/dev/ttyUSB1` on Linux and
  the second `/dev/cu.usbserial-*` on macOS, where 12 Mbaud works with the
  system's FTDI driver; `--port` overrides.

## Reading the phone's logs

**Over Lightning (DCSD serial).** Build the responder with the debug-serial
ID: `make -C gateware TOP=idresp RESP=7520001000000092`.

- After a replug (a reflash alone doesn't make the phone re-identify), the
  phone accepts the ID. It puts its debug UART on L1+ of the active side at
  115200 8N1, and it also brings up USB on L0.
- On a reboot, iBoot prints its banner (board d49ap, build tag, ECID/serial)
  and about 7 KB of trace points. Capture with `idcap.py 90 --raw f.bin` and
  decode with `uartdec.py f.bin L1B_P`.
- Output stops at `End of iBoot serial output`. A retail iOS kernel doesn't log
  to serial without boot-args.
- Tested on an iPhone SE 3 (iOS 26.5.2) with JP2 at 3.3 V, listen-only. The
  edges were clean: median timing error 0.003 bit, no glitches. The 7 framing
  errors in 7.4 KB come from the line going low around the phone's
  reset/boot.
- **The UART runs at 3.0 V.** Measured on an iPhone SE 3: the idle-high on B_L1P
  (breakout pin 10) is 3.0 V. JP2's default 3.3 V bank receives it cleanly
  (VIH 2.0 V). To transmit to the phone, drive open-drain (pull low only, let the
  phone supply the high) rather than push-pull 3.3 V into a 3.0 V input.

**Over USB (syslog relay).**

With `idresp.v` loaded, the phone shows up on USB-C #2 like it would on an Apple
cable, so the libimobiledevice tools work. If the system usbmuxd is running, plain
`idevicesyslog` is enough.

Without root, build usbmuxd from git (it has `--config-dir`) and run it as a
normal user:

```
export USBMUXD_SOCKET_ADDRESS=UNIX:/run/user/$(id -u)/usbmuxd.sock   # path < 108 chars
usbmuxd -f -v -S /run/user/$(id -u)/usbmuxd.sock -P NONE -C ~/.cache/lockdown &
ideviceinfo -s          # iPhone14,6, iOS 26.5.2 on the first test
idevicesyslog
```

- **Pairing:** a phone on the welcome screen pairs without a Trust prompt.
- **The environment variable matters for usbmuxd too:** its pairing preflight
  connects back through libimobiledevice. Without it, the phone never appears
  to clients (lockdown error -8).
- **Tested** on the first board: about 100 log lines/s stream live over the
  passthrough.

## Dumping a phone over USB

`tools/dump_usb.sh` saves what a phone gives a paired USB host, into
`dumps/<ProductType>-<date>/` (not committed: the files carry serial numbers).
It needs the libimobiledevice tools (`brew install libimobiledevice`; macOS
brings its own usbmuxd) and the phone on USB, through the board
(`explore.py watch --id usb --replug`) or a cable.

- **What it saves:** every lockdown domain it knows of, the IO registry
  planes (`IODeviceTree`, `IOService`, `IOPower`, ...), the diagnostics
  relay's answers, 30 s of syslog, and the crash reports.
- **First run, 2026-12-19,** iPhone SE 3 (iOS 26.5.2, unactivated, at the
  welcome screen), through the board on a Mac: pairing succeeded without a
  prompt; 50 files, 2.8 MB. `IOService` is 975 KB, `IODeviceTree` 144 KB;
  the syslog gave 7462 lines in 30 s; three crash-report files came back.
  The MobileGestalt query answers `MobileGestaltDeprecated` on this iOS.

## PCB

- 80 × 50 mm, 4 layers, 1.6 mm:
  - **F.Cu:** signals.
  - **In1:** solid GND plane, the reference for the USB pairs. Only two short low-speed runs (EXP6, L1A_N_F) use it, kept 1 mm away from the USB nets.
  - **In2:** +3V3 pour plus signals; a lower-priority GND pour fills what the +3V3 pour can't reach.
  - **B.Cu:** signals plus GND pour.
- **Rules:** 0.15 mm track, 0.127 mm (5 mil) clearance, 0.5/0.3 mm vias. Power
  nets use 0.5 mm tracks and the USB/L0 nets 0.28 mm. All of this is inside
  JLCPCB's and PCBWay's standard 4-layer process.
- **Thermal and GND vias:** GND vias in the FPGA and FT2232H thermal pads, and
  GND stitching vias across the board.

## Status

**First board (2026-11-17):**
- **USB:** the FT2232H enumerates at high speed as 0403:6010, with ttyUSB0 and ttyUSB1.
- **Flash:** the W25Q128 answers with ID EF 40 18.
- **FPGA:** it boots the self-test from flash (CDONE high after 67 ms).
- **Console:** the channel B UART works in both directions.
- **Mux controls:** they respond. Power-fault and VBUS2 read idle.
- **Button and LEDs:** the button reads correctly, and the RGB LED cycles R → G → B.
- **Lightning power:** with an iPhone attached and a source on USB-C #2
  (JP1 default), the TPS2065C switches on and stays on with no fault. The
  yellow LTG PWR LED lights, and the iPhone powers up. Without a source on
  USB-C #2, the switch sits in UVLO and reports no fault, so check VBUS2
  detect first.
- **USB passthrough works:** with `gateware/idresp.v` answering the
  phone's ID request as a Lightning-to-USB cable, an iPhone (freshly reset, on
  the welcome screen) enumerated on the computer through USB-C #2, the
  FSUSB42 and the breakout. It came up high-speed (480 Mb/s) as `05ac:12a8`,
  all four configurations read cleanly, and it re-enumerated after a replug.
  No long bulk transfer has been tested yet.

- [x] Schematic: ERC clean (0 errors, 0 warnings).
- [x] PCB: placed, routed, DRC clean. That means 0 errors, 0 unconnected, and
      the board matches the schematic. The 4 remaining warnings come from the
      stock USB-C footprints' own silkscreen touching the board edge.
- [x] Gateware: `gateware/selftest.v` places and routes against the `.pcf`
      with every pin used, which confirms the pin file fits the SG48 package
      (banks, global clock input, RGB driver pins).
- [x] Netlist checked pin by pin against the datasheets:
  - **iCE40UP5K:** CRESET_B and CDONE have 10 kΩ pull-ups to SPI_VCCIO1 (3.3 V), as the datasheet asks.
  - **Config flash:** SPI_SO (pin 14) → flash DI, and SPI_SI (pin 17) ← flash DO.
  - **iceprog wiring:** the FT2232H port A pins match what iceprog expects: ADBUS0 SCK, ADBUS1 MOSI, ADBUS2 MISO, ADBUS4 CS, ADBUS6 CDONE, ADBUS7 CRESET.
  - **Pin banks:** IOB pins numbered 9 or lower are in bank 2 (1.8 V): button, power fault, VBUS2 detect, ID lines and EXP6. PWR_EN is on IOB_13b, which is bank 1 (3.3 V), and the TPS2065C's EN threshold is up to 2.0 V.
  - **FT2232H:** internal 1.8 V regulator wired to VCORE; VPHY/VPLL filtered through a ferrite; 12 kΩ 1 % REF resistor; TEST tied to GND; 93LC56B EEPROM with the 2.2 kΩ DO resistor.
  - **FSUSB42 (MSOP-10):** pinout matches the onsemi datasheet. SEL/OE are driven at 3.3 V (VIH 1.3 V). The defaults are OE high (disconnected) and SEL low (FPGA).
  - **Regulators, switch, ESD:** AP2112K, TPS2065C (DBV) and USBLC6-2SC6 pinouts match. USB-C CC pins have 5.1 kΩ to GND on both ports.
  - **VCCPLL:** the 100 Ω + 10 µF + 100 nF RC filter is the recommended "RC-based noise filter" (TN1252).
  - **RGB sinks:** the pins are rated 0–3.5 V regardless of VCCIO, so 3.3 V LED anodes are fine.
  - **VPP_2V5:** on 3.3 V, which master SPI configuration needs (≥ 2.3 V).
- [ ] **Signal integrity of the phone USB passthrough.** On the first board it
      enumerates fine at 480 Mb/s (see above). The margin is unmeasured, and
      what follows still applies to a future revision. The USB2 D± and L0
      lanes (USB-C #2 → USBLC6 → FSUSB42 → breakout) were autorouted as
      separate 0.28 mm tracks, not coupled 90 Ω pairs.
      - The F.Cu parts sit over the solid In1 GND plane.
      - The parts on In2/B.Cu, about 30 mm per lane on the J3↔J4 legs and
        the mux → FPGA runs, often have no plane on the adjacent layer, because
        those two signal layers face each other across 0.2 mm. There the
        impedance is well above 90 Ω.
      - `tools/pour_islands.py` already rescues what pour it can with GND vias.
      - The two install points also leave a ~25 mm open stub on each lane from
        the unused connector.
      - FT2232H USB (USB-C #1) is short and fully referenced.
      - Expect full-speed and probably high-speed to work, but if the phone link
        has to be robust at 480 Mb/s, hand-route those lanes as coupled pairs
        on F.Cu or over a reserved GND area.
- [ ] Verify one breakout footprint 1:1 against the real part (see above).
- [x] LCSC part numbers: every BOM line has one, checked against the JLCPCB
      parts library (exact MPN, in stock) on 2026-11-09.

## Ordering (JLCPCB / PCBWay)

```
python3 tools/export_fab.py            # refuses while the board has unrouted nets / DRC errors
python3 tools/export_fab.py --preview  # dry run -> fab/UNROUTED-PREVIEW/ (DO NOT ORDER)
```

The script runs DRC first, then writes `fab/release/` (committed in this repo):

| File | JLCPCB | PCBWay |
|------|--------|--------|
| `lightning_debug-gerbers.zip` | "Add gerber file" | "Quick-order PCB" upload |
| `jlcpcb/bom.csv`, `jlcpcb/cpl.csv` | Assembly → BOM / CPL | – |
| `pcbway/bom.csv`, `pcbway/centroid.csv` | – | Assembly → BOM / Centroid |
| `assembly-excluded.txt` | parts you fit yourself (breakout, J5 header, DNP) | same |

PCB options to select:
- 4 layers, 1.6 mm thick, 80 × 50 mm, FR-4, 1 oz outer copper.
- Min track/space 0.15/0.127 mm, min via 0.3/0.5 mm.
- Impedance control on, for the USB pairs. Choose the fab's stackup (for
  JLCPCB, e.g. JLC04161H-7628).
- Assembly on the top side only. Every SMD part is on top.

Before you pay:
- **Part numbers.** `tools/parts.csv` has an LCSC number (JLCPCB) and
  manufacturer/MPN (PCBWay) for every BOM line. All were checked against
  the JLCPCB library on 2026-11-09: exact MPN match, in stock.
  - The resistors, most capacitors, the ferrite, the 12 MHz crystal, the red
    LED and the flash are JLCPCB basic parts. The rest are extended parts,
    which carry a per-part setup fee.
  - Watch the stock on the FT2232HQ (C193662, about 55 at the time) and the
    iCE40UP5K. The iCE40 is the tray variant ICE40UP5K-SG48I (C2678152), the
    same chip as the -SG48ITR reel part named in the schematic.
  - The status LEDs are the KENTO KT-0603 series, because the usual Everlight
    0603 LEDs were out of stock.
- **Rotation.** Check part rotation in the fab's placement preview, especially
  for the QFNs, SOT-23s, SOICs and USB-C connectors. KiCad's zero orientation
  and JLCPCB/PCBWay's don't always agree, and both let you fix it in their viewer.
- **Origin.** CPL coordinates use the board's bottom-left corner as origin
  (drill/place origin), with Y pointing up.

## Regenerating

The KiCad files were bootstrapped by the scripts in `tools/`. You can edit the
schematic and PCB in KiCad directly. To redo everything from the scripts:

```
python3 tools/gen_symlib.py && python3 tools/gen_footprints.py
python3 tools/gen_schematic.py && kicad-cli sch upgrade lightning_debug.kicad_sch
kicad-cli sch export netlist --format kicadxml -o /tmp/net.xml lightning_debug.kicad_sch
python3 tools/gen_pcb.py /tmp/net.xml        # WARNING: overwrites the PCB (placement, no tracks)
python3 tools/autoroute.py                   # Freerouting, headless
python3 tools/finish_route.py                # rip-up/re-route what is left, GND stitching
python3 tools/pour_islands.py                # In2 GND fill + GND vias so pour islands survive
python3 tools/silk.py                        # place reference designators
```

- `autoroute.py` runs [Freerouting](https://github.com/freerouting/freerouting) 2.x
  **headless** (`--gui.enabled=false`, no `DISPLAY`, `java.awt.headless`). It uses
  the newest `~/.local/share/freerouting/freerouting-2.*.jar` and a Java 25
  runtime for 2.5+ (or set `FREEROUTING_JAR` / `FREEROUTING_JAVA`).
- `finish_route.py` is a small grid A* router built on KiCad's own geometry. It:
  - takes the autorouter's open connections from KiCad's DRC report;
  - keeps In1 free of tracks, except as a last resort for low-speed nets, 1 mm from the USB nets;
  - rips up neighbours only when plain routing makes no progress.
- The autorouter results depend on placement. The committed board comes from
  several placement variants (`PCB_U7`/`PCB_MARGIN` knobs in `gen_pcb.py`). The
  one routed and committed had the FPGA rotated 90°. Even then, the last
  connection (EXP4) was dropped by hand, so a fresh run won't necessarily come
  out clean.

Refresh the 3D renders:

```
kicad-cli pcb render -o renders/top.png --side top --quality high --background opaque -w 1600 -h 1000 --zoom 1.1 lightning_debug.kicad_pcb
kicad-cli pcb render -o renders/bottom.png --side bottom --quality high --background opaque -w 1600 -h 1000 --zoom 1.1 lightning_debug.kicad_pcb
kicad-cli pcb render -o renders/iso.png --quality high --background opaque --perspective --rotate '-50,0,-30' -w 1600 -h 1000 --zoom 0.9 lightning_debug.kicad_pcb
```
