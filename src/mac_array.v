// mac_array.v -- ROWS x COLS weight-stationary systolic array.
// Row r = input channel r, column c = output channel c, PE(r,c) holds W[c][r].
`default_nettype none

module mac_array #(
    parameter ROWS      = 8,
    parameter COLS      = 8,
    parameter PW        = 11,
    parameter ZERO_GATE = 1
) (
    input  wire                 clk,
    input  wire                 rst,
    input  wire                 step,
    // west edge, one lane per row (already skewed)
    input  wire [4*ROWS-1:0]    a_w,
    input  wire [ROWS-1:0]      z_w,
    input  wire [ROWS-1:0]      v_w,
    input  wire [ROWS-1:0]      ld_w,
    input  wire [ROWS-1:0]      sg_w,
    input  wire [ROWS-1:0]      clr_w,
    // south edge
    output wire [PW*COLS-1:0]   psum,
    output wire [COLS-1:0]      valid
);
    // horizontal nets: (ROWS) x (COLS+1)
    wire [3:0]    a_h  [0:ROWS-1][0:COLS];
    wire          z_h  [0:ROWS-1][0:COLS];
    wire          v_h  [0:ROWS-1][0:COLS];
    wire          ld_h [0:ROWS-1][0:COLS];
    wire          sg_h [0:ROWS-1][0:COLS];
    wire          cl_h [0:ROWS-1][0:COLS];
    // vertical nets: (ROWS+1) x COLS
    wire [PW-1:0] c_v  [0:ROWS][0:COLS-1];
    wire          x_v  [0:ROWS-1][0:COLS-1];

    genvar r, c;
    generate
        for (r = 0; r < ROWS; r = r + 1) begin : g_w
            assign a_h [r][0] = a_w[4*r +: 4];
            assign z_h [r][0] = z_w[r];
            assign v_h [r][0] = v_w[r];
            assign ld_h[r][0] = ld_w[r];
            assign sg_h[r][0] = sg_w[r];
            assign cl_h[r][0] = clr_w[r];
        end
        for (c = 0; c < COLS; c = c + 1) begin : g_n
            assign c_v[0][c] = {PW{1'b0}};
            assign psum[PW*c +: PW] = c_v[ROWS][c];
            assign valid[c] = x_v[ROWS-1][c];
        end
        for (r = 0; r < ROWS; r = r + 1) begin : g_row
            for (c = 0; c < COLS; c = c + 1) begin : g_col
                localparam integer OW = 8 + $clog2(r + 1);
                localparam integer IW = (r == 0) ? 0 : 8 + $clog2(r);
                mac_tile #(.PW(PW), .IW(IW), .OW(OW), .ZERO_GATE(ZERO_GATE)) u_pe (
                    .clk(clk), .rst(rst), .step(step),
                    .a_in (a_h [r][c]),   .a_out (a_h [r][c+1]),
                    .z_in (z_h [r][c]),   .z_out (z_h [r][c+1]),
                    .v_in (v_h [r][c]),   .v_out (v_h [r][c+1]),
                    .ld_in(ld_h[r][c]),   .ld_out(ld_h[r][c+1]),
                    .sg_in(sg_h[r][c]),   .sg_out(sg_h[r][c+1]),
                    .clr_in(cl_h[r][c]),  .clr_out(cl_h[r][c+1]),
                    .c_in (c_v[r][c]),    .c_out (c_v[r+1][c]),
                    .x_out(x_v[r][c])
                );
            end
        end
    endgenerate
endmodule
