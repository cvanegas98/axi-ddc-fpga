// on chip test signal for the board, so the ddc can be checked without an
// adc or a signal generator: two tones out of one dual port sine table
//
//     x = sinA / 2 + sinB / 4        (peaks at 0.75 full scale, can't overflow)
//
// tone A is meant to sit in the passband and tone B out of band, so a
// capture shows A coming through and B getting knocked down. it's fully
// deterministic from CLEAR (both phases start at 0) so model.tone_source()
// gives exactly the same samples, and stalls don't change anything because
// the phases only step on handshakes.

`timescale 1ns / 1ps

module tone_source (
    input  logic        clk,
    input  logic        rst,
    input  logic        en,          // SRC_EN
    input  logic [31:0] inc_a,
    input  logic [31:0] inc_b,

    output logic [15:0] m_tdata,
    output logic        m_tvalid,
    input  logic        m_tready
);

    logic signed [15:0] lut [0:4095];
    initial $readmemh("sine_lut.mem", lut);

    logic [31:0]        pa, pb;
    logic signed [15:0] sa, sb;
    logic               v1, go;

    assign go = !m_tvalid || m_tready;

    always_ff @(posedge clk) begin
        if (go) begin
            sa <= lut[pa[31:20]];
            sb <= lut[pb[31:20]];
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            pa       <= '0;
            pb       <= '0;
            v1       <= 1'b0;
            m_tvalid <= 1'b0;
            m_tdata  <= '0;
        end else if (go) begin
            if (en) begin
                pa <= pa + inc_a;
                pb <= pb + inc_b;
            end
            v1       <= en;
            m_tvalid <= v1;
            m_tdata  <= (sa >>> 1) + (sb >>> 2);
        end
    end

endmodule
