// 4 stage cic decimator, both channels (i and q) side by side.
//
// R = 2^log2r, log2r = 4, 5 or 6 (R = 16, 32, 64). differential delay 1.
// bit growth is N*log2(R) = 4*6 = 24 bits at R = 64, so everything inside is
// 16 + 24 = 40 bits. the integrators overflow and wrap all the time, that's
// fine: two's complement is modular and the combs undo it, as long as the
// final answer fits in 40 bits, which the growth math guarantees.
// (no hogenauer pruning - every stage is full 40 bits, simpler and the part
// has plenty of room.)
//
// gain is R^4 = 2^(4*log2r), a power of two, so the output is just a round
// half up shift by 16/20/24 bits, which lands back in Q1.15 at unity dc gain.
// the max |output| is the max |input| so no saturation needed.
//
// integrators: registered, run at the input rate on every accepted sample.
// combs: run once per R inputs, one stage per clock (stb shifts the "go"
// through them) so there's never more than one 40 bit subtract between
// flops. output comes out 5 clocks after the R-th input.
//
// change log2r only between CLEAR's - the sample counter isn't reset by it.
//
// handshake: inputs are only blocked on the one sample out of R that makes
// an output, and only when the output register is still full.

`timescale 1ns / 1ps

module cic_decim (
    input  logic               clk,
    input  logic               rst,
    input  logic        [2:0]  log2r,

    input  logic signed [15:0] s_i,
    input  logic signed [15:0] s_q,
    input  logic               s_tvalid,
    output logic               s_tready,

    output logic signed [15:0] m_i,
    output logic signed [15:0] m_q,
    output logic               m_tvalid,
    input  logic               m_tready
);

    localparam int W = 40;

    logic signed [W-1:0] integ   [2][4];
    logic signed [W-1:0] comb    [2][4];
    logic signed [W-1:0] dly     [2][4];
    logic signed [W-1:0] comb_in [2];
    logic signed [15:0]  din     [2];
    logic signed [W-1:0] rnd     [2];
    logic        [5:0]   cnt, last;
    logic        [4:0]   stb;
    logic                take, fire;

    assign din[0]   = s_i;
    assign din[1]   = s_q;
    assign last     = 6'((1 << log2r) - 1);
    assign s_tready = (cnt != last) || (stb == 0 && (!m_tvalid || m_tready));
    assign take     = s_tvalid && s_tready;
    assign fire     = take && (cnt == last);

    // round half up then shift by 4*log2r
    always_comb begin
        for (int c = 0; c < 2; c++) begin
            case (log2r)
                3'd4:    rnd[c] = (comb[c][3] + (40'sd1 <<< 15)) >>> 16;
                3'd5:    rnd[c] = (comb[c][3] + (40'sd1 <<< 19)) >>> 20;
                default: rnd[c] = (comb[c][3] + (40'sd1 <<< 23)) >>> 24;
            endcase
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            cnt      <= '0;
            stb      <= '0;
            m_tvalid <= 1'b0;
            m_i      <= '0;
            m_q      <= '0;
            for (int c = 0; c < 2; c++) begin
                comb_in[c] <= '0;
                for (int k = 0; k < 4; k++) begin
                    integ[c][k] <= '0;
                    comb[c][k]  <= '0;
                    dly[c][k]   <= '0;
                end
            end
        end else begin
            stb <= {stb[3:0], fire};

            for (int c = 0; c < 2; c++) begin
                // integrators, each adds the stage before it's OLD value
                if (take) begin
                    integ[c][0] <= integ[c][0] + 40'(din[c]);
                    for (int k = 1; k < 4; k++)
                        integ[c][k] <= integ[c][k] + integ[c][k-1];
                end
                // every R-th input grab what the last integrator becomes
                if (fire)
                    comb_in[c] <= integ[c][3] + integ[c][2];

                // combs, one per clock
                if (stb[0]) begin
                    comb[c][0] <= comb_in[c] - dly[c][0];
                    dly[c][0]  <= comb_in[c];
                end
                for (int k = 1; k < 4; k++) begin
                    if (stb[k]) begin
                        comb[c][k] <= comb[c][k-1] - dly[c][k];
                        dly[c][k]  <= comb[c][k-1];
                    end
                end
            end

            if (take)
                cnt <= (cnt == last) ? 6'd0 : cnt + 6'd1;

            if (stb[4]) begin
                m_i      <= rnd[0][15:0];
                m_q      <= rnd[1][15:0];
                m_tvalid <= 1'b1;
            end else if (m_tready) begin
                m_tvalid <= 1'b0;
            end
        end
    end

endmodule
