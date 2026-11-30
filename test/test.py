# SPDX-License-Identifier: Apache-2.0
#
# cocotb tests for tt_um_zarif_systolic.
#
# The Host class plays the role core_tb.v played on the FPGA: it is the
# controller and the memory. A bit-exact Python model predicts every
# accumulator value after every step, so any wrong weight, skew, sign or
# SFU op shows up as a mismatch.

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge

NOP, WRX, STEP, RD = 0, 1, 2, 4
OP_LOAD, OP_ADD, OP_SHADD, OP_HOLD = 0, 1, 2, 3


def s16(v):
    v &= 0xFFFF
    return v - 0x10000 if v & 0x8000 else v


def act(nib, signed):
    nib &= 0xF
    return nib - 16 if (signed and nib & 8) else nib


class Host:
    def __init__(self, dut):
        self.dut = dut
        self.steps = 0
        self.rows = 0
        self.cols = 0
        # model state
        self.w = None              # weights in effect for newly pushed vectors
        self.pending_w = None
        self.load_idx = 0
        self.inflight = {}         # step index -> (psums, op, relu)
        self.acc = []
        self.relu = []
        self.checked = 0

    async def start(self):
        dut = self.dut
        cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
        dut.ena.value = 1
        dut.ui_in.value = 0
        dut.uio_in.value = 0
        dut.rst_n.value = 0
        await ClockCycles(dut.clk, 5)
        dut.rst_n.value = 1
        await FallingEdge(dut.clk)
        ident = await self.rd(30)
        self.rows = (ident & 0xF) + 1
        self.cols = (ident >> 4) + 1
        self.acc = [0] * self.cols
        self.relu = [False] * self.cols
        self.w = [[0] * self.rows for _ in range(self.cols)]
        dut._log.info(f"array is {self.rows} rows x {self.cols} cols")

    async def cmd(self, opc, arg=0, data=0):
        self.dut.uio_in.value = ((arg & 0x1F) << 3) | opc
        self.dut.ui_in.value = data & 0xFF
        await FallingEdge(self.dut.clk)

    async def rd(self, arg):
        await self.cmd(RD, arg)
        return int(self.dut.uo_out.value)

    async def write_vec(self, nibbles):
        for b in range((self.rows + 1) // 2):
            lo = nibbles[2 * b] & 0xF
            hi = nibbles[2 * b + 1] & 0xF if 2 * b + 1 < self.rows else 0
            await self.cmd(WRX, b, (hi << 4) | lo)

    async def step(self, nibbles=None, valid=1, load=0, signed=0, op=OP_LOAD,
                   relu=0, clr=0, check=True):
        if nibbles is not None:
            await self.write_vec(nibbles)
        ins = valid | (load << 1) | (signed << 2) | (op << 3) | (relu << 5) | (clr << 6)

        # ---- model ----
        if valid and load:
            if clr:
                self.pending_w = [[0] * self.rows for _ in range(self.cols)]
                self.load_idx = 0
            if self.load_idx < self.cols:
                self.pending_w[self.load_idx] = [act(n, True) for n in nibbles]
            self.load_idx += 1
            if self.load_idx == self.cols:
                self.w = self.pending_w
        elif valid:
            x = [act(n, signed) for n in nibbles]
            ps = [sum(self.w[c][r] * x[r] for r in range(self.rows))
                  for c in range(self.cols)]
            self.inflight[self.steps] = (ps, op, relu)

        await self.cmd(STEP, 0, ins)
        t = self.steps
        self.steps += 1

        # column c is updated by the vector pushed rows + c steps ago
        upd = [False] * self.cols
        for c in range(self.cols):
            s = t - self.rows - c
            if s in self.inflight:
                ps, vop, vrelu = self.inflight[s]
                upd[c] = True
                p = ps[c]
                if vop == OP_LOAD:
                    self.acc[c] = p
                elif vop == OP_ADD:
                    self.acc[c] = s16(self.acc[c] + p)
                elif vop == OP_SHADD:
                    self.acc[c] = s16((self.acc[c] << 4) + p)
                self.relu[c] = bool(vrelu)
                if c == self.cols - 1:
                    del self.inflight[s]
        if check:
            await self.check(upd)

    def expect(self, c):
        v = self.acc[c]
        return 0 if (self.relu[c] and v < 0) else v

    async def read_col(self, c):
        lo = await self.rd(2 * c)
        hi = await self.rd(2 * c + 1)
        return s16((hi << 8) | lo)

    async def check(self, upd=None):
        for c in range(self.cols):
            got = await self.read_col(c)
            exp = self.expect(c)
            assert got == exp, f"step {self.steps - 1} col {c}: got {got}, expected {exp}"
            self.checked += 1
        if upd is not None:
            st = await self.rd(31)
            assert (st & 1) == int(upd[0]), f"upd[0] mismatch at step {self.steps - 1}"
            assert ((st >> 1) & 1) == int(upd[-1]), f"upd[last] mismatch at step {self.steps - 1}"

    async def load_weights(self, w):
        """w[c][r] = weight of output channel c, input channel r (-8..7)."""
        for c in range(self.cols):
            await self.step(w[c], valid=1, load=1, clr=int(c == 0))

    async def drain(self, op=OP_HOLD):
        for _ in range(self.rows + self.cols):
            await self.step(None, valid=0)


def rand_w(rows, cols, rng, sparsity=0.2):
    return [[0 if rng.random() < sparsity else rng.randint(-7, 7) for _ in range(rows)]
            for _ in range(cols)]


def rand_x(rows, rng, sparsity=0.3):
    return [0 if rng.random() < sparsity else rng.randint(0, 15) for _ in range(rows)]


@cocotb.test()
async def test_stream_matvec(dut):
    """One kernel pass: weights stay put while a stream of vectors flows through."""
    h = Host(dut)
    await h.start()
    rng = random.Random(1)
    for _ in range(3):
        await h.load_weights(rand_w(h.rows, h.cols, rng))
        for _ in range(24):
            await h.step(rand_x(h.rows, rng))
    await h.drain()
    # extremes: largest positive and negative psums
    await h.load_weights([[7] * h.rows for _ in range(h.cols - 1)] + [[-8] * h.rows])
    await h.step([15] * h.rows)
    await h.drain()
    dut._log.info(f"stream test: {h.checked} column reads matched")


@cocotb.test()
async def test_back_to_back_reload(dut):
    """New weight loads follow data with no drain cycles (travelling clr bit)."""
    h = Host(dut)
    await h.start()
    rng = random.Random(2)
    for _ in range(12):
        await h.load_weights(rand_w(h.rows, h.cols, rng))
        for _ in range(rng.randint(0, 3)):
            await h.step(rand_x(h.rows, rng))
    await h.drain()


@cocotb.test()
async def test_conv3x3_accumulate_relu(dut):
    """Part 1 flow on the features[27] shape: 8 in -> 8 out channels, 3x3, pad 1,
    4x4 map, ReLU.

    The 8x8 weight tile of each kernel position is cut into ROWSxCOLS blocks
    (3 column blocks on the 8x3 array, 2x2 blocks on 4x4, 1 block on 8x8). For every output
    pixel and output-channel block the host loads each (kij, input block) weight
    tile and pushes the matching x[nij] slice; the SFU does LOAD then ADD for
    the rest, with ReLU on the last pass. An all-zero weight tile is skipped,
    which is the pass-skipping pruning trick from the FPGA project.
    """
    h = Host(dut)
    await h.start()
    rng = random.Random(3)
    R, C = h.rows, h.cols
    CIN = COUT = 8
    W = [[[rng.randint(-7, 7) if rng.random() > 0.25 else 0 for _ in range(CIN)]
          for _ in range(COUT)] for _ in range(9)]                 # W[kij][oc][ic]
    for oc in range(COUT):                                         # prune kij 4
        W[4][oc] = [0] * CIN
    img = [[[rng.randint(0, 15) if rng.random() > 0.4 else 0 for _ in range(CIN)]
            for _ in range(4)] for _ in range(4)]

    def x_at(y, x):
        if 0 <= y < 4 and 0 <= x < 4:
            return img[y][x]
        return [0] * CIN

    def block(v, start, n):
        return [v[i] if i < len(v) else 0 for i in range(start, start + n)]

    passes = 0
    for ob in range(0, COUT, C):
        for oy in range(4):
            for ox in range(4):
                todo = []
                for kij in range(9):
                    for ib in range(0, CIN, R):
                        wt = [block(W[kij][oc], ib, R) if oc < COUT else [0] * R
                              for oc in range(ob, ob + C)]
                        if any(any(row) for row in wt):
                            todo.append((kij, ib, wt))
                for n, (kij, ib, wt) in enumerate(todo):
                    ky, kx = divmod(kij, 3)
                    await h.load_weights(wt)
                    await h.step(block(x_at(oy + ky - 1, ox + kx - 1), ib, R),
                                 op=OP_LOAD if n == 0 else OP_ADD,
                                 relu=int(n == len(todo) - 1))
                    passes += 1
                await h.drain()
                # independent golden: integer conv + ReLU
                for c in range(C):
                    oc = ob + c
                    if oc >= COUT:
                        continue
                    s = 0
                    for kij in range(9):
                        ky, kx = divmod(kij, 3)
                        xv = x_at(oy + ky - 1, ox + kx - 1)
                        s += sum(W[kij][oc][ic] * xv[ic] for ic in range(CIN))
                    got = await h.read_col(c)
                    assert got == max(s, 0), f"out[{oc}][{oy},{ox}] got {got} exp {max(s, 0)}"
    dut._log.info(f"conv layer: 128 outputs matched, {passes} array passes")


@cocotb.test()
async def test_part2_differential(dut):
    """Part 2: Y0 = 16*W*X0_hi + W*X0_lo via SHADD, then Yi = Y0 + W*dXi."""
    h = Host(dut)
    await h.start()
    rng = random.Random(4)
    R, C = h.rows, h.cols
    W = rand_w(R, C, rng, 0.1)
    await h.load_weights(W)
    for _ in range(6):
        x0 = [rng.randint(-102, 103) for _ in range(R)]
        frames = [x0]
        for _ in range(3):
            frames.append([min(127, max(-128, v + rng.randint(-7, 7))) for v in x0])
        hi = [(v >> 4) & 0xF for v in x0]   # signed high nibble
        lo = [v & 0xF for v in x0]          # unsigned low nibble
        await h.step(hi, signed=1, op=OP_LOAD)
        await h.step(lo, signed=0, op=OP_SHADD)
        await h.drain()
        y0 = [await h.read_col(c) for c in range(C)]
        for c in range(C):
            assert y0[c] == sum(W[c][r] * x0[r] for r in range(R))
        for xi in frames[1:]:
            dx = [xi[r] - x0[r] for r in range(R)]
            await h.step([d & 0xF for d in dx], signed=1, op=OP_LOAD)
            await h.drain()
            for c in range(C):
                dy = await h.read_col(c)
                assert y0[c] + dy == sum(W[c][r] * xi[r] for r in range(R))
