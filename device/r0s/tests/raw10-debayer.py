#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""raw10-debayer.py: a packed 10-bit Bayer frame from the CSIS WDMA to a PNG.

Usage (numpy and pillow; on the laptop):
  uv run --with numpy --with pillow device/r0s/tests/raw10-debayer.py \\
      IN.raw OUT.png [--width 1824] [--height 1368] [--stride 2304] \\
      [--layout auto|mipi|bitstream] [--order GRBG] [--black 64] [--half]

Layouts, 4 pixels in 5 bytes either way:
  mipi       MIPI CSI-2 / V4L2 SGRBG10P: four bytes of the pixels' high 8
             bits, then one byte with their low 2 bits (pixel 0 in bits 1:0).
             What the WDMA writes with format 7 (CSIS_DMA_FMT_ANDROID10),
             the driver's default from camera/c3 commit "use the MIPI RAW10
             layout".
  bitstream  a little-endian bit stream, pixel n at bits 10n..10n+9 of the
             line (CSIS_DMA_FMT_U10BIT_PACK, format 4). The first C2 frames
             (c3-frame.raw) are in this layout. Read as mipi they show fine
             vertical stripes and a green cast.
  auto       unpack both and keep the one whose same-colour neighbours
             differ least (it prints both scores).

The output is full size: bilinear demosaic, the black level subtracted,
grey-world white balance, scaled to the 99.5th percentile, 1/2.2 gamma.
--half gives one RGB pixel per 2x2 cell instead (no interpolation).
"""

import argparse

import numpy as np
from PIL import Image


def unpack_mipi(b, w):
    g = b[:, : w * 5 // 4].astype(np.uint16).reshape(b.shape[0], w // 4, 5)
    lo = g[:, :, 4]
    px = np.empty((b.shape[0], w // 4, 4), np.uint16)
    for i in range(4):
        px[:, :, i] = (g[:, :, i] << 2) | ((lo >> (2 * i)) & 3)
    return px.reshape(b.shape[0], w)


def unpack_bitstream(b, w):
    g = b[:, : w * 5 // 4].astype(np.uint64).reshape(b.shape[0], w // 4, 5)
    word = sum(g[:, :, i] << np.uint64(8 * i) for i in range(5))  # 40 bits
    px = np.empty((b.shape[0], w // 4, 4), np.uint16)
    for i in range(4):
        px[:, :, i] = (word >> np.uint64(10 * i)) & np.uint64(0x3FF)
    return px.reshape(b.shape[0], w)


def roughness(img):
    """Mean step between same-colour neighbours (two pixels apart)."""
    f = img.astype(np.float32)
    return float(np.abs(f[:, 2:] - f[:, :-2]).mean() + np.abs(f[2:, :] - f[:-2, :]).mean())


def planes(img, order):
    """The four Bayer sites as (channel letter, row, column) of the 2x2 cell."""
    return [(order[i], i // 2, i % 2) for i in range(4)]


def demosaic_bilinear(img, order):
    h, w = img.shape
    out = np.zeros((h, w, 3), np.float32)
    idx = {"R": 0, "G": 1, "B": 2}
    k = {
        "G": np.array([[0, 1, 0], [1, 4, 1], [0, 1, 0]], np.float32) / 4,
        "RB": np.array([[1, 2, 1], [2, 4, 2], [1, 2, 1]], np.float32) / 4,
    }
    for ch in "RGB":
        mask = np.zeros((h, w), np.float32)
        for c, r, col in planes(img, order):
            if c == ch:
                mask[r::2, col::2] = 1
        sparse = img * mask
        kern = k["G"] if ch == "G" else k["RB"]
        pad = np.pad(sparse, 1, mode="reflect")
        acc = np.zeros((h, w), np.float32)
        for dy in range(3):
            for dx in range(3):
                if kern[dy, dx]:
                    acc += kern[dy, dx] * pad[dy:dy + h, dx:dx + w]
        out[:, :, idx[ch]] = acc
    return out


def half(img, order):
    cell = {}
    for c, r, col in planes(img, order):
        cell.setdefault(c, []).append(img[r::2, col::2])
    return np.stack([cell["R"][0], (cell["G"][0] + cell["G"][1]) / 2, cell["B"][0]], -1)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("raw")
    ap.add_argument("png")
    ap.add_argument("--width", type=int, default=1824)
    ap.add_argument("--height", type=int, default=1368)
    ap.add_argument("--stride", type=int, default=2304)
    ap.add_argument("--layout", choices=("auto", "mipi", "bitstream"), default="auto")
    ap.add_argument("--order", default="GRBG")
    ap.add_argument("--black", type=float, default=64)
    ap.add_argument("--half", action="store_true")
    a = ap.parse_args()

    data = np.fromfile(a.raw, np.uint8)
    h = min(a.height, data.size // a.stride)
    if h < a.height:
        print("warning: %d bytes, %d lines of %d" % (data.size, h, a.height))
    b = data[: a.stride * h].reshape(h, a.stride)

    cands = {"mipi": unpack_mipi, "bitstream": unpack_bitstream}
    if a.layout == "auto":
        scores = {k: roughness(f(b, a.width)) for k, f in cands.items()}
        layout = min(scores, key=scores.get)
        print("layout scores (lower is smoother): %s -> %s" %
              (", ".join("%s %.1f" % kv for kv in scores.items()), layout))
    else:
        layout = a.layout
    img = cands[layout](b, a.width)
    print("raw (%s) min %d mean %.1f max %d" % (layout, img.min(), img.mean(), img.max()))

    order = a.order.upper()
    f = np.clip(img.astype(np.float32) - a.black, 0, None)
    means = {c: float(f[r::2, col::2].mean()) for c, r, col in planes(f, order) if c != "G"}
    g = [f[r::2, col::2].mean() for c, r, col in planes(f, order) if c == "G"]
    print("channel means after black: R %.1f Gr/Gb %.1f/%.1f B %.1f" % (means["R"], g[0], g[1], means["B"]))

    rgb = half(f, order) if a.half else demosaic_bilinear(f, order)
    m = rgb.reshape(-1, 3).mean(0)
    rgb *= m.mean() / np.where(m > 0, m, 1)
    rgb /= max(np.percentile(rgb, 99.5), 1e-6)
    rgb = np.clip(rgb, 0, 1) ** (1 / 2.2)
    Image.fromarray((rgb * 255 + 0.5).astype(np.uint8)).save(a.png)
    print("wrote %s, %dx%d" % (a.png, rgb.shape[1], rgb.shape[0]))


if __name__ == "__main__":
    main()
