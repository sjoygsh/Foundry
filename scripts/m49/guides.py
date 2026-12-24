#!/usr/bin/env python3
"""Checks every example in docs/modding: C as M48's script does, and Lua by running it (M49 Step 12).

    python3 scripts/m49/guides.py --prefix <install> --out <empty directory> [--host] [--show]

Lua is run by the engine, not read by this file: `zig build script-guides` loads each example as a
package into a host that lends everything (`engine/tests/script_guides.zig`). Each is one of these:

* **A named file** ("`package/scripts/main.lua`:") is part of the package around it. The package runs twice,
  granted everything and then nothing, and each time it is reloaded, saved and loaded.
  One that opens a network session runs instead as a server and a client that have to speak.
* **A whole module**, a block with a `state_version`, runs as the entry of the package below.
* **A fragment** says on the line above it where it belongs: `<!-- lua: update -->`, or `file`, `setup`, `frame`
  or `fields`. `file` is the top of the file, `fields` is among what a module returns, and the others are the
  functions of that name. `<!-- lua: update; given: local x = 1 -->` declares what it uses.

A module or a fragment runs in the guide's last script package above it, in its entry's place, or in an
empty one that has the 3D sandbox's content under it. **A block that is none of these fails.** So does a
`foundry.<name>` anywhere on a page that is not a call, whether an example reached it or not.

`--show` prints what each example logged.
"""
import pathlib, re, shutil, subprocess, sys

sys.dont_write_bytecode = True
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
from m48 import guides as m48

LUA = re.compile(r"((?:[^\n]*\n){2})```lua\n(.*?)\n```", re.S)
WHERE = re.compile(r"<!-- lua: (\w+)(?:; given: (.*?))? -->\s*$")
CALL = re.compile(r"\bfoundry\.([a-z]\w+)")
ENDS = "state_version = 1, init = function() return {} end, "
STILL = "update = function() end, "
WRAPS = {
    "file": ("", f"return {{ {ENDS}{STILL}}}"),
    "setup": (f"return {{ {ENDS}{STILL}setup = function(state, own) ", "end }"),
    "update": (f"return {{ {ENDS}update = function(state, step, own) ", "end }"),
    "frame": (f"return {{ {ENDS}{STILL}frame = function(state, frame, own, view) ", "end }"),
    "fields": (f"return {{ {ENDS}{STILL}", "}"),
}
PLAIN = """foundry:mod guide:content {
    name "Guide"  version 1  license "MIT"
    requires [ { id foundry:core } { id sandbox3d:content } ]
    abi { min 10 max 10 }
    script { entry guide:scripts.main binding 3 }
}
"""


class Case:
    def __init__(self, how, package, install, guide, line, what):
        self.how, self.package, self.install, self.guide, self.line, self.what = how, package, install, guide, line, what


def manifest(package):
    return (package / "mod.fdt").read_text(encoding="utf-8")


def wrapped(text, block):
    """The example as a module, with each line where the page has it; or why it cannot be one."""
    body, lead = block.group(2), block.group(1)
    line = text.count("\n", 0, block.start(2))
    if "state_version" in body and re.search(r"^return \{", body, re.M):
        return "\n" * line + body + "\n", None
    where = WHERE.search(lead)
    if where is None:
        return None, "nothing says where this Lua belongs: name its file, or put <!-- lua: update --> above it"
    if where.group(1) not in WRAPS:
        return None, f"'{where.group(1)}' is no place for Lua: it is one of {', '.join(WRAPS)}"
    before, after = WRAPS[where.group(1)]
    # On the line of the ``` itself, which is no line of the example's.
    given = where.group(2) or ""
    before = f"{given} {before}" if where.group(1) == "fields" else f"{before}{given}"
    return "\n" * (line - 1) + f"{before}\n{body}\n{after}\n", None


def staged(package, name):
    """A script package's files beside what `fpack` made of it, as the guides copy them."""
    install = m48.installed(package)
    if (package / "scripts").is_dir():
        shutil.copytree(package / "scripts", install / name / "scripts", dirs_exist_ok=True)
    return install


def collect(args, every, plain):
    cases, lost, calls = [], [], {}
    for guide, packages in every.items():
        text = guide.read_text(encoding="utf-8")
        # A host's Zig names modules in the same way.
        for call in CALL.finditer(re.sub(r"```zig\n.*?\n```", lambda zig: "\n" * zig.group().count("\n"), text, flags=re.S)):
            if call.group(1) != "fdt":
                calls.setdefault(call.group(1), f"{guide.relative_to(m48.ROOT)}:{text.count(chr(10), 0, call.start()) + 1}")
        scripted = []
        for package, name in packages.items():
            if not re.search(r"\bbinding\s+\d", manifest(package)):
                continue
            lua = "".join(p.read_text(encoding="utf-8") for p in package.rglob("*.lua"))
            at = text.index(manifest(package).rstrip("\n"))
            scripted.append((at, package, name))
            install = staged(package, name)
            cases.append(Case("pair" if "net_session_create" in lua else "package", f"{name}:content", install, guide,
                              text.count("\n", 0, at) + 1, f"the package '{name}'"))
        for n, block in enumerate(LUA.finditer(text)):
            if m48.NAMED.search(block.group(1)):
                continue
            line = text.count("\n", 0, block.start(2)) + 1
            module, why = wrapped(text, block)
            if module is None:
                lost.append(f"{guide.relative_to(m48.ROOT)}:{line}: {why}")
                continue
            above = [(package, name) for at, package, name in scripted if at < block.start()]
            package, name = above[-1] if above else plain
            install = args.out / guide.stem / f"lua{n}"
            shutil.copytree(m48.installed(package), install)
            entry = install / name / "scripts/main.lua"
            entry.parent.mkdir(parents=True, exist_ok=True)
            entry.write_text(module, encoding="utf-8")
            cases.append(Case("fragment", f"{name}:content", install, guide, line, "the example"))
    return cases, lost, calls


def main():
    args = m48.arguments(("--show",))
    args.out, args.prefix = args.out.resolve(), args.prefix.resolve()
    every, failed = m48.check(args)

    plain = args.out / "plain/package"
    plain.mkdir(parents=True)
    (plain / "mod.fdt").write_text(PLAIN, encoding="utf-8")
    (plain / "scripts").mkdir()
    (plain / "scripts/main.lua").write_text("return {}\n", encoding="utf-8")
    install = m48.installed(plain)
    (install / "guide").mkdir(parents=True)
    code, output = m48.run([args.prefix / "bin/fpack", "--out", install / "guide.fpk", "--assets-out", install / "guide",
                            "--dependency", args.prefix / "content/core.fpk", "--dependency", args.prefix / "content/sandbox3d.fpk", plain])
    if code != 0:
        sys.exit(output)

    cases, lost, calls = collect(args, every, (plain, "guide"))
    for why in lost:
        print(f"FAILED {why}")
    # Every call the pages name, though no example reached it.
    probe = args.out / "calls"
    shutil.copytree(install, probe)
    (probe / "guide/scripts").mkdir(exist_ok=True)
    names = "".join(f"if type(foundry.{call}) ~= 'function' then none[#none + 1] = '{at}: foundry.{call}' end\n" for call, at in sorted(calls.items()))
    (probe / "guide/scripts/main.lua").write_text(
        f"local none = {{}}\n{names}if #none > 0 then error('no such call: ' .. table.concat(none, ', ')) end\n{''.join(WRAPS['file'])}\n", encoding="utf-8")
    cases.append(Case("fragment", "guide:content", probe, None, 0, f"the {len(calls)} calls the pages name"))

    (args.out / "cases.txt").write_text("".join(f"{c.how}\t{c.package}\t{c.install}\t{args.prefix / 'content'}\n" for c in cases), encoding="utf-8")
    code, output = m48.run([args.zig, "build", "-j2", "--build-file", m48.ROOT / "build.zig", "script-guides", "--", args.out])
    results = args.out / "results.txt"
    if not results.exists():
        sys.exit(f"the examples did not run\n{output}")
    said, answers = [], []
    for line in results.read_text(encoding="utf-8").splitlines():
        if line == "ok" or line.startswith("FAILED "):
            answers.append((line, said))
            said = []
        else:
            said.append(line)
    if len(answers) != len(cases):
        sys.exit(f"{len(cases)} examples were to run, and {len(answers)} did\n{output}")
    broken = 0
    for case, (answer, said) in zip(cases, answers):
        at = f"{case.guide.relative_to(m48.ROOT)}:{case.line}" if case.guide else "docs/modding"
        if args.show and said:
            print(f"{at}: {case.what} said", *said, sep="\n")
        if answer != "ok":
            broken += 1
            # The files are as deep as the page, so a line of theirs is one of the page's.
            line = re.search(r"[\w]+:[\w.]+:(\d+) — ", answer)
            if line and case.guide:
                at = f"{case.guide.relative_to(m48.ROOT)}:{line.group(1)}"
            print(f"FAILED {at}: {case.what}: {answer[7:]}")
    if code != 0 and broken == 0:
        print(f"FAILED the examples ran, and the host did not end well\n{output}")
        broken = 1
    kinds = [sum(c.how == how for c in cases) for how in ("package", "pair")]
    print(f"guides: ran {len(cases) - 1} Lua examples ({kinds[0]} packages twice, {kinds[1]} as server and client, "
          f"{len(cases) - 1 - sum(kinds)} alone) and looked up {len(calls)} calls; {broken} failed, {len(lost)} not placed")
    sys.exit(1 if failed or lost or broken else 0)


if __name__ == "__main__":
    main()
