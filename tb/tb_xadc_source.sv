// self checking tb for xadc_source, with tb/fake_xadc.sv as the adc. puts a
// new random voltage in after every conversion and checks each sample against
// (volts - 0.5) worked out here, that they come exactly 104 clocks apart, and
// what happens when the ddc side stops taking them.
//
// xsim (from the repo root):
//   xvlog -sv rtl/xadc_source.sv tb/fake_xadc.sv tb/tb_xadc_source.sv
//   xelab tb_xadc_source -s xadc_sim
//   xsim xadc_sim -R

`timescale 1ns / 1ps

module tb_xadc_source;

    logic clk = 0;
    always #5 clk = ~clk;

    logic        rst = 1, adc_rst = 1, en = 1, vauxp6 = 0, vauxn6 = 0;
    logic [15:0] m_tdata;
    logic        m_tvalid, m_tready = 1;

    xadc_source dut (.*);

    int errors = 0, n = 0, last = -1, now = 0;
    int q [$];

    task automatic check(input string what, input int got, input int want);
        if (got != want) begin
            if (errors < 10) $display("FAIL %s: got %0d, want %0d", what, got, want);
            errors++;
        end
    endtask

    // a 12 bit code as the 16 bit sample it should turn into
    function automatic int sample(input int code);
        return (code - 2048) * 16;
    endfunction

    // the voltage in effect when a conversion finishes is the one that counts
    int code = 2048;
    always @(posedge clk) begin
        now++;
        if (dut.eoc) begin
            q.push_back(sample(code));
            case ($urandom_range(0, 9))
                0:       code = 0;                   // 0 V
                1:       code = 4095;                // 1 V
                default: code = $urandom_range(0, 4095);
            endcase
            dut.u_xadc.ain = (code + 0.5) / 4096.0;
        end
    end

    // valid can't drop and data can't move until it's taken
    a_hold: assert property (@(posedge clk) disable iff (rst)
        m_tvalid && !m_tready |=> m_tvalid && $stable(m_tdata))
        else begin $display("FAIL sample moved before it was taken"); errors++; end

    initial begin
        #1 dut.u_xadc.ain = (code + 0.5) / 4096.0;
        repeat (5) @(posedge clk);
        #1 rst = 0; adc_rst = 0;

        // 1. every sample, in order, on time
        while (n < 500) begin
            @(posedge clk);
            if (m_tvalid && m_tready) begin
                check("sample", $signed(m_tdata), q.pop_front());
                if (last >= 0) check("clocks between samples", now - last, 104);
                last = now;
                n++;
            end
        end

        // 2. stop taking them for 5 conversions. the one that was waiting is
        //    still right, the ones after it are gone, then it picks back up
        #1 m_tready = 0;
        repeat (5 * 104) @(posedge clk);
        check("5 went by", q.size(), 5);
        check("held sample", $signed(m_tdata), q[0]);
        #1 m_tready = 1;
        @(posedge clk);
        q.delete();
        repeat (20) begin
            do @(posedge clk); while (!m_tvalid);
            check("after the gap", $signed(m_tdata), q.pop_front());
        end

        // 3. off means off
        #1 en = 0;
        @(posedge clk);
        repeat (300) begin
            @(posedge clk);
            #1 check("valid while off", 32'(m_tvalid), 0);
        end

        if (errors == 0) $display("PASS tb_xadc_source: %0d samples", n);
        else             $display("FAIL tb_xadc_source: %0d errors", errors);
        $finish;
    end

endmodule
