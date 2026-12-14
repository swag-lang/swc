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
