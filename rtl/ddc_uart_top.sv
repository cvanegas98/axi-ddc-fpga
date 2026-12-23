// basys 3 top. everything is driven from the pc over the usb serial port:
//
//   RsRx -> uart_rx -> uart_axil_bridge -> ddc_regs (AXI4-Lite)
//                                            |  config
//   tone_source or                         |
//   xadc_source --axis--> ddc_core --axis--> capture fifo (4096 x {q,i})
//                                  \-> fm_demod -^  (CTRL bit 3 picks)
//                                            |  CAP_DATA reads
//   RsTx <- uart_tx <- uart_axil_bridge <----'
//
// two clocks. the ddc side runs on the board's 100 MHz, everything to do with
// the uart and registers runs on 60 MHz from an MMCM. only two things cross:
// the settings (cfg_cdc) and the samples (async_fifo).
//
// the fifo fills in a few hundred us, then it applies backpressure and the
// whole chain just stops until the pc reads samples out. because every stage
// is valid/ready, stopping and starting doesn't change a single bit - so the
// samples the pc gets are exactly what model.ddc(model.tone_source(...)) says.
// host/board_test.py checks that. (not for the analog input, there's no model
// of a real voltage. host/adc_test.py looks at the spectrum instead.)
//
// leds: 0 heartbeat, 1 SRC_EN, 2 fifo full, 15:3 the fifo count

`timescale 1ns / 1ps

module ddc_uart_top #(
    parameter int CLKS_PER_BIT = 521,   // 60 MHz / 115200
    parameter int CAP_DEPTH    = 4096   // power of 2, the tb uses a tiny one
) (
    input  logic        clk,
    input  logic        btnC,
    input  logic        RsRx,
    input  logic        vauxp6,     // analog in, JXADC pins 1 and 7
    input  logic        vauxn6,
    output logic        RsTx,
    output logic [15:0] led
);

    // clocks. btnC resets the MMCM, which drops locked, which resets both sides
    logic ctrl_clk, locked;
    clk_gen u_clk (.clk100(clk), .rst(btnC), .ctrl_clk, .locked);

    // reset synchronizers, one per clock
    (* ASYNC_REG = "TRUE" *) logic [1:0] ddc_rst_sync  = 2'b11;
    (* ASYNC_REG = "TRUE" *) logic [1:0] ctrl_rst_sync = 2'b11;
    logic ddc_rst, ctrl_rst;
    always_ff @(posedge clk)      ddc_rst_sync  <= {ddc_rst_sync[0],  !locked};
    always_ff @(posedge ctrl_clk) ctrl_rst_sync <= {ctrl_rst_sync[0], !locked};
    assign ddc_rst  = ddc_rst_sync[1];
    assign ctrl_rst = ctrl_rst_sync[1];

    // ---- 60 MHz side ----

    // uart
    logic [7:0] rx_data, tx_data;
    logic       rx_valid, rx_ferr, tx_send, tx_busy;

    uart_rx #(.CLKS_PER_BIT(CLKS_PER_BIT)) u_rx (
        .clk(ctrl_clk), .rst(ctrl_rst), .rx(RsRx), .data(rx_data), .valid(rx_valid), .frame_err(rx_ferr)
    );
    uart_tx #(.CLKS_PER_BIT(CLKS_PER_BIT)) u_tx (
        .clk(ctrl_clk), .rst(ctrl_rst), .send(tx_send), .data(tx_data), .tx(RsTx), .busy(tx_busy)
    );

    // axi lite
    logic [4:0]  awaddr, araddr;
    logic [31:0] wdata, rdata;
    logic [3:0]  wstrb;
    logic [1:0]  bresp, rresp;
    logic [2:0]  awprot, arprot;
    logic awvalid, awready, wvalid, wready, bvalid, bready;
    logic arvalid, arready, rvalid, rready;

    uart_axil_bridge u_bridge (
        .clk(ctrl_clk), .rst(ctrl_rst),
        .rx_data, .rx_valid, .tx_data, .tx_send, .tx_busy,
        .m_axi_awaddr(awaddr), .m_axi_awprot(awprot), .m_axi_awvalid(awvalid), .m_axi_awready(awready),
        .m_axi_wdata(wdata), .m_axi_wstrb(wstrb), .m_axi_wvalid(wvalid), .m_axi_wready(wready),
        .m_axi_bresp(bresp), .m_axi_bvalid(bvalid), .m_axi_bready(bready),
        .m_axi_araddr(araddr), .m_axi_arprot(arprot), .m_axi_arvalid(arvalid), .m_axi_arready(arready),
        .m_axi_rdata(rdata), .m_axi_rresp(rresp), .m_axi_rvalid(rvalid), .m_axi_rready(rready)
    );

    logic        cfg_send, cfg_busy, clear, src_en, src_adc, fm, cap_rd, cap_empty, cap_full;
    logic [31:0] nco_inc, src_inc_a, src_inc_b, cap_dout;
    logic [2:0]  log2r;
    logic [12:0] cap_count;
    logic [$clog2(CAP_DEPTH):0] fifo_count;
    assign cap_count = 13'(fifo_count);

    ddc_regs u_regs (
        .clk(ctrl_clk), .rst(ctrl_rst),
        .s_axi_awaddr(awaddr), .s_axi_awprot(awprot), .s_axi_awvalid(awvalid), .s_axi_awready(awready),
        .s_axi_wdata(wdata), .s_axi_wstrb(wstrb), .s_axi_wvalid(wvalid), .s_axi_wready(wready),
        .s_axi_bresp(bresp), .s_axi_bvalid(bvalid), .s_axi_bready(bready),
        .s_axi_araddr(araddr), .s_axi_arprot(arprot), .s_axi_arvalid(arvalid), .s_axi_arready(arready),
        .s_axi_rdata(rdata), .s_axi_rresp(rresp), .s_axi_rvalid(rvalid), .s_axi_rready(rready),
        .cfg_send, .cfg_busy, .clear, .src_en, .src_adc, .fm, .nco_inc, .log2r, .src_inc_a, .src_inc_b,
        .cap_count, .cap_empty, .cap_dout, .cap_rd
    );

    // ---- settings cross to the 100 MHz side ----
    logic        dp_rst, fifo_rst, d_src_en, d_src_adc, d_fm;
    logic [31:0] d_nco_inc, d_src_inc_a, d_src_inc_b;
    logic [2:0]  d_log2r;

    cfg_cdc #(.W(102)) u_cfg (
        .ctrl_clk, .ctrl_rst,
        .send(cfg_send), .clear, .busy(cfg_busy), .fifo_rst,
        .cfg_in({fm, src_adc, src_en, log2r, nco_inc, src_inc_a, src_inc_b}),
        .ddc_clk(clk), .ddc_rst,
        .cfg_out({d_fm, d_src_adc, d_src_en, d_log2r, d_nco_inc, d_src_inc_a, d_src_inc_b}),
        .dp_rst
    );

    // ---- 100 MHz side, all reset by CLEAR too ----
    logic [15:0] src_data, tone_data, adc_data;
    logic        src_valid, src_ready, tone_valid, adc_valid;
    logic [31:0] ddc_data, fm_data, cap_din;
    logic        ddc_valid, ddc_ready, fm_valid, fm_ready, cap_wr;

    tone_source u_src (
        .clk, .rst(dp_rst), .en(d_src_en && !d_src_adc), .inc_a(d_src_inc_a), .inc_b(d_src_inc_b),
        .m_tdata(tone_data), .m_tvalid(tone_valid), .m_tready(src_ready)
    );

    xadc_source u_adc (
        .clk, .rst(dp_rst), .adc_rst(ddc_rst), .en(d_src_en && d_src_adc), .vauxp6, .vauxn6,
        .m_tdata(adc_data), .m_tvalid(adc_valid), .m_tready(src_ready)
    );

    // only one of them is ever on, and switching goes with a CLEAR
    assign src_data  = d_src_adc ? adc_data  : tone_data;
    assign src_valid = d_src_adc ? adc_valid : tone_valid;

    ddc_core u_ddc (
        .clk, .rst(dp_rst), .nco_inc(d_nco_inc), .log2r(d_log2r),
        .s_axis_tdata(src_data), .s_axis_tvalid(src_valid), .s_axis_tready(src_ready),
        .m_axis_tdata(ddc_data), .m_axis_tvalid(ddc_valid), .m_axis_tready(ddc_ready)
    );

    fm_demod u_fm (
        .clk, .rst(dp_rst),
        .s_tdata(ddc_data), .s_tvalid(ddc_valid && d_fm), .s_tready(fm_ready),
        .m_tdata(fm_data), .m_tvalid(fm_valid), .m_tready(!cap_full)
    );

    // the fifo gets the ddc's samples or the fm receiver's
    assign ddc_ready = d_fm ? fm_ready : !cap_full;
    assign cap_din   = d_fm ? fm_data  : ddc_data;
    assign cap_wr    = d_fm ? fm_valid : ddc_valid;

    // ---- samples cross back ----
    async_fifo #(.W(32), .DEPTH(CAP_DEPTH)) u_cap (
        .wclk(clk), .wrst(dp_rst),
        .wr_en(cap_wr), .din(cap_din), .full(cap_full),
        .rclk(ctrl_clk), .rrst(fifo_rst),
        .rd_en(cap_rd), .dout(cap_dout), .empty(cap_empty), .rcount(fifo_count)
    );

    // leds. fifo full is counted on the register side, so every led except
    // the heartbeat is on ctrl_clk
    logic [26:0] hb = 0;
    always_ff @(posedge clk) hb <= hb + 1'b1;
    assign led = {cap_count, cap_count == 13'(CAP_DEPTH), src_en, hb[26]};

endmodule
