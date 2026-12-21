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

### std.prism.shaders.034 — Reproject fog into the previous depth grid

- Evidence: `volumetricfog.comp` projects a froxel center through the previous
  camera but converts that depth to a slice with the current near and far values.
  `declareFogColumns` keeps the history when its dimensions match, even if those
  bounds change. With 64 slices, changing the range from 1–100 to 2–200 makes a
  previous depth of 20 sample slice coordinate 32 instead of 41.63.
- Next: change the fog distance or dolly until the near plane moves, keeping the
  same froxel count. Reproject through the saved grid bounds or reject incompatible
  history, then compare the depth and extinction of a thin illuminated layer.
- Done when: changing the depth bounds neither moves a layer's history to another
  world depth nor affects steady-grid accumulation.
- Related: std.prism.032, std.prism.shaders.032

### std.prism.shaders.035 — Apply distant height fog to blended surfaces

- Evidence: the opaque composite in `volumetricfog.comp` integrates the analytic
  height profile past the froxel volume when the horizon allows it. `fogSurface`
  in `forward.frag` clamps to the last integrated slice and applies no tail. On
  the center ray of a uniform medium with extinction 0.01 and grid bounds 1–100,
  a card at depth 200 receives transmittance 0.372 in the blended pass and 0.137
  in the opaque pass, with a horizon beyond the card.
- Next: compare identical opaque and fully covered blended cards on either side
  of the grid limit. Apply the same analytic segment to the blended surface,
  retaining the fog already applied to the scene behind it.
- Done when: both cards receive the same foreground fog at the same depth and
  partially transparent cards preserve the fog behind them.
- Related: std.prism.032, std.prism.materials.003

### std.prism.shaders.036 — Keep HDR fog scattering representable through integration

- Evidence: `volumetricfog.comp` writes scattering times extinction and the
  integrated light to Rgba16Float before the composite applies exposure. A
  scattering term of 10,000 per unit of extinction and extinction 8 reaches
  80,000 during injection, beyond the finite half-float range. The exposed
  unit-length integral at exposure 0.001 is about 10 and fits the scene target.
- Next: read injection, history and integration for a dense, brightly lit
  volume at low exposure. Compare an exposure-aware representation with wider
  storage, including a change of exposure between two fogged frames.
- Done when: intermediate fog values stay finite and retain the reference
  brightness through integration and temporal reprojection.
- Related: std.prism.032

### std.prism.shaders.037 — Keep world gather support across cell corners

- Evidence: `worldGatherPrior` in `worldgather.glsl` looks up the current
  cell and at most one neighbor across each axis. With 0.24-unit cells, points
  at (0.239, 0.239, 0.1) and (0.241, 0.241, 0.1) are 0.0028 units apart
  and can have the same plane and normal. The latter is in cell (1, 1, 0)
  and its search never visits the former's cell (0, 0, 0).
- Next: translate a settled receiver across a cell corner and read its world
  prior support. Compare a bounded search that considers edge and corner cells
  where the current distance and plane tests would accept them.
- Done when: nearby coplanar receivers retain supported observations across
  cell edges and corners within a measured lookup budget.
- Related: std.prism.gi.029

### std.prism.shaders.038 — Count black shaded hits in the probe radiance cache

- Evidence: `probecache.comp` drops all near-zero RGB hits before
  `radianceCacheAccumulate` can count them, and `tracedreflections.trace.comp`
  also publishes only positive radiance. One shaded hit of radiance 1 and
  three black shaded hits in the same cell produce a cached average of 1
  instead of 0.25. An already bright cell likewise receives no samples from
  those paths when they start reporting black hits.
- Next: feed mixed and then fully dark shaded hits to one cell. Distinguish
  shaded hits from the fixed placement rays that deliberately store zero
  radiance with a positive hit distance, as well as misses and rejected faces.
- Done when: genuine black hits count in the cache average and can darken an
  existing cell without treating placement records as lighting measurements.
- Related: std.prism.gi.004, std.prism.gi.029

### std.prism.shaders.039 — Respect cutout coverage at sampled emissive points

- Evidence: `traceEmissiveRadiance` in `raytrace.glsl` reads emission at the
  sampled barycentrics without checking the emitter's mask. ReSTIR DI and
  `traceMeshIrradiance` call it, then use a visibility ray that ends short
  of the emitter. A triangle whose entire mask falls below the cutoff can
  therefore disappear from camera and intersection rays while still lighting
  other surfaces through its emissive samples.
- Next: compare a fully masked emissive card with a removed card, then check
  partially masked cards with texture and vertex alpha. Validate coverage at the
  selected point in ReSTIR DI and secondary mesh-light sampling.
- Done when: masked holes contribute no emission and the remaining parts of
  the emitter retain their expected direct light and bounced light.
- Related: std.prism.gi.027, std.prism.materials.003

### std.prism.shaders.040 — Sample the filtered Z plane of traced normal maps

- Evidence: `traceSurface` in `raytrace.glsl` reconstructs normal Z from the
  BC5 XY texture, while `decodeNormalMap` reads the companion BC4 Z plane in
  the raster shader. Filtering the unit normals (0.5, ±sqrt(0.5), 0.5)
  gives mean (0.5, 0, 0.5). The raster result tilts 45 degrees from the
  geometric normal; reconstructing Z from the mean XY instead gives 30 degrees.
- Next: compare raster and secondary-hit normals on a streamed BC5 plus BC4
  fixture at the same UV, mip and residency. Include the transitions between
  resident mip ranges and normals with no separate Z plane.
- Done when: a traced hit retains the authored filtered normal direction with
  the same footprint and residency as the raster path.
- Related: std.prism.streaming.001, std.prism.gi.037

### std.prism.shaders.041 — Use the authored IOR for traced dielectric reflection

- Evidence: the forward shader derives dielectric F0 from the material IOR.
  `traceF0` in `raytrace.glsl` and the dielectric environment term in
  `tracedreflectionlighting.glsl` use a fixed 0.04 even though the trace
  material table already has the IOR for refraction. With a unit specular
  factor, IOR 2.5 gives F0 0.18367 in the forward shader and 0.04 at a traced hit.
- Next: compare a nonmetallic untextured card with IOR 1.5 and 2.5, seen
  directly and in a mirror, under a directional light and an environment
  separately. Reuse the packed IOR in the reflected dielectric lobes.
- Done when: the material's IOR changes the normal-incidence reflection
  consistently in raster lighting and secondary hit shading.
- Related: std.prism.materials.002, std.prism.gi.027

### std.prism.shaders.042 — Preserve hit geometry when translating small triangles

- Evidence: `traceSurface` in `raytrace.glsl` computes the area and geometric
  normal from differences of independently translated vertices. A triangle
  with X coordinates -0.02, 0.02 and 0 in local space loses all X extent
  when translated to X=1,000,000 in FP32, even when an object-space ray can
  still intersect it. The resulting zero area invalidates facing and the
  projected area used for the texture footprint.
- Next: compare shading the same perpendicular hit near the origin and after
  translating the camera and triangle together. Compute the normal and area
  from transformed edge directions and compare both traversal paths.
- Done when: translation within representable scene precision preserves hit
  facing, geometric area and texture footprint.
- Related: std.prism.gi.027, std.prism.gi.037

### std.prism.shaders.043 — Reject compute visibility at the cleared far depth

- Evidence: `visibilityraster.comp` clamps interpolated depth to [0, 1] and
  atomically writes a packed depth and payload against the empty sentinel.
  Depth 1.0 can therefore write a covered identifier that
  `visibilityclassify.comp` accepts. The hardware visibility and tail paths
  use a strict Less test against the cleared depth of 1.0.
- Next: draw a small triangle at the far clip plane and another at the previous
  representable depth. Compare raw coverage and visibility identities in compute
  and both hardware paths.
- Done when: the paths agree on far-plane coverage and still retain the last
  representable in-range depth.
- Related: std.prism.geometry.008, std.prism.shaders.012

### std.prism.shaders.044 — Sample the actual quad neighbor for visibility normal variance

- Evidence: `visibilityBarycentrics` supplies forward UV differences. On an odd
  lane, `material.glsl` negates that difference to find the opposite normal-map
  sample, which extrapolates under perspective interpolation. For
  u(x)=x/(1+x), the lane at x=1 reads u=1/3 instead of its actual left
  neighbor at u=0. The base and clearcoat normal filters both use this offset.
- Next: compare visibility resolve and hardware forward on a slanted quad with
  a deterministic normal stripe. Read the reconstructed UVs and roughness on
  both parities, including mips and a clearcoat normal map.
- Done when: the visibility resolve measures normal variation using the same
  neighboring sample positions as the forward shader.
- Related: std.prism.materials.003, std.prism.geometry.008

### std.prism.shaders.045 — Reuse froxel density between shadow marking and injection

- Evidence: the `FOG_MARK` and `FOG_INJECT` variants of `volumetricfog.comp`
  rebuild the same jittered froxel positions. The mark variant evaluates
  `extinctionAt`, including a walk over the local volumes and up to two
  noise octaves, to decide whether to mark virtual shadow pages. Injection
  evaluates it again for the same froxels.
- Next: compare publishing density or a compact visibility result from the
  mark pass with recomputation, using moving noise and local volumes. Measure
  both passes together and include the added memory traffic.
- Done when: both passes retain the same page marks and integrated fog, and
  the combined GPU time drops where virtual shadow maps light the fog.
- Related: std.prism.032, std.prism.shaders.023

### std.prism.shaders.046 — Skip facing reconstruction for ignored glass camera blockers

- Evidence: `traceCandidateRejected` in `raytrace.glsl` can fetch an instance,
  primitive, triangle and three vertices to determine facing before rejecting
  a single-sided nontransmitting blended film. The following test already
  rejects that film from the ray-query flags alone. The software traversal
  skips those instances before testing their triangles.
- Next: move the unconditional film rejection ahead of facing reconstruction
  and compare Vulkan glass receiver IDs and timings with several alpha films
  ahead of the glass, including mirrored and masked fixtures.
- Done when: the hardware path retains the same receiver and blocker decisions
  while dropping the redundant triangle reads for ignored films.
- Related: std.prism.materials.003, std.prism.shaders.003

### std.prism.shaders.047 — Scan meshlet counts once per task workgroup

- Evidence: every lane in `forward.task` walks all 32 shared meshlet counts to
  compute its prefix and the group's total. That is 1,024 logical lane reads
  of the counts per 32-lane workgroup, including when every cluster is culled.
- Next: compare a subgroup scan with a shared path for devices or configurations
  with different subgroup widths. Read back the task payload and measure task
  dispatch time with empty, sparse and full groups.
- Done when: the payload order and meshlet count are unchanged and the task
  stage performs less work across supported subgroup configurations.
- Related: std.prism.geometry.006

### std.prism.shaders.048 — Avoid decoding unused vertices in sparse meshlets

- Evidence: `forward.mesh` uses the full contiguous range of vertex IDs
  whenever it fits the output limit. Two triangles with vertex IDs (0, 1, 2)
  and (90, 91, 92) therefore emit and transform 93 vertices even though the
  existing deindexed path would emit six. A short tail of a packed meshlet
  run can reuse early and late vertex IDs this way.
- Next: compare choosing the contiguous range only when it is economical
  against the existing limit check. Exercise packed and unpacked geometry,
  sparse tails and dense meshlets, and measure decoded vertices and GPU time.
- Done when: sparse meshlets avoid unnecessary vertex work, with equivalent
  positions, triangle identities and visibility.
- Related: std.prism.geometry.006, std.prism.geometry.008
