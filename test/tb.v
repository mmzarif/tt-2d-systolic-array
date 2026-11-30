`default_nettype none
`timescale 1ns / 1ps

/* Testbench wrapper used by cocotb (test.py). */
module tb ();

  initial begin
    $dumpfile("tb.fst");
    $dumpvars(0, tb);
    #1;
  end

  reg clk;
  reg rst_n;
  reg ena;
  reg [7:0] ui_in;
  reg [7:0] uio_in;
  wire [7:0] uo_out;
  wire [7:0] uio_out;
  wire [7:0] uio_oe;
`ifdef GL_TEST
  wire VPWR = 1'b1;
  wire VGND = 1'b0;
`endif

`ifdef GL_TEST
  tt_um_zarif_systolic user_project (
      .VPWR(VPWR),
      .VGND(VGND),
`elsif ARRAY_ROWS
  // RTL sweeps: make ROWS=8 COLS=8 ZERO_GATE=0
  tt_um_zarif_systolic #(
      .ROWS(`ARRAY_ROWS),
      .COLS(`ARRAY_COLS),
      .ZERO_GATE(`ARRAY_ZG)
  ) user_project (
`else
  tt_um_zarif_systolic user_project (
`endif
      .ui_in  (ui_in),
      .uo_out (uo_out),
      .uio_in (uio_in),
      .uio_out(uio_out),
      .uio_oe (uio_oe),
      .ena    (ena),
      .clk    (clk),
      .rst_n  (rst_n)
  );

endmodule
