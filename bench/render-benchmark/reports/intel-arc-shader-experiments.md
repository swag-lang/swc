# Prism shader experiments on Intel Arc

Compiler: version 0.1.1193, older than the current `swc`. Not measured again since.

Produced by [`bench/render-benchmark`](../README.md).

Release `prismbench`, based on `f9fef785e1`, on Windows 11 build 26300 with the integrated
Intel Arc Graphics of a Core Ultra 9 185H and driver `32.0.101.8860`. Each series ran in order
A, B, B, A at a fixed camera, with 150 steady frames per case and 120 GPU timing samples. All
times are median / p95 in milliseconds. Vulkan validation ran for the FP16 shader smoke and
was disabled during timing.

## FP16 in the opaque forward shader

The scratch build enabled Vulkan `shaderFloat16` when the physical device exposed it. An
environment-controlled shader define selected FP16 only in the opaque forward variant. In
`lighting/shaders/brdf.glsl`, the experiment converts the already clamped Schlick weight input
to half before computing its fifth power. In `renderer/shaders/material.glsl`, the affected
diffuse normal/light dot products take half three-component vectors and return a float. GGX
roughness, specular distribution and accumulated radiance use their existing float precision.
The rendered cube's compiled fragment module declares `OpCapability Float16` and passed the
Intel Vulkan validation smoke.

Crytek Sponza's atrium used 1280 × 720 output, GI and screen-space lighting, zero environment
intensity, and the same settings for each preset's pair. The table follows execution order.

| Preset | Variant | Forward | GPU span |
|---|---|---:|---:|
| Low | FP32 A | 2.80 / 3.76 | 8.28 / 9.44 |
| Low | FP16 A | 3.16 / 4.11 | 8.67 / 9.79 |
| Low | FP16 B | 3.23 / 4.12 | 8.90 / 10.07 |
| Low | FP32 B | 3.30 / 4.28 | 9.08 / 10.59 |
| High | FP32 A | 8.26 / 9.39 | 22.08 / 24.28 |
| High | FP16 A | 8.79 / 9.87 | 23.09 / 25.35 |
| High | FP16 B | 9.37 / 10.78 | 24.13 / 26.90 |
| High | FP32 B | 9.68 / 10.97 | 24.97 / 27.43 |

Forward medians rose through both sequences. Each preset's FP16 runs fall within the two FP32
runs, so the trial gives no repeatable speedup. At High the paired mean FLIP was 0.00224–0.00255,
compared with 0.00240 between the two FP32 runs. At Low the paired mean FLIP was 0.00693–0.01743,
compared with 0.01827 between FP32 runs. A Low pair reached a maximum RGB difference of 188 codes
in one channel, against 5 in the FP32 repeat. Occupancy measurements and a moving-camera image
comparison remain open. The variant stays in the scratch build.

## Sponza probe radiance cache

The same atrium used 640 × 360, one sample, 65,536 software traversal rays per frame, probe GI,
zero environment intensity and screen-space lighting disabled. Only
`GlobalIlluminationSettings.useRadianceCache` varied.

| Cache | GPU span | Probe trace | Probe radiance cache |
|---|---:|---:|---:|
| Off A | 9.17 / 11.33 | 3.15 / 5.46 | — |
| On A | 9.60 / 12.05 | 3.85 / 6.03 | 0.124 / 0.153 |
| On B | 9.58 / 11.68 | 3.79 / 5.71 | 0.122 / 0.153 |
| Off B | 8.57 / 10.64 | 3.03 / 4.44 | — |

Enabling the cache increased the paired median GPU spans by 0.42 and 1.01 ms. The cache's
dedicated update pass used about 0.12 ms. Paired mean FLIP against the cache-off image was
0.0702–0.0710, so evaluation against a transport reference is needed to judge image quality.
The setup measures software-traced probes and their optional cache. The future per-pixel gather
and the [ray-query divergence](intel-arc-ray-queries.md#sponza-diffuse-gi) are separate work.

## Procedural sky in the background

The corpus BoxInterleaved asset ran at 1280 × 720 with one sample and `-solar-hour 12`. GI,
screen-space lighting, shadows and the headlight were disabled. The clear-color and environment
background cases kept the same solar lighting under the cube and differed in what filled the
uncovered pixels.

| Background | Output pass | GPU span |
|---|---:|---:|
| Color A | 0.114 / 0.121 | 0.411 / 0.474 |
| Environment A | 0.106 / 0.116 | 0.441 / 0.503 |
| Environment B | 0.108 / 0.130 | 0.424 / 0.534 |
| Color B | 0.107 / 0.167 | 0.363 / 0.694 |

The output-pass medians sit within 0.008 ms of each other. The benchmark gives no detectable
output-pass penalty for drawing the procedural sky in this case. It isolates the background
sample while the solar lighting and environment setup are common to both paths.

## A square for each tile of the visibility buffer

The pixels that the visibility buffer resolves are drawn by tiles of 8 by 8 pixels. Two triangles cover a tile, and the
fragments of the quads on their common side run twice. A point of 8 pixels covers the same tile with one primitive.

Crytek Sponza ran at 1280 x 720 in High, with GI and screen-space lighting, on driver 32.0.101.9261. Each row has the
fragment invocations for each pixel of the view, then the lowest and the middle pass median of four alternating pairs
of runs, on a machine that was also compiling.

| Pass | Triangles | Squares | Triangles, ms | Squares, ms |
|---|---:|---:|---:|---:|
| Visibility surface | 1.43 | 1.11 | 3.63 / 6.50 | 3.27 / 4.13 |
| Forward | 1.35 | 1.07 | 24.8 / 33.8 | 19.9 / 24.7 |

The invocations do not depend on the machine: every device shades a fifth fewer fragments in both passes. No other device
was timed.

## No loop written turn by turn

`swc` writes the turns of a short loop one after the other. Without it, the Intel driver makes 15% less code for the
forward shader and 30% less for the two cluster rasterizers, but the forward pass takes the same time. On the estimates of
RADV for `navi31`, the forward shader does not change, and `filterGather` and `filterGlassReflections` cost 2.1 and 2.5
times as much. The limits stay as they are.

## What the forward pass of Sponza spends

Each row replaces one part of the shading by a constant, in High at 1280 x 720, over two or three alternating rounds. The
differences add up only roughly, since each one also changes the code around it.

| Removed part | Forward, lowest ms |
|---|---:|
| None | 14.4 to 17.6 |
| Shared lighting of the standard surfaces | 11.8 to 12.3 |
| Layered cloth, which lights itself | 7.9 |
| Both | 2.4 |
| Direct light of the cloth only | 9.6 to 10.1 |
| Shadows of the cloth only | 12.7 |
| The two lamps, for every surface | 12.1 |

The cloth covers about a quarter of the pixels and takes nearly half of the pass.

Two changes kept the image but not the time, and were not kept:

- Variants of the shared lighting without lamps, or without virtual shadow maps, have a half to a third of the code. The
  forward pass gains 2% with virtual shadow maps and 3 to 5% without, in a scene that has only a sun.
- The masking of the cloth seen from the viewer, computed once for all the lights, and its lobe, skipped for a light behind it:
  15.25 ms before and 15.20 after, the medians of seven rounds.

## A throttled machine

This laptop sometimes runs ten times slower for more than a minute, on the processor and on the GPU together, with little
load: the same plain loop goes from 30 ms to more than 300 ms. Every pass of a frame then takes ten times as long, which looks
like a slow start of the program measured. Time such a loop before and after each run, and drop the run when it is slow.
