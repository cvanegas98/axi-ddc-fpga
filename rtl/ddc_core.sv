// the ddc itself: nco/mixer -> cic (decimate by R) -> comp fir (by 2).
//
//   s_axis: real samples, Q1.15 in tdata[15:0]
//   m_axis: complex baseband, tdata = {q, i}, each Q1.15
//
// valid/ready the whole way, so the chain can be stalled from either end
// and still give exactly the same samples. total decimation is 2R.
// clear resets every stage (nco phase back to 0, cic and fir state to 0) -
// that's what makes a run repeatable against the model.

`timescale 1ns / 1ps

module ddc_core (
    input  logic        clk,
    input  logic        rst,          // active high, includes CLEAR
    input  logic [31:0] nco_inc,
    input  logic [2:0]  log2r,        // 4, 5 or 6

    input  logic [15:0] s_axis_tdata,
    input  logic        s_axis_tvalid,
    output logic        s_axis_tready,

    output logic [31:0] m_axis_tdata,
    output logic        m_axis_tvalid,
    input  logic        m_axis_tready
);

    logic signed [15:0] mix_i, mix_q, cic_i, cic_q, fir_i, fir_q;
    logic mix_v, mix_r, cic_v, cic_r;

    nco_mixer u_mix (
        .clk, .rst,
        .phase_inc (nco_inc),
        .s_tdata   (s_axis_tdata),
        .s_tvalid  (s_axis_tvalid),
        .s_tready  (s_axis_tready),
        .m_i       (mix_i),
        .m_q       (mix_q),
        .m_tvalid  (mix_v),
        .m_tready  (mix_r)
    );

    cic_decim u_cic (
        .clk, .rst,
        .log2r     (log2r),
        .s_i       (mix_i),
        .s_q       (mix_q),
        .s_tvalid  (mix_v),
        .s_tready  (mix_r),
        .m_i       (cic_i),
        .m_q       (cic_q),
        .m_tvalid  (cic_v),
        .m_tready  (cic_r)
    );

    comp_fir u_fir (
        .clk, .rst,
        .s_i       (cic_i),
        .s_q       (cic_q),
        .s_tvalid  (cic_v),
        .s_tready  (cic_r),
        .m_i       (fir_i),
        .m_q       (fir_q),
        .m_tvalid  (m_axis_tvalid),
        .m_tready  (m_axis_tready)
    );

    assign m_axis_tdata = {fir_q, fir_i};

endmodule
