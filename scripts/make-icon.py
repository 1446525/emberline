#!/usr/bin/env python3
"""Generates the EMBERLINE app icon (1024x1024 RGB PNG, no alpha) procedurally.

Usage: python3 scripts/make-icon.py [out.png]
"""
import math, struct, sys, zlib

SIZE = 1024
SS = 2  # supersampling factor per axis => 4 samples per pixel
out = sys.argv[1] if len(sys.argv) > 1 else "ios/Emberline/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png"


def lerp(a, b, t):
    return a + (b - a) * t


def clamp01(v):
    return 0.0 if v < 0 else 1.0 if v > 1 else v


def mix(c1, c2, t):
    t = clamp01(t)
    return (lerp(c1[0], c2[0], t), lerp(c1[1], c2[1], t), lerp(c1[2], c2[2], t))


def in_parallelogram(x, y, x0, x1, y0, y1, skew):
    """Axis-aligned bar whose right/left edges are slanted by `skew` px per y unit."""
    if y < y0 or y > y1:
        return False
    t = (y - y0) / (y1 - y0)
    off = skew * (t - 0.5)
    return x0 + off <= x <= x1 + off


def shade(u, v):
    """u,v in [0,1]. Returns (r,g,b) floats 0..1."""
    # Background: deep navy-black vertical gradient with a faint violet horizon.
    top = (0.043, 0.055, 0.078)
    bot = (0.105, 0.070, 0.125)
    c = mix(top, bot, v * 0.9 + 0.05)

    # Warm sunrise glow behind the emblem.
    gx, gy = 0.56, 0.50
    gd = math.hypot(u - gx, (v - gy) * 1.05)
    glow = max(0.0, 1.0 - gd / 0.62) ** 2.2
    c = mix(c, (0.85, 0.36, 0.12), glow * 0.55)

    # Setting sun disc.
    sd = math.hypot(u - 0.61, v - 0.50)
    if sd < 0.215:
        edge = clamp01((0.215 - sd) / 0.012)
        c = mix(c, (1.0, 0.55, 0.20), 0.55 * edge)
        # horizontal banding (retro sun)
        band = (v * 1.0) % 0.045
        if v > 0.50 and band < 0.022 * ((v - 0.50) / 0.22 + 0.5):
            c = mix(c, mix(top, bot, v), 0.85)

    # Horizon line.
    if 0.742 <= v <= 0.756:
        c = mix(c, (1.0, 0.60, 0.28), 0.75)

    # Ember "E": stem + three slanted bars (road-stripe geometry), in normalised coords.
    skew = 0.065
    stem = in_parallelogram(u, v, 0.285, 0.405, 0.245, 0.755, skew)
    bar_top = in_parallelogram(u, v, 0.285, 0.760, 0.245, 0.345, skew)
    bar_mid = in_parallelogram(u, v, 0.285, 0.665, 0.450, 0.540, skew)
    bar_bot = in_parallelogram(u, v, 0.285, 0.790, 0.655, 0.755, skew)
    if stem or bar_top or bar_mid or bar_bot:
        # Vertical ember gradient on the mark.
        mt = clamp01((v - 0.245) / 0.51)
        mark = mix((1.0, 0.78, 0.42), (0.96, 0.36, 0.10), mt)
        # Inner highlight along the top of each bar.
        c = mark

    # Diagonal spark stroke crossing the stem (dark cut to keep the E legible).
    # Line from (0.24,0.79) to (0.83,0.20)
    px, py = 0.24, 0.79
    qx, qy = 0.83, 0.20
    vx, vy = qx - px, qy - py
    t = clamp01(((u - px) * vx + (v - py) * vy) / (vx * vx + vy * vy))
    cx, cy = px + vx * t, py + vy * t
    dist = math.hypot(u - cx, v - cy)
    if dist < 0.022:
        # Only visible as a bright spark where it is outside the E bars.
        if not (stem or bar_top or bar_mid or bar_bot):
            edge = clamp01((0.022 - dist) / 0.006)
            c = mix(c, (1.0, 0.86, 0.62), edge * 0.9)
    elif dist < 0.052:
        edge = clamp01((0.052 - dist) / 0.03)
        c = mix(c, (1.0, 0.62, 0.28), edge * 0.35)
        if stem or bar_top or bar_mid or bar_bot:
            # dark slash cut through the bars
            cut = clamp01((0.026 - dist) / 0.007)
            c = mix(c, (0.07, 0.06, 0.10), cut * 0.92)

    # Vignette.
    vd = math.hypot(u - 0.5, v - 0.5)
    c = mix(c, (0.02, 0.025, 0.04), clamp01((vd - 0.42) / 0.35) * 0.55)
    return c


# Render with supersampling.
W = SIZE * SS
buf = bytearray(W * W * 3)
for y in range(W):
    v = (y + 0.5) / W
    for x in range(W):
        u = (x + 0.5) / W
        r, g, b = shade(u, v)
        i = (y * W + x) * 3
        buf[i] = int(clamp01(r) * 255 + 0.5)
        buf[i + 1] = int(clamp01(g) * 255 + 0.5)
        buf[i + 2] = int(clamp01(b) * 255 + 0.5)

# Box-filter downsample.
rows = []
for y in range(SIZE):
    row = bytearray(1 + SIZE * 3)
    row[0] = 0
    for x in range(SIZE):
        rs = gs = bs = 0
        for sy in range(SS):
            base = ((y * SS + sy) * W + x * SS) * 3
            for sx in range(SS):
                j = base + sx * 3
                rs += buf[j]; gs += buf[j + 1]; bs += buf[j + 2]
        n = SS * SS
        o = 1 + x * 3
        row[o] = rs // n
        row[o + 1] = gs // n
        row[o + 2] = bs // n
    rows.append(bytes(row))

raw = b"".join(rows)


def chunk(tag, data):
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)


png = b"\x89PNG\r\n\x1a\n"
png += chunk(b"IHDR", struct.pack(">IIBBBBB", SIZE, SIZE, 8, 2, 0, 0, 0))
png += chunk(b"IDAT", zlib.compress(raw, 9))
png += chunk(b"IEND", b"")
import os
os.makedirs(os.path.dirname(out), exist_ok=True)
with open(out, "wb") as f:
    f.write(png)
print(f"wrote {out} ({len(png)} bytes)")
