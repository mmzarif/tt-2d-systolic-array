// mac_tile.v -- one processing element (PE) of the weight-stationary array.
//
// Same behaviour as the FPGA mac_tile.v described in the study guide:
//   * activation arrives from the west, is latched in a_q and forwarded east
//   * psum arrives from the north, is latched in c_q
//   * south output = c_q + a_q * b_q (combinational), so the next row latches
//     it on the following step
//   * weight load: while `ld` is set, the first valid word a PE sees is kept in
//     b_q and is NOT forwarded (valid cleared), later words pass east
//   * `clr` travels in the lane like the instruction bits on the FPGA. It marks
//     the first word of a new load and re-arms ("not loaded") each PE it passes,
//     so a new load can follow old data with no drain cycles
//   * act_signed (`sg`) sign-extends the 4-bit activation (Part 2), otherwise it
//     is zero-extended (Part 1, unsigned ReLU outputs)
//   * ZERO_GATE=1: a zero activation is not latched (a_q holds, only the 1-bit
//     zero flag z travels east) and a zero activation or weight bypasses the
//     multiplier (operand isolation)
//
// Everything only advances when `step` is high: the Tiny Tapeout I/O cannot
// feed a 32-bit vector every clock, so the host steps the array once per vector.
`default_nettype none

module mac_tile #(
    parameter PW        = 11,   // psum bus width
    parameter IW        = 0,    // bits of c_in actually used (0 = top row, no psum in)
    parameter OW        = 8,    // bits needed for this row's psum out
    parameter ZERO_GATE = 1
) (
    input  wire                 clk,
    input  wire                 rst,
    input  wire                 step,
    // west -> east activation lane
    input  wire [3:0]           a_in,
    input  wire                 z_in,      // a_in is zero
    input  wire                 v_in,      // valid
    input  wire                 ld_in,     // weight-load instruction
    input  wire                 sg_in,     // signed activation
    input  wire                 clr_in,    // re-arm weight capture (new load)
    output wire [3:0]           a_out,
    output wire                 z_out,
    output wire                 v_out,
    output wire                 ld_out,
    output wire                 sg_out,
    output wire                 clr_out,
    // north -> south psum lane
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire signed [PW-1:0] c_in,      // only the low IW bits are used
    /* verilator lint_on UNUSEDSIGNAL */
    output wire signed [PW-1:0] c_out,
    output wire                 x_out      // this PE executed a valid vector
);
    reg [3:0]           a_q;
    reg                 z_q, v_q, ld_q, sg_q, clr_q;
    reg signed [3:0]    b_q;
    reg                 loaded;

    localparam ZG = (ZERO_GATE != 0);

    wire capture = v_in & ld_in & (~loaded | clr_in);

    always @(posedge clk) begin
        if (rst) begin
            v_q    <= 1'b0;
            ld_q   <= 1'b0;
            clr_q  <= 1'b0;
            loaded <= 1'b0;
            z_q    <= 1'b1;
        end else begin
            if (step) begin
                v_q  <= v_in & ~capture;
                ld_q <= ld_in;
                clr_q <= clr_in;
                sg_q <= sg_in;
                z_q  <= z_in;
                if (!(ZG && z_in))
                    a_q <= a_in;
                if (capture) begin
                    b_q    <= z_in ? 4'sd0 : a_in;
                    loaded <= 1'b1;
                end else if (clr_in) begin
                    loaded <= 1'b0;
                end
            end
        end
    end

    // 5-bit signed activation x 4-bit signed weight
    wire signed [4:0] a_ext = {sg_q & a_q[3], a_q};
    wire              exec  = v_q & ~ld_q;
    wire              zero  = ZG & (z_q | (b_q == 4'sd0));
    wire signed [4:0] a_op  = zero ? 5'sd0 : a_ext;
    wire signed [3:0] b_op  = zero ? 4'sd0 : b_q;
    wire signed [8:0] prod  = a_op * b_op;

    wire signed [PW-1:0] add = exec ? {{(PW-9){prod[8]}}, prod} : {PW{1'b0}};
    wire signed [PW-1:0] sum;
    generate
        if (IW == 0) begin : g_top
            // top row: nothing comes from the north
            assign sum = add;
        end else begin : g_mid
            reg signed [IW-1:0] c_q;
            always @(posedge clk)
                if (step) c_q <= c_in[IW-1:0];
            assign sum = {{(PW-IW){c_q[IW-1]}}, c_q} + add;
        end
    endgenerate

    // psum widths grow down the column (8 + log2(rows so far)): only OW bits are
    // kept in this row, then sign-extended back onto the PW-bit bus
    /* verilator lint_off UNUSEDSIGNAL */
    wire signed [PW-1:0] sum_used = sum;
    /* verilator lint_on UNUSEDSIGNAL */
    assign c_out  = {{(PW-OW){sum_used[OW-1]}}, sum_used[OW-1:0]};
    assign x_out  = exec;
    assign a_out  = a_q;
    assign z_out  = z_q;
    assign v_out  = v_q;
    assign ld_out = ld_q;
    assign sg_out = sg_q;
    assign clr_out = clr_q;
endmodule
