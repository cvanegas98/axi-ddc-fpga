# axi-ddc-fpga

[![sims](https://github.com/cvanegas98/axi-ddc-fpga/actions/workflows/sims.yml/badge.svg)](https://github.com/cvanegas98/axi-ddc-fpga/actions/workflows/sims.yml)

Digital down converter in SystemVerilog on a Basys 3: real samples in at
100 MHz, complex baseband (I/Q) out at 100 MHz / 2R. NCO + complex mixer,
4 stage CIC decimator, and a 32 tap inverse sinc compensation FIR, all
valid/ready streaming, configured over AXI4-Lite from a second 60 MHz clock.
Every stage is checked
bit for bit against a fixed point python model, and the board checks
itself the same way over serial with an on chip test signal. It also takes a
real analog signal, through the ADC built into the fpga, and has an fm receiver
after the ddc that gets a tune back out of a real fm signal.

## at a glance

| | |
|---|---|
| what | DDC: NCO + complex mixer -> CIC /R -> comp FIR /2, AXI4-Lite control, on a Basys 3 (Artix-7 xc7a35t) |
| clocks | 100 MHz for the ddc, 60 MHz (MMCM) for the uart and registers. settings cross with a req/ack handshake, samples cross through a gray code async fifo |
| rates | 100 MHz in, 3.125 / 1.5625 / 0.781 MHz I/Q out (R = 16 / 32 / 64) |
| nco | 32 bit phase, 0.023 Hz steps, 4096 x 16 sine table in one BRAM (sin and cos off the two ports), 72 dBc SFDR typical, 68 worst case |
| cic | 4 stages, 40 bit, wraps by design, power of 2 gain removed by a rounding shift |
| fir | 32 taps, 18 bit coefs, symmetric folding (16 multiplies), one DSP per channel time shared, rounds + saturates |
| response | flat to +-0.011 dB across the passband at every R, FIR stopband 87 dB, worst alias 63 dB down |
| verified against | a bit exact python model (ints only), per block vectors + whole chain + board level |
| verification | self checking tb for every block in this repo (the uart rx/tx tbs are in the [aes repo](https://github.com/cvanegas98/aes128-axi-fpga)), randomized valid/ready stalls incl. long holds, spot mutation tested |
| on hardware | two tone on chip source -> ddc -> 4096 sample capture fifo -> serial: 5000 samples at each of R = 16/32/64 bit exact vs the model, 0 mismatches, including the ones made after the full fifo stalled the ddc |
| real signal | 20 kHz sine from an ESP32 -> the fpga's own ADC (XADC, 12 bit, 961.5 ksps) -> ddc: found at 19.95 kHz, 62 dB over everything more than 300 Hz away from it |
| fm receiver | an ESP32 sends a tune on a 20 kHz fm carrier, the fpga gets it back: all 7 notes within 0.1 Hz. cordic angle + difference, no DSPs. also bit exact vs the model with the test tones |
| area | whole board design post route: 1744 LUT (8.4%), 48 LUTRAM, 1925 FF (4.6%), 10 BRAM (20%), 4 DSP (4.4%), 1 MMCM, the XADC |
| timing | closes at 100 MHz: WNS +1.339 ns, WHS +0.035 ns, 0 failing endpoints. ddc_core by itself meets 166.7 MHz, up from about 120 after fixing the slowest path |

Vivado 2019.2, part xc7a35tcpg236-1. No IP cores, the whole design is the
.sv files and two .mem files in this repo.

## what it is

![block diagram](docs/block_diagram.svg)

ddc_core is the ddc itself (nco_mixer + cic_decim + comp_fir). Everything
else is there to drive it on the board. The two clocks only meet in two
places, cfg_cdc and the capture fifo. The rest of the parts: the tone source
stands in for an adc (so the output can be checked bit for bit), xadc_source is
a real one, fm_demod gets the message out of an fm signal when it's switched on
(otherwise it's skipped), the fifo catches the output at full speed, and the bridge lets a
python script on the pc read and write registers.

docs/design.md has the details: fixed point format at every point, why
each width is what it is, the handshake rules, and the board plan.

## register map

| offset | name      | access | what                                     |
|--------|-----------|--------|------------------------------------------|
| 0x00   | ID        | ro     | 0xDDC00400                               |
| 0x04   | CTRL      | rw     | bit0 CLEAR, bit1 SRC_EN, bit2 SRC_ADC, bit3 FM |
| 0x08   | NCO_INC   | rw     | f_nco = NCO_INC * 100 MHz / 2^32         |
| 0x0C   | LOG2R     | rw     | 4/5/6 (R = 16/32/64), others ignored     |
| 0x10   | SRC_INC_A | rw     | test tone A step                         |
| 0x14   | SRC_INC_B | rw     | test tone B step                         |
| 0x18   | CAP_COUNT | ro     | samples waiting in the capture fifo      |
| 0x1C   | CAP_DATA  | ro     | pops one sample, {q, i}. with FM on, two message samples |

writing CTRL is what sends the settings (NCO_INC, LOG2R, SRC_INC_A/B) over to
the ddc's clock, all at once. until then the ddc keeps running on the old
ones.

## how it's verified

model/ddc_model.py is the judge. Ints only, no floats, one function per
block. model/gen_vectors.py writes per block vector files from it, and the
tbs compare every output bit for bit, in order, with no extra outputs
allowed.

model/check_float.py checks the model itself, against the same ddc written
in plain floats (exact cos/sin, moving averages, np.convolve). they match to
75 dB or better at all three R, which is just rounding and nco spurs. CI runs
it on every push.

- **tb_nco_mixer**: random input and phase, a phase step that walks every
  table entry at +max and -max input and at one that has to round from exactly
  .5, dc, a negative frequency.
- **tb_cic_decim**: random, worst case bit growth at +max and -max, a step,
  at all three R.
- **tb_comp_fir**: random, impulses (the output is the coefficients), an
  input built from the coefficient signs that saturates both directions, dc.
- **tb_fm_demod**: a real looking fm signal, random, every corner of i and q,
  half turns (the most the angle can move), and a signal of a few LSBs.
- **tb_ddc_core**: the whole chain with two tones + noise at all three R.
  tb/axis_check.sv sits on every link between the blocks and checks the
  valid/ready rules on every clock (valid stays up and data holds still until
  it's taken, valid is low in reset). a covergroup makes sure the run got into
  the hard cases, like a stall that backs up through all three blocks to the
  input, and the tb fails under 100%. every reset hits a chain that's full.
- **tb_tone_source**: 5000 samples vs the model with SRC_EN switching off
  and on in the middle.
- **tb_async_fifo**: random reads and writes vs a queue at 5 clock ratios,
  including writes while full and reads while empty, and an assertion that
  the crossing pointers only change one bit at a time.
- **tb_cfg_cdc**: 400 random settings at 4 clock ratios, each one has to land
  whole and not before the two synchronizer flops are done.
- **tb_ddc_regs**: every register through a slow axi master, AW and W in any
  order, settings can't move while they're crossing, assertions that a response
  holds until it's taken. ends with a reset while a write and a read answer are
  both waiting, and nothing on the bus is allowed to be up during it.
- **tb_xadc_source**: random voltages through a stand in for the XADC
  (tb/fake_xadc.sv), every sample right and exactly 104 clocks apart, and what
  happens when the ddc stops taking them.
- **tb_uart_axil_bridge**: 300 random reads and writes against a slow axi
  slave, junk bytes between commands, assertions on the request side. then a
  reset right as a request goes out.
- **tb_ddc_uart_top**: the board design pin to pin through a bit banged
  uart, same steps as the board script. the capture fifo is only 16 deep
  here, so it fills, stalls the whole chain back to the tone source, and 48
  of the 64 checked samples come after a stall. then 40 more CLEARs with the
  two clocks lined up differently each time, then the analog input, then the fm
  receiver.

The datapath tbs randomly drop valid and ready, and sometimes hold ready low for
50-200 clocks so a finished output has to wait past the next one. Without
the long holds, deleting the output-full backpressure in the cic or fir
still passed - with them, it fails. Rounding, saturation and handshake
mutants were all checked to fail the tbs, and so were 39 more in the
stream handshakes, clock crossings, registers, both sources, bridge and the fifo's
backpressure.
Two of those (settings grabbed too early) got past tb_cfg_cdc at first, so it
has a check for that now. A sim can't show real metastability, that part is
on the two flop synchronizers, the timing constraints and vivado's
report_cdc.

## numbers

model/analyze.py measures these from the model and saves the plots:

![whole chain frequency response](docs/response.png)

captured on the board, R = 16, 5000 samples read back over serial:

![two tone test captured on the board](docs/board_capture_R16.png)

the same test in the python model:

![two tone test in the python model](docs/model_two_tone.png)

a real signal, a 20 kHz tone from an ESP32 into the analog input:

![ESP32 tone captured through the XADC](docs/adc_capture.png)

a real fm signal, one second of a tune ("shave and a haircut, two bits"). this is
what the ddc gets, and what the fm receiver makes out of it.
[docs/fm_tune.wav](docs/fm_tune.wav) is the sound:

![fm signal and the tune the fpga got out of it](docs/fm_capture.png)

the setup. ESP32 on the right makes the signal, two resistors on the breadboard
bring it under 1 V, and it goes into the JXADC header on the left:

![ESP32, breadboard and basys 3](docs/adc_setup.jpg)

- docs/response.png: whole chain response at R = 16/32/64. passband flat to
  +-0.011 dB, fir stopband 87 dB, worst alias 63 dB down.
- docs/nco_sfdr.png: 71.7 dBc SFDR at 12.35 MHz, limited by 12 bit phase
  truncation. the worst case step gives 68.3. (this used to say 66.8, which
  was the fft window leaking and not the nco - a perfect tone measured 66.8
  too. it's a blackman-harris window now, good to 92 dB.)
- docs/model_two_tone.png: from the python model, not the board. same
  settings as the board's default test (nco 10 MHz, tone A at
  10.3 MHz shows at +300 kHz, tone B at 17 MHz is gone), next biggest thing
  75 dB down.
- docs/adc_capture.png: from the board. the tone is at -18.0 dBFS, I expected
  about -17. the noise drops off at the edges because that's the ddc's filter.
- docs/fm_capture.png: from the board. in the bottom plot the two don't sit exactly
  on top of each other because the script only lines them up to the nearest
  sample (0.13 ms).

post route on the xc7a35t-1, whole board design (ddc + tone source +
analog input + fm receiver + capture fifo + uart): 1744 LUT, 48 LUTRAM, 1925 FF, 10 BRAM, 4 DSP,
1 MMCM. timing closes at 100 MHz with +1.339 ns setup slack and +0.035 ns hold slack.
ddc_core by itself went from about 120 MHz to 166.7 by negating after the
mixer's q multiply instead of before (docs/design.md has the sweep). most
of the BRAM is the test harness: the 4096 x 32 capture fifo and the tone
source's sine table.

the vivado reports for that build are in docs/reports (I only took my laptop's
name and folder path out of them):

- [timing.rpt](docs/reports/timing.rpt): every constraint met, and the slowest paths
- [utilization.rpt](docs/reports/utilization.rpt), and
  [utilization_by_block.rpt](docs/reports/utilization_by_block.rpt). the ddc itself
  is 1017 LUT, 1153 FF, 4 BRAM and all 4 DSP, and the fm receiver is 266 LUT and 165 FF
- [cdc.rpt](docs/reports/cdc.rpt): every signal that crosses between the clocks. no
  critical ones, docs/design.md goes through the warnings

## what a stall looks like

![the fifo filling up and stalling the ddc](docs/waveform.png)

when the capture fifo is full nothing gets thrown away, every block just waits
for the one after it. (with the test tones. a real adc can't wait, so there new
samples are lost.) this is from a simulation of the whole board design at
R = 16, with the fifo cut down to 16 samples. it takes 53 clocks for the stall to
get back to the source because the blocks still have room for a few samples.
after the pc reads one, exactly 32 go in at the front, which is what one
output costs at R = 16. scripts/plot_wave.py draws it from the simulation's vcd file.

## running it

python (numpy, matplotlib for the plots):

    python model/make_tables.py      # rtl/sine_lut.mem + rtl/fir_coefs.mem
    python model/gen_vectors.py      # vectors/*.txt
    python model/check_float.py      # model vs a plain float ddc
    python model/analyze.py          # docs/*.png + the numbers above

sims, gui: Tools > Run Tcl Script on vivado/create_project.tcl, then Run
Simulation (default top is tb_ddc_core, every tb is in sim_1 and self
checking). terminal: `vivado -mode batch -source vivado/run_all_tbs.tcl`
runs all twelve and prints PASS/FAIL for each. `bash scripts/run_verilator.sh`
does the same in verilator (5.054 or newer), and github actions runs it on every push.
`bash scripts/lint.sh` turns every verilator warning on for the rtl and fails on
any of them. the ones that are fine are in scripts/lint.vlt with the reason.

board:

    vivado -mode batch -source vivado/build_bitstream.tcl
    vivado -mode batch -source vivado/program.tcl
    pip install pyserial numpy
    python host/board_test.py COM5 --all --plot

real signal (needs an ESP32, a 4.7k and a 1k resistor, the wiring is at the
top of host/esp32_tone/esp32_tone.ino):

    python host/adc_test.py COM5 --plot

it finds the ESP32's 20 kHz tone, checks that moving the nco 2 kHz moves the
tone 2 kHz the other way, and that it's gone when tuned 100 kHz away. on my
board (Dec 23):

    ID register                        ok 0xddc00300
    tone found                         ok at 19948 Hz, -18.0 dBFS, 61.7 dB over the next thing
    nco -2000 Hz moves it +2000 Hz     ok moved +1997 Hz
    gone when tuned 100 kHz away       ok -86.9 dBFS left

fm receiver (same wiring, put host/esp32_fm/esp32_fm.ino on the ESP32):

    python host/board_test.py COM5 --fm
    python host/fm_test.py COM5 --save

the first one is bit exact against the model with the test tones. in the second
the ESP32 plays a one second tune on a 20 kHz fm carrier, and the fpga gets the
tune back: rtl/fm_demod.sv takes the angle of every ddc sample with a cordic,
and how far it turned since the last one is the message. the script checks every
note, and --save writes what the fpga heard to a wav file. on my board (Dec 23):

    ID register                        ok 0xddc00400
    carrier found                      ok -14.6 dBFS
    the tune is in there               ok 0.945 match, carrier +6 Hz off
    note C, 1047 Hz                    ok 1047.0 Hz
    note G, 784 Hz                     ok 784.0 Hz
    note G, 784 Hz                     ok 784.0 Hz
    note A, 880 Hz                     ok 880.0 Hz
    note G, 784 Hz                     ok 784.0 Hz
    rest                               ok 29 Hz rms left
    rest                               ok 28 Hz rms left
    note B, 988 Hz                     ok 987.9 Hz
    note C, 1047 Hz                    ok 1047.0 Hz
    rest                               ok 28 Hz rms left
    rest                               ok 28 Hz rms left
    moves the carrier +-2500 Hz        ok +-2441 Hz

result of board_test.py on my board (Dec 23): ID reads back, config reads back, the fifo
fills to 4096 and stalls the ddc, and 5000 samples at each of R = 16, 32 and
64 match the model bit for bit. the last 904 of those were made after the
stall. the plots land in docs/board_capture_R16/32/64.png. (at R = 64 tone A
is outside the usable passband, so it's supposed to come out smaller there.)

leds: U16 (led0) heartbeat, E19 (led1) SRC_EN, U19 (led2) capture fifo
full, led3-15 the fifo count in binary - after a run the fifo is full at
4096 = bit 12, so L1 (led15) is on.
