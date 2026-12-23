"""Bit exact fixed point model of the DDC. This is the judge for every
testbench and for the board - if the RTL disagrees with this file by one LSB
the test fails.

Only python ints in here, no floats anywhere in the datapath. Python's >> on
a negative int is floor, same thing an arithmetic shift (>>>) does in
SystemVerilog, so rounding written as (x + half) >> n matches the RTL exactly.

The chain, and the format at each step (Qm.n = m integer bits incl. sign):

  x (Q1.15, 16b)
   -> nco + mixer:  i = round(x*cos), q = round(-x*sin)        Q1.15, 16b
   -> cic decim:    4 stages, R = 16/32/64, 40b internal, wraps,
                    output scaled back by R^4 and rounded       Q1.15, 16b
   -> comp fir:     32 tap inverse sinc, decimate by 2,
                    18b coefs, rounded + saturated              Q1.15, 16b

Total decimation is 2R. The fm receiver (fm_demod) goes after all of that.
Every stage is a function on a list of ints so the
testbenches can be fed per stage vectors too.
"""

import math
import os

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)

# ---- formats ----
DATA_W = 16           # every stage boundary is 16 bit Q1.15
PHASE_W = 32          # nco phase accumulator
LUT_ADDR_W = 12       # 4096 entry sine table, top 12 phase bits
LUT_SIZE = 1 << LUT_ADDR_W
LUT_AMP = 32767       # table never holds -32768, so -sin can't overflow
CIC_N = 4
CIC_W = 40            # 16 + 4*log2(64) = 40, enough for the biggest R
CIC_LOG2R = (4, 5, 6) # R = 16, 32, 64
FIR_TAPS = 32
COEF_W = 18
COEF_FRAC = 17        # Q1.17


def wrap(v, bits):
    """two's complement wrap to `bits` bits, like a register of that width"""
    m = 1 << bits
    v &= m - 1
    return v - m if v >= (m >> 1) else v


def sat(v, bits):
    hi = (1 << (bits - 1)) - 1
    lo = -(1 << (bits - 1))
    return hi if v > hi else lo if v < lo else v


def read_mem(path, bits):
    """reads a $readmemh style file of signed `bits` wide hex words"""
    vals = []
    with open(path) as f:
        for line in f:
            line = line.split("//")[0].strip()
            if line:
                vals.append(line)
    return [wrap(int(v, 16), bits) for v in vals]


def sine_lut():
    """the nco/test tone table. read from the same .mem file the RTL loads so
    the model and the hardware can never disagree about it"""
    return read_mem(os.path.join(REPO, "rtl", "sine_lut.mem"), DATA_W)


def fir_coefs():
    """the 16 unique taps (h[0..15]), h[31-k] = h[k]"""
    return read_mem(os.path.join(REPO, "rtl", "fir_coefs.mem"), COEF_W)


# ---- nco + mixer ----
def nco_mix(x, phase_inc, lut=None):
    """x: list of Q1.15 ints. returns (i, q) lists.
    sample n uses phase n*phase_inc (phase starts at 0 after clear)."""
    if lut is None:
        lut = sine_lut()
    quarter = LUT_SIZE // 4
    shift = PHASE_W - LUT_ADDR_W
    i_out, q_out = [], []
    ph = 0
    for s in x:
        a = ph >> shift
        sin_v = lut[a]
        cos_v = lut[(a + quarter) % LUT_SIZE]
        i_out.append((s * cos_v + (1 << 14)) >> 15)
        q_out.append((s * -sin_v + (1 << 14)) >> 15)
        ph = (ph + phase_inc) & ((1 << PHASE_W) - 1)
    return i_out, q_out


# ---- cic decimator ----
def cic(x, log2r):
    """one channel. integrators are registered (each one adds the previous
    stage's OLD value), the comb input is the 4th integrator's new value on
    every R-th input, combs are y = x - x_prev. wraps at 40 bits like the
    hardware - the wraps cancel out because the final result fits."""
    r = 1 << log2r
    shift = CIC_N * log2r          # gain is R^N = 2^(N*log2r)
    integ = [0] * CIC_N
    dly = [0] * CIC_N
    out = []
    cnt = 0
    for s in x:
        new = [wrap(integ[0] + s, CIC_W)]
        for k in range(1, CIC_N):
            new.append(wrap(integ[k] + integ[k - 1], CIC_W))
        integ = new
        if cnt == r - 1:
            v = integ[-1]
            for k in range(CIC_N):
                v, dly[k] = wrap(v - dly[k], CIC_W), v
            out.append((v + (1 << (shift - 1))) >> shift)
            cnt = 0
        else:
            cnt += 1
    return out


# ---- compensation fir, decimate by 2 ----
def fir(x, coefs=None):
    """y[m] = sum_j h[j] * x[2m+1-j], i.e. an output after every 2nd input.
    computed folded: 16 multiplies of (x[n-k] + x[n-31+k]) * h[k].
    acc is Q?.32 (Q1.15 * Q1.17), output rounded back to Q1.15 and saturated
    because the inverse sinc has a little gain above 1 near the band edge."""
    if coefs is None:
        coefs = fir_coefs()
    buf = [0] * FIR_TAPS            # buf[0] = newest
    out = []
    for n, s in enumerate(x):
        buf = [s] + buf[:-1]
        if n % 2 == 1:
            acc = 0
            for k in range(FIR_TAPS // 2):
                acc += (buf[k] + buf[FIR_TAPS - 1 - k]) * coefs[k]
            out.append(sat((acc + (1 << (COEF_FRAC - 1))) >> COEF_FRAC, DATA_W))
    return out


# ---- the whole chain ----
def ddc(x, phase_inc, log2r):
    i, q = nco_mix(x, phase_inc)
    i, q = cic(i, log2r), cic(q, log2r)
    return fir(i), fir(q)


# ---- fm receiver ----
ANGLE_W = 20                    # 2^20 = one full turn
ATAN = [round(math.atan(2.0 ** -k) / (2 * math.pi) * (1 << ANGLE_W)) for k in range(16)]


def cordic_angle(i, q):
    """atan2(q, i) in 2^20ths of a turn. turns the point towards angle 0 in 16
    smaller and smaller steps and adds up how far it had to go. 4 extra low
    bits on x and y so the shifts don't lose much."""
    x, y, a = i << 4, q << 4, 0
    if x < 0:                               # the steps only cover the right half
        x, y, a = -x, -y, 1 << (ANGLE_W - 1)
    for k in range(16):
        if y >= 0:
            x, y, a = x + (y >> k), y - (x >> k), a + ATAN[k]
        else:
            x, y, a = x - (y >> k), y + (x >> k), a - ATAN[k]
    return wrap(a, ANGLE_W)


def fm_demod(i, q):
    """message samples, one per 4 inputs. how far the angle turned since the
    last sample is the frequency, 4 of those get added up (= averaged). the top
    16 bits come out, so 65536 is the ddc's output rate."""
    out = []
    last = total = 0
    for n, (ii, qq) in enumerate(zip(i, q)):
        a = cordic_angle(ii, qq)
        total += wrap(a - last, ANGLE_W)
        last = a
        if n % 4 == 3:
            out.append(total >> 6)
            total = 0
    return out


# ---- the board's test source ----
def tone_source(n, inc_a, inc_b, lut=None):
    """two tones out of one dual port sine table: x = sinA/2 + sinB/4.
    peaks at 0.75 full scale so the sum can't overflow 16 bits."""
    if lut is None:
        lut = sine_lut()
    shift = PHASE_W - LUT_ADDR_W
    mask = (1 << PHASE_W) - 1
    out = []
    pa = pb = 0
    for _ in range(n):
        out.append((lut[pa >> shift] >> 1) + (lut[pb >> shift] >> 2))
        pa = (pa + inc_a) & mask
        pb = (pb + inc_b) & mask
    return out


def freq_to_inc(f, fs=100e6):
    """phase increment for a frequency, rounded. negative f wraps around"""
    return int(round(f / fs * (1 << PHASE_W))) & ((1 << PHASE_W) - 1)
