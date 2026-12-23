// serial -> AXI4-Lite master, so the pc can poke the register block.
// two commands, strictly request/response:
//
//   'W' addr d3 d2 d1 d0   write a 32 bit word (msb byte first). answers 'k'
//   'R' addr               read a 32 bit word, answers d3 d2 d1 d0
//
// anything else in the command slot is ignored, so line noise can't wedge it.
// the host has to wait for each answer before sending the next command.

`timescale 1ns / 1ps

module uart_axil_bridge (
    input  logic        clk,
    input  logic        rst,

    input  logic [7:0]  rx_data,
    input  logic        rx_valid,
    output logic [7:0]  tx_data,
    output logic        tx_send,
    input  logic        tx_busy,

    output logic [4:0]  m_axi_awaddr,
    output logic [2:0]  m_axi_awprot,
    output logic        m_axi_awvalid,
    input  logic        m_axi_awready,
    output logic [31:0] m_axi_wdata,
    output logic [3:0]  m_axi_wstrb,
    output logic        m_axi_wvalid,
    input  logic        m_axi_wready,
    input  logic [1:0]  m_axi_bresp,
    input  logic        m_axi_bvalid,
    output logic        m_axi_bready,
    output logic [4:0]  m_axi_araddr,
    output logic [2:0]  m_axi_arprot,
    output logic        m_axi_arvalid,
    input  logic        m_axi_arready,
    input  logic [31:0] m_axi_rdata,
    input  logic [1:0]  m_axi_rresp,
    input  logic        m_axi_rvalid,
    output logic        m_axi_rready
);

    typedef enum logic [2:0] {
        S_CMD, S_ADDR, S_DATA, S_WRITE, S_READ, S_SEND, S_SENDWAIT
    } state_e;
    state_e st;

    logic        is_write;
    logic [1:0]  nbytes;      // byte counter for data in / data out
    logic [31:0] word;
    logic [7:0]  addr;
    logic        awvalid, wvalid, arvalid;

    assign m_axi_awaddr = addr[4:0];
    assign m_axi_araddr = addr[4:0];
    assign m_axi_wdata  = word;
    assign m_axi_wstrb  = 4'hf;
    assign m_axi_bready = 1'b1;
    assign m_axi_rready = 1'b1;
    assign m_axi_awprot = 3'b010;    // plain data access, not secure
    assign m_axi_arprot = 3'b010;

    // no requests during reset, AXI wants valid low the whole time
    assign m_axi_awvalid = awvalid && !rst;
    assign m_axi_wvalid  = wvalid  && !rst;
    assign m_axi_arvalid = arvalid && !rst;

    always_ff @(posedge clk) begin
        if (rst) begin
            st       <= S_CMD;
            is_write <= 1'b0;
            nbytes   <= '0;
            word     <= '0;
            addr     <= '0;
            awvalid  <= 1'b0;
            wvalid   <= 1'b0;
            arvalid  <= 1'b0;
            tx_send  <= 1'b0;
            tx_data  <= '0;
        end else begin
            tx_send <= 1'b0;

            case (st)
                S_CMD: if (rx_valid) begin
                    if (rx_data == "W") begin
                        is_write <= 1'b1;
                        st       <= S_ADDR;
                    end else if (rx_data == "R") begin
                        is_write <= 1'b0;
                        st       <= S_ADDR;
                    end
                end

                S_ADDR: if (rx_valid) begin
                    addr   <= rx_data;
                    nbytes <= '0;
                    if (is_write) begin
                        st <= S_DATA;
                    end else begin
                        arvalid <= 1'b1;
                        st      <= S_READ;
                    end
                end

                S_DATA: if (rx_valid) begin
                    word   <= {word[23:0], rx_data};
                    nbytes <= nbytes + 2'd1;
                    if (nbytes == 2'd3) begin
                        awvalid <= 1'b1;
                        wvalid  <= 1'b1;
                        st      <= S_WRITE;
                    end
                end

                S_WRITE: begin
                    if (m_axi_awready) awvalid <= 1'b0;
                    if (m_axi_wready)  wvalid  <= 1'b0;
                    if (m_axi_bvalid) begin
                        word   <= {"k", 24'd0};
                        nbytes <= 2'd3;          // send just one byte
                        st     <= S_SEND;
                    end
                end

                S_READ: begin
                    if (m_axi_arready) arvalid <= 1'b0;
                    if (m_axi_rvalid) begin
                        word   <= m_axi_rdata;
                        nbytes <= 2'd0;
                        st     <= S_SEND;
                    end
                end

                // send word[31:24], shift, until the counter wraps past 3
                S_SEND: if (!tx_busy) begin
                    tx_data <= word[31:24];
                    tx_send <= 1'b1;
                    word    <= {word[23:0], 8'd0};
                    st      <= S_SENDWAIT;
                end

                // give tx a clock to raise busy before looking at it again
                S_SENDWAIT: begin
                    nbytes <= nbytes + 2'd1;
                    st     <= (nbytes == 2'd3) ? S_CMD : S_SEND;
                end

                default: st <= S_CMD;
            endcase
        end
    end

endmodule
