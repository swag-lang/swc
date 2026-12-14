# Prism ray queries on Intel Arc

## Host and workload

The Release benchmark used the Prism renderer from `123f6a6eec` on Windows with the integrated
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
