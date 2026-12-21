// self checking tb for tone_source, against vectors/tone_source.txt from the
// model (first line inc_a inc_b, then the samples). ready drops at random and
// SRC_EN gets switched off and on in the middle - neither one is allowed to
// skip or repeat a sample.
//
// xsim (from the repo root, vector + .mem files must be in the run dir):
//   xvlog -sv rtl/tone_source.sv tb/tb_tone_source.sv
//   xelab tb_tone_source -s tone_sim
//   xsim tone_sim -R

`timescale 1ns / 1ps

module tb_tone_source;

    localparam int N = 5000;

    logic clk = 0;
    always #5 clk = ~clk;

    logic        rst = 1, en = 0, m_tvalid, m_tready = 0;
    logic [31:0] inc_a = 0, inc_b = 0;
    logic [15:0] m_tdata;

    tone_source dut (.*);

    logic [15:0] want [N];
    int errors = 0, n = 0;

    a_held: assert property (@(posedge clk) disable iff (rst)
        (m_tvalid && !m_tready) |=> (m_tvalid && $stable(m_tdata)))
        else begin $display("FAIL output moved before ready"); errors++; end

    initial begin
        int fd, t;
        fd = $fopen("tone_source.txt", "r");
        if (fd == 0) $fatal(1, "can't open tone_source.txt");
        void'($fscanf(fd, "%h %h\n", inc_a, inc_b));
        for (int k = 0; k < N; k++) void'($fscanf(fd, "%h\n", want[k]));
        $fclose(fd);

        repeat (3) @(posedge clk);
        #1 rst = 0;
        repeat (10) @(posedge clk);
        if (m_tvalid) begin
            $display("FAIL output before SRC_EN");
            errors++;
        end

        t = 0;
        while (n < N && t < 10 * N) begin
            #1;
            m_tready = ($urandom_range(0, 99) >= 25);
            if ($urandom_range(0, 99) < 5) en = ~en;
            @(negedge clk);
            if (m_tvalid && m_tready) begin
                if (m_tdata !== want[n]) begin
                    if (errors < 10) $display("FAIL sample %0d: got %h, want %h", n, m_tdata, want[n]);
                    errors++;
                end
                n++;
            end
            @(posedge clk);
            t++;
        end
        if (n < N) begin
            $display("FAIL only %0d samples came out", n);
            errors++;
        end

        if (errors == 0) $display("PASS tb_tone_source: %0d samples bit exact", n);
        else             $display("FAIL tb_tone_source: %0d errors", errors);
        $finish;
    end

endmodule
