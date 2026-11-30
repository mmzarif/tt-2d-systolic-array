![](../../workflows/gds/badge.svg) ![](../../workflows/docs/badge.svg) ![](../../workflows/test/badge.svg) ![](../../workflows/fpga/badge.svg)

# Tiny Tapeout port of the VGG16 systolic-array accelerator (SKY130)

This is an ASIC version of the ECE 284 project (NickJiEE/VGG16-Systolic-FPGA, branch
`Zarif`), sized for Tiny Tapeout on the SKY130 PDK. The design details are in
[docs/info.md](docs/info.md).

```
src/project.v    tt_um_zarif_systolic: command bus, vector buffer, row skew, SFU op line, readout
src/mac_array.v  ROWS x COLS array of PEs
src/mac_tile.v   PE: weight-stationary 4b x 4b MAC, zero-gating, signed mode, travelling clr
src/sfu.v        per-column accumulator: LOAD / ADD / SHADD / HOLD, ReLU on readout
test/            cocotb testbench with a bit-exact Python model
src/config.json  LibreLane config (template default, except PL_TARGET_DENSITY_PCT = 75)
info.yaml        Tiny Tapeout metadata (tiles: 2x2)
.github/         Tiny Tapeout workflows: gds, test, docs, fpga (from ttsky-verilog-template)
```

This folder is a complete Tiny Tapeout repository, built from the official
[ttsky-verilog-template](https://github.com/TinyTapeout/ttsky-verilog-template).

## What changed from the FPGA design

| FPGA (corelet + core) | Tiny Tapeout |
|---|---|
| 8x8 PEs | 8x3 PEs by default: all 8 input channels, 3 output channels per pass (the `ROWS`/`COLS` parameters still build 8x8) |
| xmem / pmem / ymem SRAMs | removed. The host stores data, as `core_tb.v` already did |
| L0: 8 x 64-deep FIFOs with skewed reads | 8-bit vector buffer plus a triangle of skew registers |
| OFIFO: 8 x 64-deep FIFOs that absorb column skew | SFU op travels along the bottom row, so each column updates at its own skewed time |
| PE "weight loaded" flags cleared by reset | `clr` bit travels with the first weight word, so reloads need no reset and no drain |
| 37/54-bit instruction every cycle | 8-bit data + 8-bit command bus. The array advances one step per STEP command |
| 16-bit psums | 8 to 10-bit psums (growing down the column); 16-bit accumulator in the SFU |
| SFU reads pmem to accumulate kernel passes | SFU accumulates consecutive passes (LOAD, then ADD...; ReLU on the last) |

The 8x8 weight tile of features[27] runs as 3 column blocks (3 + 3 + 2 output channels).
Each column still computes the full 8-input-channel dot product, and the SFU sums the 9
kernel positions. The testbench runs the full
8->8-channel layer this way and matches an independent integer conv+ReLU on all 128
outputs.

## How many tiles?

These are post-synthesis SKY130 `sky130_fd_sc_hd` cell areas. Synthesis used yosys with
`abc -liberty` and excluded the lpflow cells. Utilization = cell area / tile die area.
Place and route adds tap cells, buffers and the clock tree. Tiny Tapeout designs route
reliably below about 60-65%.

| Array | Cell area | Flip-flops | 2x2 (4 tiles) | 3x2 (6) | 4x2 (8) | 6x2 (12) | 8x2 (16) |
|---|---|---|---|---|---|---|---|
| **8x8 (FPGA size)** | 112,000 um^2 | 1,706 | 148% ✗ | 98% ✗ | 73% (risky) | **48% ✓** | 36% ✓ |
| 8x4 | 59,000 | 954 | 78% ✗ | 51% ✓ | 38% | | |
| **8x3 (default)** | **45,900** | **766** | **61% (tight)** | 40% | | | |
| 6x4 | 44,600 | | 59% (tight) | | | | |
| 8x2 | 32,800 | 578 | 43% ✓ | | | | |
| 4x4 (fallback) | 30,400 | 458 | 40% ✓ | | | | |

Tile die sizes used: 1x1 = 161 x 111.52 um, 2x2 = 334.88 x 225.76 um, 4x2 = 682.64 x 225.76 um,
6x2 = 1030.4 x 225.76 um, 8x2 = 1378.16 x 225.76 um.

- The full 8x8 array needs about **12 tiles (6x2)** to be safe. 8 tiles (4x2) might just
  close.
- With **4 tiles (2x2)**, this repo uses 8x3, which is tight (about 61% before place and
  route). If the GDS action fails on placement or routing, the fallback is 4x4 (about 40%):
  set `ROWS = 4` and `COLS = 4` in `src/project.v`.
- Zero-gating costs about 1% area here (8x8: 112.0k vs 110.4k um^2 without it).

## Running the tests

```
cd test
make                                  # 8x3, zero-gating on (the taped-out config)
make ROWS=4 COLS=4                    # the 4x4 fallback
make ROWS=8 COLS=8                    # the FPGA-sized array
make ROWS=8 COLS=2 ZERO_GATE=0
```

Results: all 4 tests pass for 8x3, 4x4, 8x8 and 8x2 without zero-gating. A yosys gate-level
netlist of the 8x3 also passes the same tests. `verilator --lint-only -Wall` is clean
apart from the DECLFILENAME warning, which the template's own `project.v` also triggers.

## Submitting

1. Push the contents of this folder to the **root** of a GitHub repository. The workflows
   only run from `.github/workflows` at the repository root.
2. In that repository, go to Settings -> Pages and set Source to **GitHub Actions**, so the
   viewer and docs jobs can publish.
3. Every push runs `gds` (LibreLane place and route, precheck, gate-level test), `test`
   (the cocotb RTL tests) and `docs`.
4. When `gds` is green, submit the repository at https://app.tinytapeout.com/.

If `gds` fails on placement (GPL-0302) or routing congestion, raise
`PL_TARGET_DENSITY_PCT` in `src/config.json` (the template notes values up to 80 have
worked), or fall back to the 4x4 array (`ROWS = 4`, `COLS = 4` in `src/project.v`).
