# Prism scale measurements on Intel Arc

Compiler: `swc-cpp` 0.1.1193, the version of its sources when this report was added. Not measured again with `swc`.

Produced by [`bench/render-benchmark`](../README.md).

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
presentation, streaming and varied production geometry still need coverage for std.prism.geometry.001.

The light grids have the same 100 × 100 m footprint. The 10,000-light grid spent 1.07 / 1.58 ms
on CPU clustering and 49.20 / 62.23 ms in the forward pass. GPU cluster construction remains open.
This workload identifies light shading as the largest cost at the tested density for std.prism.shadows.001.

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

### Per-fragment light range rejection

An isolated variant rejected local lights outside their authored range after loading only the
position and range texel. The original loop loaded the record before computing attenuation. Both
arms used the adaptive grid on `6ff48713da` with the placed MSAA transition fix, at 1280 × 720
with shader fallbacks disabled. Each timing run rendered 150 frames and retained 120 samples.

| Lights | Measure | Control A | Range check A | Range check B | Control B |
|---:|---|---:|---:|---:|---:|
| 1,000 | Forward median / p95 (ms) | 1.65 / 1.91 | 1.84 / 2.55 | 1.81 / 2.10 | 1.70 / 2.09 |
| 10,000 | Forward median / p95 (ms) | 11.93 / 16.90 | 13.25 / 15.12 | 13.53 / 16.45 | 12.50 / 14.69 |

All timing captures matched byte for byte within each light count. The lower-exposure validation
captures also matched at 100, 1,000 and 10,000 lights and with a mix of punctual, area and
directional lights. The forward median rose in both series, and p95 showed no consistent gain.
The shader experiment stayed in the benchmark.

### Fitting the lighting depth slices

An isolated build from `430d5b5e9c` fitted the 24 logarithmic depth slices to the bounds of the
range-limited lights eligible for adaptive screen tiles. The tight fit padded the bounds by 1%
at each end. The capped fit also reserved at least half the camera's logarithmic depth range.
Each comparison alternated control, variant, variant, control at 1280 × 720, with 150 frames per
run and 120 timed samples. The table gives the range across each pair of runs, in milliseconds.

| Lights and fit | Forward median / p95, control | Forward median / p95, fit | Frame median / p95, control | Frame median / p95, fit |
|---|---:|---:|---:|---:|
| 1,000, tight | 1.71–1.73 / 4.38–5.28 | 1.61–1.63 / 3.88–5.54 | 3.13–3.37 / 8.16–8.41 | 3.47–3.59 / 7.60–8.86 |
| 10,000, tight | 12.77–37.60 / 16.68–58.33 | 10.41–11.77 / 16.31–24.21 | 16.82–42.39 / 22.51–63.90 | 16.50–17.06 / 21.14–26.52 |
| 10,000, capped | 13.25–13.49 / 16.38–16.82 | 12.54–12.79 / 16.31–16.67 | 17.00–18.23 / 22.14–22.89 | 16.93–17.01 / 21.04–22.04 |

Each set produced byte-identical PNGs, including its lower-exposure pair with Vulkan validation.
At 10,000 lights, the tight fit grew the index list from 79,098 to 285,429 entries in the
validation frame, and the second control timing varied sharply. The capped fit used 96,603
entries and saved about 0.7 ms in forward while increasing the CPU light-grid median by about
0.16 ms. The fits stayed in the benchmark pending evidence across other layouts and resolutions.

### Specializing forward shaders for views without shadow maps

When a view disables shadow maps, its forward shaders can omit shadow-map sampling. The
specialized shader evaluates directional-light attenuation through fog and contact shadow
visibility. The Release benchmark alternated shader variants in a single build from
`f5e3a5b94e`. Each run rendered 150 frames at 1280 × 720 and retained 120 timing samples.

| Lights | Span | Control A | Specialized A | Specialized B | Control B |
|---:|---|---:|---:|---:|---:|
| 1,000 | Forward | 1.73 / 7.00 | 0.83 / 3.35 | 0.83 / 2.85 | 1.70 / 5.11 |
| | Frame | 3.32 / 9.33 | 2.31 / 6.16 | 2.32 / 6.75 | 3.18 / 9.05 |
| 10,000 | Forward | 17.44 / 26.31 | 8.38 / 15.19 | 14.24 / 29.92 | 17.49 / 34.18 |
| | Frame | 23.33 / 31.40 | 12.63 / 18.54 | 18.63 / 33.76 | 23.88 / 38.16 |

The table gives median / p95 in milliseconds. Forward medians fell by about half at 1,000
lights. The median fell in both 10,000-light pairs, with wider variation between repeats. All
timed PNGs matched within each light count. The low-exposure Vulkan comparisons also matched
at 1,000 and 10,000 lights and with 100 mixed point, spot, area and directional lights.
The production Release build passed 27 focused functional tests and all 15 Vulkan lighting
tests, including rendered comparisons with shadow maps on and off.

### Specializing forward shaders for punctual point lights

In a view with shadow maps disabled and only punctual point lights, the forward shader reads
two texels per light for position, range and intensity. The Release A/B build from `4974a33ebc`
used the previously optimized shadow-map-free shader as its control. Both arms disabled the solar
sky. Each run rendered 150 frames at 1280 × 720 and retained 120 timing samples.

| Lights | Span | Control A | Specialized A | Specialized B | Control B |
|---:|---|---:|---:|---:|---:|
| 1,000 | Forward | 0.54 / 1.01 | 0.41 / 2.18 | 0.41 / 0.67 | 0.53 / 2.35 |
| | Frame | 1.82 / 4.81 | 1.77 / 5.04 | 1.73 / 4.50 | 1.86 / 4.95 |
| 10,000 | Forward | 3.65 / 6.03 | 2.47 / 4.77 | 2.43 / 4.89 | 3.70 / 5.96 |
| | Frame | 6.32 / 9.66 | 5.20 / 8.28 | 5.31 / 8.98 | 6.33 / 9.46 |

The table gives median / p95 in milliseconds. At 10,000 lights, forward medians fell by 32–34%
and frame medians by 16–18%. All timed PNGs matched byte for byte within each light count.
Low-exposure captures with Vulkan validation also matched, including a 1,000-light scene with
environment lighting and the mixed-light control.
The production Release build passed 28 focused functional tests and all 15 Vulkan lighting
tests. The pipeline test covers a spot, a sized point and toggling shadow maps in the same renderer.

## Reproduce

From the checkout on Windows, build the scale driver under an external directory. The terrain
arguments after the frame count are the number of tiles per side and the number of quad rows
per tile. Each tile has 250 columns. The light and Fox arguments select the number of lights or
instances. Each Fox has 26 animated nodes, 24 joints and 576 triangles.

```powershell
$root = (Get-Location).Path
$bench = Join-Path $env:TEMP ("prism-scale-" + [guid]::NewGuid())
$env:SWAG_PATH = Join-Path $root 'bin'
& "$root/bin/swc.exe" build -d "$root/bench/render-benchmark/scale" `
  --module-file "$root/bench/render-benchmark/module.swg" -n prismscale -bc release `
  --out-dir "$bench/out" --work-dir "$bench/work"
$driver = "$bench/out/prismscale.exe"
$fox = "$root/../filesamples/samples/scene3d/Prism/ComparisonInputs/ImportedScenes/Khronos/fox.glb"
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

### Opaque overdraw crossover

Repeat `terrain 150 10 1000` and add a fixed-camera scene with 1, 2, 4 and 8 overlapping opaque
planes. Use one mesh per plane with a 48 × 48 grid of quads over `[0, 100]` in X and Z. Space the
planes by 0.25 units below the nearest plane at Y = 0. Fit the camera to the fixed box from
`(0, −4, 0)` to `(100, 0, 100)`, with 82° pitch and zero yaw. Assign increasing material indices
from far to near and assert that the sorted forward draws retain that order. Cycle through base
colors `(0.25, 0.30, 0.32)`, `(0.33, 0.10, 0.07)`, `(0.08, 0.12, 0.30)` and `(0.12, 0.29, 0.14)`
from the nearest plane back. For depth index `d` (0 nearest), use bits 0, 1 and 2 of `7 - d` to
enable clearcoat (factor 0.35, roughness 0.28), sheen (color `(0.24, 0.12, 0.08)`, roughness 0.5)
and IOR 1.65 respectively. Use metallic 0.2 and roughness 0.5 for all planes, with the headlight as
the only light and shader fallbacks disabled.

The two Release binaries used the original control and single-pass prototype at 1280 × 720
with 4× MSAA. Each run rendered 150 frames and retained 120 timing samples. The table gives
median / p95 in milliseconds. Vulkan validation and pipeline counters ran separately for eight
frames per case. Every final PNG matched byte for byte, and validation reported zero messages.
The timer logs confirmed that only the control ran a depth prepass.

| Workload | Timing | Control A | Single pass A | Single pass B | Control B |
|---|---|---:|---:|---:|---:|
| 50M terrain | GPU span | 46.2363 / 48.4942 | 24.6568 / 26.6072 | 24.7398 / 26.5623 | 48.5235 / 51.0272 |
| 50M terrain | Forward | 24.3780 / 25.9131 | 24.5822 / 26.5243 | 24.6642 / 26.4873 | 26.1579 / 28.0177 |
| 50M terrain | Frame | 47.7189 / 49.8271 | 25.9095 / 27.9077 | 26.1225 / 27.7837 | 50.4823 / 53.0145 |
| 1 plane | GPU span | 0.9135 / 1.1384 | 0.7411 / 1.0180 | 0.7483 / 1.0626 | 0.8657 / 1.1533 |
| 1 plane | Forward | 0.6862 / 0.8328 | 0.6699 / 0.8372 | 0.6755 / 0.9342 | 0.6445 / 0.9220 |
| 1 plane | Frame | 2.1037 / 2.4206 | 1.8842 / 2.3339 | 1.7526 / 2.1654 | 1.9105 / 2.3176 |
| 2 planes | GPU span | 0.8744 / 1.1706 | 1.1511 / 1.4799 | 1.1060 / 1.4486 | 0.8691 / 1.0883 |
| 2 planes | Forward | 0.6478 / 0.8746 | 1.0762 / 1.3791 | 1.0314 / 1.3443 | 0.6458 / 0.7107 |
| 2 planes | Frame | 1.8940 / 2.3036 | 2.1419 / 2.8617 | 2.0708 / 2.4906 | 1.8236 / 2.3002 |
| 4 planes | GPU span | 0.9688 / 1.2722 | 1.8084 / 2.2052 | 1.7841 / 2.0856 | 0.9164 / 1.2025 |
| 4 planes | Forward | 0.7089 / 0.9439 | 1.7327 / 2.1037 | 1.7079 / 1.9677 | 0.6670 / 0.7435 |
| 4 planes | Frame | 1.7559 / 2.3018 | 2.7921 / 3.4150 | 2.7037 / 3.2816 | 1.8891 / 2.2423 |
| 8 planes | GPU span | 0.9804 / 1.0608 | 3.6734 / 4.1869 | 3.6782 / 4.0824 | 1.0136 / 1.3703 |
| 8 planes | Forward | 0.6865 / 0.7370 | 3.5920 / 4.0670 | 3.5968 / 3.9414 | 0.7124 / 1.0284 |
| 8 planes | Frame | 1.9807 / 2.3805 | 4.7197 / 5.4069 | 4.7197 / 5.4869 | 2.1206 / 2.9000 |

The control ran 327,548 forward fragment invocations at every stack depth. Single pass ran
327,548, 650,116, 1,296,064 and 2,589,304 respectively. The GPU span crossed over between
one and two planes in this fixture. A single-pass policy for opaque views needs to limit shaded
overdraw or retain the prepass when it cannot.

## Packed joint palettes and morph weights

Instance deformation places palettes back to back in the frame's storage buffer. A Fox needs
three `vec4` elements per joint for 24 joints. At 1,000 instances the bytes staged and copied
per frame fell from 16,384,000 to 1,152,000. Current and previous poses use the same layout.
A reused instance slot keeps its range when its replacement fits.

The Release control `430d5b5e9c` and packed variant ran `characters 150 100` and
`characters 150 1000` with the Fox fixture at 1280 × 720, following the command above. Each run
includes a pose update and synchronous readback per frame. Each cell gives median / p95 in
milliseconds over the last 120 completed frames.

| Fox instances | Run | Deformation upload | Frame | GPU span |
|---:|---|---:|---:|---:|
| 100 | Control A | 0.0849 / 0.1175 | 1.8098 / 5.1400 | 0.5405 / 2.6010 |
| 100 | Packed A | 0.0187 / 0.0295 | 1.7399 / 5.6310 | 0.5552 / 2.6550 |
| 100 | Packed B | 0.0193 / 0.0300 | 1.7862 / 5.6208 | 0.5380 / 2.7115 |
| 100 | Control B | 0.1034 / 0.1576 | 1.8934 / 6.8752 | 0.5350 / 2.5258 |
| 1,000 | Control A | 0.9794 / 1.1487 | 5.6378 / 10.8281 | 1.7327 / 6.7749 |
| 1,000 | Packed A | 0.0686 / 0.1132 | 4.6389 / 10.2706 | 1.8791 / 7.2307 |
| 1,000 | Packed B | 0.0664 / 0.0906 | 4.5736 / 8.9789 | 1.8895 / 6.4093 |
| 1,000 | Control B | 0.9944 / 1.1901 | 5.7406 / 11.0387 | 1.7692 / 6.8395 |

At 1,000 instances, the median frame period fell by about 1 ms. The deformation upload job
accounts for most of that gain. The GPU span covers the render passes after the upload, and
its median increased from 1.73–1.77 to 1.88–1.89 ms in this series.

Separate eight-frame Vulkan validation runs matched the final PNG byte for byte for both Fox
counts. Four Fox instances and AnimatedMorphCube also matched in the G-buffer motion-vector
view, which reads the previous pose. Vulkan validation reported zero messages. Fourteen focused
Release tests covered animation, world handoffs and adjacent or reused deformation ranges.

## Instanced skinned and morphed draws

The opaque depth, shading and shadow passes can batch deformed instances of one primitive with
matching draw state. Each instance reads its own palette and morph range from the draw table.
The G-buffer binds each instance's previous transform per draw. On Arc, the
instanced binary recorded 499 Vulkan draw commands for 300,199 instances across 150 frames at
1,000 Fox. The counters include setup and output draws.

The Release control `f5e3a5b94e` and instanced variant ran `characters 150 1000` with the Fox
fixture at 1280 × 720. The first series used control, instanced, instanced, control order. The
repeat reversed the order and used the same binaries. Each cell gives median / p95 in
milliseconds over the last 120 completed frames.

| Series | Run | Frame | GPU span | CPU recording | CPU submission |
|---|---|---:|---:|---:|---:|
| First | Control A | 5.0901 / 10.1306 | 1.7899 / 6.9286 | 0.1071 / 0.1391 | 0.4112 / 0.5681 |
| First | Instanced A | 6.6293 / 15.5597 | 1.7901 / 12.2918 | 0.0321 / 0.0643 | 0.2095 / 0.3098 |
| First | Instanced B | 7.2024 / 11.3465 | 1.7386 / 7.0078 | 0.0418 / 0.0872 | 0.2804 / 0.4130 |
| First | Control B | 7.0242 / 11.1979 | 1.7105 / 7.0287 | 0.1489 / 0.2474 | 0.5932 / 0.8722 |
| Repeat | Instanced A | 4.7522 / 11.5788 | 1.8199 / 4.2043 | 0.0199 / 0.0325 | 0.1289 / 0.2272 |
| Repeat | Control A | 5.1799 / 9.8212 | 1.8503 / 5.2430 | 0.1064 / 0.1569 | 0.3979 / 0.5515 |
| Repeat | Control B | 5.2979 / 11.4514 | 1.9036 / 7.6729 | 0.1087 / 0.1495 | 0.3734 / 0.5384 |
| Repeat | Instanced B | 4.6938 / 8.9088 | 1.8529 / 3.9823 | 0.0185 / 0.0368 | 0.1398 / 0.2462 |

The first series had substantial frame variation, including in the rigid terrain control.
Recording and submission fell in both series. In the repeat the median frame period fell by
0.43–0.60 ms and the median draw-table upload rose from 0.018–0.021 to 0.033–0.038 ms. The GPU
span medians were close and frame p95 varied across runs.

Five eight-frame Vulkan capture pairs matched byte for byte with zero validation messages.
They covered 100 and 1,000 Fox, four Fox and four AnimatedMorphCube instances in the motion-vector
view, and rigid terrain with five million triangles. The focused Release tests check batching,
mirrored pipeline separation and a reused slot whose palette range changes at the same transform.
The production build also rendered both four-instance animation scenes with a directional light
and shadow maps, running the shadow, G-buffer and forward passes without validation messages.

## Deformation shader experiments

Two isolated variants used Release control `4974a33ebc` at 1280 × 720, with 150 frames per run
and the last 120 completed frames retained. Each cell gives median / p95 in milliseconds.

| Variant and workload | Timing | Control A | Variant A | Variant B | Control B |
|---|---|---:|---:|---:|---:|
| Unrolled skinning, 1,000 Fox | GPU span | 1.5618 / 6.1191 | 1.4653 / 3.6404 | 1.5315 / 4.0834 | 1.5860 / 3.7397 |
| Unrolled skinning, 400 Fox with motion | G-buffer | 0.3477 / 2.3638 | 0.3448 / 2.2917 | 0.3305 / 2.3163 | 0.3257 / 2.3365 |
| Position-only deformation, 1,000 Fox | Depth prepass | 0.7198 / 2.9118 | 0.6941 / 2.8173 | 0.7204 / 2.7569 | 0.7932 / 4.3517 |
| Position-only deformation, 1,000 Fox | Forward | 0.6641 / 0.8039 | 0.6363 / 2.7115 | 0.6795 / 2.7161 | 0.7162 / 2.5377 |
| Position-only deformation, 400 Fox with directional shadow | Shadow | 0.2480 / 0.3002 | 0.2500 / 2.1857 | 0.2562 / 0.6413 | 0.2524 / 0.2689 |

Unrolling the four joint influences preserved accumulation order and increased the SPIR-V
size by 21% for depth and forward and 31% for the G-buffer. The smaller GPU span medians for
1,000 Fox did not carry over to a consistent frame or G-buffer gain.

Skipping normal and tangent deformation under `PASS_DEPTH` removed the matrix inverse and cut
depth vertex SPIR-V from 9,220 to 8,080 bytes. The opaque forward and G-buffer binaries
matched the control byte for byte. Forward and prepass timings varied together in the
depth-only trial. The directional shadow pass took slightly longer. Both variants stayed experimental.

All nine eight-frame Vulkan capture pairs matched byte for byte without validation messages.
The checks included skinned Fox, morph-only AnimatedMorphCube, and RiggedFigure with a rotated,
nonuniformly scaled root and animated position and normal morph offsets. The depth variant also
matched with that rig's vertex-alpha mask, directional shadow and G-buffer motion enabled.
