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
- Related: std.prism.032, std.prism.postprocess.002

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

### std.prism.shaders.049 — Keep diagonal debug line caps at the viewport edge

- Evidence: `debug/draw/shaders/cull.comp` expands block bounds by the stored
  half-width plus one pixel. `debug.glsl` also extends square caps along the
  line tangent, so a diagonal can cover beyond that margin. A 10-pixel line
  at 45 degrees whose nearest endpoint is 6.5 pixels outside the viewport
  can still cover the center of the last pixel column, yet the block is culled.
- Next: compare culling on and off for diagonal and axis-aligned lines and
  wireframes at each edge. Bound the combined longitudinal and lateral
  expansion in pixels, including the antialiasing fringe.
- Done when: GPU block culling preserves every covered line pixel while still
  dropping blocks wholly outside the viewport.
- Related: std.prism.027

### std.prism.shaders.050 — Bound projected mesh error under sheared placements

- Evidence: `clustercut.comp` and `instancecull.comp` use the longest linear
  transform column to scale object-space LOD error. A child rotated 45 degrees
  under a parent scaled by (4, 1, 1) has a longest column of sqrt(8.5), while
  a displacement along its most stretched direction grows by 4. Cut selection
  and streaming can both keep a level whose actual error exceeds the threshold.
- Next: compare projected endpoints for a known displacement in a sheared
  hierarchy with the errors used for cluster cuts and streaming demand. Share
  a conservative affine bound with CPU decisions that use the same estimate.
- Done when: the cut and streaming bounds cover the actual displacement under
  shear and keep the tight bound for orthogonal placements.
- Related: std.prism.geometry.006, std.prism.geometry.007, std.prism.streaming.001

### std.prism.shaders.051 — Include off-axis perspective in mesh LOD error bounds

- Evidence: `clustercut.comp` uses Euclidean range for its perspective error
  and group pruning, while projected coordinates divide by camera-space
  depth. At camera-space (8, 0, 10), a 0.05-unit lateral displacement with
  a 500-pixel focal length moves 2.5 pixels. The range-based estimate is
  about 1.95 pixels and misses a 2.2-pixel threshold. The classic fallback
  gate and `instancecull.comp` derive a similar range from the sphere.
- Next: compare projected error endpoints at the center and edges under
  different fields of view and aspect ratios. Include displacements along
  depth and bring CPU and GPU range-based decisions under the same bound.
- Done when: cuts and streaming requests cover the projected error in-center
  and off-axis for the same pixel budget.
- Related: std.prism.geometry.006, std.prism.geometry.007, std.prism.streaming.001

### std.prism.shaders.052 — Keep caster bins tight when their first shadow slot is empty

- Evidence: `virtualpages.comp` uses the first slot's projection axes for
  both the coarse bucket and fine caster overlap tests. When the first slot
  has no pages, both tests are bypassed even if a later slot has pages and
  usable axes. On those jobs, casters wholly outside the live projection can
  be emitted to its bin.
- Next: select the shared axes from a live slot and compare bin contents,
  shadow readbacks and GPU time for empty, partially populated and full jobs.
- Done when: a live slot rejects spatially disjoint casters regardless of its
  position in the job and renders the same shadows.
- Related: std.prism.shadows.006, std.prism.geometry.006

### std.prism.shaders.053 — Match transparency along screen and traced reflection paths

- Evidence: `renderer.drawview.swg` saves scene color after transparency, but
  the SSR trace and resolve shaders identify hits from opaque depth. A red
  BLEND film on the camera-to-target path can tint a white target's SSR sample
  even when the reflected ray misses the film. Conversely,
  `tracedreflections.trace.comp` can hand an opaque hit behind a tinted pane
  to the screen term based on depth alone, losing the tint along the ray.
- Next: render a film on only one of the two optical paths, then on both.
  Compare screen, traced and hybrid reflection modes and require equivalent
  transparent coverage before preferring the screen sample.
- Done when: reflected tint follows the actual reflection path and hybrid
  composition retains legitimate traced transmission.
- Related: std.prism.gi.024, std.prism.materials.003

### std.prism.shaders.054 — Limit light-grid scans to spatially relevant candidates

- Evidence: the count and list variants of `lightclusters.comp` scan all
  light-slice pairs independently in each cluster, even though the packed
  pairs already carry clipped tile rectangles. On a 64 by 36 slice with
  512 single-tile rectangles, the two passes perform 2,359,296 rectangle
  checks for 1,024 rectangle admissions.
- Next: compare coarse row or tile bins derived from the packed rectangles
  with the current scans. Measure both dispatches and the binning cost for
  compact lights and lights that cover most of a slice.
- Done when: the ordered cluster light lists are unchanged and end-to-end
  grid build time falls for compact lights as the tile and light counts rise.
- Related: std.prism.shadows.001

### std.prism.shaders.055 — Count unique samples in the ReSTIR light filter

- Evidence: `restir.comp` rounds the rotated disk offsets and shifts them
  onto the sampled checkerboard parity, so multiple taps can read the same
  record. At radius 1.5 and near zero rotation, 13 contributions cover six
  locations and the explicitly sampled center contributes four times. A
  receiver with support only at its center can therefore meet the
  four-sample threshold for history luminance clamping.
- Next: deduplicate offsets after the parity adjustment, including the
  center. Compare sample counts, variance and retained history on a thin
  receiver as the radius settles.
- Done when: only distinct compatible samples contribute to the mean and
  variance and a single sample cannot activate the four-sample clamp.
- Related: std.prism.gi.023

### std.prism.shaders.056 — Reduce ReSTIR history confidence at partial reprojections

- Evidence: `restir.comp` normalizes the light and history age by the
  accepted bilinear weight. A single compatible tap with weight 0.01 and
  age 32 then carries as much confidence as a fully compatible footprint.
  Where the luminance clamp does not intervene, history can supply 31/32
  of the output even though 99 percent of the reprojected footprint failed.
- Next: move a disocclusion boundary between different equal-luminance
  colors. Measure temporal response as accepted weight falls and use that
  weight to bound the inherited age separately from color normalization.
- Done when: weak support cannot retain fully aged history, while full
  support preserves the settled filter response.
- Related: std.prism.gi.023, std.prism.gi.044

### std.prism.shaders.057 — Count blended sheets once on the glass reflection light ray

- Evidence: the software intersection in `raytrace.glsl` accepts both
  triangles on their shared edge. When a blended hit attenuates
  `traceGlassLightTransmittance` and traversal continues, the hit distance
  does not prevent the second triangle from attenuating the same crossing.
  One half-opaque quad can transmit 25 percent along its diagonal and
  50 percent away from it.
- Next: align a glass reflection light ray with the diagonal of a blended
  quad and compare subdivisions, software and native traversal, and two
  genuinely separated sheets as a control.
- Done when: attenuation is independent of triangulation and each separate
  sheet still contributes its own opacity.
- Related: std.prism.materials.003, std.prism.gi.024

### std.prism.shaders.058 — Integrate near emissive triangles over the same region as their samples

- Evidence: `traceTriangleLight` in `raytrace.glsl` averages over the part
  of a near triangle above the shading normal. Its callers also reject
  points below the geometric normal. With a tilted shading normal, a
  triangle wholly above its horizon can cross the geometric horizon, so
  accepted samples receive the average over the wrong part of the triangle.
- Next: compare diffuse irradiance with a point-sampled reference on an
  unoccluded receiver whose normals differ, with the emitter crossing the
  geometric horizon. Integrate over both half-spaces or use the pointwise
  estimator for crossings.
- Done when: ReSTIR and secondary hit sampling agree with the reference
  within sampling error on both sides of the near-emitter threshold.
- Related: std.prism.gi.023, std.prism.gi.027, std.prism.gi.044

### std.prism.shaders.059 — Reuse masked visibility UV gradients across each quad

- Evidence: `visibilityraster.comp` reconstructs UV at each covered pixel
  and at three fixed coordinates in its 2 by 2 quad. In a fully covered
  quad, the same four UVs are reconstructed 16 times in source, and the
  gradient differences are identical at all four pixels.
- Next: compare reusing the three gradient UVs within a quad with the
  current evaluation. Cover both sparse and dense quad coverage, and keep
  the hardware-matched gradient convention from `visibilitydraws.glsl`.
- Done when: alpha coverage and visibility IDs match the current path and
  the masked compute pass costs less on dense quads.
- Related: std.prism.geometry.008, std.prism.materials.003

### std.prism.shaders.060 — Keep sized directional light specular finite at opposite directions

- Evidence: `lightSunDirection` in `lights.glsl` normalizes a zero vector
  when the mirror direction points directly away from the disk center.
  `sunIncidence` uses that result for both base and coat reflection. With
  a +Z shading normal and both view and light along +X, the directions are
  exactly opposite while the disk still extends above the shading horizon.
- Next: sweep a finite-radius directional light across the opposite
  direction on a grazing, normal-mapped receiver. Check base and coat
  lobes and use a defined limit where the disk rim direction is ambiguous.
- Done when: both lobes remain finite through the alignment and the disk
  retains its expected diffuse light at the horizon.
- Related: std.prism.shadows.001

### std.prism.shaders.061 — Apply the traced reflection facing rule to unlit hits

- Evidence: `tracedreflections.trace.comp` and
  `tracedreflections.glass.comp` return unlit base color before their
  facing checks. A single-sided unlit card can therefore still appear
  colored when reflected from its back, where a lit card returns no
  reflected radiance.
- Next: reflect an opaque unlit card over a black environment in both paths.
  Compare front, back and double-sided cards and apply the existing facing
  rule before the unlit shading branch.
- Done when: back-facing single-sided hits follow the same reflection
  policy for lit and unlit materials, with front and double-sided hits intact.
- Related: std.prism.gi.024, std.prism.gi.027

### std.prism.shaders.062 — Remove unused solar disk work from the background shader

- Evidence: `background.frag` still computes a derivative and evaluates
  `solarDiskRadiance` for every environment-background fragment.
  `ForwardPass.shadingRecord` copies the default-zero `Environment.sunDisk`,
  which has no producer since the procedural sky intentionally stopped
  drawing a disk. Its directional sun still lights surfaces independently.
- Next: remove the unused disk evaluation and its radiance field from the
  frame layout. Compare procedural and panorama backgrounds and rerun the
  solar sky fixture with its directional light.
- Done when: background output and direct sunlight agree with the current
  behavior and the compiled background shader has no disk calculation.
- Related: std.prism.032

### std.prism.shaders.063 — Reuse complete depth reductions for streaming feedback

- Evidence: `streamingdepth.comp` reads each opaque depth sample again
  even when a screen-space or mesh-occlusion hierarchy reduces the same
  complete depth. At 3840 by 2160 the streaming pass issues 8,294,400
  logical depth fetches. A compatible 64-pixel hierarchy level would
  supply 2,040 min/max pairs for an aligned feedback grid.
- Next: compare sourcing the feedback from a compatible hierarchy level
  with the direct pass. Keep the direct reduction for incompatible layouts
  and paths without a complete hierarchy. Include partial edges and
  background depth in the comparison.
- Done when: feedback preserves conservative occlusion and reduces combined
  GPU time on frames that already generate a compatible depth hierarchy.
- Related: std.prism.streaming.001, std.prism.geometry.007

### std.prism.shaders.064 — Skip empty post-source taps on even axes

- Evidence: `postsource.frag` runs the full 16 wide and nine narrow
  texture taps when either source extent is odd. On an even axis only
  three wide and two narrow folded weights are nonzero. A 1920 by 1081
  source therefore needs 18 weighted samples even though the odd-size
  path requests 25 in source.
- Next: specialize the tap extent independently for each axis. Compare
  bright impulses at the edges and in the interior for even, odd and
  mixed extents, then time the pass on mixed sizes.
- Done when: the post source agrees with the current kernel and its
  mixed-size path issues fewer samples and takes less GPU time.
- Related: std.prism.postprocess.001

### std.prism.shaders.065 — Validate sky history at the previous view's clear depth

- Evidence: `upscale.comp` reprojects a background direction at infinity,
  but validates history using the finite point on the current far plane.
  During a turn in place a ray 37 degrees off the current axis and
  30 degrees off the previous one gives that point about 1.084 times
  the far depth in the previous view. Even with the default five percent
  tolerance, all previous clear-depth taps fail and existing sky history
  is discarded.
- Next: track support through a 7-degree turn with a visible textured sky
  in both views. Use background depth evidence on the previous raster
  and include a foreground occluder moving away as a control.
- Done when: sky history survives valid overlap during rotation while
  newly revealed sky still rejects previous foreground samples.
- Related: std.prism.postprocess.002
