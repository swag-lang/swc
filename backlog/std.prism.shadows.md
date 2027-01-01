# Prism shadows and light shapes

Classic and virtual shadow maps, shadow-caster submission, projected light shapes and direct-light penumbrae.

[Prism backlog](std.prism.md)

### std.prism.shadows.001 — Cast shadows from every light

- Tags: #feature #optim #gpu #rendering #3d
- The six woven Sponza materials share their base color texture with
  `KHR_materials_diffuse_transmission` at a factor of 0.5. In the realtime renderer,
  each affected light view keeps the nearest thin surface in a separate color map up
  to 512 texels across. The forward pass samples it once after opaque shadow testing.
  The filter also reads the authored opacity of alpha-blended casters, such as the Bistro
  foliage. Fully transparent fragments leave room for casters behind them. Both maps reuse
  unchanged light views and overlapping sheets still filter light once. The Vulkan light
  test measures half the unoccluded red irradiance through a red sheet with factor 0.5,
  verifies its backlit face, and checks that a second opaque caster blocks all channels.
  It also checks clear, partial and opaque regions of a mirrored blended caster.

- Evidence: the world's punctual lights (`src/lighting/lights.swg`) are clustered by
  `Prism.LightGrid` (16 by 9 base tiles, 24 logarithmic slices, CPU preparation in jobs
  from 2048 local lights) and shaded by `src/lighting/shaders/lights.swg` with the Sample
  Viewer's range window and spot cone; `Prism.ShadowSettings` gives directional lights stable
  cascades (radius from the frustum shape, centers snapped to texels, PCF) and point and spot
  lights atlas views by screen importance within a view budget. Shadow views draw through the
  forward pipelines of `ShadingPass.Shadow`, so masked and deformed casters cast. Measured on
  four cores: 10000 lights cluster in 1.7 ms as jobs, 2.6 ms serial. On llvmpipe at 960 by 540,
  Sponza takes 90 ms a frame without the sun, 190 to 540 ms with a sun and four cascades.
  DirectionalLight's spheres are inside out (clockwise winding, inward normals): culling shows
  their far side, which a front-lit sun rightly shadows.
- Evidence: on Intel Arc at 1280x720, 10,000 point lights over a 100 m square took 1.07 ms
  median for CPU clustering and 49.20 ms for forward shading. The cluster build is a smaller
  cost than shading at this density. [Scale report](../bench/render-benchmark/reports/intel-arc-scale.md)
- Evidence: finer screen tiles for dense, compact lights cut the forward median by 60–65% at
  1,000 lights and the 10,000-light forward p95 from 92–103 to about 54 ms on Intel Arc. The
  two grids produce identical images at two exposures.
  [Paired runs](../bench/render-benchmark/reports/intel-arc-scale.md#adaptive-tiles-for-dense-lighting)
- Evidence: the [Arc specialization tests](../bench/render-benchmark/reports/intel-arc-scale.md#specializing-forward-shaders-for-punctual-point-lights)
  report all 15 Vulkan lighting tests passing after the earlier point-light failure.
  Recheck the low-exposure image before attributing a timing change to equivalent lighting.
- Decision: the light data is an upload-memory storage buffer of 16-byte texels (header,
  lights, shadow views, cluster ranges, light indices) indexed through the push constants, the
  same for the opaque, transparent and a future compute resolve; each frame slot keeps its own
  buffers, one per view drawn in the frame, so an upload never writes what the GPU may still
  read; the atlas is a Depth32Float texture read through a comparison sampler. A light counts
  until its illuminance falls below 1/4096 of display white after exposure. Depth bias is
  pipeline state, read when the shadow pipelines compile and recompiled when the settings
  change; no draw reads it from a uniform.
- Decision: `RenderSettings.gpuLightClusters` (enabled by the realtime presets) leaves the
  cluster table and index list to three compute passes (`src/lighting/shaders/lightclusters.swg`: count, scan,
  list) recorded as the "light clusters" pass of the render graph. The CPU still gathers the
  lights, bins their bounds into slices and computes each light's tile rectangle and the tile
  edges, which divide (2.5 ULP on Vulkan); the GPU repeats only the sphere and plane tests of
  the CPU build with `precise` arithmetic, in the same order. The CPU build stays as fallback
  and reference. Release builds may contract the CPU arithmetic into fused multiply-adds, so a
  light may differ only where it touches a cluster box to within a rounding.
- Evidence: on lavapipe (`tests/cases/integration/lightgrid.swg`), sixteen random sets of 54 to
  2491 lights of every kind (one-sided rects and disks included) at three sizes, and the
  10,000-light city block, list exactly the same lights on the GPU as on the CPU in every
  cluster (0 boundary differences in 3.7 million entries), and a renderer with 200 lights draws
  the same image with the setting on as off over two frame slots. For the city block on 16 by 9
  tiles and four shared, busy cores, two runs gave 2.6 and 6.5 ms for the CPU build, 1.4 and
  4.2 ms for the CPU part of the GPU build, and 10.6 and 14.4 ms for lavapipe's passes from
  submission to completion; a hardware measurement is still missing.
- Decision: a one-sided rect or disk light draws only the cube faces whose quadrant reaches its
  lit side (`ShadowMaps.litFaces`); the kept faces are a mask in word 15 of its GPU record, and
  `lights.swg` and the volumetric fog count the views of the kept faces before the sampled
  one. A rect facing the ground draws five views; its shadow and the ground beside it match the
  six-view result on lavapipe, under the caster and on the open ground.
- Evidence: the sun's cascades blend over the last 7.5% of each window. On lavapipe a roof's
  shadow edge on the ground, seen across two cascade boundaries (`integration/lights.swg`),
  sits 0.25 m off its line in the farthest cascade and 0.07 m in the nearer ones; the blend
  spreads that 0.32 m shift over about ten rows, whose largest row-to-row step is 0.12 m, the
  texel staircase within the farthest cascade. With the blend removed the edge jumps 0.33 m
  between two rows and the test fails.
- Evidence: a configured cascade distance fades classic directional visibility over the last
  15% of the covered depth interval. The surface, fog and water use the same fade. In a
  moving 960 × 540 pergola scene with a 21 m range, the largest red-channel step across
  the cutoff on an evenly colored strip went from 108 to 6 levels. The fade took 24 rows
  with the same atlas views and shadow samples. The Vulkan roof test checks near shadows,
  the fade against the open ground, and full illumination beyond the configured distance.
  On lavapipe at 960 × 540, two runs per variant of 24 frames each at 21 m measured
  median frame times of 71.4 and 74.3 ms, and forward times of 58.4 and 58.7 ms.
  The uncapped control captures match pixel for pixel.
- Evidence: local cube shadows blend across the overlap of their filtered views. In a
  960 by 540 moving view of a roof with 128 texels per face, the largest adjacent red
  step across the join fell from 50 to 5 levels for a point source and from 34 to 3
  for a sphere. The mix covers about one and a half texels on either side. The Vulkan
  roof test checks continuity through the -Y and +X join for both source sizes.
  In four alternating lavapipe runs per source, with 24 timed frames per run, median
  GPU time went from 40.51 to 42.09 ms for a point and from 85.41 to 88.72 ms for a sphere.
- Evidence: on Vulkan the light data is a storage buffer of the bindless table (set 0, binding
  2) reached through the prelude's `PRISM_BUFFER` macros, and the atlas a `D32_SFLOAT` image drawn
  by depth-only passes clipped to its tiles. `tests/cases/integration/lights.swg` checks the depth
  pass and comparison sampler, the point light falloff against KHR_lights_punctual, and a shadowed
  against an unshadowed pixel under a sun, on lavapipe with the validation layer.
- Decision: lights have sizes. `Prism.Light` adds tube, rect and disk kinds and a `radius`
  (sphere point and spot lights, tubes, disks), `length`, `width`, `height`, `twoSided` and the
  sun's `angularDiameter`; `KHR_lights_punctual` still imports size-less lights unchanged.
  Intensity keeps the glTF units where glTF has them (lux for the sun, candela for point and spot
  lights) and extends them coherently: tubes in candela averaged over all directions (power
  4 pi I, as a point light), rect and disk lights in nits (power pi L A per lit side).
  `Light.power`, `setPower` and `luminance` convert. Sized lights are shaded with the Linearly Transformed Cosines of Heitz et al. (2016):
  rect polygons and disk ellipses exactly up to the fit, a sphere as its silhouette disk, a tube
  as a billboard rect facing the point, clipped at the horizon through the equivalent sphere of
  their vector form factor; the sun through a representative point on its cone with an
  energy-conserving widening of the lobe. Python comparisons against brute-force GGX over the
  sphere gave a median error of 4% for the silhouette LTC against 25% for Karis's representative
  point, 8% against 30% for tubes, 1.6% for the sun; the LTC path also gives soft-edged
  highlights and the right one-sided falloff, so the sphere and tube go through it too. The
  fit is this repository's own (`tools/std/prism/fit-ltc.py`, four parameters per entry, which keeps
  grazing views within a few percent where the paper's three-parameter isotropic fit strays by
  20%), committed with its provenance under `src/lighting/tables/`, uploaded as a 64 by 64
  Rgba32Float texture read with `texelFetch` and a manual bilinear blend (half floats underflow
  the smooth entries, and float textures need not filter). Magnitude and Fresnel come from the
  split-sum BRDF table the environment already has.
- Decision: the GPU light record grows to six texels (two for the shape axes and half extents,
  and a two-sided bit in the kind word), the shadow view record to seven (the depth-to-distance
  coefficients); still one storage buffer. The cluster bound of a light is the sphere it reaches
  from its peak intensity plus its extent, and a one-sided rect or disk also drops the clusters
  behind its plane. Spot cone bounds stay for size-less spots only.
- Decision: soft shadows are percentage-closer soft shadows (Fernando 2005) in the existing
  atlas: a 16-tap Vogel disk blocker search, then a 16-tap PCF whose radius follows the
  penumbra the light's size gives (`ShadowSettings.softShadows`, `maxPenumbra`), rotated per
  pixel by interleaved gradient noise. Every local light but a spot gets six cube views, rect,
  disk and tube included; size-less lights keep the fixed `filterRadius` PCF.
- Progress: functional tests check the units and conversions, the shape axes and GPU words, the
  cluster bounds of sized and one-sided lights against the points they reach, the LTC table
  against brute-force GGX over rectangles (within 10% in five configurations from normal to
  grazing), the polygon, ellipse and sphere form factors against brute-force cosine integrals,
  the depth-to-distance round trip and the penumbra sizes. On lavapipe with the validation layer
  (`tests/cases/integration/lights.swg`), a rect and a disk light over the white rough ground
  match the brute-force integral of the Sample Viewer's BRDF over their surface within 1%, a
  one-sided rect facing away leaves it black and a two-sided one lights it alike, a sphere light
  gives exactly the point light at its center, and a 2 m tube its line within 8%. The penumbra
  of a sun of 8 degrees measures 0.19 m from 10% to 90% against 0.20 m by geometry, and that of a
  sphere light of 30 cm through its cube views 0.16 m against 0.21 m (16 taps narrow it); point
  sources stay within a pixel.
- Evidence: benchmark of 2026-12-11 (std.prism.validation.001), the lighting tier with the scenes'
  KHR_lights_punctual lights and Prism's shadows off, as the Sample Viewer draws none: mean FLIP
  0.0068 (covered 0.064), DirectionalLight 0.0031, PlaysetLightTest 0.0035, LightsPunctualLamp
  0.0073, LightVisibility 0.0079, PointLightIntensityTest 0.0120 with its falloff and colors
  matching (its errors are on label text). DiffuseTransmissionPlant's animated firefly lights do
  not move (std.prism.025). Shadows have no reference in this benchmark.
- Next: profile lighting-tier and Sponza with a moving sun. Compare cascades, virtual pages,
  contact shadows and traced visibility for the 0.53° disk. Repeat with a large local
  emitter and compare PCSS against traced penumbrae. Measure hardware cluster construction
  separately from forward and visibility shading using std.prism.validation.029.
- Done when: captures isolate contact loss, bias, swimming and seams on moving cameras.
  The selected paths preserve the reference shadows and meet the declared frame budget
  for the 10,000-point test on the target hardware with measured cluster workload.
- Related: std.prism.materials.001, std.prism.gi.001, std.prism.materials.003,
  std.prism.shadows.002, std.prism.shadows.005, std.prism.shadows.007,
  std.prism.shadows.015, std.prism.shadows.019, std.prism.validation.029

### std.prism.shadows.002 — Shape lights with photometric profiles and projected textures

- Tags: #feature #conformance #gpu #rendering #3d
- Evidence: punctual lights follow the glTF range window and spot cone, and area lights use LTC,
  but architectural and product scenes describe real fixtures by IES or EULUMDAT profiles, and
  games project patterns through light cookies.
- Next: Normalize profile flux against integrated candela. Test asymmetric fixture rotation,
  invalid data and atlas eviction. Compare spot and directional projections on a wall, a fog
  shaft and a reflected receiver at fixed exposure. Record angular and total flux errors.
- Next: import IES and EULUMDAT files into a profile atlas sampled by direction in the light
  shader, the volumetric fog and the traced light; add a projected texture to spot and
  directional lights, sampled with the shadow view's projection.
- Done when: a fixture rendered with a manufacturer's IES profile matches an offline render of
  the same profile within the benchmark thresholds, and a cookie shapes the light on surfaces and
  in the fog alike.
- Related: std.prism.shadows.001, std.prism.032

### std.prism.shadows.003 — Preserve small emitter shadows on the floor of the sculpture hall

- Tags: #bug #gpu #rendering #3d
- Next: reduce variance near the hidden strips with direct mesh lighting on.
  Check receivers outside the opaque pass, including transparent surfaces.
- Evidence: `render-benchmark/reports/hall/report.html` compares four panels at
  constant exposed flux. Combining power-weighted triangle samples with uniform
  probe rays lowered mean RGB error against Cycles from 7.31 to 6.02 at 96 cm,
  8.71 to 6.28 at 24 cm and 19.14 to 6.21 at 6 cm. In the central aisle of the
  6 cm image the green channel changed from 23.91 ± 18.28 to 60.37 ± 3.36
  against 61.14 ± 3.83 in Cycles. The pedestal shadows are still too soft.
  Median probe trace time on the Arc went from 0.93 to 1.75 ms in the two
  captures. Recheck under identical load before attributing the entire change.
- Controls: the three skylight errors held at 7.23, 6.43 and 4.26. The hidden
  cove rose from 14.84 to 15.11, silver arcade from 11.97 to 12.48 and gold
  from 10.40 to 10.62. Ribbons improved from 14.63 to 14.27.
- Sampling: two runs on the 6 cm fixture took 1.50 and 1.48 ms for probe
  tracing. With 16 stratified samples this fell to 1.38 ms but the green
  deviation rose from 3.36 to 3.77. Kept the 32 draws.
- Direct mesh lighting: `render-benchmark/reports/hall-direct/report.html`
  uses the optional ReSTIR pass in both columns. Its direct contribution
  was also present in the probes. Sampling the first bounce at the probe hit
  lowered the hall errors from 12.91 to 3.36 at 6 cm, 13.49 to 3.41 at 24 cm
  and 13.91 to 3.29 at 96 cm. Silver arcade and ribbons improved to 9.38
  and 12.22. The cove rose from 11.34 to 13.46 with isolated bright patches.
  The mode remains opt-in at 17.7–19.8 ms GPU for the hall versus about 7 ms
  with probes alone. Probe-only shadows are still soft.
- ArcadeGold still shows grain on the rough floor during a 1.2 m sideways pan
  over 40 frames in High at 640 × 480 with fixed exposure. On the common lit
  patches away from silhouettes, 0.77% of pixels are more than four luminance
  codes darker at the end of the pan than after 48 frames at the same pose.
  Disabling direct mesh lighting brings that to 0.01% with probe and traced
  reflection lighting active. Reusing only visible final reservoirs barely
  changes the noise with direct mesh lighting on.
- Next: accumulate direct emissive radiance with surface reprojection and check
  the penumbra as a moving receiver emerges from behind a strip.
- Done when: keep the even aisle under 6 cm lights while recovering the sharp
  shadow below each base without losing the softer penumbra at 96 cm. The
  ArcadeGold floor stays stable through the pan with direct mesh lighting active.

### std.prism.shadows.004 — Recover soft light on the foreground pedestals under spot lights

- Tags: #bug #gpu #rendering #3d
- Next: compare indirect light at the front and back faces of the plinths.
  Check the second bounce off the ceiling before adjusting the visibility bias.
- Evidence: `render-benchmark/reports/exhibit/report.html` compares three
  cone and incidence angles at 26 cd. The two meter grids in a compact room
  could place probes on the same lattice. Using a 1.5 m middle pitch while
  the first stays at 1 m recovered the ceiling bounce. Mean RGB error against
  Cycles fell from 18.76 to 12.93 for wide spots, 3.34 to 2.92 for narrow
  spots and 12.57 to 7.41 at grazing incidence. The foreground stays dark.
- Controls: the three inclined skylight reflectors improved by 1.15 to 1.19
  and the closed light well from 0.43 to 0.23. The colonnade rose from 2.94
  to 3.14 and the three workshop lamps from 4.59, 14.04 and 5.04 to 4.65,
  14.48 and 5.35. The middle pitch returns to 1 m after a sustained close-up.
- Done when: preserve the colored ceiling while recovering the front of the
  exhibits and avoid brightening the closed light well.

### std.prism.shadows.005 — Shadow the sun through virtual shadow maps fed by the clusters

- Tags: #feature #optim #gpu #rendering #3d
- Evidence: `shadows.virtual` (`VirtualShadowSettings`, on in High and UltraHigh) shadows up to two
  directional lights through virtual shadow maps (`src/lighting/virtualshadows.swg`): clipmap
  levels of 128 by 128 pages of 112 texels plus an 8-texel border around the camera, a pool of
  128-texel physical pages, and marks written by `virtualmark.comp` from the opaque depth. The GPU
  allocates and draws the marked pages in the same frame (`virtualpages.comp`, state kept across
  frames in one buffer): it frees pages out of their window or of a dropped light, makes
  invalidated pages stale, takes the marks (a drawn page is cached), gives each miss a free page or
  the one asked for the longest ago, coarsest level first, never one the frame asks for, then fills
  page slots, writes each slot's frame record (the page's transform and its inverse) and the page
  tables of the light data. The CPU sends only what it knows (windows, events of a light,
  invalidated rectangles from the world change log, streamed geometry, a depth range overflow, a
  turned light, a bias change or a failed frame) and sizes the slots per level: every page the
  frame's frustum may ask for at that level after an event, otherwise the pages gained as the
  camera moves, those invalidated and those the newest completed frame left waiting. Each level
  with slots is one proxy shadow view covering those pages, keyed by light and level
  (`ShadowView.key`, std.prism.geometry.006), so the existing caster culling and the cluster cut measure it
  at the level's texel. After filling the slots, a culling mode of `virtualpages.comp`
  (`VIRTUAL_CULL`, one workgroup per slot, `src/lighting/virtualslots.swg`) tests each caster of
  the slot's proxy view against the tile of the page the slot received, through its GPU-written
  record: the CPU casters and light-filtering casters as argument templates with their world
  boxes, the instances the GPU shadow culling listed for the view (`instancecull.comp`, phase
  `ShadowViews`) into a pool of per-slot lists, and the counts of the cut's cluster buckets. Each
  slot then draws only what reaches its page through indirect draws (`DrawGate`,
  `recordDraws`, `recordShadowCulledDraws`, and the count buffer of `recordShadowClusterDraws`;
  `gpuclustercut.swg` is unchanged), an empty slot drawing zero instances; the pool grows from the
  measured use, and a slot it cannot hold leaves its page undrawn for a later frame
  (`shortSlots`). A copy pass writes the tiles into the pool. The readback serves only the counters and the waiting pages. `lightCasterVisibility` reads
  the page table before the cascades, in the forward, visibility-resolve and screen-space paths,
  with the existing PCF and soft filtering, and falls back to coarser levels. A light keeps its
  cascades only for transparent surfaces on a device whose fragment shaders cannot write
  (`DeviceFeatures.fragmentStores`). The volumetric fog (`volumetricfog.comp`) and the forward
  transparent shaders include the page code of `lights.glsl` (between its `virtual pages`
  markers, `LightGrid.virtualPagesSource`): the fog marks the pages of its injection cells at the
  level of a cell and two levels coarser, and blended or alpha-capture fragments mark the pages they
  read, so neither needs a cascade. The fog marks before the allocation: a mark mode of the fog
  (`FOG_MARK`, `declareFogColumns` then `declareFogMarks`, after the depth marks) runs the
  injection's cell placement and visibility over every cell and writes the marks of the frame, so
  its pages come with the first frame. The transparent surfaces run after the allocation, so they
  write late marks (record texel +8 names the buffer), which the next frame's allocation takes
  with its own depth marks and clears; a late mark counts only where the level's window at the frame that wrote it
  held the same page, the light kept its pages and the state did not start over, and the frame's
  level regions reach `lateReach` more levels (the fog's tile, `log2(tileSize)`) so the slots can
  cover the fog's coarser cells, only for the levels whose pixels lie nearer than the fog's far end
  (`lateFar`, `maxDistance`). Light-filtering casters tint an `Rgba16Float` filter pool of
  32-texel tiles beside the depth pool (a second pool peels overlapping casters): each slot draws
  its proxy's light-filtering casters into its tile of a staging filter through region-limited
  passes (`CommandList.beginRegionPass`) and a second set of GPU-written records (the peel reads
  the first staging filter), the staging filters start clear each frame, and the copy pass writes
  the tiles of every slot that drew a page into the filter pools, so the tints follow the pages
  the GPU chooses and a page drawn without such casters clears its tint. Record texel +8 holds
  the two filter entries, the clamp sampler and the late marks (`RecordTexels` 9). Counters are in
  `Renderer.virtualShadowStats` (newest completed frame), `View.virtualShadowStats` and
  `prism.view.virtualShadows`. `tests/cases/functional/virtualshadows.pages.swg` runs the page
  shaders on the CPU device (allocation, slot records and their inverses, budget and waiting
  pages, full pool, invalidation, streamed geometry, window scroll, frustum bounds, out-of-bounds
  fallback, late marks, record texel +8); `tests/cases/integration/virtualshadows.swg` shows on
  lavapipe a first frame that draws all 26 marked pages with no cascade and equals the settled
  image, a static frame drawing zero pages through zero slots, a moved box redrawing only the 10
  of 26 pages it touches, a 16-page pool asked for 26 that never evicts a sampled page, and, at
  Reference and High quality (no cascade drawn), images matching the cascades as the earlier CPU
  allocator did (Reference: 766 pixels shadowed, 76 differ, 19 darkened by pages alone; High: 827
  shadowed against 839 by the cascades, 5 differ). The pixel level blends
  into the next coarser one over the last quarter of its range (`VirtualShadowMaps.levelBlend`),
  and `virtualmark.comp` marks the pages of both. A light whose penumbra exceeds the 6-texel
  border samples a level up to 3 coarser (record texel +7 holds the widest penumbra, the wide
  levels, the blend and the sun radius), chosen from a blocker search on the
  coarse level. Streamed meshes whose resident levels, index count or cluster residency
  (`MeshClusterDag.residency`) change list their instances in `VirtualShadowFrame.streamed`,
  which invalidates their pages, and `setMeshShadowLevelError` redraws all pages. Multisampled
  scenes mark from every depth sample, and each `RenderView` keeps its own pages. The integration
  test adds a level seam (1 pixel off by 9 at most blended, 83 by 74 without), a 24-degree sun
  whose paged penumbra follows the soft cascades (73 pixels differ, 122 within the border), a
  4-sample scene, two render views settling to zero drawn pages each, and a streamed waves cluster
  scene whose 216 invalidations redraw pages of 3 levels with clusters cut at levels 6 to 8. With
  no cascade drawn, a tinted slab tints 1398 pixels through the pages where the cascades tint 1386
  (173 differ, against 97 when the pages came a frame late: the temporal resolve no longer starts
  from cascade frames), the fog over shadowed boxes draws all 29 of its pages on the first frame
  (none waiting), draws none on the second and matches the cascade fog (777 shadowed pixels, 6 off
  by more than 16, 31 at most; with the late marks it took 4 frames on 28 pages, 647 shadowed, 0
  off), and a blended slab with no ground
  under it marks 8 pages of its own and takes 314 shadowed pixels where the cascades shadow 329
  (19 differ). `clustershadows.swg` checks that the view of a level keeps its key while the camera
  moves (264 views under 11 keys over 24 frames). With the culling of the slots, the first frame
  of the integration scene records 136 slots for its 26 pages: exactly 26 slots draw, with 54
  caster draws where every slot drawing its view's casters made 292 (2.1 a drawing slot), at
  Reference and High quality alike, with no short slot and the images unchanged;
  `virtualshadows.pages.swg` checks on the CPU device that each slot keeps exactly the casters
  whose boxes reach its page's tile, and none in a slot without a page, and that the fog's far end
  bounds the regions `lateReach` widens.
- Evidence: `planSlots` now serves first the pages a level is known to draw, from the counters of
  the newest completed frame (`VirtualLight.pending`, the pages left waiting, and
  `VirtualLight.asked`, word 1 of the group counters, the pages the level had to draw, used when
  every page is stale), the coarsest level first. The slots left go to the pages it only bounds
  (the gain of the region, the rectangles of moved instances), capped per level by `asked` and at
  least `GuessedSlots` (2); only free pages (`ResetLight`, a cleared state) still take the whole
  region. Before, the animated Bistro exterior recorded 256 slots for 11 to 24 drawn pages and
  left 265 to 420 of 373 to 431 asked pages waiting every frame; it now records 223 slots for 208
  drawn pages and none waiting. A page left out of the guess waits for the readback, two or
  three frames. See std.prism.shadows.006 for what a slot costs.
- Next: An empty slot still costs its draws (std.prism.shadows.006), and the guess is late by the readback
  when the demand of a level jumps: sizing the slots from the GPU's request count needs a
  draw count the GPU writes (`drawIndexedIndirectCount` over slots), since the count of the frame
  is known only after its allocation. The culled-item arrays of each page view are still sized
  like any shadow view's, an entry for every live slot of each bucket's mesh in every view
  (`ShadowCulling.entries`); bound them by what earlier frames kept, with an overflow that
  redraws, as the slots' instance pool does. The transparent surfaces still mark late, a frame
  after the depth.
- Done when: a sun-lit cluster scene shadows through virtual pages with no cascade seam, static
  frames redraw no page, a moving instance invalidates only its pages, and the cascade path stays
  available as the fallback.
- Related: std.prism.geometry.001, std.prism.shadows.001, std.prism.gi.006, std.prism.geometry.006

### std.prism.shadows.006 — Make the cost of the virtual shadow pages follow what moves

- Tags: #optim #gpu #rendering #3d
- Evidence: `amazon-lumberyard-bistro-exterior.glb` (986 MB, 1296 instances, 2.8 M triangles) ran
  at 4.5 frames a second in Swag Scope (1280x800, Arc, High): 256 `virtual shadow page` passes for
  107 to 128 ms of GPU and 48 ms of CPU a frame, with 11 pages drawn and 420 of 431 waiting, so
  its shadows came from coarse levels. With the clip paused the frame takes 70 ms of GPU and
  3.8 ms of CPU and every page is cached. The clip (`Take 001`, 154.75 s, played by the viewer)
  moves 13 mesh nodes, string lights and lanterns, and one camera.
- Evidence: fixed in 510091b04a. `AnimationInstance.write` places every item of its rig and
  `RenderWorld.place` logged each as changed: 1296 changes a frame, past `MaxInvalidations`, so
  `staleAll` every frame. `RenderWorld.placeItem` now leaves an instance already at its transform.
  The readers of the change log (draw table, previous transforms, ray scene, culling) get 13
  slots instead of 1296. The slot planner is described in std.prism.shadows.005.
- Evidence: what remains, measured headless at 960x720 with the clip playing (work-area
  `gibench -streamed true -animate true`): the 13 instances invalidate 211 of the 373 asked pages
  every frame, 208 are drawn, and the page passes take 163 ms, 0.78 ms a page.
  - Without the cluster buckets of the slots (`recordShadowClusterDraws` skipped for page slots),
    the same 223 slots take 14.8 ms, 0.066 ms a slot: 91 % of a page is its cluster buckets.
  - A slot issues one `drawMeshTasksIndirectCount` or `drawIndexedIndirectCount` per bucket of its
    level's view, 746 on average here (`viewDraws` 191040 for 256 slots). An empty slot, whose
    counts the GPU zeroes, still takes 0.38 to 0.45 ms: about 0.5 us a command on this GPU.
  - A slot with a page runs the task stage over every cluster of the level's view, which culls
    them against the page (`clusterVisible` in `forward.task`), then draws those of the page.
  - A moved instance makes stale every page under its world box turned to light space, at every
    level, and a stale page draws all its static casters again. The string lights are long and
    diagonal, so their boxes cover most of the street.
- Evidence: tried and not kept, a level left out until the points of a rigid instance travelled
  half a texel of it (path bound from the eight corners of its local box, 112 bytes an instance):
  211 invalidated pages became 169, since the lights move more than that at the levels asked for.
  The patch is in the work area, `runs/bistro/planner-and-motion-threshold.patch`. It would pay for
  slow or small motion; measure it on such a scene before taking it.
- Evidence: in place since 5f82cedb2c, 2e938f04bf and 294ed6886d. An instance that moves or
  deforms after extraction is flagged moving for good (`RenderWorld.isMoving`). The GPU culling
  of the shadow views leaves it to the CPU. The pages keep the depths of their still casters in a
  static pool, and a page only moving casters invalidated takes a moving slot, which starts from
  them. The moving casters of every slot draw in one pass (`ShadowPagesPass`, `SetRegion`). Coarse
  levels redraw them two to eight frames apart, and a moving instance invalidates the pages along
  its oriented box, cut in pieces. On the animated Bistro exterior (1280x800, High, Arc, Swag
  Scope) the virtual shadow passes fall from 170 ms to 0.7 to 1.2 ms. The frame takes 53 to 65 ms
  of GPU, and a paused frame records no page slot.
- Evidence: the moving pieces gain little on the Bistro: seen from its sun the string lights lie
  close to the light's axes. About 50 to 100 pages still wait a frame. Some other application on
  the integrated GPU (seen: a ChatGPT client, the window manager) slows every pass 10 to 30 times
  for tens of seconds, so measure with a GPU monitor beside the run.
- The authored Bistro camera tour reaches 2.95 displayed frames per second from 38 to 43 s in
  Swag Scope Release on the Arc, at 659×339 internal resolution. The median GPU frame spans
  251 ms, including 194 ms for virtual shadow page draws. One frame after the camera stopped
  used 433 ms for its 64 page passes out of 514 ms on the GPU. Replaying seconds 38 to 43 in the
  same instance with virtual pages, cascades, then virtual pages again gave 3.4, 6.1 and 2.9
  displayed frames per second. The median GPU spans were 217, 137 and 331 ms at 659×339.
  Record the reasons pages become stale with the camera held at the last pose to distinguish
  changes in residency from whole-cache redraws.
- After a seek to 33 s and a 16 s warm-up at 659×339 internal resolution, the 38 to 43 s
  segment had a median of 20 pages waiting in the reference build, 43 with the strict cap and
  camera-only overflow fix, and 3 when allocation also reserved room only for misses with
  drawing slots. Depth passes still took 71 ms GPU in the last run. Use screen importance and
  age within the set of drawable misses to keep nearby coverage and bound long waits.
- The native streamed-wave image test differs from its cascade reference by 1745 pixels both
  with the admission changes and with the original virtual-page code. Isolate that fixture's
  depth or filtering mismatch before relying on it for VSM image parity.
- Shadow caster and shared seed shortages still request a redraw of every cached page in
  `gpuclustercut.swg`. Streamed geometry changes invalidate all levels under the entire instance
  box, even when the changed geometry did not contribute to every affected page. Record the
  affected caster, light and level along with each reason. Check for full resets when internal
  resolution changes the finest level.
- `primed` normally suppresses the directional cascades before the current pages are drawn.
  Measure coverage after a camera cut or reset. Keep a coarse fallback until the virtual levels
  cover the view, then retire it.
- Measure the idle floor with a stable cache. When free pages are scarce, the allocator still
  scans the physical pool twice for each age bucket it needs to supply the admitted misses.
  The transmission path also declares a pass per slot for each active filter layer. Track it
  separately from opaque depth work.
- Next, in order of gain:
  1. Reduce repeated GPU commands within each level. The cut-buffer cluster record lacks per-page
     bounds, so rendering can send the same whole run to many tiles. Establish depth parity and
     a bounded workload for a single bucket across multiple tiles before enabling combined
     indirect draws. Bistro's Arc reported `VK_ERROR_DEVICE_LOST` in experiments with a multi-row
     task dispatch and with a full-atlas depth pass per level. Keep tile-sized depth regions as
     the reference when isolating these failures.
  2. Schedule full redraws within a renderer GPU time budget. Use a cost estimate and feedback
     from prior frames, with age to prevent starvation. Rectangle invalidations and soft
     whole-light redraws already leave the old depths available until replacement. Hard resets
     and depth range changes require coarse fallback coverage.
- Epic documents two Nanite shadow depth passes, one for directional lights and another for
  local lights. The non-Nanite path batches by visible light. The next steps are proposals for
  Prism that aim to amortize page work in the same way.
  [Unreal Engine Virtual Shadow Maps](https://dev.epicgames.com/documentation/unreal-engine/virtual-shadow-maps-in-unreal-engine?application_version=5.9#shadow-depths)
  5. Draw the pages of every level and every light in one pass, not one pass a level. Item 1 still
     costs one command a bucket and a level: 9000 commands at 0.5 us is 4.5 ms, more than the
     goal below. The slot's record already carries the transform of its page, whatever its level.
  6. Merge the shadow buckets of depth-only casters. A bucket now holds one primitive, mirroring
     and run of levels (`gpuclustercut.swg`), so the commands grow with the meshes of the scene.
     A depth pass needs no material: one bucket for opaque rigid clusters, one for alpha-tested
     ones, one for deformed ones. The mesh stage reads the vertices of any primitive through the
     cluster's record, and mirroring flips the winding in the shader or draws with no face
     culling. Commands a frame then no longer depend on the number of meshes or of pages: a few
     a light.
  7. Cull each instance and cluster once per level against the pages to draw, not once per page.
     Item 1 runs the task stage over every cluster of the level for each slot, so the culling
     costs clusters times pages. Build, after the allocation, a hierarchical mask of the pages each
     level draws this frame (a bit a page and an OR pyramid over it). Project each instance box,
     then each cluster box, to its rectangle of pages, test it against the pyramid, and emit only
     the clusters with their rectangle of pages to draw, clipped by the mask. The work then
     follows the area the casters cover, not the pages times the clusters.
  8. Rasterize straight into the physical pool and drop the staging texture and its copy pass
     (`virtualcopy.glsl`). The mesh stage maps each emitted triangle through the page table into
     the physical tile of each page it reaches. Four clip distances keep it inside the tile, as
     item 1 already needs. Small triangles spread over many pages may go through a compute
     rasterizer writing depths with 32-bit atomic minimums, as Nanite does for small triangles;
     measure that before taking it.
  9. Cull casters against the depth already in the page. Keep a min/max pyramid of each physical
     page, built from its static depth after it is drawn. A moving caster entirely behind the
     static depth of every page it reaches casts nothing more there, and is not drawn. Use the
     static depth as the reference.
  10. Plan the pages on the GPU alone. The allocation writes the count of pages to draw and the
      arguments of the draws, and the passes read them with indirect counts. `planSlots`, its
      guess from the counters of the frame before and the two or three frames of latency of the
      readback all go away, as the Next of std.prism.shadows.005 asks. The CPU then only sends the
      windows, the events and the invalidated instances, and no CPU work grows with the pages.
  11. Let a moving instance go back to the static depth once it stays still for some time (about
      a second), which invalidates its pages once: today it stays moving for good.
      Deformed casters (skinned, morphed, displaced by the shader) stay dynamic, with bounds that
      cover their whole animation.
  12. Bound the cost of the marks. The frame at rest spent 9.4 ms marking pages before
      a8a384a93f; they take about 0.2 ms now. Mark from a coarse depth (one mark a tile of pixels when the
      level of all its pixels agrees) and keep it under 0.5 ms at 1280x800 on the Arc.
  13. Report a GPU time for each stage of the virtual shadow maps (marks, allocation, culling,
      raster, merge) in `VirtualShadowStats`. Report the commands the frame recorded, so that the
      gains of items 5 to 12 are measured, not inferred.
- Evidence from the Windows Release viewer on Intel Arc, driver 32.0.101.9261. Follow
  `Bistro - Parcours streaming` from 33 to 49 s after warming up at 33 s. Fix both scales
  to 0.5 and turn dynamic resolution off (659x339 to 1317x678). Sample frame timings every
  200 ms, count each sampled frame once, and sample virtual shadows and memory every 400 ms.
  Compare displayed request deltas over elapsed wall time. Use 38 to 43 s for the turn.
  The initial comparison build is f97e0bbfe3. Keep the 64-slot High limit unchanged.
- The streamed wave test previously declared the loader quiet with geometry still waiting for
  GPU residency. The image differed from cascades at 1745 pixels. Waiting for pending regions,
  keeping outstanding requests across feedback gaps and splitting the error allowance between
  neighboring virtual cuts brought this to 92 pixels (962 shadowed, 1098 in cascades).
  Deferring residency invalidations for up to three updates left 325 differences. Using
  the classic tolerance for the cut cost test left only one level drawing clusters. Both
  experiments were discarded. Keep the classic fallback tolerance separate from the cut cost.
- Cached pages could stop drawing before the requested classic caster level reached the GPU.
  The upload plan then forgot the demand and the waves settled with 660 pixels shadowed and
  587 differences from cascades on Vulkan lavapipe. Keep recent classic caster demand across
  page redraws, including demand from GPU cut feedback, with the same bounded history as
  atlas casters. Memory pressure bypasses the history. The original wave fixture now has
  1022 pixels shadowed and 49 differences, with 1098 pixels shadowed by cascades.
- The page raster still repeats indirect draws. Empty page slots, coarse fallback coverage,
  soft redraws and global resets are distinct costs. Inspect `prism.view.virtualShadows`
  and `prism.view.memory` alongside `prism.view.frameStats`. Subtract stale from waiting
  for pages without usable depth at the requested level. Coarser pages can cover them.
- Result at 5be3323bc0, using the second High traversal with 78 and 76 sampled frames.
  High fell from 10.78 to 8.03 displayed frames/s and the turn from 10.14 to 5.06.
  Median virtual passes on the turn grew from 25.47 to 133.06 ms, including 131.93 ms
  of page depth. Median drawing slots grew from 22 to 55, waiting pages from 4 to 46.
  No global reset or whole-light redraw was sampled in the latter run. At 41 s after
  10 s paused, all 147 requested pages were cached. Further runs on both builds showed
  multi-second stalls, also with cascades. These timings do not establish an isolated
  driver cause. The GPU time goal remains open. Isolate shadow demand from camera-only
  cluster arrivals and measure the number of repeated indirect bucket submissions.
- High with cascades went from 9.62 to 11.65 displayed frames/s, Medium from 25.85 to
  25.59. On that cascade traversal no sampled visible resource lacked drawable data.
  At most two images and four classic primitives wanted more detail. A GPU cluster cut
  may already supply it. The tighter tolerance is now restricted to hard shadows.
- Grouped staging rows reproduced an Arc device loss with 182664 commands in 83 lists.
  The last completed graphics submission held 164222 commands in 147 lists. A hard
  limit of 512 draw items per list survived the same replay. Validation independently
  caught a stale dynamic vertex stride when a pipeline with no vertex inputs ran
  between indexed draws. Clear the encoder's cached bindings at that transition.
  The device fault did not identify an instruction or establish a unique cause.
- Opaque cuts share runs by pipeline and chunk. A compute workgroup projects the
  bounds of a run's clusters or instances once per level and fills compact lists for
  intersecting tiles. Preserve original draw indices for transforms and depth offsets.
  The 16 MiB list budget falls back to conservative bucket tests. The rasterizer
  still processes a cluster in each tile it overlaps. Retain cached depth on eviction
  and invalidate the changed primitives of an instance on refinement. The seeded
  virtual page test checks mesh task output against CPU-selected casters pixel for pixel.
- Swag Scope Release on Arc, same High settings, fixed 659x339 to 1317x678, Bistro
  33 to 49 s. Two traversals gave 16.00 and 16.65 displayed frames/s. On the turn
  at 38 to 43 s they gave 14.90 and 15.95 frames/s, 8.05 and 3.63 ms median virtual
  passes, 14.26 and 11.99 ms p95, 3.5 and 3 pages waiting at the median. On the
  second traversal 147 of 147 pages were cached one second after seeking to 41 s.
  Another run of the same executable fell below one frame/s while Windows reported
  12 percent of maximum CPU frequency. Passes outside shadows also exceeded 100 ms.
  Do not attribute the entire speedup to the renderer or count this as meeting the
  target at 960x720. Overlap, peak invalidation and system slowdowns remain open.
- The authored Bistro streaming camera, after opening had settled and at fixed 1109×576,
  produced 206 fully timed GPU frames before the detailed capture budget ran out at 35.4 s.
  The median sum of GPU passes was 132.5 ms and its p95 was 260.7 ms. Virtual shadow rows
  accounted for 33.7 ms per frame on average, ahead of adaptive final gather at 15.9 ms and
  forward shading at 15.8 ms. The 20–30 s interval reached a 202.5 ms GPU median. A separate
  run replayed the same route and recorded clip time 32–50 s, timing 88 frames. The median
  GPU time was 162.3 ms and the virtual shadow rows averaged 62.2 ms per frame. One frame
  spent 156.0 ms across ten rows. Sample page demand, dirty pages, actual draws and indirect
  buckets along the same route before changing admission or invalidation policy.
- In the measured turn from 32.5 to 42.8 s, after replaying from 28 s at 1109×576, the
  reference median was 388 requested pages, 19 invalidated, 34 first draws, and 26 redraws.
  The frame often recorded all 64 configured full slots while both newly requested and stale
  pages waited. The counters now appear on the exact frame that produced the GPU readback.
  A time-only admission experiment cut the median shadow row time from 29.6 to 13.0 ms,
  at the cost of more pages waiting without usable depth. Broader compact-list admission
  did not survive the Arc traversal. The retained changes coalesce repeated caster counter
  writes, skip compact-list projection for empty groups, and suppress older cluster feedback
  already covered by an invalidation at the current residency stamp. The replay suppressed
  duplicate feedback in 17 records across 15 timed frames. End-to-end GPU times varied across
  replays and did not establish a gain.
- Next: Drive a cold cut, low sun, wind, teleport and streamed LOD replacement. Log page
  age, requests, hits, waiting, stale, unplaced, invalidations, evictions, caster draws and
  short slots per light. Compare to a forced full redraw. Use std.prism.shadows.020 for the
  memory sweep.
- Evidence: in the forest of `bench/render-benchmark/reports/fern.md`, pages at rest never settled because
  what a level asked for did not fit the page pool. `ClusterShadowScale` now fits the error of the
  pages to the measured demand, a caster no longer streams a classic level beside its clusters, an
  overflow repairs only its levels, and refinements give back the GPU time they take.
- Evidence: tried and not kept there, retained clusters that keep the priority of their last demand: no page
  more settled, since the demand itself did not fit.
- Evidence: the values of the seeded casters no longer overflow there. A view takes words only from the first
  group that its error can reach (`ClusterCutPush.firstGroup`): 38.9 M words asked became at most 4 M, for 12 M
  allowed, and every page of the resting camera settles. A level view still seeds every instance of its
  region, up to 16000, for the few pages it draws.
- Done when: the animated Bistro exterior spends under 4 ms a frame on its shadow pages at
  960x720 on the Arc with none waiting, and a scene of 2000 moving instances stays within the
  budget of item 2. A static frame spends under 1 ms on the whole virtual shadow path (marks,
  allocation, culling) and draws no page. The commands recorded for the pages do not grow with the
  number of meshes or of pages. No CPU work and no readback grows with the pages.
- Related: std.prism.geometry.006, std.prism.shadows.005

### std.prism.shadows.007 — Keep and stagger the classic shadow maps

- Tags: #optim #gpu #rendering #3d
- Evidence: static logical views without caster LODs, streamed resources or per-view textures
  reuse their own classic tiles when the projection and caster revisions agree. Changing the
  depth bias invalidates its view. Poses still invalidate a whole atlas (`viewworlds.swg`). Local
  tiles are handed out by importance each frame while retention matches by index, which may
  redraw them as the camera turns. The retained views of a streamed scene all draw together
  every 48 plans, in one frame.
- In the Tern Inlet dive at 800×450 and 4× MSAA on Lavapipe, the 49 submerged frames drew
  17 cascades instead of 196. Frame GPU p95 fell from 483.3 to 447.0 ms in the alternating
  replay. The 96 captured frames matched pixel for pixel.
- Next: measure the Bistro at Medium at rest; invalidate a view by the boxes of the instances that
  moved; keep the tile of a light whose projection and size stay; renew the retained views in turn;
  update the far cascades in turn (the first each frame, the second every other frame, the last two
  every fourth, each read with the matrix it was drawn with); lower the update rate of local light
  shadows with their distance and size on screen.
- Done when: the Bistro at Medium draws no shadow view at rest, and in motion its cascade cost
  falls by half with no visible lag of the near cascade.
- Related: std.prism.shadows.001, std.prism.shadows.006

### std.prism.shadows.010 — Reclaim virtual shadow caster storage after a transient burst

- Tags: #optim #memory #gpu #3d
- Evidence: `readCounters` grows the slot pool to
  `PoolUsed`, rounding up by doubling. `prepareSlotDraws`
  keeps the resulting buffer when later frames need fewer
  words. A burst of casters across many pages can keep the
  large indirect and caster-list allocation after the
  instances leave the same world.
- Next: measure native allocation after a large caster burst
  subsides at fixed atlas settings. Shrink after sustained
  low use with enough headroom for an ordinary redraw and
  keep the live buffer if its replacement cannot be allocated.
- Done when: native memory drops after stable low use,
  page draws stay correct and ordinary load changes do not
  cause repeated reallocations.

### std.prism.shadows.011 — Isolate a one-frame lighting discontinuity during a camera turn

- Tags: #bug #investigate #gpu #rendering #3d
- Evidence: at 584/30 s in the Bistro streaming clip on Vulkan High, a bright strip can
  cross the left edge of the shaded wall and pavement. The two replays have identical
  packed normals and roughness across that frame, including the strip.
- Next: compare direct light visibility, shadow page coverage and caster readiness
  at the affected pixels over the turn, starting with the leftmost 48 columns at
  1347 by 699. Check the first differing pass before changing any filter.
- Done when: repeated turns preserve the shadow across the edge without waiting
  for streaming or blurring the boundary.

### std.prism.shadows.014 — Keep authored shadow choices on individual lights

- Tags: #feature #api #gpu #rendering #3d #import
- Evidence: Treatment Station light templates serialize `CastShadows` independently from
  visibility. Prism exposes the global `ShadowSettings.enabled` switch, while a scene `Light`
  carries no equivalent flag for an importer to preserve.
- Next: propagate a per-light shadow setting through scene extraction, light-grid and shadow
  view selection. Check classic maps, virtual maps and traced visibility, including light
  scattering in fog. Keep an unshadowed light's direct contribution in every path.
- Done when: two active lights in one scene retain their own shadow choices before and after
  changing the renderer's shadow mode, and a light with shadows disabled submits no map work.
- Related: std.prism.shadows.001, std.prism.032

### std.prism.shadows.015 — Keep compact lights finely clustered beside visible broad lights

- Tags: #optim #gpu #rendering #3d
- Evidence: LightGrid bounds the extra broad entries before choosing fine tiles. In the 720p
  fixture, a range-8 point crossing 10,000 range-1 points at depth 50 keeps the receiver p95
  at 35 candidates versus 160 on coarse tiles. Index bytes rise from 68,088 to 189,904 at the
  center. The sampled incident light and the CPU and Vulkan fine lists agree.
- Next: Compare separate broad lists and choices based on measured list lengths. Sweep broad
  source count, cutoff-bound sources and receiver coverage on physical GPUs.
- Done when: Report p95 candidates, index bytes and frame time for mixed reaches while
  preserving incident light and CPU/GPU membership.
- Related: std.prism.shadows.016, std.prism.validation.029

### std.prism.shadows.016 — Measure the crossover for splitting visible point and complex lights

- Tags: #optim #gpu #rendering #3d
- Next: Compare splitting visible simple and complex lists with a single general loop. Sweep the
  share of shaded pixels reached by a spot, sized point or rectangle alongside 10,000 simple
  points. Separate pipeline compilation from warm draws.
- Evidence: The [point
  specialization](../bench/render-benchmark/reports/intel-arc-scale.md#specializing-forward-shaders-for-punctual-point-lights)
  reached 2.43–2.47 ms forward on Arc at 720p without sun or shadow maps. Only a spot whose
  bound reaches the view now disqualifies it.
- Done when: Report the crossover including draw preparation, shader variants, divergence and
  uploads. Compare low-exposure HDR and shadow coverage with the general loop.
- Related: std.prism.shadows.015, std.prism.validation.029

### std.prism.shadows.017 — Reduce the work of tightly bounded light cutoffs

- Tags: #investigate #gpu #rendering #3d
- Evidence: The [cutoff sweep](../bench/render-benchmark/README.md#punctual-light-cutoff) shows
  that an equal share of the exposed error budget removes the 2.367 lux coincident step and
  the 1.352 lux spread step for 10,000 unbounded lamps. It keeps all 10,000 in the receiving
  cluster. Depth slices covered by all their visible lights without an authored range share
  one exact list, including in views with shorter-ranged lights in other slices.
- Next: Compare candidate work with a spatial residual bound and with sampling omitted sources,
  against exhaustive traced illumination. Include mixed views where a shared list cannot serve
  all receivers.
- Done when: Reduce candidate work within the aggregate exposed budget, preserving authored
  ranges. Report error, noise, storage and frame time on the two layouts and a moving mixed view.
- Related: std.prism.shadows.015, std.prism.gi.157, std.prism.validation.029

### std.prism.shadows.018 — Reduce the cost of bounded lists for overlapping lights

- Tags: #optim #memory #gpu #rendering #3d
- Evidence: The GPU reservation still counts whole rectangle areas. At 10,000 full-grid
  rectangles this is 131.84 MiB of indices alone. Under pressure, tiles share candidate lists,
  which raises shader work and can include unbounded lights below the ordinary cutoff in that tile.
  The [mixed-depth fixture](../std/modules/prism/tests/cases/integration/lightgrid.swg) reserves and
  writes 167,002 indices with shared slices, compared with at least 3,456,000 repeated wide-light
  indices with separate tile lists. The Vulkan and CPU lists agree for each tile.
- Next: Track reserved and written indices, input words, peak CPU allocation and retained GPU
  bytes per view. Compare the shared-list path with a compact count and scan on crowded and
  sparse depth slices and two simultaneous views.
- Done when: Report quota, synchronization costs and p95 in each path across a transient burst
  and recovery. Preserve contributions from authored ranges and measure any discontinuity for
  unbounded lights as the limit is reached.
- Related: std.prism.shadows.015, std.prism.validation.029

### std.prism.shadows.019 — Stabilize local shadow coverage by visible light energy

- Tags: #feature #optim #gpu #rendering #3d
- Evidence: Local admission weights peak intensity by the screen-clipped projection of the
  light's influence bound. Tile resolution still follows the unclipped bound. A scarce cube
  stays with the on-screen light when the stronger light's influence only grazes the viewport,
  in both perspective and shifted orthographic views. The brighter light wins when equally
  visible and rejected lights retain direct lighting.
- Evidence: In a nine-frame Vulkan pan across a gallery at 960 × 540, with six views and
  256-texel tiles on both builds, the mean pixel count exceeding the fully shadowed reference
  by at least 24 display codes fell from 29,893 to 10,600. Mean absolute RGB error fell from
  3.45 to 1.33 display codes. High budgets 48 local views and UltraHigh 96, enough for at most
  8 and 16 complete point cubes before atlas constraints.
- Evidence: In alternating lavapipe runs, the six-view gallery GPU median rose from 47.1 to
  55.2 ms as the larger on-screen shadow reached more receivers. With all 18 views active
  on both builds it stayed at 81.1 to 81.3 ms. CPU shadow planning with 603 authored lights
  went from 49 to 53 µs at the median and 90 to 92 µs at p95 (96 timed frames per variant).
- Next: Compare the viewport estimate with measured receiver energy in a wall lit by 1,000
  competing points and spots. Evaluate sparse cached cube faces and time to refresh moving lights.
  Use the per-view 12.5% admission margin as the control for churn at the cutoff. It gives the
  previous winner a slight advantage but keeps the fixed atlas and view budgets.
- Done when: Plot unoccluded light leaking through the wall against exhaustive visibility,
  admission churn, memory and p95. Check spot versus cube cost, one-sided panel masks, atlas
  saturation and a dominant lamp crossing the admission boundary. Preserve direct illumination
  for intentionally unshadowed lights and respect individual shadow choices (std.prism.shadows.014).
- Related: std.prism.shadows.007, std.prism.shadows.014, std.prism.validation.029

### std.prism.shadows.020 — Fit virtual sun shadow pools to memory and refresh budgets

- Tags: #optim #memory #gpu #rendering #3d
- Next: Account for depth, optional static depth, staging, filters, tables, atlas and caster
  buffers in virtualshadows.swg. Compare pool resizing and page admission under fixed byte caps.
  Measure cold coverage and oldest stale depth separately on cuts and stationary frames.
- Evidence: 4096² and 8192² D32 pools use 64 and 256 MiB each. Layering can double this. Filling
  all 4,096 UltraHigh pages at 256 pages per frame takes at least 16 frames, or 64 for full
  redraws capped at 64. A refused primary pool allocation leaves its resident size in use, or
  uses cascades while a cold view waits. The requested size still needs a byte budget that
  accounts for layering, staging, filters and multiple views.
- Done when: Publish peak resident bytes and frames to recover for High and UltraHigh with
  static layering on and off. Under pressure retain a valid shadow fallback, avoid resize
  oscillation and meet the moving-scene checks of std.prism.shadows.006.
- Related: std.prism.shadows.005, std.prism.shadows.006, std.prism.shadows.010

### std.prism.shadows.021 — Measure colored visibility beyond two thin casters

- Tags: #feature #conformance #gpu #rendering #3d
- Evidence: The classic and virtual maps retain two layers. The
  [layered shadow fixture](../std/modules/prism/tests/cases/integration/shadows.transmission.swg)
  measures red shares of 0.4986, 0.2482 and 0.2482 with one, two and three half-transmitting
  sheets in both modes on lavapipe. The third sheet would reduce the share to 0.125.
- Next: Compare the two-layer limit with probe rays and an exhaustive visibility reference.
  Exercise mirrored foliage and three or more layers at different depths and opacities.
- Done when: Report the error, bytes and cost of retaining or approximating the additional
  layers while preserving the opaque blocker and reversed-order results.
- Related: std.prism.gi.137, std.prism.shadows.001

### std.prism.shadows.022 — Match anisotropic and textured area highlights to integrated light

- Tags: #feature #conformance #gpu #rendering #3d
- Evidence: The area-light LTC now stretches the emitter directions along the brushed axes
  around the mirror ray. It uses the same cosine form-factor integral and directional albedo
  estimate. The stretch fades at grazing views where projection onto the tangent plane becomes
  singular. Numerical integration of brushed GGX over a rectangle checks straight and oblique views.
- Evidence: Two brushed metal swatches at 0° and 90° under rectangular lights at 900 × 506
  reproduced the corresponding horizontal and vertical highlights. Mean RGB error fell from
  20.98 to 1.47 display codes against 12 × 12 numerical samples per light per pixel, at the
  same material and exposure.
- Evidence: In a paired lavapipe sweep at 900 × 506 (96 warmed frames per build), median
  forward time was 24.76 to 24.80 ms and GPU frame median was 31.20 to 30.55 ms. In an
  earlier alternating run with the same fit, frame median rose from 27.12 to 31.66 ms.
  Output without anisotropy matched pixel for pixel in the swatch control.
- Next: Compare the stretched fit with dense integration over rotated rectangles, disks,
  sphere silhouettes and tubes. Sweep grazing views, emitter aspect, material anisotropy and
  distance. Evaluate prefiltered image emission on rectangular screens at fixed total flux.
- Evidence: The raster tube uses a facing rectangle and the sphere a silhouette disk. Error near
  contact cannot be inferred from nominal candela alone. The rectangular form factor clips its contour at
  the horizon and agrees with dense cosine integration across that boundary in the functional test.
- Done when: Report integrated energy, peak location, penumbra width and p95 error by shape and
  roughness. Rotation follows the tangent and emitter axes. Uniform textures reproduce constant
  emitters and the far field preserves total power.
- Related: std.prism.shadows.002, std.prism.gi.038, std.prism.validation.030

### std.prism.shadows.023 — Reconcile CPU and GPU caster cuts on Windows Vulkan

- Tags: #investigate #test #gpu #rendering #3d
- Next: Compare the selected groups, camera depth, caster offsets and cascade coverage
  for the two renderers in the first `clustershadows.swg` test. Isolate the first
  divergent pass before changing either cut.
- Evidence: The 96 by 96 waves fixture fails pixel equality at line 151 on Windows
  Release, including with Prism restored to `e11316484d`. Both paths report draws.
- Done when: The settled CPU and GPU images agree on the same device, and disabling
  caster offsets still changes the image.

### std.prism.shadows.024 — Keep pages that wait from lighting rectangles

- Tags: #bug #gpu #rendering #3d
- Evidence: in the forest of `bench/render-benchmark/reports/fern.md`, at rest with dynamic resolution off
  (about 640 pages asked, 1 to 4 drawn by frame), lit rectangles with the shape of pages cross trunks and leaves
  while hundreds of pages wait. Two causes are fixed: a wide penumbra whose search page was not drawn fell back to
  the narrow filter, and a shortage of seeds made every page stale. The blocks far too lit fell from 5.6-7.9 % to
  2.6-2.7 % of the image; the report has the measurement.
- What remains: hard edges between a page drawn again and stale neighbors, which still hold the casters of
  their own time. In a colored build, the brightest block of a trunk came from pages up to date.
- Tried and not kept: serving the oldest stale depths first, in a level and between levels (7.6 % then 2.5 % of
  blocks in two runs, no steady gain); a page cost by level for the pacing (frames of 690 to 1458 ms, since a page
  drawn before its casters costs almost nothing).
- Next: find why a page up to date can be more lit than the settled image: read which cut of its casters
  it drew. Also check `pacePages`: it pairs the time of `frameProfiler.frameStats()` with counters that can come from
  another frame.
- Done when: a view whose pages still wait shows softer shadows, never a lit rectangle.
- Related: std.prism.shadows.005, std.prism.shadows.006

### std.prism.shadows.025 — Refresh virtual shadows when HLOD casters change

- Tags: #bug #validate #gpu #rendering #3d #streaming
- Evidence: On Windows Vulkan, `hlod.shadows.swg:8` passes its non-virtual path but the
  virtual path shows the previous caster set on the first frame after the HLOD transition.
  RTX 4050 and Iris Xe both left the opening dark at step 1; RTX also left it lit at
  step 4, and the next retained frame differed. The failure occurs at `334ba8e0a2`,
  which introduced the test, and at `7282126b49`. At `e8aeac52f8`, Iris Xe and llvmpipe
  pass, while RTX 4050 still fails. At each caster switch on RTX, all 12 requested pages
  were invalidated, 8 were drawn, and 4 retained stale depths until the next frame;
  `shortSlots` and `deferred` were zero. The page quota, not invalidation, left the
  opening on an old depth.
- Next: Find how to keep the changed caster's visible shadow correct within the adaptive
  page budget; measure the effect on frame time and large scenes before changing pacing.
- Done when: Both adapters show the new caster set on the transition frame and the next
  retained frame matches it, without refreshing unrelated pages.

### std.prism.shadows.026 — Trace the shadows of sized local lights toward their whole surface

- Tags: #feature #gpu #rendering #3d
- Evidence: Unreal 5.9 lights DerelictCorridor with MegaLights, which traces a few rays per pixel toward points of
  each rectangle. Prism filters one depth map drawn from the center of the light. A caster near a wide window
  (3.5 m by 1.3 m) then hides all of it or none of it, and the filter extends the plane of a narrow bevel far past
  its edge: the camera `GreenHallway_Shot_02` shows white dots above the doors and, on some frames, a white line on
  the edge of a wall, which Unreal does not have.
- Next: choose a few lights per pixel from what they bring, trace one ray toward a random point of each, and reuse
  the result between frames and neighbors, with the shadow maps as the fallback without ray tracing. Honor the
  components that the project keeps out of the traced scene, as the import already does for the maps.
- Done when: the dots and the line are gone on `GreenHallway_Shot_02`, the shadows widen with the distance to their
  caster, and a moving camera pays no more than the local shadow maps it replaces.
