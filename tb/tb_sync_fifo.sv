// self checking tb for sync_fifo, against a plain queue. a small 8 deep one
// so it actually fills up and empties a lot. it keeps writing when full and
// reading when empty on purpose - both have to be ignored.
//
// xsim (from the repo root):
//   xvlog -sv rtl/sync_fifo.sv tb/tb_sync_fifo.sv
//   xelab tb_sync_fifo -s fifo_sim
//   xsim fifo_sim -R

`timescale 1ns / 1ps

module tb_sync_fifo;

    localparam int DEPTH = 8;

    logic clk = 0;
    always #5 clk = ~clk;

    logic        rst = 1, wr_en = 0, rd_en = 0, full, empty;
    logic [31:0] din = 0, dout;
    logic [3:0]  count;

    sync_fifo #(.W(32), .DEPTH(DEPTH)) dut (.*);

    logic [31:0] q [$];
    logic [31:0] want;
    logic        do_wr, do_rd;
    int errors = 0, n_read = 0, n_full = 0, n_empty = 0;
    int wr_pct;

    initial begin
        repeat (3) @(posedge clk);
        #1 rst = 0;

        for (int t = 0; t < 6000; t++) begin
            // swap between mostly writing, mostly reading and even
            case ((t / 100) % 3)
                0:       wr_pct = 90;
                1:       wr_pct = 10;
                default: wr_pct = 50;
            endcase
            wr_en = ($urandom_range(0, 99) < wr_pct);
            rd_en = ($urandom_range(0, 99) >= wr_pct);
            din   = $urandom;

            // what a correct fifo does with this on the next edge
            do_wr = wr_en && (q.size() < DEPTH);
            do_rd = rd_en && (q.size() > 0);
            if (wr_en && !do_wr) n_full++;
            if (rd_en && !do_rd) n_empty++;
            if (do_rd) want = q.pop_front();
            if (do_wr) q.push_back(din);

            @(posedge clk); #1;
            if (do_rd) begin
                n_read++;
                if (dout !== want) begin
                    if (errors < 10) $display("FAIL read %0d: got %h, want %h", n_read, dout, want);
                    errors++;
                end
            end
            if (count !== 4'(q.size()) || full !== (q.size() == DEPTH) || empty !== (q.size() == 0)) begin
                if (errors < 10)
                    $display("FAIL flags: count %0d full %b empty %b, want count %0d",
                             count, full, empty, q.size());
                errors++;
            end
        end

        if (n_full == 0 || n_empty == 0) begin
            $display("FAIL never wrote while full or never read while empty");
            errors++;
        end
        if (errors == 0) $display("PASS tb_sync_fifo: %0d reads, %0d writes while full, %0d reads while empty",
                                  n_read, n_full, n_empty);
        else             $display("FAIL tb_sync_fifo: %0d errors", errors);
        $finish;
    end

endmodule
