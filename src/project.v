/*
 * tt_um_zarif_systolic -- Tiny Tapeout (SKY130) version of the ECE 284
 * VGG16 weight-stationary systolic-array accelerator.
 *
 * Kept from the FPGA design: weight-stationary ROWSxCOLS array of 4-bit
 * MACs, psums flowing south, per-row skewed west edge (L0 reads row r r cycles
 * late), weight load by "first word sticks", zero-gating PEs, signed mode for
 * Part 2, and a per-column SFU with accumulate / shift-add / ReLU.
 *
 * Dropped (does not fit / not routable through 24 pins): the xmem, pmem and ymem
 * SRAMs and the 64-deep L0/OFIFO FIFOs. Just as core_tb.v did, the host is the
 * controller and also plays the SRAMs: it writes one vector, steps the array,
 * and reads the accumulators back over the 8-bit bus.
 *
 * Command bus (uio_in[2:0] = opcode, uio_in[7:3] = argument):
 *   0 NOP
 *   1 WRX   xbuf byte[arg] <= ui_in   (byte k = rows 2k (lo nibble), 2k+1 (hi))
 *   2 STEP  push xbuf into the array, advance everything by one step.
 *           ui_in = {1'b0, clr, relu, op[1:0], signed, load, valid}
 *           clr marks the first word of a new weight load (travels with it)
 *   4 RD    uo_out <= byte arg of the result space (next cycle):
 *           arg = 2c / 2c+1 -> column c result [7:0] / [15:8]
 *           arg = 30        -> {COLS-1, ROWS-1}
 *           arg = 31        -> {6'b0, last column updated, column 0 updated}
 */
`default_nettype none

module tt_um_zarif_systolic #(
    parameter ROWS      = 7,    // input channels per pass  (8 on the FPGA)
    parameter COLS      = 4,    // output channels per pass (8 on the FPGA)
    parameter ZERO_GATE = 1
) (
    input  wire [7:0] ui_in,
    output wire [7:0] uo_out,
    input  wire [7:0] uio_in,
    output wire [7:0] uio_out,
    output wire [7:0] uio_oe,
    input  wire       ena,
    input  wire       clk,
    input  wire       rst_n
);
    localparam PW = 8 + $clog2(ROWS);
    localparam NB = (ROWS + 1) / 2;   // bytes per activation vector
    localparam integer IDC = COLS - 1;
    localparam integer IDR = ROWS - 1;
    localparam [7:0]   ID  = {IDC[3:0], IDR[3:0]};

    assign uio_out = 8'h00;
    assign uio_oe  = 8'h00;           // all uio pins are command inputs

    wire       rst = ~rst_n;
    wire [2:0] opc = uio_in[2:0];
    wire [4:0] arg = uio_in[7:3];

    wire cmd_wrx  = (opc == 3'd1);
    wire step     = (opc == 3'd2);
    wire cmd_rd   = (opc == 3'd4);

    // ------------------------------------------------------------------
    // activation / weight word buffer (stands in for xmem -> L0)
    // ------------------------------------------------------------------
    reg [8*NB-1:0] xbuf;
    integer i;
    always @(posedge clk) begin
        if (cmd_wrx)
            for (i = 0; i < NB; i = i + 1)
                if (arg == i[4:0]) xbuf[8*i +: 8] <= ui_in;
    end

    // instruction for this step: {clr, relu, op[1:0], sg, ld, v}
    wire [6:0] ins = ui_in[6:0];

    // ------------------------------------------------------------------
    // skew: row r sees its nibble and the instruction r steps late
    // ------------------------------------------------------------------
    wire [4*ROWS-1:0] a_w;
    wire [ROWS-1:0]   z_w, v_w, ld_w, sg_w;
    wire [ROWS-1:0]   clr_w;
    wire [6:0]        ins_row [0:ROWS-1];

    assign ins_row[0] = ins;

    genvar r, k, c;
    generate
        if (ROWS > 1) begin : g_ins_dly
            reg [6:0] ins_d [1:ROWS-1];
            for (k = 1; k < ROWS; k = k + 1) begin : g_k
                wire [6:0] prev;
                if (k == 1) begin : g_first
                    assign prev = ins;
                end else begin : g_next
                    assign prev = ins_d[k-1];
                end
                always @(posedge clk) begin
                    if (rst) ins_d[k] <= 7'd0;
                    else if (step) ins_d[k] <= prev;
                end
                assign ins_row[k] = ins_d[k];
            end
        end

        for (r = 0; r < ROWS; r = r + 1) begin : g_skew
            wire [3:0] nib = xbuf[4*r +: 4];
            if (r == 0) begin : g_r0
                assign a_w[3:0] = nib;
            end else begin : g_rn
                reg [3:0] d [1:r];
                for (k = 1; k <= r; k = k + 1) begin : g_d
                    wire [3:0] prev;
                    if (k == 1) begin : g_first
                        assign prev = nib;
                    end else begin : g_next
                        assign prev = d[k-1];
                    end
                    always @(posedge clk)
                        if (step) d[k] <= prev;
                end
                assign a_w[4*r +: 4] = d[r];
            end
            assign z_w[r]  = (a_w[4*r +: 4] == 4'd0);
            assign v_w[r]  = ins_row[r][0];
            assign ld_w[r] = ins_row[r][1];
            assign sg_w[r] = ins_row[r][2];
            assign clr_w[r] = ins_row[r][6];
        end
    endgenerate

    // ------------------------------------------------------------------
    // the array
    // ------------------------------------------------------------------
    wire [PW*COLS-1:0] psum;
    wire [COLS-1:0]    valid;

    mac_array #(.ROWS(ROWS), .COLS(COLS), .PW(PW), .ZERO_GATE(ZERO_GATE)) u_array (
        .clk(clk), .rst(rst), .step(step),
        .a_w(a_w), .z_w(z_w), .v_w(v_w), .ld_w(ld_w), .sg_w(sg_w), .clr_w(clr_w),
        .psum(psum), .valid(valid)
    );

    // ------------------------------------------------------------------
    // SFU op travels along the bottom row, in step with the data, so each
    // column applies the op of the vector it is emitting (absorbs the skew
    // the same way the OFIFO valid bits did).
    // ------------------------------------------------------------------
    reg  [2:0]  sop [0:COLS-1];   // {relu, op}
    wire [16*COLS-1:0] res;
    wire [COLS-1:0] upd;

    generate
        for (c = 0; c < COLS; c = c + 1) begin : g_sfu
            wire [2:0] prev;
            if (c == 0) begin : g_first
                assign prev = ins_row[ROWS-1][5:3];
            end else begin : g_next
                assign prev = sop[c-1];
            end
            always @(posedge clk)
                if (step) sop[c] <= prev;

            sfu #(.PW(PW)) u_sfu (
                .clk(clk), .rst(rst), .step(step),
                .valid(valid[c]),
                .psum(psum[PW*c +: PW]),
                .op(sop[c][1:0]),
                .relu(sop[c][2]),
                .out(res[16*c +: 16]),
                .upd(upd[c])
            );
        end
    endgenerate

    // ------------------------------------------------------------------
    // readout
    // ------------------------------------------------------------------
    reg [7:0] rd_q;
    reg [7:0] rd_mux;
    integer j;
    /* verilator lint_off WIDTHEXPAND */
    always @(*) begin
        rd_mux = 8'h00;
        for (j = 0; j < COLS; j = j + 1) begin
            if (arg == 2*j)     rd_mux = res[16*j +: 8];
            if (arg == 2*j + 1) rd_mux = res[16*j+8 +: 8];
        end
        if (arg == 5'd30) rd_mux = ID;
        if (arg == 5'd31) rd_mux = {6'd0, upd[COLS-1], upd[0]};
    end
    /* verilator lint_on WIDTHEXPAND */

    always @(posedge clk) begin
        if (rst)         rd_q <= 8'h00;
        else if (cmd_rd) rd_q <= rd_mux;
    end
    assign uo_out = rd_q;

    wire _unused = &{ena, 1'b0};
endmodule
