// fm transmitter for host/fm_test.py: a 20 kHz carrier on GPIO25 with a short
// tune on it, over and over. "shave and a haircut, two bits", once a second.
//
// board: a plain ESP32 (the S3 doesn't have a DAC, this won't compile on it).
// arduino IDE with the esp32 board package (by Espressif). compiles with 4.0.0.
//
// same wiring as esp32_tone, don't skip the resistors:
//
//   ESP32 GPIO25 --- 4.7k ---+--- JXADC pin 1 (basys 3)
//                            |
//                           1k
//                            |
//   ESP32 GND ---------------+--- JXADC pin 7  and  JXADC pin 5 (GND)
//
// fm means the message moves the carrier's frequency. here it goes up and down
// by 2500 Hz around 20 kHz, as fast as the note (784 to 1047 times a second).
// the size of the wave never changes.
//
// the DAC gets a new value 250000 times a second, by DMA, so the timing comes
// from the crystal and not from this code.

#include "driver/dac_continuous.h"

const int FS       = 250000;
const int CARRIER  = 20000;
const int DEV      = 2500;            // how far the message moves it, Hz
const int SLOTS    = 16;              // slots in the tune, 1/16 s each
const int SLOT_LEN = FS / SLOTS;
const int NOTE_LEN = SLOT_LEN * 4 / 5;      // short gap so G G is two notes

// Hz in each slot. 0 = rest, -1 = keep holding the last note.
// host/fm_test.py has the same list
const int TUNE[SLOTS] = {1047, -1, 784, 784, 880, -1, 784, -1,
                         0, 0, 988, -1, 1047, -1, 0, 0};

int8_t   sine[1024];
uint8_t  buf[2048];
uint32_t carrier_phase = 0, note_phase = 0;   // 2^32 = one turn, like the nco
int      slot = 0, pos = 0;                   // where in the tune we are
uint32_t note_step = 0;
dac_continuous_handle_t dac;

// Hz -> how far the phase moves per sample
uint32_t hz(int f) {
  return ((uint64_t)f << 32) / FS;
}
const uint32_t CARRIER_STEP = hz(CARRIER);
const int32_t  DEV_STEP     = hz(DEV) / 127;  // the message goes to +-127

uint8_t next_sample() {
  if (pos == 0 && TUNE[slot] >= 0) {          // a new note (or a rest) starts
    note_phase = 0;
    note_step  = hz(TUNE[slot]);
  }
  bool held = TUNE[(slot + 1) % SLOTS] < 0;   // no gap in the middle of a note
  if (pos == NOTE_LEN && !held) {
    note_phase = 0;
    note_step  = 0;
  }
  if (++pos == SLOT_LEN) {
    pos  = 0;
    slot = (slot + 1) % SLOTS;
  }

  int32_t message = sine[note_phase >> 22];
  note_phase += note_step;

  carrier_phase += CARRIER_STEP + message * DEV_STEP;     // this line is the fm
  return 128 + sine[carrier_phase >> 22] * 100 / 127;     // 28 to 228 of 255
}

void setup() {
  Serial.begin(115200);
  for (int k = 0; k < 1024; k++) sine[k] = round(127 * sin(2 * PI * k / 1024));

  dac_continuous_config_t cfg = {};
  cfg.chan_mask = DAC_CHANNEL_MASK_CH0;       // GPIO25
  cfg.desc_num  = 8;
  cfg.buf_size  = 2048;
  cfg.freq_hz   = FS;
  cfg.offset    = 0;
  cfg.clk_src   = DAC_DIGI_CLK_SRC_DEFAULT;
  cfg.chan_mode = DAC_CHANNEL_MODE_SIMUL;
  ESP_ERROR_CHECK(dac_continuous_new_channels(&cfg, &dac));
  ESP_ERROR_CHECK(dac_continuous_enable(dac));
  Serial.println("fm on GPIO25, 20 kHz carrier");
}

void loop() {
  for (int k = 0; k < (int)sizeof(buf); k++) buf[k] = next_sample();
  dac_continuous_write(dac, buf, sizeof(buf), NULL, -1);   // waits for room
}
