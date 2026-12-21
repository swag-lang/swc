# Prism virtualized geometry

GPU-driven geometry, cluster and instance culling, visibility rasterization, hierarchical LOD and distant proxies.

[Prism backlog](std.prism.md)

### std.prism.geometry.001 — Render large scenes from the GPU

- Evidence: CPU-issued draws and whole-mesh culling stop scaling at millions of triangles or
  many thousands of objects, which a 3D viewer meets with scans and CAD exports.
- Evidence: on Intel Arc at 1280x720, 50–51 million visible triangles took 38–52 ms at the
  median with 100 and 1,024 terrain tiles. Culling, draw preparation and command recording cost
  more CPU time with 1,024 tiles. [Scale report](../bench/render-benchmark/reports/intel-arc-scale.md)
- Evidence: a single-pass opaque terrain prototype took 25.9–26.7 ms at the median for 50 million
  triangles, against 47.6–47.7 ms with the prepass. Fixed and moving camera captures matched byte
  for byte under Vulkan validation.
  [Terrain experiments](../bench/render-benchmark/reports/intel-arc-scale.md#terrain-geometry-experiments)
- Evidence: two overlapping opaque layers drawn far to near made single pass slower on Arc.
  A rule for skipping the prepass needs to identify views with little shaded overdraw.
  [Overdraw crossover](../bench/render-benchmark/reports/intel-arc-scale.md#opaque-overdraw-crossover)
- Outcome: opaque draw keys sort by pipeline, then primitive. `recordDraws` draws a run of keys
  that differ only by their instance (same primitive, level, crossfade and caster offset) as one
  instanced draw; the vertex stage reads each instance from a per-view, per-frame-slot upload
  table of the sorted lists (`DrawSlotTable`) and hands it to the fragment stage. On lavapipe
  (4 shared cores), 16,000 nodes of 64 four-primitive meshes at 64x36 went from 630 to 218–252 ms
  a frame, submission from 48–57 to 0.5 ms and recording from 8–9 to 0.8 ms; images are
  bit-identical. The depth prepass, shading and shadow passes merge; transparent, picking and
  transmission-depth draws stay single.
- Outcome: the G-buffer pass reads each instance's previous transform from a per-view storage
  table indexed by slot like the draw table (`PreviousTransformTable`), so its draws merge as the
  depth prepass and shading draws do. The table rewrites only the slots the world log reports
  changed this frame or the frame before, and every slot when the log or the temporal history
  breaks. A functional test draws four instances of one primitive as one G-buffer draw and checks
  the table before and after a move; the lavapipe test below covers the screen-space path. No
  timing was taken for this change alone.
- Outcome: a dense static primitive cooks a cluster hierarchy (`MeshPageCook`, section
  `MeshClusters`). Level zero is runs of 192 triangles in Morton order; each pass groups up to
  8 adjacent frontier clusters by shared edges, simplifies each group to about half with only
  the positions other groups share locked, and cuts the result into new clusters. Group errors
  never decrease and group spheres enclose those of the groups below. Each group's children
  form one page, the root page first. The CPU cut measures each group at the point of the box
  of its own children nearest the view, refines every group a finer refined group belongs to,
  and keeps only groups whose page is resident and whose parents are refined, so a missing
  page shows its resident ancestors. On the 144-cell waves (41,472 triangles) the
  hierarchy has 434 clusters, 56 groups and depth 6. Its root holds 646 triangles. Locking the
  shared positions of each of the 216 original clusters gives independent chains a floor of
  12,710 triangles. The waves cook in 0.57 s and 320,000 triangles in 35.5 s (3,375 clusters).
  Measured on the enclosing spheres, a camera 0.12 units from the 41,472-triangle mesh (64x64,
  1 pixel) drew 1,728 triangles but read 1.78 MB of 3.80 MB of pages; measured on the children's
  boxes it draws 1,344 triangles in 7 clusters and reads 0.83 MB, against 1.51 MB for the classic
  finest level. Eleven pages of about 72 KB are read for 7 drawn clusters: every refined
  ancestor's page is read whole although most of its children are refined further or out of
  view. Cut tests cover watertightness, mixed levels and missing pages. A full-detail cut
  matches the whole mesh on lavapipe.
- Outcome: shadow views cut the hierarchy in their own texels (clip w as distance) with
  `setMeshShadowLevelError`, falling back to the classic level when the cut holds more than two
  thirds of its triangles or the root page is missing; the pages they refine join the camera's
  demand on the next plan. Under a sun at 60 degrees, the four cascades of the close view cast
  15,840 to 17,184 triangles over four runs (3,636 to 7,477 of them from clusters, depending on
  which pages streaming had made resident) against 49,248 with classic levels only.
- Outcome: the children of a page share one vertex, extra and index buffer, each a range of
  indices, and `recordDraws` draws the clusters of one instance that follow each other in a page
  as one range. A grazing 256x256 view of the waves (37 cluster draws, 7,018 triangles) records
  16 draw calls and 9 index binds instead of 37 and 37; on lavapipe the median CPU time of the
  frame jobs went from 0.62-0.64 ms to 0.37-0.39 ms (two runs each).
- Cooking time: the integer hash folded packed endpoints with XOR, so consecutive vertex
  pairs starting at even indices all collided. Hashing the endpoints as a struct and reserving
  the edge table reduced the 320,000-triangle hierarchy build from 29.03 s to 1.77 s
  (median of three runs after the change, Linux Release, four CPU cores). The descriptor and
  parts kept the same combined hash across all 3,375 clusters. The final simplification pass
  alone then took 1.4 s on ten clusters. Marking common neighbours by vertex instead of
  searching each ring brought the whole hierarchy to 0.37 s with the same hash. The stress test
  `renderer.meshcook.swg` times the hierarchy and the classic levels separately. Stable
  byte passes and reuse of triangle adjacency reduced them further to 308 ms and 387 ms
  respectively. See [CPU cooking measurements](../bench/render-benchmark/reports/cooking.md).
- Outcome: with `RenderSettings.gpuCulling` while meshes stream, the camera's cluster cut runs on
  the GPU (`gpuclustercut.swg`, `shaders/clustercut.comp`). `ClusterCutTables` holds every
  hierarchy as flat group, parent and cluster records, and per mesh one residency word per group
  (resident and every ancestor resident) and a placement (first index, pool chunk) per cluster;
  a page arriving or leaving rewrites only its mesh's words. One workgroup per (instance, view)
  computes each group's own value, raises parents level by level with `atomicMax`, forces the
  root, and appends the drawn clusters. Pages go to `ClusterPagePool`, shared chunk buffers of
  128 Ki vertices and 512 Ki indices per vertex layout with first-fit runs, so each drawn cluster
  becomes one record of an indexed indirect draw with a count (`DrawIndexedIndirectCount`,
  `DeviceFeatures.indirectCount`, which also needs `drawIndirectFirstInstance`) per primitive,
  mirroring and chunk, drawn by the depth prepass, the G-buffer pass and the forward pass. The
  "fewer than two thirds of the classic level's indices" rule uses wanted indices the GPU counts
  and the CPU reads back when the frame slot completes, so it lags by the frames in flight; an
  instance not yet measured draws clusters, and one keeping its classic level is still measured.
  Deformed instances, page demand (`measureMeshDemand`), shadow casters and picking keep the
  CPU cut; the visibility buffer takes the GPU cut since the outcome of std.prism.materials.003 that names
  cluster draws in the buffer. On lavapipe, `clustercut.swg` compares 168 views of the
  waves under 5 residency patterns with the CPU: in devmode all 47,040 group values are
  bit-equal; in release 360 differ by at most about 1e-6 relative, because the release preset
  contracts the CPU's multiply-adds, and all 30,402 drawn clusters and the 136 mixed cuts are
  equal. `clusterdraws.swg` draws the waves close at full detail and at 1.5 units with a
  one-pixel error after streaming settles: images are byte-identical to the CPU cluster path
  (21 cluster draws on the CPU side) and no cluster is drawn by the CPU. Cost was not measured.
- Outcome: clusters stream one by one. Each cluster is its own pack resource
  (`clusters.<n>`, its own chunks; hierarchy layout 2, recipe "regions" 4), checked on read
  against its record. The resident cut keeps a group refined while its parents are refined and
  each of its children in the frustum is resident or replaced by its refined source group, the
  greatest such set (`MeshClusterDag.keepResident`, also a fixpoint loop in the GPU cut); 48
  random partial residencies of the waves stay watertight, on the CPU and, over 6 patterns, on
  lavapipe. Demand is the children of the root, the clusters the wanted and resident cuts draw,
  and the children in view of each frontier group, so detail refines step by step. The plan
  keeps clusters by priority until one does not fit; clusters no view needs stay resident for
  `MeshStreaming.retention` plans (120) as the least needed. Resident clusters are placed in the
  shared `ClusterPagePool` (first fit with merged free runs, a chunk freed when empty), uploaded
  in hierarchy order so siblings stay adjacent; fragmentation only splits merged draws. The GPU
  cut reads a placement and a residency bit per cluster. Shadow views add their clusters to the next plan.
- Outcome: the close 64x64 view of the waves reads 104,408 bytes in 11 clusters (the 7 it draws
  and the 4 children of the root) in 1 draw and 1 index bind, against 829,304 bytes, 89
  clusters, 4 draws and 3 binds with whole pages. Cold at 256x256: close 109,464 bytes against
  1,180,632, middle 299,624 against 932,132, grazing 350,376 against 1,559,204 (1 draw against
  12). Over 60 frames of motion (30 slides, 30 orbit steps) the cluster path read more than
  pages in three of four views: close 64x64 262,260 against 102,828 (26 loads, at most 7 a
  frame), close 256x256 372,048 against 560,872, middle 597,256 against 349,492, grazing 939,664
  against 383,480 (86 loads, at most 18 a frame); cold plus motion stays below pages in all four.
  Without retention, grazing motion read 1,947,984 bytes. On the 56-group, 434-cluster
  hierarchy the wanted cut takes 7-10 us and the resident cut with its demand 4.5-8.4 us per
  instance view (shared 4-core machine). The close shadow cascades cast 17,184 triangles,
  4,224 of them from clusters; the two far cascades keep classic levels.
- Outcome: the clusters a GPU-cut draw needs to stream come from the GPU. For each resident view
  that draws, the cut pass lists the clusters `MeshClusterDag.demand` lists (the children of the
  root, then in view the clusters the wanted and resident cuts draw and the children of each
  frontier group) and raises each to the value of its group with `atomicMax`, one word per
  cluster of every mesh after the wanted indices. That area is copied with them to the readback
  buffer of the frame slot; when the slot comes back, the CPU adds the clusters it finds to the
  next plan (`MeshStreaming.cutClusters`, as shadow views add theirs), times the primitive's
  priority, and `measureMeshDemand` skips the draws the last cut asked for. Draws the cut only
  measures (classic level kept), deformed instances and shadow casters are still measured on the
  CPU. On lavapipe, `clustercut.swg` compares the merged demand of the 84 resident views with the
  CPU's over 6 residency patterns: 2,560 needed clusters, equal in set, and in value up to the
  release preset's fused multiply-adds. `clusterdraws.swg` streams both views from the GPU's
  demand alone and still draws images byte-identical to the CPU cluster path; 29 clusters were
  resident at the end against 37 with the CPU's demand. Cost was not measured.
- Outcome: `MeshClusterDag.demand`, and the GPU demand in `clustercut.comp` with it, lists every
  child of each group the wanted cut refines, in view or not, and the children of every group
  the wanted cut refines and the resident one does not, at all depths at once. On the Vitrine
  path (lavapipe, `vitrinemeasure.swg`) the drawn error exceeds 1.05 px in 15 of 48 frames,
  worst 9.0 px, against 32 frames and 197 px at 8ea6f5cc; the path reads 80.3 MB against
  74.3 MB (orbit 14.9 against 13.4 MB) and holds at most 74.4 MB of geometry against 61.6 MB.
  A cold close view of the waves reads the pages of its refined groups, 829,304 bytes, against
  104,408. `renderer.meshpages.swg` requires the resident cut of each new view of a sliding
  camera to keep every group both views refine before the plan reads anything.
- Outcome: a static opaque primitive of at least one group of clusters (`MeshPageCook.MinTriangles`,
  8 x 192 = 1,536 triangles, down from 32,768) cooks a hierarchy, and its pack holds the
  hierarchy alone (recipe "regions" 5). Its levels of detail are fixed cuts of it
  (`ClusterLevel`): the cut at a threshold refines every group whose error is above it, so it is
  closed toward the root and watertight. Level zero is the original clusters, then cuts each
  holding at most half the triangles of the previous one, down to the children of the root, at
  most 8 levels. A level is read as the clusters it draws, sharing their loads with the views'
  cuts, and merged on a loader worker; a cold cook merges them in memory and skips the classic
  simplification. The camera before its clusters arrive, the "two thirds" fallback, shadow
  casters, the traced proxy, picking and the CPU device all read these cuts. On a
  5,120-triangle sphere the cuts hold 15,360 to 480 indices with errors 0.011 to 0.24 against
  0.006 to 0.26 for 8 classic levels down to 120 indices: group errors accumulate, so a cut
  reports about twice the classic error at the same size. The close shadow cascades of the waves
  now cast 25,438 triangles, 13,440 from clusters.
- Outcome: cluster pages are packed (std.prism.099, `ClusterPage`, `shaders/clusterpage.glsl`,
  layout version 4, recipe "regions" 6). Positions lie on a power-of-two grid per primitive, at
  most the box radius times 2^-15 and half the finest group error, never below the radius times
  2^-20; a page stores each axis as an offset from its cluster's minimum in the bits its range
  needs, so a position two clusters hold decodes to the same float and cuts stay watertight.
  Normals and tangents are octahedral, 12 bits a coordinate (at most 0.05 degrees off), with one
  handedness bit; the first coordinate set lies on a 2^-16 grid relative to the cluster's range;
  indices are bytes, 16 bits above 256 vertices; further coordinate sets and colors stay floats.
  The pool keeps the page bytes as the pack holds them, in storage chunks of 2 Mi words: an
  indexed draw binds one index buffer counting 576 corners from zero and takes the corner address
  (word of the page shifted by 10 bits) as its vertex offset, and the vertex, mesh, software
  raster, hardware tail and resolve stages decode the page. `ClusterLevel.merge` decodes on the
  CPU and welds the vertices clusters share, so merged levels no longer repeat border vertices.
  Bytes per triangle against float vertices and 32-bit indices: waves 8.8 against 46.2, turned
  piece 13.3 against 51.2, turned piece with tangents, a second coordinate set and colors 42.8
  against 85.9 (`renderer.clusterpages.swg`). A cold close view of the waves reads 160,736 bytes
  against 829,304. `integration/clusterpages.swg` decodes the same pages on the CPU device and
  Vulkan. Sharing vertices between the clusters of a page does not arise while each cluster is
  its own resource.
- Next: weigh retention against the budget instead of a fixed plan count, and keep the children
  out of view of a refined group only within reach of the camera's motion. Measure
  chunk compression on resources of one cluster, compact pool chunks when merged draws split,
  and time the fixpoint loop of the GPU cut on large scenes. Try a tighter grouping, such as a
  graph partition that keeps the products of one group together. Groups of 4 clusters were tried: the 41,472-triangle waves
  then gave a cut with an edge shared by three triangles, with the old cut as with the new one,
  before the edge-hash fix of the cook; retest, and find the group that produces it if it stays.
  Merge cluster draws of a page across instances and pages (one arena per primitive and
  multi-draw indirect) once the forward cluster path meets the GPU-culled draw list.
  Measure cut error and page residency under camera motion on the close chessboard view of
  Vitrine, and the GPU cut's cost against the CPU's on a large scene and on Intel Arc. The GPU's
  demand reaches the plan a few frames late, counts draws the streaming occlusion would have
  dropped, and reads back one word per cluster of every mesh each frame; read back only the
  meshes a view cut, and move the classic-level measure of the draws the cut only measures. Cut
  shadow casters and deformed instances on the GPU, test clusters against the depth pyramid, and
  bound bucket capacity, which today reserves every cluster of every view for each chunk. Count
  GPU cluster draws in the frame statistics, which see only the CPU's. Measure the visibility-buffer resolve, mesh shaders where available, and compute
  rasterization for subpixel triangles against the current forward passes (std.prism.materials.003).
- Outcome: with `RenderSettings.gpuCulling` (off by default) the draw table keeps a GPU copy of
  each slot's world box, mesh and mirroring, written from the world change log, with the local
  box of each primitive. An "instance culling" compute pass tests every slot against the view
  frustum as `RenderWorld.cull` does, box by box for a crossing instance of several primitives,
  and appends visible slots to one list per bucket (mesh primitive, mirrored or not) with its
  indexed indirect arguments. The depth prepass, the opaque forward pass and the G-buffer pass
  draw each bucket with one indirect draw, so recording does not grow with the instance count. The
  CPU culls only the slots the GPU does not draw (`CpuCullSlots`, kept from the change log):
  deformed instances, transparent meshes, meshes with LOD levels. Shadows, picking, transparency,
  and renderers with image or mesh streaming keep the CPU path. On lavapipe (4 cores shared with
  other work), a 320x240 forward frame of 65,536 cubes with 7,349 visible spent 0.57–0.68 ms in
  the cull job and 0.24–0.25 ms preparing draws on the CPU path, against 0.001 and 0.002 ms with
  GPU culling; the frame jobs summed 1.2–1.7 ms against 0.28–0.49 ms. The compute pass took
  0.58–0.62 ms of lavapipe time; GPU frame times (70–105 ms against 102–107 ms) were too noisy
  under load to separate. At 4,096 cubes the jobs summed 0.27–0.40 ms against 0.22–0.38 ms.
  On lavapipe, the forward and screen-space paths draw byte-identical images and the same
  visible draws with and without GPU culling, before and after moves, removals and additions.
- Outcome: with GPU culling, `RenderSettings.gpuOcclusion` (on by default) culls in two phases
  against a depth pyramid. Each view keeps one visibility word per slot (slot generation and a
  visible bit). The first phase draws in the depth prepass or the G-buffer pass the instances in
  the frustum that were visible the frame before. An "occlusion depth pyramid" pass reduces that
  depth to min and max levels (`hzb.comp` under `HZB_OCCLUSION`, reading single or multisampled
  depth). An "instance occlusion" pass tests every slot in the frustum against it (the 8 box
  corners, at most 2x2 texels of the level covering the box), writes the words, and fills second
  lists that a second depth prepass or G-buffer pass draws before shading. A box crossing the near
  plane counts as visible. The first frame, a resized or regrown slot table, `resetView` or
  `restart`, and a frame without occlusion draw every instance in the first phase. A reused slot
  carries a new generation, so its old word does not match. The forward path with MSAA needs
  sampled multisampled depth (`DeviceFeatures.sampledDepthSamples`; Vulkan now allows it for the
  counts the device reports). On lavapipe, a wall in front of 1,200 spheres of about 3,072
  triangles (640x360, forward, mean of 10 frames, noisy) drew 1 of 1,202 instances against 1,096
  without occlusion. The GPU frame went from 621 to 19.7 ms with 4 samples (depth prepass 254 to
  3.5 ms; pyramid 4.6 ms, occlusion test 0.13 ms, second prepass 2.4 ms) and from 377 to
  10.9 ms with 1 sample. An earlier run gave 1,002–1,022 against 55–69 ms with 4 samples and
  511–530 against 15.8–16.5 ms with 1 sample. A lavapipe test (`gpuocclusion.swg`) moves a
  camera around a wall over 12 frames, on the forward path with 4 and 1 samples and on the
  screen-space path. Its images are byte-identical to frustum-only GPU culling and to the CPU
  path, before and after moves, removals, additions and a restart. With history, the first phase
  drew 13 of 173 instances in the frustum, and turning the camera brought 4 to 54 instances
  into the second phase.
- Next: the screen-space path with MSAA and devices without sampled depth fall back to the
  frustum test. Occlusion tests whole instances, not primitives or clusters, and shadow views are
  not occlusion-culled. With MSAA, the second depth prepass resolves the depth again. A camera
  cut that the caller does not signal with `resetView` or `restart` stays correct but draws its
  first frame mostly in the second phase. Measure on Intel Arc and with the cluster hierarchy.
- Outcome: with GPU culling, `RenderSettings.gpuShadowCulling` (on by default) culls the shadow
  casters of the same primitives on the GPU, but for materials that filter light, which keep the
  CPU thin-caster pass (`ShadowCulling`). One "shadow culling" compute pass (`instancecull.comp`,
  phase `ShadowViews`) dispatches one row per shadow view drawn again this frame (cascades, spot
  and point-light faces), tests every slot against that view's frustum planes exactly as
  `ShadowMaps.cull` does (the cascade frusta already reach back to the casters), and fills
  per-view lists of shared buckets (one per primitive; shadow pipelines ignore mirroring). Each
  shadow pass draws its CPU casters, then one indirect draw per bucket. The CPU shadow culling
  walks only the slots of deformed instances and of meshes with a primitive the GPU does not draw,
  tracked from the change log and sorted by slot, so CPU-culled casters keep their order. A
  functional test records the same shadow commands for 16 and 256 instances (one indirect draw per
  view, no indexed draw); a lavapipe test compares, over three world steps (moves, mirroring
  changes, removals, additions) in the forward and screen-space paths, the casters of every view
  (CPU lists plus the read-back GPU lists) and the final images: identical, at least 6 views (4
  cascades, a spot light, point-light faces). On lavapipe (4 cores shared with other agents, mean
  of 6 frames, noisy), a grid of cubes under a sun, a spot and a point light (11 shadow views)
  spent, without and with GPU culling: shadow culling job 0.21 / 0.003 ms and shadow draw
  preparation ("light upload") 0.39 / 0.0007 ms with 4,096 cubes; 1.44 / 0.003 ms and
  4.41 / 0.001 ms with 32,768 cubes (42,992 CPU casters). Writing the shadow culling input stays
  under 0.01 ms in the "draw slots" job. The GPU time of the compute pass was not measured.
- Next: the shadow lists hold an entry per eligible slot for every culled view, so the culled
  buffer grows as instances times views (48 local views at 100,000 instances is 19 MB a frame
  slot); compact the lists with a prefix pass if that matters. Shadow casters are not
  occlusion-culled, `shadowTriangles` counts only CPU casters, and a frame whose draw table lacks
  the culling records draws no GPU caster, as for the camera.
- Next: bring the remaining draws to the GPU: LOD selection and crossfades, deformed instances,
  streamed meshes and their residency demand, LOD shadow casters, and transparent
  meshes, whose order would need a GPU sort. Visible lists fill in atomic order, not slot order, so coplanar
  overlapping surfaces of one bucket can resolve differently from frame to frame. Triangle counts
  in frame statistics cover only the CPU draws when GPU culling is on.
- Next: `RayScene.preparePlacements` still walks every slot when ray tracing is on. Store normal
  matrices as 3 by 4 and boxes in their own cache lines once the GPU copy exists; the forward
  shaders read two 4 by 4 matrices per draw record today, so changing the CPU layout alone gains
  nothing. Lights and fog volumes travel whole with each `Prism.WorldHandoff`; log them as
  instances are logged when their counts grow. Freed slots in the middle of the arrays stay
  until reused: moving instances would need a handle-to-slot indirection, worth it only if a
  measured scene keeps many holes.
- Outcome: with `RenderSettings.meshShaders` (off by default) on a device with
  `VK_EXT_mesh_shader` (`DeviceFeatures.meshShaders`; Mesa 25.2 lavapipe has it), the depth
  prepass and the opaque forward pass draw the opaque clusters of streamed meshes through task and
  mesh stages: a run of consecutive cluster draws with one pipeline and material is one
  `drawMeshTasks`. A task invocation tests a cluster's box against the frustum and launches one
  mesh workgroup per meshlet of at most 64 triangles; the mesh stage reads vertices and indices
  from storage entries of the page buffers and writes the outputs of `forward.vert`, so the
  fragment stage is unchanged. The records come from the CPU cut. The device gained mesh pipelines
  (`ShaderSources.glslTask`, `glslMesh`) and `drawMeshTasks`, `drawMeshTasksIndirect`,
  `drawMeshTasksIndirectCount`. On lavapipe the 41,472-triangle waves drawn through the mesh
  stages equal the indexed frame pixel for pixel (`meshshaders.swg`). Measured on lavapipe (a CPU
  implementation; 4 cores shared with other test runs, load about 15, so the times are noisy),
  640x480, mean of 40 frames: 9 clusters (1,728 triangles) took 9 draws indexed against 5,
  GPU 124 ms against 138 ms (prepass 37.5 against 41.4 ms), profiled CPU jobs 0.71 against
  0.95 ms; 41 clusters (7,872 triangles) took 23 draws against 5, GPU 210 against 211 ms
  (prepass 56.7 against 65.3 ms), CPU jobs 2.37 against 2.26 ms. Lavapipe runs the task and mesh
  stages on the CPU, so these say nothing about GPU hardware.
- Outcome: with `gpuCulling` and `meshShaders`, the clusters the GPU cuts take the mesh stages
  too. `clustercut.comp` also writes, for each bucket of the cut, the arguments of one mesh task
  draw: a task workgroup per 32 of the bucket's draws (an `atomicMax` at every 32nd draw). The
  depth prepass and the forward pass draw each bucket with `drawMeshTasksIndirectCount`, the
  bucket's draw count as the count with at most one record, or `drawMeshTasksIndirect` on a
  device without indirect counts. The task stage reads each cluster's triangles and first index
  from the cut's indexed arguments and its instance from the bucket's slots; the mesh stage reads
  the chunk of the page pool. The cut has already tested the frustum, so the task stage culls
  nothing there. On lavapipe, with the validation layer, the waves cut on the GPU and drawn
  through the mesh stages equal the cut's indexed indirect draws pixel for pixel, from up close
  at full detail and from afar at level error 1 (`meshshaders.swg`). Measured on lavapipe (a CPU
  implementation, shared cores, noisy), 640x480, mean of 40 frames, one bucket: up close, GPU
  59.3 ms indexed against 69.1 ms meshed (prepass 17.1 against 21.6 ms, forward 34.7 against
  38.5 ms); from afar, 119.3 against 143.7 ms (prepass 33.2 against 43.6 ms, forward 73.7
  against 89.4 ms). Recorded draws were 5 per frame either way. Lavapipe runs the task and mesh
  stages on the CPU, so these say nothing about GPU hardware.
- Outcome: with `gpuCulling` and `gpuOcclusion` (on by default), the GPU cluster cut occludes
  per cluster in two phases, in `clustercut.comp`, so the indexed and mesh-task draws of the cut
  both get it. The cut of a view that draws keeps for the first phase the clusters in view that
  the view's visibility bits mark visible in the frame before, and lists every cluster in view
  for the second phase. The bits persist in one buffer, per view: the instance slot, mesh and
  frame stamp that wrote them, then one bit per cluster; a view whose header does not name the
  same slot and mesh in the frame before draws every cluster in view in the first phase, so the
  history decides only how much the first phase draws. After the depth pyramid of the first phase
  (the instances' `hzb.comp` passes), a "cluster occlusion" dispatch tests each listed cluster's
  box, placed by the instance transform, as `instancecull.comp` tests an instance (8 projected
  corners, never hidden when a corner reaches the near plane, a margin of one pixel around the
  rectangle, nearest depth against the farthest of the pyramid texels). It sets the bits of the
  visible clusters and appends those the first phase did not draw to their bucket and to the
  bucket's second list, which the second-phase depth prepass, G-buffer pass or visibility pass
  draws; a second-list draw names the place of the same cluster in the first list as its first
  instance, so its slot and visibility-buffer identifier are those of the first list. Measured on
  lavapipe with the validation layer (`clusterocclusion.swg`, 96x96, a 288-cell sheet of waves
  over another 0.3 below it, level error 1): the images with and without occlusion are
  byte-identical in the forward path (4 samples), the screen-space path, the mesh stages and the
  visibility buffer; of 27 clusters in view, 18 are drawn (9 rejected). The test is conservative:
  with 144 cells, whose coarse clusters cover 50 to 95 of the 96 pixels, 5 of 18 were rejected,
  though the hidden sheet changed no pixel. Moving the hidden sheet above the other, the next
  frame draws 25 of 25, 7 of them in the second phase, again byte-identical. Measured on lavapipe
  (shared cores, load about 8.5), the same scene at 640x480, mean of 40 frames, twice: GPU 128.6
  and 125.1 ms without occlusion against 108.0 and 112.4 ms with it (prepass 33.5 and 31.8 against
  22.9 and 23.6 ms; forward 86.5 and 83.7 against 53.8 and 54.6 ms; with occlusion, pyramid 13.5
  and 13.9 ms, second prepass 8.8 and 9.3 ms, cluster test 0.27 and 0.46 ms);
  recorded draws 5 against 7 a frame. Lavapipe is a CPU implementation, so these say nothing
  about GPU hardware. Cluster occlusion does not reach shadow views.
- Outcome: when a frame cuts its clusters on the GPU (`gpuCulling` while meshes stream), the
  casters of dense undeformed primitives in the shadow views are cut there too, in place of the
  CPU's shadow cut (`shadowMeshClusters`, which such frames no longer call). `addShadowDraws`
  queues one shadow cut view per caster and view (`queueShadowClusterCut`): the view's texel
  metric (clip w as distance), `setMeshShadowLevelError`, the instance's frustum in the view, and
  the resident cut. The decision between clusters and the classic level and the streaming demand
  of those clusters come from the cut's readback as for the camera, the decision keyed by the
  draw and the shadow view. The cut sorts the casters into buckets per shadow view, primitive and
  pool chunk, after the camera's buckets, and writes after each draw's instance slot the distance
  its caster moves away from the light: the error of the group that produced its cluster times
  the instance's largest scale, as the CPU moves a cluster caster. Each shadow pass draws its
  view's buckets with one indexed indirect draw with a count and the primitive's shadow pipeline;
  `forward.vert` reads the distance when the caster offset pushed is negative. The cut is declared
  before the shadow passes when they draw from it. Shadow views do not occlude, and a frame with
  more than 255 shadow views keeps the classic level for the casters of the rest. Measured on
  lavapipe with the validation layer (`clustershadows.swg`, 96x96, the 144-cell waves at
  amplitude 0.06 under a directional light, level error 1 for the camera and the casters): the
  frame equals the CPU's shadow cut byte for byte, settled; the GPU's cut drew 60 caster clusters
  in 4 shadow buckets, and the CPU listed 1 caster against 61 with the CPU's cut (which caster
  stayed on the CPU was not looked into). Shadows change 408 pixels of the frame against the same
  renderer without shadows, and turning the casters' distances off changes 2,494, so the
  distances the cut writes reach the image.
- Outcome: with `meshShaders` on a device with mesh shaders, the shadow cluster buckets of the GPU
  cut draw through the task and mesh stages: each takes the mesh permutation of its shadow
  pipeline and one `drawMeshTasksIndirectCount` from the cut's mesh task arguments, as the
  camera's buckets do, whether or not the camera's clusters take the mesh stages (screen-space
  and visibility-buffer frames are not excluded, but only forward frames were tested). The mesh stage reads each caster's
  distance from the light after its instance slot when the pushed caster offset is negative, and
  moves the caster as `forward.vert` does. Measured on lavapipe with the validation layer
  (`clustershadows.swg`, the scene of the indexed shadow test): the frame equals the indexed
  shadow cluster draws byte for byte, settled, with 60 caster clusters in 4 shadow buckets, all
  taking the mesh stages; turning the casters' distances off changes 2,494 pixels through the mesh
  stages as through the indexed draws. Measured on lavapipe (load about 5), the same scene at
  640x480 with camera and casters cut on the GPU, mean of 40 frames, twice: the shadow passes
  took 11.2 and 13.5 ms indexed against 14.9 and 17.5 ms through the mesh stages (GPU 66.5 and
  76.2 against 88.2 and 93.2 ms, the camera's clusters also taking the mesh stages in the second
  case); 13 recorded draws a frame either way. Lavapipe runs the task and mesh stages on the CPU,
  so these say nothing about GPU hardware.
- Next: mesh shaders. The task stage of the GPU cut's buckets has no normal cone test: the
  cut's arguments do not name the cluster, so `clustercut.comp` would have to test the cone
  itself. Deformed and crossfading draws and the CPU's shadow casters keep indexed draws. Measure
  on hardware with more clusters in view; the larger-view run on lavapipe did not settle within
  the test's time and was stopped.
- Next: measure the classic-level draws on the GPU cut too. In a frame that cuts on the GPU, the
  CPU still runs `measureMeshDemand` for every streamed camera draw that is not in
  `GpuCulling.demanding`: the views the gate gave the classic level (`Measure` in
  `queueClusterCut`) and the views of primitives whose pipelines are not ready (demoted to
  `Measure` in `prepareClusterDraws`). For them it computes `screenMeasure` (coverage and the
  level scale) and `measureMeshClusters` (the wanted cut against the classic limit), then raises
  either `streamed.scale` or `streaming.clusterDemand`. Skipping them needs four pieces, not
  started because they exceed about an hour. (1) A level scale per streamed mesh: the cut
  computes the `screenMeasure` scale of each `Measure` view (box nearest point of
  `primitiveBoxes[primitive]` under the instance transform, the same radius and distance
  formula) and merges it with `atomicMax` on the float bits into one word per mesh, read back
  with the demand words; the CPU raises `streamed.scale` from it in place of the measure.
  (2) Cluster demand of `Measure` views: the CPU adds it only when the wanted indices are within
  the limit, a test made after the whole view is counted, so the shader cannot fold it into the
  per-cluster `atomicMax` demand the `Resident` views write. Either a second pass after the
  counts writes demand for the views under their limit, or the cut keeps the demand per view and
  the CPU merges the views that pass. (3) Coverage stays on the CPU (`screenMeasure` also feeds
  `streamed.coverage` and `seen`), so the CPU keeps a cheaper measure that skips only the scale and the
  cluster cut. (4) Timing: the readback arrives frames after the cut, while the CPU measure acts
  in the same frame, so equality with the CPU measure can only hold once settled. Done when
  `clusterdraws.swg` and `meshstreaming.swg` gain a case where classic-level and pipeline-pending
  draws settle on the same `streamed.scale`, resident levels and cluster demand as the CPU
  measure, and `measureMeshDemand` runs `measureMeshClusters` for no draw of a GPU-cut frame.
- Done when: a scene of at least 50 million triangles stays interactive in Scope on a mid-range
  GPU, and the CPU frame cost does not grow with object count.
- Evidence (lavapipe, 4 shared cores, load 10 to 14, 640x360, [report](../bench/render-benchmark/reports/lavapipe-clusters.md),
  test `vitrinemeasure.swg`, tag `integration.renderer.vulkan.vitrine`): 11 of the 53 streamed
  primitives of Vitrine cook a hierarchy (the castles, 30,528 triangles, miss the threshold);
  the hierarchies take 89.9 MB against 68.6 MB for the classic chains, and the chessboard's root
  page alone is 5.0 MB. Settled at the close chessboard view the cut draws 292,949 camera
  triangles against 532,097 classic, with the worst cluster error at 0.99 px. Over a 48-frame
  approach, orbit and pull-back it reads 122 to 124 MB against 42.8 MB classic: groups are
  dropped as soon as no view wants them, so the orbit loads 191 and evicts 222 groups with
  60 to 73 MB resident against a 512 MB budget. The drawn error exceeds 1.05 px in 25 frames
  (worst 82 to 103 px while children load) against 4 classic frames (worst 504 px). Recorded
  draws rise from 265 to about 656. A far-to-close jump settles in 4 frames against 3, within
  1 px from the second frame. After per-cluster residency with retention (8ea6f5cc) the same
  path reads 74.3 MB with no eviction, settled views are unchanged, but the drawn error exceeds
  1.05 px in 32 frames (worst 197 px) while clusters arrive at fewer than 90 a frame. With every
  child of a refined group demanded it exceeds 1.05 px in 15 frames (worst 9.0 px). On a19c5b2c
  the CPU path exceeds it in 16 frames: 11 with cluster draws (worst 9.0 px) and 7 with classic
  draws (worst 3.8 px), 3 of them on the pull-back where the chessboard returns to its coarsest
  classic level, its finer levels released while clusters drew it. Keeping its clusters drawn
  until the classic level arrives drew 22 to 25 px instead and was reverted.
- Evidence (same report, run `clusters-gpu`, `gpuCulling` and `gpuShadowCulling` on a19c5b2c):
  the GPU cut streams on Vitrine. Over the same path it reads 103.8 MB against 89.1 MB (orbit
  43.4 against 14.9 MB), loads 3,427 clusters against 2,551, holds at most 79.7 MB against
  74.4 MB, and records 508 draws against 603 at the orbit's median. Its classic draws exceed
  1.05 px in 12 frames: the approach as on the classic path (504 px at frame 8), 8 orbit frames
  at 16.8 to 41.0 px with an instance at its coarsest classic level, and the first 3 frames of
  the jump (4,656 px, the coarse board). The test cannot see the error of the clusters the GPU
  draws. Asking for the classic level of every undeformed draw the GPU cut does not ask clusters
  for (tried on 767e5276, not kept) gave 11 frames and a 2-frame coarse jump, but left the orbit
  frames unchanged (17.4 to 41.0 px at level 6 of 7) for 12 MB more read.
- Outcome: the orbit frames were draws the GPU rightly switched to their classic level (their
  cut drew 32,400 to 36,000 indices against limits of 5,904 to 23,616) while that level was
  released: the CPU skipped measuring draws the GPU cut asked clusters for, so their classic
  levels got no demand. Root residency and streaming occlusion were ruled out. Those draws now
  ask for their classic level within the error too. The `clusters-gpu` run then exceeds 1.05 px
  in 4 frames, the approach as on the classic path, against 12; it reads 97.0 MB against
  103.8 MB (orbit 28.7 against 43.4 MB) and holds at most 101.7 MB against 79.7 MB. The jump
  still draws the coarse board for 3 frames and settles in 6 frames against 4. The same demand on
  the CPU cluster path (tried on 0523b0cf, not kept) removed the pull-back classic frames (7 to 4
  classic frames above 1.05 px) but raised the most resident geometry from 74.4 to 95.2 MB and
  made the close view of the waves read its classic finest level beside its clusters.
- Evidence (same report, 86 instances, plain upload): `gpuCulling` with and without
  `gpuOcclusion` draws images identical to the CPU path on all 48 frames, but records more draws
  (375.5 and 335.5 against 260 at the median). The second occlusion phase adds 28 instances over
  48 frames, and CPU jobs change by microseconds. GPU culling did not run with streamed meshes
  then, so it was measured apart from the cluster path.
- Related: std.prism.010

### std.prism.geometry.002 — Render terrain from height fields

- Evidence: Prism draws authored meshes only. Open worlds, which std.prism.streaming.001 streams by
  cells, need ground that spans kilometers with continuous detail, and a glTF mesh per cell
  cannot provide it without seams or a fixed resolution.
- Next: draw a height field through geometry clipmaps centered on the camera, with morphing
  between rings, heights and splat weights paged from the streamed world cells, and layered
  materials blended by weight, slope and height through the existing material functions. Give
  the traced scene and the shadow views the same rings at a coarser level.
- Done when: a terrain of at least 16 by 16 km streams under a moving camera without cracks or
  popping, casts and receives shadows and global illumination, and its GPU cost stays flat as the
  terrain grows.
- Related: std.prism.geometry.001, std.prism.shadows.001, std.prism.gi.001, std.prism.streaming.001

### std.prism.geometry.003 — Draw distant scenery through hierarchical proxies and impostors

- Evidence: streaming (std.prism.streaming.001) loads cells near the camera and the global illumination
  traces fixed proxy levels, but cells beyond the streaming radius draw nothing, so large worlds
  end at the horizon of loaded cells.
- Next: cook a merged proxy mesh with baked materials per group of cells (hierarchical levels of
  detail, coarser groups further away) and octahedral impostors for isolated objects; select
  them by screen error in the render world, cross-fade with the cells they replace, and keep them
  resident at a fixed memory cost.
- Done when: the horizon of a streamed world shows its distant cells with no visible hole or
  popping as the camera crosses cell boundaries, within a fixed memory and draw budget.
- Related: std.prism.geometry.001, std.prism.streaming.001

### std.prism.geometry.004 — Find the intermittent crash of the parallel culling stress test

- Evidence: one Linux Release run of the Prism workspace tests ended with a segmentation fault
  (exit code 139) at `tests/cases/stress/culling.swg:43`, while a Vulkan capture loaded every
  core; nine full runs and 24 runs of that file alone, three and four at once, passed.
- Evidence (19/12): after `2f9a9f5c02`, 100 consecutive Release invocations of the focused
  culling stress selection passed (two tests per run); the full Prism `stress` tag pass also
  passed 34 tests. Twenty further focused Release runs pinned to one CPU passed; the earlier
  100 repetitions used the default runtime pool, without additional CPU load.
- Next: run the test in a loop under full CPU load, with the parallel culling of `ViewCulling`
  and `ShadowMaps.cull` built with bounds checks, until it fails, then read the faulting batch.
- Done when: the cause is fixed and the stress test passes a hundred times in a row under load.

### std.prism.geometry.005 — Make cooked mesh pages independent of the program configuration

- Evidence: `MeshPageCook` pack and cluster byte sizes differ between a Release and a DevMode
  build (3,801,896 against 3,802,040 total) while cluster counts and residency steps match.
  The cooker's floating-point results depend on the program configuration, and the cook cache key
  may not.
- Next: find the expressions whose result depends on fused multiply-add (`Swag.mulAdd`) and decide
  whether the cook output must be identical or the key must include the configuration.
- Done when: both configurations cook identical bytes, or a cache cannot mix them.
- Related: compiler.optimization.166, std.softgpu.007

### std.prism.geometry.006 — Traverse the cluster hierarchies on the GPU in proportion to what is visible

- Evidence: the cook gives each group the box of its children and of every group below it
  (`CookedClusterGroup.reach`, page layout 4), and `clustercut.comp` traverses each view's hierarchy
  from the root, visiting only the groups whose reach may ask for refinement and the groups below
  them. Every step of the cut (setup, one wave per level, raise, residency passes, emit) is an
  indirect dispatch over one queue of (view, group) entries shared by every view, so a large view
  spreads over many workgroups; three residency passes run over the queue, and a workgroup per view
  finishes the rare cut they leave unsettled. Its cut equals the CPU's on `clustercut.swg` (same
  group values, resident cuts and drawn clusters), and one view of a 294,912-triangle hierarchy
  visits its 385 groups over 7 workgroups with the CPU's cut. The camera's undeformed instances of
  every streamed primitive whose root lies in the page pool are seeded by the instance culling, in
  single frames and in `renderViews` batches (seeds decided once per batch; `clusterdraws.swg`: two
  views of 145 instances, no queued view, each view the CPU's pixels). The shadow culling
  (`ShadowViews` phase) seeds the casters of the same primitives in every shadow view it culls,
  cascades and virtual shadow map pages alike: the cut builds each caster's view from the draw table
  and the shadow view's record, and draws into per-view buckets with the paged shadow pipeline
  (`clustershadows.swg`: the CPU's pixels; pages drawn with seeded and with queued casters give the
  same pixels and pages). Each seeded caster measures on the GPU whether the classic level within
  its error is cheaper, as `queueShadowClusterCut` decides, in the frame that draws it
  (`clustercut.comp` steps `Gate` and `GatedEmit`): a caster that keeps its clusters reserves room
  in its primitive's run of the view's buckets and lists them, and one that keeps its classic level,
  or finds no room, draws the coarsest resident level within its error from a bucket per classic
  level and raises that level's residency and streaming demand through the readback
  (`Renderer.readSeedFeedback`). No shadow view queues its seeded casters on the CPU
  (`clustershadows.swg`: no queued view and no CPU caster in the waves and the grid of 145 waves,
  172 classic casters drawn from the GPU, the CPU's pixels). Pages of a virtual shadow map carry a
  key that outlives their view index (`ShadowView.key`, `ShadowView.pageKey`: light, clipmap level
  and page coordinate); 267 pages over 24 frames of a moving camera keep unique keys and the CPU's
  pixels. Since the GPU allocates the pages (std.prism.shadows.005), one view draws the casters of each
  level and takes the key of the level's page 0, 0: 264 such views over the same 24 frames use 11
  keys. The room of each seeded primitive's casters and the value pool of the seeded casters come
  from what earlier frames asked for (`GpuCulling.casterRoomOf`, `casterPool`, starting at
  `startCasters` clusters per caster): a frame short of room draws the short casters' classic level,
  so nothing is missing, counts them, grows the room and redraws the pages (`clustershadows.swg`
  with no initial room: 11 short casters, then the measured room and the CPU's pixels). The camera's
  seeded instances of a primitive whose classic levels are those of its stream take the same choice
  in the frame (`Renderer.cameraGateOf`, a second gate record per primitive, `Gate` and `GatedEmit`
  measuring the camera's error as `measureMeshClusters` does): one that keeps its classic level, or
  finds no room for its clusters or values, draws it from a classic bucket per resident level and
  mirroring, which the depth, opaque and G-buffer passes draw with one indexed indirect draw with a
  count (`clusterdraws.swg`, grid of 145 waves: 12 clusters and 78 classic instances from the GPU,
  no camera draw on the CPU, the CPU's pixels). Frames drawn through the visibility buffer gate
  the camera too: each classic level has a storage entry that follows its buffers
  (`GpuMeshLevel.visibility`) and its bucket records carry the level's first index
  (`VisibilityDraw.firstIndex`), so the resolve shades the classic buckets and the CPU's draws of
  a level as it shades the clusters, and the compute raster takes their small triangles
  (`clusterdraws.swg`, the gated grid through the hardware pass and through the software
  rasterization: no CPU cluster draw over 4 frames against 2,295 to 2,635 on the CPU across runs,
  3,460 pixels resolved and none shaded by the forward pass, 1 of 1 classic bucket in compute, the
  pixels of the CPU's cut through the buffer and of the forward frame; `visibilitybuffer.swg`, a
  grid of 12 by 12 waves drawn from CPU levels: 78 level draws resolved and rasterized in compute,
  3,448 pixels resolved, the forward frame's pixels). The packed cluster pages of the CPU's cut
  have no storage entry of a level and keep the forward shading (12 pixels there). Every measured room (`MeasuredRoom`) grows to one and a half times what a frame asked
  for when it lacked room and shrinks to that after 8 frames in a row asking for less than half;
  the seeds, the camera's values and the casters' values are measured as a share of their size for
  every instance slot of every seeded view, so they hold as shadow pages come and go. The seeds
  and the camera's values of the gated views (hence the resolved records) are bounded by those
  shares, counted apart in the work block (`GatedSeeds`, `GatedPool`), and an instance short of a
  seed draws its finest resident classic level from the instance culling (`instancecull.comp`
  `appendClassic`). A seeded primitive that cannot be gated (its classic levels are not those of
  its stream, or none is resident) takes room for every instance that places it past them, and
  only it (`clusterdraws.swg`, a grid of two primitives whose second one lost its classic levels:
  128 gated seeds of 145 beside 145, and with room for one gated seed, 84 gated instances without
  one and every covered pixel kept). The camera's buckets of instances draw before those whose
  count comes from the GPU (`recordCulledDraws`), and the forward pass records the resolve of the
  visibility buffer before its draws: on lavapipe, an indirect draw after a count draw that drew
  nothing drew nothing (`gpustreaming.swg` lost its cubes; the resolved frame of a classic bucket
  that drew nothing came out black). `GpuCulling.cpuClusterDraws`
  counts every streamed draw CPU code measures, cuts or queues: none over 4 frames of the gated grid
  (1,955 on the CPU) and none over 12 frames of the grid of casters (3,047 on the CPU). With room
  for one seed, one cluster and one value, 84 instances without a seed and 85 gated views short of
  clusters keep 4,156 of 4,156 covered pixels, then the rooms grow to 128 seeds and 28,561 words and
  the frame settles on the CPU's pixels; the camera's cluster room settles from 145 instances'
  clusters to one instance's 434, and over a corner of the grid the seeds and values shrink to 14
  and 3,025. Through the visibility buffer, the same frames keep 3,460 of 3,460 covered pixels,
  settle on the CPU's pixels, and over the corner hold 14 of 145 seeds and 3,025 of 32,480 words.
  The casters' cluster room settles from 1,744 to 436 per view. The per-draw
  `queueClusterCut` path remains for deformed instances, primitives whose root is not yet in the
  pool and frames that do not cull instances on the GPU (picking, the visibility buffer's identifier
  limit).
- Evidence: fixed in 16376698b0. A frame that occludes declares `GpuClusterCut.visibility` to its
  graph, and `reserveVisibility` returned without creating the buffer when no view kept a word,
  as in the first frames of a streamed scene drawn with the fallback shaders. The graph imported
  a null handle and the frame failed with "the buffer handle names no buffer of this device":
  Swag Scope showed its error page for every file over 32 MB (Bistro exterior, Crytek Sponza).
  The cut and the instance culling now create the buffer whenever there is none. No test opens a
  streamed scene with `shaderFallbacks`; the work-area `gibench -streamed true -fallbacks true`
  does.
- Next: the list of clusters the second phase of occlusion tests is still sized for every cluster
  of every seeded instance: its clusters occluded in the first phase are not bounded by the room of
  what it drew, so bound it by what earlier frames listed, with a fallback for the clusters past
  it.
- Done when: the GPU cut gives the same clusters as today on the existing cluster tests, its work
  is bounded by the refined nodes rather than the total clusters, and no CPU code runs per streamed
  draw in a GPU-cut frame, shadow views included.
- Related: std.prism.geometry.001, std.prism.094, std.prism.shadows.005

### std.prism.geometry.007 — Cull instances and cluster groups hierarchically

- Evidence: the GPU cut tests the reach of each group against the depth pyramid during the
  traversal (`clustercut.comp`, `GpuClusterCut.groupOcclusion`). The first phase hides a group
  that it visits with an error over the view's and that the frame before marked hidden; the second
  phase tests the reach of those groups against this frame's pyramid, writes their bits, and walks
  again from the groups it finds uncovered. A hidden group stays refined, so the cut outside its
  reach is the binary cut of today. Seeded camera views hide groups with or without a gate.
  A gated view keeps the choice of the full cut: each mesh carries index bounds
  (`GpuClusterCut.indexBounds`, header word 8), a step function of the error that bounds the
  indices and clusters a hidden group would add to the cut. It holds because the build checks
  that the products of a group never draw more indices than its children and that a source's
  error never exceeds its group's, so the count under a hidden group falls as the error grows.
  The first phase adds, per hidden group, the bound at the smallest error its widened reach can
  show (high) and, when the reach lies inside every frustum plane, at the largest (low). The Gate
  step then keeps the classic level when the wanted indices plus the low bounds exceed two thirds
  of its indices, keeps the clusters when they plus the high bounds fit, and otherwise leaves the
  view undecided: the `DescendStep` steps (`recordDescent`) walk the hidden groups of the
  undecided views only, as an unoccluded traversal would, and the Gate step decides them on exact
  counts. Clusters that the second phase revives for a gated view reserve run room one by one; a
  cluster that finds none is dropped for that frame, and the asked room grows from the feedback.
  In `clusterocclusion.swg` ("group occlusion"), waves under a wide sheet visit 1 group with the
  test against 29 without (73 groups in all against 101), gates on or off, with the same pixels
  and the same classic draws, in the forward, screen-space, visibility-buffer and software-raster
  paths; once the sheet moves away, the second phase revives 1 group and draws 38 clusters.
  "gated group occlusion" places four waves of different scales under the sheet at view errors
  0.25, 1, 4 and 16: 91 groups visited against 162, 54 against 70, 30 against 38, 13 against 17;
  the bounds decide 3, 2, 1 and 4 views and leave 1, 2, 3 and 0 undecided; classic draws (0, 0, 2,
  2) and pixels match the unoccluded cut, before and after the sheet moves.
  The instance culling walks a tree of boxes over the slots (`InstanceTree`,
  `renderer/world/instancetree.swg`): leaves of 64 slots sorted in space by a median split along
  the longest axis, nodes of 64 children, levels up to one root. The tree is refit from the dirty
  culling records each upload, and rebuilt when a live slot lies outside it, the slot count
  changes, or the leaves grow past twice their built area. `instancecull.comp` tests it top-down
  by levels through indirect dispatches, against the frustum, the two-phase pyramid with one
  visibility word per node after those of the slots, and the planes of each shadow view, before
  any slot (`GpuCulling.treeCulling`). In `gpuocclusion.swg` ("tree culling"), 2050 slots added in
  shuffled order, rows hidden by a wall and rows behind the camera, run 12 frames while instances
  move: against the frustum, 24600 slot tests without the tree, 13248 slot and 396 node tests with;
  in two phases, 49200 without, 14784 slot and 792 node tests with. Draws and pixels match at
  every frame.
- Next: undecided gated views still walk their hidden groups; tighter bounds (the reach's own
  error range per child, or per-view bounds of the classic level) would decide more of them. The
  CPU-written views of the cut (primitives the seeding leaves out) hide nothing yet: their
  visibility in `GpuClusterCut.prepare` holds the bits of their clusters but none for their groups,
  the queue keeps no room to descend their groups again in the second phase (`revisits` counts the
  seeded pool only), and `loadHiding` in `clustercut.comp` limits hiding to seeded views. They are
  never gated on the GPU, so hiding there needs those three changes and a test that forces
  CPU-written camera views, not the bounds.
- Done when: an occluded hierarchy visits only its root groups in every camera view, and a grid of
  instances in any slot order costs the work of its visible nodes, with the pixels of today's cut.
- Related: std.prism.094, std.prism.geometry.006

### std.prism.geometry.008 — Give the visibility buffer room for every visible triangle

- Evidence: visibility identifiers hold 31 bits (`visibilitybuffer.swg`); a frame past that limit
  falls back to the per-draw path (std.prism.geometry.006).
- Next: measure when a dense scene reaches the limit, then widen the identifier (64-bit payload
  with depth) or page the identifiers by bucket.
- Done when: a scene past today's limit stays on the visibility buffer with the same pixels.
- Related: std.prism.geometry.006

### std.prism.geometry.009 — Explain the pixel a paged frame draws apart from its synchronous upload

- Evidence: the std.prism.137 work found one pixel 2 units apart between a primitive drawn from
  its cluster pages and its synchronous upload whose attributes are moved to the grids of the
  pages, so the attributes are identical and quantization is not the cause. It reproduces on
  87ac597a: the rippled square of `writeAttributedWaves` (`clusterpages.swg`, 4,608 triangles),
  a 96x96 target at `Reference` quality, with the camera of that test brought to 0.6 of its
  distance. `Reference` turns the `visibilityBuffer`, the `softwareRaster` and the `meshShaders`
  off and draws four samples, so the frame goes through the forward pass of the paged clusters
  against the indexed draw of the classic mesh: neither the visibility buffer nor the compute
  raster is in the path. A difference of 2 units of 4 samples fits one sample covered by another
  triangle: the page's decoded position (`clusterPageVertex`) need not round as the float position
  does through the same matrices, or two triangles that meet at a sample may tie apart in the
  order of the cluster's indices.
- Next: compare the clip positions the paged vertex shader writes for the pixel's triangles with
  those of the classic draw, and the triangle each sample of that pixel keeps; then make the
  decode give the float position bit for bit, or record the tie as the order of the draws.
- Done when: the closer camera draws the paged frame and its synchronous upload pixel for pixel,
  or the remaining difference is explained.
- Related: std.prism.137

### std.prism.geometry.010 — Build cluster normal cones from decoded positions

- Evidence: `MeshPageCook` encodes positions to the cluster grid but builds
  its normal cone from the original vertices. In grid units, (0, 0),
  (10, 1.49) and (20, 2.51) have negative signed area. Their decoded
  positions (0, 0), (10, 1) and (20, 3) have positive area. A cone that
  covers only the source normals can cull a decoded front-facing triangle.
- Next: compare cone-enabled and cone-disabled rendering on a page with
  shallow triangles. Derive cone bounds from the same decoded positions
  the mesh task draws and ensure the pack cache picks up the new metadata.
- Done when: cone rejection preserves coverage of decoded pages and
  still rejects ordinary clusters whose decoded faces all point away.
- Related: std.prism.geometry.005, std.prism.geometry.009

### std.prism.geometry.013 — Defer fine classic cuts when publishing a paged cook

- Evidence: a cold paged cook runs `ClusterLevel.cook` and copies every
  merged classic cut into its delivery. The successful cache write
  stores the hierarchy alone. The upload stops at the proxy while
  reopening that pack, and finer classic cuts are merged again from
  pages if requested later.
- Next: use the hierarchy to describe all available cuts and materialize
  only the cuts needed for initial publication. Keep the complete
  in-memory fallback when the pack cannot be published or reopened.
- Done when: a successful cold cook reaches its first drawable cut with
  less decode and copy work, and later classic cuts match the warm
  pack path and the existing in-memory fallback.
- Related: std.prism.geometry.001, std.prism.streaming.003

### std.prism.geometry.014 — Restore cluster draws after a transient page failure

- Evidence: a failed cluster read sets `clustersFailed` on the mesh,
  switching CPU and GPU cuts to classic geometry. The flag survives a
  successful pack reopen or recook. `installHeader` adopts the new
  pack without resetting the failure or replacing an existing DAG.
- Next: fail one read on a valid paged mesh and reopen the pack.
  Reset the disabled state only once the replacement hierarchy is
  validated and old residency references are retired. Compare a
  persistent failure as a retry-throttling control.
- Done when: classic fallback stays drawable during the failure and
  the same mesh can return to cluster draws after recovery.
- Related: std.prism.geometry.006, std.prism.streaming.013

### std.prism.geometry.018 — Rebuild instance hierarchies when internal bounds spread

- Evidence: `InstanceTree` measures refit quality only by the sum of
  leaf areas. Moving a compact leaf to the other side of a scene
  need not enlarge that leaf, but its parent can now span the view.
  The GPU then descends an otherwise irrelevant branch without
  triggering the rebuild threshold.
- Next: move a 64-slot leaf across a scene with two large branches.
  Compare a rebuild metric that includes internal area or overlap
  against the existing metric using the GPU node-test counters.
- Done when: visibility agrees with the refit-only path and traversal
  plus rebuild work drops on the moved-leaf case without regressing
  ordinary clustered motion.
- Related: std.prism.geometry.007

### std.prism.geometry.021 — Preserve a classic draw when a seeded cluster root is evicted

- Evidence: camera culling can reuse a previous `ClusterSeedSet`
  after a streaming admission drops a root page. That seed set
  excludes the instance from CPU draws. The later GPU cut omits
  its no-longer-resident root and does not create its classic
  fallback bucket, so a visible mesh can disappear for the
  transition frame despite a drawable classic proxy. The camera
  now restores the classic draw before building its lists. The
  focused mesh-cut test evicts a root held by the previous seed
  set and requires the CPU draw to return.
- Next: verify continuous coverage in the full Vulkan frame and
  apply the equivalent recovery to seeded shadow casters.
- Done when: coverage stays continuous through root eviction and
  re-admission, including overlapped frames and shadow casters.
- Related: std.prism.geometry.006, std.prism.streaming.014

### std.prism.geometry.022 — Pick the mirrored placements of the requested frame

- Evidence: `View.requestPick` can name a retained presented
  frame. `ViewPublisher` keeps its camera and animation players,
  while `pickRenderedFrame` queries the current mirrored world.
  A front instance that moved away after that frame can therefore
  return the rear instance under the old frame's serial.
- Next: retain or identify the placement snapshot used by the
  selected frame. Test a moved instance and a handoff detach
  between presentation and a deferred pick of the old serial.
- Done when: picks use the selected frame's placements, or report
  unavailable when that snapshot can no longer be replayed.
- Related: std.prism.geometry.006

### std.prism.geometry.023 — Keep tiled picks out of the deformation motion history

- Evidence: a tiled pick of a retained frame uploads that frame's
  joints through the same `uploadFrame` that rotates current and
  previous deformation arrays for normal rendering. Draw poses
  at joint translations 0 and 1, pick the first frame, then draw
  at 2. Motion is measured from the picked pose at 0 instead of
  from the previously rendered pose at 1.
- Next: use a pick-scoped palette upload or keep auxiliary uploads
  out of the render history rotation. Compare G-buffer motion
  across the same animation with and without a tiled pick.
- Done when: picking an older pose gives the correct hit without
  changing the next rendered frame's deformation motion.
- Related: std.prism.geometry.022, std.prism.gi.028

### std.prism.geometry.024 — Reject previous deformation from a reused instance slot

- Evidence: `Deformation.captured` uses the previous palette when
  the total array length matches. A reused slot can retain its
  range and receive a new pose without changing that length.
  The model transform checks the instance generation, but the
  G-buffer still reads the previous occupant's joints or morph
  weights for the new instance.
- Next: reuse a deformed slot between frames with a stationary
  replacement and a different pose in the same range. Compare
  motion against a new-slot control and validate the instance
  generation and layout of previous pose reads.
- Done when: a replacement starts with its current deformation
  as previous, and continuing instances retain valid pose motion.
- Related: std.prism.geometry.001, std.prism.gi.028

### std.prism.geometry.026 — Reuse the local view vector for cluster cone tests

- Evidence: setup now transforms the local view once per eligible
  view. On Windows the cone fixture omits seven of fourteen
  visible clusters with identical CPU and GPU pixels.
- Next: time setup and emit together on dense single-sided geometry.
  Include reflected, sheared and orthographic controls.
- Done when: culling and draw output match for perspective,
  orthographic, reflected and sheared instances, with a measured
  reduction in the cone test work.
- Related: std.prism.geometry.006, std.prism.geometry.010

### std.prism.geometry.027 — Choose one shadow caster representation during an HLOD fade

- Evidence: `WorldStreaming.advanceDetail` keeps the proxy and
  children visible with complementary camera coverage. Shadow
  draws can submit both sets at full coverage. A proxy that fills
  an opening therefore blocks light through that opening until
  it is hidden, even when the detailed opening is already visible.
- Next: switch the caster representation once per fade direction
  at a defined coverage threshold. Exercise both directions with
  a proxy covering an arch and verify retained shadows at the switch.
- Done when: standard and cached shadow maps use the same selected
  representation, and reversing the fade updates the caster choice.
- Related: std.prism.geometry.003, std.prism.shadows.007

### std.prism.geometry.028 — Preserve small source triangles on the cluster grid

- Evidence: the primitive-wide position grid limits precision
  relative to the primitive's extent. At radius 512, even a grid
  step of 0.00048828125 maps the three corners of an isolated
  0.0001-unit triangle at the origin to the same point. Leaves
  lose the triangle, and the same pack's classic levels are
  decoded from those pages.
- Next: compare a wide primitive with a small isolated triangle
  against its synchronous or non-paged draw. Detect collapse
  after snapping. Choose a finer common grid or preserve source
  positions through a non-paged fallback.
- Done when: the finest cut preserves that triangle at close
  range and shared cluster boundaries still decode consistently.
- Related: std.prism.geometry.010

### std.prism.geometry.031 — Preserve the interpolated shading frame when batching HLOD geometry

- Evidence: the HLOD builder normalizes transformed normals
  and tangents before storing them. Instance rendering interpolates
  those transformed vectors before normalization. At the midpoint
  between +X and +Z normals with an X scale of four, the two
  paths give normals about 31 degrees apart even at ratio one.
- Next: compare an instanced smooth triangle with its ratio-one
  proxy under nonuniform scale and shear. Preserve the same
  interpolation through proxy cooking and publication.
- Done when: equivalent proxy and detailed surfaces produce matching
  normals and normal-mapped shading within the encoding tolerance.
- Related: std.prism.geometry.003, std.prism.geometry.027

### std.prism.geometry.033 — Preserve deformation motion across cameras in a view batch

- Evidence: `renderViews` uploads deformation for each camera.
  Each upload advances the renderer-wide current and previous
  palettes, even though all cameras read the same world pose.
  The second view can compare the current joints or morph
  weights to themselves and emit zero deformation motion.
- Next: draw two static cameras across consecutive poses,
  then swap camera order. Share the right palette pair across
  the batch and account for views with different histories.
- Done when: both cameras report the expected deformation motion
  independent of drawing order.
- Related: std.prism.geometry.023, std.prism.geometry.024

### std.prism.geometry.034 — Consume cluster-cut readback once per submitted cut

- Evidence: a slot with only seeded views can pass the feedback
  length check after its pending view and caster arrays are
  cleared. When the slot records no new cut, its feedback lengths
  remain valid and later frames can invalidate and traverse the
  same global cluster demand buffer again.
- Next: mark each submitted result consumed after copying.
  Disable cuts after a seed-only cut in a scene with GPU
  instance culling still active and count readbacks per slot.
- Done when: each submitted cut contributes feedback at most
  once and frames without a cut do no repeated demand readback.
- Related: std.prism.geometry.006, std.prism.streaming.017

### std.prism.geometry.035 — Pick with the LOD of the requested presented frame

- Evidence: a tiled pick of a retained frame restores its camera
  and pose. The classic LOD path still reuses the latest transition
  for that instance generation. A later distant view can therefore
  remove a fine protrusion from a pick of an earlier close view,
  even while both levels remain resident.
- Next: retain or identify the level and fade drawn by that
  presented frame. Compare delayed tiled picks with the frame's
  actual IDs while changing the camera with both levels resident.
- Done when: picking an older close or distant frame preserves
  its original hit coverage, with an explicit residency fallback.
- Related: std.prism.geometry.022, std.prism.geometry.023

### std.prism.geometry.037 — Apply camera hysteresis to the GPU's classic LOD fallback

- Evidence: the GPU cluster gate's classic draw uses one error
  threshold each frame. With the default hysteresis, a CPU draw
  that just switched to fine holds it until the coarse error
  falls below 0.75 pixels. The GPU fallback can alternate levels
  as the coarse error moves between 0.99 and 1.01 pixels.
- Next: exercise that oscillation with all levels resident and
  the gate consistently choosing classic draws. Preserve the
  previous drawable level for the view and instance generation.
- Done when: the fallback follows the configured hysteresis
  and still switches after crossing the actual exit threshold.
- Related: std.prism.geometry.001

### std.prism.geometry.041 — Bound indirect instance-tree dispatches across shadow views

- Evidence: shadow culling dispatches the tree root by view on Y,
  then appends all surviving node and view pairs into the X count
  of each indirect descendant dispatch. With 100,000 instances in
  1,563 leaves and 48 overlapping spot views, the leaf dispatch
  can need 75,024 groups on X, past Vulkan's guaranteed 65,535.
- Next: capture the indirect group counts for overlapping views
  above the device limit. Tile or batch the node and view pairs
  and compare caster coverage with the traversal that skips the
  instance tree.
- Done when: every dispatch fits the device and each surviving
  pair contributes its casters once.
- Related: std.prism.geometry.007

### std.prism.geometry.042 — Avoid rebuilding the instance tree for excluded slots

- Evidence: adding a deformed instance or another slot excluded
  from the instance tree changes the slot-to-leaf array length.
  That alone triggers a full scan, spatial sort and tree upload
  even when every eligible placement and bound stays the same.
- Next: add one deformed slot per frame to a large static scene.
  Resize the slot mapping without replacing an unchanged tree,
  keeping the node occlusion history valid when the slot count
  that precedes it changes.
- Done when: the static tree keeps its generation and node
  buffers while only excluded slots are appended, and the same
  slots still draw through their regular path.
- Related: std.prism.geometry.007, std.prism.geometry.018

### std.prism.geometry.043 — Preserve small HLOD triangles across distant cell offsets

- Evidence: the HLOD builder adds a child's offset into the
  parent transform and bakes the result into float32 vertices,
  including at a ratio of one. At a local offset of 262,144
  meters, the spacing between float32 values is 0.03125 m.
  Two triangle vertices separated by 0.01 m along that axis
  can collapse. Rebasing the renderer later only moves the
  instance and cannot restore the lost area.
- Next: build a parent from a level-10 child at X = 1024 with
  256 m base cells and a centimeter-scale triangle. Compare the
  proxy with the source after rebasing near the child. Keep
  distant batches anchored close to their vertices.
- Done when: batching at a ratio of one preserves the small
  triangle after rebasing and the disk round trip.
- Related: std.prism.geometry.003, std.prism.geometry.028

### std.prism.geometry.044 — Partition instance-tree nodes without sorting whole subtrees

- Evidence: each recursive split sorts its entire subrange
  along the chosen axis. The threshold is based on the number
  of leaves, and later splits only need the members of each
  half. Repeated sorts add work on large initial builds and
  when moving placements require a genuine rebuild.
- Next: compare rank partitioning with the existing sort using
  the same center and slot tie-breaker. Measure comparisons
  and build time on a mixed 3D grid and coincident centers.
- Done when: tree construction lowers measured CPU work and
  keeps the same leaf membership, bounds and culling results.
- Related: std.prism.geometry.018, std.prism.geometry.042

### std.prism.geometry.045 — Keep existing deformation motion when the palette grows

- Evidence: a new joint or morph range can append to the frame's
  palette without changing the existing ranges. When the total
  lengths differ, `Deformation.captured` uses the current palette
  as previous for every draw. Unrelated animated placements
  then report zero deformation motion for that frame.
- Next: animate a skinned character with a fixed model transform
  and add a second deformed instance between two frames. Compare
  the first character's G-buffer motion with a run without the
  addition. Select previous data per continuing placement range.
- Done when: existing characters retain their deformation
  motion across growth and new ranges use the current pose.
- Related: std.prism.geometry.024, std.prism.geometry.033

### std.prism.geometry.047 — Dispatch late cluster tests for the emitted cut

- Evidence: phase two dispatches against the allocated test
  capacity, which includes all clusters of eligible meshes
  and space for GPU seeds. The shader reads the actual count
  and exits unused lanes. A mesh with 16,384 clusters and a
  distant cut emitting 16 tests can launch 256 groups for
  work that fits in one group.
- Next: build bounded indirect arguments from the emitted
  count and capacity and compare results at empty, small
  and large cut sizes. Include seeded views and the tests
  added after hidden groups are revisited.
- Done when: phase two does work proportional to the emitted
  tests and matches the current visibility and draw results.
- Related: std.prism.geometry.006, std.prism.geometry.007

### std.prism.geometry.048 — Gather the first occlusion depth footprint at once

- Evidence: the first HZB occlusion level fetches four separate
  depth texels per footprint in single-sample rendering. The
  G-buffer reduction already gathers the equivalent clamped
  2-by-2 footprint in one texture instruction.
- Next: use a gather for single-sample occlusion depth and
  compare every reduced mip at odd dimensions and the
  viewport edges. Include the hybrid visibility buffer and
  multisample paths in the comparison.
- Done when: single-sample occlusion issues fewer depth fetch
  instructions with identical pyramids and draw results.
- Related: std.prism.geometry.007, std.prism.shaders.063

### std.prism.geometry.049 — Synchronize resident cluster-cut convergence within a dispatch

- Evidence: a convergence pass reads the residency words of
  neighboring producers and parents while their own lanes can
  clear those words. The reads and writes are ordinary storage
  buffer accesses. The later barriers order passes or workgroup
  iterations, leaving the conflicting accesses within an
  iteration unordered. The accelerated pass also writes a
  shared removal flag from several lanes.
- Next: use ordered snapshots for each iteration or a consistent
  atomic access protocol for the residency words and removal flag.
  Compare the GPU with the CPU cut on a chain of missing visible
  children that needs more than three pruning passes.
- Done when: pruning reaches the same resident cut regardless of
  lane scheduling, including cases spanning several workgroups.
- Related: std.prism.geometry.006, std.prism.geometry.007

### std.prism.geometry.051 — Check surface deviation when cooking HLOD and cluster levels

- Evidence: HLOD uses the quadric reduction cost as its error
  limit. A 3 × 3 grid with x coordinates 0, 1 and 1.1 and a
  central peak of height 1 can lose that peak with a 0.62
  tolerance. Its collapse to the nearest flat neighbor has
  quadric error about 0.59. The cluster cooker also records
  the quadric value alone for the reduced group.
- Next: exercise this peak in a single HLOD group and in an
  interior cluster group. Check source-to-cut deviation
  alongside the quadric metric, as the classic level cook
  already does, before accepting or reporting a reduction.
- Done when: the HLOD respects the geometric limit in the
  fixture and the cluster's error represents the deviation
  used for its projected cut.
- Related: std.prism.geometry.003, std.prism.geometry.006

### std.prism.geometry.052 — Rebuild simplifier seam groups after welding identical vertices

- Evidence: the cook builds wedge and lock data from the
  original positions and then remaps triangle indices to
  weld identical attributes. An indexed interior vertex can
  keep an unused duplicate as its seam partner. The collapse
  check then rejects it because the duplicate has no seam
  edge. Three or more original copies can also leave a lock.
- Next: cook a flat grid with alternating bands using two
  bit-identical vertex copies, then the same grid with one
  copy. Build seam groups from referenced welded vertices
  while preserving authored locks and real UV seams.
- Done when: redundant copies do not block the same
  reductions available on the single-copy grid and genuine
  seams remain intact.
- Related: std.prism.geometry.003

### std.prism.geometry.053 — Preserve pixel coverage when reversing a classic LOD fade

- Evidence: reversing a transition swaps the two levels and
  complements its progress. The dither shader also switches
  which level receives the low ranks. At half progress all 64
  pixels in an 8 × 8 tile can change their source level with
  effectively no change in coverage.
- Next: use two levels with distinct colors on the same
  surface and reverse the transition at half progress. Keep
  a stable rank direction for the level pair and advance
  only the threshold in either direction.
- Done when: changing direction preserves the pixels at the
  reversal and later frames change only the ranks crossed by
  progress.
- Related: std.prism.geometry.035, std.prism.geometry.037

### std.prism.geometry.054 — Refresh caster LODs in every virtual shadow atlas

- Evidence: changing the global mesh shadow tolerance marks
  the default view's virtual shadow pages for redraw. Named
  views hold separate atlases, and unchanged geometry residency
  leaves those pages using their previous caster level.
- Next: warm two named views on a static caster with two
  resident levels of distinct silhouette. Change the tolerance
  to zero and compare the cached views with freshly drawn
  atlases. Carry the tolerance change to each active atlas.
- Done when: all views redraw affected pages once, and
  assigning the same tolerance again leaves the pages reusable.
- Related: std.prism.geometry.027, std.prism.geometry.041

### std.prism.geometry.055 — Keep hybrid visibility buffers within the device storage range

- Evidence: the hybrid raster path enables compute rasterization
  without checking its buffer descriptor ranges. Its hit
  buffer alone requires eight bytes per pixel, or 253.125 MiB
  at 7680 × 4320, and a 128 MiB Vulkan device cannot bind
  that buffer as one storage descriptor.
- Next: inject a 128 MiB range and exercise 8K with geometry
  eligible for hybrid raster. Check the hit and tail buffers
  before choosing the path and use hardware visibility or
  bounded buffer ranges when they exceed the limit.
- Done when: the eligible scene draws at the requested size
  with valid bindings, and smaller supported views keep the
  compute raster path.
- Related: std.prism.geometry.008, std.prism.geometry.048

### std.prism.geometry.056 — Seed resident cluster cuts for mounted HLOD meshes

- Evidence: the renderer builds its primitive eligibility table
  at upload. Regional HLOD mounting extends the primitive
  catalog, but the GPU seed list stays bounded by the original
  eligibility table. After a new proxy's root pages arrive,
  its visible placements still need CPU-prepared cut views.
- Next: mount a region with a dense opaque proxy eligible for
  paged cooking. Compare seeded and CPU-queued cuts after its
  root is resident against the same geometry loaded at upload.
  Extend eligibility and seed updates for appended catalog entries.
- Done when: both load paths seed the same supported placements
  on GPU and produce matching pixels and cluster demand.
- Related: std.prism.geometry.006, std.prism.streaming.078

### std.prism.geometry.057 — Keep degenerate geometry out of hybrid visibility resolve

- Evidence: the compute raster tests triangle area after
  snapping vertices to its 1/256-pixel grid. Three collinear
  offsets (−5, −10), (−2, −3) and (4, 11) in 1/1024 pixels
  snap to a triangle covering the sample at their origin.
  The visibility resolve then uses the original collinear
  positions, leaving a zero determinant and flat normal.
- Next: render this fixture at constant depth and W and
  compare with a nondegenerate control of the same size.
  Check the source area before allowing compute coverage and
  handle degenerate records safely in shading.
- Done when: the degenerate triangle contributes no phantom
  sample or invalid normal and valid small triangles still draw.
- Related: std.prism.geometry.028, std.prism.geometry.055

### std.prism.geometry.058 — Sort CPU shadow casters only when membership changes

- Evidence: CPU shadow caster selection updates slot membership
  from world changes, then copies and sorts the entire subset
  each time. Static frames and pose changes that preserve
  eligibility repeat the same ordered list.
- Next: profile selection in a large scene with a stable set
  of animated or light-filtering CPU casters. Preserve the
  ordered list across transform and pose edits, and invalidate
  it when a slot actually joins or leaves.
- Done when: unchanged membership avoids the full copy and
  sort, and insertions, removals and eligibility changes keep
  the same slot order and shadow depth.
- Related: std.prism.geometry.001

### std.prism.geometry.059 — Invalidate cluster-cut decisions from recycled slots

- Evidence: CPU-queued cluster cuts cache the choice of a
  clustered or classic draw by slot, primitive and view.
  The key omits the slot generation and entries remain until
  culling is released. Recycling slots across a fixed catalog
  grows history with the combinations ever seen, and reusing a
  pair can inherit a decision from the previous placement.
- Next: recycle a fixed number of slots across paged meshes
  and reinsert one mesh at a scale that changes its cut choice.
  Bound the cache by living placements and reject readback for
  retired generations.
- Done when: steady scene size bounds the retained history,
  replacement placements receive their own decisions and
  persistent placements still reuse valid feedback.
- Related: std.prism.geometry.034, std.prism.geometry.037

### std.prism.geometry.060 — Reuse cluster bucket ranges across virtual shadow pages

- Evidence: while declaring each virtual page, the renderer
  scans the bucket table to find the cluster range of the
  group's view. Every page in that group uses the same range.
- Next: declare a multi-page virtual shadow group with paged
  mesh casters. Resolve its cluster range before the page
  loop and count the bucket scans as page count increases.
- Done when: each group resolves its view range once and
  every page uses the same buckets and draws the same depths.
- Related: std.prism.geometry.001

### std.prism.geometry.064 — Draw resident CPU-selected pages before the classic mesh arrives

- Evidence: the CPU cluster cut can replace a draw with
  resident page draws. Camera and shadow preparation check
  the classic primitive's index count first and drop these
  draws or casters even when their pages have indices.
  A warm pack can reach this state while the loader merges
  its first classic level from those same pages.
- Next: use a dense opaque mesh with a profitable page cut.
  Hold its classic merge after the page reads and let the
  pages become resident. Compare camera, picking and shadow
  coverage with CPU selection before and after the merge.
- Done when: accepted resident pages draw and pick before the
  classic merge completes, cast shadows where eligible, and
  classic draws still wait for their own data.
- Related: std.prism.geometry.021

### std.prism.geometry.065 — Validate early mesh pages against an initialized stream layout

- Evidence: a deferred primitive starts without a shader key
  or extra vertex stride. A page that arrives before the first
  classic level is checked against those fields. A valid page
  with vertex colors, secondary UVs or flat normals can be
  rejected and disable cluster draws for the activation.
- Next: delay the classic merge on a colored or multi-UV
  primitive and publish a valid root page first. Establish
  the stream layout before comparing page and primitive
  metadata, and include a mismatched page as a control.
- Done when: a valid early page can establish cluster
  residency, the classic result agrees with the same layout
  and an incompatible page is still rejected.
- Related: std.prism.geometry.014, std.prism.geometry.064

### std.prism.geometry.066 — Preserve two-sided cluster coverage under neutral mesh shaders

- Evidence: the neutral pipeline keeps two-sided raster
  state, but strips the two-sided flag again when assembling
  the mesh shader stages. The task shader can consequently
  reject the back-facing cluster of a double-sided surface
  before the rasterizer has a chance to draw it.
- Next: hold the exact pipeline cook for a paged two-sided
  plane. Compare views of its rear side with mesh shaders
  on and off, and include a single-sided plane as a control.
  Preserve the culling flag when generating the neutral stage.
- Done when: the rear side draws in both neutral and exact
  pipelines, and the task stage still rejects it when the
  material is single-sided.
- Related: std.prism.geometry.026, std.prism.021

### std.prism.geometry.067 — Prepare only submitted pipelines for tiled picking

- Evidence: a tiled pick submits only the picking pass, but
  it prepares opaque, depth and visibility pipelines through
  the regular draw path. This can compile unused variants on
  the first click, such as a separate visibility pipeline the
  displayed view produced through its G-buffer instead.
- Next: profile the first pick in a view with integrated
  visibility and resident geometry. Keep its LOD and coverage
  decisions while resolving only the pipelines the tiled pick
  submits.
- Done when: an on-demand pick never compiles a different
  draw pass, returns the same hit and leaves the full frame
  path with picking output working.
- Related: std.prism.geometry.035, std.prism.021

### std.prism.geometry.068 — Keep classic shadow casters until GPU seed admission succeeds

- Evidence: the shadow CPU filter excludes a caster using
  the camera seed mask. The shadow GPU path later rejects it
  if its uploaded classic level count differs from the new
  stream header. The ordinary GPU shadow buckets also exclude
  primitives with classic LODs, leaving no caster even while
  the old indexed levels are still drawable.
- Next: install a warm header with a different level count
  on a static paged caster and hold the first replacement
  delivery. Force the shadow to redraw and compare GPU shadow
  culling with CPU culling. Transfer caster ownership only
  once the shadow seed path accepts it.
- Done when: the caster keeps its shadow through the header
  transition and a ready seed takes over without a second
  draw for that view.
- Related: std.prism.geometry.021, std.prism.streaming.081

### std.prism.geometry.069 — Apply per-view shadow depth bias to mesh pipelines

- Evidence: mesh caster pipelines bake the current depth and
  slope bias but share a renderer-wide cache indexed by
  shader key. `refreshShadowBias` rebuilds the vertex shadow
  cache and redraws pages. Both paged shadow routes can still
  draw with the bias baked on their first mesh compilation.
- Next: render a paged caster near a receiver with two
  distinct biases, both by changing one view and by alternating
  two views. Compare the mesh and indexed depth results.
  Key mesh shadow pipeline reuse on the required bias state.
- Done when: each redraw uses its view's bias, stable settings
  reuse their pipelines and camera mesh variants stay warm.
- Related: std.prism.geometry.006, std.prism.shadows.006

### std.prism.geometry.070 — Declare view texture reads before software visibility rasterization

- Evidence: the masked software visibility raster samples
  the base color binding in the material table. A substituted
  view texture enters the graph as a color target, but the
  compute raster does not declare it as an input. The first
  declared read can belong to the subsequent hardware pass.
- Next: use a freshly rendered target as the base color of a
  small masked triangle on the software path. Disable earlier
  consumers of that target, compare with hardware visibility
  and check Vulkan layout and ordering at both raster phases.
- Done when: both compute phases sample a transitioned target
  after its producer and match the hardware mask coverage.
- Related: std.prism.geometry.001, std.prism.shaders.059

### std.prism.geometry.071 — Recompute only skins affected by a local world refresh

- Evidence: `RenderWorld.refresh` updates the requested
  subtrees, then recomputes all extracted skin poses and
  bounds. Editing an unrelated light still evaluates every
  joint even when the change log emits no deformation data.
- Next: refresh a light outside the dependencies of a scene
  with many skins. Count joint evaluations and track the skin
  nodes affected by changed transforms and weights. Include
  an external joint driving a skin outside the edited subtree.
- Done when: unrelated skins do no pose or bounds work, and
  dependent skins and their placements still update.
- Related: std.prism.025, std.prism.geometry.033

### std.prism.geometry.072 — Evaluate one skin pose for all placements of a rig node

- Evidence: the rig records one mesh entry per placement.
  Animation reevaluates inverse transforms, joint poses and
  local bounds for each live entry, although entries sharing
  a node use the same local pose and weights.
- Next: animate a skinned node with many placements and count
  pose and bounds evaluations. Reuse the local result for the
  live placements and check distinct placement transforms and
  one removed placement.
- Done when: joint evaluation scales with deformed nodes,
  each live placement keeps its own transform and all palettes
  and world bounds match the original evaluation.
- Related: std.prism.025, std.prism.geometry.071

### std.prism.geometry.074 — Preserve cooked HLOD alignment when changing the grid origin

- Evidence: a cooked proxy has its children's relative offsets
  baked using the grid width at cook time. Changing the width
  after mounting moves the grid placements but does not update
  those offsets, so proxy and detail no longer cover the same area.
- Next: mount a proxy built from adjacent 16-meter cells, change the
  grid width to 32 meters and switch to its children. Treat the cook
  width as an invariant for attached HLODs or require their rebuild.
- Done when: changing the origin at the same width preserves
  alignment and the controller cannot present mismatched widths.
- Related: std.prism.geometry.043, std.prism.streaming.078

### std.prism.geometry.075 — Recompute cluster residency only for hierarchies with changed pages

- Evidence: publication or eviction of one page sets a renderer-wide
  dirty bit. The next GPU cut walks all hierarchies and their pages,
  rebuilds placement records and propagates group residency even
  though the table upload already knows which meshes changed.
- Next: profile a large stable catalog while publishing or evicting
  one page per frame. Mark the changed hierarchies at mutation time
  and preserve a full refresh for rebuilt tables.
- Done when: a local page change visits only its affected hierarchy
  and both page retirement and publication update the GPU words.
- Related: std.prism.geometry.006, std.prism.streaming.116

### std.prism.geometry.076 — Reuse cluster topology as new mesh headers arrive

- Evidence: installing a hierarchy advances the cluster revision.
  The next GPU cut rebuilds the catalog's topology and index bounds
  for every previously prepared hierarchy before the new one can draw.
  Staggered cold headers repeat this work on successive frames.
- Next: deliver one of several equivalent-cost headers per frame.
  Measure repeated topology and bound construction, then retain
  per-hierarchy results and prepare new ones off the frame thread.
- Done when: an added hierarchy does not rebuild unchanged topology
  and the GPU's addressing and cut results match a full rebuild.
- Related: std.prism.geometry.006, std.prism.geometry.075

### std.prism.geometry.078 — Keep cluster cut buffer descriptors within the storage range limit

- Evidence: cluster view, output and visibility buffers grow by
  fifty percent and expose the entire allocation through their
  storage descriptors. A 96 MiB cut can consequently declare a
  144 MiB range on a device with a 128 MiB limit, although the
  data needed for this frame fits.
- Next: exercise each growth path with a test storage range limit.
  Bound the descriptor for a fitting cut and select a segmented or
  classic path before a cut whose working data exceeds the limit.
- Done when: fitting cuts keep their full data and no path issues
  a descriptor beyond the device's supported range.
- Related: std.prism.geometry.001, std.prism.geometry.055

### std.prism.geometry.080 — Render legal planar meshes under an axis-collapsing transform

- Evidence: a transform with scale (1, 1, 0) on an XY mesh keeps
  triangle area but makes the matrix singular. Placement inverts
  that matrix and can assert. Paged cone tests also assume an inverse.
- Next: compare indexed and paged drawing of a plane as animation
  takes its perpendicular scale through zero. Choose a defined
  normal transform for surviving triangles and skip inverse-based
  culling proofs when the transform cannot be inverted.
- Done when: surviving triangles still draw with finite shading
  across the zero scale and fully collapsed geometry remains safe.
- Related: std.prism.geometry.026, std.prism.geometry.057

### std.prism.geometry.081 — Keep cluster bounds conservative at large world coordinates

- Evidence: cluster frustum tests compose model and view-projection
  matrices before transforming local bounds. The raster shaders
  round the world position first. At a large shared camera and mesh
  offset, that rounding can put a rasterized triangle inside the
  frustum even though the composed bounds reject its entire cluster.
- Next: use an X offset of 2^20, clip W of 1/32 and local X
  coordinates of 3/64, 5/64 and 3/64. Compare classic and paged
  coverage of the same triangle without occlusion. Add a classic
  GPU occlusion case whose rounded center and extent miss a vertex.
- Done when: both cluster and GPU occlusion bounds enclose the
  positions the raster draws, with equivalent results near the origin.
- Related: std.prism.geometry.026, std.prism.geometry.043

### std.prism.geometry.082 — Fetch masked UVs directly from packed cluster pages

- Evidence: `visibilityCornerTexCoord` calls the full
  `clusterPageVertex` decoder for each corner of a masked
  paged triangle, after the software rasterizer has already
  classified its positions. Only UV0 survives, but its offset
  still comes through the position and optional tangent layout
  in that decoder. The masked hardware tail uses the same helper.
- Next: derive the UV offset from the packed header's position,
  normal and optional tangent widths. Compare native
  instructions, buffer loads and timings against the compiler's
  current dead-code elimination, using pages with and without
  tangents in the software rasterizer and hardware tail.
- Done when: both paths keep the same UVs and cutout coverage
  and the dedicated access reduces measured shader work.
- Related: std.prism.shaders.059

### std.prism.geometry.083 — Keep a classic draw while the paged pipeline cooks

- Evidence: a newly resident root can take a drawable classic
  primitive out of the CPU list before the paged material's
  pipeline is ready. GPU seeding can then produce only a
  measurement without a classic fallback. With CPU cut
  selection, `expandClusterDraws` replaces the classic item
  with paged items that draw preparation drops when their
  pipelines are still pending. No root eviction is necessary.
- Next: draw a classic mesh, publish its cluster root and hold
  the required paged pipeline pending with the classic pipeline
  ready. Repeat with GPU and CPU cut selection. Keep the
  classic draw until all passes needed by the paged replacement
  can submit.
- Done when: coverage stays continuous on both routes and the
  paged draw takes over without waiting for compilation on the
  frame thread.
- Related: std.prism.geometry.021, std.prism.streaming.147

### std.prism.geometry.084 — Keep the outgoing HLOD draw until transition pipelines are ready

- Evidence: `WorldStreaming.canFade` checks resource residency.
  Applying the fade immediately makes both sides use material
  variants with `LevelFadeBit`. An outgoing classic
  primitive with no mesh levels can already draw but lack
  this variant. Its neutral material key keeps the fade bit,
  so draw preparation can drop both sides while their
  pipelines cook even though the geometry remains resident.
  An immediate switch similarly hides the outgoing side before
  checking an incoming material variant that is still pending.
- Next: hold only the fade pipelines pending and request a
  transition between coincident surfaces already drawn without
  fading. Repeat with zero duration and an incoming primitive
  whose normal layout selects a different pending pipeline.
  Keep the outgoing side fully visible until the replacement
  can actually draw.
- Done when: the first frame of either transition retains
  coverage and the usual reversible fade or immediate switch
  completes once ready, with no synchronous pipeline build.
- Related: std.prism.streaming.065, std.prism.streaming.147

### std.prism.geometry.085 — Adopt prepared instance culling in resident view batches

- Evidence: deferred Vulkan views require `instanceCullReady`
  before using GPU instance culling. The single-view path
  services adoption even without streamed assets or traced
  work. `renderViews` only services those two conditions,
  so an otherwise resident unlit batch can stay on the CPU
  after its culling pipelines finish.
- Next: render two persistent views of an eagerly uploaded
  scene with deferred material pipelines and GPU culling
  requested. Hold and release the culling pipeline build.
  Use the same nonblocking adoption before the batch chooses
  its culling mode.
- Done when: the batch adopts GPU culling when ready, retains
  the CPU path until then, and mixed views keep their own
  culling choices.

### std.prism.geometry.086 — Match the seeded and CPU shadow cuts on Windows

- Evidence: on Windows Release, the rippled grid in
  `tests/cases/integration/clustershadows.swg` fails its pixel
  comparison between seeded shadow casters and CPU cuts.
  Reproduced on `c8dd66fdb7` with Vulkan validation and again
  while testing the independent residency publication fallback.
  Both paths submit casters and the seeded path reports no overflow.
- Next: compare per-view caster levels and cluster draws at the
  same settled camera pose, then compare the depth of the shadow
  maps before shading.
- Done when: both paths keep the expected casters and render
  the same shadowed pixels in the fixture.

### std.prism.geometry.087 — Keep a reflected instance drawable when its winding changes

- Evidence: changing an instance's transform to a reflection
  selects a different raster winding. The CPU draw preparation
  and GPU culling buckets both skip the object if the matching
  depth or shading variant is pending. The prewarm for streamed
  base materials only requests the normal winding, so an
  already visible object can lose its silhouette immediately.
- Next: draw a symmetric opaque quad, then reflect its
  transform without moving its projected bounds. Keep only the
  reflected variants pending. Prepare a drawable variant for
  the new winding before use or use compatible dynamic raster
  state, without changing which faces are culled.
- Done when: both CPU and GPU culling routes preserve the
  silhouette through the change without blocking the frame.
- Related: std.prism.shaders.082

### std.prism.geometry.088 — Keep exposed LOD coverage when a finer level arrives during a fade

- Evidence: `LevelFades.advance` immediately replaces the
  incoming level with a newly resident finer one and keeps the
  accumulated dither share. A native Release test using levels
  with 2, 1.2 and 0.6 pixels of error advanced halfway from the
  first to the second. Publishing the third with zero progress
  for that frame reassigned the already open half of the pixels
  to the third level. Geometry visible only in the second level
  can disappear within that portion in a single frame.
- Next: give the middle level a distinguishable silhouette in
  a three-level test. Preserve the exposed middle level until
  its contribution can transition, exercising a steady camera
  and the existing large-error escape.
- Done when: a normal finer-level delivery does not replace
  an already exposed share all at once.
- Related: std.prism.geometry.053
