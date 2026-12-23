// AXI4-Lite register block for the ddc and the board's test hooks.
//
//   0x00 ID         ro  0xDDC00400
//   0x04 CTRL       rw  bit0 CLEAR (write 1 = reset the datapath, source and
//                       capture fifo, reads 0)
//                       bit1 SRC_EN (the source runs)
//                       bit2 SRC_ADC (0 = tone source, 1 = analog input)
//                       bit3 FM (the fm receiver goes between the ddc and the
//                       capture fifo)
//                       any write here also sends all the settings below to
//                       the ddc. until then they just sit here
//   0x08 NCO_INC    rw  nco phase step, f = NCO_INC * 100 MHz / 2^32
//   0x0C LOG2R      rw  cic decimation, 4/5/6 = R 16/32/64. any other value
//                       is ignored and the old one kept. resets to 5.
//   0x10 SRC_INC_A  rw  tone A phase step
//   0x14 SRC_INC_B  rw  tone B phase step
//   0x18 CAP_COUNT  ro  samples sitting in the capture fifo (0..4096)
//   0x1C CAP_DATA   ro  pops one captured sample, {q, i}. 0 if empty.
//                       with FM on, two message samples, {second, first}
//
// wstrb is ignored - every register is a whole 32 bit word, the host only
// ever writes words. slverr never happens, unmapped reads return 0. awprot
// and arprot are here because AXI4-Lite has them, the values are ignored.
// writes take aw and w together (ready goes up once both are valid), reads
// answer one clock after the address is taken so CAP_DATA can come out of
// block ram. ready and valid all stay low during reset.
//
// this whole block is on the 60 MHz register clock, the ddc is on 100 MHz.
// cfg_cdc carries the settings over. cfg_busy holds off new writes while it
// does, because the settings can't move during that.

`timescale 1ns / 1ps

module ddc_regs (
    input  logic        clk,
    input  logic        rst,

    input  logic [4:0]  s_axi_awaddr,
    input  logic [2:0]  s_axi_awprot,
    input  logic        s_axi_awvalid,
    output logic        s_axi_awready,
    input  logic [31:0] s_axi_wdata,
    input  logic [3:0]  s_axi_wstrb,
    input  logic        s_axi_wvalid,
    output logic        s_axi_wready,
    output logic [1:0]  s_axi_bresp,
    output logic        s_axi_bvalid,
    input  logic        s_axi_bready,
    input  logic [4:0]  s_axi_araddr,
    input  logic [2:0]  s_axi_arprot,
    input  logic        s_axi_arvalid,
    output logic        s_axi_arready,
    output logic [31:0] s_axi_rdata,
    output logic [1:0]  s_axi_rresp,
    output logic        s_axi_rvalid,
    input  logic        s_axi_rready,

    output logic        cfg_send,     // one clock pulse, settings are ready to go
    input  logic        cfg_busy,
    output logic        clear,        // CLEAR from the last CTRL write
    output logic        src_en,
    output logic        src_adc,
    output logic        fm,
    output logic [31:0] nco_inc,
    output logic [2:0]  log2r,
    output logic [31:0] src_inc_a,
    output logic [31:0] src_inc_b,

    input  logic [12:0] cap_count,
    input  logic        cap_empty,
    input  logic [31:0] cap_dout,
    output logic        cap_rd
);

    localparam logic [31:0] ID = 32'hDDC0_0400;

    logic       wr, rd_pend, rd_was_cap, bvalid, rvalid;
    logic [4:0] rd_addr;

    assign s_axi_bresp = 2'b00;
    assign s_axi_rresp = 2'b00;

    // the reset is synchronous, so without !rst a waiting response would stay up
    // until the next clock edge. AXI wants valid low the whole time
    assign s_axi_bvalid = bvalid && !rst;
    assign s_axi_rvalid = rvalid && !rst;

    // write: take both channels in the same clock
    assign s_axi_awready = s_axi_awvalid && s_axi_wvalid && !bvalid && !cfg_busy && !rst;
    assign s_axi_wready  = s_axi_awready;
    assign wr            = s_axi_awready;

    // read: one at a time
    assign s_axi_arready = !rd_pend && !rvalid && !rst;
    assign cap_rd        = s_axi_arvalid && s_axi_arready && (s_axi_araddr[4:2] == 3'd7);

    always_ff @(posedge clk) begin
        if (rst) begin
            cfg_send     <= 1'b0;
            clear        <= 1'b0;
            src_en       <= 1'b0;
            src_adc      <= 1'b0;
            fm           <= 1'b0;
            nco_inc      <= '0;
            log2r        <= 3'd5;
            src_inc_a    <= '0;
            src_inc_b    <= '0;
            bvalid       <= 1'b0;
            rvalid       <= 1'b0;
            s_axi_rdata  <= '0;
            rd_pend      <= 1'b0;
            rd_was_cap   <= 1'b0;
            rd_addr      <= '0;
        end else begin
            cfg_send <= 1'b0;

            if (wr) begin
                case (s_axi_awaddr[4:2])
                    3'd1: begin
                        clear    <= s_axi_wdata[0];
                        src_en   <= s_axi_wdata[1];
                        src_adc  <= s_axi_wdata[2];
                        fm       <= s_axi_wdata[3];
                        cfg_send <= 1'b1;
                    end
                    3'd2: nco_inc <= s_axi_wdata;
                    3'd3: if (s_axi_wdata >= 4 && s_axi_wdata <= 6) log2r <= s_axi_wdata[2:0];
                    3'd4: src_inc_a <= s_axi_wdata;
                    3'd5: src_inc_b <= s_axi_wdata;
                    default: ;
                endcase
                bvalid <= 1'b1;
            end else if (s_axi_bready) begin
                bvalid <= 1'b0;
            end

            if (s_axi_arvalid && s_axi_arready) begin
                rd_pend    <= 1'b1;
                rd_addr    <= s_axi_araddr;
                rd_was_cap <= !cap_empty;
            end

            if (rd_pend) begin
                rd_pend <= 1'b0;
                rvalid  <= 1'b1;
                case (rd_addr[4:2])
                    3'd0: s_axi_rdata <= ID;
                    3'd1: s_axi_rdata <= {28'd0, fm, src_adc, src_en, 1'b0};
                    3'd2: s_axi_rdata <= nco_inc;
                    3'd3: s_axi_rdata <= {29'd0, log2r};
                    3'd4: s_axi_rdata <= src_inc_a;
                    3'd5: s_axi_rdata <= src_inc_b;
                    3'd6: s_axi_rdata <= {19'd0, cap_count};
                    3'd7: s_axi_rdata <= rd_was_cap ? cap_dout : 32'd0;
                endcase
            end else if (rvalid && s_axi_rready) begin
                rvalid <= 1'b0;
            end
        end
    end

endmodule
