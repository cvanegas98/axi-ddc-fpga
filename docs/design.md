# ddc design notes

What the design is, why each number is what it is, and what's left. The
README is the short version.

## what it does

Real samples in at 100 MHz, complex baseband out at 100 MHz / 2R:

    x (real, Q1.15) -> [nco + mixer] -> [cic, /R] -> [comp fir, /2] -> {q, i}

The nco picks a center frequency, the mixer shifts it to 0 Hz, and the two
filters throw away everything except a narrow band around it while dropping
the sample rate. That's the front end of basically every radio / radar
receiver: an adc samples a wide band and the ddc picks out one channel.

| R  | output rate | usable passband (flat to 0.01 dB) |
|----|-------------|-----------------------------------|
| 16 | 3.125 MHz   | +-625 kHz                         |
| 32 | 1.5625 MHz  | +-312 kHz                         |
| 64 | 781 kHz     | +-156 kHz                         |

## the blocks

### nco + mixer (rtl/nco_mixer.sv)

- 32 bit phase accumulator, step = NCO_INC. resolution 100 MHz / 2^32 = 0.023 Hz.
- top 12 phase bits address a 4096 x 16 sine table in one BRAM. both BRAM
  ports read it: port a at the phase (sin), port b a quarter turn later
  (cos). no separate cos table.
- i = round(x * cos), q = round(-x * sin), so the output is x * e^(-j phase)
  and a tone at +f_nco lands at dc.
- dropping the low 20 phase bits is phase truncation. it makes spurs: the
  rule of thumb is ~6 dB per address bit, and the model measures 71.7 dBc
  SFDR at 12.35 MHz (docs/nco_sfdr.png) and 68.3 dBc at the worst case step. more bits, a quarter wave table, or
  phase dither would push that down. not needed for this.
- table amplitude is 32767, never -32768, so -sin always fits in 16 bits.

### cic decimator (rtl/cic_decim.sv)

- N = 4 stages, M = 1, R = 16/32/64.
- bit growth = N log2(R) = 24 bits at R = 64, so 16 + 24 = 40 bit registers.
  no hogenauer pruning, every stage is a full 40 bits. simpler, and the part
  has plenty of flops.
- the integrators wrap constantly. that's fine: two's complement is modular,
  so the combs undo the wraps as long as the final result fits in 40 bits,
  which the growth math guarantees. the model wraps at 40 bits too, and the
  worst case tests (dc at +max and -max for 20R samples) exercise it.
- gain is R^4 = 2^(4 log2 R), a power of two, so getting back to unity gain
  is a round-half-up shift by 16/20/24 bits. max output = max input, no
  saturation needed.
- combs run once per R inputs, one stage per clock, so there's only ever
  one 40 bit subtract between flops.

### compensation fir (rtl/comp_fir.sv)

- the cic's sinc^4 response droops across the passband. this fir is an
  inverse sinc to flatten it, and it's also the real anti-alias filter for
  the last decimate by 2.
- 32 taps, symmetric, 18 bit Q1.17 coefficients. least squares design in
  model/make_tables.py, passband 0 - 0.1 fs_cic (target 1/cic), stopband
  0.25 - 0.5 fs_cic (target 0).
- result after quantizing: whole chain flat to +-0.011 dB over the passband
  at all three R, fir stopband 87 dB down, worst alias from the cic + fir
  combination 63 dB down (docs/response.png).
- one multiplier per channel, used 16 times per output. symmetric folding
  adds x[n-k] + x[n-31+k] before the multiply so it's 16 multiplies, not 32.
  time budget: one output per 2 inputs, and inputs come at most every 16
  clocks (R >= 16), so there are 32 clocks per output and it needs ~19.
- sum of |h| is 1.59, so a worst case full scale input can push the output
  past 1.0. the output rounds and then saturates. tb_comp_fir has a case
  built from the signs of the coefficients that saturates both ways.
- samples live in a 32 entry circular buffer (distributed ram). after
  reset/CLEAR it zeroes itself in 32 clocks so outputs match the model,
  which starts from zeros.

### fm receiver (rtl/fm_demod.sv)

After the ddc, on when CTRL bit 3 is set. In fm the message is in how fast the
carrier's angle turns, so: angle of each sample, minus the angle before it.

- the angle is atan2(q, i), from a cordic. it turns the point towards angle 0
  in steps of atan(1), atan(1/2), atan(1/4)... and adds up how far it went.
  shifts and adds only, no DSPs. one step per clock, 16 steps, 18 clocks per
  sample. the ddc makes a sample every 2R = 32 clocks at the fastest.
- the steps add up to +-99 degrees, so points on the left half get turned half a
  turn first.
- a cordic makes the point 1.65x longer. with both i and q at full scale that's
  2.33x, so x and y get 2 more bits on top. 4 more on the bottom keep the shifts
  from losing much.
- the angle is 20 bits and 2^20 is a full turn, so the subtraction wraps around
  by itself.
- 4 differences get added up. that averages them and drops the rate by 4, so
  4096 words of fifo hold 1.09 s of message instead of 0.14 s (two 16 bit
  samples per word). it's a crude filter: 1 kHz comes out 2.4% small. fine for
  notes, voice would want a real fir here.
- out: 16 bits, 65536 = the ddc's output rate. 0.46 Hz per LSB on the analog
  input.
- how loud the signal is doesn't matter, only the angle is used.

What it's set up for on the analog input: 30 ksps out of the ddc, flat to
+-6 kHz. An fm signal takes up about 2 x (deviation + highest message
frequency). With +-2.5 kHz and notes up to 1047 Hz that's 7.1 kHz, so it fits.
The ESP32 makes it at 250 ksps with its DAC and DMA, timed by its crystal.

## fixed point summary

| point             | format     | bits | rounding           | overflow                 |
|-------------------|------------|------|--------------------|--------------------------|
| input x           | Q1.15      | 16   | -                  | -                        |
| sine table        | Q1.15      | 16   | round to nearest   | amplitude 32767          |
| mixer product     | Q2.30      | 32   | -                  | can't                    |
| mixer out         | Q1.15      | 16   | half up            | can't (|x cos| < 1)      |
| cic internal      | Q25.15     | 40   | -                  | wraps, cancels by design |
| cic out           | Q1.15      | 16   | half up, >> 4log2R | can't (gain exactly 1)   |
| fir pre-add       | Q2.15      | 17   | -                  | can't                    |
| fir coef          | Q1.17      | 18   | round to nearest   | max |h| = 0.33           |
| fir product       | Q3.32      | 35   | -                  | can't                    |
| fir accumulator   | Q8.32      | 40   | -                  | can't                    |
| fir out           | Q1.15      | 16   | half up, >> 17     | saturates                |
| cordic x, y       | Q3.19      | 22   | shifts round down  | can't                    |
| angle             | turns/2^20 | 20   | -                  | wraps, a full turn is 0  |
| message out       | rate/2^16  | 16   | down, >> 6         | can't                    |

## handshakes

AXI4-Stream style valid/ready between every stage. each block only moves
state on an accepted sample, so stalling anything anywhere changes when
samples come out but never what they are. that's the property the board
test leans on: the capture fifo fills, stalls the whole chain back to the
tone source, and the pc reads samples out at serial speed - and they still
match the model bit for bit. (tb_ddc_uart_top does this with a 16 deep fifo, and the board test reads 5000
samples through the 4096 deep one.)

- nco_mixer: 3 stage pipeline, one shared enable (`!m_tvalid || m_tready`).
- cic_decim: only blocks the one input in R that produces an output, and
  only while the output register is still full.
- comp_fir: takes inputs in pairs, blocks while it's computing.

## the two clocks

The ddc runs on the board's 100 MHz. The uart, bridge and registers run on
60 MHz from an MMCM (rtl/clk_gen.sv, 100 * 9 / 15). A real adc board has the
same split: the samples come in on the adc's clock and the control side has
its own. Nothing in the uart or registers needs 100 MHz.

Two things cross:

- **settings, 60 -> 100 (rtl/cfg_cdc.sv).** 102 bits can't go through
  synchronizers, each bit could land on a different clock. So one wire
  crosses (req, two flops), and the settings hold still behind it. The ddc
  side copies them all on one clock and answers with ack. The registers
  don't take a new write until ack is back down.
- **samples, 100 -> 60 (rtl/async_fifo.sv).** Dual clock fifo. Each side
  needs the other's pointer to know full/empty, and the pointers cross in
  gray code, which changes one bit per step. Caught mid change it reads as
  the old value or the new one, and both are safe: full and empty can clear
  a couple of clocks late, but never early.

CLEAR has to reset both sides of the fifo, or one side's pointer would be
back at 0 and the other's wouldn't. The read side goes into reset first and
comes out last, with the handshake doing the timing.

Reset: btnC resets the MMCM, its locked output drops, and each clock has its
own two flop synchronizer on locked.

Constraints: vivado times paths between the two clocks as if the edges lined
up in a known way, which doesn't mean anything here. They get
set_max_delay -datapath_only 10 ns instead. A false path would be easier, but
then the router could put any delay on them, and gray code only works if all
the bits show up within about a clock of each other.
vivado/build_bitstream.tcl writes report_cdc to post_route_cdc.rpt.

## registers (rtl/ddc_regs.sv)

| offset | name      | access | what                                           |
|--------|-----------|--------|------------------------------------------------|
| 0x00   | ID        | ro     | 0xDDC00400                                     |
| 0x04   | CTRL      | rw     | bit0 CLEAR (reads 0), SRC_EN, bit2 SRC_ADC, bit3 FM |
| 0x08   | NCO_INC   | rw     | f_nco = NCO_INC * 100 MHz / 2^32               |
| 0x0C   | LOG2R     | rw     | 4/5/6, other values ignored. reset 5           |
| 0x10   | SRC_INC_A | rw     | test tone A step                               |
| 0x14   | SRC_INC_B | rw     | test tone B step                               |
| 0x18   | CAP_COUNT | ro     | samples in the capture fifo                    |
| 0x1C   | CAP_DATA  | ro     | pops one {q, i} sample, or two message samples |

Settings don't reach the ddc until CTRL is written, then they all switch on
the same clock. Change LOG2R / NCO_INC, then CLEAR. CLEAR resets the datapath, the tone
source and the capture fifo, so every run starts from the same state.

Reset is synchronous, but AXI wants every valid low for the whole reset, also in
the clock where it starts. So the registers and the bridge put !rst on their valid
(and the registers on their ready too) on the way out. AWPROT and ARPROT are wired
through because AXI4-Lite has them, nothing uses the values.
That and the lint cleanup cost 2 LUTs, and the board is still bit exact at all three R.

## verification

The python model (model/ddc_model.py) is the judge. It's ints only, no
floats, written per block so each block's tb gets its own vectors.
model/check_float.py checks it against a separate float version of the ddc.

| tb               | what                                                    |
|------------------|---------------------------------------------------------|
| tb_nco_mixer     | 15488 samples: random, every table entry at +max, -max and one that rounds from exactly .5, dc lo, negative freq |
| tb_cic_decim     | 549 outputs: random, worst case growth both signs, step, at R = 16/32/64 |
| tb_comp_fir      | 1696 outputs: random, impulses (output = the coefs), saturation both ways, dc |
| tb_fm_demod      | 895 words: fm signal, random, corners and 0,0, half turns, a few LSBs of signal |
| tb_ddc_core      | 460 outputs: two tone + noise at all 3 R incl. negative nco, random. handshake checker on every link, coverage has to be 100%, resets on a full chain |
| tb_tone_source   | 5000 samples, SRC_EN toggling, ready drops |
| tb_async_fifo    | 8 deep, 5 clock ratios, random traffic vs a queue, writes while full, reads while empty, pointers move one bit at a time |
| tb_cfg_cdc       | 400 random settings at 4 clock ratios, whole and not too early, CLEAR resets both fifo sides |
| tb_ddc_regs      | every register, slow axi master, AW/W in any order, settings hold still while crossing, CAP_DATA pops |
| tb_xadc_source   | 500 random voltages through tb/fake_xadc.sv, 104 clocks apart, stalls drop new samples and keep the old one |
| tb_uart_axil_bridge | 300 random commands against a slow axi slave, junk between commands |
| tb_ddc_uart_top  | pin to pin over a bit banged uart: ID, register readback, illegal LOG2R, 64 captured samples through a 16 deep fifo (so most come after a stall), 41 more runs after CLEAR, source off, two voltages on the analog input, 40 words from the fm receiver |

The datapath tbs randomly drop input valid and output ready (25%), and now and
then hold ready low for 50-200 clocks so an output has to sit and wait
past the next one. The checks are spot mutation tested: a wrong rounding
constant, removed saturation, wrong cic shift, a phase that steps on
unaccepted samples, and both blocks' output-full backpressure removed all
make the tbs fail. (the backpressure mutants only died after the long
stalls were added.)

All 12 pass in Vivado 2019.2 xsim and in Verilator 5.054.

## fmax

vivado/fmax_sweep.tcl builds ddc_core by itself at a tighter and tighter clock.
WNS in ns, before and after fixing the slowest path:

| period | clock     | before | after  |
|-------:|----------:|-------:|-------:|
| 8.0 ns | 125.0 MHz | -0.233 |        |
| 7.0 ns | 142.9 MHz | -1.395 | +0.633 |
| 6.0 ns | 166.7 MHz | -2.394 | +0.063 |
| 5.0 ns | 200.0 MHz |        | -0.824 |

**Before**, every run failed. period - WNS is how long the slowest path really
takes, and all three say 8.2 to 8.4 ns, so about 120 MHz. It was the same path
every time: `x1 * -sin1` in nco_mixer. Negating sin1 is a carry chain, the
result doesn't fit one DSP so the multiply took two, and all of that was in one
clock. 85% of the delay was logic, so better placement wouldn't have helped.

**The fix** is to not negate at all before the multiply. q = round(-x sin) is
(16384 - x sin) >> 15, so stage 2 does x * sin in one DSP and stage 3 already
had an adder for the rounding, it just subtracts now. Exactly the same bits
out, no extra clocks, one less DSP (5 -> 4).

**After**, it meets 166.7 MHz and fails at 200, where the path needs 5.8 ns. So
the limit is around 170 MHz. The slowest path moved to the fir, and there are
two of them about as slow as each other: reading the sample buffer into the
DSP, and the round + saturate at the end. Both could take another register,
the fir has clocks to spare (it needs ~19 of its 32), but there's no reason to
at 100 MHz.

On the board build (100 MHz) the slack went from +0.838 to +1.906 ns. The
slowest path there isn't math anymore, it's the capture fifo's full flag. ready
goes from there back through the fir, cic and mixer with no register on the
way. A skid buffer would cut that if it ever mattered. (With the
analog input added it was +1.222 ns, still that path. With the fm receiver it's
+1.339 ns, and the slowest path is the ddc's reset going to every cic register,
94% of it is wire.)

## board plan

1. **synthetic source** (built): rtl/tone_source.sv makes two tones from a
   second sine table, x = sinA/2 + sinB/4. tone A sits in the passband, tone
   B outside it. deterministic from CLEAR, so the model knows every sample.
   host/board_test.py configures it over serial, reads the capture fifo and
   compares every sample to the model. bring-up order: ID, register
   readback, fifo filling, bit exact samples.
2. **xadc live path** (built, works on the board): rtl/xadc_source.sv,
   0-1 V on JXADC pins 1 and 7, 12 bits at 961.5 ksps. An ESP32's DAC makes a
   20 kHz tone and two resistors bring it under 1 V.
   - the ddc runs on the adc's sample rate here, so f_nco = NCO_INC * 961.5
     kHz / 2^32 and R = 16 gives 30 ksps out, flat to +-6 kHz. Nothing in the
     datapath changed, a sample just shows up every 104 clocks instead of
     every clock.
   - can't be bit exact, nobody knows the exact voltage. host/adc_test.py
     checks the spectrum: the tone is there, it moves the right way by the
     right amount when the nco moves, and it's gone when tuned away.
   - an adc can't wait, so once the capture fifo is full new samples are lost.
     one capture is 4096 samples (0.14 s) and then a new CLEAR.
   - offset between the DAC's middle (about 0.29 V) and the adc's (0.5 V) is a
     tone at 0 Hz, which the ddc filters out like any other.
   - Dec 23 on the board: a multimeter reads 1.625 V dc at GPIO25 and 288 mV
     after the resistors, a ratio of 5.64 (5.7 on paper). the tone came out at
     19948 Hz and -18.0 dBFS. on paper it's -17: the DAC at half swing is
     0.825 V peak, / 5.7 = 0.145 V, that's 10.8 dB under the adc's 0.5 V, and
     the mixer splits a real tone in two halves, another 6 dB.
   - moving the nco 2 kHz moved it 1997 Hz, and an fft bin is 7 Hz, so that's
     as close as this can see. tuned 100 kHz away what's left is 69 dB lower.
3. **fm receiver** (built, works on the board): same wiring, the ESP32 plays a
   tune on a 20 kHz fm carrier and host/fm_test.py checks what comes out of
   fm_demod. Dec 23: every note within 0.1 Hz, rests at 29 Hz rms or less where
   a note is +-2500. The +-2441 Hz it measures is about what averaging 4 does to
   notes this high.
4. optional upgrade: Pmod AD1 / I2S2 for a faster or audio band adc. not
   needed for anything above.

## not done yet / next

- ~~xsim run of all 5 tbs, synth + timing at 100 MHz~~ done Dec 21: all 5
  pass in xsim, timing met (WNS +0.591 ns), numbers in the README.
- ~~board run of host/board_test.py --all~~ done Dec 21: bit exact at all 3 R.
- ~~xsim, timing, report_cdc and a board run for the two clock version~~ done
  Dec 21: 10/10, WNS +0.231 ns, bit exact on the board.
- ~~the 2 things report_cdc flagged~~ fixed, and gone from the report on the next
  build. ASYNC_REG was missing on the uart rx synchronizer, and CLEAR crossed
  through an AND gate that it didn't recognize, now it's grabbed on one clock
  with the settings. what's left is warnings on the gray pointers and the
  settings, which are the two patterns explained up in "the two clocks".
- ~~SVA protocol assertions between the ddc stages and covergroups, like the
  aes repo has~~ done, tb/axis_check.sv and tb_ddc_core.
- ~~xsim, vivado and board run with the analog input~~ done Dec 23: 11/11, WNS
  +1.222 ns, still bit exact on the test tones, and it finds the ESP32's tone.
- ~~xsim, vivado and board run with the fm receiver~~ done Dec 23: 12/12, WNS
  +1.339 ns, bit exact with it on and off, and every note of the ESP32's tune.
