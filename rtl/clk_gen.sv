// makes the 60 MHz register clock out of the board's 100 MHz with an MMCM
// (the fpga's clock synthesizer): 100 * 9 / 15 = 60.
//
// the simulators don't have the MMCM, so sims get a plain clock that is a
// little off 60 MHz on purpose. that makes the two clocks slide past each
// other, so the crossings get tested with the edges lined up every which way.

`timescale 1ns / 1ps

module clk_gen (
    input  logic clk100,
    input  logic rst,
    output logic ctrl_clk,
    output logic locked       // low until ctrl_clk is good, async
);

`ifdef SYNTHESIS
    logic clk60, fb;

    MMCME2_BASE #(
        .CLKIN1_PERIOD    (10.0),
        .CLKFBOUT_MULT_F  (9.0),
        .CLKOUT0_DIVIDE_F (15.0)
    ) u_mmcm (
        .CLKIN1(clk100), .RST(rst), .PWRDWN(1'b0),
        .CLKFBIN(fb), .CLKFBOUT(fb), .CLKFBOUTB(),
        .CLKOUT0(clk60), .CLKOUT0B(), .CLKOUT1(), .CLKOUT1B(),
        .CLKOUT2(), .CLKOUT2B(), .CLKOUT3(), .CLKOUT3B(),
        .CLKOUT4(), .CLKOUT5(), .CLKOUT6(),
        .LOCKED(locked)
    );
    BUFG u_bufg (.I(clk60), .O(ctrl_clk));
`else
    initial ctrl_clk = 1'b0;
    always #8.37 ctrl_clk = ~ctrl_clk;

    initial locked = 1'b0;
    always @(posedge ctrl_clk or posedge rst)
        if (rst) locked <= 1'b0;
        else     locked <= 1'b1;
`endif

endmodule
