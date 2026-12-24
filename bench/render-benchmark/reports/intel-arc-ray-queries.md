# Prism ray queries on Intel Arc

Compiler: `swc-cpp` 0.1.1193, the version of its sources when this report was added. Not measured again with `swc`.

Produced by [`bench/render-benchmark`](../README.md).

## Host and workload

The Release benchmark used the Prism renderer from `123f6a6eec` on Windows 11 build 26300 with the integrated
Intel Arc Graphics of a Core Ultra 9 185H. The Vulkan adapter reports vendor `0x8086`, device
`0x7d55`, driver `101.8860`, and Vulkan `1.4.348`. It exposes `VK_KHR_ray_query` and a separate
compute queue family. The measured passes ran on the graphics queue.

## Emissive lighting

`prismbench` ran with `-load Decoded -settle-frames 120 -samples 1 -emissive-lights true
-environment-intensity 0 -shadows false`. Prism builds its triangle acceleration structures at
upload when emissive lighting and ray queries are enabled. The workload covers the Khronos
emissive strength fixture and a diffuse floor under a two-meter square emitter subdivided into a
64 by 64 grid, two triangles per cell. The panel sits two meters above the floor, gives off
radiance `{4, 3.2, 2.4}`, and faces down. The camera targets `{0, 0.65, 0}` at distance 4.4, radius 5,
yaw -20° and pitch 20°. The profiler retained 119 GPU samples for each run.

| Workload | Resolution | Emissive pass median / p95 (ms) | GPU frame median / p95 (ms) |
| --- | --- | ---: | ---: |
| Khronos emissive strength | 640 × 360 | 0.80 / 1.07 | 0.95 / 1.28 |
| 8,192 emissive triangles, run A | 640 × 360 | 0.93 / 1.13 | 1.09 / 1.32 |
| 8,192 emissive triangles | 1920 × 1080 | 9.61 / 11.37 | 10.29 / 12.10 |
| 8,192 emissive triangles, run B | 640 × 360 | 0.81 / 1.10 | 0.96 / 1.27 |

These are elapsed times for the ray-query configuration. Occlusion correctness still needs a
scene with an opaque blocker, given the independent ray-query failures below.

## Sponza diffuse GI

The checked-in Crytek Sponza fixture ran at 640 × 360 from authored camera 0, with
`-load Decoded -settle-frames 120 -samples 1 -gi true -environment-intensity 0`. Each
budget ran twice per traversal path, alternating the order. The GPU timing series retained
119 samples per run. Values below are ranges across the two runs.

| Rays per frame | Software probe trace median / p95 (ms) | Software GPU frame median / p95 (ms) | Ray-query probe trace median / p95 (ms) |
| ---: | ---: | ---: | ---: |
| 16,384 | 1.04–1.09 / 1.77–1.93 | 5.94–6.16 / 7.32–7.89 | 0.02 / 0.04 |
| 65,536 | 2.42–2.45 / 3.53–4.77 | 7.41–7.83 / 8.70–9.98 | 0.03 / 0.08 |
| 131,072 | 3.85–4.19 / 5.72–6.61 | 8.84–9.48 / 11.07–12.96 | 0.04 / 0.13 |

Both ray-query repetitions at every budget produced the exact PNG from the GI-off control.
Software traversal changed the image by 9.60, 10.61, and 10.53 mean absolute RGB codes out of
255 at the three budgets. The GI-off median GPU frame time was 3.54 ms. The ray-query times
measure a path that supplied no visible diffuse GI in this scene. The image discrepancy must
be resolved before using the times to compare traversal cost.

The focused Release Vulkan integration for the Cornell room also failed at the luminance
comparison. Earlier assertions confirmed that its software run used the software hierarchy and
the ray-query run declared a read of the top-level acceleration structure. The separate
one-triangle ray-query test read `{0, 0, 0, 0}` in place of its expected `{1, 7, 0.25, 0.25}` hit.
Its first list writes through a bindless storage descriptor without declaring the write to the
tracked encoder. The result stayed zero when an isolated replay added that write dependency
before dispatch. The cause of the one-triangle failure remains open.

## Software probe trace specialization

An isolated A/B build from `9d5e403e5d` compiled the probe trace either with both traversal
paths or with software BVH traversal only. On the Arc, Sponza ran at 640 × 360 with
`-load Decoded -settle-frames 120 -samples 1 -gi true -environment-intensity 0` and
`-probe-ray-queries false`. Both shader variants were warmed before alternating control,
variant, variant, control. Every timing series retained 119 GPU samples.

| Authored camera | Rays per frame | Probe trace median before / after (ms) | Probe trace p95 before / after (ms) | GPU frame median before / after (ms) |
| ---: | ---: | ---: | ---: | ---: |
| 0 | 65,536 | 2.834 / 2.636 | 5.189 / 4.169 | 8.487 / 8.202 |
| 0 | 131,072 | 5.363 / 4.984 | 8.749 / 7.583 | 11.512 / 11.275 |
| 1 | 65,536 | 3.587 / 3.341 | 5.606 / 5.303 | 8.627 / 8.475 |
| 1 | 131,072 | 6.335 / 5.919 | 10.779 / 10.049 | 11.681 / 11.193 |

Each cell averages the corresponding statistic from the two runs. The pass median fell
6.6–7.1% across the four configurations. All camera 1 PNGs matched byte for byte within
each budget. Three of four PNGs matched in each camera 0 set. The one-pixel differences
were at most two RGB codes in one variant run at 65,536, and four codes in one control
run at 131,072.

The production renderer creates the selected probe pipeline on first use. Frames with no
top-level acceleration structure compile software traversal alone. Frames with a top-level
structure use the existing combined shader.

The Release benchmark built from `dcef2684c3` with the production change then ran the same
65,536-ray profile under Khronos synchronization validation. Camera 1 with
`-probe-ray-queries false` matched the isolated control and variant PNG byte for byte.
Camera 0 with `-probe-ray-queries true` matched the earlier GI-off-equivalent image. Each run
reported 120 sampled probe-trace frames and zero validation messages. The specialization
preserves the known behavior of the mixed pipeline while the ray-query correctness issue
remains open.

## Probe grid wrapping

An isolated A/B build from `6ff48713da` used a bitmask to wrap signed probe coordinates on
power-of-two grids such as the default 16 × 8 × 16. The variant retained the existing
floor-based calculation for other grid sizes. Sponza ran with the software GI settings
above, with 119 samples per run after warming both shader variants and alternating them
in control, variant, variant, control order. Each table cell gives the range across two runs.

| Authored camera | Rays per frame | Probe trace median / p95, control (ms) | Probe trace median / p95, variant (ms) | GPU frame median, control / variant (ms) |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 65,536 | 2.82–2.92 / 4.88–5.02 | 2.77–2.80 / 4.41–4.83 | 7.47–7.50 / 7.21–7.46 |
| 0 | 131,072 | 3.60–3.76 / 5.17–5.37 | 3.76–4.23 / 5.29–9.24 | 8.61–8.89 / 8.97–9.76 |

All four camera 1 PNGs matched byte for byte. Camera 0 produced the same two PNGs in each
mode, with one pixel differing by at most four RGB codes. The trace improved at 65,536 rays.
Both variant runs at 131,072 rays took longer than either control, and forward timings varied
between runs. The bitmask path remained in the isolated benchmark.

## Software BVH child ordering

An isolated A/B build from `430d5b5e9c` encoded each internal node's longest bounding-box
axis in its 32-byte layout. The shader used that axis and the ray's direction signs, computed
once per hierarchy walk, to visit children in the original order. Sponza camera 1 ran at
640 × 360 with 65,536 software probe rays per frame. Both variants were warmed before running
control, variant, variant, control with 119 samples per run.

| Variant | Probe trace median / p95 (ms) | GPU frame median / p95 (ms) |
| --- | ---: | ---: |
| Control | 2.88–3.24 / 8.29–9.57 | 7.27–10.00 / 14.02–15.12 |
| Packed axis | 2.82–3.26 / 8.30–10.13 | 7.35–8.41 / 13.56–16.04 |

All four PNGs matched byte for byte. The mean of the two trace medians moved by under 0.5%,
and both ends of the p95 range rose. The packed axis remained in the isolated benchmark.

## Empty blocks in the probe schedule

During the fresh and changed sweeps, candidates set a workgroup flag before the first scan
barrier. The probe scheduler scans a 256-probe block in those sweeps only when the flag is
set. The regular sweep scans each block it reaches.

A scratch Release benchmark from `f5e3a5b94e` ran Sponza at 640 × 360 with the software GI
settings above. Steady measurements used warmed shaders and ran control, variant, variant,
control with 119 samples per run. Fresh startup ran that sequence twice with five samples
per launch while the first sweep was still spending the budget on fresh probes. Each table
cell gives the range across runs of that mode.

| Profile | Probe schedule median / p95, control (ms) | Probe schedule median / p95, variant (ms) |
| --- | ---: | ---: |
| Camera 1, 65,536 rays, steady | 0.162–0.188 / 0.176–0.400 | 0.131–0.138 / 0.164–0.330 |
| Camera 0, 131,072 rays, steady | 0.197–0.199 / 0.501–2.236 | 0.158–0.164 / 0.178–2.117 |
| Camera 1, 65,536 rays, fresh startup | 0.023–0.026 / 0.027–0.038 | 0.024–0.029 / 0.027–0.031 |

The mean of the per-run schedule medians fell 23% and 19% in the steady profiles. The p95
varied more widely and total GPU frame medians showed no consistent gain. In the dense
startup profile the mean schedule median rose by 0.0016 ms. All PNGs matched byte for byte
within each camera 1 profile. Both camera 0 variant PNGs matched one control, while the
other control differed by one pixel with a maximum channel difference of four RGB codes.

The production shader passed the Release Vulkan scheduler test and the probe cost test under
Khronos synchronization validation. The scheduler case checks ordered lists and cursors
against the CPU rule on a 576-probe volume across startup, camera motion, a lighting edit,
two empty priority sweeps, and a single changed probe in the partial block.

## Emission in the irradiance blend

A scratch Release benchmark from `4974a33ebc` packed a flag beside each ray's direction so
the irradiance shader could skip reading and accumulating zero RGB emission. Every lane in
the workgroup took the same branch for that ray. A bit-pattern check covered both signs of
zero and retained all nonzero encodings, including subnormal and non-finite values.

Each profile used 640 × 360, 65,536 software probe rays per frame, warmed shaders, and 119
samples per run in control, variant, variant, control order. The dense fixture was a closed
six-sided emissive room with a matte receiver. The table gives the range over both runs
of each mode.

| Profile | Probe irradiance median / p95, control (ms) | Probe irradiance median / p95, variant (ms) |
| --- | ---: | ---: |
| Sponza camera 1 | 0.141–0.142 / 0.178–0.180 | 0.169–0.171 / 0.230–0.296 |
| Emissive room | 0.113–0.114 / 0.146–0.148 | 0.153–0.154 / 0.221–0.503 |

Both profiles produced byte-identical PNGs across all four runs. The mean of the per-run
irradiance medians rose 21% in Sponza and 35% in the emissive room. The per-ray branch stayed
in the scratch benchmark.

A second scratch variant omitted the emission inner-loop work at pipeline compilation. It
selected the specialized shader for the tested Sponza scene by checking traced material
emission, emissive textures, unlit materials and thin glass. The emissive room selected the
general shader and produced identical PNGs. In Sponza the per-run irradiance medians were
0.141–0.146 ms in control and 0.140–0.141 ms in the variant at 65,536 rays, and
0.252–0.283 ms in control and 0.257–0.262 ms in the variant at 131,072 rays. The PNGs matched
within each profile. The median ranges overlapped and total GPU frame medians showed no
consistent gain. The scene-level specialization stayed in the benchmark.

## Streamed GI proxy batch size

Sponza ran at 640 × 360 from camera 0 with `-load Streamed -defer-meshes true -samples 1
-gi true -gi-proxy-error 0.000001 -environment-intensity 0` and a warm cook cache. The
software BVH supplied the GPU probe trace in all arms. The fine proxy bound forces the
same 262,268 traced triangles into 393 proxies, with 21.6 MB of fixed proxy levels.
Only the triangle threshold and the maximum wait of a pending batch varied.

| Batch thresholds (triangles / frames) | Updates | All proxies traced (ms) | CPU time in updates (ms) | Full detail (ms) |
| --- | ---: | ---: | ---: | ---: |
| 16,384 / 4 | 7 | 382–437 | 110–143 | 401–457 |
| 65,536 / 8 | 4 | 387–446 | 107–125 | 405–467 |
| 131,072 / 16 | 2 | 410–450 | 113–129 | 421–463 |

The first default run after warming the cook cache took 1,359 ms to trace all proxies in
eight updates, with 410 frames to full detail. The table shows the remaining three default
runs and four runs for each alternative. Larger batches halve the number of updates in the
repeats and postpone the last proxy, with no consistent reduction in CPU update time. The
renderer keeps its 65,536 triangle and eight-frame thresholds.

## Queue and Linux capability checks

The Vulkan device reports a graphics family with one queue and a compute-only family with four
queues. Both report 36 valid timestamp bits. The probe passes currently select the graphics queue.
Moving them requires synchronizing the graphics uploads used by the trace and the previous
frame's reads of the probe volume across queue families.

An isolated prototype left the trace on graphics and moved relocation, irradiance, and distance
blending to compute. It returned the probe data, constants, atlases, and temporary rays and
schedule to graphics before the frame consumed them. Sponza camera 0 ran at 640 × 360, one
sample per pixel and 65,536 rays per frame, with the screen-space passes and directional
shadows enabled. Four runs in graphics, compute, compute, graphics order each rendered 16
steady frames under Khronos synchronization validation with zero messages. The last GPU
profile in each compute run showed 0.65–0.69 ms of overlap between the three probe passes
and the G-buffer. The two graphics images matched byte for byte. The compute images differed
from graphics by 0.352–0.369 mean absolute RGB codes out of 255 and from each other by 0.172.
The candidate remains experimental. The early probe trace and the acceleration-structure
builds stayed on graphics.

The Vulkan encoder had been dropping queue-family transitions whose resource state stayed
read-only. A command-capture regression checks that both the graphics release and the compute
acquire reach `vkCmdPipelineBarrier2`. The bindless integration now waits for the graphics
upload before reading its indirect arguments on compute and explicitly transfers staged mip
texture ownership to the transfer family and back. All four bindless cases passed on the Arc
under Khronos synchronization validation.

The focused Windows checks used these commands with the checkout's Release compiler.

```powershell
python tools/tool.py std test prism -bc release --test-file device.queuefamilies.swg
$env:VK_LAYER_PATH = (Get-Command glslc).Source | Split-Path
$env:VK_LAYER_VALIDATE_SYNC = '1'
python tools/tool.py std test prism -bc release --test-file bindless.swg --test-tag integration.renderer.vulkan
```

On Ubuntu 24.04 under WSL2, `GALLIUM_DRIVER=d3d12 glxinfo -B` reports hardware OpenGL on the same
Intel Arc. It advertises `GL_EXT_memory_object_fd` and `GL_EXT_semaphore_fd`. The WSL Vulkan
loader enumerates only llvmpipe, which lacks `VK_KHR_external_semaphore_fd`. WSL's virtual DRM
node is `vgem`. This host cannot validate the opaque file descriptor sharing path used by Scope
on Linux.
