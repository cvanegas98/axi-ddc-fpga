// board level tb: the whole basys 3 design pin to pin, serial in to serial
// out, exactly how host/board_test.py talks to the real board. the uart runs
// at 16 clocks per bit here instead of 521 so the sim doesn't take all day.
//
// the serial side is bit banged straight from the 8N1 definition in this
// file, not built out of the design's own uart_rx/uart_tx, so a shared
// mistake can't cancel out.
//
//   1. ID reads back 0xDDC00400
//   2. config writes read back, LOG2R ignores an illegal value (7)
//   3. CLEAR + SRC_EN, wait for the capture fifo to fill and stall the whole
//      chain, then read 64 samples. the fifo is only 16 deep here, so 48 of
//      them were made after a stall, and they still have to match the model
//   4. CLEAR again, the first 8 come out the same again (repeatable)
//   5. 40 more CLEARs with the fifo full, clocks at a random phase each time
//   6. CLEAR with SRC_EN off leaves the fifo empty
//   7. switch to the analog input (tb/fake_xadc.sv), 0.75 V and 0.25 V come
//      out as +half and -half scale, then back to the tone, still bit exact
//   8. fm receiver on, 40 words from it match the model, most of them after
//      the fifo filled up. then off again
//
// xsim (from the repo root, vector + .mem files must be in the run dir):
//   xvlog -sv rtl/*.sv rtl/uart/*.sv tb/axis_check.sv tb/fake_xadc.sv tb/tb_ddc_uart_top.sv
//   xelab tb_ddc_uart_top -s top_sim
//   xsim top_sim -R
//
// +wave saves the start of test 3 in wave.vcd and stops there, that's what
// scripts/plot_wave.py draws

`timescale 1ns / 1ps

module tb_ddc_uart_top;

    localparam int CPB = 16;
    localparam real BIT = CPB * 16.74;   // ns, the uart is on clk_gen's sim clock
    localparam int CAP = 16;       // capture fifo depth, 4096 on the board

    logic clk = 0;
    always #5 clk = ~clk;

    logic        btnC = 1, RsRx = 1, RsTx, vauxp6 = 0, vauxn6 = 0;
    logic [15:0] led;

    ddc_uart_top #(.CLKS_PER_BIT(CPB), .CAP_DEPTH(CAP)) dut (.*);

    int errors = 0;

    // handshake rules on the streams around the ddc, CLEARs included
    axis_check #(.NAME("tone source to ddc"), .W(16)) chk_src (.clk, .rst(dut.dp_rst),
        .valid(dut.src_valid), .ready(dut.src_ready), .data(dut.src_data));
    axis_check #(.NAME("ddc out"), .W(32)) chk_out (.clk, .rst(dut.dp_rst),
        .valid(dut.ddc_valid), .ready(dut.ddc_ready), .data(dut.ddc_data));
    axis_check #(.NAME("into the fifo"), .W(32)) chk_cap (.clk, .rst(dut.dp_rst),
        .valid(dut.cap_wr), .ready(!dut.cap_full), .data(dut.cap_din));

    // ---- 8N1 bit banging ----
    task automatic send_byte(input logic [7:0] b);
        RsRx = 0;                              // start
        #(BIT);
        for (int k = 0; k < 8; k++) begin      // lsb first
            RsRx = b[k];
            #(BIT);
        end
        RsRx = 1;                              // stop
        #(BIT);
    endtask

    task automatic recv_byte(output logic [7:0] b);
        int t = 0;
        while (RsTx !== 1'b0) begin           // wait for the start bit
            @(posedge clk);
            t++;
            if (t > 200000) begin
                $display("FAIL timeout waiting for a byte");
                errors++;
                b = 'x;
                return;
            end
        end
        #(BIT / 2);      // middle of the start bit
        for (int k = 0; k < 8; k++) begin
            #(BIT);
            b[k] = RsTx;
        end
        #(BIT);
        if (RsTx !== 1'b1) begin
            $display("FAIL bad stop bit");
            errors++;
        end
    endtask

    task automatic reg_write(input logic [7:0] a, input logic [31:0] d);
        logic [7:0] ack;
        send_byte("W");
        send_byte(a);
        for (int k = 3; k >= 0; k--) send_byte(d[8*k +: 8]);
        recv_byte(ack);
        if (ack !== "k") begin
            $display("FAIL write to %h: ack was %h", a, ack);
            errors++;
        end
    endtask

    task automatic reg_read(input logic [7:0] a, output logic [31:0] d);
        send_byte("R");
        send_byte(a);
        for (int k = 3; k >= 0; k--) recv_byte(d[8*k +: 8]);
    endtask

    task automatic check(input string what, input logic [31:0] got, want);
        if (got !== want) begin
            $display("FAIL %s: got %h, want %h", what, got, want);
            errors++;
        end
    endtask

    // nco at 0 so a steady voltage comes out as a steady i. 3 fifos full, the
    // filters have settled by the last one
    task automatic adc_level(input real volts, input int want_i);
        logic [31:0] w;
        int          i, q;
        dut.u_adc.u_xadc.ain = volts;
        reg_write(8'h04, 32'h7);             // CLEAR + SRC_EN + SRC_ADC
        for (int k = 0; k < 3; k++) begin
            w = 0;
            while (w < CAP) reg_read(8'h18, w);
            for (int s = 0; s < CAP; s++) begin
                reg_read(8'h1C, w);
                i = $signed(w[15:0]);
                q = $signed(w[31:16]);
                if (k == 2 && (i - want_i > 8 || want_i - i > 8 || q > 8 || q < -8)) begin
                    $display("FAIL adc at %0.2f V: got i %0d q %0d, want %0d and 0", volts, i, q, want_i);
                    errors++;
                end
            end
        end
    endtask

    // ---- the test ----
    logic [31:0] cfg_nco, cfg_log2r, cfg_a, cfg_b, d;
    logic [31:0] want [64];
    logic [31:0] fm_nco, fm_log2r, fm_a, fm_b;
    logic [31:0] fm_want [64];

    initial begin
        int fd;
        fd = $fopen("ddc_uart_top.txt", "r");
        if (fd == 0) $fatal(1, "can't open ddc_uart_top.txt");
        void'($fscanf(fd, "%h %h %h %h\n", cfg_nco, cfg_log2r, cfg_a, cfg_b));
        for (int k = 0; k < 64; k++) void'($fscanf(fd, "%h\n", want[k]));
        $fclose(fd);
        fd = $fopen("fm_uart_top.txt", "r");
        if (fd == 0) $fatal(1, "can't open fm_uart_top.txt");
        void'($fscanf(fd, "%h %h %h %h\n", fm_nco, fm_log2r, fm_a, fm_b));
        for (int k = 0; k < 64; k++) void'($fscanf(fd, "%h\n", fm_want[k]));
        $fclose(fd);

        #200 btnC = 0;
        #200;

        // 1
        reg_read(8'h00, d);
        check("ID", d, 32'hDDC0_0400);
        reg_read(8'h0C, d);
        check("LOG2R reset value", d, 5);

        // 2
        reg_write(8'h08, cfg_nco);
        reg_write(8'h0C, cfg_log2r);
        reg_write(8'h10, cfg_a);
        reg_write(8'h14, cfg_b);
        reg_write(8'h0C, 7);                 // illegal, should be ignored
        reg_read(8'h08, d); check("NCO_INC", d, cfg_nco);
        reg_read(8'h0C, d); check("LOG2R", d, cfg_log2r);
        reg_read(8'h10, d); check("SRC_INC_A", d, cfg_a);
        reg_read(8'h14, d); check("SRC_INC_B", d, cfg_b);
        reg_read(8'h18, d); check("CAP_COUNT before start", d, 0);
        $display("registers done");

        // 3
        if ($test$plusargs("wave")) begin
            $dumpfile("wave.vcd");
            $dumpvars(0, dut);
        end
        reg_write(8'h04, 32'h3);             // CLEAR + SRC_EN
        reg_read(8'h04, d); check("CTRL", d, 32'h2);
        // wait until the fifo is full, then a while longer so the stall
        // works its way back to the tone source
        d = 0;
        while (d < CAP) reg_read(8'h18, d);
        repeat (2000) @(posedge clk);
        reg_read(8'h18, d); check("CAP_COUNT stays full", d, CAP);
        for (int k = 0; k < 64; k++) begin
            reg_read(8'h1C, d);
            check($sformatf("sample %0d", k), d, want[k]);
            if (k == 1 && $test$plusargs("wave")) $finish;
        end
        $display("64 captured samples checked");

        // 4
        reg_write(8'h04, 32'h3);
        for (int k = 0; k < 8; k++) begin
            reg_read(8'h1C, d);
            check($sformatf("sample %0d after 2nd clear", k), d, want[k]);
        end

        // 5. CLEAR over and over with the fifo full, at whatever phase the two
        //    clocks happen to be in. an old sample left in the fifo or a
        //    pointer that's off by one shows up in the first few
        for (int t = 0; t < 40; t++) begin : clears
            int gap;
            gap = $urandom_range(0, 40);
            #(gap);
            reg_write(8'h04, 32'h3);
            for (int k = 0; k < 3; k++) begin
                reg_read(8'h1C, d);
                check($sformatf("clear %0d sample %0d", t, k), d, want[k]);
            end
        end

        // 6. source off
        reg_write(8'h04, 32'h1);             // CLEAR with SRC_EN off
        #5000;
        reg_read(8'h18, d); check("CAP_COUNT, source off", d, 0);
        reg_read(8'h1C, d); check("CAP_DATA, source off", d, 0);

        // 7. analog input
        reg_write(8'h08, 0);
        reg_write(8'h0C, 4);
        adc_level(0.75, 16384);
        reg_read(8'h04, d); check("CTRL on the adc", d, 32'h6);
        adc_level(0.25, -16384);
        reg_write(8'h08, cfg_nco);
        reg_write(8'h0C, cfg_log2r);
        reg_write(8'h04, 32'h3);
        for (int k = 0; k < 24; k++) begin
            reg_read(8'h1C, d);
            check($sformatf("back on the tone, sample %0d", k), d, want[k]);
        end

        // 8. fm receiver
        reg_write(8'h08, fm_nco);
        reg_write(8'h0C, fm_log2r);
        reg_write(8'h10, fm_a);
        reg_write(8'h14, fm_b);
        reg_write(8'h04, 32'hB);             // CLEAR + SRC_EN + FM
        d = 0;
        while (d < CAP) reg_read(8'h18, d);
        repeat (2000) @(posedge clk);
        for (int k = 0; k < 40; k++) begin
            reg_read(8'h1C, d);
            check($sformatf("fm word %0d", k), d, fm_want[k]);
        end
        reg_read(8'h04, d); check("CTRL with fm", d, 32'hA);
        reg_write(8'h08, cfg_nco);
        reg_write(8'h0C, cfg_log2r);
        reg_write(8'h10, cfg_a);
        reg_write(8'h14, cfg_b);
        reg_write(8'h04, 32'h3);
        for (int k = 0; k < 24; k++) begin
            reg_read(8'h1C, d);
            check($sformatf("fm off again, sample %0d", k), d, want[k]);
        end

        errors += chk_src.errors + chk_out.errors + chk_cap.errors;
        if (errors == 0) $display("PASS tb_ddc_uart_top");
        else             $display("FAIL tb_ddc_uart_top: %0d errors", errors);
        $finish;
    end

endmodule
