#!/usr/bin/env python3
"""Run the BuildAI_Rayfield before/after benchmarks under simulation.

Method (see results/BENCHMARKS.md): the original and revised chunks are run
through identical mock scenarios on a virtual clock with a cooperative task
scheduler (tests/harness_mocks.lua). Every number printed is a logic count
(ticks, writes, cache misses, guarded recomputes) measured during that run —
deterministic and reproducible. These are NOT on-device CPU/memory timings;
no such claim is made anywhere in this repository.

Usage:
    python3 BuildAI_Rayfield/benchmarks/run_benchmarks.py \
        --orig /path/to/BuildAI_Rayfield.txt [--luau /path/to/luau]

--orig is optional: without the original file, the original-vs-revised rows
are skipped and the Motion/machineCache reference fixtures (copied verbatim
from the original, labelled as such) still run.
Outputs: results/results.json and results/BENCHMARKS.md (deterministic).
"""
import argparse
import json
import os
import pathlib
import shutil
import subprocess
import sys

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parents[1]
RESULTS = HERE / "results"

WRAPPER_PARAMS = (
    "task, warn, game, workspace, Enum, Vector3, CFrame, UDim2, Color3, "
    "getgenv, loadstring, isfile, readfile, writefile, require, "
    "setthreadidentity, firesignal, getconnections, os, Vector2"
)


def wrap_source(name, src):
    names = [p.strip() for p in WRAPPER_PARAMS.split(",")]
    return (
        f"local function {name}(...)\n"
        f"  local {', '.join(names)} = ...\n"
        f"{src}\nend\n"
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
    candidates.append(str(HERE.parent / "tests" / "luau"))
    for c in candidates:
        if c and pathlib.Path(c).is_file() and os.access(c, os.X_OK):
            return c
    return None


def fmt(v):
    return "—" if v is None else str(v)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--orig", default=None, help="path to the original BuildAI_Rayfield.txt")
    ap.add_argument("--luau", default=None)
    args = ap.parse_args()

    luau = find_luau(args.luau)
    if not luau:
        print("error: no Luau binary found (see tests/README in BuildAI_Rayfield/README.md)", file=sys.stderr)
        return 2

    prelude = (HERE.parent / "tests" / "harness_mocks.lua").read_text()
    revised = (ROOT / "BuildAI_Rayfield.lua").read_text()
    bench = (HERE / "bench_main.lua").read_text()

    if args.orig:
        orig_src = pathlib.Path(args.orig).read_text()
        orig_wrap = wrap_source("__runOrig", orig_src)
        has_orig = "true"
    else:
        orig_src = None
        orig_wrap = "local function __runOrig(...) return nil end\n"
        has_orig = "false"

    program = (
        prelude
        + "\n"
        + wrap_source("__runRevised", revised)
        + "\n"
        + orig_wrap
        + f"\nlocal HAS_ORIG = {has_orig}\n"
        + bench
    )
    generated = HERE / "generated_bench_program.lua"
    generated.write_text(program)
    proc = subprocess.run([luau, str(generated)], timeout=900, capture_output=True, text=True)
    sys.stdout.write(proc.stdout)
    if proc.returncode != 0:
        sys.stderr.write(proc.stderr)
        print(f"benchmark program failed with exit code {proc.returncode}", file=sys.stderr)
        return proc.returncode

    results = {}
    for line in proc.stdout.splitlines():
        if line.startswith("RESULT "):
            parts = line.split(" ", 2)
            if len(parts) == 3:
                raw = parts[2].strip()
                try:
                    value = int(raw)
                except ValueError:
                    try:
                        value = float(raw)
                    except ValueError:
                        value = raw
                results[parts[1]] = value

    RESULTS.mkdir(parents=True, exist_ok=True)
    meta = {
        "orig_supplied": bool(orig_src),
        "luau": str(luau),
        "note": "Simulated logic counts on a virtual clock (see BENCHMARKS.md). Not on-device timings.",
    }
    (RESULTS / "results.json").write_text(json.dumps({"meta": meta, "results": results}, indent=2) + "\n")

    def r(key):
        return results.get(key)

    md = f"""# BuildAI_Rayfield benchmarks — original vs revised

Measured by `run_benchmarks.py` running both chunks through identical mock
scenarios (virtual clock + cooperative scheduler, mock game services and mock
Rayfield; see `../tests/harness_mocks.lua`). Every number below is a **logic
count from that run** (ticks, file writes, cache misses, guarded recomputes),
deterministic and reproducible from the command at the bottom. **These are
not on-device CPU/memory timings, and no on-device gain is claimed.** Mock
Instance/Rayfield work is excluded by construction (identical in both runs);
what differs is only the script logic under test.

Original file supplied for this run: **{'yes' if orig_src else 'no (original rows skipped)'}**.

## Results

| # | Metric (simulated) | Original | Revised | Reading |
|---|---|---:|---:|---|
| BM1 | Status-path recomputes while window **visible**, 10 s (proxy: LocalPlayer FindFirstChild calls) | {fmt(r('hidden_orig_visible_finds_10s'))} | {fmt(r('hidden_rev_visible_finds_10s'))} | baseline incl. the unguarded pop-up/sample loop present in both |
| BM1 | Same, while window **hidden**, 10 s | {fmt(r('hidden_orig_hidden_finds_10s'))} | {fmt(r('hidden_rev_hidden_finds_10s'))} | original `anyOpen()` was hardcoded `true`, so nothing changed |
| BM1 | Guarded recomputes avoided while hidden (visible − hidden) | {fmt(r('hidden_orig_guarded_finds_avoided'))} | {fmt(r('hidden_rev_guarded_finds_avoided'))} | revised jobs return at their existing `Window.anyOpen()` guard via Rayfield `IsVisible()` |
| BM2 | Config writes landing **after stop()** (debounced save in flight) | {fmt(r('saveafterstop_orig_writes'))} | {fmt(r('saveafterstop_rev_writes'))} | original could overwrite a newer instance's file; revised drops it |
| BM3 | Motion.every mean period at hz=2 with 0.2 s of work per tick (verbatim original fixture vs revised) | {fmt(r('motion_drift_orig_mean_period'))} s | {fmt(r('motion_drift_rev_mean_period'))} s | original waits interval *after* the work (drift); revised is start-to-start |
| BM3 | Ticks in 2.5 s when the same scope is registered twice, hz=2 | {fmt(r('motion_dedupe_orig_ticks_2_5s'))} | {fmt(r('motion_dedupe_rev_ticks_2_5s'))} | original stacked two loops; revised replaces by scope |
| BM3 | Ticks in 20 s for an always-throwing job at hz=1 | {fmt(r('motion_fail_orig_ticks_20s'))} | {fmt(r('motion_fail_rev_ticks_20s'))} | revised backs off ×2/×4/×8 (fault logs were already throttled in both) |
| BM4 | Fresh deserialisations re-requesting 450 machines **forward** after inserting them (clear-all vs FIFO fixture/ real code) | {fmt(r('machine_orig_forward_deser'))} | {fmt(r('machine_rev_forward_deser'))} | original dropped the whole cache at entry 401 |
| BM4 | Same, **reverse** order (newest first) | {fmt(r('machine_orig_reverse_deser'))} | {fmt(r('machine_rev_reverse_deser'))} | FIFO keeps the newest entries; a forward sweep churns both (documented in REVIEW.md) |
| BM5 | Saved `buildai.hotAt` = 1000000 → value the farm logic actually gets | element only: {fmt(r('config_hotAt_orig_element_value'))} | config: {fmt(r('config_hotAt_rev_config_value'))} | original clamped only the slider *element*; the stored config fed to the farm was unclamped |

## Method & limits

- Identical mocks, virtual time and scenario triggers for both chunks
  (BM2 uses the same Full-auto button click; BM1 the same data-less farm).
- BM3/BM4 originals are the original code copied verbatim into the bench
  (labelled fixtures), because the original chunk exposes no test hook —
  the revised side always runs the shipped code.
- Absolute counts depend on the mock farm being data-less (status line reads
  short-circuit); the *differences* are the logic under test. On a real
  phone the same guards also skip `statusLine()` string building, scans and
  Rayfield `:Set` calls, but the size of that win in milliseconds/frames was
  **not** measured here and must be measured on device before being claimed.

## Reproduce

```
python3 BuildAI_Rayfield/benchmarks/run_benchmarks.py --orig /path/to/BuildAI_Rayfield.txt
python3 BuildAI_Rayfield/tests/run_tests.py   # 26 simulated tests + static checks
```
"""
    (RESULTS / "BENCHMARKS.md").write_text(md)
    generated.unlink(missing_ok=True)
    print(f"wrote {RESULTS / 'BENCHMARKS.md'} and {RESULTS / 'results.json'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
