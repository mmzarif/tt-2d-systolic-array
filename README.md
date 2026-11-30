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
Each column computes the full 8-input-channel dot product, and the SFU sums the 9
kernel positions. The testbench runs the full
8->8-channel layer this way and matches an independent integer conv+ReLU on all 128
outputs.

## How many tiles?

Measured with the Tiny Tapeout GDS action (LibreLane, SKY130), all with zero-gating on:

| Array | Passes per kernel position (8->8 layer) | 2x2 (4 tiles) | 3x2 (6 tiles) |
|---|---|---|---|
| 4x4 | 4 | ✅ passes | |
| **8x3 (this repo)** | **3** | ✗ placement 100.4% (GPL-0301) | **✅ passes gds, precheck, GL test** |
| 7x4 | 4 | | ✅ passes, but no fewer passes than 4x4 |
| 8x4 | 2 | | ✗ did not finish routing in 95 min (density 90) |

- The yosys-only areas below underestimate the real flow by about 1.5x. 8x3 (45.8k um^2
  in yosys) filled LibreLane's 2x2 core to 100.4%.
- Rows should cover all 8 input channels. 7x4 or 5x5 cost more area than 4x4 but still
  need 4 passes per kernel position.
- The full 8x8 array would need about 12 tiles (6x2).

| Array | yosys cell area (um^2) |
|---|---|
| 4x4 | 30,400 |
| 8x3 | 45,800 |
| 7x4 | 51,700 |
| 8x4 | 59,000 |
| 8x8 | 112,000 |

## Running the tests

```
cd test
make                                  # 8x3, zero-gating on (the taped-out config)
make ROWS=8 COLS=3                    # 8x3 (does not fit 2x2)
make ROWS=8 COLS=8                    # the FPGA-sized array
make ROWS=8 COLS=2 ZERO_GATE=0
```

Results: all 4 tests pass for 4x4, 8x3, 8x8 and 8x2 without zero-gating. A yosys gate-level
netlist of the 4x4 and the 8x3 also pass the same tests. `verilator --lint-only -Wall` is clean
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
worked), or fall back to the 4x4 array (`ROWS = 4`, `COLS = 4` in `src/project.v`, `tiles: "2x2"`).
