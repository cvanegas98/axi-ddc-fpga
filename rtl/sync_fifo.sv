// plain synchronous fifo for the capture buffer. ram is written/read with
// registered reads so vivado puts it in BRAM (4096 x 32 = 4 BRAM36).
// dout shows up the clock after rd_en. count is how many are in it.

`timescale 1ns / 1ps

module sync_fifo #(
    parameter int W     = 32,
    parameter int DEPTH = 4096,
    localparam int AW   = $clog2(DEPTH)
) (
    input  logic          clk,
    input  logic          rst,
    input  logic          wr_en,
    input  logic [W-1:0]  din,
    output logic          full,
    input  logic          rd_en,
    output logic [W-1:0]  dout,
    output logic          empty,
    output logic [AW:0]   count
);

    logic [W-1:0]  mem [0:DEPTH-1];
    logic [AW-1:0] wp, rp;
    logic          do_wr, do_rd;

    assign full  = (count == (AW+1)'(DEPTH));
    assign empty = (count == 0);
    assign do_wr = wr_en && !full;
    assign do_rd = rd_en && !empty;

    always_ff @(posedge clk) begin
        if (do_wr) mem[wp] <= din;
        if (do_rd) dout <= mem[rp];
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            wp    <= '0;
            rp    <= '0;
            count <= '0;
        end else begin
            if (do_wr) wp <= wp + 1'b1;
            if (do_rd) rp <= rp + 1'b1;
            if (do_wr && !do_rd)      count <= count + 1'b1;
            else if (do_rd && !do_wr) count <= count - 1'b1;
        end
    end

endmodule
