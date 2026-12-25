#!/usr/bin/env python3
"""Draws the belfry's UI atlas: the court's patches, and the icon a save with no picture shows.

A developer script, never part of the build. `--check` compares instead of writing.
"""

import argparse
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts" / "m26"))
import make_court as court  # noqa: E402

OUT = ROOT / "samples" / "belfry" / "content" / "theme" / "ui.png"

BELL = [
    "......##......",
    ".....####.....",
    "....######....",
    "...########...",
    "...########...",
    "...########...",
    "...########...",
    "..##########..",
    "..##########..",
    ".############.",
    "##############",
    "......##......",
]
# 48 x 27, a save's 16:9.
ICON = (48, 27)


def atlas():
    cells = 3 * court.UI_CELL
    width, height = court.UI_COLUMNS * court.UI_CELL, cells + ICON[1] + 1
    pixels = [(0, 0, 0, 0)] * (width * height)
    for n, (_, fill, edge) in enumerate(court.UI_PATCHES):
        ox, oy = (n % court.UI_COLUMNS) * court.UI_CELL, (n // court.UI_COLUMNS) * court.UI_CELL
        for y in range(court.UI_CELL):
            for x in range(court.UI_CELL):
                dx, dy = min(x, court.UI_CELL - 1 - x), min(y, court.UI_CELL - 1 - y)
                if dx + dy < 2:
                    continue
                on_edge = dx == 0 or dy == 0 or dx + dy == 2
                pixels[(oy + y) * width + ox + x] = edge if on_edge else fill
    left, top = (ICON[0] - len(BELL[0])) // 2, (ICON[1] - len(BELL)) // 2
    for y in range(ICON[1]):
        for x in range(ICON[0]):
            inside = 0 <= y - top < len(BELL) and 0 <= x - left < len(BELL[0])
            on = inside and BELL[y - top][x - left] == "#"
            pixels[(cells + 1 + y) * width + x] = (86, 86, 94, 255) if on else (20, 20, 22, 255)
    return court.rgba_png(width, height, pixels)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    if parser.parse_args().check:
        if not OUT.exists() or OUT.read_bytes() != atlas():
            raise SystemExit("generated asset differs or missing: theme/ui.png")
        print("belfry: the UI atlas matches byte for byte")
    else:
        OUT.parent.mkdir(parents=True, exist_ok=True)
        OUT.write_bytes(atlas())
        print("belfry: wrote the UI atlas")


if __name__ == "__main__":
    main()
