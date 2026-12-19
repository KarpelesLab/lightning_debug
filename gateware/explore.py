#!/usr/bin/env python3
"""Host side of explore.v: program the ID responder, switch power and muxes, decode the capture.

    explore.py status
    explore.py power on|off
    explore.py mux a|b off|fpga|usb
    explore.py id usb|dcsd|<hex>        answer 0x74 with this ID (CRC appended), enable the responder
                 [--on b_id0]           ... only on these ID lines (the line answered tells the phone
                                        which way round the plug is)
    explore.py reply <key> <hex>        answer requests starting with <key>; --slot N (default 1)
    explore.py clear                    empty the reply table, disable the responder
    explore.py replug                   fake an unplug and replug: ID lines low and power off for 2 s,
                                        power on, ID lines released. The phone starts over.
    explore.py hold <lines> [secs]      pull ID lines low (e.g. b, a_id0, all), release after secs (default 1)
    explore.py watch [-t secs]          decode live: ID traffic, UART on the lanes, board state
                 [--id ...] [--cycle]   set the ID / power-cycle Lightning first
                 [--replug]             then fake an unplug and replug
                 [--hold b]             then only hold ID lines low for 1 s
                 [--no-usb]             leave the muxes alone (e.g. after `mux a fpga`, to watch L0)
                 [--raw f.bin]          keep the raw stream
    explore.py replay f.bin             decode a saved stream

Needs pyserial for anything that talks to the board. --port picks the FT2232H
channel B serial port (default: /dev/ttyUSB1, or the second /dev/cu.usbserial-*).
"""
import argparse, glob, sys, time

TICK = 1 / 12e6
US = TICK * 1e6                                   # microseconds per tick
ID_NAMES = ["A_ID0", "A_ID1", "B_ID0", "B_ID1"]
LANE_NAMES = ["L1A_P", "L1A_N", "L1B_P", "L1B_N", "L0A_P", "L0A_N", "L0B_P", "L0B_N"]
MUX = ["off", "fpga", "usb", "?"]
# ID replies seen to work on this board (README): 6 bytes after the 0x75
PRESETS = {"usb": "10 0c 00 00 00 00", "dcsd": "20 00 10 00 00 00"}


def crc8(data):
    """CRC-8/Maxim (reflected 0x31), initial value 0xFF."""
    c = 0xFF
    for b in data:
        c ^= b
        for _ in range(8):
            c = (c >> 1) ^ 0x8C if c & 1 else c >> 1
    return c


class State:
    """One record's 29 state bits (layout in explore.v)."""
    def __init__(self, s):
        self.s = s
        self.ids = (s >> 25) & 15                 # bit 3 = A_ID0 ... bit 0 = B_ID1
        self.lanes = (s >> 17) & 255              # bit 7 = L1A_P ... bit 0 = L0B_N
        self.drv = (s >> 13) & 15
        self.pwr, self.flt_n, self.vbus2, self.btn_n = (s >> 12) & 1, (s >> 11) & 1, (s >> 10) & 1, (s >> 9) & 1
        self.muxa, self.muxb = (s >> 7) & 3, (s >> 5) & 3
        self.ren, self.auto = (s >> 4) & 1, (s >> 3) & 1
        self.ack, self.nak, self.dropped = (s >> 2) & 1, (s >> 1) & 1, s & 1

    def board(self):
        return (f"pwr={'on' if self.pwr else 'off'} fault={'no' if self.flt_n else 'YES'} vbus2={self.vbus2} "
                f"button={'up' if self.btn_n else 'down'} muxA={MUX[self.muxa]} muxB={MUX[self.muxb]} "
                f"responder={'on' if self.ren else 'off'}{'+auto-usb' if self.auto else ''}"
                + (" DROPPED-RECORDS" if self.dropped else ""))

    def pins(self):
        return ("ID " + "".join(str((self.ids >> (3 - i)) & 1) for i in range(4))
                + "  L1 " + "".join(str((self.lanes >> (7 - i)) & 1) for i in range(4))
                + "  L0 " + "".join(str((self.lanes >> (3 - i)) & 1) for i in range(4)))


class Records:
    """Byte stream -> (time in ticks, state bits). Feed it any chunks."""
    def __init__(self):
        self.buf = bytearray()
        self.t = 0
        self.skipped = 0

    def feed(self, data):
        self.buf += data
        b, i, out = self.buf, 0, []
        while i + 6 <= len(b):
            if not b[i] & 0x80 or any(x & 0x80 for x in b[i + 1:i + 6]):
                i += 1
                self.skipped += 1
                continue
            v = b[i] & 0x7F
            for x in b[i + 1:i + 6]:
                v = (v << 7) | x
            self.t += v & 0x1FFF
            out.append((self.t, v >> 13))
            i += 6
        del b[:i]
        return out


class Sdq:
    """One ID line: lows -> frames. A frame is the bytes one side sent between breaks."""
    def __init__(self, name, emit):
        self.name, self.emit = name, emit
        self.level, self.fall, self.who = None, None, 0
        self.bits, self.t0, self.sender, self.last_fall, self.brk_end = [], None, None, None, None
        self.breaks = 0

    def flush(self):
        if not self.bits:
            return
        by = [sum(v << j for j, v in enumerate(self.bits[i:i + 8])) for i in range(0, len(self.bits) - len(self.bits) % 8, 8)]
        self.emit(dict(line=self.name, t=self.t0, sender="board" if self.sender else "phone", data=bytes(by),
                       extra_bits=len(self.bits) % 8,
                       after_break=None if self.brk_end is None else (self.t0 - self.brk_end) * US))
        self.bits, self.brk_end = [], None

    def edge(self, t, level, drv):
        if self.level is None:
            self.level = level
        if level == self.level:
            if self.bits and (t - self.last_fall) * US > 200:     # line went quiet
                self.flush()
            return
        self.level = level
        if not level:
            if self.bits and (drv != self.sender or (t - self.last_fall) * US > 200):
                self.flush()
            self.fall, self.who = t, drv
            return
        if self.fall is None:
            return
        low = (t - self.fall) * US
        if low > 11:
            self.flush()
            self.breaks += 1
            self.brk_end = t
        else:
            if not self.bits:
                self.t0, self.sender = self.fall, self.who
            self.bits.append(1 if low < 4 else 0)
            self.last_fall = self.fall


class Uart:
    """One lane: 8N1 bytes, sampled mid-bit from the edge times."""
    def __init__(self, name, baud, emit):
        self.name, self.bit, self.emit = name, 12e6 / baud, emit
        self.level, self.start, self.edges = None, None, []
        self.errors = 0

    def finish(self):
        """Decode the byte in progress (its last edge is in, or the capture ended)."""
        if self.start is None:
            return
        b, lv, k = 0, 0, 0
        def at(x):
            nonlocal lv, k
            while k < len(self.edges) and self.edges[k][0] <= x:
                lv = self.edges[k][1]
                k += 1
            return lv
        for n in range(8):
            b |= at(self.start + (1.5 + n) * self.bit) << n
        if at(self.start + 9.5 * self.bit):
            self.emit(self.name, self.start + 10 * self.bit, b)
        else:
            self.errors += 1
        self.start = None

    def edge(self, t, level):
        if self.start is not None and t > self.start + 9.5 * self.bit:
            self.finish()
        if self.level is None:                    # first record: no edge yet
            self.level = level
        if level == self.level:
            return
        self.level = level
        if self.start is None:
            if not level:
                self.start, self.edges = t, []
        else:
            self.edges.append((t, level))


class Decoder:
    """Records -> printed lines. `out` gets each line; counters are kept for the summary."""
    def __init__(self, out=print, uart=("L1A_P", "L1B_P"), baud=115200, quiet_board=False, every=False):
        self.sink, self.rec = out, Records()
        self.pend = []                            # lines waiting to be printed in time order
        self.frames, self.state, self.t = [], None, 0
        self.edges = {n: 0 for n in ID_NAMES + LANE_NAMES}
        self.sdq = [Sdq(n, self.frame) for n in ID_NAMES]
        self.uarts = {LANE_NAMES.index(n): Uart(n, baud, self.byte) for n in uart}
        self.text = {n: bytearray() for n in uart}
        self.text_t = {}
        self.uart_bytes = {n: 0 for n in uart}
        self.quiet_board = quiet_board
        self.every = every                        # print repeated frames too
        self.rep = {}                             # line -> [frame key, repeats, first repeat t, last t]

    def out(self, t, text):
        self.pend.append((t, len(self.pend), text))

    def drain(self, upto=None):
        """Print the lines older than `upto` ticks, oldest first (frames are only known once they end)."""
        self.pend.sort()
        n = len(self.pend) if upto is None else sum(1 for p in self.pend if p[0] <= upto)
        for t, _, text in self.pend[:n]:
            self.sink(f"{t * TICK * 1e3:12.3f} ms  {text}")
        self.pend = [(t, i, text) for i, (t, _, text) in enumerate(self.pend[n:])]

    def repeats(self, line):
        r = self.rep.get(line)
        if r and r[1]:
            every = f", every {(r[3] - r[2]) / (r[1] - 1) * TICK * 1e3:.2f} ms" if r[1] > 1 else ""
            self.out(r[3], f"{line}  ... the same {r[1]} more time{'s' if r[1] > 1 else ''}{every}")
            r[1] = 0

    def frame(self, f):
        self.frames.append(f)
        d = f["data"]
        if not self.every:                        # a frame identical to the last one on its line (and from
            key = (f["sender"], d, f["extra_bits"])   # the same side) is counted, not printed
            r = self.rep.get(f["line"])
            if r and r[0] == key:
                if not r[1]:
                    r[2] = f["t"]
                r[1] += 1
                r[3] = f["t"]
                return
            self.repeats(f["line"])
            self.rep[f["line"]] = [key, 0, 0, 0]
        crc = "" if len(d) < 2 else "  crc ok" if crc8(d[:-1]) == d[-1] else f"  CRC BAD (want {crc8(d[:-1]):02x})"
        extra = f" +{f['extra_bits']} bits" if f["extra_bits"] else ""
        gap = "" if f["after_break"] is None else f"  ({f['after_break']:.1f} us after break)"
        self.out(f["t"], f"{f['line']}  {f['sender']}  {d.hex(' ')}{extra}{crc}{gap}")

    def byte(self, name, t, b):
        self.uart_bytes[name] += 1
        buf = self.text[name]
        self.text_t[name] = t                     # a line is stamped with the end of its last byte
        buf.append(b)
        if b == 0x0A or len(buf) >= 120:
            self.flush_text(name)

    def flush_text(self, name):
        buf = self.text[name]
        if buf:
            s = bytes(buf).decode("utf-8", "backslashreplace").replace("\t", "    ")
            s = "".join(c if c.isprintable() else "" if c in "\r\n" else f"\\x{ord(c):02x}" for c in s)
            if s:
                self.out(self.text_t[name], f"{name}  uart  {s}")
            buf.clear()

    def feed(self, data):
        for t, s in self.rec.feed(data):
            st, old = State(s), self.state
            self.t = t
            if old is None:
                self.out(t, f"start  {st.pins()}  {st.board()}")
            else:
                ch = (st.ids ^ old.ids) << 8 | (st.lanes ^ old.lanes)
                for i, n in enumerate(ID_NAMES + LANE_NAMES):
                    if (ch >> (11 - i)) & 1:
                        self.edges[n] += 1
                if not self.quiet_board and (s ^ old.s) & 0x1FF9:       # power, fault, vbus2, button, muxes, responder, dropped
                    self.out(t, f"board  {st.board()}")
            for i, q in enumerate(self.sdq):
                q.edge(t, (st.ids >> (3 - i)) & 1, (st.drv >> (3 - i)) & 1)
            for i, u in self.uarts.items():
                u.edge(t, (st.lanes >> (7 - i)) & 1)
            for n, buf in self.text.items():
                if buf and (t - self.text_t[n]) * TICK > 0.02:
                    self.flush_text(n)
            self.state = st
        self.drain(self.t - 300_000)              # 25 ms: longer than a frame or a UART line's idle flush

    def finish(self):
        for q in self.sdq:
            q.flush()
        for u in self.uarts.values():
            u.finish()
        for line in list(self.rep):
            self.repeats(line)
        for n in self.text:
            self.flush_text(n)
        self.drain()
        act = {n: c for n, c in self.edges.items() if c}
        self.sink(f"# {self.t * TICK:.3f} s; edges: {act or 'none'}; breaks: "
                 f"{ {q.name: q.breaks for q in self.sdq if q.breaks} or 'none'}"
                 + (f"; uart bytes: { {n: c for n, c in self.uart_bytes.items() if c} }" if any(self.uart_bytes.values()) else "")
                 + (f"; uart framing errors: { {u.name: u.errors for u in self.uarts.values() if u.errors} }" if any(u.errors for u in self.uarts.values()) else "")
                 + (f"; {self.rec.skipped} stream bytes skipped" if self.rec.skipped else ""))


def frame_bytes(addr, data):
    """A register write as the bytes to send: one byte per bit, 0xFC = 1, 0xE0 = 0."""
    v = (addr << 16) | (data << 8) | (addr ^ data ^ 0x5A)
    return bytes(0xFC if (v >> (23 - i)) & 1 else 0xE0 for i in range(24))


def find_port():
    mac = sorted(glob.glob("/dev/cu.usbserial-*"))
    if len(mac) >= 2:
        return mac[1]
    return "/dev/ttyUSB1"


class Board:
    def __init__(self, port=None, decoder=None, raw=None):
        import serial
        self.ser = serial.Serial(port or find_port(), 12_000_000, timeout=0.02)
        self.ser.reset_input_buffer()
        time.sleep(0.05)                          # the driver may still hand over bytes from before
        self.ser.reset_input_buffer()
        self.dec = decoder or Decoder(out=lambda s: None)
        self.raw = raw

    def pump(self, secs):
        end = time.time() + secs
        while True:
            data = self.ser.read(65536)
            if data:
                if self.raw:
                    self.raw.write(data)
                self.dec.feed(data)
            if time.time() >= end:
                return

    def state(self):
        for _ in range(50):
            if self.dec.state is not None:
                return self.dec.state
            self.pump(0.02)
        sys.exit("no records from the board: is explore.bin loaded, and is this the right port?")

    def write(self, addr, data):
        for _ in range(4):
            before = self.state()
            self.ser.write(frame_bytes(addr, data))
            self.ser.flush()
            for _ in range(25):
                self.pump(0.01)
                now = self.dec.state
                if now.ack != before.ack:
                    return
                if now.nak != before.nak:
                    break
        sys.exit(f"register {addr} write was not acknowledged")

    def table(self, slot, key, reply):
        if not 1 <= len(reply) <= 30:
            sys.exit("a reply is 1 to 30 bytes")
        self.write(3, slot * 32)
        for b in [key, len(reply), *reply]:
            self.write(4, b)

    def clear_slot(self, slot):
        self.write(3, slot * 32 + 1)
        self.write(4, 0)


def hold_mask(arg):
    """'all', 'a', 'b' or line names separated by commas -> reg 6 bits."""
    m = 0
    for w in arg.upper().split(","):
        hit = [i for i, n in enumerate(ID_NAMES) if w == "ALL" or n == w or n.startswith(w + "_")]
        if not hit:
            sys.exit(f"no ID line called {w}")
        for i in hit:
            m |= 8 >> i
    return m


def replug(b, lines="all", secs=2.0):
    """What the phone takes for unplugging and plugging back in: ID lines low with Lightning power
    and the muxes off, then power on, then the ID lines released. Leaves power on."""
    b.write(6, hold_mask(lines))
    b.write(0, 0)
    b.write(1, 0)
    b.pump(secs)
    b.write(0, 1)
    b.pump(0.3)
    b.write(6, 0)


def id_reply(arg):
    """'usb', 'dcsd' or hex: 6 bytes (0x75 is prepended), 7 bytes, or 8 with the CRC."""
    b = bytes.fromhex(PRESETS.get(arg, arg).replace(":", " "))
    if len(b) == 6:
        b = b"\x75" + b
    if len(b) == 7:
        b += bytes([crc8(b)])
    if len(b) != 8:
        sys.exit("an ID is 6, 7 or 8 bytes")
    if crc8(b[:-1]) != b[-1]:
        print(f"warning: sending CRC {b[-1]:02x}, the right one is {crc8(b[:-1]):02x}", file=sys.stderr)
    return b


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--port")
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("status")
    p = sub.add_parser("power"); p.add_argument("state", choices=["on", "off"])
    p = sub.add_parser("mux"); p.add_argument("which", choices=["a", "b"]); p.add_argument("mode", choices=MUX[:3])
    p = sub.add_parser("id"); p.add_argument("id"); p.add_argument("--no-usb", action="store_true", help="do not route the answered side to USB-C #2")
    p.add_argument("--on", metavar="LINES", default="all", help="answer only on these ID lines, e.g. b_id0 (default all)")
    p = sub.add_parser("reply"); p.add_argument("key"); p.add_argument("hex"); p.add_argument("--slot", type=int, default=1, choices=range(8)); p.add_argument("--no-crc", action="store_true")
    sub.add_parser("clear")
    sub.add_parser("replug")
    p = sub.add_parser("hold"); p.add_argument("lines"); p.add_argument("secs", type=float, nargs="?", default=1.0)
    for name in ("watch", "replay"):
        p = sub.add_parser(name)
        p.add_argument("--uart", default="L1A_P,L1B_P", help="lanes to decode as UART (default %(default)s; '' for none)")
        p.add_argument("--baud", type=float, default=115200)
        p.add_argument("--every", action="store_true", help="print every frame, also the ones that repeat the last")
        if name == "replay":
            p.add_argument("file")
        else:
            p.add_argument("-t", "--time", type=float, default=10)
            p.add_argument("--raw")
            p.add_argument("--id")
            p.add_argument("--on", metavar="LINES", default="all", help="with --id: answer only on these ID lines, e.g. b_id0")
            p.add_argument("--no-usb", action="store_true")
            p.add_argument("--replug", action="store_true", help="then fake an unplug and replug (see `replug`)")
            p.add_argument("--hold", metavar="LINES", help="then pull these ID lines low for 1 s (a fake unplug), e.g. b")
            p.add_argument("--cycle", action="store_true", help="Lightning power off for 1 s, then on, before watching")
    a = ap.parse_args()

    if a.cmd in ("watch", "replay"):
        dec = Decoder(uart=[n for n in a.uart.upper().split(",") if n], baud=a.baud, every=a.every)
        if a.cmd == "replay":
            dec.feed(open(a.file, "rb").read())
            dec.finish()
            return
        raw = open(a.raw, "wb") if a.raw else None
        b = Board(a.port, dec, raw)
        if a.cycle:
            b.write(0, 0)
            if not a.no_usb:                      # drop the last USB route; with --no-usb the muxes are yours
                b.write(1, 0)
        if a.id:
            b.table(0, 0x74, id_reply(a.id))
            b.write(7, 15 & ~hold_mask(a.on))
            b.write(5, 1 | (0 if a.no_usb else 2))
        if a.cycle:
            b.pump(1.0)
            b.write(0, 1)
        if a.replug:
            replug(b)
        if a.hold:
            b.write(6, hold_mask(a.hold))
            b.pump(1.0)
            b.write(6, 0)
        try:
            b.pump(a.time)
        except KeyboardInterrupt:
            pass
        dec.finish()
        return

    b = Board(a.port)
    st = b.state()
    if a.cmd == "power":
        b.write(0, int(a.state == "on"))
    elif a.cmd == "mux":
        modes = [st.muxa, st.muxb]
        modes["ab".index(a.which)] = MUX.index(a.mode)
        b.write(1, modes[0] | (modes[1] << 2))
    elif a.cmd == "id":
        b.table(0, 0x74, id_reply(a.id))
        b.write(7, 15 & ~hold_mask(a.on))
        b.write(5, 1 | (0 if a.no_usb else 2))
    elif a.cmd == "reply":
        data = bytes.fromhex(a.hex)
        if not a.no_crc:
            data += bytes([crc8(data)])
        b.table(a.slot, int(a.key, 16), data)
    elif a.cmd == "replug":
        replug(b)
    elif a.cmd == "hold":
        b.write(6, hold_mask(a.lines))
        b.pump(a.secs)
        b.write(6, 0)
    elif a.cmd == "clear":
        for slot in range(8):
            b.clear_slot(slot)
        b.write(5, 0)
    b.pump(0.05)
    st = b.dec.state
    print(st.pins(), " ", st.board())


if __name__ == "__main__":
    main()
