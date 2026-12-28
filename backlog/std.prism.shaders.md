# Prism shaders

Correctness and performance work on the shaders, including material sampling, visibility, temporal reconstruction and post-processing.

[Prism backlog](std.prism.md)

### std.prism.shaders.001 — Cut the cost of shading each pixel

- Tags: #optim #gpu #rendering #3d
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
- On the Windows Bistro camera path at a fixed 1,317-pixel render width, the hardware-only
  reflection shader reduced the median trace from 52.25 to 29.69 ms and the p95 from 57.35 to
  35.76 ms. The GPU reported its power limit active at about 15 W in both runs. The general
  shader still runs when the frame uses the software hierarchy.
- The opaque raster variant for a single explicit sun with classic shadows skips cluster lookup,
  local lights and virtual shadow pages. On the warm Tern Inlet dive at 800×450 and 4× MSAA on
  Lavapipe, opaque p95 went from 306.1 to 232.8 ms and frame p95 from 439.5 to 368.3 ms over
  49 submerged frames. The 96 captured frames matched pixel for pixel.
- Next: test a device-gated shading-rate or subgroup optimization where the visual tradeoff fits.
  Retain a full-rate comparison for each affected preset and track shader occupancy.
- Done when: the forward pass and the lighting passes cost measurably less on a GPU at no visible
  loss on Sponza (FLIP against the full-rate frame below an agreed threshold).
- Related: std.prism.026, std.prism.postprocess.002

### std.prism.shaders.002 — Reuse overlapping bloom downsample taps

- Tags: #optim #investigate #gpu #3d
- Next: run the 903 by 903 raw-level repeat fixture on Intel Arc to isolate the previously
  observed divergence there, then time the shared downsample path on Sponza.
  [Bloom measurements](../bench/render-benchmark/reports/intel-arc-pixel-cost.md#experimental-reuse-of-bloom-downsample-boxes)
- Next: Repeat the 135×135 control and 903×903 case in one executable with six levels,
  intensity one and the lower-right HDR patch from the report. Compare raw levels between
  repeats of each kernel first, then across kernels. Inspect workgroup edges and visibility
  at each dispatch, including the 112×112 upsample. Repeat with Vulkan validation enabled.
- Evidence: The earlier experiment found differences even between control repeats at the
  final 451×451 level. Confirm the current baseline before attributing a difference to reuse.
- Done when: the shared path matches a repeatable reference at odd and even sizes and reduces
  median bloom GPU time on Sponza.
- Related: std.prism.postprocess.001, std.prism.postprocess.033, std.prism.postprocess.035

### std.prism.shaders.003 — Keep exact opaque hits in hardware for transparent visibility

- Tags: #optim #gpu #rendering #3d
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

- Tags: #optim #gpu #3d
- Next: time cached triangle setup on full streamed clusters for the compute,
  vertex tail and mesh tail paths. Check the occupancy cost of the masked variant.
- Done when: the visibility texels and the tail contents agree, and time for streamed
  clusters drops without a measured regression on the mesh tail path.
- Related: std.prism.materials.003, std.prism.geometry.006, std.prism.geometry.008

### std.prism.shaders.012 — Combine visibility permutation bits within each tile

- Tags: #optim #gpu #3d
- Next: time shared tile masks on uniform, mixed and partial tiles against direct
  atomics, including sets larger than the 64 shared words.
- Done when: the tile masks, decoded pixels and optional counters match the current pass
  and classification is faster on representative scenes.
- Related: std.prism.materials.003, std.prism.geometry.008

### std.prism.shaders.013 — Reuse the base probe ray directions

- Tags: #optim #gpu #3d
- Next: measure the shared schedule direction table across ray counts for the trace,
  relocation, cache and atlas updates.
- Done when: direction reuse lowers GPU time while retaining placement, distance and
  irradiance within the established precision of the current trace.
- Related: std.prism.gi.001, std.prism.gi.032, std.prism.gi.040

### std.prism.shaders.017 — Share cube texel work across the irradiance coefficients

- Tags: #optim #gpu #startup #3d
- Next: time cold environment bakes with the shared compute projection and the
  fragment fallback on the same adapter, including a small bright emitter.
- Done when: the cold irradiance bake is faster and preserves the response to a uniform
  environment and a small bright emitter.
- Related: std.prism.materials.001, std.prism.validation.008

### std.prism.shaders.018 — Reuse overlapping taps in the glossy glass spatial filter

- Tags: #optim #gpu #rendering #3d
- Next: compare the shared halo filter with direct reads for dense, sparse and
  folded glass. Check the filtered signal against the direct path.
- Done when: the filter preserves its edge and layer rejection and runs faster in the
  dense case without increasing the cost of the sparse case.
- Related: std.prism.materials.003

### std.prism.shaders.023 — Mark each virtual shadow page once per guard rectangle

- Tags: #optim #gpu #3d
- Next: time page marking on the stationary and moving Bistro views across window
  boundaries. Compare the clipped page loop to the previous four-corner path.
- Done when: the mark buffers match and redundant page tests decrease without a
  frame-time regression at page or window boundaries.
- Related: std.prism.shadows.005, std.prism.shadows.006

### std.prism.shaders.028 — Fuse aligned transmission mip reductions

- Tags: #optim #gpu #3d
- Next: time full and cropped transmission refreshes. Compare aligned three-level
  reductions with separate dispatches at half-float precision.
- Done when: the complete mip chain and cropped refresh match within the existing
  format's precision, and the combined transmission copy takes less GPU time.
- Related: std.prism.materials.002, std.prism.materials.003, std.prism.shaders.002

### std.prism.shaders.033 — Carry the accepted depth out of the screen-ray trace

- Tags: #optim #gpu #3d
- Next: time the trace pass on hit-heavy and miss-heavy views with and without
  returning the accepted texel and stored depth.
- Done when: hit outputs agree and carrying the accepted sample reduces GPU time
  on the hit-heavy path without regressing misses.
- Related: std.prism.gi.040

### std.prism.shaders.045 — Reuse froxel density between shadow marking and injection

- Tags: #optim #gpu #3d
- Next: time the combined mark and injection passes with dense and sparse fog
  after reusing the marked density grid, including its allocation and bandwidth.
- Done when: both passes retain the same page marks and integrated fog, and
  the combined GPU time drops where virtual shadow maps light the fog.
- Related: std.prism.032, std.prism.shaders.023

### std.prism.shaders.047 — Scan meshlet counts once per task workgroup

- Tags: #optim #gpu #3d
- Next: measure the shared prefix scan against the per-lane loop on dense and
  culled task groups, including the extra workgroup barrier.
- Done when: the payload order and meshlet count are unchanged and the task
  stage performs less work across supported subgroup configurations.
- Related: std.prism.geometry.006

### std.prism.shaders.048 — Avoid decoding unused vertices in sparse meshlets

- Tags: #optim #gpu #3d
- Next: measure sparse meshlets with the vertex range capped by the number of
  corners against the original contiguous path.
- Done when: sparse meshlets avoid unnecessary vertex work, with equivalent
  positions, triangle identities and visibility.
- Related: std.prism.geometry.006, std.prism.geometry.008

### std.prism.shaders.054 — Limit light-grid scans to spatially relevant candidates

- Tags: #optim #gpu #rendering #3d
- Next: time CPU packing and GPU count and list passes together with the
  sparse 8 by 8 bins, including the fallback for broad or small lists.
- Done when: the ordered cluster light lists are unchanged and end-to-end
  grid build time falls for compact lights as the tile and light counts rise.
- Related: std.prism.shadows.001

### std.prism.shaders.059 — Reuse masked visibility UV gradients across each quad

- Tags: #optim #gpu #3d
- Next: time masked rasterization with shared quad coordinates on large and
  sparse triangles, including foliage and the hardware tail.
- Done when: alpha coverage and visibility IDs match the current path and
  the masked compute pass costs less on dense quads.
- Related: std.prism.geometry.008, std.prism.materials.003

### std.prism.shaders.063 — Reuse complete depth reductions for streaming feedback

- Tags: #optim #gpu #3d
- Next: time the combined feedback and depth hierarchy passes on compatible
  frames. Measure odd tile sizes separately as the direct fallback.
- Done when: feedback preserves conservative occlusion and reduces combined
  GPU time on frames that already generate a compatible depth hierarchy.
- Related: std.prism.streaming.001, std.prism.geometry.007

### std.prism.shaders.064 — Skip empty post-source taps on even axes

- Tags: #optim #gpu #3d
- Next: time mixed odd and even extents after skipping the zero-weight
  tail on each even or singleton axis. Compare the regular even-size kernel.
- Done when: the post source agrees with the current kernel and its
  mixed-size path issues fewer samples and takes less GPU time.
- Related: std.prism.postprocess.001

### std.prism.shaders.071 — Combine radiance cache updates that target the same cell

- Tags: #bug #optim #gpu #3d
- Next: measure dense and sparse GPU update times after merging equal full
  cell keys within each 64-lane group. Count observations lost to global contention.
- Done when: dense hits lose fewer observations and spend less GPU time
  updating the cache, while sparse hits keep the current response.
- Related: std.prism.gi.004, std.prism.gi.029

### std.prism.shaders.072 — Pack embedded shader source fragments

- Tags: #optim #memory #gpu #build #archive #3d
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

### std.prism.shaders.078 — Keep transparent visibility upsampling on the receiving placement

- Tags: #bug #gpu #rendering #3d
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

- Tags: #optim #memory #gpu #rendering #3d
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

### std.prism.shaders.084 — Show a model before the driver has compiled every shader

- Tags: #optim #investigate #gpu #startup #3d
- Evidence: on 2026-12-23, with the compiler of 77adeab167 and an empty shader cache, `prismbench` drew the
  Bistro exterior, two Sponzas, 24 Khronos models and four other scenes without an error. The pictures
  of the Khronos models were checked by eye on a contact sheet.
- Evidence: on an RTX 4050 Laptop, the first frame of code new to the driver took 53.7 s for
  `transmission-test`, 32.4 s for `CarConcept` and 19.9 s for `crytek-sponza`, with
  `-gi true -screen-space true`. With the cache of Prism emptied again and the driver's kept, the same
  frames took 1.5, 1.7 and 1.3 s. For `CarConcept` that time includes 189 shaders compiled by Prism.
- Analysis: the wait is in the driver, not in the compiler of Prism. Two scenes ran at a time for the
  first two numbers. The share due to the SPIR-V of Prism is unknown: with a full driver cache, the
  version that used shaderc took as long, and an unused constant in the code does not defeat that cache.
- Evidence: on 2026-12-26 the shaders that trace the scene lost the code that looked for the range of a vertex buffer at
  each read, which only a device with short descriptors needs. For the driver of a `navi31`, `traceProbes`, `traceGather`
  and `traceGlassReflections` went from 35,774, 36,022 and 44,963 instructions to 23,871, 25,073 and 28,230.
- Next: compare both versions with an empty driver cache, then find the pipelines that cost most.
- Done when: a first open on a machine that never ran Prism shows the model within a few seconds.

### std.prism.shaders.085 — Look for a descriptor once for all the reads of a mesh

- Tags: #optim #investigate #gpu #3d
- Evidence: where the invocations of a subgroup can name different buffers, the driver of AMD writes a loop around each
  read, which runs once for each buffer that they name. `resolveSurface` still has such loops for the three corners of its
  triangle, after its reads were grouped: without any of them, RADV estimates 0.43 to 0.65 of its cost for `navi31`.
- Evidence: a prototype gave the language `Swag.Gpu.subgroupFirst`, the `OpGroupNonUniformBroadcastFirst` of SPIR-V, and
  read the three corners in one loop over the meshes of the subgroup. The variants went from 133 to 55 scalar reads and
  from 352 to 194 branches at best. RADV counts eight turns for any loop, so its latency says nothing here.
- Analysis: the loop costs less when all the pixels of a subgroup see one mesh, but it decodes the corners again for each
  mesh that they see, where the loops of the driver only read again. Small objects can then cost more. A device of NVIDIA
  has no such loop to save.
- Next: time the resolve on a dense scene and on a scene of small objects, on Intel Arc and on an AMD device. Read the words
  in the loop and decode them after it.
- Done when: the resolve costs less on both scenes on these devices and no more on an NVIDIA one, or this entry gives the
  measures that rule it out.
- Related: std.prism.shaders.001, std.prism.shaders.048

### std.prism.shaders.086 — Declare once the records of the traced scene and of the culled slots

- Tags: #architecture #gpu #3d
- Evidence: the renderer fills the types of its shaders for everything else: the frames, the materials, the draws, the
  clusters, the particles, every push block, and the records of the cut of the clusters, which it wrote word by word with
  the number of each. What is left has a type on each side: the nodes, triangles, instances, materials and lights of
  `rayscene.swg`, and the box, mesh and flags of an instance slot, `CullRecord`.
- Analysis: these ones are read by rows of four numbers, where one access gives a vector with an index or flags in its
  last float. The CPU has names for these fields, and the shader has the row. A structure of small fields in the shader
  would be split again by the driver, so the type of the shader must keep the rows.
- Next: give the rows of the shader type functions that pack and unpack them, such as `TraceNode.of(low, first, high,
  count)`, call them from the renderer, and compare the code of RADV.
- Done when: no field of these records has its place written on both sides, and no traced stage got slower.

### std.prism.shaders.087 — Time the traced passes of a scene without glass

- Tags: #optim #gpu #3d
- Evidence: the final gather, its refresh, the traced reflections and the traced shadow now have a shader for the
  materials of the scene. For a scene without glass, RADV estimates on `navi31`, with ray queries: gather 13,796
  instructions for 20,388 and 192 registers for 252; refresh 11,099 for 17,693 and 192 for 252; reflections 11,380 for
  14,149 and 120 for 144; shadow 2,855 for 5,838. When every surface also stops the rays, they are 11,832, 9,645, 9,804
  and 1,900. The CPU device gives the same images as with the widest shaders.
- Analysis: these are counts of the compiler of a driver, not times. No GPU has run them.
- Next: time Sponza and Bistro on an Intel Arc before and after the commit that adds `TraceVariants`, with the final gather and
  the traced reflections on.
- Done when: the measures of a device are here, with any pass that got no faster explained.
- Related: std.prism.shaders.001

### std.prism.shaders.088 — Explain the rare black pixels of the ocean example

- Tags: #bug #investigate #3d
- Evidence: the ocean of `examples/scripts/shaders.swgs`, on lavapipe at 1280 by 720, shows 3 to 9 black pixels in an image, where the color is
  not a number. The mathematical functions of the shader, run alone on millions of values, gave none, and the place, the ray and the
  eye are finite there. No other device has drawn the scene.
- Analysis: neither the driver nor the compiler is proven to be the cause.
- Next: write the intermediate values of one such pixel in a buffer, then compare with `Prism.CpuDevice` on the same inputs.
- Done when: the operation that makes the value is known, and fixed where it is wrong.

### std.prism.shaders.089 — Give a type to the last descriptors of the shaders

- Tags: #cleanup #3d
- Evidence: the push constants of the screen passes, of the traced passes, of the visibility and of the water have the
  resource types of `shaders/common.swg`. Numbers remain in two places: fields that serve several kinds, such as the depth
  of a pass that is multisampled or not and the tables of the culling, and records packed by four numbers, such as the
  gather, the resampling, the materials and the probe fields. The records of the forward passes (`shaders/frame.swg`) have
  numbers too. The compiler cannot see a wrong descriptor there.
- Next: split the fields that serve several kinds when the block has room, and give the packed records functions that
  return a typed resource. Compare the modules before and after: they must keep their instructions.
- Done when: no shader calls `bufferAt`, `textureAt` or `imageAt` on a number of its push constants without a reason beside it.
- Related: std.prism.shaders.086
