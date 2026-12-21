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

## handshakes

AXI4-Stream style valid/ready between every stage. each block only moves
state on an accepted sample, so stalling anything anywhere changes when
samples come out but never what they are. that's the property the board
test leans on: the capture fifo fills, stalls the whole chain back to the
tone source, and the pc reads samples out at serial speed - and they still
match the model bit for bit. (tb_ddc_uart_top does this with a 16 deep fifo.)

- nco_mixer: 3 stage pipeline, one shared enable (`!m_tvalid || m_tready`).
- cic_decim: only blocks the one input in R that produces an output, and
  only while the output register is still full.
- comp_fir: takes inputs in pairs, blocks while it's computing.

## registers (rtl/ddc_regs.sv)

| offset | name      | access | what                                           |
|--------|-----------|--------|------------------------------------------------|
| 0x00   | ID        | ro     | 0xDDC00100                                     |
| 0x04   | CTRL      | rw     | bit0 CLEAR (pulse, reads 0), bit1 SRC_EN       |
| 0x08   | NCO_INC   | rw     | f_nco = NCO_INC * 100 MHz / 2^32               |
| 0x0C   | LOG2R     | rw     | 4/5/6, other values ignored. reset 5           |
| 0x10   | SRC_INC_A | rw     | test tone A step                               |
| 0x14   | SRC_INC_B | rw     | test tone B step                               |
| 0x18   | CAP_COUNT | ro     | samples in the capture fifo                    |
| 0x1C   | CAP_DATA  | ro     | pops one {q, i} sample                         |

Change LOG2R / NCO_INC, then CLEAR. CLEAR resets the datapath, the tone
source and the capture fifo, so every run starts from the same state.

## verification

The python model (model/ddc_model.py) is the judge. It's ints only, no
floats, written per block so each block's tb gets its own vectors.

| tb               | what                                                    |
|------------------|---------------------------------------------------------|
| tb_nco_mixer     | 11392 samples: random, every table entry at +max and -max, dc lo, negative freq |
| tb_cic_decim     | 549 outputs: random, worst case growth both signs, step, at R = 16/32/64 |
| tb_comp_fir      | 1696 outputs: random, impulses (output = the coefs), saturation both ways, dc |
| tb_ddc_core      | 460 outputs: two tone + noise at all 3 R incl. negative nco, random |
| tb_tone_source   | 5000 samples, SRC_EN toggling, ready drops |
| tb_sync_fifo     | 8 deep, random traffic vs a queue, writes while full, reads while empty |
| tb_ddc_regs      | every register, slow axi master, AW/W in any order, CLEAR pulse, CAP_DATA pops |
| tb_uart_axil_bridge | 300 random commands against a slow axi slave, junk between commands |
| tb_ddc_uart_top  | pin to pin over a bit banged uart: ID, register readback, illegal LOG2R, 64 captured samples through a 16 deep fifo (so most come after a stall), repeat after CLEAR |

The datapath tbs randomly drop input valid and output ready (25%), and now and
then hold ready low for 50-200 clocks so an output has to sit and wait
past the next one. The checks are spot mutation tested: a wrong rounding
constant, removed saturation, wrong cic shift, a phase that steps on
unaccepted samples, and both blocks' output-full backpressure removed all
make the tbs fail. (the backpressure mutants only died after the long
stalls were added.)

All 9 pass in Verilator 5.020. The first five also passed in Vivado 2019.2
xsim on Dec 21, before the four newer tbs and the 16 deep fifo were added.

## board plan (no extra hardware)

1. **synthetic source** (built): rtl/tone_source.sv makes two tones from a
   second sine table, x = sinA/2 + sinB/4. tone A sits in the passband, tone
   B outside it. deterministic from CLEAR, so the model knows every sample.
   host/board_test.py configures it over serial, reads the capture fifo and
   compares every sample to the model. bring-up order: ID, register
   readback, fifo filling, bit exact samples.
2. **xadc live path** (january): the basys 3 JXADC header takes an analog
   input into the XADC (12 bit, ~1 Msps, unipolar 0-1V). a function
   generator (or the board's own pwm through an rc filter, if no generator)
   gives a real tone. that can't be bit exact against a model, so the check
   is the spectrum: tone lands where the nco math says, and the snr is
   sane for 12 bits.
3. optional upgrade: Pmod AD1 / I2S2 for a faster or audio band adc. not
   needed for anything above.

## not done yet / next

- ~~xsim run of all 5 tbs, synth + timing at 100 MHz~~ done Dec 21: all 5
  pass in xsim, timing met (WNS +0.591 ns), numbers in the README.
- ~~board run of host/board_test.py --all~~ done Dec 21: bit exact at all 3 R.
- SVA protocol assertions between the ddc stages and covergroups, like the
  aes repo has.
- xadc path.
