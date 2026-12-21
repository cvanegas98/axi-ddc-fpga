"""Measures the numbers that go in the README and saves the plots in docs/.

  1. frequency response of cic + comp fir (from the quantized coefficients)
  2. nco spur free dynamic range, measured on the bit exact model output
  3. the board's default two tone test through the bit exact chain

The plotting math here is floats, that's fine - nothing in here is the
bit exact path, it's just looking at what ddc_model.py produces.

usage: python model/analyze.py         (needs numpy + matplotlib)
"""

import os
import numpy as np
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import ddc_model as m

DOCS = os.path.join(m.REPO, "docs")
FS = 100e6


def db(x):
    return 20 * np.log10(np.maximum(np.abs(x), 1e-12))


def chain_response(log2r, f):
    """|H| of cic + fir at input frequencies f (Hz), normalized to dc = 1"""
    r = 1 << log2r
    fn = np.asarray(f) / FS                           # cycles per input sample
    with np.errstate(invalid="ignore", divide="ignore"):
        cic = np.abs(np.sin(np.pi * fn * r) / (r * np.sin(np.pi * fn))) ** 4
    cic[fn == 0] = 1
    h = np.array(m.fir_coefs()) / 2 ** m.COEF_FRAC
    h = np.concatenate([h, h[::-1]])
    fir = np.abs(np.exp(-2j * np.pi * np.outer(fn * r, np.arange(32))) @ h)
    return cic * fir


def plot_response():
    fig, ax = plt.subplots(2, 1, figsize=(8, 7))
    for log2r in m.CIC_LOG2R:
        r = 1 << log2r
        fout = FS / (2 * r)
        f = np.linspace(0, 4 * fout, 4000)
        hdb = db(chain_response(log2r, f))
        ax[0].plot(f / fout, hdb, label="R = %d (out %.3g MHz)" % (r, fout / 1e6))
        fp = np.linspace(0, 0.2 * fout, 400)          # passband = 0.1 fs_cic = 0.2 fs_out
        ax[1].plot(fp / fout, db(chain_response(log2r, fp)), label="R = %d" % r)
        stop = hdb[f >= 0.5 * fout].max()
        pb = db(chain_response(log2r, fp))
        print("R=%2d  passband ripple %+.3f/%+.3f dB, worst alias rejection %.1f dB"
              % (r, pb.min(), pb.max(), -stop))
    ax[0].set(xlabel="frequency / output sample rate", ylabel="dB", ylim=(-140, 5),
              title="cic + comp fir, whole chain")
    ax[0].axvline(0.5, color="k", ls=":", lw=0.8)
    ax[1].set(xlabel="frequency / output sample rate", ylabel="dB", title="passband")
    for a in ax:
        a.grid(alpha=0.3)
        a.legend()
    fig.tight_layout()
    fig.savefig(os.path.join(DOCS, "response.png"), dpi=110)


def window(n):
    """4 term blackman-harris. np.blackman leaks at about -67 dB right next to
    the tone, which is worse than the nco's real spurs, so it ends up measuring
    itself. this one leaks below -92 dB."""
    k = 2 * np.pi * np.arange(n) / n
    return 0.35875 - 0.48829 * np.cos(k) + 0.14128 * np.cos(2 * k) - 0.01168 * np.cos(3 * k)


def spectrum(i, q):
    z = (np.array(i) + 1j * np.array(q)) / 32768
    w = window(len(z))
    s = np.fft.fftshift(np.fft.fft(z * w)) / w.sum()
    return np.fft.fftshift(np.fft.fftfreq(len(z))), db(s)


def sfdr(sdb, skip=6):
    """peak minus the next biggest thing at least `skip` bins away"""
    k = np.argmax(sdb)
    rest = sdb.copy()
    rest[max(0, k - skip):k + skip + 1] = -400
    return sdb[k] - rest.max()


def nco_sfdr():
    n = 1 << 15
    # sanity check on the measurement: a perfect tone has to come out way
    # better than anything the nco can do
    ph = 2 * np.pi * 0.123456789 * np.arange(n)
    _, sdb = spectrum(32767 * np.cos(ph), -32767 * np.sin(ph))
    print("perfect tone through the same measurement: %.1f dBc" % sfdr(sdb))

    # worst case for phase truncation is a step that lands exactly halfway
    # between two table entries every other sample
    i, q = m.nco_mix([32767] * n, (505 << 20) + (1 << 19))
    _, sdb = spectrum(i, q)
    print("nco sfdr, worst case step: %.1f dBc" % sfdr(sdb))

    inc = m.freq_to_inc(12.3456789e6)
    i, q = m.nco_mix([32767] * n, inc)
    f, sdb = spectrum(i, q)
    v = sfdr(sdb)
    print("nco sfdr at 12.35 MHz: %.1f dBc (12 bit table address)" % v)
    fig, ax = plt.subplots(figsize=(8, 3.5))
    ax.plot(f * FS / 1e6, sdb, lw=0.6)
    ax.set(xlabel="MHz", ylabel="dBFS", ylim=(-140, 5),
           title="nco output, bit exact model, sfdr %.1f dBc" % v)
    ax.grid(alpha=0.3)
    fig.tight_layout()
    fig.savefig(os.path.join(DOCS, "nco_sfdr.png"), dpi=110)
    return v


def board_demo():
    from gen_vectors import BOARD
    log2r = BOARD["log2r"]
    r = 1 << log2r
    n = 4096
    x = m.tone_source(2 * r * (n + 2), m.freq_to_inc(BOARD["f_a"]), m.freq_to_inc(BOARD["f_b"]))
    i, q = m.ddc(x, m.freq_to_inc(BOARD["f_nco"]), log2r)
    i, q = i[64:n], q[64:n]                 # skip the filter startup
    fout = FS / (2 * r)
    f, sdb = spectrum(i, q)
    a_off = BOARD["f_a"] - BOARD["f_nco"]
    print("board test, in the model: tone A shows at %+.3f MHz (expect %+.3f), level %.1f dBFS, "
          "next biggest thing %.1f dB down"
          % (f[np.argmax(sdb)] * fout / 1e6, a_off / 1e6, sdb.max(), sfdr(sdb)))
    fig, ax = plt.subplots(figsize=(8, 3.5))
    ax.plot(f * fout / 1e6, sdb, lw=0.6)
    ax.set(xlabel="MHz (baseband)", ylabel="dBFS", ylim=(-150, 5),
           title="python model, not a board capture: A %.1f MHz in, B %.1f MHz rejected, nco %.1f MHz, R=%d"
           % (BOARD["f_a"] / 1e6, BOARD["f_b"] / 1e6, BOARD["f_nco"] / 1e6, r))
    ax.grid(alpha=0.3)
    fig.tight_layout()
    fig.savefig(os.path.join(DOCS, "model_two_tone.png"), dpi=110)


if __name__ == "__main__":
    os.makedirs(DOCS, exist_ok=True)
    plot_response()
    nco_sfdr()
    board_demo()
