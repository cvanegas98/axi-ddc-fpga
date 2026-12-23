// self checking tb for ddc_regs, with a small capture fifo hooked up to it
// like on the board. the uart bridge always holds bready and rready high, so
// the board level tb can't tell if a response would wait for a slow master.
// here the master is slow on purpose, and AW and W show up in any order.
//
// xsim (from the repo root):
//   xvlog -sv rtl/ddc_regs.sv rtl/async_fifo.sv tb/tb_ddc_regs.sv
//   xelab tb_ddc_regs -s regs_sim
//   xsim regs_sim -R

`timescale 1ns / 1ps

module tb_ddc_regs;

    logic clk = 0;
    always #5 clk = ~clk;

    logic        rst = 1;
    logic [4:0]  s_axi_awaddr = 0, s_axi_araddr = 0;
    logic [2:0]  s_axi_awprot = 0, s_axi_arprot = 0;
    logic        s_axi_awvalid = 0, s_axi_awready;
    logic [31:0] s_axi_wdata = 0, s_axi_rdata;
    logic [3:0]  s_axi_wstrb = 4'hf;
    logic        s_axi_wvalid = 0, s_axi_wready;
    logic [1:0]  s_axi_bresp, s_axi_rresp;
    logic        s_axi_bvalid, s_axi_bready = 0;
    logic        s_axi_arvalid = 0, s_axi_arready;
    logic        s_axi_rvalid, s_axi_rready = 0;

    logic        cfg_send, cfg_busy, clear, src_en, src_adc, fm, cap_empty, cap_rd;
    logic [31:0] nco_inc, src_inc_a, src_inc_b, cap_dout;
    logic [2:0]  log2r;
    logic [12:0] cap_count;

    ddc_regs dut (.*);

    logic        fifo_wr = 0, fifo_full;
    logic [31:0] fifo_din = 0;
    logic [3:0]  fifo_count;
    async_fifo #(.W(32), .DEPTH(8)) u_fifo (      // same clock on both sides here
        .wclk(clk), .wrst(rst), .wr_en(fifo_wr), .din(fifo_din), .full(fifo_full),
        .rclk(clk), .rrst(rst), .rd_en(cap_rd), .dout(cap_dout),
        .empty(cap_empty), .rcount(fifo_count)
    );
    assign cap_count = 13'(fifo_count);

    int errors = 0, n_send = 0;

    // stands in for cfg_cdc: busy for 20 clocks after every send, and none of
    // the settings are allowed to move during that
    int busy_cnt = 0;
    assign cfg_busy = cfg_send || (busy_cnt != 0);
    always @(posedge clk) begin
        if (cfg_send) begin
            n_send++;
            busy_cnt <= 20;
        end else if (busy_cnt != 0) begin
            busy_cnt <= busy_cnt - 1;
        end
    end

    a_cfg_still: assert property (@(posedge clk) disable iff (rst)
        cfg_busy |=> $stable({clear, src_en, src_adc, fm, log2r, nco_inc, src_inc_a, src_inc_b}))
        else begin $display("FAIL settings moved while they were crossing"); errors++; end

    // ---- axi rules: a response waits, unchanged, until it's taken ----
    a_b_held: assert property (@(posedge clk) disable iff (rst)
        (s_axi_bvalid && !s_axi_bready) |=> (s_axi_bvalid && $stable(s_axi_bresp)))
        else begin $display("FAIL BVALID dropped before BREADY"); errors++; end

    a_r_held: assert property (@(posedge clk) disable iff (rst)
        (s_axi_rvalid && !s_axi_rready) |=>
        (s_axi_rvalid && $stable(s_axi_rdata) && $stable(s_axi_rresp)))
        else begin $display("FAIL R moved before RREADY"); errors++; end

    // nothing answers during reset, not even in the clock it starts in
    always @(posedge clk or posedge rst) begin
        #1;
        if (rst && (s_axi_bvalid || s_axi_rvalid || s_axi_awready || s_axi_wready ||
                    s_axi_arready || cap_rd)) begin
            $display("FAIL the bus was alive during reset");
            errors++;
        end
    end

    // ---- bus tasks. signals change 1ns after the edge, ready/valid get
    // ---- looked at on the negedge when everything has settled
    task automatic timeout(input string what);
        $display("FAIL timeout: %s", what);
        $display("FAIL tb_ddc_regs");
        $finish;
    endtask

    task automatic axi_write(input logic [4:0] a, input logic [31:0] d);
        int  aw_dly, w_dly, t;
        logic aw_ok, w_ok, aw_done, w_done;
        aw_dly = $urandom_range(0, 3);
        w_dly  = $urandom_range(0, 3);
        aw_done = 0; w_done = 0; t = 0;
        while (!(aw_done && w_done)) begin
            if (t == aw_dly) begin s_axi_awaddr = a; s_axi_awprot = 3'($urandom); s_axi_awvalid = 1; end
            if (t == w_dly)  begin s_axi_wdata  = d; s_axi_wvalid  = 1; end
            @(negedge clk);
            aw_ok = s_axi_awvalid && s_axi_awready;
            w_ok  = s_axi_wvalid  && s_axi_wready;
            @(posedge clk); #1;
            if (aw_ok) begin s_axi_awvalid = 0; aw_done = 1; end
            if (w_ok)  begin s_axi_wvalid  = 0; w_done  = 1; end
            t++;
            if (t > 50) timeout("write not accepted");
        end
        repeat ($urandom_range(0, 4)) @(posedge clk);
        #1 s_axi_bready = 1;
        @(negedge clk);
        t = 0;
        while (!s_axi_bvalid) begin
            @(negedge clk);
            t++;
            if (t > 50) timeout("no write response");
        end
        @(posedge clk); #1;
        s_axi_bready = 0;
    endtask

    task automatic axi_read(input logic [4:0] a, output logic [31:0] d);
        int t;
        s_axi_araddr = a; s_axi_arprot = 3'($urandom); s_axi_arvalid = 1;
        @(negedge clk);
        t = 0;
        while (!s_axi_arready) begin
            @(negedge clk);
            t++;
            if (t > 50) timeout("read not accepted");
        end
        @(posedge clk); #1;
        s_axi_arvalid = 0;
        repeat ($urandom_range(0, 4)) @(posedge clk);
        #1 s_axi_rready = 1;
        @(negedge clk);
        t = 0;
        while (!s_axi_rvalid) begin
            @(negedge clk);
            t++;
            if (t > 50) timeout("no read data");
        end
        d = s_axi_rdata;
        @(posedge clk); #1;
        s_axi_rready = 0;
    endtask

    task automatic check(input string what, input logic [31:0] got, want);
        if (got !== want) begin
            $display("FAIL %s: got %h, want %h", what, got, want);
            errors++;
        end
    endtask

    task automatic check_reg(input string what, input logic [4:0] a, input logic [31:0] want);
        logic [31:0] d;
        axi_read(a, d);
        check(what, d, want);
    endtask

    task automatic push(input logic [31:0] d);
        fifo_din = d; fifo_wr = 1;
        @(posedge clk); #1;
        fifo_wr = 0;
        repeat (4) @(posedge clk);       // time to get through the synchronizer
        #1;
    endtask

    logic [31:0] v, a, b;

    initial begin
        repeat (3) @(posedge clk);
        #1 rst = 0;

        // reset values
        check_reg("ID",             5'h00, 32'hDDC0_0400);
        check_reg("CTRL reset",     5'h04, 0);
        check_reg("NCO_INC reset",  5'h08, 0);
        check_reg("LOG2R reset",    5'h0C, 5);
        check_reg("CAP_COUNT reset",5'h18, 0);

        // read/write registers, on the bus and on the wires to the ddc
        repeat (50) begin
            v = $urandom; a = $urandom; b = $urandom;
            axi_write(5'h08, v);
            axi_write(5'h10, a);
            axi_write(5'h14, b);
            check_reg("NCO_INC",   5'h08, v);
            check_reg("SRC_INC_A", 5'h10, a);
            check_reg("SRC_INC_B", 5'h14, b);
            check("nco_inc wire",   nco_inc,   v);
            check("src_inc_a wire", src_inc_a, a);
            check("src_inc_b wire", src_inc_b, b);
        end

        // LOG2R only takes 4, 5, 6. 32'h14 has a legal looking low 3 bits
        for (int k = 4; k <= 6; k++) begin
            axi_write(5'h0C, k);
            check_reg("LOG2R", 5'h0C, k);
        end
        axi_write(5'h0C, 3);      check_reg("LOG2R after 3",  5'h0C, 6);
        axi_write(5'h0C, 7);      check_reg("LOG2R after 7",  5'h0C, 6);
        axi_write(5'h0C, 32'h14); check_reg("LOG2R after 14h", 5'h0C, 6);

        // a CTRL write sends once. CLEAR reads back 0, SRC_EN stays
        check("no sends yet", n_send, 0);
        axi_write(5'h04, 32'h3);
        axi_write(5'h08, 32'h55);            // has to wait for busy
        check_reg("CTRL", 5'h04, 32'h2);
        check("one send", n_send, 1);
        check("clear wire", 32'(clear), 1);
        check("src_en wire", 32'(src_en), 1);
        check("src_adc wire", 32'(src_adc), 0);
        axi_write(5'h04, 32'h4);
        check_reg("CTRL, adc", 5'h04, 32'h4);
        check("src_adc wire on", 32'(src_adc), 1);
        check("fm wire", 32'(fm), 0);
        axi_write(5'h04, 32'h8);
        check_reg("CTRL, fm", 5'h04, 32'h8);
        check("fm wire on", 32'(fm), 1);
        axi_write(5'h04, 32'h0);
        repeat (3) @(posedge clk);
        check("clear off", 32'(clear), 0);
        check("src_en off", 32'(src_en), 0);
        check("four sends", n_send, 4);

        // writes to read only registers go nowhere
        axi_write(5'h00, 32'hffff_ffff); check_reg("ID after write", 5'h00, 32'hDDC0_0400);
        axi_write(5'h18, 32'hffff_ffff); check_reg("CAP_COUNT after write", 5'h18, 0);

        // CAP_DATA pops exactly one per read, and reads 0 once it's empty
        for (int k = 0; k < 5; k++) push(32'hA000_0000 + k);
        check_reg("CAP_COUNT 5", 5'h18, 5);
        for (int k = 0; k < 5; k++) begin
            check_reg("CAP_DATA", 5'h1C, 32'hA000_0000 + k);
            check_reg("CAP_COUNT going down", 5'h18, 4 - k);
        end
        check_reg("CAP_DATA empty", 5'h1C, 0);
        check_reg("CAP_DATA empty again", 5'h1C, 0);
        push(32'h1234_5678);
        check_reg("CAP_DATA after empty", 5'h1C, 32'h1234_5678);

        // reset with a write and a read answer still waiting, and the master
        // already asking for more. both answers are gone afterwards
        axi_write(5'h08, 32'h1111);
        s_axi_awaddr = 5'h08; s_axi_awvalid = 1;
        s_axi_wdata  = 32'h2222; s_axi_wvalid = 1;
        s_axi_araddr = 5'h1C; s_axi_arvalid = 1;
        repeat (4) @(posedge clk);
        #1;
        check("answers waiting", {30'd0, s_axi_bvalid, s_axi_rvalid}, 3);
        #2 rst = 1;
        repeat (3) @(posedge clk);
        #1;
        s_axi_awvalid = 0; s_axi_wvalid = 0; s_axi_arvalid = 0;
        @(posedge clk); #1;
        rst = 0;
        #1 check("answers after reset", {30'd0, s_axi_bvalid, s_axi_rvalid}, 0);
        check_reg("NCO_INC after reset", 5'h08, 0);
        axi_write(5'h08, 32'h3333);
        check_reg("NCO_INC written after reset", 5'h08, 32'h3333);

        if (errors == 0) $display("PASS tb_ddc_regs");
        else             $display("FAIL tb_ddc_regs: %0d errors", errors);
        $finish;
    end

endmodule
