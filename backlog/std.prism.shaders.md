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

### std.prism.shaders.004 — Keep reused emissive samples tied to their light

- Evidence: `RayScene.place` rebuilds the emissive triangle array in live slot and primitive
  order. `restir.comp` stores an array index and barycentrics in the reservoir, then merges the
  previous sample and weight using that index in the new array. Removing emitter A from
  `[A, B]` makes A's saved index zero name B, so the count and weight from A's proposal can
  enter the new reservoir as a sample of B. A bounds check still accepts zero.
- Next: converge two differently colored emissive meshes, remove the first while the receiver
  stays put, and compare the immediate reservoir with a cold control. Validate the light's
  identity across frames or invalidate reservoir reuse when triangle indices are reassigned.
- Done when: inserting, removing or reusing an emitter slot cannot attach its saved weights to
  another triangle, and a stable light list retains reuse.
- Related: std.prism.gi.002, std.prism.gi.023, std.prism.gi.044

### std.prism.shaders.005 — Choose transparent visibility taps by lobe before depth

- Evidence: `transparentVisibility` in `forwardocclusion.glsl` picks the closest depth from
  the two grid receivers before checking whether the tap stores diffuse or reflected visibility.
  At fragment depth 10, a diffuse tap at 10.01 suppresses a reflected tap at 10.02 even with a
  reach of 0.1. The spatial filter in `transparentvisibility.filter.comp` similarly picks
  by placement and depth before checking the lobe.
- Next: exercise crossing diffuse and metallic blended cards whose depth order changes within
  the filter footprint. Select the nearest compatible tap and compare against isolated cards.
- Done when: each visible card retains valid visibility on either side of the crossing and
  the filter never borrows the other lobe's signal.
- Related: std.prism.materials.003

### std.prism.shaders.006 — Match raster sidedness when choosing transparent ray receivers

- Evidence: the transparent and alpha-capture pipelines cull back faces for single-sided
  materials. `traceVisibilityReceivers` traces the camera leg without a facing test and can
  spend its receiver budget on a back-facing blended card that the camera never draws.
  `measureVisibility` finds which side the hit faces after the receiver has already been chosen.
- Evidence: `tracedreflections.glass.comp` also chooses its receiver with a two-sided
  `traceClosest` on the camera leg, then discards a single-sided back face. A hidden back
  face of a near pane can prevent the farther pane from receiving a reflection sample.
- Next: put a one-sided blended card facing away from the camera in front of two visible
  receivers, and compare the selected placements with the raster result. Repeat with a
  back-facing pane in front of a visible reflecting pane. Apply the raster sidedness rule
  during receiver selection on software traversal and ray queries, including mirrored draws.
- Done when: single-sided back faces neither take a receiver slot nor hide a visible receiver,
  while double-sided cards retain their expected visibility and panes retain their reflections.
- Related: std.prism.materials.003

### std.prism.shaders.007 — Count each reused reflection ray once

- Evidence: `tracedreflections.resolve.comp` rejects off-grid sample addresses to keep clamping
  from counting a bright ray twice. The rotated pattern can repeat an interior address after
  rounding. At 75 degrees and unit spread, zero-based taps 6 and 11 both round to `(1, -2)`.
  The duplicate can count as the second brightest ray and defeat the isolated-firefly bound.
- Next: inject a single bright ray at the repeated address of an interior 12-tap resolve.
  Compare a unique-address pattern or a deduplicated gather at matching sample budgets.
- Done when: a repeated address cannot disable the firefly bound, and distinct bright rays
  still retain their light.
- Related: std.prism.gi.024

### std.prism.shaders.008 — Keep temporal upscaler locks finite across exposure changes

- Evidence: `upscale.comp` rescales the saved lock luminance by the current-to-previous
  exposure ratio and writes the product of luminance and remaining lifetime to `Rgba16Float`.
  A retained lock of 40,000 with a twofold exposure increase and a decay of one eighth writes
  70,000, beyond the finite range of the history format. Its next bilinear read can carry an
  infinity into the lock comparison, or a NaN when the lifetime reaches zero.
- Next: build a narrow HDR feature that leaves a lock, then step exposure by one stop as the
  feature flattens. Read both the weight and color histories before tone mapping.
- Done when: the history stays finite and a valid HDR lock keeps its intended lifetime and
  color through the exposure step.
- Related: std.prism.postprocess.002

### std.prism.shaders.009 — Reconstruct local exposure at the actual edge cell centers

- Evidence: `exposure.local.comp` clips a partial cell's sample center to the last source texel.
  `tonemap.frag` reconstructs on the nominal uniform grid and clamps the cell indices only.
  With a 17-texel source and an 8-texel step, the last two centers are at 12.5 and 16.5 in
  source pixel coordinates. At 16.5, the reconstruction still gives both cells half of the
  spatial weight, before applying the luminance weights.
- Next: compare reconstruction with interpolation between the actual centers for source sizes
  whose last cell is clipped along either axis. Include a one-cell map and a high-contrast
  feature at the right and bottom edges.
- Done when: reconstruction places every cell at its sampled center and the border response
  stays consistent as output dimensions change.
- Related: std.prism.postprocess.001

### std.prism.shaders.010 — Preserve local exposure when bilateral weights are tiny

- Evidence: `localLuminance` in `tonemap.frag` floors the denominator at 1e-6 while keeping
  the weighted log luminance unchanged. When the four cells all have center and filtered logs
  of -4 and the pixel has log luminance 8, the weights sum to 2^-24. The shader returns
  about -0.238 instead of -4. With a global log of -4 and local strength 1, the shader
  applies a two-stop darkening although the local and global estimates agree.
- Next: exercise a small HDR highlight between map samples. Compare stable normalization
  with an explicit global fallback when there is too little support for a local estimate.
- Done when: equal local and global estimates produce no exposure correction at any pixel
  luminance, and the low-support case stays finite and stable.
- Related: std.prism.postprocess.001, std.prism.shaders.009

### std.prism.shaders.011 — Reuse triangle classification across cluster raster routing

- Evidence: `visibilityraster.comp` classifies every chunk to choose compute or hardware
  rasterization. After the routing barrier, it keeps the first chunk's results but classifies
  the other chunks again unless the entire cluster went to the mesh tail. A full 192-triangle
  streamed cluster rasterized by compute runs 320 classifications, repeating the transformed
  vertex fetches, clip tests and setup for 128 triangles.
- Next: compare retaining just the classification and setup needed for the chosen path
  with recomputation. Measure register or shared memory use and time the compute and vertex
  tail paths on scenes with full streamed clusters.
- Done when: the visibility texels and the tail contents agree, and time for streamed
  clusters drops without a measured regression on the mesh tail path.
- Related: std.prism.materials.003, std.prism.geometry.006, std.prism.geometry.008

### std.prism.shaders.012 — Combine visibility permutation bits within each tile

- Evidence: every covered pixel with a nonzero resolve group in `visibilityclassify.comp`
  atomically ORs its group bit into the mask word owned by its 8-by-8 workgroup. A full
  tile with a single permutation issues 64 atomic operations to set the same bit.
- Next: compare reducing permutation bits within the workgroup or subgroup before publishing
  each mask word. Include uniform and mixed tiles, group indices across word boundaries,
  empty pixels, invalid records and partial edge tiles.
- Done when: the tile masks, decoded pixels and optional counters match the current pass
  and classification is faster on representative scenes.
- Related: std.prism.materials.003, std.prism.geometry.008

### std.prism.shaders.013 — Reuse the base probe ray directions

- Evidence: `probeRayDirection` computes the spherical Fibonacci direction before applying
  the probe's signs and the frame rotation. At 128 rays per probe, each of the 96 blended
  directions is evaluated in the trace and again in both variants of `probeupdate.comp`
  for a probe that stays active. Valid radiance-cache hits evaluate it again in
  `probecache.comp`. Placement rays likewise reevaluate the fixed sequence in relocation.
- Next: compare a small shared table of base directions for the configured ray count with
  the current sine and cosine path. Measure trace, relocation and both atlas updates at
  the supported ray counts. Verify that every consumer reconstructs the direction used
  for the original hit and that cache points stay in the same cells.
- Done when: direction reuse lowers GPU time while retaining placement, distance and
  irradiance within the established precision of the current trace.
- Related: std.prism.gi.001, std.prism.gi.032, std.prism.gi.040

### std.prism.shaders.014 — Keep per-sample coverage in the tone-mapped MSAA resolve

- Evidence: `sceneresolve.frag` accumulates premultiplied samples with weight
  `1 / (alpha + luma)`. Its accumulated alpha is therefore `1 / (1 + straightLuma)`
  per nonzero sample, independent of how much that sample covers. The sorted transparent
  pass can leave fractional alpha in the multisampled scene target. In a pixel split
  evenly between samples with straight luminance 1 at full alpha and 4 at alpha 1/16,
  the shader resolves premultiplied luminance 0.987. Weighting each premultiplied sample
  by the intended `alpha / (alpha + luma)` gives 0.570 at the same resolved alpha of 0.53125.
- Next: extend the MSAA resolve fixture to exercise unequal, nonzero sample coverage.
  Compare against the coverage-weighted reference, including transparent edges over clear
  and opaque backgrounds.
- Done when: fractional samples contribute in proportion to coverage and tone-mapped
  weight, while fully covered and empty samples retain the existing resolve.
- Related: std.prism.materials.001, std.prism.materials.003

### std.prism.shaders.015 — Clip glossy glass history against the current receiver surface

- Evidence: `glassreflections.temporal.comp` checks both identity and depth for the
  previous bilinear taps, but the current 3-by-3 clipping window checks identity alone.
  Two folds of the same pane can have the same placement and side and different depths.
  If a reflection disappears at the nearer fold and a farther fold still has the old color,
  that unrelated tap can keep the clip bound open. At full reprojection support, a stale
  sample within the enlarged bound retains 72% of its old signal on that frame.
- Next: remove a reflected target from one fold while a neighboring fold still sees it.
  Compare bounds formed from taps whose depths match the current pane, allowing for its
  depth slope.
- Done when: a different depth layer cannot keep a vanished reflection alive, and the
  temporal filter still gathers valid history across a sloped pane.
- Related: std.prism.materials.003, std.prism.gi.008

### std.prism.shaders.016 — Keep distant glass and shadow depth guides representable

- Evidence: `tracedreflections.glass.comp` and `glassrefraction.comp` write view depth
  in an Rgba16Float alpha channel; `contactshadow.comp` similarly writes positive linear
  depth in Rg16Float. The orbit camera's far plane grows with scene radius and distance.
  At a view depth of 70,000 world units, the guide cannot be stored as a finite half value.
  Both infinity and the largest finite half value fall outside the forward matching
  tolerances, so valid glass rays and contact masks can be discarded.
- Evidence: `tracedshadow.comp` writes the same unscaled receiver depth to Rgba16Float,
  and its temporal pass also stores the filtered signal in that format. The opaque
  forward shader checks that depth before taking visibility from the traced shadow.
- Next: compare finite, relative depth guides or full-width depth where required across
  scene scales. Check glossy and mirror reflection, closed-glass sky exits, contact
  masks and traced directional shadows at depths on either side of the format limit.
- Done when: a valid guide stays finite and matches its receiver at large view depths,
  and nearby depth layers retain the existing rejection behavior.
- Related: std.prism.shadows.001, std.prism.materials.003, std.prism.materials.012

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

- Evidence: `glassreflections.spatial.comp` reads a placement and a packed depth and
  radiance sample for each tap of its 3-by-3 filter. A full interior 8-by-8 workgroup
  on a single pane visits 576 tap addresses across its invocations, with only 100
  distinct addresses. It also decodes the same packed guides in several invocations.
- Next: compare staging a tile and its one-cell halo once per workgroup against the
  direct reads. Profile dense planar panes and sparse or folded panes, where the direct
  path can stop early, and compare the filtered radiance, coverage and inverse depth.
- Done when: the filter preserves its edge and layer rejection and runs faster in the
  dense case without increasing the cost of the sparse case.
- Related: std.prism.materials.003, std.prism.shaders.015

### std.prism.shaders.019 — Keep near ray hits under scene translation

- Evidence: `traceOffset` in `raytrace.glsl` pushes the start along the surface normal
  by 1e-4 times the distance from the world origin, with a minimum scale of one.
  Translating a receiver and its camera and caster together from world X=0 to X=1,000
  raises the offset from 0.1 mm to 100 mm in meter units. An upward ray from the
  translated receiver starts above a parallel blocker 50 mm away that the original
  ray hits. Both traced occlusion and traced directional shadows use this offset.
- Next: translate a receiver and a nearby blocker together with the camera. Compare
  an offset based on the hit-position error and representable world coordinates,
  keeping the G-buffer reconstruction error and the proxy guard in the test.
- Done when: both traversal paths retain the blocker under translation within
  representable scene precision, without reintroducing self-intersections.
- Related: std.prism.shadows.001, std.prism.gi.001, std.prism.gi.015

### std.prism.shaders.020 — Preserve cutout coverage in the Vulkan BC7 base level

- Evidence: `texturecook.bc7.comp` chooses a shared parity bit per endpoint by
  minimizing RGBA error. For a uniform RGBA8 block of (17, 33, 65, 128), the odd
  endpoint (17, 33, 65, 127) scores 1, and the even endpoint (16, 32, 64, 128) scores
  3. The block decodes to alpha 127, so a mask with cutoff 0.5 discards the whole
  block even though the source passes. The host can choose this opt-in encoder for
  the base level of an alpha-bearing BC7 texture.
- Next: cook a cutout around its threshold through the real streaming path and read
  back coverage at the base level and across the first mip transition. Compare an
  alpha-aware fit with routing affected textures to the established fallback, including
  textures shared by materials with different cutoffs.
- Done when: the Vulkan base level retains the authored coverage of the threshold
  fixture, and opaque color textures can still use the fast path.
- Related: std.prism.materials.002, std.prism.streaming.001

### std.prism.shaders.021 — Keep narrow directional shadow disks from collapsing to a ray

- Evidence: `tracedshadow.comp` reconstructs the disk radius from its cosine in
  32-bit floats. At an angular radius of 0.0001 radians, the cosine rounds to one.
  Every sampled sine is then zero, even though a disk sample at radial quantile
  0.75 should have a transverse component near 8.66e-5. A narrow, nonzero light
  becomes a hard shadow and spends its ray budget repeating the same direction.
- Next: compare a cap sampler that retains the small transverse component with
  a double-precision reference and an analytic blocker edge. Specialize the exact
  zero-radius case to one traversal and check opaque, cutout and blended casters.
- Done when: nonzero radii retain the expected penumbra, and a point-like directional
  light traces once per signal texel with matching visibility.
- Related: std.prism.shadows.001, std.prism.gi.003

### std.prism.shaders.022 — Accumulate open-ray moments for traced bent normals

- Evidence: `tracedocclusion.comp` normalizes each frame's sum of open directions
  and substitutes the surface normal when all its rays are blocked. The shared
  `temporal.comp` occlusion path averages RGB without using the open fraction. With
  one ray per frame and equal filter weights, three blocked frames and one open ray
  at 60 degrees yield a bent direction about 14 degrees from the normal. The only
  open ray points at 60 degrees. The scalar visibility of one quarter is still correct.
- Next: compare accumulating the unnormalized directional moment through both
  spatial and temporal filters and normalizing for shading. Use a receiver with a
  known narrow opening beside a diffuse and a glossy patch, with one and several rays.
- Done when: the direction converges toward the cosine-weighted opening, including
  when several visits see no open ray, while scalar visibility and the horizon
  occlusion path retain their behavior.
- Related: std.prism.gi.001, std.prism.gi.003, std.prism.gi.008

### std.prism.shaders.023 — Mark each virtual shadow page once per guard rectangle

- Evidence: `virtualMarkAround` in `lights.glsl` looks up and marks four corners
  at offsets of two texels. At 11,664 of the 12,544 texel centers in a 112-by-112
  page interior, all four corners address the same page. Each corner repeats the
  page-coordinate and window work and tests the same mark word, even when the guarded
  atomic write has already been avoided.
- Next: compare finding the bounds of the guard rectangle in page coordinates and
  visiting each intersected page once. Compare mark buffers including negative
  coordinates, clipmap boundaries, level transitions and wide penumbrae, then time
  the marking pass in the stationary and moving Bistro views.
- Done when: the mark buffers match and redundant page tests decrease without a
  frame-time regression at page or window boundaries.
- Related: std.prism.shadows.005, std.prism.shadows.006

### std.prism.shaders.024 — Keep normals finite when skinning flattens a surface

- Evidence: `deformVertexWith` in `forward.deformed.vert` evaluates
  `transpose(inverse(linear))` on the blended joint transform without a singularity
  check. A joint scaled by (1, 1, 0) keeps a triangle in the XY plane nondegenerate
  and leaves its geometric normal along +Z, while the shader takes the inverse of
  a singular matrix. The forward and G-buffer passes can receive an undefined normal
  for a triangle that still covers pixels.
- Next: pose a skinned card through a scale of zero on its normal axis. Compare its
  forward and G-buffer normals with the geometric reference and check nearby
  nonsingular poses and triangles collapsed by the same joint.
- Done when: visible triangles keep finite, correctly oriented normals through the
  singular pose and lighting and coverage agree across the passes.
- Related: std.prism.025, std.prism.shaders.025

### std.prism.shaders.025 — Preserve tangent handedness through mirrored joints

- Evidence: `forward.deformed.vert` transforms the tangent by the blended joint
  matrix and the normal by its inverse transpose. `forward.vert` carries the
  authored sign through that deformation and changes it only for a mirrored model
  transform. With a joint reflected along X and an unmirrored model, a +Z normal
  and +X tangent become +Z and -X. The reconstructed bitangent is then -Y, although
  the joint leaves the authored +Y bitangent unchanged.
- Next: compare otherwise identical normal-mapped cards mirrored through a joint
  and through the model matrix. Isolate tangent orientation with double-sided
  shading, and check both authored signs and the case where both transforms reflect.
- Done when: the skin and instance transforms both contribute their orientation
  and the normal map tilts the two reference cards in the same direction.
- Related: std.prism.materials.002, std.prism.025, std.prism.shaders.024

### std.prism.shaders.026 — Keep occlusion mip selection consistent when maps are shared

- Evidence: `material.glsl` samples separate occlusion with `materialTexture`,
  which includes the temporal upscaling mip bias. With
  `SHARED_OCCLUSION_ROUGHNESS`, it takes the red channel from the unbiased
  `lobeTexture` lookup instead. At half linear render resolution the bias is -1,
  so an unbiased footprint at mip 1 can read occlusion from mip 1 when packed
  with roughness, or from mip 0 with identical standalone sampling inputs.
- Next: render identical occlusion data as a shared ORM texture and as a separate
  texture at native and upscaled resolutions. Choose one occlusion sampling policy
  for both, preserving the wider footprint that stabilizes roughness.
- Done when: packing alone does not change occlusion at any render scale, and
  roughness sampling still avoids the upscaling bias.
- Related: std.prism.materials.002, std.prism.postprocess.002

### std.prism.shaders.027 — Match the viewport-edge blend to the refracted mip footprint

- Evidence: `transmissionSample` computes the share supplied by the view in base
  pixels, then reads the clamped transmission source at its roughness-dependent
  LOD. At mip 4 of a 1,024-wide source, a lookup two base pixels inside a vertical
  edge is only one eighth of a mip texel inside. The bilinear footprint has 62.5%
  in-view weight on that axis, while the shader gives the clamped scene 100%.
- Next: compare viewport-edge coverage based on the sampled mip dimensions, including
  fractional LODs, with a larger reference view around a rough pane. Exercise
  compact and wide viewports, a projected exit just outside, and the smooth limit.
- Done when: the environment fills the off-screen share of the refracted footprint
  at every LOD and the existing sharp refraction and foreground rejection still agree.
- Related: std.prism.materials.002, std.prism.materials.003

### std.prism.shaders.028 — Fuse aligned transmission mip reductions

- Evidence: `TransmissionCopyPass.record` dispatches `downsample.comp` and inserts
  a write barrier for every level. At 1,024 by 1,024 that is ten dispatches per full
  transmission source update. Every exactly halved level reduces disjoint 2-by-2
  boxes. Aligned workgroups could hold an intermediate tile through more than one
  such reduction, like the hierarchical depth pass.
- Next: compare reducing successive aligned levels in shared memory while storing
  each sampled mip. Check odd extents, cropped refreshes and half-float rounding
  against the current pass before timing the full copy and refresh on GPU.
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
