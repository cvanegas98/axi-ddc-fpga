// self checking tb for async_fifo, against a plain queue, at 5 different
// clock ratios. a small 8 deep one so it fills up and empties a lot. it keeps
// writing when full and reading when empty on purpose.
//
// a simulator can't show real metastability. what this does show is every
// sample coming out once and in order with the clock edges sliding past each
// other, and that the crossing pointers only ever change one bit at a time,
// which is the thing the synchronizers depend on.
//
// xsim (from the repo root):
//   xvlog -sv rtl/async_fifo.sv tb/tb_async_fifo.sv
//   xelab tb_async_fifo -s fifo_sim
//   xsim fifo_sim -R

`timescale 1ns / 1ps

module tb_async_fifo;

    localparam int DEPTH = 8;

    real  w_half = 5.0, r_half = 8.37;
    logic wclk = 0, rclk = 0;
    always #(w_half) wclk = ~wclk;
    always #(r_half) rclk = ~rclk;

    logic        rst = 1, wrst = 1, rrst = 1;
    logic        wr_en = 0, rd_en = 0, full, empty;
    logic [31:0] din = 0, dout;
    logic [3:0]  rcount;

    async_fifo #(.W(32), .DEPTH(DEPTH)) dut (.*);

    always @(posedge wclk) wrst <= rst;
    always @(posedge rclk) rrst <= rst;

    logic [31:0] q [$];
    logic [31:0] want;
    logic        chk = 0;
    int wr_pct = 0;
    int errors = 0, n_read = 0, n_full = 0, n_empty = 0;

    // ---- write side ----
    always @(posedge wclk) begin
        if (!wrst) begin
            if (wr_en && full) n_full++;
            if (wr_en && !full) begin
                if (q.size() >= DEPTH) begin
                    if (errors < 10) $display("FAIL took a write with %0d already in it", q.size());
                    errors++;
                end
                q.push_back(din);
            end
            wr_en <= !rst && ($urandom_range(0, 99) < wr_pct);
            din   <= $urandom;
        end
    end

    // ---- read side, dout is checked the clock after the read ----
    always @(posedge rclk) begin
        if (!rrst) begin
            if (chk) begin
                n_read++;
                if (dout !== want) begin
                    if (errors < 10) $display("FAIL read %0d: got %h, want %h", n_read, dout, want);
                    errors++;
                end
            end
            chk <= 1'b0;
            if (int'(rcount) > q.size()) begin
                if (errors < 10) $display("FAIL rcount %0d, only %0d in it", rcount, q.size());
                errors++;
            end
            if (rd_en && empty) n_empty++;
            if (rd_en && !empty) begin
                if (q.size() == 0) begin
                    if (errors < 10) $display("FAIL not empty, but nothing is in it");
                    errors++;
                end else begin
                    want = q.pop_front();
                    chk <= 1'b1;
                end
            end
            rd_en <= !rst && ($urandom_range(0, 99) >= wr_pct);
        end
    end

    // ---- one bit at a time ----
    a_wgray: assert property (@(posedge wclk) disable iff (wrst)
        $countones(dut.wgray ^ $past(dut.wgray)) <= 1)
        else begin $display("FAIL wgray moved more than 1 bit"); errors++; end
    a_rgray: assert property (@(posedge rclk) disable iff (rrst)
        $countones(dut.rgray ^ $past(dut.rgray)) <= 1)
        else begin $display("FAIL rgray moved more than 1 bit"); errors++; end

    task automatic run(input real wh, input real rh);
        int start;
        rst = 1;
        #200;
        w_half = wh; r_half = rh;
        #200;
        q.delete();
        rst = 0;
        start = n_read;
        for (int t = 0; t < 30; t++) begin
            case (t % 3)                 // mostly writes, mostly reads, even
                0:       wr_pct = 90;
                1:       wr_pct = 10;
                default: wr_pct = 50;
            endcase
            #1000;
        end
        wr_pct = 0;                      // drain it, nothing can be left over
        #1000;
        if (q.size() != 0 || !empty) begin
            $display("FAIL %0d left in the fifo", q.size());
            errors++;
        end
        $display("write clock %0.2f ns, read clock %0.2f ns: %0d samples",
                 2 * wh, 2 * rh, n_read - start);
    endtask

    initial begin
        run(5.0, 8.37);                  // the board: 100 in, 60 out
        run(8.37, 5.0);                  // the other way around
        run(5.0, 5.01);                  // almost the same, edges slide slowly
        run(2.0, 11.3);                  // very different
        run(5.0, 5.0);                   // exactly the same

        if (n_full == 0 || n_empty == 0) begin
            $display("FAIL never wrote while full or never read while empty");
            errors++;
        end
        if (errors == 0) $display("PASS tb_async_fifo: %0d reads, %0d writes while full, %0d reads while empty",
                                  n_read, n_full, n_empty);
        else             $display("FAIL tb_async_fifo: %0d errors", errors);
        $finish;
    end

endmodule
