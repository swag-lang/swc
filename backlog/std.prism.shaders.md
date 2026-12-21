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

- Next: time cold environment bakes with the shared compute projection and the
  fragment fallback on the same adapter, including a small bright emitter.
- Done when: the cold irradiance bake is faster and preserves the response to a uniform
  environment and a small bright emitter.
- Related: std.prism.materials.001, std.prism.validation.008

### std.prism.shaders.018 — Reuse overlapping taps in the glossy glass spatial filter

- Next: compare the shared halo filter with direct reads for dense, sparse and
  folded glass. Check the filtered signal against the direct path.
- Done when: the filter preserves its edge and layer rejection and runs faster in the
  dense case without increasing the cost of the sparse case.
- Related: std.prism.materials.003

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

### std.prism.shaders.033 — Carry the accepted depth out of the screen-ray trace

- Next: time the trace pass on hit-heavy and miss-heavy views with and without
  returning the accepted texel and stored depth.
- Done when: hit outputs agree and carrying the accepted sample reduces GPU time
  on the hit-heavy path without regressing misses.
- Related: std.prism.gi.040

### std.prism.shaders.045 — Reuse froxel density between shadow marking and injection

- Next: time the combined mark and injection passes with dense and sparse fog
  after reusing the marked density grid, including its allocation and bandwidth.
- Done when: both passes retain the same page marks and integrated fog, and
  the combined GPU time drops where virtual shadow maps light the fog.
- Related: std.prism.032, std.prism.shaders.023

### std.prism.shaders.047 — Scan meshlet counts once per task workgroup

- Next: measure the shared prefix scan against the per-lane loop on dense and
  culled task groups, including the extra workgroup barrier.
- Done when: the payload order and meshlet count are unchanged and the task
  stage performs less work across supported subgroup configurations.
- Related: std.prism.geometry.006

### std.prism.shaders.048 — Avoid decoding unused vertices in sparse meshlets

- Next: measure sparse meshlets with the vertex range capped by the number of
  corners against the original contiguous path.
- Done when: sparse meshlets avoid unnecessary vertex work, with equivalent
  positions, triangle identities and visibility.
- Related: std.prism.geometry.006, std.prism.geometry.008

### std.prism.shaders.054 — Limit light-grid scans to spatially relevant candidates

- Next: time CPU packing and GPU count and list passes together with the
  sparse 8 by 8 bins, including the fallback for broad or small lists.
- Done when: the ordered cluster light lists are unchanged and end-to-end
  grid build time falls for compact lights as the tile and light counts rise.
- Related: std.prism.shadows.001

### std.prism.shaders.059 — Reuse masked visibility UV gradients across each quad

- Next: time masked rasterization with shared quad coordinates on large and
  sparse triangles, including foliage and the hardware tail.
- Done when: alpha coverage and visibility IDs match the current path and
  the masked compute pass costs less on dense quads.
- Related: std.prism.geometry.008, std.prism.materials.003

### std.prism.shaders.063 — Reuse complete depth reductions for streaming feedback

- Next: time the combined feedback and depth hierarchy passes on compatible
  frames. Measure odd tile sizes separately as the direct fallback.
- Done when: feedback preserves conservative occlusion and reduces combined
  GPU time on frames that already generate a compatible depth hierarchy.
- Related: std.prism.streaming.001, std.prism.geometry.007

### std.prism.shaders.064 — Skip empty post-source taps on even axes

- Next: time mixed odd and even extents after skipping the zero-weight
  tail on each even or singleton axis. Compare the regular even-size kernel.
- Done when: the post source agrees with the current kernel and its
  mixed-size path issues fewer samples and takes less GPU time.
- Related: std.prism.postprocess.001

### std.prism.shaders.071 — Combine radiance cache updates that target the same cell

- Next: measure dense and sparse GPU update times after merging equal full
  cell keys within each 64-lane group. Count observations lost to global contention.
- Done when: dense hits lose fewer observations and spend less GPU time
  updating the cache, while sparse hits keep the current response.
- Related: std.prism.gi.004, std.prism.gi.029

### std.prism.shaders.072 — Pack embedded shader source fragments

- Evidence: 125 distinct Prism shader source fragments occur 133 times in Scope's
  Linux Release image, for 1,009,128 bytes. Independent LZ4-HC blocks total
  422,814 bytes with the same copies or 386,698 bytes with one copy per fragment,
  before the lookup metadata and code.
- Next: test build-time packing per fragment and decode directly into the
  existing source assembly buffer. Compare exact assembled text and cache keys.
  Time first model open and shader prewarming on both cold and warm caches.
- Done when: Release images shrink with identical shader input bytes, cache
  hits and diagnostics, and no measurable model-open or frame-time regression.
- Related: std.prism.streaming.001

### std.prism.shaders.076 — Prepare mesh-stage variants before they reach a frame

- Evidence: a streamed cluster bucket gets its mesh pipeline
  from the selected material key. On a miss it loads task,
  mesh and fragment stages and builds the pipeline on the
  frame path. This can happen when the neutral material first
  draws and again when the exact vertex permutation is ready,
  even though that permutation was prepared asynchronously.
- Next: open a paged scene with mesh shaders enabled and
  separate native pipeline creation from geometry publication
  in a cold-cache trace. Prepare mesh variants asynchronously
  and retain a consistent drawable pipeline across all passes
  until their replacements are ready.
- Done when: geometry arrival and a material swap do not
  synchronously build new mesh variants on the frame path.
- Related: std.prism.021, std.prism.geometry.066

### std.prism.shaders.077 — Preserve pane layering while the transparent shader cooks

- Evidence: a transmissive material with opaque alpha mode
  stays in the camera's pane passes when it uses a neutral
  shader. The transparent fallback key drops the transmission
  bit, which clears material transmission and omits the
  nearest and rear pane depth tests from that shader.
- Next: hold the exact shader for two clear dielectric panes
  over a checkerboard. Compare neutral and exact pane coverage,
  order and background visibility. Preserve the pane path in
  the fallback key alongside the existing shadow filter path.
- Done when: clear panes preserve background visibility and
  each pane contributes only in its assigned layer during
  shader cooking, with separate opaque and blended controls.
- Related: std.prism.021, std.prism.materials.001

### std.prism.shaders.078 — Keep transparent visibility upsampling on the receiving placement

- Evidence: the transparent visibility filter preserves the
  two receiver identities. The forward upsampler chooses
  samples by receiver kind and depth alone. Two neighboring
  placements at the same depth can therefore share occlusion
  or reflected emission along their edge.
- Next: place two adjacent blended cards at nearly equal
  depth on a reduced visibility grid and put only one in a
  cavity. Use the sampled placement identity in reconstruction,
  with a single-card edge interpolation control.
- Done when: the open card keeps its own visibility on the
  boundary and compatible taps still interpolate across it.
- Related: std.prism.gi.132, std.prism.materials.001

### std.prism.shaders.079 — Bound transparent visibility filtering to covered regions

- Evidence: the projected transparent rectangle already
  bounds the rays. The trace still clears two RGBA32F samples
  per cell outside it, and the filter reads them and writes
  full-grid signal and placement histories. At the 960 × 540
  cap, those stores declare about 27.7 MiB per temporally
  filtered frame even for a tiny transparent object.
- Next: profile a small static and moving blended object in
  a 4K view. Limit dispatch and writes to covered regions
  with the required neighbor border and account for changes
  in coverage between the current and previous views.
- Done when: work scales with the covered grid region and
  moving objects leave no stale visibility in uncovered cells.
- Related: std.prism.shaders.078, std.prism.gi.132

### std.prism.shaders.080 — Keep forward shading after a recoverable optional pipeline failure

- Evidence: deferred native pipeline creation failures are stored
  as text. Optional material readiness falls back for failures
  loading shader stages, but a recoverable allocation refusal can
  leave the optional resolve permanently failing every frame.
- Next: inject a single native memory refusal while building an
  optional visibility resolve with a working forward pipeline.
  Preserve the typed result and keep the fallback or retry under
  bounded memory policy. Include device loss as a separate case.
- Done when: the mesh stays drawable during the refusal, valid
  variants can take over after recovery and device loss propagates.
- Related: std.prism.021, std.prism.streaming.135
