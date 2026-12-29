# Prism GI in camera motion

Use this campaign when changing the renderer, screen probes, reconstruction or streaming.
The small deterministic checks live in the Prism tests. This wider Vulkan comparison
measures motion against settled images on the same path and compares two versions per path.

## Run

Build the Release driver using [Build and run](README.md#build-and-run). Keep a copy of the
reference driver outside the checkout **before** editing the renderer, then build the candidate
in a separate output directory. Use the same compiler, device, power settings and scene files.
Build each driver from its own source directory. The compiler searches the current directory
and its parents before `SWAG_PATH`. Check the standard library path with `swc info` when using
an exported source tree.
Run the commands below from the repository root with Python 3.10+, Pillow and NumPy.
The examples use Windows executable names. Each output directory must be new.

```sh
python bench/render-benchmark/test_motion.py
python bench/render-benchmark/motion.py --preflight --samples --local --baseline bench/render-benchmark/reports/gi-motion.csv
python bench/render-benchmark/motion.py --driver ../after/prismbench.exe --reference ../before/prismbench.exe --output ../gi-fixtures --repeat 3
python bench/render-benchmark/motion.py --driver ../after/prismbench.exe --reference ../before/prismbench.exe --samples --local --output ../gi-all --repeat 3
```

| Selection | Inputs | Paths per driver and repetition |
|---|---|---:|
| Default | 29 GLBs in `std/modules/prism/tests/fixtures/glb` | 58 |
| Add `--samples` | Eight external GLBs, including a second framing of Car Park | 76 total |
| Also add `--local` | Two Sponza angles and two loading modes of Bistro | 82 total |

Both optional arguments accept a scene directory and default to
`../filesamples/samples/scene3d`. Use `--list` to see filenames, cameras, lighting and steps.
The five Khronos comparison inputs are under `Prism/ComparisonInputs` within that directory.
Sponza and Bistro stay local and are never required for the default tests.
A missing requested file fails the run by default. No assets are downloaded.
Run the preflight when starting a GI validation pass. It reports every missing or mismatched
path and does not need a driver. A GLB from a separate corpus can have the same name and a
different fingerprint. A partial selection can be replayed with `--scene`; record its coverage
alongside the results.

If the sibling corpus is missing, recover the exact Sponza input from Git history into a new
scratch directory. Both Sponza views use this GLB. The preflight checks it against the archive.

```sh
samples=$(mktemp -d)
git show 4bc5bb1c72:bin/std/modules/prism/tests/fixtures/glb/mcguire/crytek-sponza.glb > "$samples/crytek-sponza.glb"
python bench/render-benchmark/motion.py --preflight --local "$samples" --scene Sponza345 --scene Sponza285 --baseline bench/render-benchmark/reports/gi-motion.csv
```

For each GI change, replay its affected paths before and after the edit, including Turn or
Travel when the change affects moving views. Include a few other scenes and rotate that sample
between changes. For a focused check add `--scene salon-cove --motion Travel`. Repeat `--scene`
for several views. Run the entire selection periodically to cover interactions outside the
sample. To save a new baseline, omit `--reference`.
Later, pass `--baseline ../gi-fixtures/metrics.csv` instead of a reference
executable. The runner checks SHA-256 for each requested GLB. The following example compares
against the archived run on Intel Arc graphics, whose timing is machine specific.

```sh
python bench/render-benchmark/motion.py --driver ../after/prismbench.exe --baseline bench/render-benchmark/reports/gi-motion.csv --output ../gi-check --scene salon-cove --repeat 3
```

For a full campaign, use `--keep-going` to attempt the other paths when an asset is unavailable
or a capture fails. `coverage.csv` tracks every requested path, including those still pending
during the run. A path contributes summary metrics once all of its requested captures finish.
An incomplete campaign exits nonzero, even when every completed path meets the thresholds.

Use a live reference for performance decisions. Driver order alternates across paths and
repetitions. Each driver gets its own Prism cache under `cache/` through `LOCALAPPDATA` on
Windows or `TMPDIR` on Linux. Keep the system idle and examine outliers in both
orders. Use `--timeout` to allow more than the default 900 seconds for a capture when
cold shader compilation or software rendering takes longer. One complete run writes
thousands of PNGs. Each path keeps its command, raw timings
and images under `<driver>/<view>/<motion>/<run>/`. The output also includes executable
hashes, `runs.csv`, median `metrics.csv`, paired `reference.csv` and `regressions.txt`.
A comparison exits nonzero for any flagged metric. A capture without a comparison only
records measurements. Check the process status before using a partial CSV.

## What to inspect

- High quality, GI enabled, render scale 0.5. The regular path uses 960 × 540, 64 warmup
  frames, 12 still captures and 32 moving frames. Turn rotates one degree per frame about
  the eye. Travel translates by 0.006 camera distances per frame, or 0.002 on Namaqualand.
  Sponza uses 1344 × 1184, 48 warmup frames and 48 moving frames at ±1.5 degrees.
- For each of four equal path segments, compare its last two frames with their individually
  settled poses. `error` is mean absolute luminance error on 0–255. `variation` measures
  changes in the signed error within each consecutive pair. `edge` and `edgevar` restrict
  these to the entering sixth of the frame. `bias` tracks brightening and darkening.
- `still` measures consecutive stationary differences. `stop1` through `stop32` compare
  recovery with frame 80 after stopping. `repeat` compares that frame with the independently
  settled final pose. `mean` guards against both images changing brightness together.
- With at least two launches, `replay` compares the eight moving images at identical poses
  against the first launch of the same driver. It reports the median of those mean absolute
  differences, excluding the first launch. A baseline without this metric still checks all
  previous limits. `runs.csv` records `load_frames` when the driver reports it. The runner warns
  when the two builds in a pair load for different numbers of frames. A shift in the sampling
  phase can change the image scores on its own. Repeat with warm caches and equal load counts to
  verify the difference.
- Inspect the saved `f.move.N.png` and `f.settled.N.png` side by side. The local checks in
  [motion.py](motion.py) cover fixed 32 × 32 patches, wall stripes, corners, seams, peaks
  and bright trails on clear backgrounds. Whole-image averages can hide these defects.
  For Relay Silver and Uplink Gold, `stripe` averages the contrast against columns
  16 pixels to either side in frames 22 and 23. The Vulkan test in
  `finalgather.motion.swg` also checks each frame for a local reversal of contrast
  across a 12-column window. A smooth shadow near a pillar can curve without
  alternating between bright and dark strips.
- `gpu`, `cpu` and `p95` are moving-frame median GPU, median CPU and 95th percentile GPU
  milliseconds. `gather` sums five pass medians. Inspect the complete pass breakdown in
  `log.txt` before attributing a slowdown.
- The initial review thresholds in `LIMITS` are new heuristics. A metric is flagged when
  its magnitude increases by more than both the absolute floor and the relative tolerance.
  Brightness is checked in both directions. For example, GPU median uses 0.25 ms and 10%,
  and error uses 0.10 luminance levels and 5%. Inspect smaller changes too. Do not refresh
  the baseline to clear a failing comparison.

## Archived campaign

The six appended rows in [the baseline](reports/gi-motion.csv) cover transparency-intersection,
transparency-layering and transparency-mask on both camera paths (Turn and Travel).
They use the Release driver at `c1935dbe4e` with the camera fitted to each scene's bounds.
The first 76 rows were scored from the original candidate
captures for the renderer changes in `215b1bfa98`, measured on top of `43ea1a81ca`
before synchronizing master. [History](reports/gi-motion-history.csv) retains the common
metrics from 109 comparisons. The first 76 use the earlier captures with the same baseline
shaders, including fresh captures for the five Khronos inputs. The 18 paired, nine reverse
and six confirmation comparisons use the two drivers. Each comparison has a `base` and an
`out` row. These are historical observations, including slow runs. The original campaign
did not use the new pass/fail thresholds. Raw captures, caches and executables stay local.

The four selected patch errors fell from 24.50 to 14.43 on Car Concept, 16.60 to 12.28
on Chronograph Watch (travel), 11.21 to 4.25 on Diffuse Transmission Plant and 12.84
to 4.36 on Playset Light Test. Watch travel variation rose by 0.052. Repeated Sponza
and Bistro timings were higher even though the full campaign's median improved.

### Separate Bistro investigation

`BistroResident` preloads geometry but still streams textures. `Bistro` streams both.
The fixed-camera diagnosis was a separate instrumented experiment outside the motion suite.
Its [measurements](reports/bistro-convergence.csv) compare camera 0 at the final Travel
pose, noon sun, 721 preparation frames and 896 fixed frames. `resident` and `stream`
correspond to the two loading modes. `repeat` reruns resident. `decoded` loads textures at
import with a 2 GiB input limit. `zero` streams geometry at zero camera and shadow error.
`exact` also sets the probe proxy error to zero before upload. The window covers x 600–629
and y 190–309. At frame 895, stream differs from resident by 1.59 levels and from decoded
by 2.12. These inputs differ in texture storage and traced geometry. Use the functional
tests in `shadowretention.swg` and `screenspace.swg` to guard the invalidation and
placement fixes without the local asset.
