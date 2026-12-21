"""Generates the two ROM files the RTL loads, and that ddc_model.py reads back:

  rtl/sine_lut.mem   4096 x 16b, round(32767 * sin(2*pi*k/4096))
  rtl/fir_coefs.mem  16 x 18b, the unique half of the 32 tap comp fir

The fir is a least squares design done with plain numpy (no scipy needed).
Frequencies are in cycles per sample at the CIC output rate (fs_cic = fs/R):

  passband  0 .. 0.10   target 1/|cic(f)|, so the fir undoes the cic droop
  stopband  0.25 .. 0.5 target 0, this is what aliases in when we drop by 2

Even length + symmetric = type II linear phase, so it's automatically 0 at
f = 0.5. The cic shape barely changes for R >= 16, so one coefficient set is
designed against R = 64 and used for all three R values. analyze.py shows
how much droop is left for R = 16.

usage: python model/make_tables.py
"""

import os
import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)

TAPS = 32
COEF_FRAC = 17
FPASS, FSTOP = 0.10, 0.25
STOP_WEIGHT = 30.0


def cic_mag(f, r=64, n=4):
    """cic magnitude at the cic output rate, normalized to 1 at dc"""
    f = np.asarray(f, dtype=float)
    out = np.ones_like(f)
    nz = f != 0
    out[nz] = np.abs(np.sin(np.pi * f[nz]) / (r * np.sin(np.pi * f[nz] / r))) ** n
    return out


def design():
    half = TAPS // 2
    fp = np.linspace(0, FPASS, 400)
    fs = np.linspace(FSTOP, 0.5, 800)
    f = np.concatenate([fp, fs])
    d = np.concatenate([1.0 / cic_mag(fp), np.zeros_like(fs)])
    w = np.concatenate([np.ones_like(fp), STOP_WEIGHT * np.ones_like(fs)])
    # type II amplitude: A(f) = sum_k 2 h[k] cos(2 pi f (15.5 - k))
    k = np.arange(half)
    a = 2 * np.cos(2 * np.pi * np.outer(f, (TAPS - 1) / 2 - k))
    h, *_ = np.linalg.lstsq(a * w[:, None], d * w, rcond=None)
    return h          # h[0..15], h[31-k] = h[k]


def to_hex(v, bits):
    return format(v & ((1 << bits) - 1), "0{}x".format(bits // 4 + (bits % 4 > 0)))


def main():
    lut = np.round(32767 * np.sin(2 * np.pi * np.arange(4096) / 4096)).astype(int)
    with open(os.path.join(REPO, "rtl", "sine_lut.mem"), "w") as f:
        for v in lut:
            f.write(to_hex(int(v), 16) + "\n")

    h = design()
    hq = np.round(h * (1 << COEF_FRAC)).astype(int)
    assert np.all(np.abs(hq) < (1 << (COEF_FRAC))), "coef doesn't fit Q1.17"
    with open(os.path.join(REPO, "rtl", "fir_coefs.mem"), "w") as f:
        for v in hq:
            f.write(to_hex(int(v), 18) + "\n")
    print("max |h| = %.4f, sum|h| (all 32) = %.4f" % (np.max(np.abs(h)), 2 * np.sum(np.abs(h))))
    print("wrote rtl/sine_lut.mem and rtl/fir_coefs.mem")


if __name__ == "__main__":
    main()
