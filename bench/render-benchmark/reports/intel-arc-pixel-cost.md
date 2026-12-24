# Prism pixel cost on Intel Arc

Compiler: `swc-cpp` 0.1.1193, the version of its sources when this report was added. Not measured again with `swc`.

Produced by [`bench/render-benchmark`](../README.md).

## Host and workload

- Intel Core Ultra 9 185H with integrated Intel Arc Graphics (PCI `8086:7d55`), Windows 11 build 26300, Intel graphics driver `32.0.101.8860`.
- Release `prismbench` built with the checkout's Release `swc.exe`. The preset sweep used source revision `123f6a6eec928769c68e42d143129dd38f6e9172`. The resolution, sky, fog and exposure runs used the same revision plus the benchmark controls and the local Vulkan profiler changes under validation in the same campaign.
- Crytek Sponza is the local comparison input `crytek-sponza.glb` (262,267 triangles, 381 meshes, 3 lights, SHA-256 `f899d1eb9ff0694f8912534a3ded9555431c9d63d3a53ff9b3ff5d2412c8016`). Cameras 0 and 1 are the atrium and upper gallery.
- Pass times come from Vulkan timestamps. Each steady-state case requests 125 frames so shader setup and scene upload at startup fall outside the 120-frame profiler window. Each table cell gives median / p95 in milliseconds. Profiling ran without the Vulkan validation layer.
- [Per-pass and per-job measurements](intel-arc-pixel-cost.csv) include the steady-state Sponza and transparency profiles and the LOD transition summaries. The driver used for the initial preset sweep leaves sample counts blank.

## Forward and depth at each preset

Run the measured command once for each camera and preset after building the driver as described in the [benchmark instructions](../README.md#build-and-run).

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

### Skipping foreground tone mapping at zero coverage

The output shader can write the display background once it has added any bloom and confirmed zero scene coverage. This skips the local exposure lookup and foreground tone curve for those pixels. Positive coverage keeps the display-space blend, including the contribution from low-opacity geometry.

The Release benchmark used `430d5b5e9c` and the shader change. Both builds used one sample, immediate exposure adaptation, and disabled GI, screen-space effects, contact shadows and upscaler sharpening. All cases used local strength `0.25` and a color background of `(0.16, 0.21, 0.28, 0.5)`. Warm each executable with six frames and measure 125 frames per run in the order before, after, after, before. Each GPU timestamp series contains 120 samples.

- **BoxInterleaved** at 1920 × 1080 used Medium, target `(0, 0, 0)`, distance `3.8`, radius `1`, yaw `−30`, pitch `15`, render scale `1` and bloom off. The output alpha matched the clear background on 90.8% of pixels.
- **Dense HDR chart** at 2560 × 1440 used UltraHigh, Agx, environment intensity `0`, exposure `1`, target `(0, 0, 0)`, distance `1.8`, radius `2.3`, yaw and pitch `0`, and bloom off. The scene had 35 emissive quads on a seven-by-five grid in the XY plane, spaced `0.68` and `0.49` units, with half-extents `(0.339, 0.244)`. Emissive strengths ranged from `0` to `59000`. Output was opaque on 99.1% of pixels.
- **Sparse HDR chart** kept the dense chart settings, moved the camera to distance `7`, retained preset bloom and added two emissive quads with opacity `0.001` and `0.5`. The output alpha matched the clear background on 80.2% of pixels.

Each cell gives the median and p95 in milliseconds.

| Workload | Span | Before A | After A | After B | Before B |
|---|---|---:|---:|---:|---:|
| BoxInterleaved | Output | 0.2372 / 0.2694 | 0.1681 / 0.2923 | 0.1648 / 0.1960 | 0.2326 / 0.2772 |
| | Whole GPU | 0.8198 / 3.2311 | 0.7591 / 3.0716 | 0.7429 / 3.3603 | 0.8053 / 3.8732 |
| Dense HDR chart | Output | 0.4811 / 0.9362 | 0.4633 / 0.9015 | 0.4664 / 0.4939 | 0.4568 / 0.8992 |
| | Whole GPU | 1.5723 / 6.7898 | 1.5402 / 4.9836 | 1.5388 / 3.7117 | 1.5303 / 5.8359 |
| Sparse HDR chart | Output | 0.7901 / 1.0674 | 0.5276 / 0.6416 | 0.5265 / 0.6495 | 0.7182 / 1.0090 |
| | Whole GPU | 2.2059 / 6.7348 | 1.8739 / 6.0421 | 1.8552 / 6.8935 | 2.0663 / 6.6490 |

Median output time fell 29% on BoxInterleaved and 27–33% on the sparse chart. Both dense-chart medians fell inside the baseline repeat range. The four images matched byte for byte on BoxInterleaved and the dense chart. The sparse chart kept identical alpha in all four captures. Its RGB values varied on repeats of the same executable, with mean absolute differences across RGBA of 0.062 and 0.064 eight-bit codes. The corresponding cross-build differences were 0.059 and 0.081.

The native Vulkan test isolates the output pass with constant bloom data and compares RGBA32Float readback against expected display-space values at coverage `0`, `0.001`, `0.5` and `1`, with bloom off and on. All five Release Vulkan tone mapping and post-process cases passed after rebuilding the module on `a2130f8c61` with the change.

An earlier experiment cached squared luminance and its reciprocal for the local range filter. Its deterministic images matched byte for byte, and the 1440p output medians rose from `0.453–0.467 ms` to `0.495–0.496 ms`.

### Reducing contention in the exposure histogram

Each group of 64 invocations now distributes its weighted counts across four interleaved counters per histogram bin. A group sums the four integers before issuing at most one global atomic addition per bin. Local storage grows from 256 bytes to 1 KiB per group.

The Release benchmark used `f5e3a5b94e` and the shader change. Both builds set immediate exposure adaptation and switched off bloom and temporal anti-aliasing after applying UltraHigh. Local exposure was set to `0`. The preset overrides the CLI sample, GI, screen-space and shadow options, so those features kept their UltraHigh settings in the measured runs. Warm each build with six frames and then run before, after, after, before at 125 frames. Each GPU timestamp series contains 120 samples.

```powershell
& $driver $asset $image $width $height 125 -quality UltraHigh -samples 1 `
  -gi false -screen-space false -shadows false -environment-intensity 0 `
  -exposure 1 -local-strength 0 -background-mode Color -background 0.16 0.21 0.28 0.5
```

- **BoxInterleaved** at 1921 × 1081 used `-target 0 0 0 -distance 3.8 -radius 1 -yaw -30 -pitch 15 -headlight 2`.
- **Dense HDR chart** at 2560 × 1440 reused the grid above with `-target 0 0 0 -distance 1.8 -radius 2.3 -yaw 0 -pitch 0`.
- **Crytek Sponza** at 1280 × 720 used `-camera-index 1 -headlight 2`.

| Workload | Span | Before A | After A | After B | Before B |
|---|---|---:|---:|---:|---:|
| BoxInterleaved | Exposure | 0.1242 / 0.1416 | 0.0472 / 0.0583 | 0.0484 / 0.0547 | 0.1341 / 0.1468 |
| | Whole GPU | 8.5084 / 14.9444 | 11.2223 / 17.4895 | 9.1682 / 14.8853 | 8.3044 / 15.7667 |
| Dense HDR chart | Exposure | 0.2864 / 5.5216 | 0.0973 / 0.2207 | 0.1787 / 0.2943 | 0.3259 / 2.6443 |
| | Whole GPU | 65.1442 / 92.6205 | 62.2071 / 136.7377 | 112.0942 / 212.5342 | 66.4939 / 108.1476 |
| Crytek Sponza | Exposure | 0.1168 / 0.1756 | 0.0341 / 0.0374 | 0.0357 / 0.0792 | 0.0640 / 0.1139 |
| | Whole GPU | 67.7373 / 125.4686 | 36.7991 / 48.7091 | 44.3858 / 97.9699 | 40.0742 / 75.3860 |

The measured pass includes both the histogram and the exposure resolve. Its median fell 44–71% across the paired runs. Whole-frame timing varied substantially across repeats.

Every timed BoxInterleaved and HDR chart PNG matched byte for byte. Sponza kept the same alpha in all four captures. Mean absolute differences across RGBA were at most 0.000009 eight-bit codes, including the two candidate repeats. Separate two-frame captures with Vulkan validation enabled matched byte for byte within all three workloads.

The native Vulkan regression reads all 64 histogram bins before the exposure resolve and compares each integer against the CPU-weighted reference. It checks both an all-black image and one that populates every bin at 35 × 21, clipping workgroups on both edges. All six Release Vulkan tone mapping and post-process cases passed after rebuilding the module on `ef53f135fa` with the change.

### Experimental reuse of bloom downsample boxes

On `4974a33ebc`, cache the 2 × 2 box averages of the 13-tap bloom downsample in workgroup memory. A full 8 × 8 output group uses 181 distinct boxes across its two source-corner grids, down from 832 evaluations. The prototype uses a separate pipeline from the same GLSL source for downsample levels at least 16 × 16, created on first use. Smaller downsamples and all upsamples use the original pipeline. Both paths use the same filter weights and edge clamping.

Set UltraHigh, Agx, environment intensity `0`, exposure `1` and color background `(0.16, 0.21, 0.28, 0.5)`. In both scratch drivers, override the preset to use one sample and six bloom levels at intensity `0.125`. Disable GI, screen-space effects, shadows, contact shadows, exposure metering and sharpening. For BoxInterleaved at 61 × 57, use `-target 0 0 0 -distance 3.8 -radius 1 -yaw -30 -pitch 15 -headlight 2`. For the dense HDR chart at 2560 × 1440, use its camera above. For Crytek Sponza at 1601 × 901, use `-camera-index 1 -headlight 12`. Warm each executable with six frames, then capture 125 frames in the order before, after, after, before, with 120 GPU samples per run and Vulkan validation disabled for timing.

| Workload | Span | Before A | After A | After B | Before B |
|---|---|---:|---:|---:|---:|
| BoxInterleaved | Bloom | 0.0476 / 0.0498 | 0.0463 / 0.0498 | 0.0465 / 0.0494 | 0.0468 / 0.0504 |
| | Whole GPU | 0.1061 / 0.1096 | 0.1029 / 0.1092 | 0.1038 / 0.1098 | 0.1034 / 0.1320 |
| Dense HDR chart | Bloom | 0.7583 / 3.0380 | 0.5429 / 0.7532 | 0.5470 / 0.7723 | 0.7499 / 1.0079 |
| | Whole GPU | 2.0185 / 5.2117 | 1.7797 / 4.2941 | 1.8107 / 3.9135 | 1.9861 / 3.9968 |
| Crytek Sponza | Bloom | 0.3418 / 0.5883 | 0.2765 / 2.3045 | 0.2775 / 0.3349 | 0.3557 / 0.3815 |
| | Whole GPU | 2.7576 / 7.5570 | 2.7702 / 8.3233 | 2.7422 / 8.2627 | 2.8240 / 7.1157 |

Median bloom time fell 27–28% on the dense HDR chart and 19–22% on Sponza. The tiny control had byte-identical PNGs and similar timings. Sponza’s two cross-build PNG comparisons averaged about 0.239 eight-bit codes across RGBA, against less than 0.001 within either build. Cross-build differences on the HDR chart averaged 1.87–2.20 codes, with repeat differences of 0.15 and 0.54. Alpha matched for all captures.

The isolated Vulkan downsample agreed with an independent CPU kernel to `0.00001` on a 67 × 71 patterned source, for both sampled-texture and storage-buffer input, including partial workgroups. A same-executable comparison of the full bloom chain also matched exactly at 135 × 135. For that test, paint a 22 × 24 rectangle at the lower right with linear RGB `(4096, 0.125, 3.5)` over `(0.003, 0.25, 0.5)`, use six levels at intensity `1`, and compare the raw buffers for the legacy and tiled paths before interpreting the PNG.

At 903 × 903, the same control failed full-chain parity. The final upsampled 14 × 14, 28 × 28 and 56 × 56 levels matched exactly. At 112 × 112, 8,808 of 50,176 components differed across paths and 864 differed between tiled repeats. At the final 451 × 451 level, 63,653 components differed between legacy repeats and 91,855 between tiled repeats. The experiment remains out of production pending isolation of the first divergent dispatch.

### Reusing column reach at 128 fog slices

At 128 slices, injection and integration share a 2D image of the farthest visible depth in each column and its neighbours. The maximum over four of these entries gives the same extent as the depth halo around a two-by-two probe block. The exploratory comparison at 64 slices was mixed, and the extra dispatch outweighed the injection gain in the smaller no-probe case.

The final Release comparison used `161e7cc291` and the guarded change. Render Crytek Sponza camera 1 at 960 × 540 and UltraHigh with fog, procedural noon sky, an environment background, environment intensity zero and local exposure strength 0.25. Both bench builds set wind to zero and metered exposure adaptation to immediate. Warm each build and run before, after, after, before at 125 steady frames, giving 120 samples per timed pass.

| Workload | Injection | Column reach | Sum of all fog pass medians | GPU span |
|---|---:|---:|---:|---:|
| Before A | 0.972 / 1.113 | — | 1.549 | 18.226 / 19.791 |
| After A | 0.601 / 0.759 | 0.015 / 0.017 | 1.201 | 18.422 / 22.017 |
| After B | 0.566 / 0.759 | 0.015 / 0.017 | 1.153 | 18.190 / 20.664 |
| Before B | 0.951 / 1.276 | — | 1.525 | 18.429 / 22.966 |

Pass and GPU spans give median / p95 in milliseconds. The new column pass took 0.015 ms at the median. Combined fog medians fell 22–24% and whole-frame medians stayed near 18.2–18.4 ms. In the complete temporal scene, repeated renders of the same executable varied by 0.245–0.343 RGB codes on average. Cross-executable pairs varied by 0.102 and 0.487 codes.

The deterministic comparison used the first 1009 × 557 frame at UltraHigh with shadows configured by the preset, fixed exposure 0.25, the Clamp tone mapper, a 100-unit headlight, density noise and wind off, and sky, bloom, screen-space effects and jitter off. Baseline and candidate PNGs matched byte for byte with probes disabled and again with probes enabled. Vulkan validation reported no messages. The native point-light test ran both 64 and 128 slices on a 65 × 49 target and checked that only 128 slices scheduled the shared reach pass.

Fresh Release native builds of the baseline and change each passed all six fog integration cases with Vulkan validation. Two earlier main-checkout runs stopped at `vkQueueSubmit2` in the Medium sky test. The failure did not recur in the isolated native runs or after rebuilding the main-checkout module.

## Debug draw culling and glyph sampling

The DebugDraw probe used a Release Vulkan renderer on `f9fef785e1061ea18cc7bb8e52290a98d50eab8c` with the profiling changes under validation in the same campaign. Render a 320 × 180 single-sample black view with a triangle out of sight, no sky or screen lighting, and the `Clamp` tone mapper. Place the camera eight units in front of the origin with scene radius ten. Add one retained debug batch containing a visible two-pixel white line from `(-1, 0, 0)` to `(1, 0, 0)`, then 262,144 two-pixel red lines. For line index `i`, the red line starts at `(40 + (i % 128) × 0.01, ((i / 128) % 64) × 0.01, 0)` using integer division, and ends 0.1 units farther along X and Y. Render the same batch for 125 frames with `Overlay.setCulling` off, on, on and off.

| Culling | GPU span | Cull blocks | Debug draw | CPU upload per frame |
|---|---:|---:|---:|---:|
| Off A | 0.425 / 1.149 | — | 0.382 / 1.082 | 16,400 B |
| On A | 0.096 / 0.116 | 0.016 / 0.018 | 0.020 / 0.027 | 0 B |
| On B | 0.093 / 0.096 | 0.016 / 0.017 | 0.020 / 0.021 | 0 B |
| Off B | 0.433 / 0.523 | — | 0.400 / 0.490 | 16,400 B |

Each series has 120 GPU samples. The four images matched pixel for pixel and contained the white line. The workload places nearly every block outside the view. A view with more visible blocks may save less.

For glyphs, draw `Measurement 0123456789` in the embedded regular face in white at 5, 7, 9 and 14 px with no padding or background. Use `Writer.screenText` with anchor `(32, 24 + row × 32)`. Capture eight frames at horizontal offsets from 0 to 7/8 px. First vary the anchor as a control. Then keep the anchor fixed and vary `TextStyle.offset.x` to move the glyph quads after the shader snaps the anchor. Sum linear luminance within the corresponding 32-pixel-high output band of each image. Variation is the range of those eight sums divided by their mean.

| Font size | Peak-to-peak luminance with fractional layout offset |
|---|---:|
| 5 px | 35.30% |
| 7 px | 8.16% |
| 9 px | 2.55% |
| 14 px | 3.81% |

Moving the anchor alone changed the displayed position by one pixel at the half-pixel boundary. That control kept peak-to-peak luminance below 0.015% at every size. The fractional layout offset exposed sampling sensitivity, strongest at 5 px for this string. The probe uses Prism's existing atlas without mipmaps and leaves a mipmapped comparison and moving-camera evaluation open.

## Transparency budget boundaries

Each case measured 125 steady frames, with 120 GPU samples per listed pass. AlphaBlendModeTest uses the pinned benchmark corpus GLB (SHA-256 `37c3577d143071b42dd46e9d942b157837eb25c6340112171d7faecaa987b14e`). Use the default orbit with studio lighting and vary the output size and sample count.

```powershell
& $driver $alpha $image $width $height 125 -samples $samples `
  -environment-intensity 1 -shadows false -screen-space false
```

| Target | Samples | Alpha clear | Alpha capture | Alpha resolve | Sorted transparent | GPU span |
|---|---:|---:|---:|---:|---:|---:|
| 1920 × 1080 | 1 | 0.350 / 0.420 | 0.101 / 0.112 | 0.384 / 0.472 | — | 1.322 / 1.495 |
| 1936 × 1089 | 1 | — | — | — | 0.019 / 0.037 | 0.496 / 0.862 |
| 1920 × 1080 | 4 | — | — | — | 0.186 / 0.328 | 1.044 / 1.546 |

At 16 bytes per pixel, exact alpha storage needs 33,177,600 bytes at 1920 × 1080 and 33,732,864 bytes at 1936 × 1089. The 32 MiB cap selects the sorted path at the larger size. Four samples select the sorted path regardless of that cap.

The mixed suite used an unlit gray wall at `z = -2`, two overlapping panes with half-sizes 0.69 and 1.05 at `z = -0.24` and `0.24`, and 50% alpha cards behind, between and in front of them. The third pane, when present, has half-size 0.8 at `z = 0.1`. The panels and cards face +Z. This follows the layering setup of the [Vulkan transmission integration](../../../bin/std/modules/prism/tests/cases/integration/transmission.swg). Render from the origin-facing camera with `-target 0 0 0 -distance 3 -radius 1.4 -yaw 0 -pitch 0 -environment-intensity 0 -shadows false -screen-space false`.

| Scene | Target | Samples | Second transmission depth | Between-panes alpha resolve | Sum of transparency pass medians | GPU span |
|---|---|---:|---:|---:|---:|---:|
| Two panes | 1280 × 720 | 1 | 0.050 / 0.054 | 0.161 / 0.170 | 1.659 | 1.917 / 2.326 |
| Three panes | 1280 × 720 | 1 | 0.059 / 0.065 | 0.164 / 0.181 | 1.728 | 1.998 / 2.500 |
| Three panes, reversed submission | 1280 × 720 | 1 | 0.058 / 0.062 | 0.160 / 0.171 | 1.707 | 1.960 / 2.434 |
| Two panes | 1376 × 774 | 1 | — | — | 1.364 | 1.645 / 2.042 |
| Two panes | 1280 × 720 | 4 | — | — | 0.705 | 1.177 / 1.456 |

Two 32-bit depth images need 7,372,800 bytes at 1280 × 720 and 8,520,192 bytes at 1376 × 774. Crossing 8 MiB switched the renderer to one pane depth with alpha passes on each side. The four-sample case used the sorted blended path and one transmission copy. Both three-pane images matched at all 921,600 pixels after reversing submission. These are small fixed-budget scenes. Dense foliage, tiles, adaptive allocation and glass reflections still need separate measurements.

### Restricting exact alpha clear and resolve to draw bounds

Each exact alpha stage now uses the conservative screen rectangle of the draws it captures. Clears still index the exact-layer buffer using full-frame coordinates, and resolves cover the same rectangle. Uncertain bounds and stages with more than 64 draws use the whole view. The existing layer memory cap and capture behavior still apply.

Release drivers built before and after the change start from `9d5e403e5d27532aac85cb7c4010d97bd4300b2d`. Use the 1920 × 1080 single-sample corpus command and the 1280 × 720 single-sample mixed two-pane command above. For the full-coverage control, keep the same gray wall and replace the panes and cards with one facing white square of half-size four at `z = 0` with alpha 0.5. Run it at 1920 × 1080 with the mixed camera. Warm the shaders once for each executable and case, then run each scene in order before, after, after, before at 125 steady frames. Each GPU series contains 120 samples.

| Workload | Run | GPU span before | GPU span after | Clear and resolve before | Clear and resolve after |
|---|---|---:|---:|---:|---:|
| AlphaBlendModeTest | First pair | 1.319 / 1.582 | 0.577 / 0.807 | 0.735 | 0.019 |
| AlphaBlendModeTest | Second pair | 1.322 / 1.473 | 0.575 / 0.722 | 0.741 | 0.019 |
| Mixed two panes | First pair | 1.901 / 2.373 | 0.966 / 1.290 | 0.893 | 0.043 |
| Mixed two panes | Second pair | 1.906 / 2.428 | 0.966 / 1.412 | 0.893 | 0.042 |
| Full coverage | First pair | 2.255 / 3.305 | 2.191 / 2.793 | 0.924 | 0.894 |
| Full coverage | Second pair | 2.210 / 2.859 | 2.190 / 2.671 | 0.907 | 0.895 |

GPU spans give median / p95 in milliseconds. Clear and resolve columns sum the medians of their passes. The three workloads produced byte-identical PNGs across all repetitions. Median CPU time to declare passes stayed at 0.004 ms in AlphaBlendModeTest and the full-coverage control. It ranged from 0.006 to 0.007 ms before and 0.007 to 0.008 ms after in the mixed case.

The off-center 193 × 127 integration compared the cropped result against a full-view capture with the Vulkan validation layer and matched every pixel. The wider transmission test file passed 15 cases before stopping at the off-screen red-panel reflection assertion, which runs before the case adds alpha-blended films. A two-object benchmark reproduction of that glass view produced identical images with and without traced reflections on both executables and scheduled no alpha passes.

## Geometry LOD fade

The fixture is a single two-triangle-per-cell 192 × 192 grid spanning `[-1, 1]` in X and Y, 73,728 triangles at full resolution. Its height is `0.035 sin(21x) cos(13y) + 0.04 cos(5y + 6x)`. Use unlit vertex colors with sinusoidal red and blue in opposite phase along `20x + 8y` and green along `7x - 16y`. Run the following at each fade length in the order 0, 8, 8, 0 with a warm cook cache.

```powershell
& $driver $grid $image 640 360 0 -load Streamed -defer-meshes true `
  -mesh-level-error 0.5 -yaw 0 -pitch 0 -mesh-fade $fade -mesh-fade-frames true `
  -pop-factor 8 -orbit-frames 24 -cache-directory $cook
```

The scratch driver adds timestamps for each frame around `measureLevelChange`, using the profiler's finished frame index and two follow-up renders to collect the last in-flight timings. It was built from `c9ed491876` with the pipeline-statistics changes under validation and the counters off. The camera stays fixed during the change. The reported transition starts when the screen error rises from 0.5 to 4 pixels and ends when the level settles. Each row gives the median and p95 of the GPU span.

| Run | Eight still frames | All transition frames | Frames actively fading | Largest 8 × 8 mean channel change |
|---|---:|---:|---:|---:|
| Off A | 0.487 / 0.492 | 0.265 / 0.287 (3) | — | 60.73 codes |
| Eight frames A | 0.491 / 0.947 | 0.448 / 0.781 (9) | 0.450 / 0.781 (7) | 8.55 codes |
| Eight frames B | 0.499 / 0.856 | 0.449 / 0.638 (9) | 0.449 / 0.511 (7) | 8.55 codes |
| Off B | 0.488 / 0.521 | 0.246 / 0.269 (3) | — | 60.73 codes |

The fade draws both levels for seven active frames, 39,168 triangles per frame, then converges to the same 2,304 triangles as the immediate switch. It lowered the peak block-average change by 86%, while the peak single-pixel change stayed at 101 codes. The median GPU span during the active fade was about 0.45 ms against 0.25–0.27 ms during immediate replacement. The small transition samples put each reported p95 at the maximum.

## Remaining measurements

- The Intel adapter exposes fragment shading rate (pipeline, primitive and attachment), `shaderFloat16`, subgroups with widths from 8 to 32, and mesh shaders. The forward paths in this campaign retain full-rate shading. Variant occupancy, visibility-buffer resolve, mesh shader rasterization and compute rasterization for micro-triangles remain unmeasured.
- Both Vitrine commands using the pinned Cannon panorama were stopped before they produced a profile, including a retry with GI and traced reflections disabled. Dense Bistro and Vitrine remain open beyond the controlled budget and MSAA cases above.
- The geometry LOD timings use a single unlit fixture. A busy streamed scene and GI proxy batch tuning remain open.
