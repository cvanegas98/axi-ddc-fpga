"""The ddc as an fm radio: an ESP32 sends a one second tune on a 20 kHz fm
carrier (host/esp32_fm/esp32_fm.ino has the wiring), the fpga gets the tune
back out of it.

  python host/fm_test.py COM7
  python host/fm_test.py COM7 --save      also docs/fm_tune.wav and docs/fm_capture.png

The fpga does all of the receiving: adc -> ddc -> fm_demod. This only reads
the message out of the capture fifo and checks it against the tune the ESP32
is playing:
  1. the carrier is there (with the fm receiver off, so plain ddc samples)
  2. the whole tune lines up with what was sent
  3. every note is the right frequency, and the rests are quiet
  4. the message moves the carrier by +-2500 Hz, like the ESP32 is set to
"""

import argparse
import os
import sys
import time
import wave

import numpy as np

from board_test import Board, step, m, ID, CTRL, NCO_INC, LOG2R, CAP_COUNT, CAP_DATA

FS = 100e6 / 104          # xadc sample rate
FOUT = FS / 32            # ddc output, 30 ksps, flat to +-6 kHz
FMSG = FOUT / 4           # message samples, 7.5 ksps
CARRIER = 20e3
DEV = 2500
SKIP = 32                 # filters filling up

# same list as in esp32_fm.ino. Hz in each 1/16 s, 0 = rest, -1 = hold
TUNE = [1047, -1, 784, 784, 880, -1, 784, -1, 0, 0, 988, -1, 1047, -1, 0, 0]
NAMES = {1047: "C", 988: "B", 880: "A", 784: "G"}
SECOND = int(round(FMSG))  # message samples in one time through the tune


def capture(b, ctrl):
    b.write(NCO_INC, m.freq_to_inc(CARRIER, FS))
    b.write(LOG2R, 4)
    b.write(CTRL, ctrl)
    for _ in range(40):                        # 0.14 s to fill, 1.1 s with fm
        time.sleep(0.05)
        if b.read(CAP_COUNT) == 4096:
            break
    else:
        step("capture fifo fills", False)
    w = np.array([b.read(CAP_DATA) for _ in range(4096)], dtype=np.uint32)
    b.write(CTRL, 0x0)
    lo = (w & 0xFFFF).astype(np.uint16).astype(np.int16).astype(float)
    hi = (w >> 16).astype(np.uint16).astype(np.int16).astype(float)
    return lo, hi


def notes():
    """(start, length, Hz) of every note and rest, in message samples"""
    out = []
    for k, f in enumerate(TUNE):
        if f < 0:
            out[-1][1] += 1
        else:
            out.append([k, 1, f])
    s = SECOND / len(TUNE)
    return [(int(k * s), int((n - 0.2) * s), f) for k, n, f in out]   # 0.2 = the gap


def sent():
    """the message as the ESP32 makes it, in Hz"""
    x = np.zeros(SECOND)
    for start, n, f in notes():
        x[start:start + n] = DEV * np.sin(2 * np.pi * f * np.arange(n) / FMSG)
    return x


def pitch(x):
    """frequency of a note"""
    n = 1 << 16
    s = np.abs(np.fft.rfft((x - x.mean()) * np.hanning(len(x)), n))
    return s.argmax() * FMSG / n


def main():
    p = argparse.ArgumentParser()
    p.add_argument("port")
    p.add_argument("--save", action="store_true", help="save the sound and a plot in docs/")
    a = p.parse_args()

    b = Board(a.port)
    v = b.read(ID)
    step("ID register", v == 0xDDC00400, "0x%08x" % v)

    i, q = capture(b, 0x7)                     # CLEAR + SRC_EN + SRC_ADC
    z = (i + 1j * q)[SKIP:] / 32768
    lvl = 20 * np.log10(np.abs(z).mean() + 1e-9)
    step("carrier found", lvl > -40, "%.1f dBFS" % lvl)

    first, second = capture(b, 0xF)            # and FM
    x = np.stack([first, second], 1).ravel() / 65536 * FOUT        # Hz
    x = x[SKIP:SKIP + SECOND]                  # exactly one time through
    off = np.median(x)                         # carrier not quite where the nco is
    x = x - off

    # it started somewhere in the middle of the tune. slide it around until it
    # fits best, 1.0 would be a perfect copy
    ref = sent()
    fit = np.fft.irfft(np.fft.rfft(x) * np.conj(np.fft.rfft(ref)), SECOND)
    match = fit.max() / np.sqrt((x**2).sum() * (ref**2).sum())
    x = np.roll(x, -fit.argmax())
    step("the tune is in there", match > 0.8, "%.3f match, carrier %+.0f Hz off" % (match, off))

    dev = []
    for start, n, f in notes():
        y = x[start + 20:start + n - 20]       # stay off the edges
        if f == 0:
            step("rest", y.std() < DEV / 10, "%.0f Hz rms left" % y.std())
        else:
            got = pitch(y)
            step("note %s, %d Hz" % (NAMES[f], f), abs(got - f) < 0.01 * f, "%.1f Hz" % got)
            dev.append(y.std() * np.sqrt(2))   # peak of a sine
    step("moves the carrier +-%d Hz" % DEV, abs(np.mean(dev) - DEV) < 0.1 * DEV,
         "+-%.0f Hz" % np.mean(dev))

    if a.save:
        save_wav(x)
        save_plot(z, x)
    print("PASS")


def save_wav(x):
    """the tune twice, 48 kHz so anything can play it"""
    n = 48000
    y = np.fft.irfft(np.fft.rfft(x), n) * n / len(x)
    y = np.tile(y / np.abs(y).max() * 20000, 2).astype("<i2")
    name = os.path.join(m.REPO, "docs", "fm_tune.wav")
    with wave.open(name, "wb") as f:
        f.setnchannels(1)
        f.setsampwidth(2)
        f.setframerate(n)
        f.writeframes(y.tobytes())
    print("  saved " + name)


def save_plot(z, x):
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    from adc_test import spectrum

    fig, ax = plt.subplots(3, 1, figsize=(8, 8))
    f, s = spectrum(z)
    ax[0].plot((f + CARRIER) / 1e3, s, lw=0.6)
    ax[0].set_ylim(-130, 5)
    ax[0].set_xlabel("kHz at the analog input")
    ax[0].set_ylabel("dBFS")
    ax[0].set_title("what comes in: an fm signal, out of the ddc")

    t = np.arange(len(x)) / FMSG
    ax[1].plot(t, x, lw=0.4)
    for start, n, hz in notes():
        if hz:
            ax[1].text((start + n / 2) / FMSG, 3100, NAMES[hz], ha="center")
    ax[1].set_ylim(-3800, 3800)
    ax[1].set_xlabel("seconds")
    ax[1].set_ylabel("Hz off the carrier")
    ax[1].set_title("what the fm receiver gets out of it: the whole tune")

    k = (t > 0.02) & (t < 0.03)
    ax[2].plot(t[k] * 1e3, x[k], ".-", lw=0.8, label="from the fpga")
    ax[2].plot(t[k] * 1e3, sent()[k], "--", lw=0.8, label="what the ESP32 sent")
    ax[2].set_xlabel("ms")
    ax[2].set_ylabel("Hz off the carrier")
    ax[2].set_title("10 ms of the first note")
    ax[2].legend(loc="upper right")
    for q in ax:
        q.grid(alpha=0.3)
    plt.tight_layout()
    name = os.path.join(m.REPO, "docs", "fm_capture.png")
    plt.savefig(name, dpi=110)
    print("  saved " + name)


if __name__ == "__main__":
    sys.exit(main())
