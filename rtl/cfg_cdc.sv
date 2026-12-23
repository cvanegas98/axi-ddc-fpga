// carries the settings (and CLEAR) from the register clock to the ddc clock.
//
// the settings are 102 bits wide, too many to send through synchronizers -
// each bit could land on a different clock and the ddc would run on half of
// an old setting. so only one wire crosses, req, and the settings just sit
// still on the other side while it does:
//
//   1. send: req goes up, busy blocks any new register writes
//   2. ddc side sees req (two flops later) and grabs all the settings at once.
//      if it's a CLEAR it goes into reset a clock later
//   3. ddc side answers with ack, register side sees it and drops req
//   4. ddc side sees req drop, comes out of reset, drops ack
//   5. register side sees ack drop, busy goes away
//
// fifo_rst holds the capture fifo's read side in reset for a CLEAR. it starts
// before dp_rst and ends after it, so by the time the reader looks at the write
// pointer again it's already back at 0.

`timescale 1ns / 1ps

module cfg_cdc #(
    parameter int W = 102
) (
    // register side
    input  logic         ctrl_clk,
    input  logic         ctrl_rst,
    input  logic         send,         // one clock pulse
    input  logic         clear,        // has to hold still while busy
    input  logic [W-1:0] cfg_in,       // same
    output logic         busy,
    output logic         fifo_rst,

    // ddc side
    input  logic         ddc_clk,
    input  logic         ddc_rst,
    output logic [W-1:0] cfg_out,
    output logic         dp_rst
);

    logic req, ack, clear_d;
    (* ASYNC_REG = "TRUE" *) logic [1:0] req_sync, ack_sync;

    // ---- register side ----
    assign busy     = send || req || ack_sync[1];
    assign fifo_rst = ctrl_rst || (busy && clear);

    always_ff @(posedge ctrl_clk) begin
        if (ctrl_rst) begin
            req      <= 1'b0;
            ack_sync <= '0;
        end else begin
            ack_sync <= {ack_sync[0], ack};
            if (send)             req <= 1'b1;
            else if (ack_sync[1]) req <= 1'b0;
        end
    end

    // ---- ddc side ----
    always_ff @(posedge ddc_clk) begin
        if (ddc_rst) begin
            req_sync <= '0;
            ack      <= 1'b0;
            cfg_out  <= '0;
            clear_d  <= 1'b0;
            dp_rst   <= 1'b1;
        end else begin
            req_sync <= {req_sync[0], req};
            ack      <= req_sync[1];
            if (req_sync[1] && !ack) begin
                cfg_out <= cfg_in;
                clear_d <= clear;
            end
            dp_rst   <= req_sync[1] && ack && clear_d;
        end
    end

endmodule
