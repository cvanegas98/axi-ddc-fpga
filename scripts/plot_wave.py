"""Draws docs/waveform.png from a simulation of the whole board design.

1. build tb_ddc_uart_top and run it with +wave, that saves wave.vcd. in
   verilator (from the repo root, 5.054 or newer):
     mkdir -p build_verilator/wave
     cp vectors/*.txt rtl/*.mem build_verilator/wave
     verilator --binary --timing --assert --trace -Wno-fatal -Wno-WIDTH \\
       --Mdir build_verilator/wave/obj --top-module tb_ddc_uart_top -o sim \\
       rtl/*.sv rtl/uart/*.sv tb/axis_check.sv tb/fake_xadc.sv tb/tb_ddc_uart_top.sv
     (cd build_verilator/wave && ./obj/sim +wave)
2. python scripts/plot_wave.py build_verilator/wave/wave.vcd

every line in the picture comes from the vcd, only the text is added here.
gtkwave opens the same file. (needs matplotlib)
"""

import os
import sys

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

REPO = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")

# name in the picture, valid, ready
LINKS = [("source to mixer", "src_valid", "src_ready"),
         ("mixer to cic", "u_ddc.mix_v", "u_ddc.mix_r"),
         ("cic to fir", "u_ddc.cic_v", "u_ddc.cic_r"),
         ("fir to fifo", "ddc_valid", "ddc_ready")]
BLUE, ORANGE, INK = "#2a78d6", "#eb6834", "#33322e"


def load(path, names):
    """value of every signal in names, just before each rising edge of clk"""
    ids, scope, clocks = {}, [], []
    now = {n: 0 for n in names}
    with open(path) as f:
        for line in f:
            t = line.split()
            if not t:
                continue
            if t[0] == "$scope":
                scope.append(t[2])
            elif t[0] == "$upscope":
                scope.pop()
            elif t[0] == "$var":
                name = ".".join(scope[2:] + [t[4]])       # without tb.dut
                if scope[1:2] == ["dut"] and name in now:
                    ids.setdefault(t[3], []).append(name)
            elif t[0][0] in "01xzb" and ids:
                if t[0][0] == "b":
                    val, i = t[0][1:], t[1]
                else:
                    val, i = t[0][0], t[0][1:]
                for name in ids.get(i, []):
                    if name == "clk" and val == "1":
                        clocks.append(dict(now))
                    now[name] = int(val.replace("x", "0").replace("z", "0"), 2)
    for c in clocks:
        c["ddc_ready"] = 1 - c["cap_full"]
    return clocks


def trace(ax, y, vals, t0, color=INK):
    """one digital signal, 0.6 tall"""
    xs, ys = [], []
    for k, v in enumerate(vals):
        xs += [t0 + k, t0 + k + 1]
        ys += [y + 0.6 * v] * 2
    ax.plot(xs, ys, color=color, lw=1.4, solid_joinstyle="miter")


def links(ax, c, a, b, zero, title):
    """valid and ready of all four links. orange = a sample is waiting"""
    y, ticks = 0, []
    for name, v, r in LINKS[::-1]:
        for k in range(a, b):
            waits = c[k][v] and not c[k][r]
            moves = c[k][v] and c[k][r]
            if waits or moves:
                ax.add_patch(plt.Rectangle((k - zero, y - 0.15), 1, 1.9, lw=0, alpha=0.28,
                                           color=ORANGE if waits else BLUE))
        trace(ax, y, [c[k][r] for k in range(a, b)], a - zero)
        trace(ax, y + 1, [c[k][v] for k in range(a, b)], a - zero)
        ticks += [(y + 0.3, "ready"), (y + 1.3, name + "   valid")]
        y += 2.2
    trace(ax, y, [c[k]["cap_full"] for k in range(a, b)], a - zero)
    ticks.append((y + 0.3, "fifo full"))
    ax.set_ylim(-0.2, 9.6)
    finish(ax, a - zero, b - zero, ticks, title)


def finish(ax, x0, x1, ticks, title):
    ax.set_xlim(x0, x1)
    ax.set_yticks([t for t, _ in ticks], [n for _, n in ticks], fontsize=8.5)
    ax.tick_params(length=0, colors=INK)
    ax.tick_params(axis="x", labelsize=8.5)
    for s in ax.spines.values():
        s.set_visible(False)
    ax.set_title(title, loc="left", fontsize=10.5, color=INK, fontweight="bold")


def main():
    names = ["clk", "cap_full", "src_data", "u_ddc.mix_i"]
    names += [n for l in LINKS for n in l[1:] if n != "ddc_ready"]
    c = load(sys.argv[1], names)

    # the clocks worth looking at
    full = next(k for k in range(len(c)) if c[k]["cap_full"])
    stop = next(k for k in range(full, len(c)) if not c[k]["src_ready"])
    go = next(k for k in range(stop, len(c)) if not c[k]["cap_full"])
    again = next(k for k in range(go + 1, len(c))
                 if not any(c[k + j][r] for j in range(40) for _, _, r in LINKS))

    fig, ax = plt.subplots(3, 1, figsize=(10, 10.6), height_ratios=[1, 1, 0.62])
    links(ax[0], c, full - 12, stop + 12, full,
          "1. the fifo fills up. the stall takes %d clocks to get back to the source" % (stop - full))
    ax[0].set_xlabel("clocks after the fifo filled up", fontsize=8.5, color=INK)
    links(ax[1], c, go - 8, again + 8, go,
          "2. the pc reads one sample. one more goes in, and it fills up again")
    ax[1].set_xlabel("clocks after the fifo had room", fontsize=8.5, color=INK)

    # zoom in on the source stopping, with the data this time
    a, b = stop - 5, stop + 5
    z = ax[2]
    trace(z, 3.6, [c[k]["src_valid"] for k in range(a, b)], a - full)
    trace(z, 2.6, [c[k]["src_ready"] for k in range(a, b)], a - full)
    for y, sig in ((1.4, "src_data"), (0.2, "u_ddc.mix_i")):
        k = a
        while k < b:
            e = k
            while e < b and c[e][sig] == c[k][sig]:
                e += 1
            held = e - k > 1
            z.add_patch(plt.Rectangle((k - full + 0.04, y), e - k - 0.08, 0.75, lw=0,
                                      color=ORANGE if held else BLUE, alpha=0.28))
            z.text((k + e) / 2 - full, y + 0.36, "%04x" % c[k][sig] + (", held" if held else ""),
                   ha="center", va="center", fontsize=9, color=INK, family="monospace")
            k = e
    z.set_ylim(0, 4.5)
    finish(z, a - full, b - full,
           [(0.55, "mixer i out"), (1.75, "source data"), (2.9, "ready"), (3.9, "source to mixer   valid")],
           "3. the same stop, zoomed in. the data holds still, so nothing gets lost")
    z.set_xlabel("clocks after the fifo filled up", fontsize=8.5, color=INK)

    key = [plt.Rectangle((0, 0), 1, 1, color=BLUE, alpha=0.28, lw=0),
           plt.Rectangle((0, 0), 1, 1, color=ORANGE, alpha=0.28, lw=0)]
    fig.legend(key, ["a sample moves (valid and ready)", "a sample waits (valid, not ready)"],
               loc="upper right", ncols=2, frameon=False, fontsize=9, labelcolor=INK)
    fig.tight_layout(rect=(0, 0, 1, 0.97), h_pad=1.6)
    out = os.path.join(REPO, "docs", "waveform.png")
    fig.savefig(out, dpi=130)
    print("saved docs/waveform.png, stall took %d clocks" % (stop - full))


if __name__ == "__main__":
    main()
