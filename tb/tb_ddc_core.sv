// self checking tb for the whole chain, against vectors/ddc_core_*.txt from
// the model. 4 cases: two tone + noise inputs at R = 16, 32 and 64 (one with
// a negative nco frequency), and plain random input with a random nco step.
// in the vector file a = x, b = log2r, cfg = nco step. random input gaps and
// output ready drops throughout, so backpressure ripples back through all
// three stages.
//
// every link between the blocks has an axis_check on it, and a covergroup
// checks that the run really got into the cases that matter (every link moving
// and waiting, a stall that backs up all the way to the input, every R, ...).
// under 100% is a fail.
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

    // ---- handshake rules on every link ----
    axis_check #(.NAME("input"), .W(16)) chk_in (.clk, .rst,
        .valid(s_axis_tvalid), .ready(s_axis_tready), .data(s_axis_tdata));
    axis_check #(.NAME("mixer to cic"), .W(32)) chk_mix (.clk, .rst,
        .valid(dut.mix_v), .ready(dut.mix_r), .data({dut.mix_q, dut.mix_i}));
    axis_check #(.NAME("cic to fir"), .W(32)) chk_cic (.clk, .rst,
        .valid(dut.cic_v), .ready(dut.cic_r), .data({dut.cic_q, dut.cic_i}));
    axis_check #(.NAME("output"), .W(32)) chk_out (.clk, .rst,
        .valid(m_axis_tvalid), .ready(m_axis_tready), .data(m_axis_tdata));

    // ---- coverage ----
    logic jam = 0;                        // 1 = the output takes nothing at all
    logic in_wait, mix_wait, cic_wait, out_wait;
    assign in_wait  = s_axis_tvalid && !s_axis_tready;
    assign mix_wait = dut.mix_v     && !dut.mix_r;
    assign cic_wait = dut.cic_v     && !dut.cic_r;
    assign out_wait = m_axis_tvalid && !m_axis_tready;

    covergroup cg_ddc @(posedge clk iff (!rst && !jam));   // the jam is too easy, skip it
        // {valid, ready}: every link empty, moving a sample, and waiting
        cp_in:  coverpoint {s_axis_tvalid, s_axis_tready} {
            bins idle = {2'b01};  bins moves = {2'b11};  bins waits = {2'b10}; }
        cp_mix: coverpoint {dut.mix_v, dut.mix_r} {
            bins idle = {2'b01};  bins moves = {2'b11};  bins waits = {2'b10}; }
        cp_cic: coverpoint {dut.cic_v, dut.cic_r} {
            bins idle = {2'b01};  bins moves = {2'b11};  bins waits = {2'b10}; }
        cp_out: coverpoint {m_axis_tvalid, m_axis_tready} {
            bins idle = {2'b01};  bins moves = {2'b11};  bins waits = {2'b10}; }

        // the output is stuck and it has backed up through every block
        cp_jam: coverpoint (in_wait && mix_wait && cic_wait && out_wait) {
            bins all_the_way = {1'b1}; }

        // the output waiting at every R, not just one of them
        cp_r: coverpoint {out_wait, log2r} {
            bins r16 = {4'b1_100};  bins r32 = {4'b1_101};  bins r64 = {4'b1_110}; }

        // a sample gets to the fir while it's still zeroing its buffer
        cp_early: coverpoint (dut.cic_v && dut.u_fir.st == 2'd0) { bins hit = {1'b1}; }

        cp_nco: coverpoint nco_inc[31] { bins positive = {1'b0};  bins negative = {1'b1}; }
    endgroup
    cg_ddc cov = new();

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
        if (jam) begin
            m_axis_tready <= 0;
        end else if (hold > 0) begin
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
        repeat (3) @(posedge clk);
        #1 rst = 0;
        i = 0;
        while (i < n_in) begin
            c = in_case[i];

            // reset is only worth testing on a chain that's full of something,
            // so push junk in with the output blocked until it all backs up
            jam = 1;
            @(posedge clk); #1;
            s_axis_tdata = 16'h7abc; s_axis_tvalid = 1;
            repeat (600) @(posedge clk);
            #1;
            if (!(in_wait && mix_wait && cic_wait && out_wait)) begin
                $display("FAIL chain didn't fill up before the reset");
                errors++;
            end
            // reset the dut, set this case's config
            @(posedge clk); #1;
            rst = 1; jam = 0; s_axis_tvalid = 0; nco_inc = in_cfg[i]; log2r = in_b[i][2:0];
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
        errors += chk_in.errors + chk_mix.errors + chk_cic.errors + chk_out.errors;
        if (cov.get_coverage() < 100.0) begin
            $display("FAIL coverage %0.1f%%, has to be 100", cov.get_coverage());
            errors++;
        end
        if (errors == 0) $display("PASS tb_ddc_core: %0d outputs bit exact, coverage 100%%", oi);
        else             $display("FAIL tb_ddc_core: %0d errors", errors);
        $finish;
    end

endmodule
