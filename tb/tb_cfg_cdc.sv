// self checking tb for cfg_cdc. sends 400 random settings over at 4 different
// clock ratios. each one has to land all at once and not too early, dp_rst has
// to pulse for a CLEAR and only for a CLEAR, and the fifo's read side has to
// be in reset the whole time dp_rst is.
//
// xsim (from the repo root):
//   xvlog -sv rtl/cfg_cdc.sv tb/tb_cfg_cdc.sv
//   xelab tb_cfg_cdc -s cfg_sim
//   xsim cfg_sim -R

`timescale 1ns / 1ps

module tb_cfg_cdc;

    localparam int W = 100;

    real  c_half = 8.37, d_half = 5.0;
    logic ctrl_clk = 0, ddc_clk = 0;
    always #(c_half) ctrl_clk = ~ctrl_clk;
    always #(d_half) ddc_clk  = ~ddc_clk;

    logic         ctrl_rst = 1, ddc_rst = 1;
    logic         send = 0, clear = 0, busy, fifo_rst, dp_rst;
    logic [W-1:0] cfg_in = 0, cfg_out;

    cfg_cdc #(.W(W)) dut (.*);

    int errors = 0, n_clear = 0, want_clear = 0;
    logic         on = 0;
    logic [W-1:0] old_cfg = 0;

    task automatic fail(input string what);
        if (errors < 10) $display("FAIL %s at %0t", what, $time);
        errors++;
    endtask

    always @(posedge dp_rst) if (on) n_clear++;

    // the ddc only ever sees the old settings or the new ones, never a mix
    always @(negedge ddc_clk)
        if (on && cfg_out !== old_cfg && cfg_out !== cfg_in) fail("cfg_out is a mix");

    // it only gets to grab them two flops after req goes up. in a sim every bit
    // lands together no matter what, on the chip they need that time
    realtime t_req = 0;
    always @(posedge dut.req) t_req = $realtime;
    always @(cfg_out)
        if (on && (!dut.req || $realtime - t_req < 4 * d_half - 0.01))
            fail("grabbed the settings too early");

    // looked at all the time, not just on one of the clocks
    always @(dp_rst or fifo_rst)
        if (on && dp_rst && !fifo_rst) fail("fifo read side out of reset during dp_rst");

    task automatic send_one();
        int t;
        old_cfg = cfg_in;
        cfg_in  = {$urandom, $urandom, $urandom, 4'($urandom)};
        clear   = $urandom_range(0, 1);
        if (clear) want_clear++;
        send = 1;
        @(posedge ctrl_clk); #1;
        send = 0;
        t = 0;
        while (busy && t < 200) begin
            @(posedge ctrl_clk); #1;
            t++;
        end
        if (busy)                fail("stuck busy");
        if (cfg_out !== cfg_in)  fail("settings didn't land");
        if (n_clear !== want_clear) begin
            fail("wrong number of dp_rst pulses");
            n_clear = want_clear;
        end
        if (dp_rst || fifo_rst)  fail("still in reset after busy");
        repeat ($urandom_range(0, 3)) @(posedge ctrl_clk);
        #1;
    endtask

    initial begin
        #100;
        @(posedge ddc_clk);  #1 ddc_rst  = 0;
        @(posedge ctrl_clk); #1 ctrl_rst = 0;
        repeat (5) @(posedge ctrl_clk);
        #1 on = 1;
        for (int r = 0; r < 4; r++) begin
            case (r)
                0: begin c_half = 8.37; d_half = 5.0;  end   // the board
                1: begin c_half = 3.0;  d_half = 9.7;  end   // slow ddc clock
                2: begin c_half = 5.01; d_half = 5.0;  end   // almost the same
                3: begin c_half = 23.0; d_half = 2.1;  end   // fast ddc clock
            endcase
            repeat (4) @(posedge ctrl_clk);
            #1;
            repeat (100) send_one();
        end
        if (errors == 0) $display("PASS tb_cfg_cdc: 400 settings crossed, %0d clears", n_clear);
        else             $display("FAIL tb_cfg_cdc: %0d errors", errors);
        $finish;
    end

endmodule
