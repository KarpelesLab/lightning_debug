#!/usr/bin/env python3
"""Simulate explore.v with explore_tb.v and check what explore.py decodes from it.

    python3 explore_test.py            (uses reticle; SIM="iverilog" to use Icarus)
"""
import os, shutil, subprocess, sys, tempfile
here = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, here)
import explore

reticle = os.environ.get("RETICLE") or shutil.which("reticle") or os.path.expanduser("~/projects/reticle/target/release/reticle")
src = [os.path.join(here, f) for f in ("explore_tb.v", "explore.v")]
if os.environ.get("SIM") == "iverilog":
    with tempfile.TemporaryDirectory() as d:
        subprocess.run(["iverilog", "-o", d + "/tb", "-s", "explore_tb", *src], check=True)
        text = subprocess.run(["vvp", d + "/tb"], check=True, capture_output=True, text=True).stdout
else:
    text = subprocess.run([reticle, "sim", "--top", "explore_tb", *src], check=True, capture_output=True, text=True).stdout
assert "framing error" not in text, "the FPGA's UART output has a framing error"
stream = bytes(int(l.split()[1], 16) for l in text.splitlines() if l.startswith("TX "))
assert len(stream) > 1000 and len(stream) % 6 == 0, len(stream)

lines, states = [], []
dec = explore.Decoder(out=lines.append)
feed = dec.rec.feed
def tap(data):
    out = feed(data)
    states.extend(explore.State(s) for _, s in out)
    return out
dec.rec.feed = tap
for i in range(0, len(stream), 7):          # odd chunks: records split across feeds
    dec.feed(stream[i:i + 7])
dec.finish()
print("\n".join(lines))

fails = []
def check(what, ok):
    print(("ok    " if ok else "FAIL  ") + what)
    if not ok:
        fails.append(what)

f = [(x["line"], x["sender"], x["data"].hex(" ")) for x in dec.frames]
check("frames, in order", f == [
    ("B_ID0", "phone", "74 18 09 a5"),                      # responder off: no reply
    ("B_ID0", "phone", "74 18 09 a5"),
    ("B_ID0", "board", "75 10 0c 00 00 00 00 66"),
    ("A_ID1", "phone", "76 55"),
    ("A_ID1", "board", "77 01 02"),
    ("A_ID1", "phone", "72 71"),                            # no slot: no reply
])
gaps = [x["after_break"] for x in dec.frames if x["sender"] == "board"]
check(f"replies start 8 us after the break {gaps}", all(g is not None and 7.9 < g < 8.6 for g in gaps))
check("no stray bits", all(x["extra_bits"] == 0 for x in dec.frames))
check("nothing skipped in the stream", dec.rec.skipped == 0)

def toggles(name):
    v = [getattr(s, name) for s in states]
    return sum(a != b for a, b in zip(v, v[1:]))
check(f"21 register writes acknowledged ({toggles('ack')})", toggles("ack") == 21)
check(f"one frame refused ({toggles('nak')})", toggles("nak") == 1)
check("no record dropped", not any(s.dropped for s in states))
mux = []
for s in states:
    if not mux or mux[-1] != (s.muxa, s.muxb):
        mux.append((s.muxa, s.muxb))
# off; B answered -> B on USB; A answered -> A on USB; by hand A usb + B fpga; both usb -> B off
check(f"mux modes {mux}", mux == [(0, 0), (0, 2), (2, 0), (2, 1), (2, 0)])
check("power and responder bits", (states[0].pwr, states[0].ren, states[0].auto) == (0, 0, 0)
      and (states[-1].pwr, states[-1].ren, states[-1].auto) == (1, 1, 1))
check("UART on L1B_P", any(l.endswith("L1B_P  uart  Hi") for l in lines) and dec.uart_bytes["L1B_P"] == 3)
times = [float(l.split()[0]) for l in lines if not l.startswith("#")]
check("lines print in time order", times == sorted(times))
sys.exit(1 if fails else 0)
