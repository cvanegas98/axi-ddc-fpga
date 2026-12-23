// stand in for the XADC block, sims only (the real one is part of the fpga,
// the simulator only knows this one). it's called XADC so rtl/xadc_source.sv is the
// exact same file in sims and on the board.
//
// a tb sets the input voltage with ain. it does one conversion every
// 26 * divider clocks and answers register reads like the real one, but only
// in the one mode xadc_source uses. any other setup gives no samples, so the
// tbs fail.

`timescale 1ns / 1ps

module XADC #(
    parameter logic [15:0] INIT_40 = 0,
    parameter logic [15:0] INIT_41 = 0,
    parameter logic [15:0] INIT_42 = 0
) (
    input  logic        DCLK, RESET, DEN, DWE, CONVST, CONVSTCLK, VP, VN,
    input  logic [6:0]  DADDR,
    input  logic [15:0] DI,
    input  logic [15:0] VAUXP, VAUXN,
    output logic [15:0] DO,
    output logic        DRDY, EOC
);

    localparam int  CLKS = 26 * int'(INIT_42[15:8]);
    localparam logic OK  = (INIT_40 == 16'h0016) && (INIT_41[15:12] == 4'b0011)
                           && (INIT_42[15:8] >= 4);     // 26 MHz adc clock max

    real         ain = 0.5;          // volts
    logic [11:0] code;
    int          cnt = 0, rd = 0;

    function automatic logic [11:0] convert(input real v);
        if (v <= 0.0)              return 12'd0;
        if (v >= 4095.0 / 4096.0)  return 12'd4095;
        return 12'($rtoi(v * 4096.0));
    endfunction

    always @(posedge DCLK) begin
        EOC  <= 1'b0;
        DRDY <= 1'b0;
        DO   <= 16'hDEAD;                               // only good with DRDY
        if (RESET) begin
            cnt <= 0;
            rd  <= 0;
        end else begin
            cnt <= (cnt == CLKS - 1) ? 0 : cnt + 1;
            if (cnt == CLKS - 1 && OK) begin
                code <= convert(ain);
                EOC  <= 1'b1;
            end
            if (DEN && DADDR == 7'h16 && !DWE) rd <= 4;
            else if (rd != 0)                  rd <= rd - 1;
            if (rd == 1) begin
                DRDY <= 1'b1;
                DO   <= {code, 4'($urandom)};           // low 4 bits are junk
            end
        end
    end

endmodule
