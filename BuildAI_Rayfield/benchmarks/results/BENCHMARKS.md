# BuildAI_Rayfield benchmarks — original vs revised

Measured by `run_benchmarks.py` running both chunks through identical mock
scenarios (virtual clock + cooperative scheduler, mock game services and mock
Rayfield; see `../tests/harness_mocks.lua`). Every number below is a **logic
count from that run** (ticks, file writes, cache misses, guarded recomputes),
deterministic and reproducible from the command at the bottom. **These are
not on-device CPU/memory timings, and no on-device gain is claimed.** Mock
Instance/Rayfield work is excluded by construction (identical in both runs);
what differs is only the script logic under test.

Original file supplied for this run: **yes**.

## Results

| # | Metric (simulated) | Original | Revised | Reading |
|---|---|---:|---:|---|
| BM1 | Status-path recomputes while window **visible**, 10 s (proxy: LocalPlayer FindFirstChild calls) | 515 | 515 | baseline incl. the unguarded pop-up/sample loop present in both |
| BM1 | Same, while window **hidden**, 10 s | 515 | 330 | original `anyOpen()` was hardcoded `true`, so nothing changed |
| BM1 | Guarded recomputes avoided while hidden (visible − hidden) | 0 | 185 | revised jobs return at their existing `Window.anyOpen()` guard via Rayfield `IsVisible()` |
| BM2 | Config writes landing **after stop()** (debounced save in flight) | 1 | 0 | original could overwrite a newer instance's file; revised drops it |
| BM3 | Motion.every mean period at hz=2 with 0.2 s of work per tick (verbatim original fixture vs revised) | 0.7 s | 0.5 s | original waits interval *after* the work (drift); revised is start-to-start |
| BM3 | Ticks in 2.5 s when the same scope is registered twice, hz=2 | 12 | 6 | original stacked two loops; revised replaces by scope |
| BM3 | Ticks in 20 s for an always-throwing job at hz=1 | 21 | 4 | revised backs off ×2/×4/×8 (fault logs were already throttled in both) |
| BM4 | Fresh deserialisations re-requesting 450 machines **forward** after inserting them (clear-all vs FIFO fixture/ real code) | 450 | 450 | original dropped the whole cache at entry 401 |
| BM4 | Same, **reverse** order (newest first) | 400 | 64 | FIFO keeps the newest entries; a forward sweep churns both (documented in REVIEW.md) |
| BM5 | Saved `buildai.hotAt` = 1000000 → value the farm logic actually gets | element only: 39 | config: 39 | original clamped only the slider *element*; the stored config fed to the farm was unclamped |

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
