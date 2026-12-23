// fm receiver. takes the ddc's {q, i} samples and gives back the message.
//
// in fm the message is in how fast the carrier's angle turns. the ddc already
// took the carrier out, so what's left of the angle turning is the message:
//
//   1. angle of each sample, atan2(q, i), with a cordic
//   2. minus the angle of the sample before = how far it turned = frequency
//   3. add up 4 of those, which averages them and drops the rate by 4
//
// the angle is 20 bits, 2^20 = one full turn. it wraps by itself, so going past
// half a turn needs nothing special. the signal's size never gets into the
// answer, only its angle does.
//
//   s_axis: {q, i}, each Q1.15
//   m_axis: two message samples, {second, first}. signed, 65536 = the ddc's
//           output rate, so 1 LSB is 0.46 Hz at 30 ksps
//
// the cordic turns the point towards angle 0 in 16 smaller and smaller steps,
// atan(1), atan(1/2), atan(1/4)... and adds up how far it had to go. each step
// is only shifts and adds, so no DSPs. one step per clock, 18 clocks per
// sample. the ddc makes one every 32 clocks at most.

`timescale 1ns / 1ps

module fm_demod (
    input  logic        clk,
    input  logic        rst,

    input  logic [31:0] s_tdata,
    input  logic        s_tvalid,
    output logic        s_tready,

    output logic [31:0] m_tdata,
    output logic        m_tvalid,
    input  logic        m_tready
);

    // atan(2^-k) as a fraction of a turn * 2^20
    function automatic logic signed [19:0] atan_step(input logic [3:0] k);
        case (k)
            4'd0:  atan_step = 20'sd131072;
            4'd1:  atan_step = 20'sd77376;
            4'd2:  atan_step = 20'sd40884;
            4'd3:  atan_step = 20'sd20753;
            4'd4:  atan_step = 20'sd10417;
            4'd5:  atan_step = 20'sd5213;
            4'd6:  atan_step = 20'sd2607;
            4'd7:  atan_step = 20'sd1304;
            4'd8:  atan_step = 20'sd652;
            4'd9:  atan_step = 20'sd326;
            4'd10: atan_step = 20'sd163;
            4'd11: atan_step = 20'sd81;
            4'd12: atan_step = 20'sd41;
            4'd13: atan_step = 20'sd20;
            4'd14: atan_step = 20'sd10;
            4'd15: atan_step = 20'sd5;
        endcase
    endfunction

    typedef enum logic [1:0] {S_IDLE, S_TURN, S_ADD} state_e;
    state_e st;

    // 16 bits in + 4 extra low bits so the shifts don't lose much, + 2 on top
    // because the cordic makes the point up to 1.65 * sqrt(2) = 2.33x longer
    logic signed [21:0] x, y, in_i, in_q;
    logic signed [19:0] angle, last_angle, turn;
    logic signed [21:0] sum, new_sum;
    logic [15:0]        first;
    logic [3:0]         k;
    logic [2:0]         n;           // which of the 8 samples in an output word

    assign in_i = 22'(signed'(s_tdata[15:0]))  <<< 4;
    assign in_q = 22'(signed'(s_tdata[31:16])) <<< 4;

    assign turn    = angle - last_angle;                   // wraps on purpose
    assign new_sum = (n[1:0] == 2'd0) ? 22'(turn) : sum + 22'(turn);

    assign s_tready = (st == S_IDLE);

    always_ff @(posedge clk) begin
        if (rst) begin
            st         <= S_IDLE;
            x          <= '0;
            y          <= '0;
            angle      <= '0;
            last_angle <= '0;
            sum        <= '0;
            first      <= '0;
            k          <= '0;
            n          <= '0;
            m_tdata    <= '0;
            m_tvalid   <= 1'b0;
        end else begin
            if (m_tready) m_tvalid <= 1'b0;

            case (st)
                // the steps only reach +-99 degrees, so the left half gets
                // turned around by half a turn first
                S_IDLE: if (s_tvalid) begin
                    x     <= in_i[21] ? -in_i : in_i;
                    y     <= in_i[21] ? -in_q : in_q;
                    angle <= in_i[21] ? 20'sh80000 : 20'sd0;
                    k     <= '0;
                    st    <= S_TURN;
                end

                S_TURN: begin
                    if (!y[21]) begin
                        x     <= x + (y >>> k);
                        y     <= y - (x >>> k);
                        angle <= angle + atan_step(k);
                    end else begin
                        x     <= x - (y >>> k);
                        y     <= y + (x >>> k);
                        angle <= angle - atan_step(k);
                    end
                    k <= k + 4'd1;
                    if (k == 4'd15) st <= S_ADD;
                end

                // the 8th one finishes a word, and has to wait if the last
                // word is still sitting there
                S_ADD: if (n != 3'd7 || !m_tvalid || m_tready) begin
                    last_angle <= angle;
                    sum        <= new_sum;
                    n          <= n + 3'd1;
                    st         <= S_IDLE;
                    if (n == 3'd3) first <= new_sum[21:6];
                    if (n == 3'd7) begin
                        m_tdata  <= {new_sum[21:6], first};
                        m_tvalid <= 1'b1;
                    end
                end

                default: st <= S_IDLE;
            endcase
        end
    end

endmodule
