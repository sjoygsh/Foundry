#!/usr/bin/env python3
"""Compiles every example in docs/modding (M48 Step 12; docs/design/public-api-v10.md §15).

    python3 scripts/m48/guides.py --prefix <install> --out <empty directory> [--host]

A block whose lead-in names a file ("`package/mod.fdt`:") is that file, written out as a reader would
and built with the guide's own flags, and so is C with an #include. Any other C block is a fragment, put in a function with the
declarations its "<!-- given: ... -->" comment names above it. C is checked as C99 and as C++17 for three
targets, and each package with a manifest is compiled by the installed fpack. `--host` also builds
each mod's library for this machine into its install directory, laid out for a host to load.

`.lua` files are written out too, as deep in their file as in their page, so that a line of one is a line
of the other. They are run by `scripts/m49/guides.py`. Not checked: `.fdt` blocks that name no file, which
show part of a record.
"""
import argparse, concurrent.futures, pathlib, re, shutil, subprocess, sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
TARGETS = ("aarch64-macos", "x86_64-windows-gnu", "x86_64-linux-gnu")
LANGUAGES = (("cc", "-std=c99", "c"), ("c++", "-std=c++17", "c++"))
STRICT = ["-pedantic", "-Wall", "-Wextra", "-Werror"]
FRAGMENT = "#include <string.h>\n#include <foundry.h>\n%s\nvoid example(void);\nvoid example(void)\n{\n%s\n}\n"
BLOCK = re.compile(r"((?:[^\n]*\n){2})```(c|fdt|lua)\n(.*?)\n```", re.S)
NAMED = re.compile(r"`([\w./]+\.(?:c|fdt|lua))`:\s*$")
GIVEN = re.compile(r"<!-- given: (.*?) -->\s*$")
COPY = re.compile(r"^cp /absolute/path/to/Foundry/(\S+)\s+(package/\S+)$", re.M)
# A guide's second form of a mod: the same content, with files of its own over it.
AGAIN = re.compile(r"^cp -R ((?:\w+/)?package) ((?:\w+/)?lua)$", re.M)


def run(command):
    done = subprocess.run([str(c) for c in command], capture_output=True, text=True)
    return done.returncode, done.stdout + done.stderr


def extract(guide, out):
    """Writes a guide's files under out/<guide>/<mod>, and returns its C sources and packages."""
    text, sources, packages = guide.read_text(encoding="utf-8"), [], {}
    # In a guide with two mods, the second's files are named from its own directory.
    first = out / guide.stem / "first"
    for n, block in enumerate(BLOCK.finditer(text)):
        lead, kind, body = block.groups()
        named = NAMED.search(lead)
        if named is None and kind != "c":
            continue
        if named is None:
            whole = "#include" in body
            given = GIVEN.search(lead)
            path = out / guide.stem / f"fragment{n}.c"
            # A fragment may declare what it does not go on to use.
            body = body if whole else FRAGMENT % (given.group(1) if given else "", body)
        else:
            rel = pathlib.PurePosixPath(named.group(1))
            own = len(rel.parts) > 1 and rel.parts[0] not in ("package", "scripts")
            path = (out / guide.stem if own else first) / rel
            if not own and kind != "c" and rel.parts[0] != "package":
                path = first / "package" / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        above = "\n" * text.count("\n", 0, block.start(3)) if kind == "lua" else ""
        path.write_text(above + body + "\n", encoding="utf-8")
        if kind == "c":
            sources.append((path, named is None and not whole))
        elif path.name == "mod.fdt":
            packages[path.parent] = re.search(r"foundry:mod\s+(\w+):", body).group(1)
    for source, target in COPY.findall(text):
        target = first / target
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(ROOT / source, target)
    for source, target in AGAIN.findall(text):
        source = first / source if source == "package" else out / guide.stem / source
        for path in [p for p in source.rglob("*") if p.is_file()]:
            to = out / guide.stem / target / path.relative_to(source)
            to.parent.mkdir(parents=True, exist_ok=True)
            if not to.exists():
                shutil.copyfile(path, to)
    return sources, packages


def installed(package):
    """Where a package is compiled to, beside it."""
    return package.parent / ("install" if package.name == "package" else f"install-{package.name}")


def arguments(extra=()):
    args = argparse.ArgumentParser()
    args.add_argument("--prefix", type=pathlib.Path, required=True)
    args.add_argument("--out", type=pathlib.Path, required=True)
    args.add_argument("--zig", default="zig")
    for flag in ("--host", *extra):
        args.add_argument(flag, action="store_true")
    args = args.parse_args()
    if args.out.exists() and any(args.out.iterdir()):
        sys.exit(f"{args.out} is not empty")
    return args


def check(args):
    """Writes every guide out and compiles it: each guide's packages by name, and how many checks failed."""
    every = {}
    include, jobs, counts = f"-I{args.prefix / 'include'}", [], [0, 0, 0]
    for guide in sorted((ROOT / "docs/modding").glob("*.md")):
        sources, packages = extract(guide, args.out)
        every[guide] = packages
        for path, fragment in sources:
            counts[fragment] += 1
            unused = ["-Wno-unused"] if fragment else []
            for driver, standard, language in LANGUAGES:
                for target in TARGETS:
                    jobs.append((f"{path.relative_to(args.out)} {standard} {target}",
                                 [args.zig, driver, standard, "-x", language, "-target", target, *STRICT, *unused,
                                  include, "-c", path, "-o", path.with_suffix(f".{language}.{target}.o")]))
        for package, name in packages.items():
            counts[2] += 1
            install = installed(package)
            (install / name).mkdir(parents=True)
            # Sounds are named by the package and ship as they are: fpack copies none.
            if (package / "sounds").is_dir():
                shutil.copytree(package / "sounds", install / name / "sounds")
            dependencies = [d for f in ("core.fpk", "sandbox.fpk", "sandbox3d.fpk") for d in ("--dependency", args.prefix / "content" / f)]
            jobs.append((f"{package.relative_to(args.out)}",
                         [args.prefix / "bin/fpack", "--out", install / f"{name}.fpk", "--assets-out", install / name,
                          "--work", package.parent / "work", *dependencies, package]))
            library = package.parent / f"{name}.c"
            if args.host and library.exists():
                suffix = {"darwin": ("lib", ".dylib"), "win32": ("", ".dll")}.get(sys.platform, ("lib", ".so"))
                jobs.append((f"{library.relative_to(args.out)} library",
                             [args.zig, "cc", "-std=c99", *STRICT, "-fPIC", "-shared", include,
                              "-o", install / name / f"{suffix[0]}{name}{suffix[1]}", library, "-lm"]))
    failed = 0
    with concurrent.futures.ThreadPoolExecutor(4) as pool:
        for (what, _), (code, output) in zip(jobs, pool.map(lambda job: run(job[1]), jobs)):
            if code != 0:
                failed += 1
                print(f"FAILED {what}\n{output}")
    print(f"guides: {counts[0]} C files, {counts[1]} C fragments, {counts[2]} packages; {len(jobs)} checks, {failed} failed")
    return every, failed


def main():
    sys.exit(check(arguments())[1] != 0)


if __name__ == "__main__":
    main()
