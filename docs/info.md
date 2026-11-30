## How it works

This is the Tiny Tapeout (SKY130) version of our ECE 284 VGG16 accelerator. The FPGA
design is an 8x8 weight-stationary systolic array that computes one 4-bit
quantized VGG16 layer (features[27], 8 -> 8 channels, 3x3, pad 1) bit-exactly. This chip
keeps the same datapath at a smaller scale:

- **8x3 array of PEs** (`mac_tile.v`). PE(r,c) stores the weight W[c][r]. Activations move
  east and partial sums move south. Each PE outputs `c_q + a_q * b_q`, a 4-bit (unsigned or
  signed) activation times a 4-bit signed weight. Psum widths grow down the column
  (8 bits in the top row, 11 bits at the bottom). All 8 input channels of features[27] fit
  in one pass, so each column produces the same 8-term dot product as on the FPGA.
- **Weight load by "first word sticks"**: while the `load` bit is set, each PE keeps the
  first valid word it sees and forwards the rest east. The first word of a new load carries
  `clr`. That bit travels through the array with the data and re-arms each PE it passes,
  so a new weight load can follow data with no drain cycles.
- **Skewed west edge**: row r sees its nibble and its instruction bits r steps late. This
  is the L0 skew from the FPGA design, built from shift registers instead of 64-deep FIFOs.
- **Zero-gating PEs**: a zero activation is not latched. Only a 1-bit zero flag moves east,
  and a zero operand bypasses the multiplier. On the FPGA this cost power, but it is the
  ASIC case our report said could pay off.
- **SFU per column** (`sfu.v`): a 16-bit accumulator with ops LOAD, ADD (sum the kernel
  passes), SHADD (`acc<<4 + psum`, the Part 2 `Y0 = 16*W*X_hi + W*X_lo`) and HOLD, plus
  ReLU on readout. The op travels along the bottom row in step with the data, so each
  column applies the right op despite the skew. On the FPGA, the OFIFO valid bits
  absorbed this skew.

The SRAMs (xmem / pmem / ymem) and the deep FIFOs do not fit, so the host plays their
role, as `core_tb.v` did on the FPGA. The host writes one vector, steps the array, and
reads back the accumulators. Every register advances only on a STEP command.

### Command bus

`uio_in[2:0]` = opcode, `uio_in[7:3]` = arg, `ui_in` = data. All `uio` pins are inputs.

| opcode | name | action |
|---|---|---|
| 0 | NOP  | nothing |
| 1 | WRX  | `xbuf[arg] <= ui_in`: byte k holds rows 2k (low nibble) and 2k+1 (high nibble) |
| 2 | STEP | push `xbuf` into the array and advance one step. `ui_in = {0, clr, relu, op[1:0], signed, load, valid}` |
| 4 | RD   | next cycle `uo_out` = result byte `arg`: `2c` / `2c+1` = column c bits [7:0] / [15:8]; 30 = `{COLS-1, ROWS-1}`; 31 = `{0, last column updated, column 0 updated}` |

Timing: if a vector is pushed by STEP number s, column c's accumulator holds its result
after STEP number `s + ROWS + c`. Push bubbles (`valid=0`) to drain.

### Typical sequences

- **Load weights**: for c = 0..3, WRX the word `W[c][0..3]`, then STEP with `valid=1, load=1`,
  and `clr=1` on c = 0.
- **One kernel pass** (Part 1): STEP each input vector with `valid=1, op=LOAD`, and read the
  psums.
- **Whole 3x3 conv + ReLU in the SFU**: for each output pixel, for each kernel position
  (and, on arrays with fewer than 8 rows, each input-channel block), load the weight tile and push the matching input
  vector. The first pass uses `op=LOAD`, the rest `op=ADD`, and the last one sets `relu=1`.
  The host skips all-zero weight tiles, which gives the pass-skipping pruning from the
  FPGA project.
- **Part 2 differential frames**: push X0_hi (`signed=1, op=LOAD`), then X0_lo
  (`signed=0, op=SHADD`) to get Y0 = W*X0. Then push each dXi (`signed=1, op=LOAD`) and
  add Y0 on the host.

## How to test

From `test/`, run `make`. The cocotb test drives the command bus and checks every
accumulator after every step against a bit-exact Python model. Tests cover streaming
matrix-vector products, back-to-back weight reloads, the full 8->8 channel 3x3 conv
layer with ReLU (3 output channels per pass on the 8x3 array, with one pruned kernel position), and the Part 2
hi/lo + delta flow. `make ROWS=8 COLS=8 ZERO_GATE=0` simulates other array sizes.

On the board: drive `uio[2:0]` and `uio[7:3]` and `ui_in` from the RP2040, pulse the
clock, and read `uo_out`.

## External hardware

None. Use a microcontroller (for example the RP2040 on the TT demo board) as the host.
