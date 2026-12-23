// self checking tb for uart_axil_bridge. bytes go straight in and out (no
// uart), and the slave on the axi side is a little memory that takes AW and W
// in random order and answers late, unlike ddc_regs which is always quick.
//
// xsim (from the repo root):
//   xvlog -sv rtl/uart/uart_axil_bridge.sv tb/tb_uart_axil_bridge.sv
//   xelab tb_uart_axil_bridge -s bridge_sim
//   xsim bridge_sim -R

`timescale 1ns / 1ps

module tb_uart_axil_bridge;

    logic clk = 0;
    always #5 clk = ~clk;

    logic        rst = 1;
    logic [7:0]  rx_data = 0, tx_data;
    logic        rx_valid = 0, tx_send, tx_busy;
    logic [4:0]  m_axi_awaddr, m_axi_araddr;
    logic [2:0]  m_axi_awprot, m_axi_arprot;
    logic        m_axi_awvalid, m_axi_awready;
    logic [31:0] m_axi_wdata, m_axi_rdata;
    logic [3:0]  m_axi_wstrb;
    logic        m_axi_wvalid, m_axi_wready;
    logic [1:0]  m_axi_bresp = 0, m_axi_rresp = 0;
    logic        m_axi_bvalid, m_axi_bready;
    logic        m_axi_arvalid, m_axi_arready, m_axi_rvalid, m_axi_rready;

    uart_axil_bridge dut (.*);

    int errors = 0;

    // ---- axi rules for the master: hold a request until it's taken ----
    a_aw_held: assert property (@(posedge clk) disable iff (rst)
        (m_axi_awvalid && !m_axi_awready) |=> (m_axi_awvalid && $stable(m_axi_awaddr)))
        else begin $display("FAIL AW moved before AWREADY"); errors++; end
    a_w_held: assert property (@(posedge clk) disable iff (rst)
        (m_axi_wvalid && !m_axi_wready) |=> (m_axi_wvalid && $stable(m_axi_wdata)))
        else begin $display("FAIL W moved before WREADY"); errors++; end
    a_ar_held: assert property (@(posedge clk) disable iff (rst)
        (m_axi_arvalid && !m_axi_arready) |=> (m_axi_arvalid && $stable(m_axi_araddr)))
        else begin $display("FAIL AR moved before ARREADY"); errors++; end

    // no requests during reset, not even in the clock it starts in
    always @(posedge clk or posedge rst) begin
        #1;
        if (rst && (m_axi_awvalid || m_axi_wvalid || m_axi_arvalid)) begin
            $display("FAIL request during reset");
            errors++;
        end
    end

    // ---- slow slave, 8 words ----
    logic [31:0] mem [8];
    logic [4:0]  aw_q;
    logic [31:0] w_q;
    logic        got_aw, got_w, got_ar;
    int          n_wr = 0, n_rd = 0;

    always @(posedge clk) begin
        if (rst) begin
            m_axi_awready <= 0; m_axi_wready <= 0; m_axi_arready <= 0;
            m_axi_bvalid  <= 0; m_axi_rvalid <= 0; m_axi_rdata   <= 0;
            got_aw <= 0; got_w <= 0; got_ar <= 0;
        end else begin
            // ready shows up at random, for one clock
            m_axi_awready <= !got_aw && !(m_axi_awvalid && m_axi_awready) && ($urandom_range(0, 3) == 0);
            m_axi_wready  <= !got_w  && !(m_axi_wvalid  && m_axi_wready)  && ($urandom_range(0, 3) == 0);
            m_axi_arready <= !got_ar && !(m_axi_arvalid && m_axi_arready) && ($urandom_range(0, 3) == 0);

            if (m_axi_awvalid && m_axi_awready) begin got_aw <= 1; aw_q <= m_axi_awaddr; end
            if (m_axi_wvalid  && m_axi_wready)  begin got_w  <= 1; w_q  <= m_axi_wdata;  end
            if (m_axi_arvalid && m_axi_arready) got_ar <= 1;

            if (m_axi_bvalid && m_axi_bready) begin
                m_axi_bvalid <= 0;
            end else if (got_aw && got_w && $urandom_range(0, 3) == 0) begin
                mem[aw_q[4:2]] <= w_q;
                m_axi_bvalid   <= 1;
                got_aw <= 0; got_w <= 0;
                n_wr++;
            end

            if (m_axi_rvalid && m_axi_rready) begin
                m_axi_rvalid <= 0;
            end else if (got_ar && $urandom_range(0, 3) == 0) begin
                m_axi_rdata  <= mem[m_axi_araddr[4:2]];
                m_axi_rvalid <= 1;
                got_ar <= 0;
                n_rd++;
            end
        end
    end

    // ---- tx side: remember every byte, stay busy a while after each ----
    logic [7:0] sent [$];
    int         busy_cnt = 0;
    assign tx_busy = (busy_cnt != 0);
    always @(posedge clk) begin
        if (tx_send && !rst) begin
            if (tx_busy) begin
                $display("FAIL tx_send while tx is busy");
                errors++;
            end
            sent.push_back(tx_data);
            busy_cnt <= 12;
        end else if (busy_cnt != 0) begin
            busy_cnt <= busy_cnt - 1;
        end
    end

    // ---- helpers ----
    task automatic send(input logic [7:0] b);
        #1 rx_data = b; rx_valid = 1;
        @(posedge clk); #1;
        rx_valid = 0;
        repeat ($urandom_range(1, 6)) @(posedge clk);
    endtask

    // wait for n reply bytes, then a bit longer to catch any extras
    task automatic wait_reply(input int n);
        int t = 0;
        while (sent.size() < n && t < 2000) begin
            @(posedge clk);
            t++;
        end
        repeat (30) @(posedge clk);
        if (sent.size() != n) begin
            $display("FAIL got %0d reply bytes, want %0d", sent.size(), n);
            errors++;
        end
    endtask

    logic [31:0] ref_mem [8];
    logic [31:0] d;
    int a;

    initial begin
        for (int k = 0; k < 8; k++) begin mem[k] = 0; ref_mem[k] = 0; end
        repeat (3) @(posedge clk);
        #1 rst = 0;

        for (int t = 0; t < 300; t++) begin
            a = $urandom_range(0, 7);
            sent.delete();

            // some line noise between commands, has to be ignored
            if ($urandom_range(0, 4) == 0) begin
                send(8'h00);
                send("w");
            end

            if ($urandom_range(0, 1) == 1) begin
                d = $urandom;
                send("W");
                send(8'(a * 4));
                for (int k = 3; k >= 0; k--) send(d[8*k +: 8]);
                ref_mem[a] = d;
                wait_reply(1);
                if (sent.size() == 1 && sent[0] !== "k") begin
                    $display("FAIL write ack was %h", sent[0]);
                    errors++;
                end
                if (mem[a] !== d) begin
                    $display("FAIL write %0d: slave has %h, want %h", a, mem[a], d);
                    errors++;
                end
            end else begin
                send("R");
                send(8'(a * 4));
                wait_reply(4);
                if (sent.size() == 4) begin
                    d = {sent[0], sent[1], sent[2], sent[3]};
                    if (d !== ref_mem[a]) begin
                        $display("FAIL read %0d: got %h, want %h", a, d, ref_mem[a]);
                        errors++;
                    end
                end
            end
        end

        if (n_wr + n_rd != 300) begin
            $display("FAIL %0d bus transactions for 300 commands", n_wr + n_rd);
            errors++;
        end

        // reset right when a write, then a read, goes out on the bus
        for (int k = 0; k < 2; k++) begin
            #1 rx_data = k ? "R" : "W"; rx_valid = 1;
            @(posedge clk);
            #1 rx_data = 8'h08;
            repeat (k ? 1 : 5) @(posedge clk);    // the address, and the data for W
            #1 rx_valid = 0;
            if ((k ? m_axi_arvalid : (m_axi_awvalid && m_axi_wvalid)) !== 1'b1) begin
                $display("FAIL no request to reset, k = %0d", k);
                errors++;
            end
            #2 rst = 1;
            repeat (3) @(posedge clk);
            #1 rst = 0;
        end
        // and it still takes commands
        sent.delete();
        send("R"); send(8'h00);
        wait_reply(4);
        if (errors == 0) $display("PASS tb_uart_axil_bridge: %0d writes, %0d reads", n_wr, n_rd);
        else             $display("FAIL tb_uart_axil_bridge: %0d errors", errors);
        $finish;
    end

endmodule
