# Prism and NRD RELAX on ArcadeGlow

Compiler: `swc-cpp` 0.1.1195, the version of its sources when this report was added. Not measured again with `swc`.

Both filters processed a single 344-frame capture of the adaptive diffuse gather in
`arcade-glow.glb`. The camera and exposure were fixed. A native Vulkan Release build on an
NVIDIA GeForce RTX 4050 Laptop GPU produced the capture once. RELAX replayed it with zero
additional rays. Prism was at `9924c26a11` with the local variance-adaptive startup blend.
RELAX was NVIDIA NRD 4.18.0, `RELAX_DIFFUSE`, with default settings and Vulkan SPIR-V shaders.
[NRD 4.18.0](https://github.com/NVIDIA-RTX/NRD/releases/tag/v4.18.0)

## Convergence and stability

Errors and frame-to-frame changes are mean absolute RGB differences in levels out of 255,
after both outputs are mapped to the same unjittered grid and transformed with `x / (1 + x)`.
The reference averages the captured noisy radiance in frames 257–320 before that transform.
It measures reconstruction of the shared signal. An offline transport reference would
measure additional effects such as bias in the input lighting estimator.

| Metric | Prism | RELAX |
|---|---:|---:|
| Error at frame 8 | 2.866 | 2.734 |
| Error at frame 16 | 2.176 | 2.138 |
| Error at frame 32 | 1.992 | 1.985 |
| Mean error in frames 257–320 | 2.444 | 1.746 |
| Mean jump between still frames 257–320 | 0.156 | 0.796 |
| Mean first-frame jump across six scale changes | 0.188 | 0.946 |
| Largest first-frame jump across those changes | 0.265 | 1.238 |
| Mean error during the 24-frame scale sequence | 2.571 | 2.186 |

At a coarser scale of 24 by 14 blocks, the mean scale-change jump is 0.100 for Prism and
0.497 for RELAX. Mean error during the scale sequence is 1.255 for Prism and 1.348 for RELAX
on that block grid. RELAX preserves more spatial detail and has a lower late per-pixel error,
while Prism changes less from one frame to the next. RELAX retains a median history length
of 30 on every scale transition, the same as just before the sequence.

## GPU cost

Each value is the median of the corresponding percentile from three timing runs. The pass
timestamps cover the Prism signal guide and temporal filter, and the complete RELAX dispatch
chain with its Vulkan barriers. The ray and screen-probe passes, input staging, readback,
file output, tone mapping and upscaling are outside the timed interval.

| Sequence | Prism P50 / P95 | RELAX P50 / P95 |
|---|---:|---:|
| Fixed 480 × 282, warmed frames 65–320 | 0.127 / 0.132 ms | 0.334 / 0.341 ms |
| Dynamic, frames 321–344 | 0.080 / 0.125 ms | 0.226 / 0.336 ms |

The third RELAX timing run reached 1.020 ms P50 and 1.594 ms P95 at fixed resolution.
The first two were 0.334 ms P50 each. Prism's three P50s were 0.126–0.128 ms.
The median-of-runs result summarizes this workstation and driver. The individual timing
records preserve the spread.

## Input and reproduction details

- The ray producer is Prism's adaptive screen-probe gather with its diffuse signal set to
  `Full` on the active render grid. The fixed grid is 480 × 282. The subsequent steps are
  70%, 85%, 50%, 100%, 70% and 100%, each held for four frames. The scale is forced to make
  the two inputs identical.
- The capture retains the exact noisy texture the Prism temporal pass samples. Its RGB and
  coverage encode the same contribution replayed as premultiplied RGB for RELAX. Both use
  the same camera transforms, surface normals and linear depth. RELAX's per-pixel hit-distance
  guide is a receiver-weighted mean of the recorded positive first-hit distances of the same
  probes, with no extra tracing. The camera and geometry are static, so motion vectors are zero.
  [RELAX Vulkan input contract](https://github.com/nvpro-samples/vk_denoise_nrd)
- The tape instrumentation and NRD runner are isolated from the application. The scene SHA-256
  is `2d794c8fcee30baa159d0b78a9c0ac3306adad6ace088adc203b987073d1e7b9`.
  The input tape SHA-256 is `3eb43257ae95a791ae2648d8edb91ef452d9eb45a88972911931b56f342e49d4`,
  computed over the raw, normal and depth images for each frame in capture order. The full
  RELAX replay completed with the Khronos Vulkan validation layer enabled.

## Coverage-weighted gather on the same capture

The follow-up on `27d0376b55` replayed the same raw texture into Prism before its temporal filter,
with the same geometry, camera and jitter. The unmodified replay reproduced all 344 original
Prism outputs byte for byte. RELAX replayed the same inputs again with the same version and
settings. All three columns use the original reference. Gradient error measures the mean
absolute difference from the reference's horizontal and vertical one-pixel RGB differences.

The tuned shader keeps the wide taps available to fill holes in local coverage. As local coverage
rises from 25% to 90%, it smoothly reduces the wide taps to 15% of their previous weight. This
lets the near samples describe illumination gradients on covered surfaces using the same trace,
dispatches and textures. Experiments with sharper history reprojection produced larger temporal
variation and were discarded.

| Metric (lower is better) | Prism before | Prism tuned | RELAX |
|---|---:|---:|---:|
| Error at frame 8 | 2.866 | 2.966 | 2.734 |
| Error at frame 16 | 2.176 | 2.182 | 2.138 |
| Error at frame 32 | 1.992 | 1.871 | 1.985 |
| Mean pixel error in frames 257–320 | 2.444 | 2.233 | 1.746 |
| Mean gradient error in frames 257–320 | 0.767 | 0.751 | 0.582 |
| Gradient error of the mean of frames 257–320 | 0.721 | 0.704 | 0.397 |
| Mean jump between still frames 257–320 | 0.156 | 0.163 | 0.796 |
| Mean first-frame jump across six scale changes | 0.188 | 0.196 | 0.946 |
| Largest first-frame jump across those changes | 0.265 | 0.272 | 1.238 |
| Mean pixel error during the 24-frame scale sequence | 2.571 | 2.364 | 2.186 |

On the 24 by 14 block grid, the mean scale-change jump is 0.100 before tuning, 0.103 after tuning
and 0.497 with RELAX. Tuning reduces the late pixel error by 8.6% and the gradient error by 2.0%.
The mean still and scale-change jumps rise by less than 0.01 level on the 255-level RGB scale.

Three timestamp runs used the same frame sequence without image readback. The table uses the
medians of the run percentiles over frame indices common to all nine runs. Prism's asynchronous
profiler yielded 249 common fixed-resolution frames and 16 common dynamic frames spanning all
six scales. Quality statistics above still use every image in their respective windows.

| GPU interval | Prism before P50 / P95 | Prism tuned P50 / P95 | RELAX P50 / P95 |
|---|---:|---:|---:|
| Fixed 480 × 282 | 0.129 / 0.135 ms | 0.130 / 0.134 ms | 1.018 / 1.603 ms |
| Dynamic resolution | 0.096 / 0.125 ms | 0.100 / 0.128 ms | 1.298 / 1.771 ms |

RELAX's fixed-resolution timing-only P50 ranged from 0.837 to 1.422 ms on this pass of the
experiment. The image-export replay measured 0.333 ms P50 and 0.338 ms P95 at fixed resolution,
consistent with the faster runs from the original experiment. Readback follows the timestamped
dispatches. The difference between runs limits the precision of a cross-filter speed ratio.

A second set of native Release timings rendered ArcadeGlow at 1308 × 770 with Prism's default
half-resolution diffuse gather and live ray tracing. The same guide and temporal filter cost
0.455 / 0.468 ms before tuning and 0.465 / 0.491 ms after tuning (P50 / P95, median of three runs
over warmed frames). The median increases by 0.010 ms at that render size.

Four Vulkan integration tests passed in Release, including ArcadeGlow's rasterization and
diffuse-history scale transitions. The rebuilt Swag Scope Release executable passed its
360-frame smoke run with `arcade-glow.glb` as the startup scene.
