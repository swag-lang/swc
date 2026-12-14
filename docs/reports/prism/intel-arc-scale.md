# Prism scale measurements on Intel Arc

Windows 11 build 26300, Core Ultra 9 185H with integrated Intel Arc Graphics (`8086:7d55`),
Intel driver `32.0.101.8860`. One Release run per case with the checkout's Release `swc.exe`,
Vulkan timestamps, and validation disabled. Each case renders 150 frames at 1280 × 720, with
shadow maps and screen-space lighting disabled. These measurements summarize the last 120 completed
frames. The frame period includes CPU staging and synchronous target readback. The GPU span covers
the measured render passes.

| Workload | Drawn triangles | Frame median / p95 (ms) | GPU median / p95 (ms) | Depth prepass median / p95 (ms) | Forward median / p95 (ms) |
|---|---:|---:|---:|---:|---:|
| 100 terrain tiles | 5,000,000 | 14.52 / 23.84 | 13.20 / 22.51 | 1.46 / 2.38 | 11.62 / 19.64 |
| 100 terrain tiles | 50,000,000 | 52.14 / 56.02 | 50.31 / 53.44 | 22.74 / 24.90 | 27.35 / 29.51 |
| 1,024 terrain tiles | 51,200,000 | 38.38 / 53.87 | 36.49 / 52.08 | 16.00 / 22.33 | 20.41 / 29.90 |
| 1,000 point lights | 500 | 6.12 / 6.95 | 4.64 / 5.18 | 0.16 / 0.16 | 4.39 / 4.89 |
| 10,000 point lights | 500 | 51.87 / 65.28 | 49.51 / 62.55 | 0.16 / 0.25 | 49.20 / 62.23 |
| 100 animated Fox instances | 57,600 | 2.37 / 2.79 | 0.54 / 0.60 | 0.19 / 0.21 | 0.26 / 0.29 |
| 1,000 animated Fox instances | 576,000 | 6.54 / 7.94 | 1.72 / 2.58 | 0.75 / 1.19 | 0.88 / 1.11 |

The terrain fits in one view. At roughly 50 million triangles, raising the tile count from 100
to 1,024 raised median CPU culling from 0.002 to 0.010 ms, draw preparation from 0.011 to
0.054 ms, and recording from 0.043 to 0.109 ms. The two grids use different tessellation and
the GPU medians vary. Both runs remained GPU-bound and landed below 30 frames/s. Scope
presentation, streaming and varied production geometry still need coverage for std.prism.012.

The light grids have the same 100 × 100 m footprint. The 10,000-light grid spent 1.07 / 1.58 ms
on CPU clustering and 49.20 / 62.23 ms in the forward pass. GPU cluster construction remains open.
This workload identifies light shading as the largest cost at the tested density for std.prism.022.

The Fox runs advance an independent looping clip on each instance and upload the new joint
palettes every frame. At 1,000 instances, pose evaluation took 1.40 / 1.79 ms and palette upload
1.02 / 1.21 ms. The workload stayed within 16.7 ms at p95. This result covers the lightweight
24-joint, 576-triangle Fox asset and leaves more complex characters and full scenes to std.prism.025.

## Adaptive tiles for dense lighting

The renderer subdivides the screen grid when many compact, range-bounded lights share a view.
It uses the 64 × 36 grid at 1280 × 720 for both synthetic light loads. The same depth slices,
falloff and light ordering are preserved. A broad light or a brightness-cutoff bound keeps the
coarse grid, limiting list growth.

The stock 16 × 9 grid from `9d5e403e5d` and the adaptive grid ran on the same Arc in baseline,
adaptive, adaptive, baseline order. Each process drew 150 frames at 1280 × 720. The timing window
contains 120 samples. Each cell gives median / p95 in milliseconds.

| Lights | Grid | Forward | GPU span | Frame | CPU light grid |
|---:|---|---:|---:|---:|---:|
| 1,000 | Baseline A | 4.67 / 5.71 | 4.96 / 6.01 | 6.24 / 7.16 | 0.14 / 0.23 |
| 1,000 | Adaptive A | 1.86 / 2.38 | 2.12 / 2.64 | 3.39 / 4.15 | 0.25 / 0.41 |
| 1,000 | Adaptive B | 1.78 / 2.07 | 2.03 / 2.40 | 3.76 / 4.67 | 0.39 / 0.58 |
| 1,000 | Baseline B | 5.03 / 5.85 | 5.32 / 6.18 | 6.85 / 7.66 | 0.21 / 0.28 |
| 10,000 | Baseline A | 62.69 / 91.71 | 63.05 / 92.17 | 65.84 / 94.92 | 1.15 / 1.55 |
| 10,000 | Adaptive A | 15.31 / 54.08 | 15.63 / 54.85 | 20.17 / 58.60 | 2.32 / 3.06 |
| 10,000 | Adaptive B | 44.96 / 53.58 | 45.63 / 54.35 | 48.76 / 57.83 | 1.45 / 2.42 |
| 10,000 | Baseline B | 66.00 / 103.44 | 66.39 / 103.97 | 69.19 / 107.20 | 1.24 / 1.60 |

At 1,000 lights the forward median fell 60–65% between paired runs. The 10,000-light run had
substantial median variation, while both adaptive forward p95s were about 54 ms against
92–103 ms with the coarse grid. All final PNGs matched for each light count. The images also
matched at exposure scale 0.005 with Vulkan validation enabled, revealing detail in regions
that reach near-white at default exposure. The fixture still exceeds a 16.7 ms frame budget at
10,000 lights.

The focused Release light-grid selection passed ten tests, including the switch between grid
sizes. The Vulkan `lights.swg` suite stopped at the KHR_lights_punctual point-light assertion
at line 268. The isolated `9d5e403e5d` source reproduced the same failure.

## Reproduce

From the checkout on Windows, build the scale driver under an external directory. The terrain
arguments after the frame count are the number of tiles per side and the number of quad rows
per tile. Each tile has 250 columns. The light and Fox arguments select the number of lights or
instances. Each Fox has 26 animated nodes, 24 joints and 576 triangles.

```powershell
$root = (Get-Location).Path
$bench = Join-Path $env:TEMP ("prism-scale-" + [guid]::NewGuid())
$env:SWAG_PATH = Join-Path $root 'bin'
& "$root/bin/swc.exe" build -d "$root/tools/benchmarks/render-benchmark/scale" `
  --module-file "$root/tools/benchmarks/render-benchmark/module.swg" -n prismscale -bc release `
  --out-dir "$bench/out" --work-dir "$bench/work"
$driver = "$bench/out/prismscale.exe"
$fox = "$root/bin/std/modules/prism/src/tests/fixtures/glb/khronos/fox.glb"
& $driver characters 150 1000 $fox
& $driver lights 150 10000
& $driver terrain 150 10 100
& $driver terrain 150 10 1000
& $driver terrain 150 32 100
& $driver lights 150 1000
& $driver characters 150 100 $fox
```

## Terrain geometry experiments

Three isolated Release variants used the same Intel Arc and `9d5e403e5d` control. Each timing
series alternated control, variant, variant, control. Runs drew 150 frames at 1280 × 720, with
shadow maps, screen-space lighting, validation and pipeline counters disabled. Each timing cell
gives median / p95 in milliseconds from the last 120 completed frames.

- The position-only opaque depth shader produced a byte-identical terrain PNG under Vulkan
  validation. At 50 million triangles its depth prepass medians were 22.94 and 23.09 ms against
  22.94 and 22.98 ms in the control. At 51.2 million triangles the unchanged forward pass varied
  proportionally more than the prepass, so that comparison could not isolate a speedup.
- Packing eligible resident indices into 16 bits halved their buffer size and preserved the
  rendered image on both the narrow and 32-bit fallback fixtures under Vulkan validation. At
  51.2 million triangles the GPU medians in run order were 28.68, 29.31, 43.32 and 37.07 ms. The
  variant's GPU p95s reached 66.02 and 258.33 ms against 31.46 and 54.21 ms in the control.

The single-pass prototype drew the same 50 million unmasked triangles in one opaque forward
pass. It cleared depth at the start of forward, enabled depth writes with `LessEqual`, and
removed the depth prepass. Both the fixed-camera PNG and the PNG from the last frame of the
short camera sweep matched the control byte for byte with Vulkan validation enabled. Both
variants recorded 2,903,836 forward fragment invocations at the end of that sweep.

| Run | Depth prepass | Forward | GPU span | Frame |
|---|---:|---:|---:|---:|
| Control A | 21.74 / 22.70 | 24.35 / 25.68 | 45.96 / 48.38 | 47.61 / 50.04 |
| Single pass A | — | 24.52 / 25.78 | 24.60 / 25.86 | 25.89 / 27.17 |
| Single pass B | — | 25.09 / 29.03 | 25.17 / 29.10 | 26.66 / 30.33 |
| Control B | 21.76 / 23.07 | 24.47 / 25.83 | 46.10 / 48.43 | 47.69 / 49.82 |

This establishes a single-pass opportunity for the opaque terrain fixture. A production path
still needs an eligibility rule for views with depth consumers, masked or fading geometry, and
workloads that benefit from rejecting overdraw before material shading.
