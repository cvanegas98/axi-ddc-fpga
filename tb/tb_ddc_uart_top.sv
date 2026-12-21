// board level tb: the whole basys 3 design pin to pin, serial in to serial
// out, exactly how host/board_test.py talks to the real board. the uart runs
// at 16 clocks per bit here instead of 868 so the sim doesn't take all day.
//
// the serial side is bit banged straight from the 8N1 definition in this
// file, not built out of the design's own uart_rx/uart_tx, so a shared
// mistake can't cancel out.
//
//   1. ID reads back 0xDDC00100
//   2. config writes read back, LOG2R ignores an illegal value (7)
//   3. CLEAR + SRC_EN, wait for the capture fifo to fill and stall the whole
//      chain, then read 64 samples. the fifo is only 16 deep here, so 48 of
//      them were made after a stall, and they still have to match the model
//   4. CLEAR again, the first 8 come out the same again (repeatable)
//
// xsim (from the repo root, vector + .mem files must be in the run dir):
//   xvlog -sv rtl/*.sv rtl/uart/*.sv tb/tb_ddc_uart_top.sv
//   xelab tb_ddc_uart_top -s top_sim
//   xsim top_sim -R

`timescale 1ns / 1ps

module tb_ddc_uart_top;

    localparam int CPB = 16;
    localparam int CAP = 16;       // capture fifo depth, 4096 on the board

    logic clk = 0;
    always #5 clk = ~clk;

    logic        btnC = 1, RsRx = 1, RsTx;
    logic [15:0] led;

    ddc_uart_top #(.CLKS_PER_BIT(CPB), .CAP_DEPTH(CAP)) dut (.*);

    int errors = 0;

    // ---- 8N1 bit banging ----
    task automatic send_byte(input logic [7:0] b);
        RsRx = 0;                              // start
        repeat (CPB) @(posedge clk);
        for (int k = 0; k < 8; k++) begin      // lsb first
            RsRx = b[k];
            repeat (CPB) @(posedge clk);
        end
        RsRx = 1;                              // stop
        repeat (CPB) @(posedge clk);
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
        repeat (CPB / 2) @(posedge clk);      // middle of the start bit
        for (int k = 0; k < 8; k++) begin
            repeat (CPB) @(posedge clk);
            b[k] = RsTx;
        end
        repeat (CPB) @(posedge clk);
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

    // ---- the test ----
    logic [31:0] cfg_nco, cfg_log2r, cfg_a, cfg_b, d;
    logic [31:0] want [64];

    initial begin
        int fd;
        fd = $fopen("ddc_uart_top.txt", "r");
        if (fd == 0) $fatal(1, "can't open ddc_uart_top.txt");
        void'($fscanf(fd, "%h %h %h %h\n", cfg_nco, cfg_log2r, cfg_a, cfg_b));
        for (int k = 0; k < 64; k++) void'($fscanf(fd, "%h\n", want[k]));
        $fclose(fd);

        repeat (10) @(posedge clk);
        btnC = 0;
        repeat (10) @(posedge clk);

        // 1
        reg_read(8'h00, d);
        check("ID", d, 32'hDDC0_0100);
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
        end
        $display("64 captured samples checked");

        // 4
        reg_write(8'h04, 32'h3);
        for (int k = 0; k < 8; k++) begin
            reg_read(8'h1C, d);
            check($sformatf("sample %0d after 2nd clear", k), d, want[k]);
        end

        if (errors == 0) $display("PASS tb_ddc_uart_top");
        else             $display("FAIL tb_ddc_uart_top: %0d errors", errors);
        $finish;
    end

endmodule
