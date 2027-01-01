# Prism shaders and GPU compiler

Shader performance and fidelity, Swag compilation, stage packs, native pipelines and game integration.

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
  Retain a full-rate comparison for each preset. Isolate overdraw, texture traffic and
  divergence on opaque and transparent surfaces with one light and dense light lists. Replay
  moving masked foliage with identical deformation in depth, shadow and picking passes.
- Done when: the forward pass and the lighting passes cost measurably less on a GPU at no visible
  loss on Sponza (FLIP against the full-rate frame below an agreed threshold).
- Related: std.prism.026, std.prism.postprocess.002, std.prism.shaders.103,
  std.prism.shaders.106, std.prism.shaders.107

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
- Analysis: the timings suggest substantial driver cache sensitivity. Two scenes ran at a time for the
  first two numbers. The share due to the SPIR-V of Prism is unknown: with a full driver cache, the
  version that used shaderc took as long, and an unused constant in the code does not defeat that cache.
- Evidence: on 2026-12-26 the shaders that trace the scene lost the code that looked for the range of a vertex buffer at
  each read, which only a device with short descriptors needs. For the driver of a `navi31`, `traceProbes`, `traceGather`
  and `traceGlassReflections` went from 35,774, 36,022 and 44,963 instructions to 23,871, 25,073 and 28,230.
- Evidence: on Lavapipe 25.0.7, the High quality pipeline preparation test in
  `tests/cases/integration/shaders.swg` reached the 1,200-second native test
  limit. The test starts with fresh Prism shader and pipeline caches. The Mesa
  disk cache was shared with earlier tests. Nineteen earlier selected cases
  passed. The busy worker was in LLVM's `LiveVariables::analyze` under
  `MCJIT::finalizeObject`, building native shader code in the driver.
- Next: Repeat the three scenes in isolation with both caches cold, only SPIR-V warm, only the
  driver warm and both warm. Separate the saved Vulkan cache from driver internals. Mark unknown
  cache state explicitly. Run at least five independent launches per case.
  Trace one request ID through assembly, lookup, queue, parsing, lowering, optimization,
  emission, reflection, native creation, adoption and first use. Compare the ray variants before
  and after the instruction reduction. Reconstruct the critical path across workers.
- Done when: On a clean machine the model appears within a few seconds. Publish each launch time
  to responsive controls, correct silhouette and exact material. Identify the slowest pipelines,
  peak memory and cache origins on each tested adapter.
- Related: std.prism.021, std.prism.gpu.022, std.prism.shaders.098, std.prism.shaders.103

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

### std.prism.shaders.090 — Enforce compiler compatibility on shader cache hits

- Tags: #feature #test #robustness #gpu #build #compiler
- Evidence: The same compute source returned A's 32-invocation group after opening a cache
  with compiler B configured to produce 64. The regression test now observes a miss, one
  compilation under B and the 64-invocation stage after reopening.
- Progress: Compiling caches use their active compiler and explicitly compatible identities.
  Compilerless installations default to the baked tier's identities when present. CPU and
  Vulkan openings also accept an explicit list. Tests cover compatibility and revocation across
  local, baked and shared tiers, including a writable cache that still lists A.
- Next: Repeat with a truncated approved pack and a stalled shared lookup. Add diagnostics for
  the identities considered and the tier that answered or declined the request.
- Done when: Development uses B unless compatibility is declared. Shipping accepts only the
  build's approved identities. A revoked hit never reaches the driver. Diagnostics include
  source, requested and selected identities, tier and reason for recooking or refusal.
- Related: std.prism.030, std.prism.shaders.091, std.prism.shaders.094

### std.prism.shaders.091 — Detect code generation changes outside the reference shader set

- Tags: #test #conformance #gpu #compiler
- Next: Extend compiler/tests/cases/functional/driver.shadertext.swg with frozen vertex, mesh
  and task inputs plus barriers, divergent indexing, image operations, half arithmetic and
  specialization. Keep version fingerprints separate from semantic checks.
- Evidence: The ShaderVersion guard covers eight variants of two fixed texts. Unchanged bytes
  there cannot establish equivalence for all Prism stages.
- Done when: An intentional emitter change outside those texts trips the version gate.
  Equivalent worker counts produce identical words and diagnostics. Changing the expected
  version cannot hide an incorrect output on a reference scene.
- Related: std.prism.shaders.090, std.prism.shaders.096, std.prism.gpu.006

### std.prism.shaders.092 — Reuse parsed sources across stage specializations

- Tags: #optim #memory #concurrency #gpu #compiler
- Next: Measure splitStage, ShaderText.load, semantic lowering, IR optimization and emission for
  1, 16 and 128 surface variants. Compare fresh compilation against immutable parsed units keyed
  by ordered source names, contents, parser settings and generation. Keep generic arguments,
  diagnostics and mutable IR per request.
- Evidence: Prism compileStage creates a fresh ShaderText per compile. The compiler supports
  concurrent compile calls over one loaded source set.
- Evidence: On Linux with a four-CPU quota, 1, 16 and 128 real fallback specializations compiled
  with identical SPIR-V SHA-256 digests after reusing parsed sources, at one, four and eight
  workers. The 128 vertex variants used three ordered source sets and the fragments used one.
  For 128 vertices, reuse changed median wall time from 921 to 865 ms at one worker, from
  262 to 264 ms at four, and from 271 to 259 ms at eight. At four workers the accumulated split
  and parse time dropped from 176 to 7 ms, CPU from 1.09 to 1.07 s, and peak RSS from 40 to
  39 MiB. For 128 fragments, the median of three four-worker runs went from 11.43 to 11.73 s.
  In the first four-worker pair, CPU went from 42.8 to 47.7 s and peak RSS from 197 to 182 MiB.
- Progress: An instrumented replay preserved the digests of 16 vertex and 16 fragment stages.
  For the serial fragments, splitting and parsing took 79 ms of 5.99 s, semantic lowering took
  316 ms, IR constant marking and optimization took 5.12 s, and emission took 442 ms.
  Keep fresh parsing for now. A production cache would add lifetime and invalidation work,
  and the four-worker timings show no repeatable throughput gain on these variants.
- Done when: Report wall time, CPU, peak RSS and eviction cost with 1 to 8 workers and mixed
  scenes. Keep reuse only with measured benefit, identical words and stable source locations
  after edits, failed parsing and eviction while readers are active.
- Related: std.prism.shaders.072, std.prism.shaders.093, std.prism.shaders.100

### std.prism.shaders.093 — Bound repeated stage lookup and duplicate compilation

- Tags: #optim #test #memory #concurrency #gpu #streaming
- Progress: Two simultaneous requests for one absent stage called the compiler twice with
  one cache or with two caches on the same local tier. Both now compile once. A pending
  cook coordinates by content key and writable local tier, and waiting callers reuse the
  published pack. A test also holds two separate local tiers in their compilers at the same time
  and retries the same key after a compiler failure.
- Progress: Vulkan graphics creation uses a resident fallback pair while the cook lane looks
  for the exact stages in the shared tier. With a deliberately stalled shared pack, the
  creation call fell from 2,011 ms to under 1 ms. The native fixture then loads the exact
  pack from the share. A separate device with an empty local tier still draws the exact
  shared pair on its first draw.
- Progress: A caller can request a background retry of a failed preparation after new packs
  arrive. A compilerless Vulkan device recovers both compute and graphics pipelines after
  three packs are delivered to its share, and the recovered graphics pipeline draws the
  reference pixel. The paused caller takes no shared hits. Duplicate requests reuse the
  pending or ready job, and the replay sees zero compiles, waits or validation messages.
- Progress: A queued graphics preparation owns its stage text once. Repeating the request
  reuses that copy. In six paired launches with two 256 KiB stages and 5,000 polls,
  stage-sized allocations fall from 10,000 to zero and median polling time falls from
  327.79 to 232.60 ms. At 64 KiB per stage the median falls from 81.70 to 63.46 ms.
- Next: Count normalization, key construction, pack reads, bytes and compiler invocations per
  distinct stage. Compare a bounded memory cache with direct pack reads and exercise cancellation
  while waiting for an active cook.
- Evidence: ShaderCache.find reads by content key. A lookup without compilation can still
  involve storage, including a shared tier.
- Done when: Verify a single successful cook per simultaneous identical miss, independent
  cancellation of waiters and retry after failure. Measure hot, absent, damaged and disconnected
  tiers. No shared I/O wait on the interactive path and no stale negative result after a pack
  arrives.
- Related: std.prism.shaders.090, std.prism.shaders.092, std.prism.shaders.098

### std.prism.shaders.094 — Derive a shipping manifest of reachable shader variants

- Tags: #feature #test #gpu #build #3d #streaming
- Progress: The bake publishes `shader-coverage.json` with the adapter, compiler identity,
  requested samples, sorted scene outcomes and portable stage packs with their byte counts.
  The shader set is prepared in a separate directory and installed through the replacement
  journal after the bake succeeds. A malformed glTF or Vulkan validation error stops publication.
  Driver caches stay in the staging directory. A native replay covers an empty scene and an
  unlit triangle, with 915 stage packs and a failed import that preserves the prior set.
  The published tier replays the scenes and fixed passes with 2,380 shader hits, zero compiles
  and zero Vulkan validation messages.
- Progress: Every shipped pack records the stage, entry point, exact generic arguments and
  ordered compiler input names of its cooked source. The bake matches this record to the
  verified pack path, including when a geometry alias chooses the ordinary source. The
  native comparison found 106 entry names and 836 specialized stages across 915 packs
  whose bytes matched the previous shipment.
- Next: Enumerate zone assets, runtime material features, weather, quality settings and pass
  declarations per device profile. Merge recorded sessions and keep the inclusion reason.
  Separate stage entry, arguments and dependencies from layout, attachments, sample count, fixed
  state and aliases.
- Evidence: The bake script executes sample scenes and empty frames at 1x and 4x on one Vulkan
  device. Runtime content and a different feature profile can request other stages.
- Done when: A deterministic manifest reports reachable, excluded and fallback variants with
  counts and bytes per zone. Test procedural materials, deformation, particles, water, terrain,
  ray queries and short storage ranges. Any observed unlisted request identifies its asset and
  missing dimension.
- Related: std.prism.021, std.prism.030, std.prism.materials.041, std.prism.shaders.097

### std.prism.shaders.095 — Cook reproducible stage packs without a rendering device

- Tags: #feature #test #gpu #build #compiler #streaming
- Progress: The bake cooks the stock indexed fallback stages through the shader store without
  creating their native pipelines. It shares stage selection with the renderer and takes the
  declared device capabilities. A clean stage-only replay produced the same 801 pack files
  byte for byte with an unavailable Vulkan driver. Peak RSS for the paired runs was 66 MiB
  for stage cooking and 5.1 GiB for the native fallback bake. The full bake renders the
  declared scenes to discover their stages. The resulting 915-pack set replays this corpus
  with 2,382 shader hits, zero compiles and zero Vulkan validation messages.
- Next: Feed the manifest's ordered text and arguments to the embedded compiler on a worker
  without Vulkan. Resolve device-dependent source choices from the declared profile. Compare the
  resulting modules against those requested by the native renderer.
- Evidence: ShaderText can compile embedded inputs independently. bake-shaders.swgs currently
  opens a Vulkan device to discover and populate stages.
- Done when: Clean workers produce matching stage bytes and manifest identities. Edit a shared
  include, a single material and the compiler version separately. Verify dependent rebuilds,
  unchanged unrelated artifacts, patch bytes and rebuild time. Keep driver-specific pipelines
  outside portable packs.
- Related: std.prism.shaders.090, std.prism.shaders.094, std.prism.shaders.096

### std.prism.shaders.096 — Require validation of every shipped SPIR-V module

- Tags: #test #validate #conformance #gpu #build #compiler #tooling
- Progress: The bake checks SPIRV-Tools v2025.1 before staging and validates each distinct
  packed module for Vulkan 1.3 before publication. The manifest records the tool, target,
  pack count and module count. A native bake verified 577 modules across 915 packs.
  Preflight rejects an absent or different validator, and a valid pack containing SPIR-V
  without an `OpMemoryModel` is rejected with the pack and compiler identity in the error.
- Progress: `bake-shaders --validate` audits an existing tier without Vulkan. It checks
  the compiler identity, pack inventory and declared sizes before revalidating the
  distinct modules. Missing, extra, resized and malformed packs fail the audit.
- Progress: A rejected or unreadable module reports the pack, compiler, entry point,
  exact argument values and ordered input names when the manifest records them. The
  command prints the complete validator message. A five-word SPIR-V header without
  `OpMemoryModel` and a damaged pack both exercise the diagnostic, including arguments
  larger than 2^53. Older manifests still report the full reason for rejection.
- Next: Run the audit in the release job after optimization and report the owning assets
  for rejected modules.
- Evidence: The compiler test helper skips the external check when /usr/bin/spirv-val is absent.
  A successful local test does not establish pack coverage.
- Done when: The release job rejects missing tools, malformed modules, skipped manifest entries
  and unexpected native validation messages. Publish checked versus expected counts, tool
  version and a reduced reproducer for injected failures. Keep hardware timing runs independent.
- Related: std.prism.030, std.prism.shaders.095, std.prism.gpu.020

### std.prism.shaders.097 — Prove offline gameplay coverage on a clean installation

- Tags: #test #validate #robustness #gpu #rendering #build #3d
- Progress: Scene preparation queues the software probe variant that unlit, diffuse and
  factor-based scenes can use while the hardware top level is pending. The High warm-cache
  replay now finds that variant before the first frame and reopens with zero stage compiles.
  The replay previously cooked one software probe stage in the background on the second open.
- Progress: A compilerless Vulkan device uses ordered alpha when the fixed stages are
  available in its local or baked tiers. A replay of intersecting transparent surfaces
  reads only the baked shader tier and matches the compiler-enabled image with zero
  compiles. Removing the fixed clear or a material capture stage keeps sorted transparency.
- Progress: A clean compilerless Vulkan replay mounts a cooked virtual base-color page pack
  with the matching baked shaders and reproduces the reference pixel with zero stage compiles.
  An ordinary-only shader tier renders the ordinary material and reports the missing virtual
  fragment when the page pack is bound.
- Progress: A High-quality player with only the published 915-pack tier switches from 1x to 4x
  MSAA, composes a second camera, then cuts between the views at mixed sample counts. The
  clean Vulkan installs found 140 shaders and published no packs, with zero compiles,
  fallback binds or validation messages. Removing the `composeView` fragment leaves both
  views drawable and reports the missing composition stage. The integration also compares
  the complete Reference images against a compiler-enabled bake on a ray-query-disabled device.
- Next: Extend the clean-install replay to weather and zone changes and more optional passes.
  Compare feature profiles and track native pipeline builds and first faithful images independently.
- Evidence: A baked neutral shader can conceal a missing specialization. Native pipeline
  creation can still occur with a complete stage pack.
- Done when: Every required stage resolves from approved artifacts with zero Swag compiles.
  Track fallback duration, first faithful image and unexpected native builds separately. Remove
  one required and one optional artifact and verify actionable failure or declared fallback
  respectively.
- Related: std.prism.shaders.094, std.prism.shaders.098, std.prism.gpu.006

### std.prism.shaders.098 — Expose nonblocking pipeline readiness to the game

- Tags: #feature #test #concurrency #gpu #rendering #api
- Progress: Compiled stages are looked up by normalized source, stage and compiler identity
  across the local, baked and shared tiers. A cached fallback is reused when requested under a
  different diagnostic name. The Vulkan fixture holds the compile lanes at zero, draws the
  fallback, then publishes the exact pipeline without a blocking stage compile.
- Progress: The Vulkan fixture also withholds the resolve once capture is ready. Both
  standalone and G-buffer capture keep rendering through the forward pass with identical
  pixels, no blocking shader compile and no pipeline wait, with CPU or GPU culling.
- Progress: Interactive frames request contact-shadow pipelines through background adoption.
  While the first variant is pending they keep the existing image. A ready fast trace remains
  active while the refined variant cooks. A paused-lane Vulkan replay reproduces the old
  synchronous creation and verifies both transitions with identical fallback pixels and no
  blocking stage compile or pipeline wait.
- Progress: A device exposing `Gpu.IPipelineReadiness` distinguishes unavailable, pending,
  ready and failed graphics or compute preparations. Polling can queue work and leaves the
  result available for adoption. Vulkan tests exercise paused lanes, a running worker,
  failed stage loads and completed attachment variants without waiting in the query.
- Next: Add a host request for a zone or view with explicit ready, safe fallback, pending,
  unsupported and failed outcomes. Allow explicit loading waits. Trace takePrepared, first
  native format creation and lockedVariant during an interactive replay.
- Evidence: A pending prepared job can be waited on. A queued job may instead be dropped for
  immediate creation. drawableMaterial excludes VisibilityResolve from its neutral path.
- Done when: A teleport during cooking never forces an unexpected synchronous build or wait on
  the interactive thread. Verify depth, IDs, shadows, alpha coverage and transparent order until
  the exact material appears. Exercise resolve, compute and missing fallback paths and report
  late requests by frame.
- Related: std.prism.021, std.prism.shaders.084, std.prism.shaders.099, std.prism.frame.001,
  std.prism.gpu.014

### std.prism.shaders.099 — Schedule pipeline builds against host deadlines and memory

- Tags: #optim #concurrency #gpu #api #startup #streaming
- Progress: A shader previously reserved the entire 4 GiB default cook budget, so two
  independent stages compiled serially in the same store. Shader recipes now estimate
  their own workspace. Device prerequisites can still use the full remaining budget
  when it is below the estimate. Two probe stages took a median 562 ms before and 347 ms
  after over six paired runs, with identical SPIR-V digests and 277 MiB peak reservations.
- Progress: Raising a paused lane limit now admits queued preparations and essential material
  cooks. Reducing the limit counts all running builds until they finish, including lanes
  outside the new limit. Vulkan fixtures reproduce both scheduler faults and exercise
  pause, resume and adoption over ten repeated runs.
- Progress: Base material cooks keep priority. Prepared passes and exact materials are
  admitted in enqueue order, including after adoption removes a completed preparation.
  In six paired single-lane Lavapipe launches with four older and 128 later preparations,
  the exact material starts sixth instead of 135th. Median time to its start falls from
  8.48 to 1.23 ms. The base material starts first in every launch.
- Progress: Extra Vulkan lanes on Linux use the smaller of host memory headroom and the
  visible cgroup v2 limits at the standard mount. The Cloud probe measured about 8.08 GiB
  of host availability and 4.35 GiB of cgroup headroom. The fixture checks nested and
  unlimited groups, exhausted limits and unavailable counters. A four-lane Vulkan replay
  adopts 12 prepared pipelines with zero validation messages.
- Next: Share admission limits with simulation and streaming through the host scheduler. Compare
  current essential, prepared and exact priorities with per-view deadlines and aging. Exercise
  pause, resume, zone replacement, camera cuts and shutdown during a driver call.
- Evidence: VulkanPipelineLane defaults to a bounded fraction of processors and accepts a zero
  limit. Sustained preparation could delay visible exact materials.
- Done when: Report oldest queued work, time to exact shading, memory peak and simulation p99
  across 1 to 8 lanes. Discard obsolete queued work, safely retire started calls and prevent
  starvation under sustained admissible load. Changing budgets needs no VulkanDevice cast.
- Related: std.prism.shaders.098, std.prism.frame.004, std.prism.gpu.009

### std.prism.shaders.100 — Publish a coherent shader generation during live editing

- Tags: #feature #test #robustness #concurrency #gpu #rendering
- Progress: Surface stages keep their draw-record paging, virtual base color and material
  specialization flags in generated fragments. Traced vertex paging uses the same convention.
  Reload replaces editable source from disk and carries the generated fragments into each
  rebuilt stage. The Vulkan view fixture edits the shared surface source, rebuilds three
  dependent pipelines, then verifies a tone-map edit, a rejected save and the original source.
- Progress: The Vulkan device publishes the pipeline results of one watched save together,
  at a submission boundary. A failed stage keeps the previous pipelines for the entire batch.
  Results from a superseded save are discarded and the affected pipelines are queued for
  the latest save. Native tests cover a failed specialization and a save made while the
  previous cooks are held on the queue.
- Next: Edit a shared include used by depth, shadow and color. Fail one dependent pipeline, then
  save again while old work and two views are active. Track include dependencies and group
  publication by compatible generation at a frame boundary.
- Evidence: Vulkan shadercook processes completed pipeline jobs individually. The reload path
  keeps experimental words outside shared packs.
- Done when: A failed group preserves the last valid set. A newer save supersedes late results.
  Every view of a frame sees one compatible generation. Retire old objects after GPU use, reset
  only affected histories and report source line, arguments and failing assets.
- Related: std.prism.shaders.101, std.prism.frame.007, std.prism.gpu.016

### std.prism.shaders.101 — Check dynamic Prism shader interfaces across stages and reloads

- Tags: #test #conformance #robustness #gpu #rendering #compiler
- Progress: Live reload compares the SPIR-V push-constant layout as well as its byte
  range. The check includes types, member offsets, array strides and matrix layout.
  Vulkan coverage keeps the old pipeline after a field type change or a move between
  offsets at the same total size, then accepts a compatible field rename.
- Next: Consume the compiler interface description at the dynamic Prism boundary. Compare final
  reflection with host roles, offsets, strides, formats, binding types, push ranges,
  specialization and workgroup size. Check links between stages including interpolation and
  attachment types.
- Progress: A reloaded vertex input keeps the type of the original input at its location.
  The Vulkan fixture changes a two-component input to four components, verifies that the
  previous pipeline keeps drawing, and recovers on the next compatible save.
- Progress: A reloaded classic graphics pipeline checks each fragment varying against its
  vertex output before creating the Vulkan pipeline. The Vulkan test rejects a float to
  unsigned integer mismatch at the same location and keeps the previous color until a valid
  save. The check allows narrower scalar or vector inputs when maintenance4 was enabled.
- Evidence: Descriptor table checks cover individual stages. Mesh stage links, interpolation
  and attachment types remain open.
- Done when: Reject equal-size field swaps, changed vertex types at stable locations,
  incompatible varying interpolation and changed writes before replacement. Accept compatible
  renames and supported texture aliases. Exercise baked, runtime and reloaded stages with
  explicit diagnostics.
- Related: std.compiler.132, std.prism.shaders.086, std.prism.shaders.089, std.prism.gpu.006

### std.prism.shaders.102 — Validate game-provided shader passes against graph declarations

- Tags: #feature #test #gpu #rendering #api #compiler
- Progress: An overlay can check a specialized shader and its actual push arguments against
  the pass's declared storage-buffer and sampled-texture accesses before recording. Buffer writes
  and atomics require a graph write. A test reproduces an omitted compute pass under a read-only
  declaration and checks rejection and retry. The Vulkan texture handoff exercises the same check
  on a fragment stage with a caller-owned sampled texture.
- Progress: An overlay can supply all candidates for a compiler-described indirect descriptor.
  Each candidate needs an access covering the operations of its table. Direct push-constant
  bindings are checked in the same shader. Resource tables omitted by the compiler still fail
  validation. Native Vulkan covers a transfer-fed sampled image, missing scope and successful retry.
- Next: Extend the check to raster material extensions and specify layout, capability, fallback
  and invalidation requirements.
- Evidence: Custom passes can introduce resource dependencies that the built-in shader set never
  exercises.
- Done when: An undeclared write is diagnosed before recording. Unknown indirect access requires
  an explicit conservative scope. Verify barriers, imported resource lifetime and fallback after
  a plugin reload or profile change without renderer internals.
- Related: std.prism.shaders.101, std.prism.frame.006, std.prism.materials.010, std.compiler.132

### std.prism.shaders.103 — Correlate compiler statistics with native shader cost

- Tags: #optim #gpu #rendering #compiler #tooling
- Next: Export SpirvStatistics by stage and variant alongside source, arguments, compiler
  version and pipeline ID. Match to native ISA, registers, spills, occupancy, memory stalls and
  GPU duration from available vendor tools.
- Evidence: compileStage returns words while the compiler also reports instruction, word access,
  split vector and exit flag counts. These describe intermediate code.
- Done when: Trace a slow frame to specific forward, visibility and ray variants. Report
  unavailable counters explicitly. Compare direct and paged triangle reads with identical hit
  IDs and distinguish driver creation time from execution cost.
- Related: std.prism.026, std.prism.shaders.084, std.prism.shaders.085, std.prism.shaders.104

### std.prism.shaders.104 — Compare Swag code generation with independent shader compilers

- Tags: #optim #test #gpu #rendering #compiler
- Next: Port a textured BRDF, a workgroup reduction and a traversal kernel to DXC or Slang with
  matching bindings, specialization, math options and inputs. Compare raw Swag output, selected
  spirv-opt passes and the independent compiler on the same driver.
- Evidence: SPIR-V size alone cannot rank generated machine code or final frame cost.
- Done when: Validate modules and outputs before timing. Report compiler CPU, native build, ISA,
  GPU duration and image error on integrated and discrete devices. Preserve a minimal case per
  regression and require a reproducible net benefit before adding an optimization pass.
- Related: std.prism.shaders.096, std.prism.shaders.103, std.prism.gpu.022

### std.prism.shaders.105 — Tune GPU optimizer passes against register pressure

- Tags: #optim #test #gpu #compiler
- Next: Compare texture groups of 1, 2 and 4 with lane read splitting enabled and disabled.
  Measure IR growth around runAll and remove unreachable feature paths before expanding heavy
  callees where valid.
- Evidence: optimizeForDevice inlines every call. TextureGrouper caps grouped reads at four.
  Longer live ranges can offset latency hiding.
- Done when: Compare large and small variants for code growth, compiler time, driver time,
  registers, spills, texture stalls and total frame cost. Verify derivatives, shared memory
  barriers and divergent branches. Keep only transformations with stable wins and equivalent
  output.
- Related: std.prism.shaders.103, std.prism.shaders.104

### std.prism.shaders.106 — Set numerical tolerances for precision and contraction changes

- Tags: #test #validate #gpu #rendering #image #compiler
- Next: Build paired kernels with controlled contraction and selectively reduced precision.
  Cover alpha thresholds, grazing angles, near-zero normals, large coordinates, thin triangles,
  HDR variance and temporal accumulation. Include nonfinite and denormal cases separately.
- Evidence: ShaderText enables float contraction. The older Arc FP16 experiment found localized
  differences despite similar average error and no consistent timing gain.
- Done when: Publish per-operation precision decisions with native conversion counts, GPU time,
  FLIP, regional tails, worst pixels and flicker in motion. Detect deliberate outliers. Preserve
  coverage and picking IDs in deterministic scenes and retain full precision where reduced
  precision fails.
- Related: std.prism.shaders.001, std.prism.shaders.088, std.prism.gpu.021

### std.prism.shaders.107 — Select compute workgroups by measured workload and device

- Tags: #optim #test #gpu #rendering
- Next: Inventory literal and symbolic group dimensions separately. Test 8 by 8, 16 by 8 and 64
  by 1 where equivalent on screen filters, light grids and particles. Match dispatch rounding
  and shared storage to each variant.
- Evidence: Many Prism kernels use 64 invocations. Workgroup size alone does not determine
  hardware subgroup width.
- Done when: Report throughput, occupancy, shared memory, barriers and added variants by
  architecture. Exercise odd extents, inactive lanes, partial waves and supported subgroup
  widths. Preserve edge values and barrier participation with a portable default on unknown
  hardware.
- Related: std.prism.shaders.001, std.prism.shaders.094, std.prism.gpu.022

### std.prism.shaders.108 — Prove shader key equivalence across pass-specific bit reuse

- Tags: #test #conformance #gpu #rendering #3d
- Next: Generate valid combinations around ShaderKey.forPass, fallback and surfaceStages. Vary
  one bit at a time, especially the shared bit for GBufferNormalBit and OpaqueSunOnlyBit.
  Compare entry, arguments, source, attachments, fixed state and winding against an uncached
  reference.
- Evidence: Pass-specific meanings and state masking permit intentional stage reuse. A collision
  can be invisible when the same scene always requests variants in one order.
- Progress: Prism's Vulkan fixtures share native pipelines only for the default adapter and
  ray-query options. A validated replay opens default, ray queries disabled, then default and
  compares the same image on each. Previously the middle profile borrowed pipelines made for
  a five-binding descriptor set and used a four-binding set, reporting 26 layout violations
  on graphics draws and compute dispatches. A fixture with a restricted profile opens its own device.
- Progress: Mesh shadow pipelines that bake depth bias now keep the cache of their view.
  A bias change rebuilds the canonical indexed and mesh handles and preserves their mirrored
  aliases. The fixture alternates two views and changes one bias, and also checks that a
  dynamic-bias device shares its pipelines across the views.
- Progress: Stock vertex, task and mesh stages reuse the ordinary shader pack when virtual
  base color changes only the fragment stage. The cache matches the complete generated
  geometry source, keeps exact legacy keys readable and gives an edited stage its own recipe.
  A replay compares 16 stage pairs with byte-identical SPIR-V and eliminates all 16 redundant
  compiles on virtual binding. Over six paired runs, the median for requesting the virtual
  geometry after cooking the ordinary stages falls from 154 to 6 ms.
- Done when: Reverse request order and randomize insertion across mirrored, paged, deformed,
  mesh and indexed paths. Shared stage keys produce equivalent code and shared native entries
  preserve all required state. Report the smallest conflicting pair and compare rendered IDs and
  coverage.
- Related: std.prism.021, std.prism.materials.041, std.prism.geometry.116

### std.prism.shaders.109 — Isolate a Lavapipe shader compilation stall on the Medium test scene

- Tags: #optim #robustness #test #gpu #rendering
- Evidence: On Mesa Lavapipe 25.0.7 with LLVM 19, the 64 × 48 `foggySky` fixture in
  `volumetricfog.swg` submits its first frame and waits past 75 seconds on readback. The renderer
  thread is waiting on the Vulkan fence. A driver thread is in LLVM `CoroSplitPass` and
  `buildCoroutineFrame`, and the test process grows past 4 GiB RSS in the broader run. The same
  wait occurs before local fog binning and with fog or multisampling disabled independently.
- Isolated `transparent indirect visibility` (`transparentvisibility.comp`) by waiting for each
  graph pass. The original 307,304-byte SPIR-V contains nine ray-query initializations and the
  dispatch still waited at 70 seconds. Reusing the traversal sites across samples and specializing
  by the available traced materials and emitters gives the diffuse fixture a 54,012-byte SPIR-V
  with two initializations. The isolated dispatch completed in 10 seconds with the Mesa cache
  disabled and took 1 ms on the next frame with caching. The metallic and emissive variants keep
  the respective reflected-ray paths and are covered by the stage tests.
- Progress: With the Mesa cache disabled the next stall was `probe trace` (`probetrace.comp`).
  Its general software variant still waited after 145 seconds and took the test process above
  5 GiB RSS. The renderer now selects `probetrace.factors.comp` for eligible software traces
  with no material maps, transmission, baked light, environment or mesh emitters. It keeps
  factor and vertex coverage for masked and blended surfaces. The stage test compares the
  ray distances and light against the general variant byte for byte. The full two-render
  `foggySky` fixture passed in 69 seconds with the Mesa cache disabled on the same Lavapipe,
  with a sampled peak resident set of 1.03 GiB for the test process. The repeat with a populated
  Mesa cache passed in 4.2 seconds.
- Evidence: the `uplink-gold` Turn replay at `89c612401e`, High at 960 × 540 and render scale 0.5,
  timed out at 900 seconds without producing an image on Lavapipe 25.0.7 with a cold Mesa
  cache. Resident memory was about 6 GiB. The active view thread was in LLVM 19.1.7 live-interval
  analysis under Lavapipe's JIT. A retry of the same view at the same revision on Lavapipe
  26.1.6 ended with SIGSEGV before the first image. The shader remains unidentified.
- Evidence: on Lavapipe 26.1.6, the default High Turn of `salon-cove` also ended with SIGSEGV.
  The High Turn of `Sponza345` with the archived GLB timed out after 720 seconds without an
  image. During both replays the view was observed compiling code in LLVM's MCJIT.
- Evidence: on Lavapipe 26.1.6, a Periscope Black High replay failed before its first image.
  An ORC build of the same Mesa source reported unresolved `fminf` and `fmaxf`. The Linux Vulkan
  device now exposes the driver's math library for JIT resolution (`ccf11d4382`). The stock
  driver completes both full Periscope Black paths with that fix and no preload.
- Evidence: on a cold Uplink Gold High Turn at `b1dff56996`, waiting after each graph pass
  isolated the first long wait to `probe trace (hardware)`. The software adapter advertises
  Vulkan ray queries. A Lavapipe worker was promoting stack variables to SSA in LLVM's SROA pass.
- Progress: The ray-query probe trace uses the existing factor-only material path when the
  scene permits it. In the cold Uplink Gold pass replay, `probe trace` completed in 14.2 seconds
  after specialization, down from 1,281 seconds with the general shader. The
  separate probe light pass now uses the same material specialization and went from 121.5 to
  2.9 seconds in this replay. A deterministic fixture compares ray output byte for byte for both
  traversals and after deferred lighting. Adaptive gather still incurs separate cold driver work.
- Progress: The adaptive gather and its cell refresh also use the factor-only material path when
  eligible. In the cold Uplink Gold replay, gather and refresh went from 192.5 and 137.5 seconds
  to 15.9 and 12.4 seconds. The deterministic stage fixture checks that the gather atlas and the
  refreshed cells match with both traversals. The reflection trace and forward pass still
  dominate the remaining first-frame work in this replay.
- Progress: Traced reflections use the factor-only material shader when the probe material checks
  permit it. An already prepared general shader for the requested traversal can draw while the
  specialized shader compiles. In the cold Uplink Gold pass reproducer, the specialization took
  8.6 seconds for the trace dispatch, down from 127.0 seconds. The deterministic stage fixture
  checks identical reflected ray positions and allows one half-float step of radiance rounding
  with both traversals.
- Progress: Scenes with constant materials can use these passes with studio lighting. A live
  panorama keeps the probe-to-camera visibility test. On the instrumented cold Periscope Silver
  Turn, probe trace took 20.1 seconds and deferred light took 3.7 seconds. A separate High replay
  with the Mesa cache populated produced all 35 benchmark images after nine loading frames.
  The probe, gather, cell refresh and reflection stage fixtures compare the outputs in studio
  light with both traversals.
- Progress: Index-matched volumes keep layered transmission and attenuation without scheduling
  a traced exit. The isolated first Dye Dense dispatch compiled and ran the exit pass in 374.9
  seconds before culling these bounds. Two High replays with nine loading frames went from 77
  exit dispatches to zero. A native Vulkan fixture checks the same tinted readback and keeps
  tracing an exit when the material uses IOR 1.5.
- Progress: Unmapped thin glass and clear shells can use factor-only probe trace, deferred light,
  gather and traced reflection shaders. The probe fixture compares light and visibility through
  tinted panes and absorbing shells and checks that adding a map restores the general variant.
  Dye Dense Travel and Canopy Single Turn reached nine loading frames and produced their four
  High replay images without Vulkan validation errors on Lavapipe 26.1.6.
- Progress: A scene whose traced surfaces are all unlit uses specialized probes, gather, cell
  refresh and reflections. The shaders keep base color textures and alpha-mask coverage. In an
  instrumented cold Transparency Mask Turn on Lavapipe 26.1.6, the probe trace went from 1,201.8
  to 18.8 seconds and the adaptive gather from 215.6 to 10.6. The general replay timed out at
  1,600 seconds during cell refresh, before its first image. The specialized replay reached
  readback in 130.5 seconds and saved four images after nine loading frames. Uninstrumented
  Transparency Mask and Transparency Intersection replays also saved four High images each.
  Native stage fixtures compare the masked unlit trace with the general shader on both
  traversals and verify selection falls back after a material becomes lit.
- Evidence: On Lavapipe 25.0.7 at `0c76c9ed2c`, Medium `foggySky` submits its first frame
  in 5.9 seconds and waits 73.0 seconds on readback with an empty Mesa cache. A separate process
  with the populated Mesa cache completes both views in 4.6 seconds. With the cache disabled,
  serial pass replay spends 43.7–43.9 seconds in the first ordered alpha capture and 2 ms in the
  second. The timed baseline peaks at 1.07 GiB RSS. A trial sharing the two visibility sampling
  sites in the fragment preserves both image checksums and takes 42.4 seconds in the cold capture.
- Progress: Scenes with constant materials and mesh emitters use specialized probe trace, deferred
  light, gather and cell refresh shaders. The native fixtures compare ray, atlas and cell bytes
  with the general shaders on both traversals. On Lavapipe 26.1.6, the 960 × 540 High Turn of
  Salon Cove has 24 emissive triangles. The general replay saved its first image at 1,345.5
  seconds and reached the 1,400-second limit before completing. With an empty Mesa cache the
  specialized replay read back its first frame at 257.5 seconds, saved its first image at 295.2
  seconds and completed all 35 captures after nine loading frames, with no Vulkan validation
  errors. At three common poses the mean absolute RGB difference is 0.56–0.64 levels out of 255.
  The full image metrics stay within the thresholds against the `b1dff56996` Lavapipe replay.
- Progress: The mesh-emitter variants also shade diffuse sheets whose transmission and surface
  data come from constants. The probe traces still follow diffuse transmission, and the general
  shaders serve mapped sheets and scenes with panes. In an instrumented Shade Cool cold replay
  on Lavapipe 26.1.6, the map-capable sheet trace, adaptive gather and cell refresh took 267.1,
  105.8 and 124.8 seconds. Their factor variants took 28.9, 22.0 and 14.4 seconds. The stock
  960 × 540 High Travel with an empty Mesa cache now reads back its first frame at 272.3 seconds
  and records all 35 captures after nine loading frames, with no Vulkan validation errors.
  Both paired reduced replays pass the image thresholds. The native fixtures compare the
  probe rays, gather atlas and refreshed cells with both traversals and check mapped fallback.
- Progress: Traced reflections read constant surfaces in scenes with mesh emitters and retain
  their direct emitter sampling. In the instrumented cold Shade Cool Travel, the reflection
  dispatch went from 58.55 to 8.31 seconds. The uninstrumented 256 × 144 pair on Lavapipe 26.1.6
  reached first readback at 203.1 and 159.3 seconds. Both versions recorded 35 views after nine
  loading frames with no Vulkan validation errors. The eight moving poses differ by 0.30–0.50
  mean absolute RGB levels. The moving-to-settled error is 2.974 and 2.976 levels, within the
  motion thresholds. The paired reduced Relay Gold Turn also records 35 views per version
  after nine loading frames with no validation errors or motion flags. The native stage checks
  reflected hit positions and radiance on both traversals and keeps the general ray-query trace
  available during preparation.
- Progress: An unmapped scalar dielectric specular weight already lives in the traced surface.
  It can use the factor variants while tinted and mapped specular keep the material lookup.
  On Lavapipe 26.1.6, the instrumented cold reflection dispatch in the second view of
  `probetraversal.swg` took 68.9 seconds before and 7.9 seconds after. The old serial test
  reached its 820-second limit in the fourth view's software probe trace. With scalar factors
  that dispatch took 15.5 seconds, and the two normal native cases finished in 215 seconds
  with an empty Mesa cache. With a scalar specular weight of 0.375 in Thin Divider, the lit
  and isolated views at 256 × 144 match exactly in display RGB and reconstructed indirect
  radiance after 64 frames, with no Vulkan validation errors. The rotated Canopy Cyanfirst
  control reaches nine loading frames across four launches. Its four moving views have a 95th
  percentile RGB delta of one level, with isolated larger differences in repeat launches of
  both versions.
- Next: Compare current Mesa and a physical Vulkan adapter for the mapped, lit and transmitting
  variants. Measure cold compilation time and peak memory independently from frame execution.
- Done when: The fixture reaches readback with bounded compiler memory, and any shader change
  preserves the pixels and its cold and warm cost on the supported adapters.
- Related: std.prism.shaders.103, std.prism.postprocess.018

### std.prism.shaders.110 — Light standard opaque surfaces with one shader shared by their materials

- Tags: #optim #gpu #rendering
- Evidence: Before the split, `resolveSurface` fetched the triangle, evaluated the material and lit it in one
  fragment shader, so each material with its own shader compiled the whole lighting again. Cold
  DerelictCorridor, direct light without shadows at Medium, Intel Arc integrated GPU, seven lanes, CPU and GPU
  throttled: 77 `material.VisibilityResolve` pipelines took 881 seconds of driver time, about 11 seconds
  each. 164 `material.GBuffer` pipelines evaluate the same materials without lighting and took 447 seconds,
  under 3 seconds each. Each also has its variants for probes, shadow maps, punctual lights and filtered
  shadows, so changing a lighting setting compiles the materials again.
- Design, the passes: Split the resolve in two for the pixels of the visibility buffer.
  1. The surface pass keeps one pipeline per material and the indirect tile draws of `VisibilityTiles`. It is
     `resolveSurface` up to `reader.core`, with parallax, decals, surface layers, terrain and wetness. It
     writes a surface record and makes the emission available to the lighting pass.
  2. The lighting pass runs after it, over the tiles that hold a standard pixel, each listed once. It rebuilds
     `LitSurface` from the record, then runs the rest of `shadeRead`: screen occlusion, probes, environment,
     sun and local lights, then `opaqueLight`. Combine the emission with the lighting before `opaqueLight`:
     it adds the frame's emitted light once and limits the exposed sum to the half-float range. Adding two
     separately limited contributions into the half-float scene color can overflow and change the result.
  The lighting bits leave the key of the surface pass: `ProbesBit`, `PunctualOnlyBit`, `NoShadowMapsBit`,
  `PointLightsOnlyBit` and `FilteredLightBit` select variants of the lighting pass alone. The marks of virtual
  shadow pages move with the lighting. The feedback of virtual textures stays with the material.
- Record: The storage buffer uses 64 bytes per pixel: half-float base color, occlusion, roughness, metallic,
  RGB `f0` and scalar `specular`; octahedral shading and triangle normals; full-precision emission, world position
  and unmapped normal. Keep `specular` separate from `f0`: both are needed for the Fresnel response. On the
  CPU comparison, packing the unmapped normal or reconstructing the position from depth changes a shadow edge
  by up to 10 display codes; retaining both in full precision keeps the tested views within one code.
  `ShadowSurface` reconstructs the position changes toward the next pixels from the triangle plane, so a
  neighboring pixel on another surface cannot change the shadow bias. The draw and material come from the
  decoded visibility pixels, which `surroundings` also reads.
- Design, the limits: The record holds the standard lobes alone, including authored materials and colored `f0`.
  Keep the current resolve for the features of `SurfaceKey.isLayered`, for the iris, for `Unlit`, and for a scene with baked
  irradiance maps, which are read with the texture coordinates of the draw. Choose the path per permutation in
  `ShaderKey`, so a tile can hold both: each pass leaves the pixels of the other as they are. The transparent
  pass, the forward fallback, MSAA and devices without enough color images do not change. The untextured
  direct light applies its gray surface in the lighting pass; the neutral view skips that pass.
- Next: Compare the shared path with the original on the corridor: image difference per camera, cold driver
  compilation time and peak memory, and warm GPU time of the surface and forward passes. Assess whether the
  64-byte record's bandwidth outweighs the reduced compilation, and reduce it only with measured image and
  shadow error. Validate mixed fallback materials, lighting changes and the first frame on physical adapters.
- Done when: A new standard material compiles no lighting, and a lighting setting compiles no material. The 29
  cameras of the corridor and the shader stage tests keep their image within the tolerance of the record, the
  warm GPU frame is no slower at Medium on the integrated GPU, and the cold compilation time is recorded
  before and after on the same machine state.
- Related: std.prism.shaders.103, std.prism.shaders.105, std.prism.shaders.111

### std.prism.shaders.111 — Evaluate each opaque material once per frame

- Tags: #optim #gpu #rendering
- Evidence: With the visibility buffer captured in the G-buffer, `recordSurface` evaluates the material of every
  rasterized fragment for the normal, roughness, metallic and reflectance, then the resolve evaluates it again
  for the visible pixels. On a warm 66 ms corridor frame at Medium on the integrated GPU, the G-buffer took
  23 ms and the forward pass 25 ms. The visibility surface pass is declared before the screen-space passes,
  which still read the raster G-buffer.
- Next: Let the screen-space passes read the recorded surface. The raster then writes the depth, the identity
  and the motion alone, and evaluates only the coverage of masked materials. The layered materials also fill
  the part of the record that the screen-space passes read, before their own resolve. Keep the raster G-buffer
  for the draws that the resolve cannot shade: deformed, fading, or without storage. Preserve motion and identity
  when updating the surface and reflectance images. The GPU pipeline now accepts independent attachment masks
  on devices that support them; use the existing G-buffer path when they are unavailable and validate Vulkan.
- Done when: An opaque pixel that the resolve shades evaluates its material once, occlusion, reflections, global
  illumination, temporal upscaling and motion blur keep their image, and the GPU time of the corridor drops at
  Medium on the integrated GPU.
- Related: std.prism.shaders.110
