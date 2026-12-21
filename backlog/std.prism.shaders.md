# Prism shaders

Correctness and performance work centered on GLSL, including material sampling, visibility, temporal reconstruction and post-processing.

[Prism backlog](std.prism.md)

### std.prism.shaders.001 — Cut the cost of shading each pixel

- Evidence: `RenderQuality` now varies multisampling, shadow budgets, screen-space steps and
  resolution, and diffuse probe ray budgets. The forward shader and the remaining screen-space
  compute passes still shade at full rate; precision and subgroup work are not selected by quality.
  At 640x360 High on lavapipe, sharing the GGX table lookup across lights, specializing the single
  UV set and a punctual-light shader did not consistently reduce frame time on both Sponza cameras.
- On Intel Arc, four alternating Release runs of the Swag Scope Sponza camera path at 1920x1340
  output, High and 4x MSAA, sampled 96 baseline and 97 optimized frames in motion. Median forward
  GPU time fell from 27.24 to 23.38 ms and its 95th percentile from 47.27 to 32.62 ms. The GPU
  frame fell from 69.56 to 64.07 ms at the median and from 100.32 to 78.41 ms at the 95th
  percentile. Individual runs varied. The forward shaders specialize punctual lighting with a
  black environment, share packed material reads, and simplify the probe weights and the unit
  point-shadow kernel. The ray budget, atlas sizes, render scale and sample counts are unchanged.
  The native Sponza test measured temporal luminance error of 0.0032 at rest, 0.0084 after
  rotation and 0.0072 after travel. The forward pass alone still exceeds the 16.67 ms frame budget.
- Evidence: the [Arc preset sweep](../bench/render-benchmark/reports/intel-arc-pixel-cost.md#forward-and-depth-at-each-preset)
  measures both Sponza views and shows forward is the largest median pass at every preset. An
  [FP16 trial](../bench/render-benchmark/reports/intel-arc-shader-experiments.md#fp16-in-the-opaque-forward-shader)
  using half-precision diffuse dots and Schlick weight kept both Low and High timings within
  the two FP32 runs. Low also produced localized image differences.
- Next: test a device-gated shading-rate or subgroup optimization where the visual tradeoff fits.
  Retain a full-rate comparison for each affected preset and track shader occupancy.
- Done when: the forward pass and the lighting passes cost measurably less on a GPU at no visible
  loss on Sponza (FLIP against the full-rate frame below an agreed threshold).
- Related: std.prism.026, std.prism.postprocess.002

### std.prism.shaders.002 — Reuse overlapping bloom downsample taps

- Next: run the 903 by 903 raw-level repeat fixture on Intel Arc to isolate the previously
  observed divergence there, then time the shared downsample path on Sponza.
  [Bloom measurements](../bench/render-benchmark/reports/intel-arc-pixel-cost.md#experimental-reuse-of-bloom-downsample-boxes)
- Done when: the shared path matches a repeatable reference at odd and even sizes and reduces
  median bloom GPU time on Sponza.
- Related: std.prism.postprocess.001

### std.prism.shaders.003 — Keep exact opaque hits in hardware for transparent visibility

- Evidence: the candidate classification flags now come from the TLAS record offset.
  `traceTransparentVisibility` still spells out the instance and primitive reads before its
  alpha test. Check whether the compiled shader already defers those loads to candidates with
  coverage.
- Next: compare the transparent near-field query with and without the ray-wide flag on a
  streamed scene with both exact opaque blockers and guarded proxies. Check the visibility
  results before timing the pass.
- Done when: the query keeps the same results for exact blockers, guarded proxies and masked
  or blended hits, and guarded frames spend less GPU time in transparent visibility.
- Related: std.prism.materials.003, std.prism.gi.015, std.prism.gi.040

### std.prism.shaders.011 — Reuse triangle classification across cluster raster routing

- Next: time cached triangle setup on full streamed clusters for the compute,
  vertex tail and mesh tail paths. Check the occupancy cost of the masked variant.
- Done when: the visibility texels and the tail contents agree, and time for streamed
  clusters drops without a measured regression on the mesh tail path.
- Related: std.prism.materials.003, std.prism.geometry.006, std.prism.geometry.008

### std.prism.shaders.012 — Combine visibility permutation bits within each tile

- Next: time shared tile masks on uniform, mixed and partial tiles against direct
  atomics, including sets larger than the 64 shared words.
- Done when: the tile masks, decoded pixels and optional counters match the current pass
  and classification is faster on representative scenes.
- Related: std.prism.materials.003, std.prism.geometry.008

### std.prism.shaders.013 — Reuse the base probe ray directions

- Next: measure the shared schedule direction table across ray counts for the trace,
  relocation, cache and atlas updates.
- Done when: direction reuse lowers GPU time while retaining placement, distance and
  irradiance within the established precision of the current trace.
- Related: std.prism.gi.001, std.prism.gi.032, std.prism.gi.040

### std.prism.shaders.017 — Share cube texel work across the irradiance coefficients

- Evidence: `irradiance.frag` projects one spherical harmonic coefficient per fragment
  in a nine-pixel row. Each fragment independently walks the cube, fetches radiance,
  reconstructs the direction and computes the exact texel solid angle. At face size 32,
  the nine fragments issue 55,296 source sample calls for 6,144 distinct texels.
- Next: compare a tiled projection that shares radiance, direction and solid angle
  across all nine coefficients, then reduces the partial sums. Keep the existing draw
  available for devices without the required compute support. Measure cold environment
  bakes and compare coefficients against the existing projection.
- Done when: the cold irradiance bake is faster and preserves the response to a uniform
  environment and a small bright emitter.
- Related: std.prism.materials.001, std.prism.validation.008

### std.prism.shaders.018 — Reuse overlapping taps in the glossy glass spatial filter

- Next: compare the shared halo filter with direct reads for dense, sparse and
  folded glass. Check the filtered signal against the direct path.
- Done when: the filter preserves its edge and layer rejection and runs faster in the
  dense case without increasing the cost of the sparse case.
- Related: std.prism.materials.003, std.prism.shaders.015

### std.prism.shaders.023 — Mark each virtual shadow page once per guard rectangle

- Next: time page marking on the stationary and moving Bistro views across window
  boundaries. Compare the clipped page loop to the previous four-corner path.
- Done when: the mark buffers match and redundant page tests decrease without a
  frame-time regression at page or window boundaries.
- Related: std.prism.shadows.005, std.prism.shadows.006

### std.prism.shaders.028 — Fuse aligned transmission mip reductions

- Next: time full and cropped transmission refreshes. Compare aligned three-level
  reductions with separate dispatches at half-float precision.
- Done when: the complete mip chain and cropped refresh match within the existing
  format's precision, and the combined transmission copy takes less GPU time.
- Related: std.prism.materials.002, std.prism.materials.003, std.prism.shaders.002

### std.prism.shaders.029 — Reject hierarchical depth hits outside the viewport

- Evidence: `traceHierarchicalDepth` in `screenspace.glsl` checks the viewport at the
  beginning of a step. At the finest level it can then advance to the depth plane of a
  padded edge cell and read full-resolution depth without checking the new coordinates.
  On a five-column viewport, a last cell spanning normalized X from 0.8 to 1.2 can
  accept a plane at X=1.06 and pass column 5 to `texelFetch`.
- Next: exercise an odd-sized depth pyramid with a ray advancing from its last
  visible column to a plane in the padding. Cover both viewport axes, and verify
  the final texel before the full-resolution depth and normal fetches.
- Done when: padding cannot produce a hit or an out-of-range fetch, while the
  last visible row and column can still contribute reflections and diffuse light.
- Related: std.prism.gi.001, std.prism.geometry.008

### std.prism.shaders.030 — Advance screen rays by a pixel-bounded amount at cell exits

- Evidence: `traceHierarchicalDepth` skips the first cell with a fixed 1e-4 advance
  in segment parameter and later cells with 1e-5. `projectRay` clips toward the near
  plane, so the endpoint can still project far outside the viewport. For a ray
  from normalized X=0.25 to X=250 on a 1,024-wide viewport, those advances move
  about 25.57 and 2.56 pixels beyond the corresponding boundaries.
- Next: place a thin reflector or occluder just after a cell boundary and project
  a ray far beyond the viewport. Compare clipping the projected segment and using
  the smallest representable crossing consistent with the texel grid.
- Done when: a long projection cannot skip an on-screen depth sample at a cell
  boundary, and rays going in either direction still make progress.
- Related: std.prism.shaders.029, std.prism.gi.024

### std.prism.shaders.031 — Validate the lit history footprint of screen-ray hits

- Evidence: `resolve.comp` accepts reprojected lit color using
  `historyDepthMatches`, which tests one nearest depth sample. The subsequent
  lit-color lookup is bilinear even at mip zero. In a four-column history at
  U=0.49, column 1 can match the hit depth while an incompatible column 2
  supplies 46% of the color weight.
- Next: reflect a dark target beside a bright foreground edge. Move the view so
  the lookup crosses the edge at mip zero and compare against a depth-aware
  color gather. Check a broad lobe separately so valid rough blur is preserved.
- Done when: a foreground texel cannot tint a smooth reflection whose hit is on
  the background, and disocclusion fades retain their valid contribution.
- Related: std.prism.gi.008, std.prism.gi.024

### std.prism.shaders.032 — Snap reprojected borders on the previous render grid

- Evidence: `previousRasterUV` in `screenspace.glsl` clamps near-border history
  coordinates using the current viewport's texel size. The render graph retains
  previous depth at its original size for screen-space reprojection and temporal
  upscaling. At current width 256 and previous width 1,024, a valid previous
  U=0.0007 belongs to the first texel. The clamp moves it to U=0.001953125,
  at the far edge of the second previous texel.
- Next: alternate render scales without changing the output size. Put a high-contrast
  depth boundary in the first few columns and check depth rejection, reflection
  history and upscaler coverage against the previous grid.
- Done when: a scale change does not shift valid border reprojections, and the
  one-pixel jitter allowance still works on a steady grid.
- Related: std.prism.postprocess.002, std.prism.gi.008

### std.prism.shaders.033 — Carry the accepted depth out of the screen-ray trace

- Evidence: at an accepted hit, `traceHierarchicalDepth` has already loaded the
  winning full-resolution G-buffer depth. It returns the position on the ray,
  so `trace.comp` recomputes the texel address and reads the same depth to validate
  the surface and reconstruct its world position.
- Next: carry the accepted texel and its stored depth with the ray result.
  Compare hits, confidence and sampled radiance, and measure the trace pass on
  scenes with both frequent hits and mostly misses.
- Done when: hit outputs agree and carrying the accepted sample reduces GPU time
  on the hit-heavy path without regressing misses.
- Related: std.prism.shaders.029, std.prism.gi.040
