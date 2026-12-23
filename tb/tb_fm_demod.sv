// self checking tb for fm_demod, against vectors/fm_demod_*.txt from the
// model. 5 cases: a real looking fm signal, random full scale, the corners and
// 0,0, half turns (the most the angle can move), and a signal of a few LSBs.
// reset at the start of each case. random input gaps and output ready drops
// throughout.
//
// xsim (from the repo root, vector files must be in the run dir):
//   xvlog -sv rtl/fm_demod.sv tb/axis_check.sv tb/tb_fm_demod.sv
//   xelab tb_fm_demod -s fm_sim
//   xsim fm_sim -R

`timescale 1ns / 1ps

module tb_fm_demod;

    localparam int MAX_IN  = 60000;
    localparam int MAX_OUT = 20000;
    localparam int STALL   = 25;          // % chance of a gap / ready drop

    logic clk = 0;
    always #5 clk = ~clk;

    logic               rst = 1;
    logic signed [15:0] s_i = 0, s_q = 0, m_i, m_q;
    logic        [31:0] s_tdata, m_tdata;
    logic               s_tvalid = 0, s_tready, m_tvalid, m_tready = 0;

    assign s_tdata    = {s_q, s_i};
    assign {m_q, m_i} = m_tdata;

    fm_demod dut (.*);

    axis_check #(.NAME("message out")) chk (.clk, .rst, .valid(m_tvalid), .ready(m_tready), .data(m_tdata));

    // ---- vectors ----
    logic [7:0]  in_case  [MAX_IN];
    logic [31:0] in_cfg   [MAX_IN];
    logic [15:0] in_a     [MAX_IN];
    logic [15:0] in_b     [MAX_IN];
    logic [7:0]  out_case [MAX_OUT];
    logic [15:0] out_a    [MAX_OUT];
    logic [15:0] out_b    [MAX_OUT];
    int n_in = 0, n_out = 0, oi = 0, errors = 0;

    task automatic load();
        int fd;
        logic [7:0] c; logic [31:0] cfg; logic [15:0] a, b;
        fd = $fopen("fm_demod_in.txt", "r");
        if (fd == 0) $fatal(1, "can't open fm_demod_in.txt");
        while ($fscanf(fd, "%h %h %h %h\n", c, cfg, a, b) == 4) begin
            in_case[n_in] = c; in_cfg[n_in] = cfg; in_a[n_in] = a; in_b[n_in] = b;
            n_in++;
        end
        $fclose(fd);
        fd = $fopen("fm_demod_out.txt", "r");
        if (fd == 0) $fatal(1, "can't open fm_demod_out.txt");
        while ($fscanf(fd, "%h %h %h\n", c, a, b) == 3) begin
            out_case[n_out] = c; out_a[n_out] = a; out_b[n_out] = b;
            n_out++;
        end
        $fclose(fd);
        $display("loaded %0d inputs, %0d expected outputs", n_in, n_out);
    endtask

    // ---- output checker, random backpressure ----
    // mostly short random ready drops, plus now and then a long one (100-500
    // clocks) so the output register stays full past the next result - that
    // is the only way to prove nothing gets overwritten while it waits
    int hold = 0;
    always @(posedge clk) begin
        if (hold > 0) begin
            hold--;
            m_tready <= 0;
        end else if ($urandom_range(0, 999) < 5) begin
            hold = $urandom_range(100, 500);
            m_tready <= 0;
        end else begin
            m_tready <= ($urandom_range(0, 99) >= STALL);
        end
        if (!rst && m_tvalid && m_tready) begin
            if (oi >= n_out) begin
                $display("FAIL extra output %h %h", m_i, m_q);
                errors++;
            end else if (m_i !== out_a[oi] || m_q !== out_b[oi]) begin
                if (errors < 10)
                    $display("FAIL out %0d (case %0d): got %h %h, want %h %h",
                             oi, out_case[oi], m_i, m_q, out_a[oi], out_b[oi]);
                errors++;
            end
            oi++;
        end
    end

    // ---- driver ----
    initial begin
        int i, c, t, case_end;
        load();
        i = 0;
        while (i < n_in) begin
            c = in_case[i];
            // reset the dut, set this case's config
            @(posedge clk); #1;
            rst = 1;
            repeat (3) @(posedge clk);
            #1 rst = 0;

            while (i < n_in && in_case[i] == c) begin
                // everything changes 1ns after the clock edge, so whatever is
                // sampled at the next edge is already settled - ready is
                // looked at before the edge it matters for, never after
                while ($urandom_range(0, 99) < STALL) begin
                    @(posedge clk); #1;
                end
                s_i = in_a[i]; s_q = in_b[i]; s_tvalid = 1;
                while (!s_tready) begin
                    @(posedge clk); #1;
                end
                @(posedge clk); #1;      // taken on this edge
                s_tvalid = 0;
                i++;
            end

            // wait for this case's outputs to all come out
            case_end = oi;
            while (case_end < n_out && out_case[case_end] == c) case_end++;
            t = 0;
            while (oi < case_end && t < 5000) begin
                @(posedge clk);
                t++;
            end
            if (oi < case_end) begin
                $display("FAIL timeout in case %0d", c);
                errors++;
            end
            repeat (20) @(posedge clk);     // anything extra shows up here
            $display("case %0d done, %0d outputs checked so far", c, oi);
        end

        if (oi != n_out) begin
            $display("FAIL got %0d outputs, want %0d", oi, n_out);
            errors++;
        end
        errors += chk.errors;
        if (errors == 0) $display("PASS tb_fm_demod: %0d words bit exact", oi);
        else             $display("FAIL tb_fm_demod: %0d errors", errors);
        $finish;
    end

endmodule
