# Prism pixel cost on Intel Arc

## Host and workload

- Intel Core Ultra 9 185H with integrated Intel Arc Graphics (PCI `8086:7d55`), Windows 11 build 26300, Intel graphics driver `32.0.101.8860`.
- Release `prismbench` built with the checkout's Release `swc.exe`. The preset sweep used source revision `123f6a6eec928769c68e42d143129dd38f6e9172`. The resolution, sky, fog and exposure runs used the same revision plus the benchmark controls and the local Vulkan profiler changes under validation in the same campaign.
- Crytek Sponza is the checked-in `crytek-sponza.glb` (262,267 triangles, 381 meshes, 3 lights, SHA-256 `f899d1eb9ff0694f8912534a3ded9555431c9d63d3a53ff9b3ff5d2412c8016`). Cameras 0 and 1 are the atrium and upper gallery.
- Pass times come from Vulkan timestamps. Each steady-state case requests 125 frames so shader setup and scene upload at startup fall outside the 120-frame profiler window. Each table cell gives median / p95 in milliseconds. Profiling ran without the Vulkan validation layer.
- [Per-pass and per-job measurements](intel-arc-pixel-cost.csv) include the complete steady-state profiles for these runs. The driver used for the preset sweep does not emit per-series sample counts, so the CSV leaves those cells blank.

## Forward and depth at each preset

Run the measured command once for each camera and preset after building the driver as described in the [benchmark instructions](../../../tools/benchmarks/render-benchmark/README.md#build-and-run).

```powershell
& $driver $sponza $image 1280 720 125 -camera-index $camera -gi true `
  -environment-intensity 0 -screen-space true -quality $preset
```

| Camera | Preset | G-buffer | Depth prepass | Depth copy | Forward | GPU span |
|---|---|---:|---:|---:|---:|---:|
| Atrium | Low | 1.65 / 2.16 | — | 0.08 / 0.09 | 3.27 / 4.00 | 9.05 / 10.18 |
| Atrium | Medium | 2.84 / 4.59 | 1.01 / 1.58 | — | 17.57 / 31.29 | 32.38 / 60.96 |
| Atrium | High | 3.93 / 5.30 | 1.83 / 3.11 | — | 32.22 / 41.79 | 64.40 / 89.75 |
| Atrium | UltraHigh | 2.64 / 4.23 | 1.96 / 3.33 | — | 19.42 / 39.24 | 50.16 / 102.38 |
| Upper gallery | Low | 1.53 / 2.05 | — | 0.08 / 0.14 | 2.92 / 6.03 | 8.91 / 14.87 |
| Upper gallery | Medium | 1.92 / 4.10 | 0.49 / 1.30 | — | 6.75 / 24.34 | 16.81 / 56.12 |
| Upper gallery | High | 2.01 / 3.54 | 0.73 / 1.59 | — | 7.25 / 22.98 | 20.51 / 63.55 |
| Upper gallery | UltraHigh | 2.19 / 4.74 | 1.54 / 3.02 | — | 10.69 / 28.44 | 41.67 / 107.72 |

Low caps the render size at 960 × 540 and copies depth from the single-sample G-buffer. The higher presets render at the full 1280 × 720 output size in this sweep and run the multisampled prepass. Forward had the highest median of any pass in all eight runs. Probe trace had the second highest median in six runs, with 1.17–7.13 ms across the eight cases. The atrium's High and UltraHigh runs showed substantial timing variation. This sweep records one process run per cell and the order was Low through UltraHigh for each camera.

## Lighting at reduced render resolution

Use the atrium and High command above. Append `-render-scale 1` or `-render-scale 0.67` and run the cases in the order shown. Output stays at 1280 × 720. The 67% case renders at 858 × 482, about 45% of native pixels, and uses the temporal upscaler.

| Render scale | GPU span | Forward | G-buffer | Depth prepass | Diffuse trace | Reflection trace | Probe trace | Temporal upscale |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| 100% A | 22.52 / 63.30 | 9.61 / 32.32 | 2.33 / 3.84 | 0.93 / 1.86 | 0.49 / 1.56 | 0.36 / 1.11 | 2.74 / 7.89 | — |
| 67% A | 15.45 / 105.18 | 6.12 / 47.29 | 1.72 / 5.99 | 0.57 / 2.68 | 0.25 / 1.76 | 0.17 / 1.29 | 2.44 / 23.50 | 0.76 / 4.01 |
| 67% B | 18.37 / 48.01 | 7.40 / 19.99 | 1.85 / 3.12 | 0.64 / 1.24 | 0.33 / 0.80 | 0.22 / 0.59 | 3.30 / 10.59 | 0.79 / 1.89 |
| 100% B | 28.78 / 62.94 | 13.88 / 31.87 | 2.65 / 3.90 | 1.10 / 1.99 | 0.78 / 1.55 | 0.51 / 1.10 | 3.78 / 8.68 | — |

At 67%, forward's median fell by 36% and 47% in the two pairs. The screen-space diffuse and reflection traces also took less time at the median. Probe tracing targets a fixed ray budget and showed a smaller change between paired medians. One reduced-resolution trial exceeded the native p95, and the other beat it. The two comparisons against the corresponding full-resolution frames gave mean FLIP 0.04619 and 0.04623. Comparing repeats at the same scale gave 0.00281 at native size and 0.00585 at 67%. These images use a fixed camera and leave thin geometry in motion unmeasured.

## Solar sky, fog and local exposure

Use the atrium and High command above. Append `-solar-hour 12 -background-mode Environment -local-strength 0.25` for the clear noon scene, then add `-fog true` for the fog case. Repeat the clear case with `-local-strength 0` to disable the local pass while keeping metered global exposure and its default zero-stop compensation.

| Case | GPU span | Local exposure | Output |
|---|---:|---:|---:|
| Clear noon, local strength 0 | 27.272 / 47.642 | — | 0.213 / 0.305 |
| Clear noon, local strength 0.25 | 27.895 / 43.164 | 0.031 / 0.039 | 0.245 / 0.365 |
| Foggy noon, local strength 0.25 | 46.140 / 67.033 | 0.036 / 0.047 | 0.421 / 0.623 |

| Fog pass | Median / p95 |
|---|---:|
| Column depth | 0.089 / 0.125 |
| Scatter | 0.684 / 1.071 |
| Integration | 0.069 / 0.092 |
| Composite | 0.723 / 1.043 |

The four fog pass medians add to 1.565 ms. The GPU span varied by much more between runs, including in forward and other lighting passes. The procedural sky is sampled in the renderer's lighting and output passes, so the table records no separate steady-state sky pass. The first noon render took 14.48 s; subsequent same-sky runs took 0.52–1.48 s for the first frame with the cook cache warm. These startup times also include scene upload and pipeline creation.

Local strength 0.25 changed the image (mean FLIP 0.16219 against local strength 0). That difference measures the operator's strength, and does not determine whether its changes improve highlights and shadows. The strength 0.5 process reached the 40-second limit without a completed frame report. Afternoon views and halo assessment remain open.

## Remaining measurements

- The Intel adapter exposes fragment shading rate (pipeline, primitive and attachment), `shaderFloat16`, subgroups with widths from 8 to 32, and mesh shaders. The forward paths in this campaign retain full-rate shading. Variant occupancy, visibility-buffer resolve, mesh shader rasterization and compute rasterization for micro-triangles remain unmeasured.
- Both Vitrine commands using the pinned Cannon panorama were stopped before they produced a profile, including a retry with GI and traced reflections disabled. Large targets, MSAA, dense Bistro overlap and adaptive layer-budget comparisons still need measurements.
- LOD transition cost, debug draw culling and subpixel glyph shimmer are outside the completed runs above.
