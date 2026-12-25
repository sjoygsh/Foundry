#!/usr/bin/env python3
"""M50 Step 12's exit: one player's five starts of the belfry with neap, wisp and gull, by pad alone.

They choose the three on the Mods screen, are asked what each may do, play and save; turn them off;
open the save without them, which offers them back; and get them back, with the save, at the next start.

    zig build belfry-mods -Dplatform=null -Drhi=null     (or -Drhi=metal, in a window)
    python3 scripts/m50/play_mods.py [zig-out/belfry-mods]

The player's directory is a temporary one, and is thrown away. The sound is off.
"""
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile

STARTS = ("mods_choose", "mods_play", "mods_leave", "mods_return", "mods_back")


def main():
    root = pathlib.Path(__file__).resolve().parents[2]
    staged = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else root / "zig-out/belfry-mods").resolve()
    with tempfile.TemporaryDirectory(prefix="belfry-") as player:
        shutil.copytree(staged / "mods", pathlib.Path(player) / "mods")
        for name in STARTS:
            env = dict(os.environ, FOUNDRY_BELFRY_PLAY=name, FOUNDRY_BELFRY_SAVE_DIR=player,
                       FOUNDRY_BELFRY_MUTE="1", SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS="1")
            run = subprocess.run([staged / "bin/belfry"], env=env, capture_output=True, text=True, errors="replace")
            said = [l for l in run.stderr.splitlines() if "play '" in l or " mod " in l or "native " in l or l.startswith("error")]
            print(f"{name}: exit {run.returncode}")
            for line in said:
                print("   ", line)
            if run.returncode:
                sys.exit(1)
    print("the three came back with their save")


if __name__ == "__main__":
    main()
