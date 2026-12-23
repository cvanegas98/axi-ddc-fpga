"""Runs the ddc on the board and checks every captured sample against the
bit exact model.

  pip install pyserial numpy
  python host/board_test.py COM5                 default two tone test, R = 16
  python host/board_test.py COM5 --all           default test at R = 16, 32, 64
  python host/board_test.py COM5 --nco 24e6 --fa 23.9e6 --fb 26.5e6 --log2r 5
  python host/board_test.py COM5 --fm            the fm receiver, on two test tones
  python host/board_test.py COM5 --plot          also save a spectrum in docs/

Protocol (uart_axil_bridge): 'W' addr d3 d2 d1 d0 -> 'k',  'R' addr -> d3 d2 d1 d0.
Order of the bring-up, so the first thing that fails says what's broken:
  1. ID reads 0xDDC00400            (serial link + bridge + register block)
  2. config writes read back         (write path)
  3. CLEAR + SRC_EN, CAP_COUNT = 4096 (the settings crossed over, the datapath is moving)
  4. N samples match the model       (the datapath is right)

The capture fifo holds 4096 samples and fills up before the first read, which
stalls the whole ddc. Reading more than 4096 (the default is 5000) is what
checks the samples made after a stall, not just the ones already waiting.
"""

import argparse
import os
import sys
import time

import serial

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "model"))
import ddc_model as m                     # noqa: E402
from gen_vectors import BOARD, FM_BOARD, board_expected, fm_expected   # noqa: E402

ID, CTRL, NCO_INC, LOG2R, SRC_INC_A, SRC_INC_B, CAP_COUNT, CAP_DATA = range(0, 32, 4)


class Board:
    def __init__(self, port):
        self.s = serial.Serial(port, 115200, timeout=1)
        time.sleep(0.1)
        self.s.reset_input_buffer()

    def write(self, addr, val):
        self.s.write(bytes([ord("W"), addr]) + val.to_bytes(4, "big"))
        ack = self.s.read(1)
        if ack != b"k":
            raise IOError("no ack for write to 0x%02x (got %r)" % (addr, ack))

    def read(self, addr):
        self.s.write(bytes([ord("R"), addr]))
        d = self.s.read(4)
        if len(d) != 4:
            raise IOError("read of 0x%02x timed out" % addr)
        return int.from_bytes(d, "big")


def step(name, ok, detail=""):
    print("  %-34s %s %s" % (name, "ok" if ok else "FAIL", detail))
    if not ok:
        sys.exit(1)


def run(b, n, log2r, f_nco, f_a, f_b, plot=False, fm=False):
    print(("fm receiver, " if fm else "") + "R = %d, nco %.4g MHz, tone A %.4g MHz, tone B %.4g MHz, %d samples"
          % (1 << log2r, f_nco / 1e6, f_a / 1e6, f_b / 1e6, n))
    cfg = {NCO_INC: m.freq_to_inc(f_nco), LOG2R: log2r,
           SRC_INC_A: m.freq_to_inc(f_a), SRC_INC_B: m.freq_to_inc(f_b)}
    for a, v in cfg.items():
        b.write(a, v)
    bad = [a for a, v in cfg.items() if b.read(a) != v]
    step("config reads back", not bad, "" if not bad else "regs %s" % bad)

    b.write(CTRL, 0xB if fm else 0x3)      # CLEAR + SRC_EN, and FM
    time.sleep(0.05)
    cnt = b.read(CAP_COUNT)
    step("capture fifo full, ddc stalled", cnt == 4096, "(%d samples waiting)" % cnt)

    want = (fm_expected if fm else board_expected)(n, log2r, f_nco, f_a, f_b)
    got = [b.read(CAP_DATA) for _ in range(n)]
    errs = [k for k in range(n) if got[k] != want[k]]
    step("%d samples bit exact vs model" % n, not errs,
         "" if not errs else "%d wrong, first at %d: got %08x want %08x"
         % (len(errs), errs[0], got[errs[0]], want[errs[0]]))
    b.write(CTRL, 0x0)

    if plot:
        save_plot(got, log2r, f_nco, f_a, f_b)


def save_plot(words, log2r, f_nco, f_a, f_b):
    import numpy as np
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt

    def s16(v):
        return v - 65536 if v >= 32768 else v
    i = np.array([s16(w & 0xFFFF) for w in words[64:]])
    q = np.array([s16(w >> 16) for w in words[64:]])
    z = (i + 1j * q) / 32768
    k = 2 * np.pi * np.arange(len(z)) / len(z)          # blackman-harris, see analyze.py
    w = 0.35875 - 0.48829 * np.cos(k) + 0.14128 * np.cos(2 * k) - 0.01168 * np.cos(3 * k)
    s = 20 * np.log10(np.maximum(np.abs(np.fft.fftshift(np.fft.fft(z * w))) / w.sum(), 1e-12))
    fout = 100e6 / (2 << log2r)
    f = np.fft.fftshift(np.fft.fftfreq(len(z))) * fout
    plt.figure(figsize=(8, 3.5))
    plt.plot(f / 1e6, s, lw=0.6)
    plt.ylim(-150, 5)
    plt.grid(alpha=0.3)
    plt.xlabel("MHz (baseband)")
    plt.ylabel("dBFS")
    plt.title("captured on the board: nco %.4g MHz, A %.4g MHz, B %.4g MHz, R=%d"
              % (f_nco / 1e6, f_a / 1e6, f_b / 1e6, 1 << log2r))
    plt.tight_layout()
    name = os.path.join(m.REPO, "docs", "board_capture_R%d.png" % (1 << log2r))
    plt.savefig(name, dpi=110)
    print("  saved " + name)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("port")
    p.add_argument("-n", type=int, default=5000, help="samples to check, over 4096 checks past the stall")
    p.add_argument("--log2r", type=int, default=BOARD["log2r"], choices=(4, 5, 6))
    p.add_argument("--nco", type=float, default=BOARD["f_nco"])
    p.add_argument("--fa", type=float, default=BOARD["f_a"])
    p.add_argument("--fb", type=float, default=BOARD["f_b"])
    p.add_argument("--all", action="store_true", help="run the default test at every R")
    p.add_argument("--fm", action="store_true", help="check the fm receiver instead")
    p.add_argument("--plot", action="store_true")
    a = p.parse_args()

    b = Board(a.port)
    print("bring-up")
    v = b.read(ID)
    step("ID register", v == 0xDDC00400, "0x%08x" % v)

    if a.fm:
        run(b, a.n, fm=True, **FM_BOARD)
        print("PASS")
        return

    for log2r in ((4, 5, 6) if a.all else (a.log2r,)):
        run(b, a.n, log2r, a.nco, a.fa, a.fb, a.plot)
    print("PASS")


if __name__ == "__main__":
    main()
