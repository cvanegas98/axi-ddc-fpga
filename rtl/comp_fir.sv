// cic compensation fir, 32 taps, decimate by 2, i and q.
//
// the cic's response droops in the passband (sinc^4), this fir boosts it
// back up (inverse sinc) and also does the real anti-alias filtering before
// the final drop by 2. design is in model/make_tables.py: passband
// 0-0.1*fs_cic flat to +-0.01 dB after the cic, stopband 0.25-0.5 down 87 dB.
//
// it's one multiplier per channel, reused 16 times per output:
//
//   y = sum_{k=0..15} (x[n-k] + x[n-31+k]) * h[k]
//
// the coefficients are symmetric (h[k] = h[31-k]) so the two samples that
// share a coefficient get added first ("folding"), 16 multiplies instead of
// 32. it only has to produce one output per 2 inputs, and the cic only gives
// it an input every R >= 16 clocks, so 16 clocks per output is plenty of time
// and doing it serially saves 15 DSPs per channel.
//
// formats: x Q1.15, pre-add Q2.15 (17b), h Q1.17 (18b), product 35b, acc 40b.
// output = round(acc >> 17) then saturate to 16 bits. it CAN saturate: the
// sum of |h| is ~1.59, so a nasty full scale input pattern makes > 1.0.
//
// samples sit in a 32 entry circular buffer per channel (distributed ram).
// after reset/CLEAR the buffer gets zeroed one entry per clock (32 clocks)
// so the first outputs match the model, which starts from zeros.
//
// pipeline per tap: read+pre-add -> multiply -> accumulate. vivado packs
// that into the DSP48's pre-adder, multiplier and P register.

`timescale 1ns / 1ps

module comp_fir (
    input  logic               clk,
    input  logic               rst,

    input  logic signed [15:0] s_i,
    input  logic signed [15:0] s_q,
    input  logic               s_tvalid,
    output logic               s_tready,

    output logic signed [15:0] m_i,
    output logic signed [15:0] m_q,
    output logic               m_tvalid,
    input  logic               m_tready
);

    logic signed [17:0] coef [0:15];
    initial $readmemh("fir_coefs.mem", coef);

    logic signed [15:0] buf_i [0:31];
    logic signed [15:0] buf_q [0:31];

    typedef enum logic [1:0] {S_ZERO, S_IDLE, S_RUN, S_WAIT} state_e;
    state_e st;

    logic [4:0] wp, head, k;
    logic       ph;            // 0 = waiting for 1st of the pair, 1 = 2nd
    logic [4:0] ra, rb;

    // the pair that shares h[k]: x[n-k] and x[n-31+k]
    assign ra = head - k;
    assign rb = head + 5'd1 + k;

    // only block the 2nd sample of a pair if the last output hasn't gone yet
    assign s_tready = (st == S_IDLE) && (!ph || !m_tvalid || m_tready);

    logic signed [16:0] pre_i, pre_q;
    logic signed [17:0] c1;
    logic signed [34:0] prod_i, prod_q;
    logic signed [39:0] acc_i, acc_q;
    logic v1, first1, last1, v2, first2, last2, done3;

    // round half up, drop 17 bits, saturate to 16
    function automatic logic signed [15:0] rnd_sat(input logic signed [39:0] a);
        logic signed [39:0] r;
        r = (a + 40'sd65536) >>> 17;
        if (r > 40'sd32767)       rnd_sat = 16'sh7fff;
        else if (r < -40'sd32768) rnd_sat = 16'sh8000;
        else                      rnd_sat = r[15:0];
    endfunction

    // buffer writes (no reset on the array so it can be lut ram)
    always_ff @(posedge clk) begin
        if (st == S_ZERO) begin
            buf_i[wp] <= '0;
            buf_q[wp] <= '0;
        end else if (s_tvalid && s_tready) begin
            buf_i[wp] <= s_i;
            buf_q[wp] <= s_q;
        end
    end

    // datapath regs, no reset needed, the control bits below guard them
    always_ff @(posedge clk) begin
        pre_i  <= buf_i[ra] + buf_i[rb];
        pre_q  <= buf_q[ra] + buf_q[rb];
        c1     <= coef[k[3:0]];
        prod_i <= pre_i * c1;
        prod_q <= pre_q * c1;
        if (v2) begin
            acc_i <= first2 ? 40'(prod_i) : acc_i + 40'(prod_i);
            acc_q <= first2 ? 40'(prod_q) : acc_q + 40'(prod_q);
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            st       <= S_ZERO;
            wp       <= '0;
            head     <= '0;
            k        <= '0;
            ph       <= 1'b0;
            v1       <= 1'b0;
            v2       <= 1'b0;
            first1   <= 1'b0;
            first2   <= 1'b0;
            last1    <= 1'b0;
            last2    <= 1'b0;
            done3    <= 1'b0;
            m_tvalid <= 1'b0;
            m_i      <= '0;
            m_q      <= '0;
        end else begin
            v1     <= (st == S_RUN);
            first1 <= (st == S_RUN) && (k == 5'd0);
            last1  <= (st == S_RUN) && (k == 5'd15);
            v2     <= v1;
            first2 <= first1;
            last2  <= last1;
            done3  <= v2 && last2;

            case (st)
                S_ZERO: begin
                    wp <= wp + 5'd1;
                    if (wp == 5'd31)
                        st <= S_IDLE;
                end
                S_IDLE: begin
                    if (s_tvalid && s_tready) begin
                        head <= wp;
                        wp   <= wp + 5'd1;
                        ph   <= ~ph;
                        if (ph) begin
                            k  <= '0;
                            st <= S_RUN;
                        end
                    end
                end
                S_RUN: begin
                    k <= k + 5'd1;
                    if (k == 5'd15)
                        st <= S_WAIT;
                end
                S_WAIT: ;   // done3 below moves us on
            endcase

            if (done3) begin
                m_i      <= rnd_sat(acc_i);
                m_q      <= rnd_sat(acc_q);
                m_tvalid <= 1'b1;
                st       <= S_IDLE;
            end else if (m_tready) begin
                m_tvalid <= 1'b0;
            end
        end
    end

endmodule
