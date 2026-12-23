"""Checks the ddc on a real signal: a 20 kHz tone from an ESP32 into the
basys 3's analog input (wiring is in host/esp32_tone/esp32_tone.ino).

  python host/adc_test.py COM7
  python host/adc_test.py COM7 --f 5000 --plot

There's no model of a real voltage so this can't be bit exact like
board_test.py. It takes a capture, finds the tone, and checks the things that
have to be true if the ddc is working:
  1. the tone is there, near where it should be, and well above everything else
  2. moving the nco up 2 kHz moves the tone down 2 kHz. this one doesn't
     depend on how accurate the ESP32's frequency is
  3. a tone well outside the band is gone
"""

import argparse
import os
import sys
import time

from board_test import (Board, step, m, ID, CTRL, NCO_INC, LOG2R,
                        CAP_COUNT, CAP_DATA)

import numpy as np

FS = 100e6 / 104          # xadc sample rate, one every 104 clocks
LOG2R_ADC = 4
FOUT = FS / 32            # 30 ksps out, flat to +-6 kHz
N = 4096                  # one full fifo. after that the adc is dropping samples
SKIP = 64                 # filters filling up


def capture(b, f_nco):
    b.write(NCO_INC, m.freq_to_inc(f_nco, FS))
    b.write(LOG2R, LOG2R_ADC)
    b.write(CTRL, 0x7)                         # CLEAR + SRC_EN + SRC_ADC
    for _ in range(20):                        # takes 0.14 s to fill
        time.sleep(0.05)
        if b.read(CAP_COUNT) == N:
            break
    else:
        step("capture fifo fills", False)
    w = np.array([b.read(CAP_DATA) for _ in range(N)], dtype=np.uint32)
    b.write(CTRL, 0x0)
    i = (w & 0xFFFF).astype(np.uint16).astype(np.int16)
    q = (w >> 16).astype(np.uint16).astype(np.int16)
    return (i + 1j * q)[SKIP:] / 32768


def spectrum(z):
    """dB full scale. blackman-harris window, same as analyze.py"""
    k = 2 * np.pi * np.arange(len(z)) / len(z)
    w = 0.35875 - 0.48829 * np.cos(k) + 0.14128 * np.cos(2 * k) - 0.01168 * np.cos(3 * k)
    s = np.abs(np.fft.fftshift(np.fft.fft(z * w))) / w.sum()
    f = np.fft.fftshift(np.fft.fftfreq(len(z))) * FOUT
    return f, 20 * np.log10(np.maximum(s, 1e-9))


def find_tone(z):
    """biggest thing in the flat part of the band: frequency, level, and how
    far it is over the biggest thing more than 300 Hz away from it"""
    f, s = spectrum(z)
    band = np.abs(f) < 0.2 * FOUT
    f, s = f[band], s[band]
    k = s.argmax()
    return f[k], s[k], s[k] - s[np.abs(f - f[k]) > 300].max()


def main():
    p = argparse.ArgumentParser()
    p.add_argument("port")
    p.add_argument("--f", type=float, default=20e3, help="what the ESP32 is set to, Hz")
    p.add_argument("--plot", action="store_true", help="save docs/adc_capture.png")
    a = p.parse_args()

    b = Board(a.port)
    v = b.read(ID)
    step("ID register", v == 0xDDC00400, "0x%08x" % v)

    z = capture(b, a.f)
    f0, lvl, over = find_tone(z)
    step("tone found", lvl > -40 and over > 20,
         "at %.0f Hz, %.1f dBFS, %.1f dB over the next thing" % (a.f + f0, lvl, over))

    # look from the side that keeps it inside the band
    up = 2000 if f0 > 0 else -2000
    f1, _, _ = find_tone(capture(b, a.f + up))
    step("nco %+d Hz moves it %+d Hz" % (up, -up), abs((f0 - f1) - up) < 100,
         "moved %+.0f Hz" % (f1 - f0))

    _, far, _ = find_tone(capture(b, a.f + 100e3))
    step("gone when tuned 100 kHz away", far < lvl - 40, "%.1f dBFS left" % far)

    if a.plot:
        save_plot(z, a.f)
    print("PASS")


def save_plot(z, f_nco):
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt

    f, s = spectrum(z)
    plt.figure(figsize=(8, 3.5))
    plt.plot((f + f_nco) / 1e3, s, lw=0.6)
    plt.ylim(-130, 5)
    plt.grid(alpha=0.3)
    plt.xlabel("kHz at the analog input")
    plt.ylabel("dBFS")
    plt.title("real tone from an ESP32, through the XADC and the ddc")
    plt.tight_layout()
    name = os.path.join(m.REPO, "docs", "adc_capture.png")
    plt.savefig(name, dpi=110)
    print("  saved " + name)


if __name__ == "__main__":
    sys.exit(main())
