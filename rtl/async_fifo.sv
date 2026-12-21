// fifo between two clocks that have nothing to do with each other. samples go
// in on the ddc's clock and come out on the register side's clock.
//
// each side has to know where the other side's pointer is. a normal binary
// count can change many bits at once (0111 -> 1000), so if the other clock
// looks in the middle of that it can read a number that never existed. gray
// code changes one bit per step, so a bad moment only ever reads the old
// value or the new one, and both of those are safe:
//   - an old read pointer makes the writer think it's fuller than it is
//   - an old write pointer makes the reader think it's emptier than it is
// two flops on each crossing pointer give a flop caught mid change
// (metastable) a full clock to settle.
//
// rcount is on the read side, so it can run a couple of clocks behind. dout
// shows up the clock after rd_en. both sides have to be in reset at the same
// time for a while (cfg_cdc does that for CLEAR).

`timescale 1ns / 1ps

module async_fifo #(
    parameter int W     = 32,
    parameter int DEPTH = 4096,          // power of 2
    localparam int AW   = $clog2(DEPTH)
) (
    // write side
    input  logic          wclk,
    input  logic          wrst,
    input  logic          wr_en,
    input  logic [W-1:0]  din,
    output logic          full,

    // read side
    input  logic          rclk,
    input  logic          rrst,
    input  logic          rd_en,
    output logic [W-1:0]  dout,
    output logic          empty,
    output logic [AW:0]   rcount
);

    logic [W-1:0] mem [0:DEPTH-1];

    // one bit wider than the address, so full and empty look different
    logic [AW:0] wbin, wbin_next, wgray;
    logic [AW:0] rbin, rbin_next, rgray;
    (* ASYNC_REG = "TRUE" *) logic [AW:0] rgray_w1, rgray_w2;   // rgray in wclk
    (* ASYNC_REG = "TRUE" *) logic [AW:0] wgray_r1, wgray_r2;   // wgray in rclk
    logic        do_wr, do_rd;

    // ---- write side ----
    // full = a whole DEPTH ahead, which in gray is the top two bits flipped
    assign full      = (wgray == {~rgray_w2[AW:AW-1], rgray_w2[AW-2:0]});
    assign do_wr     = wr_en && !full;
    assign wbin_next = wbin + (AW+1)'(do_wr);

    always_ff @(posedge wclk)
        if (do_wr) mem[wbin[AW-1:0]] <= din;

    always_ff @(posedge wclk) begin
        if (wrst) begin
            wbin     <= '0;
            wgray    <= '0;
            rgray_w1 <= '0;
            rgray_w2 <= '0;
        end else begin
            wbin     <= wbin_next;
            wgray    <= wbin_next ^ (wbin_next >> 1);
            rgray_w1 <= rgray;
            rgray_w2 <= rgray_w1;
        end
    end

    // ---- read side ----
    logic [AW:0] wbin_r;
    always_comb begin                    // gray back to binary
        wbin_r[AW] = wgray_r2[AW];
        for (int k = AW - 1; k >= 0; k--)
            wbin_r[k] = wbin_r[k+1] ^ wgray_r2[k];
    end

    assign empty     = (rgray == wgray_r2);
    assign rcount    = wbin_r - rbin;
    assign do_rd     = rd_en && !empty;
    assign rbin_next = rbin + (AW+1)'(do_rd);

    always_ff @(posedge rclk)
        if (do_rd) dout <= mem[rbin[AW-1:0]];

    always_ff @(posedge rclk) begin
        if (rrst) begin
            rbin     <= '0;
            rgray    <= '0;
            wgray_r1 <= '0;
            wgray_r2 <= '0;
        end else begin
            rbin     <= rbin_next;
            rgray    <= rbin_next ^ (rbin_next >> 1);
            wgray_r1 <= wgray;
            wgray_r2 <= wgray_r1;
        end
    end

endmodule
