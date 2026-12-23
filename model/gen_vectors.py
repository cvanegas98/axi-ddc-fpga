"""Writes the vector files the testbenches read, all straight out of
ddc_model.py. Seeded so the files are the same every time.

Every block gets two files:
  <block>_in.txt   one input sample per line:   case cfg a b
  <block>_out.txt  one output sample per line:  case a b
all hex. a/b are the two 16 bit channels (i/q), cfg is whatever that block
needs per case (phase inc for the mixer, log2r for the cic, unused for the
fir). fm_demod puts two message samples in a and b. For ddc_core, a = x, b = log2r, cfg = nco phase inc. The tb resets the
dut at the start of every case, same as the model starting from zero.

ddc_uart_top.txt is for the board level tb: first line is
  nco_inc log2r src_inc_a src_inc_b
then the first 64 {q,i} words the capture fifo should hold after a CLEAR.

tone_source.txt is for tb_tone_source: inc_a inc_b, then 5000 samples.

usage: python model/gen_vectors.py
"""

import math
import os
import random
import ddc_model as m

OUT = os.path.join(m.REPO, "vectors")
FS = 32767


def h16(v):
    return format(v & 0xFFFF, "04x")


def write(name, cases):
    """cases: list of (cfg, a_list, b_list, out_a, out_b)"""
    with open(os.path.join(OUT, name + "_in.txt"), "w") as fi, \
         open(os.path.join(OUT, name + "_out.txt"), "w") as fo:
        n_in = n_out = 0
        for c, (cfg, a, b, oa, ob) in enumerate(cases):
            for x, y in zip(a, b):
                fi.write("%02x %08x %s %s\n" % (c, cfg, h16(x), h16(y)))
                n_in += 1
            for x, y in zip(oa, ob):
                fo.write("%02x %s %s\n" % (c, h16(x), h16(y)))
                n_out += 1
    print("%-10s %2d cases, %6d in, %5d out" % (name, len(cases), n_in, n_out))


def rnd(n):
    return [random.randint(-32768, 32767) for _ in range(n)]


def mixer_cases():
    cases = []
    for inc, x in [
        (random.getrandbits(32), rnd(2000)),          # random everything
        (1 << 20, [FS] * 4096),                       # walks every table entry
        (1 << 20, [-32768] * 4096),                   # same at the negative corner
        (0, rnd(200)),                                # dc lo
        (m.freq_to_inc(-12.5e6), rnd(1000)),          # negative frequency
        (1 << 20, [16384] * 4096),                    # every entry, lands exactly on .5
    ]:
        i, q = m.nco_mix(x, inc)
        cases.append((inc, x, [0] * len(x), i, q))
    return cases


def cic_cases():
    cases = []
    for log2r in m.CIC_LOG2R:
        r = 1 << log2r
        for a, b in [
            (rnd(r * 150), rnd(r * 150)),                 # random full scale
            ([FS] * (r * 20), [-32768] * (r * 20)),       # worst case growth, both signs
            ([0] * (r * 3) + [FS] * (r * 10), [-32768] * (r * 13)),  # step
        ]:
            cases.append((log2r, a, b, m.cic(a, log2r), m.cic(b, log2r)))
    return cases


def fir_cases():
    h = m.fir_coefs()
    full = h + h[::-1]                       # h[0..31]
    # the input that maximizes y: x[n-j] = sign(h[j]) * full scale, so feed
    # it in time order (oldest first) = reversed tap order
    worst_p = [FS if c >= 0 else -32768 for c in full][::-1]
    worst_n = [-32768 if c >= 0 else FS for c in full][::-1]
    cases = []
    for a, b in [
        (rnd(3000), rnd(3000)),
        ([FS] + [0] * 63, [0, FS] + [0] * 62),   # impulse on both phases
        (worst_p * 4, worst_n * 4),              # saturates both ways
        ([FS] * 200, [-32768] * 200),            # dc gain
    ]:
        cases.append((0, a, b, m.fir(a), m.fir(b)))
    return cases


def core_cases():
    cases = []
    for log2r, f_nco, fa, fb in [
        (4, 10.0e6, 10.3e6, 17.0e6),
        (5, 24.0e6, 23.9e6, 26.5e6),
        (6, -7.5e6, 1.2e6, 7.6e6),   # nco at -7.5 MHz brings a 7.6 MHz tone in
    ]:
        r = 1 << log2r
        n = 2 * r * 120
        x = m.tone_source(n, m.freq_to_inc(fa), m.freq_to_inc(fb))
        x = [v + random.randint(-512, 511) for v in x]       # a little noise
        inc = m.freq_to_inc(f_nco)
        i, q = m.ddc(x, inc, log2r)
        cases.append((inc, x, [log2r] * n, i, q))
    # plain random input at R = 16
    x = rnd(32 * 100)
    inc = random.getrandbits(32)
    i, q = m.ddc(x, inc, 4)
    cases.append((inc, x, [4] * len(x), i, q))
    return cases


def fm_cases():
    # a real looking one: 6000 LSB carrier, 1 kHz message, +-2.5 kHz at 30 ksps
    ph, fm_i, fm_q = 0.0, [], []
    for n in range(2400):
        ph += 2 * math.pi * 2500 / 30048 * math.sin(2 * math.pi * 1000 / 30048 * n)
        fm_i.append(round(6000 * math.cos(ph)) + random.randint(-20, 20))
        fm_q.append(round(6000 * math.sin(ph)) + random.randint(-20, 20))
    c = [-32768, FS, 0, -1, 1]                   # every corner, both axes, and 0,0
    corners = [(a, b) for a in c for b in c] * 8
    random.shuffle(corners)
    # alternating sides = half a turn every time, the most it can ever be
    flips = [(FS, 5), (-FS, -5)] * 40 + [(FS, 5), (-FS, 40)] * 40
    cases = []
    for a, b in [
        (fm_i, fm_q),
        (rnd(4000), rnd(4000)),
        tuple(zip(*corners)),
        tuple(zip(*flips)),
        ([random.randint(-9, 9) for _ in range(400)],     # hardly any signal
         [random.randint(-9, 9) for _ in range(400)]),
    ]:
        y = m.fm_demod(a, b)
        cases.append((0, a, b, y[0::2], y[1::2]))
    return cases


# the default board config, shared with host/board_test.py
BOARD = dict(log2r=4, f_nco=10.0e6, f_a=10.3e6, f_b=17.0e6)


def board_expected(n, log2r, f_nco, f_a, f_b):
    """first n {q,i} words the capture fifo should hold after CLEAR"""
    r = 1 << log2r
    x = m.tone_source(2 * r * (n + 2), m.freq_to_inc(f_a), m.freq_to_inc(f_b))
    i, q = m.ddc(x, m.freq_to_inc(f_nco), log2r)
    return [((qq & 0xFFFF) << 16) | (ii & 0xFFFF) for ii, qq in zip(i[:n], q[:n])]


# both tones inside the band. they beat against each other, so the angle speeds
# up and slows down a lot, which is what the fm receiver looks at
FM_BOARD = dict(log2r=4, f_nco=10.0e6, f_a=10.1e6, f_b=10.35e6)


def fm_expected(n, log2r, f_nco, f_a, f_b):
    """first n words with FM on. two message samples each, {second, first}"""
    x = m.tone_source((2 << log2r) * (8 * n + 2), m.freq_to_inc(f_a), m.freq_to_inc(f_b))
    y = m.fm_demod(*m.ddc(x, m.freq_to_inc(f_nco), log2r))
    return [((b & 0xFFFF) << 16) | (a & 0xFFFF) for a, b in zip(y[0:2 * n:2], y[1:2 * n:2])]


def top_vectors():
    """for tb_ddc_uart_top: config line, then the first 64 captured words"""
    b = BOARD
    words = board_expected(64, **b)
    with open(os.path.join(OUT, "ddc_uart_top.txt"), "w") as f:
        f.write("%08x %08x %08x %08x\n" % (m.freq_to_inc(b["f_nco"]), b["log2r"],
                                          m.freq_to_inc(b["f_a"]), m.freq_to_inc(b["f_b"])))
        for w in words:
            f.write("%08x\n" % w)
    print("ddc_uart_top  config + %d captured words" % len(words))
    # same thing with the fm receiver on, tones from FM_BOARD
    b = FM_BOARD
    words = fm_expected(64, **b)
    with open(os.path.join(OUT, "fm_uart_top.txt"), "w") as f:
        f.write("%08x %08x %08x %08x\n" % (m.freq_to_inc(b["f_nco"]), b["log2r"],
                                          m.freq_to_inc(b["f_a"]), m.freq_to_inc(b["f_b"])))
        for w in words:
            f.write("%08x\n" % w)
    print("fm_uart_top   config + %d captured words" % len(words))


def tone_vectors():
    """for tb_tone_source: inc_a inc_b, then the samples"""
    a, b = m.freq_to_inc(BOARD["f_a"]), m.freq_to_inc(BOARD["f_b"])
    x = m.tone_source(5000, a, b)
    with open(os.path.join(OUT, "tone_source.txt"), "w") as f:
        f.write("%08x %08x\n" % (a, b))
        for v in x:
            f.write(h16(v) + "\n")
    print("tone_source   %d samples" % len(x))


def main():
    random.seed(2027)
    os.makedirs(OUT, exist_ok=True)
    write("nco_mixer", mixer_cases())
    write("cic_decim", cic_cases())
    write("comp_fir", fir_cases())
    write("ddc_core", core_cases())
    top_vectors()
    tone_vectors()
    write("fm_demod", fm_cases())


if __name__ == "__main__":
    main()
