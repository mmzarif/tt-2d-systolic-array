// sfu.v -- one column of the special function unit.
// Per-column 16-bit accumulator. Ops (applied when the column emits a valid psum):
//   00 LOAD  : acc = psum
//   01 ADD   : acc = acc + psum           (Part 1: sum the nine kernel passes)
//   10 SHADD : acc = (acc << 4) + psum    (Part 2: Y0 = 16*(W*X_hi) + W*X_lo)
//   11 HOLD  : acc unchanged
// The relu bit is stored with the result and applied on readout.
`default_nettype none

module sfu #(
    parameter PW = 11
) (
    input  wire                 clk,
    input  wire                 rst,
    input  wire                 step,
    input  wire                 valid,
    input  wire signed [PW-1:0] psum,
    input  wire [1:0]           op,
    input  wire                 relu,
    output wire [15:0]          out,
    output reg                  upd
);
    reg signed [15:0] acc;
    reg               relu_q;
    wire signed [15:0] p = {{(16-PW){psum[PW-1]}}, psum};

    always @(posedge clk) begin
        if (rst) begin
            acc    <= 16'sd0;
            relu_q <= 1'b0;
            upd    <= 1'b0;
        end else if (step) begin
            upd <= valid;
            if (valid) begin
                relu_q <= relu;
                case (op)
                    2'b00: acc <= p;
                    2'b01: acc <= acc + p;
                    2'b10: acc <= (acc <<< 4) + p;
                    default: ;
                endcase
            end
        end
    end

    assign out = (relu_q && acc[15]) ? 16'd0 : acc;
endmodule
