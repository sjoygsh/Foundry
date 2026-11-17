#!/usr/bin/env python3
"""The `dusk` mod's display table, `luts/dusk.cube` (`docs/design/tone.md` §7.2, §10).

A developer script, run once from the repository root; its output is committed and nothing in
the build runs it (CLAUDE.md §4.4). It writes an Adobe/Resolve `.cube` of 17 entries a side,
red fastest, over display-referred sRGB, which `author` compiles into `dusk:luts.dusk`.

The look is an evening's: shadows lifted a little toward violet, highlights warmed toward amber,
a gentle S about mid grey, and everything a touch less saturated. Each output stays in [0, 1].
Nothing here reads a clock or `random`: the same script writes the same bytes everywhere.
"""

import os

SIZE = 17
OUT = os.path.join("samples", "sandbox3d", "testdata", "mods", "dusk", "luts", "dusk.cube")


def clamp(v):
    return min(max(v, 0.0), 1.0)


def look(r, g, b):
    y = 0.2126 * r + 0.7152 * g + 0.0722 * b
    # A gentle S about mid grey (0.5 in display terms), the same for every channel.
    def s_curve(v):
        return v + 0.12 * v * (1.0 - v) * (2.0 * v - 1.0)
    r, g, b = s_curve(r), s_curve(g), s_curve(b)
    # Less saturated by a tenth, about the input's luma.
    r, g, b = y + 0.9 * (r - y), y + 0.9 * (g - y), y + 0.9 * (b - y)
    # Shadows toward violet, highlights toward amber, weighted by luma.
    shadow, light = (1.0 - y) ** 2, y * y
    r += 0.03 * shadow + 0.05 * light
    g += 0.00 * shadow + 0.015 * light
    b += 0.05 * shadow - 0.04 * light
    return clamp(r), clamp(g), clamp(b)


def main():
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    lines = [
        "# The dusk mod's evening look, written by scripts/m42/make_dusk_lut.py.",
        'TITLE "dusk"',
        "LUT_3D_SIZE %d" % SIZE,
        "DOMAIN_MIN 0.0 0.0 0.0",
        "DOMAIN_MAX 1.0 1.0 1.0",
    ]
    top = SIZE - 1
    for bi in range(SIZE):
        for gi in range(SIZE):
            for ri in range(SIZE):
                r, g, b = look(ri / top, gi / top, bi / top)
                lines.append("%.6f %.6f %.6f" % (r, g, b))
    with open(OUT, "w", newline="\n") as f:
        f.write("\n".join(lines) + "\n")


if __name__ == "__main__":
    main()
