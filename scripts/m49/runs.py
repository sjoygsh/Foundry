#!/usr/bin/env python3
"""Run sandbox3d's `gardener` every way `docs/design/lua-3d.md` §§1 and 16 ask, and read the logs (M49 Step 13).

The runs: no mods; every grant with every button pressed; the same from
nearby; none; limits below its needs; beside
`tinker`, `orbiter` and `plinth`; saved, restarted and loaded, then saved again to the same bytes;
edited while it runs, a broken edit first; and the tour with all of them.

  python3 scripts/m49/runs.py --install <prefix of `zig build install`> --output <empty directory> [--window]

Without `--window` the install must be headless (`-Dplatform=null -Drhi=null`), whose clock gives a frame
a millisecond, so its frame counts are scaled and its times are not real. With it, runs open a window
and are paced, and the times are read against §13's budgets. A run changes only its own copy of the
install. A developer tool, never part of the build.
"""

import argparse
import hashlib
import os
import re
import shutil
import subprocess
import sys
import time

BUTTONS = ["camera", "look", "mix", "pointer", "shadows", "input_contexts", "music", "rumble", "bindings", "audio_outputs", "language"]
GARDENER, TINKER = "gardener:content", "tinker:content"
EVERY = "orbiter:content,plinth:content,tinker:content,gardener:content"
LOW = GARDENER + "=instances:2+lights:1+casting_lights:0+bodies:1+characters:0+meshes:0+jobs:0+emitters:0+nav_meshes:0+voices:0"
MADE = r"\[gardener:content\] the garden is made, 0 things left out"
STARTED = r"scripts: 1 of 1 package\(s\) running"
SAVED = r"f5: saved \d+ entities"
# §13, for the M5 and in milliseconds. The system's span holds the hierarchy's propagation too.
BUDGETS = {"world.systems": 0.50, "mod.frame:gardener:content": 0.50}
RELOAD_BUDGET = 8.0


def presses(scale):
    """Tab to each button in turn, and Enter on it: the panel starts with nothing in focus."""
    keys = []
    for n in range(len(BUTTONS)):
        keys += ["tab@%d" % ((50 + 20 * n) * scale), "enter@%d" % ((60 + 20 * n) * scale)]
    return ",".join(keys)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--install", required=True)
    parser.add_argument("--output", required=True)
    parser.add_argument("--window", action="store_true")
    parser.add_argument("--only", action="append", default=[])
    options = parser.parse_args()
    install, output = os.path.abspath(options.install), os.path.abspath(options.output)
    os.makedirs(output, exist_ok=True)
    s = 1 if options.window else 17
    grants = GARDENER + "=all"
    every = grants + "," + TINKER + "=all"
    pressed = [r"\[gardener:content\] %s: (done|missing|speaker|speaker_any)" % name for name in BUTTONS]
    runs = [
        dict(name="none", want=[]),
        dict(name="all", packages=GARDENER, grants=grants, keys=presses(s), want=[STARTED, MADE] + pressed, budget=True),
        # From the corner's edge, where feet are placed too.
        dict(name="near", packages=GARDENER, grants=grants, keys="l@30", want=[STARTED, MADE], budget=True),
        dict(name="nogrant", packages=GARDENER, keys=presses(s), budget=True,
             want=[STARTED, r"script gardener:content: grants: camera \(wanted, not granted\)", r"left out the lamp's shadow \(refused\)", "1 things left out"],
             never=[r"\[gardener:content\] (camera|language):"]),
        dict(name="low", packages=GARDENER, grants=grants, limits=LOW, budget=True,
             want=[STARTED, r"left out the lamp's shadow \(limit\)", r"the garden is made, [1-9]\d* things left out"]),
        dict(name="beside", packages=EVERY, native="orbiter:content,tinker:content", grants=every, budget=True,
             want=[STARTED, MADE, "tinker: open for business", "orbiter: made its pair"]),
        dict(name="save", packages=GARDENER, grants=grants, keys="f5@%d" % (400 * s), want=[MADE, SAVED]),
        dict(name="restart", packages=GARDENER, grants=grants, start="save", keys="f9@{0},f5@{0}".format(60 * s), same="save", budget=True,
             want=["f9: the save was written under exactly this run's packages", "f9: storage: 1 filled", r"script gardener:content: state restored from the save, owning 1", SAVED,
                   r"0 things left out; [1-9]\d* visits so far"]),
        dict(name="edit", packages=GARDENER, grants=grants, frames=3000, keys=",".join("r@%d" % (n * 120 * s) for n in range(1, 24)), edits=True,
             want=[MADE, STARTED, r"[1-9]\d* visits so far", r"scripts: [1-9]\d* replacement\(s\)"]),
        dict(name="tour", packages=EVERY, native="orbiter:content,tinker:content", grants=every, walk="tour", frames=0, want=["tour: pass", STARTED]),
    ]
    failed = []
    for run in runs:
        if options.only and run["name"] not in options.only:
            continue
        try:
            print("%-8s %s" % (run["name"], one(run, install, output, s, options.window)), flush=True)
        except AssertionError as why:
            print("%-8s FAILED: %s" % (run["name"], why), flush=True)
            failed.append(run["name"])
    if failed:
        sys.exit("failed: " + ", ".join(failed))


def one(run, install, output, scale, window):
    name = run["name"]
    here = os.path.join(output, name)
    assert not os.path.exists(here), "stale evidence in " + here
    saves = os.path.join(here, "saves")
    os.makedirs(saves)
    copy = os.path.join(here, "install")
    shutil.copytree(install, copy)
    if run.get("start"):
        shutil.copy(os.path.join(output, run["start"], "saves", "world.fsav"), saves)
    env = {k: v for k, v in os.environ.items() if not k.startswith("FOUNDRY_")}
    env["HOME"] = here  # a private user directory, not the player's
    given = dict(SAVE_DIR=saves, PACKAGES=run.get("packages"), NATIVE=run.get("native"), GRANTS=run.get("grants"), LIMITS=run.get("limits"),
                 KEYS=run.get("keys"), WALK=run.get("walk"), FRAMES=str(run.get("frames", 600) * scale) if run.get("frames", 600) else None)
    env.update({"FOUNDRY_SANDBOX3D_" + k: v for k, v in given.items() if v})
    path = os.path.join(here, "log.txt")
    with open(path, "wb") as log:
        child = subprocess.Popen([os.path.join(copy, "bin", "sandbox3d")], env=env, stdout=log, stderr=log, cwd=here)
        try:
            if run.get("edits"):
                edit(child, copy, path)
            child.wait(timeout=600)
        finally:
            if child.poll() is None:
                child.kill()
                child.wait()
    text = read(path)
    assert child.returncode == 0, "exit %d, see %s" % (child.returncode, path)
    for pattern in run["want"]:
        assert re.search(pattern, text), "no '%s' in %s" % (pattern, path)
    for pattern in run.get("never", []):
        assert not re.search(pattern, text), "'%s' in %s" % (pattern, path)
    if not run.get("edits"):
        bad = re.search(r"^(warning\((sandbox3d|mod|scene|abi)\)|error).*", text, re.M)
        assert not bad, bad and bad.group(0)
    if run.get("same"):
        digests = [hashlib.sha256(open(os.path.join(d, "world.fsav"), "rb").read()).hexdigest() for d in (os.path.join(output, run["same"], "saves"), saves)]
        assert digests[0] == digests[1], "the save re-saved as other bytes"
    said = ["ok"]
    for span, budget in BUDGETS.items():
        # `beside` has the other mods' systems in the same span.
        if not run.get("budget") or (name == "beside" and span == "world.systems"):
            continue
        found = re.search(re.escape(span) + r": .* p95 ([\d.]+)ms", text)
        assert found, "no %s span" % span
        if not window:
            continue
        said.append("%s p95 %s ms" % (span, found.group(1)))
        assert float(found.group(1)) <= budget, "over budget: " + said[-1]
    longest = re.search(r"the longest ([\d.]+) ms", text)
    if longest:
        said.append("longest replacement %s ms" % longest.group(1))
        assert float(longest.group(1)) <= RELOAD_BUDGET, "over budget: " + said[-1]
    return "; ".join(said)


def edit(child, copy, path):
    """A person at the installed copy: half a file, then all of it, in the mod and then in its library."""
    until(child, path, MADE)
    for package, name, old, new in (("gardener", "places", "barrow_z = 11", "barrow_z = 10.5"), ("plants", "shape", "LEAVES = 9, 6, 11", "LEAVES = 9, 6, 7")):
        script = os.path.join(copy, "content", package, "scripts", name + ".lua")
        whole = read(script)
        assert old in whole, "%s has no '%s'" % (script, old)
        write(script, whole[:len(whole) // 2])
        until(child, path, r"warning.*%s:scripts\.%s:\d+ .* The last working version is still running" % (package, name))
        # Each `r` reads every script again, and that is a replacement too; but none happens while a file is broken.
        so_far = read(path).count("running new code")
        write(script, whole.replace(old, new))
        until(child, path, r"running new code, .*\(%d so far\)" % (so_far + 1))


def until(child, path, pattern):
    deadline = time.monotonic() + 60
    while not re.search(pattern, read(path)):
        assert child.poll() is None, "it ended before '%s'; see %s" % (pattern, path)
        assert time.monotonic() < deadline, "no '%s' in a minute; see %s" % (pattern, path)
        time.sleep(0.02)


def read(path):
    with open(path, encoding="utf-8", errors="replace") as f:
        return f.read()


def write(path, text):
    """Beside it and then over it, as an editor saves, so that nobody reads half a write."""
    os.chmod(path, 0o644)
    with open(path + ".new", "w", encoding="utf-8", newline="\n") as f:
        f.write(text)
    os.replace(path + ".new", path)


if __name__ == "__main__":
    main()
