// self checking tb for the whole chain, against vectors/ddc_core_*.txt from
// the model. 4 cases: two tone + noise inputs at R = 16, 32 and 64 (one with
// a negative nco frequency), and plain random input with a random nco step.
// in the vector file a = x, b = log2r, cfg = nco step. random input gaps and
// output ready drops throughout, so backpressure ripples back through all
// three stages.
//
// xsim (from the repo root, vector + .mem files must be in the run dir):
`timescale 1ns / 1ps

module tb_ddc_core;

    localparam int MAX_IN  = 60000;
    localparam int MAX_OUT = 20000;
    localparam int STALL   = 25;          // % chance of a gap / ready drop

    logic clk = 0;
    always #5 clk = ~clk;

    logic        rst = 1;
    logic [31:0] nco_inc = 0;
    logic [2:0]  log2r = 4;
    logic [15:0] s_axis_tdata = 0;
    logic        s_axis_tvalid = 0, s_axis_tready;
    logic [31:0] m_axis_tdata;
    logic        m_axis_tvalid, m_axis_tready = 0;

    ddc_core dut (.*);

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
        fd = $fopen("ddc_core_in.txt", "r");
        if (fd == 0) $fatal(1, "can't open ddc_core_in.txt");
        while ($fscanf(fd, "%h %h %h %h\n", c, cfg, a, b) == 4) begin
            in_case[n_in] = c; in_cfg[n_in] = cfg; in_a[n_in] = a; in_b[n_in] = b;
            n_in++;
        end
        $fclose(fd);
        fd = $fopen("ddc_core_out.txt", "r");
        if (fd == 0) $fatal(1, "can't open ddc_core_out.txt");
        while ($fscanf(fd, "%h %h %h\n", c, a, b) == 3) begin
            out_case[n_out] = c; out_a[n_out] = a; out_b[n_out] = b;
            n_out++;
        end
        $fclose(fd);
        $display("loaded %0d inputs, %0d expected outputs", n_in, n_out);
    endtask

    // ---- output checker, random backpressure ----
    // mostly short random ready drops, plus now and then a long one (50-200
    // clocks) so the output register stays full past the next result - that
    // is the only way to prove nothing gets overwritten while it waits
    int hold = 0;
    always @(posedge clk) begin
        if (hold > 0) begin
            hold--;
            m_axis_tready <= 0;
        end else if ($urandom_range(0, 999) < 5) begin
            hold = $urandom_range(50, 200);
            m_axis_tready <= 0;
        end else begin
            m_axis_tready <= ($urandom_range(0, 99) >= STALL);
        end
        if (!rst && m_axis_tvalid && m_axis_tready) begin
            if (oi >= n_out) begin
                $display("FAIL extra output %h %h", m_axis_tdata[15:0], m_axis_tdata[31:16]);
                errors++;
            end else if (m_axis_tdata !== {out_b[oi], out_a[oi]}) begin
                if (errors < 10)
                    $display("FAIL out %0d (case %0d): got %h %h, want %h %h",
                             oi, out_case[oi], m_axis_tdata[15:0], m_axis_tdata[31:16], out_a[oi], out_b[oi]);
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
            rst = 1; nco_inc = in_cfg[i]; log2r = in_b[i][2:0];
            repeat (3) @(posedge clk);
            #1 rst = 0;

            while (i < n_in && in_case[i] == c) begin
                // everything changes 1ns after the clock edge, so whatever is
                // sampled at the next edge is already settled - ready is
                // looked at before the edge it matters for, never after
                while ($urandom_range(0, 99) < STALL) begin
                    @(posedge clk); #1;
                end
                s_axis_tdata = in_a[i]; s_axis_tvalid = 1;
                while (!s_axis_tready) begin
                    @(posedge clk); #1;
                end
                @(posedge clk); #1;      // taken on this edge
                s_axis_tvalid = 0;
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
        if (errors == 0) $display("PASS tb_ddc_core: %0d outputs bit exact", oi);
        else             $display("FAIL tb_ddc_core: %0d errors", errors);
        $finish;
    end

endmodule
