// rule checker for one valid/ready stream. just watches, drives nothing. put
// one on every link and a block that breaks the handshake gets caught at that
// link, instead of as a wrong sample three blocks later.
//
//   1. once valid is up it stays up until ready takes the sample
//   2. the data can't change while it's waiting
//   3. valid is low during reset, from the 2nd clock of it
//   4. valid and ready are never x, and data isn't x while valid is up
//
// the tb looks at errors at the end.

`timescale 1ns / 1ps

module axis_check #(
    parameter string NAME = "link",
    parameter int    W    = 32
) (
    input logic         clk,
    input logic         rst,
    input logic         valid,
    input logic         ready,
    input logic [W-1:0] data
);

    int errors = 0;

    function automatic void fail(input string what);
        if (errors < 5) $display("FAIL %s: %s at %0t", NAME, what, $time);
        errors++;
    endfunction

    a_valid_holds: assert property (@(posedge clk) disable iff (rst)
        valid && !ready |=> valid) else fail("valid dropped before ready");

    a_data_holds: assert property (@(posedge clk) disable iff (rst)
        valid && !ready |=> $stable(data)) else fail("data changed while waiting");

    a_reset: assert property (@(posedge clk)
        rst ##1 rst |-> !valid) else fail("valid up in reset");

    a_known: assert property (@(posedge clk) disable iff (rst)
        !$isunknown({valid, ready}) && (!valid || !$isunknown(data))) else fail("x on the link");

endmodule
