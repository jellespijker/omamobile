#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""raw10-to-png.py: a packed MIPI RAW10 Bayer frame to a PNG, no dependencies.

Usage: raw10-to-png.py IN.raw OUT.png WIDTH HEIGHT STRIDE [ORDER]

IN.raw is one frame as the CSIS WDMA writes it (camera-c2.sh `frame`):
MIPI CSI-2 RAW10 packing (4 pixels in 5 bytes: four high bytes, then one
byte with the four 2-bit low parts), STRIDE bytes per line. ORDER is the
Bayer order, GRBG by default (the IMX374's, vendor cis_imx374_probe()).
The output is half size: each 2x2 cell gives one RGB pixel (R, mean of the
two G, B), with a per-channel gain so the mean is grey and a 1/2.2 gamma.
It also prints the min/mean/max of the raw values, which say on their own
whether the sensor sent an image (a flat 0x000 or 0x3ff frame is not one).
"""

import struct
import sys
import zlib


def unpack_line(buf, off, width):
    px = []
    for i in range(0, width, 4):
        b = buf[off + i // 4 * 5: off + i // 4 * 5 + 5]
        if len(b) < 5:
            break
        lo = b[4]
        px.extend(((b[0] << 2) | (lo & 3), (b[1] << 2) | ((lo >> 2) & 3),
                   (b[2] << 2) | ((lo >> 4) & 3), (b[3] << 2) | ((lo >> 6) & 3)))
    return px[:width]


def png(path, w, h, rows):
    def chunk(t, d):
        c = struct.pack(">I", len(d)) + t + d
        return c + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
    raw = b"".join(b"\0" + bytes(r) for r in rows)
    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n")
        f.write(chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)))
        f.write(chunk(b"IDAT", zlib.compress(raw, 6)))
        f.write(chunk(b"IEND", b""))


def main():
    if len(sys.argv) < 6:
        sys.exit(__doc__)
    src, dst = sys.argv[1], sys.argv[2]
    w, h, stride = (int(x) for x in sys.argv[3:6])
    order = (sys.argv[6] if len(sys.argv) > 6 else "GRBG").upper()
    data = open(src, "rb").read()
    if len(data) < stride * h:
        print("warning: %d bytes, %d expected" % (len(data), stride * h))
        h = len(data) // stride

    lines = [unpack_line(data, y * stride, w) for y in range(h)]
    flat = [v for ln in lines for v in ln]
    print("raw min %d mean %.1f max %d (10 bit)" % (min(flat), sum(flat) / len(flat), max(flat)))

    pos = {order[0]: (0, 0), order[1]: (0, 1), order[2]: (1, 0), order[3]: (1, 1)}
    gpos = [(r, c) for (r, c), ch in zip(((0, 0), (0, 1), (1, 0), (1, 1)), order) if ch == "G"]
    rr, rc = pos["R"]
    br, bc = pos["B"]
    cells = []
    for y in range(0, h - 1, 2):
        row = []
        for x in range(0, w - 1, 2):
            r = lines[y + rr][x + rc]
            g = (lines[y + gpos[0][0]][x + gpos[0][1]] + lines[y + gpos[1][0]][x + gpos[1][1]]) / 2
            b = lines[y + br][x + bc]
            row.append((r, g, b))
        cells.append(row)

    means = [sum(p[i] for row in cells for p in row) / (len(cells) * len(cells[0])) for i in range(3)]
    grey = sum(means) / 3 or 1
    gains = [grey / m if m else 1 for m in means]
    peak = max(max(p[i] * gains[i] for row in cells for p in row) for i in range(3)) or 1
    out = []
    for row in cells:
        o = []
        for p in row:
            for i in range(3):
                v = min(1.0, p[i] * gains[i] / peak)
                o.append(int(255 * v ** (1 / 2.2) + 0.5))
        out.append(o)
    png(dst, len(cells[0]), len(cells), out)
    print("wrote %s, %dx%d" % (dst, len(cells[0]), len(cells)))


if __name__ == "__main__":
    main()
