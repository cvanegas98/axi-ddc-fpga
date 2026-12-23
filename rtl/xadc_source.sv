// real analog input, through the ADC that's built into the fpga (the XADC).
//
// it runs flat out on one channel, VAUX6, which is pins 1 (+) and 7 (-) of the
// JXADC header. 0 to 1 V in, 12 bits out:
//
//     100 MHz / 4 = 25 MHz adc clock, 26 of those per conversion
//     = one sample every 104 clocks = 961.538 ksps
//
// the XADC says EOC when a conversion is done, and the result sits in one of
// its registers until it's read. so EOC starts a read and DRDY says here it is.
//
// 0-1 V turns into a signed sample by flipping the top bit, so 0.5 V is 0. the
// 12 bits go at the top of the 16 the ddc takes.
//
// an adc can't be stalled. if the ddc isn't ready when the next sample shows
// up, the new one is dropped. while it's running the ddc is always ready (it
// only needs a few clocks and there are 104), so this only happens after the
// capture fifo fills up. that's why host/adc_test.py reads 4096 and stops.

`timescale 1ns / 1ps

module xadc_source (
    input  logic        clk,
    input  logic        rst,         // goes with CLEAR
    input  logic        adc_rst,     // power up only, the adc never stops
    input  logic        en,
    input  logic        vauxp6,
    input  logic        vauxn6,

    output logic [15:0] m_tdata,
    output logic        m_tvalid,
    input  logic        m_tready
);

    logic        eoc, drdy;
    logic [15:0] dout;

    XADC #(
        .INIT_40(16'h0016),          // channel 0x16 = VAUX6, unipolar, no averaging
        .INIT_41(16'h3F0F),          // one channel over and over, alarms off
        .INIT_42(16'h0400)           // adc clock = clk / 4
    ) u_xadc (
        .DCLK(clk), .RESET(adc_rst),
        .DEN(eoc), .DADDR(7'h16), .DWE(1'b0), .DI(16'h0),
        .DO(dout), .DRDY(drdy), .EOC(eoc),
        .CONVST(1'b0), .CONVSTCLK(1'b0),
        .VAUXP({9'b0, vauxp6, 6'b0}), .VAUXN({9'b0, vauxn6, 6'b0}),
        .VP(1'b0), .VN(1'b0)
    );

    always_ff @(posedge clk) begin
        if (rst) begin
            m_tvalid <= 1'b0;
            m_tdata  <= '0;
        end else if (!m_tvalid || m_tready) begin
            m_tvalid <= drdy && en;
            if (drdy) m_tdata <= {~dout[15], dout[14:4], 4'b0};
        end
    end

endmodule
