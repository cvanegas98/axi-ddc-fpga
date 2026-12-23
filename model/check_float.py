# second opinion on ddc_model.py. the rtl is only as right as that model, so
# this is the same ddc written the textbook way: floats, exact cos/sin instead
# of a table, moving averages instead of integrators and combs, and
# np.convolve for the fir. the only thing it takes from the model is the fir
# coefficients.
#
# the nco drops the low phase bits, so it's always up to one table step (1/4096
# of a turn) behind the exact phase, half a step on average. that turns the
# whole output by a tiny fixed angle, 0.04 degrees, which doesn't matter to a
# receiver. so one gain/angle is fitted and taken out first, and it has to be
# within 0.1% of exactly 1.
#
# what's left is rounding and nco spurs, noise around 75 dB below the signal. a real mistake (wrong sign, wrong gain, a filter
# or decimation off by one sample) lands way above that.
#
#   python model/check_float.py      exits non zero if they disagree

import sys

import numpy as np

import ddc_model as m

FS = 100e6
LIMIT_DB = 70
LIMIT_GAIN = 0.001
SKIP = 100         # outputs, lets both filters fill up first


def float_ddc(x, f_nco, R, h):
    n = np.arange(len(x))
    y = x * np.exp(-2j * np.pi * f_nco / FS * n)     # shift f_nco down to 0
    for _ in range(4):                               # cic = 4 moving averages
        y = np.convolve(y, np.ones(R) / R)[:len(x)]
    y = np.concatenate([np.zeros(3), y])             # the rtl combs/integrators
    y = y[:len(x)][R - 1::R]                         # are 3 samples behind
    return np.convolve(y, h)[:len(y)][1::2]          # comp fir, keep every 2nd


half = np.array(m.fir_coefs()) / 2**17
h = np.concatenate([half, half[::-1]])

ok = True
for log2r in (4, 5, 6):
    R = 2**log2r
    fout = FS / (2 * R)
    n = np.arange(2 * R * 600)
    for f_nco in (10e6, 31.7e6, -12.3e6):
        # one tone in the passband, off center so a flipped I/Q shows, and
        # one far away that the filters have to remove
        inc = m.freq_to_inc(f_nco)
        f_nco = (inc if inc < 2**31 else inc - 2**32) / 2**32 * FS
        x = np.round(16000 * np.cos(2 * np.pi * (f_nco + 0.11 * fout) / FS * n)
                     + 8000 * np.cos(2 * np.pi * (f_nco + 5.3 * fout) / FS * n))

        i, q = m.ddc([int(v) for v in x], inc, log2r)
        got = (np.array(i) + 1j * np.array(q))[SKIP:]
        want = float_ddc(x, f_nco, R, h)[SKIP:]
        assert len(got) == len(want)

        gain = np.vdot(want, got) / np.vdot(want, want)
        err = got - gain * want
        snr = 10 * np.log10(np.mean(abs(want)**2) / np.mean(abs(err)**2))
        good = snr > LIMIT_DB and abs(gain - 1) < LIMIT_GAIN
        ok = ok and good
        print(f"{'PASS' if good else 'FAIL'} R={R} nco={f_nco/1e6:+.1f} MHz: "
              f"model matches the float version to {snr:.1f} dB, "
              f"gain {abs(gain):.5f}, angle {np.degrees(np.angle(gain)):+.3f} deg")

# the fm receiver against np.angle, which is an exact atan2. a carrier with a
# 1 kHz message on it, at the levels and rates the ESP32 test uses
fout = 100e6 / 104 / 32
n = np.arange(8000)
f = 2500 * np.sin(2 * np.pi * 1000 / fout * n)
z = 6000 * np.exp(2j * np.pi * np.cumsum(f) / fout)
i, q = np.round(z.real), np.round(z.imag)
got = np.array(m.fm_demod([int(v) for v in i], [int(v) for v in q])) / 65536 * fout
z = i + 1j * q
want = np.angle(z * np.conj(np.concatenate([[1], z[:-1]]))) / (2 * np.pi) * fout
want = want.reshape(-1, 4).mean(axis=1)
err = abs(got - want).max()
good = err < 2
ok = ok and good
print(f"{'PASS' if good else 'FAIL'} fm receiver: within {err:.2f} Hz of the float version, "
      f"message is +-2500 Hz")

sys.exit(0 if ok else 1)
