// signal generator for the analog input test: one steady 20 kHz sine on GPIO25.
//
// board: a plain ESP32 (the S3 doesn't have a DAC, this won't compile on it).
// arduino IDE with the esp32 board package (by Espressif). compiles with 4.0.0.
//
// wiring, with everything unplugged:
//
//   ESP32 GPIO25 --- 4.7k ---+--- JXADC pin 1 (basys 3)
//                            |
//                           1k
//                            |
//   ESP32 GND ---------------+--- JXADC pin 7  and  JXADC pin 5 (GND)
//
// the DAC can go up to 3.3 V and the basys input has to stay under 1 V. the
// two resistors divide it by 5.7, so even the worst case is 0.58 V. don't
// connect GPIO25 to the basys without them.
//
// the frequency comes off the ESP32's cheap internal oscillator, so 20 kHz can
// really be anywhere from about 18 to 22. host/adc_test.py finds it.

#include "driver/dac_cosine.h"

void setup() {
  Serial.begin(115200);

  dac_cosine_handle_t tone;
  dac_cosine_config_t cfg = {};
  cfg.chan_id = DAC_CHAN_0;              // GPIO25
  cfg.freq_hz = 20000;
  cfg.clk_src = DAC_COSINE_CLK_SRC_DEFAULT;
  cfg.atten   = DAC_COSINE_ATTEN_DB_6;   // half swing, stays off the 0/3.3 V ends
  cfg.phase   = DAC_COSINE_PHASE_0;
  cfg.offset  = 0;

  ESP_ERROR_CHECK(dac_cosine_new_channel(&cfg, &tone));
  ESP_ERROR_CHECK(dac_cosine_start(tone));
  Serial.println("20 kHz on GPIO25");
}

void loop() {
  delay(1000);                           // the DAC runs by itself
}
