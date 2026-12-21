#!/usr/bin/env python3
"""Assemble and run the BuildAI_Rayfield isolated tests.

The tests run the real BuildAI_Rayfield.lua under a simulated Roblox/executor
environment (virtual clock, cooperative task scheduler, mock game services
and a mock Rayfield with the pinned build's element semantics). No game
process, no network and no executor privileges are involved; executor-only
functions are mocked or absent per scenario.

Usage:
    python3 BuildAI_Rayfield/tests/run_tests.py [--luau /path/to/luau]

The Luau binary is located via --luau, $LUAU_BIN, PATH, or a local build at
/tmp/luau-src/luau-0.751/build/release/luau (see README.md "Tests").
Exit code is the test program's exit code.
"""
import argparse
import os
import pathlib
import shutil
import subprocess
import sys

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parents[1]

# Globals of the script under test, bound as wrapper-function locals so the
# harness can inject mocks (loadInto() in harness_mocks.lua passes them in
# exactly this order).
WRAPPER_PARAMS = (
    "task, warn, game, workspace, Enum, Vector3, CFrame, UDim2, Color3, "
    "getgenv, loadstring, isfile, readfile, writefile, require, "
    "setthreadidentity, firesignal, getconnections, os, Vector2"
)


def find_luau(explicit):
    candidates = []
    if explicit:
        candidates.append(explicit)
    if os.environ.get("LUAU_BIN"):
        candidates.append(os.environ["LUAU_BIN"])
    found = shutil.which("luau")
    if found:
        candidates.append(found)
    candidates.append("/tmp/luau-src/luau-0.751/build/release/luau")
    candidates.append(str(HERE / "luau"))
    for c in candidates:
        if c and pathlib.Path(c).is_file() and os.access(c, os.X_OK):
            return c
    return None


def wrap_source(name, src):
    # The farm parts contain `local B = B or ...`, so the wrapper must itself
    # be a vararg function; the mocks arrive positionally and are unpacked
    # into locals with the names the script expects as globals.
    names = [p.strip() for p in WRAPPER_PARAMS.split(",")]
    return (
        f"local function {name}(...)\n"
        f"  local {', '.join(names)} = ...\n"
        f"{src}\nend\n"
    )


def build_program():
    prelude = (HERE / "harness_mocks.lua").read_text()
    revised = (ROOT / "BuildAI_Rayfield.lua").read_text()
    tests = (HERE / "test_main.lua").read_text()
    return prelude + "\n" + wrap_source("__runRevised", revised) + "\n" + tests


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--luau", default=None, help="path to a Luau interpreter binary")
    args = ap.parse_args()

    luau = find_luau(args.luau)
    if not luau:
        print(
            "error: no Luau binary found. Install Luau (https://luau.org), "
            "or build it from source (luau-lang/luau, `make config=release luau`\n"
            "needs no CMake), then pass --luau /path/to/luau or set LUAU_BIN.",
            file=sys.stderr,
        )
        return 2

    generated = HERE / "generated_test_program.lua"
    generated.write_text(build_program())
    print(f"luau: {luau}")
    print(f"program: {generated} ({generated.stat().st_size} bytes)")
    proc = subprocess.run([luau, str(generated)], timeout=600)
    if proc.returncode != 0:
        return proc.returncode
    print("---- static architecture/security checks")
    static = subprocess.run([sys.executable, str(HERE / "static_checks.py")])
    return static.returncode


if __name__ == "__main__":
    raise SystemExit(main())
