// nco + complex mixer. takes the real input down to complex baseband:
//
//     i = x * cos(phase)      q = -x * sin(phase)
//
// which is x * e^(-j*phase), so a tone at +f_nco lands at 0 Hz.
//
// nco: 32 bit phase accumulator, top 12 bits address a 4096 entry sine
// table (one BRAM, read on both ports: port a = sin, port b = sin a quarter
// turn later = cos). frequency step is 100 MHz / 2^32 = 0.023 Hz. dropping
// the bottom 20 phase bits is phase truncation, which puts spurs at about
// -6 dB * 12 bits = -72 dBc. analyze.py measures it.
//
// formats: x Q1.15, table Q1.15 (max 32767, never -32768, so -sin always
// fits), product Q2.30, rounded back to Q1.15. |x*cos| < 1 so the round
// can't overflow and there's no saturation.
//
// handshake: 3 stage pipeline with one shared enable. everything moves when
// the output is empty or being taken, everything holds otherwise. the phase
// only steps on an accepted sample, so stalls don't change the answer.

`timescale 1ns / 1ps

module nco_mixer (
    input  logic               clk,
    input  logic               rst,          // active high, also the CLEAR bit
    input  logic        [31:0] phase_inc,

    input  logic signed [15:0] s_tdata,
    input  logic               s_tvalid,
    output logic               s_tready,

    output logic signed [15:0] m_i,
    output logic signed [15:0] m_q,
    output logic               m_tvalid,
    input  logic               m_tready
);

    logic signed [15:0] lut [0:4095];
    initial $readmemh("sine_lut.mem", lut);

    logic        en;
    logic [31:0] phase;
    logic [11:0] addr;
    assign en       = !m_tvalid || m_tready;
    assign s_tready = en;
    assign addr     = phase[31:20];

    // stage 1: table read
    logic signed [15:0] x1, sin1, cos1;
    logic               v1;
    always_ff @(posedge clk) begin
        if (en) begin
            sin1 <= lut[addr];
            cos1 <= lut[addr + 12'd1024];
            x1   <= s_tdata;
        end
    end

    // stage 2: multiply. q is really x * -sin, but negating sin1 in front of the
    // multiplier was the slowest path in the ddc and took a 2nd DSP. so it's
    // x * sin here and the minus happens in stage 3
    logic signed [31:0] pi2, pq2;
    logic               v2;
    always_ff @(posedge clk) begin
        if (en) begin
            pi2 <= x1 * cos1;
            pq2 <= x1 * sin1;
        end
    end

    // stage 3: round half up back to Q1.15
    logic signed [31:0] ri, rq;
    assign ri = pi2 + 32'sd16384;
    assign rq = 32'sd16384 - pq2;

    always_ff @(posedge clk) begin
        if (rst) begin
            phase    <= '0;
            v1       <= 1'b0;
            v2       <= 1'b0;
            m_tvalid <= 1'b0;
            m_i      <= '0;
            m_q      <= '0;
        end else if (en) begin
            if (s_tvalid)
                phase <= phase + phase_inc;
            v1       <= s_tvalid;
            v2       <= v1;
            m_tvalid <= v2;
            m_i      <= ri[30:15];
            m_q      <= rq[30:15];
        end
    end

endmodule
