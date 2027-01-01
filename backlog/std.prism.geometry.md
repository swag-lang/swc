# Prism virtualized geometry

GPU-driven geometry, cluster and instance culling, visibility rasterization, hierarchical LOD and distant proxies.

[Prism backlog](std.prism.md)

### std.prism.geometry.001 — Render large scenes from the GPU

- Tags: #feature #optim #gpu #rendering #3d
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
  indexed draw takes the corner address (word of the page shifted by 10 bits) as its vertex
  offset, and the vertex, mesh, software raster, hardware tail and resolve stages decode the page.
  The pool widens the indices of each page to 16 bits (at most 580 bytes a cluster, counted in the
  memory budget) and the draw binds the chunk as its index buffer, so the hardware shades a vertex
  its triangles share once. On Intel Arc, `High` then draws the G-buffer of the Bistro exterior in
  motion in 4.0 ms against 5.7 through the task and mesh stages, which stay for the shadow casters
  (`shadowMeshShaders`). `ClusterLevel.merge` decodes on the
  CPU and welds the vertices clusters share, so merged levels no longer repeat border vertices.
  Bytes per triangle against float vertices and 32-bit indices: waves 8.8 against 46.2, turned
  piece 13.3 against 51.2, turned piece with tangents, a second coordinate set and colors 42.8
  against 85.9 (`renderer.clusterpages.swg`). A cold close view of the waves reads 160,736 bytes
  against 829,304. `integration/clusterpages.swg` decodes the same pages on the CPU device and
  Vulkan. Sharing vertices between the clusters of a page does not arise while each cluster is
  its own resource.
- Outcome: Camera cluster buckets reserve indirect commands and slots for the resident pages
  of their mesh in each chunk. The gate can further bound the reservation. In a native waves
  replay with 16 unrelated chunks, the cut uses 259,136 bytes instead of 30,197,576 and draws
  the same pixels. Unrelated chunks add only their bucket table entries and counters.
  This also bounds shadow buckets for CPU-queued and seeded casters by their resident pages.
  A shared opaque run sums the per-chunk bound of each contributing primitive. The shadow
  replay keeps CPU cascade depths exactly with no draw storage in 16 unrelated chunks.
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
  shadow casters and deformed instances on the GPU and test clusters against the depth pyramid. Count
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
  (`ShaderSources.task`, `mesh`) and `drawMeshTasks`, `drawMeshTasksIndirect`,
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

- Tags: #feature #validate #gpu #rendering #3d #streaming
- Next: establish the repeatable flight in std.prism.validation.020. Run a one-metre
  lattice across independently mounted regions, from panorama to ground and back.
  First isolate paint loss, scatter contact, frame joins and visible tile priority.
  Then compare adaptive patches and paged paint under the same budgets.
- Evidence: the [terrain fixtures](../bench/render-benchmark/terrain/README.md) cover a
  16,384 m square at 8 m spacing, 128 m ground crops at 12.5 cm and a two-region flight
  at 1 m. The existing four-layer palette uses painted vertex weights.
- Done when: the long hardware traversal meets declared frame and residency budgets as
  coverage grows. Record worst visible error, transition continuity and agreement of
  camera, shadow and traced surfaces within the declared proxy tolerance.
- Related: std.prism.validation.020, std.prism.validation.021, std.prism.geometry.096,
  std.prism.geometry.097, std.prism.geometry.099, std.prism.materials.024,
  std.prism.streaming.161, std.prism.geometry.001, std.prism.shadows.001,
  std.prism.gi.001, std.prism.streaming.001

### std.prism.geometry.003 — Draw distant scenery through hierarchical proxies and impostors

- Tags: #feature #memory #gpu #rendering #3d #streaming
- Evidence: the [forest horizon benchmark](../bench/render-benchmark/jungle/README.md#travel-through-the-full-forest-cut)
  traverses the 3,072 m adaptive canopy hierarchy. Nearby tiles stream the same scatter placements
  as impostors or wind-responsive geometry. It checks the complete cut while fading individual
  tiles, refreshing directions and retiring the foreground at the horizon. Streamed impostors
  use albedo and normal atlas mips and a depth mesh for relighting and wind-responsive shadows.
- Evidence: a [61-frame backlit crown sweep](../bench/render-benchmark/jungle/README.md#bake-and-check-mesh-impostors)
  compares nearest view, the 0.16 s cell fade and angle-weighted dithering of adjacent relit
  depth meshes. The timed fade reduced peak silhouette step error from 0.501 to 0.472 and
  held mean silhouette overlap at 0.610. Angle weighting reduced peak error to 0.456 while
  lowering mean overlap to 0.582 and drawing both views on 59 frames instead of nine.
- Next: test depth-aware interpolation on the same poses and at the geometry handoff. Compare
  reprojected image error, hardware GPU time and peak atlas bytes during overlap. Measure
  ground-shadow error with light-facing selection under a low sun.
- Done when: the horizon of a streamed world shows its distant cells with no visible hole or
  popping as the camera crosses cell boundaries, within a fixed memory and draw budget.
- Related: std.prism.geometry.001, std.prism.streaming.001, std.prism.validation.019

### std.prism.geometry.004 — Find the intermittent crash of the parallel culling stress test

- Tags: #bug #crash #flaky #investigate #concurrency #3d
- Evidence: one Linux Release run segfaulted in `tests/cases/stress/culling.swg` while a Vulkan
  capture loaded every core. Saturating all CPU cores separately did not reproduce it in either
  Release or Release with runtime safety guards.
- Next: repeat concurrently with a native Vulkan frame capture and keep the first failing
  worker stack, with the view, slot range, and batch it was culling.
- Done when: the cause is fixed and the stress test passes a hundred times in a row alongside
  the capture workload.

### std.prism.geometry.006 — Traverse the cluster hierarchies on the GPU in proportion to what is visible

- Tags: #optim #gpu #rendering #3d #streaming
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
- Outcome: when seeded shadow views exhaust their seed room, the classic fallback
  reads its level from the cut table and its transform from the draw table. The
  flat and tree shader tests verify that regular shadows draw the finest resident
  level and virtual shadows can use their coarser allowed level, in separate
  indirect lists. The old fallback read past the cut descriptor.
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
- Related: std.prism.geometry.001, std.prism.shadows.005

### std.prism.geometry.007 — Cull instances and cluster groups hierarchically

- Tags: #optim #gpu #rendering #3d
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
  CPU-written camera views, not the bounds. For second-phase run capacity, settle behind an
  occluder until the camera room contracts, then remove the occluder at a fixed camera with a
  drawable classic level. Check the very first uncovered frame with less room than its new cut.
- Done when: an occluded hierarchy visits only its root groups in every camera view, and a grid of
  instances in any slot order costs the work of its visible nodes, with the pixels of today's cut.
  Newly uncovered groups keep coverage in that first frame when the gated cut cannot fit.
- Related: std.prism.geometry.006

### std.prism.geometry.008 — Give the visibility buffer room for every visible triangle

- Tags: #feature #optim #gpu #rendering #3d
- Evidence: visibility identifiers hold 31 bits (`visibilitybuffer.swg`); a frame past that limit
  falls back to the per-draw path (std.prism.geometry.006).
- Next: measure when a dense scene reaches the limit, then widen the identifier (64-bit payload
  with depth) or page the identifiers by bucket.
  Isolate the earlier classic admission guard in refreshCullEligibility. With visibility
  enabled and one million slots, vary the maximum eligible primitive count from 536 to
  537 (twice the product crosses 2^30). Hold the visible set fixed and partition the
  outlier before comparing compact IDs with the current global fallback.
- Done when: a scene past today's limit stays on the visibility buffer with the same pixels.
  Record path, peak ID storage and CPU preparation on both sides of each boundary.
  Require unambiguous IDs for both phases and no unrelated bucket lost to the outlier.
- Related: std.prism.geometry.006

### std.prism.geometry.009 — Explain the pixel a paged frame draws apart from its synchronous upload

- Tags: #bug #investigate #gpu #rendering #3d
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

### std.prism.geometry.018 — Measure hierarchy rebuild cost after intact leaves move

- Tags: #optim #gpu #3d
- Progress: The refit checks the area of interior bounds, weighted by child count, in addition
  to leaf area. Exchanging two intact 64-slot leaves in a tree of 8,192 slots reduces the
  empty middle camera's node tests from 130 to 2 on Lavapipe. The visible camera agrees
  with flat GPU culling. Small clustered edits and reuse inside one leaf keep the topology.
- Next: Measure refit and rebuild times across repeated leaf exchanges and ordinary clustered
  motion. Include the frame that publishes a background rebuild in the large-world case.
- Related: std.prism.geometry.007

### std.prism.geometry.021 — Verify eviction of a seeded cluster root across overlapping frames

- Tags: #bug #robustness #gpu #rendering #3d #streaming
- Evidence: a camera seed set can outlive a root page and exclude an instance from the CPU
  lists. Camera draw preparation restores the classic draw, and the shadow plan checks
  the current root before excluding CPU casters.
- Progress: The Vulkan fixture retires a previously seeded grid while retaining its classic
  geometry. The next frame reads the old seed. With replacement pages held, the camera image
  and all four shadow cascades match the synchronous classic draws. The GPU resumes seeding
  its casters after the pages return and again matches the CPU cut's cascade depths.
- Progress: Two pending Vulkan reads recover the original packed root bytes across retirement.
  Both named cameras then draw the classic mesh and match the CPU's images and cascade depths.
- Next: Repeat with two complete frames in flight and a second view holding the old seed.
  Capture camera depth at the transition and delay the replacement children independently.
- Related: std.prism.geometry.006, std.prism.streaming.014

### std.prism.geometry.026 — Reuse the local view vector for cluster cone tests

- Tags: #optim #validate #3d
- Evidence: setup now transforms the local view once per eligible
  view. On Windows the cone fixture omits seven of fourteen
  visible clusters with identical CPU and GPU pixels.
- Next: time setup and emit together on dense single-sided geometry.
  Include reflected, sheared and orthographic controls.
- Done when: culling and draw output match for perspective,
  orthographic, reflected and sheared instances, with a measured
  reduction in the cone test work.
- Related: std.prism.geometry.006

### std.prism.geometry.028 — Preserve small source triangles on the cluster grid

- Tags: #test #validate #rendering #3d #streaming
- Next: Cook a radius-512 primitive with an isolated 0.0001-unit triangle at the origin.
  Force a second triangle across a shared page boundary. Exercise both a successful
  precision retry and exact position storage. Reload the pack, reconstruct the classic
  level and compare both draws with the original unquantized source at close range.
- Evidence: A 0.00048828125 step collapses the isolated triangle. In clusterpage.swg,
  preserveTopology already retries finer grids and can select exactPositions. Check the
  encoded result before attributing any remaining loss to the initial grid.
- Done when: A regression checks vertex separation, winding, identical decoded shared
  positions and raster coverage on both paths. Record the page size cost of exact storage.
- Related: std.prism.geometry.009, std.prism.geometry.043

### std.prism.geometry.035 — Pick with the LOD of the requested presented frame

- Tags: #bug #rendering #api #3d #streaming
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

### std.prism.geometry.043 — Preserve small HLOD triangles across distant cell offsets

- Tags: #bug #rendering #3d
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

### std.prism.geometry.047 — Dispatch late cluster tests for the emitted cut

- Tags: #optim #gpu #3d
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
  For 16 emitted tests require one 64-lane group instead of 256. Check zero,
  63, 64, 65 and saturated counts with a stale nonzero argument from the prior frame.
  Validate the compute-write to indirect-read dependency without CPU readback.
- Related: std.prism.geometry.006, std.prism.geometry.007

### std.prism.geometry.048 — Gather the first occlusion depth footprint at once

- Tags: #optim #gpu #3d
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

### std.prism.geometry.051 — Check surface deviation when cooking HLOD and cluster levels

- Tags: #bug #conformance #rendering #3d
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
  Sample both source-to-reduced and reduced-to-source distances across faces and
  edges. Include a thin silhouette, a hard normal split and a UV seam. Compare maximum
  and p99 deviation with the stored error and project both through a sheared placement.
- Done when: the HLOD respects the geometric limit in the
  fixture and the cluster's error represents the deviation
  used for its projected cut.
- Related: std.prism.geometry.003, std.prism.geometry.006

### std.prism.geometry.074 — Preserve cooked HLOD alignment when changing the grid origin

- Tags: #bug #rendering #3d #streaming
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

### std.prism.geometry.076 — Reuse cluster topology as new mesh headers arrive

- Tags: #optim #gpu #3d #streaming
- Next: Preserve unchanged ranges when the mesh catalog grows or its header layout
  moves. Measure staggered world imports across catalog-size changes.
- Evidence: Header workers prepare index bounds once. In a fixed-size catalog,
  filling an empty header writes the new topology and residency only. When the
  buffers must grow on Vulkan, it copies the existing prefixes on the GPU and
  keeps their offsets. Catalog-size changes still repack the shared tables.
- Done when: an added hierarchy does not rebuild unchanged topology
  and the GPU's addressing and cut results match a full rebuild.
- Related: std.prism.geometry.006

### std.prism.geometry.081 — Keep cluster bounds conservative at large world coordinates

- Tags: #bug #gpu #rendering #3d
- Evidence: cluster frustum tests compose model and view-projection
  matrices before transforming local bounds. The raster shaders
  round the world position first. At a large shared camera and mesh
  offset, that rounding can put a rasterized triangle inside the
  frustum even though the composed bounds reject its entire cluster.
- Progress: The CPU and seeded GPU cuts include a bound on the rounding of placement
  and projection in their local frustum planes. At X = ±2^20 the classic raster path
  covers 224 pixels and both cluster paths retain the triangle. The Vulkan replay uses
  a sheared placement and a reflected placement, with an excluded control at the origin.
- Next: Compare packed page raster coverage with the classic raster path at the
  frustum edge. Classic two-phase occlusion has a perspective regression at the
  same offsets, recovering visible pixels after an occluder moves.
- Done when: both cluster and GPU occlusion bounds enclose the
  positions the raster draws, with equivalent results near the origin.
  Repeat across a camera-origin shift with mirrored and sheared transforms.
  Compare culling on and off at both frustum and occluder edges. Save clip coordinates
  and the rejected bound for any pixel missing from the enabled path.
- Related: std.prism.geometry.026, std.prism.geometry.043

### std.prism.geometry.082 — Fetch masked UVs directly from packed cluster pages

- Tags: #optim #gpu #3d #streaming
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

### std.prism.geometry.084 — Keep the outgoing HLOD draw until transition pipelines are ready

- Tags: #bug #rendering #3d #streaming
- Progress: Before enabling a fade, WorldStreaming checks the current camera pipelines on
  both sides. A switch or completed fade checks the camera pipelines of the retained side.
  The outgoing side stays fully visible while the required variants cook. A pending CPU
  frame defers the checks until its preparation jobs finish.
- Validation: A Vulkan software fixture holds the fade shading and depth pipelines. The
  camera matches the settled proxy pixel for pixel while the fade waits, and the fade
  completes after publication. A zero-duration switch to a masked mesh keeps the same
  coverage while its normal variants are held, then selects the replacement once ready.
- Next: Verify simultaneous views with different sample counts, visibility paths and shadow
  settings, and a settings change on the frame that starts the transition.
- Related: std.prism.streaming.147

### std.prism.geometry.085 — Cull streamed single-level prototypes on the GPU

- Tags: #optim #gpu #3d #streaming
- Evidence: a `prismscatter` camera pass over deferred cubes used the classic path
  after the mesh arrived. On Lavapipe, one million dense draw records also exceed
  the 128 MiB storage binding limit.
- Progress: standalone whole meshes and cooks below the first simplification
  threshold keep their indexed camera eligibility through streaming. Cold
  prototypes contribute GPU demand. The resident 512-instance test matches the
  CPU's pixels for both windings, through visibility resolve, eviction and reload.
  In two 600,000-cube replays per build on Lavapipe, CPU frame medians moved from
  51–93 ms to 25–47 ms with identical placement hashes. GPU frame medians were
  103–107 ms before and 106–108 ms after.
- Next: admit larger prototypes that produce one level only after cooking.
  Keep genuinely multilevel and transparent prototypes as controls. Compare
  deferred and immediate loads with a redrawn cascade.
- Done when: the same field streams in and out with the same pixels, and the CPU does
  not prepare a classic draw for each visible placement of its resident fixed level.
- Related: std.prism.geometry.007, std.prism.geometry.105,
  std.prism.streaming.001, std.prism.validation.019

### std.prism.geometry.094 — Render dense grass from resident patches

- Tags: #feature #optim #memory #gpu #rendering #3d #streaming
- Next: compare individual placements with seeded patches of 64 blades on the same ground.
  Generate visible detail on the GPU, compact by projected size and feed indirect draws
  without host readback. Thin distant blades progressively and budget shadow density separately.
- Evidence: one square kilometre at 100 blades per square metre takes 6.33 GiB in raw
  68-byte placement records alone if every blade gets its own transform.
- Done when: a traversal of that virtual field keeps memory proportional to resident patches,
  reports blade, fragment and shadow costs per distance band, and preserves ground coverage
  across patch edges, wind animation and origin shifts. Compare frame times and silhouettes
  with the individual baseline on a smaller identical window.
- Related: std.prism.materials.009, std.prism.validation.019

### std.prism.geometry.096 — Prioritize terrain detail in the camera's field of view

- Tags: #optim #gpu #rendering #3d #streaming
- Next: compare the viewport-weighted ranking, distance ranking and a velocity lead on the
  same constrained route. Log projected error, visibility, request bytes and recoveries
  after a rapid turn. Check the quality of offscreen shadow casters.
- Evidence: the 160 by 90 CPU descent ends with 1,889 detailed placements with viewport
  weighting and 3,327 with distance ranking. The cuts also differ in impostor count. Check
  which visible placements differ and how much of the difference comes from load timing.
- Done when: at equal tile and request caps, visible p95 error improves on a constrained
  flight without holes, missing casters or longer recovery after a 180° turn. Check edge
  pixels against the finest surface, including orthographic views and negative origins.
- Related: std.prism.geometry.002, std.prism.validation.020, std.prism.shadows.001

### std.prism.geometry.097 — Avoid unnecessary frame joins for settled terrain

- Tags: #optim #investigate #concurrency #gpu #3d #streaming
- Next: profile TerrainRefinement and TerrainMorph during flight, reversal, and a
  stationary camera at the geometry budget. Count pending slots, completed tickets,
  published buffers and actual waits. Separate CPU job joins from GPU dependencies.
- Progress: an interactive renderer prepares the geomorph pipeline in the background when
  the terrain controller opens. The current cut stays in place until the pipeline is ready;
  the synchronous path remains for devices without background adoption. Measure the effect
  on the first complete view and on transitions in a hardware flight.
- Evidence: a 60-frame terrain flight on Vulkan llvmpipe with cold shader and driver caches
  and reused terrain packs recorded two blocking shader compilations while the first near-field
  refinement was requested. Preparing the two
  refinement pipelines in the background removed those blocking compiles from a second flight;
  streaming choices differed, so the pair does not establish a timing gain. Both runs reported
  one initial frame with zero drawn triangles. Hardware and full-coverage comparisons remain.
- Fixed: refinement and morph poll their device ticket before joining the renderer.
  Patch slots held by retirement also leave a settled frame in flight. Once the frame
  publishes its geometry usage, refinement skips the join if every new patch exceeds
  the budget and existing patches need no work. The delayed frame regression dropped
  from 2.0 s to single-digit microseconds on the recording and Vulkan software devices.
  Raising the budget admits the same request at factor two after the frame joins.
- Progress: an upgrade from a settled factor-two patch uses the same replacement budget
  calculation before and after the frame join. Four paired 100-sample recording-device replays
  held the reader for up to 15 ms. A budget-denied factor-four upgrade went from 400 joins to
  zero. Its admission p95 fell from 16.8–29.0 ms to at most 1 µs and its p99 from 30.5–37.5 ms
  to at most 1 µs. The off and unchanged-factor controls kept zero joins. Raising the budget
  let the upgrade reach factor four.
- Done when: quantify p95 and p99 waits during flight, reversal and active morphing.
  Verify camera, depth and shadow agreement under delayed completion and cancellation.
- Related: std.prism.geometry.098, std.prism.validation.020

### std.prism.geometry.098 — Adapt near terrain subdivision to projected relief

- Tags: #optim #memory #gpu #rendering #3d #streaming
- Next: measure native Vulkan GPU time during repeated upgrades and retreats under
  shared geometry pressure.
- Evidence: the default policy ranks by projected relief and cooked height span, uses
  15% hysteresis and returns to the streamed tile before changing factors. Relief
  below half a pixel stays on the base terrain.
  [The native regression](../std/modules/prism/tests/cases/functional/terrain.adaptive.swg)
  exercises a budget-blocked upgrade, unchanged coverage and charging retiring buffers
  to both the mesh budget and the patch limit. Six 32-quad tiles with cached heights
  need 3.47 MiB at factor two versus 13.40 MiB at four (50,688 versus 198,144 triangles).
  The flight geometry budget is 28 MiB and the timing run samples patch residency.
  On the same 40-frame SoftGpu descent, a 2 px threshold lowered peak patch bytes
  from 13.40 to 6.78 MiB and peak patch triangles from 198,144 to 99,840.
  [Flight comparison](../bench/render-benchmark/terrain/README.md#measure-streaming-in-flight)
  On a four-region test cut, the adaptive schedule draws 1,408 triangles versus
  2,176 for the fixed cut. The matched camera and shadow projections preserve
  interior coverage outside a two-pixel boundary band. Interior shadow depths
  agree within 35 cm of light-space distance.
- Done when: reduce peak patch bytes or GPU p95 against fixed factor four at matched
  silhouette and shadow tolerances. Include retiring allocations, repeated threshold
  crossings and budget exhaustion. No missing coverage or oscillation at a stationary eye.
- Related: std.prism.geometry.097, std.prism.geometry.100, std.prism.validation.020

### std.prism.geometry.099 — Keep scatter anchors on the refined terrain surface

- Tags: #feature #test #gpu #rendering #3d #streaming
- Next: measure mesh and impostor contact by object size along the route, including
  directional impostor selection at a cell edge while the cut hands off.
- Evidence: a fully refined flight patch can add 14 cm even with zero cooked error.
  Scatter cells can now sample the finest patch's published relief at their anchors.
  A painted fixture with a 20 cm displacement checks the vertical position of both
  streamed representations through a handoff, reversal, patch removal and a grid rebase.
  Scatter follows the current base triangles as a patch leaves the cut. The
  [morph regression](../std/modules/prism/tests/cases/functional/terrain.morph.swg)
  checks against the published child mesh through a reversal and both endpoints.
  The coarse surface also anchors scatter on a device without compute.
  A native fixture moved 1,000 placements in 97–137 µs per changing step, excluding
  terrain publication. The 40-frame CPU descent with coarse anchors measured a
  median of 0.763 ms and p95 of 3.022 ms for the full scatter update.
  [Anchor measurement](../bench/render-benchmark/terrain/README.md#align-ground-cover-to-relief)
  On an RTX 4050 120-step flight at `74e4cf978d`, the slowest scatter handoff took 15.47 ms,
  of which one transition and retirement for a cell of 240 placements took 14.61 ms. The frame
  recorded no shader compiles, blocking compiles, pipeline waits or variant misses, but swapped
  20 cooked pipelines. A later trace at `bc268dcaf8` on the same RTX attributed 8.11 ms of an
  8.12 ms pipeline check to resolving or requesting variants for 31 primitives, 2 µs to their
  final readiness checks and zero measured time to publication. Tracing adds overhead; these
  are separate unpaced samples. Identify cache hits and creations, and spread new requests while
  preserving the outgoing proxy until its replacement is ready.
- Progress: cell detail transitions accept an optional shared activation-time budget for
  requesting camera variants over successive calls. The outgoing coverage stays in place until
  the complete readiness check passes; one request or a changed setting can exceed the soft
  budget. The terrain flight can opt in with `SWAG_PRISM_TERRAIN_BUDGET_PIPELINES=1`, and the
  `prism.world.cell.detail.advance` command reports completion, visibility and remaining time.
  The cursor adds two u32 fields, a u8 and a bool per registered cell, before alignment. Functional
  tests cover command validation and target isolation; a Vulkan validation test checks a zero
  budget, progress with a positive budget, held pipelines and a completed fade without losing the
  proxy. On RTX 4050 at `a84e407926`, 192x120, one warm-up and five alternating runs per
  configuration gave handoff maxima of 10.33/12.78/10.65/8.61/9.74 ms without the budget
  (median 10.33 ms), and 4.16/4.56/5.56/4.25/4.39 ms with it (median 4.39 ms). Total handoff
  time remained similar. Eligible-cell waiting summed over the steps went from two to six, with
  a maximum of two in either mode; the last step had no eligible or covered cells, so it does not
  establish final coverage. This is not a full-frame or FPS measurement. In separate traced
  runs, one cell's 20 new renderer cache entries were requested in one 9.51 ms check without
  the budget and across three checks of 4.08, 1.90 and 1.86 ms with it; tracing adds overhead.
  A separate repeat of five flights per mode exited successfully with zero frames reported
  without any geometry or shadow casters. These global counters do not prove per-cell pixel
  coverage, and the original timing logs had been overwritten before their coverage was recorded.
- Done when: record and enforce vertical tolerances per object size throughout the route.
  Verify mesh and impostor contact at cell edges and position continuity during handoff.
- Related: std.prism.materials.026, std.prism.validation.021

### std.prism.geometry.100 — Keep relief continuous across terrain patch edges

- Tags: #test #investigate #gpu #rendering #3d
- Next: light four adjacent patches at grazing incidence and sweep the shared corner
  across region boundaries and morph phases. Compare screen coverage and shadow profiles
  with a continuous reference. Visualize skirts and the band where relief fades.
- Evidence: [terrainEdgeWeight](../std/modules/prism/src/renderer/terrain/shaders/terraintessellation.swg)
  measures its fade in the source lattice, independent of the subdivision factor.
  With 1 m source spacing, the material relief starts at 25 cm and reaches full
  weight at 1 m. The compute regression matches heights at common factor-two and
  factor-four sample locations for procedural relief and a constant material height.
  [The four-region regression](../std/modules/prism/tests/cases/functional/terrain.seam.swg)
  checks camera coverage and the depth atlas at grazing incidence with a constant
  height map. Check for a visible grid with nonuniform material heights and through
  the transition.
- Evidence: the height fade added an artificial slope to layered terrain normals near
  every tile border. The vertex pass now subtracts that contribution from shading.
  In a four-by-four tile scene lit by a low sun, the flat, constant-height control
  shifts from 14.35 red levels of mean error against the unrefined image to zero
  in the central crop. The terrain seam and anchor tests retain their coverage and
  displacement checks. At 960 × 540 on lavapipe with shadow maps disabled, 64 timed
  moving frames per variant measured 50.43 to 49.95 ms median GPU time. The near
  frames with active patches in a separate approach and retreat took 52.85 to
  53.26 ms median elapsed time through queue completion.
  The material height cache now keeps the raw samples for shading. Three-sample
  derivatives keep the material slope at the edge, while positions and scatter
  anchors use the same displacement fade. The edge regression keeps the pinned
  heights, camera coverage and shadow profile with both subdivision factors.
  In a 12-frame Vulkan dolly at 960 × 540 under grazing light, mean RGB error
  in the central crop across tile borders against a single continuous patch falls from
  7.60 to 0.63 codes. The constant-height render matches pixel for pixel.
  Four alternating lavapipe runs per variant measured 128 moving frames each.
  Median GPU frame time went from 59.05 to 55.74 ms and p95 from 78.64 to
  76.86 ms. During 64 near-view frames per version in a repeated approach and
  retreat, median elapsed time through queue completion went from 45.24 to
  46.03 ms and p95 from 65.20 to 65.59 ms. The paired medians vary between runs.
  Refinement keeps one height cache per patch and the same compute passes.
- Done when: no uncovered pixels or persistent edge bands exceed measured interior variation.
  If bands reproduce, share border samples between compatible neighbours and retain a safe
  blend to coarser or unavailable neighbours. Repeat with the camera below a ridge.
- Related: std.prism.geometry.098, std.prism.validation.021

### std.prism.geometry.101 — Evaluate reusable near-field terrain grids

- Tags: #optim #design #memory #gpu #3d #streaming
- Next: profile topology creation and upload bytes during sustained travel after adaptive
  subdivision. If topology churn remains material, prototype one camera-centred clipmap
  ring with shared indices over the existing far quadtree. Keep parent coverage on misses.
- Evidence: patches with matching lattice and factor share GPU indices through their last
  reader. Two factor-four patches with four source quads per side generate one 6,528-byte
  index buffer and both fit the corresponding residency budget. The flight reports topology
  generation separately from patch residency.
- Done when: record the adoption decision from a matched comparison of update p95, upload
  volume, residency, silhouette error and seams on flat and alpine routes. Require stable
  joins to the far cut through negative coordinates, origin shifts and teleports.
- Related: std.prism.geometry.098, std.prism.streaming.161, std.prism.validation.020

### std.prism.geometry.103 — Resolve shallow fronts on bounded water meshes

- Tags: #feature #optim #gpu #rendering #3d
- Evidence: [WaterPass](../std/modules/prism/src/renderer/water/waterpass.swg) keeps the 64 × 64
  shallow grid for oceans, square bodies and fields the mesh already samples at solver density.
  On detailed rectangles with at least a 1.5:1 aspect ratio, it doubles tessellation along the
  longer axis. The near-plane mask and surface use the same grid. Each rectangular orientation
  allocates one shared 96 KiB index buffer on demand, with no ocean ring indices.
- Evidence: On Alder Run's 110 × 168 solver at 22 cm per cell, the longitudinal mesh step falls
  from 57.8 to 28.9 cm with the 37.8 cm transverse step held constant. In the 840 × 472
  river-contact shot, mean RGB error against a 128 × 192 render grid with the same solver and
  time falls from 2.97 to 1.98 display codes, and from 8.15 to 5.60 around the rock. Trading
  transverse resolution for longitudinal resolution at the original triangle budget increased
  the error on this shot. Alder Lake retains its 53.1 cm mesh spacing.
- Evidence: In alternating 640 × 360 lavapipe runs with 4× MSAA (46 warmed frames per build),
  the median water surface pass stayed at 31.8 ms and its p95 rose from 37.6 to 46.4 ms.
  Whole-frame GPU p95 measured 272.7 to 279.0 ms.
- Next: Compare the rectangular grid at 16,384 triangles with local refinement around wet
  fronts and breaker folds. Hold the simulation fixed, then increase solver resolution alone.
- Done when: reduce projected front and crest error against a dense reference at a
  recorded triangle budget. Check dry banks, grazing views, camera crossings and
  matching mask geometry. Report surface time and peak geometry bytes per body.
- Related: std.prism.materials.018, std.prism.materials.020, std.prism.materials.021

### std.prism.geometry.104 — Measure rendered instance density at fixed visibility

- Tags: #optim #test #validate #memory #gpu #rendering #3d
- Next: Replay the same camera at 4,096, 65,536, one million and, within a declared
  memory budget, ten million placements. Hold visible count constant by adding hidden
  cells, then sweep 1%, 10% and 100% visible. Alternate immediate and streamed loads.
  Count CPU, indirect and cluster submissions by exclusion reason, pass and view.
- Evidence: The [cooking measurements](../bench/render-benchmark/reports/cooking.md)
  include preparation without rendered frames. Separate load time from sustained cost.
- Done when: Publish cold starts and A/B/B/A warm runs on integrated and discrete GPUs.
  Fix seed, internal size, driver and camera. After 120 warm-up frames collect at least
  600 frames per run with critical CPU and GPU p50/p95/p99, peak committed bytes, uploads,
  visible triangles and coverage against an unculled control. Record the first rejected
  size and limiting resource if a run cannot fit.
- Related: std.prism.geometry.001, std.prism.geometry.007, std.prism.geometry.085

### std.prism.geometry.105 — Bound instance table memory at large slot counts

- Tags: #optim #memory #gpu #3d
- Evidence: one million 144-byte draw records and 32-byte cull records require 137.33
  and 30.52 MiB per full copy. Dirty updates change traffic independently of capacity.
- Progress: full-range element tables trim optional headroom at the storage binding
  limit. A native Vulkan test binds 932,067 records at a 128 MiB limit and reads back
  both ends. Draw records above that limit now use aligned descriptor ranges of the
  same allocation. Dedicated material variants preserve direct addressing below the
  limit. Sparse writes keep their existing ranges across descriptor boundaries.
  The one-million-cube Vulkan replay now renders 35 frames and saves its capture.
  Cull records now use the same aligned descriptor ranges for camera and shadow
  culling. At a 128 KiB range Vulkan renders 4,097 slots, one beyond the old limit.
  The descriptors and allocation are reused through mutations on both sides of
  the boundary and through shrinking and regrowing, with identical coverage.
- Next: compare this layout with separate optional data and cell-relative transforms.
  Sweep live fractions, slot turnover, frames in flight and views. Measure GPU fetch
  time and the next limiting resource after both tables can span descriptor ranges.
- Done when: Report bytes per live and allocated slot, peak copies, dirty upload bytes
  and GPU fetch time. Keep every binding in range and preserve picking IDs, previous
  transforms, normals under nonuniform scale and generation checks through slot reuse.
- Related: std.prism.geometry.078, std.prism.geometry.085, std.prism.geometry.104

### std.prism.geometry.106 — Reduce fragmentation of opaque instance batches

- Tags: #optim #validate #gpu #rendering #3d
- Progress: the classic opaque depth and forward passes partition dense compatible runs
  as whole recording items. Their instance slots and GPU-cull buckets keep their sorted
  positions. The slot upload and command recording share one run plan.
- Evidence: at 65,537 visible instances with fixed list sizes, one prototype went from
  32 to one indexed draw per camera pass. With 64 interleaved prototypes the passes went
  from 95 to 64 draws. Three paired 16,385-instance Vulkan replays with 24 timed samples
  per variant reduced median CPU time through submission from 2.97 to 2.22 ms and
  from 4.98 to 3.84 ms.
  The corresponding total-frame medians were 47.09 to 47.27 ms and 49.03 to 48.14 ms.
  The paired images match. A warm adaptive replay showed a smaller CPU improvement.
- Next: profile state fragmentation from wind, LOD and fade phase, and repeat with the
  [Fox controls](../bench/render-benchmark/reports/intel-arc-scale.md#instanced-skinned-and-morphed-draws).
  Compare compatible groups within coarse front-to-back depth bins, including shadows
  and empty indirect commands, on integrated and discrete hardware.
- Done when: Report run lengths, pipeline changes, empty indirect commands,
  recording, submission, overdraw and total time for depth, shading and shadows. Adopt a
  change only with a repeatable frame gain and matching pixels, ordered transparency,
  transmission depth and picking.
- Related: std.prism.geometry.104, std.prism.validation.022

### std.prism.geometry.107 — Keep the depth pyramid compact across resolution changes

- Tags: #optim #memory #gpu #rendering #3d
- Next: Compare hzb.swg with a compact non-power-of-two pyramid. Include odd edges,
  single-row levels and a one-pixel opening at the last texel. Check both depth extrema
  against a CPU reduction over the entire footprint used by each query.
- Evidence: Rounding each dimension before halving raises the RG32F mip chain from
  5.33 MiB at 2,048 × 1,024 to 21.33 MiB at 2,049 × 1,025.
- Progress: The culling pyramid aligns the first level to the reduction workgroup and folds
  odd edges into the last texel of each mip. Instance and cluster tests clamp their queries to
  the resulting extent. Streaming depth tiles use the same clamp to keep conservative ranges.
  The shader tests compare every reduced texel to the raster footprint, including single-axis
  images and a far-depth pixel at the final corner.
- Progress: Lavapipe reports 21.33 to 5.48 MiB for the texture at 2,049 × 1,025 and 42.67 to
  21.11 MiB at 3,840 × 2,160. In 24 paired warm submissions using the same culling shader,
  submit-to-completion medians fell from 35.5 to 10.5 ms and from 78.0 to 39.9 ms, respectively.
- Done when: Measure peak live bytes during resizes, build and query time at the boundary
  and at 1080p, 1440p and UHD. Demonstrate conservative results for instance and cluster
  queries and document whether the memory saving justifies the extra mapping work.
- Related: std.prism.geometry.007, std.prism.geometry.048

### std.prism.geometry.108 — Choose two-phase occlusion by measured work saved

- Tags: #optim #validate #gpu #rendering #3d
- Progress: large, stable classic views sample whether the second phase hides any
  geometry. A view with no hidden geometry uses the frustum pass and probes again
  after 64 frames. The GPU reports one word through an asynchronous slot readback.
  Camera, world and visibility-history changes restart the measurement.
  A classic view keeps GPU frustum culling when its second lists or visibility
  words exceed a binding range. In Vulkan, 50,284 bytes suffice for the fallback
  image and 50,288 bytes restore the two phases with fresh visibility history.
- Evidence: a 960 × 540 Vulkan replay with 16,385 foreground instances compared
  frustum-only, forced two-phase and automatic culling in one process. In two runs
  the automatic open-view frame median was 70.61 and 67.83 ms versus 75.91 and
  76.15 ms for forced two-phase. The pyramid was omitted after the probe. Partial
  and closed occlusion retained both phases. The first frame after opening the
  door recovered all 16,385 visible instances with matching pixels. A focused
  Vulkan test also covers a recycled slot, a skipped view and a periodic probe.
- Next: replay nonzero but small amounts of occlusion, moving cameras and streamed
  clusters in a city and closed interior on integrated and discrete GPUs. Profile
  the probe's contribution to p99 and measure when the work saved outweighs the
  pyramid, retests and downstream passes.
- Done when: Publish the crossover at fixed image quality and confirm representative
  frame-tail gains. Preserve current-frame visible coverage through camera cuts,
  thin occluders, recycled IDs and skipped views.
- Related: std.prism.geometry.007, std.prism.geometry.018, std.prism.geometry.107

### std.prism.geometry.109 — Compact caster lists across shadow views

- Tags: #optim #memory #gpu #rendering #3d
- Next: Sweep one to four cascades and zero to 48 local shadow views on the same instance
  field. Vary cached and redrawn lights independently. Compare full per-view capacity
  with counted offsets and compacted caster lists. Include moving, thin and offscreen
  casters and exercise overflow while the camera sees no objects.
- Evidence: Reserving one entry per eligible slot per view grows with the product even
  when light volumes barely overlap. Vulkan reproduced a rejected 50,328-byte shadow
  binding under a 49,152-byte range while camera culling fit.
- Progress: Prism checks the shadow input, caster lists and hierarchy scratch before
  filtering the CPU's casters. Oversized shadow batches use the CPU's full caster lists
  while camera culling can stay on the GPU. A recording-device test covers exact fit,
  one word over and recovery. Vulkan matches explicit CPU caster culling pixel for pixel.
- Done when: Report reserved and emitted entries, count and scatter cost, p99 shadow
  time and peak memory. Preserve shadow depth and filtered coverage against independent
  per-light culling, including cache invalidation and transitions between caster levels.
- Related: std.prism.geometry.001, std.prism.geometry.021

### std.prism.geometry.110 — Cap late cluster test storage independently of dispatch size

- Tags: #optim #robustness #memory #gpu #rendering #3d
- Next: In gpuclustercut.swg replay repeated 16,384-cluster meshes while holding the
  visible cut fixed. Compare bounded batches and a compact queue allocated from reached
  groups. Reserve fallback coverage before discarding any refinement that cannot fit.
- Evidence: Reserving two words for every late test candidate takes 256 MiB for
  65,536 placements of 512 clusters, even when only a few candidates reach emission.
- Progress: The late list reserves at most 32 MiB and yields more room to camera
  instance culling when both use the same binding. Unlisted clusters draw in the
  first phase. Vulkan verifies zero room, exact fit and one excess cluster with
  known prior occlusion. The combined lists include all uncovered clusters once.
  A Vulkan allocation replay caps the 256 MiB candidate list at 32 MiB.
  The first phase sizes the second dispatch from the tests actually listed.
  With four listed tests at 32 MiB capacity, Vulkan pipeline statistics report
  64 invocations instead of 8,388,480. The isolated late dispatch on lavapipe
  falls from 9.12 ms to 0.20 ms median across 63 warm replays per variant.
- Done when: Log reserved, emitted, deferred and peak live entries. Force zero room,
  exact fit and one excess item across simultaneous views. Stay within a declared byte
  cap, preserve complete parent or classic coverage and recover the reference cut after
  pressure clears without CPU synchronization or duplicate draws.
- Related: std.prism.geometry.006, std.prism.geometry.047,
  std.prism.geometry.078

### std.prism.geometry.111 — Reduce excess cluster reads during camera motion

- Tags: #optim #investigate #memory #gpu #3d #streaming
- Next: Reproduce the [48-frame route](../bench/render-benchmark/reports/lavapipe-clusters.md)
  with CPU and GPU cuts at equal budgets. Trace each page from first demand through
  read, publication, first draw, eviction and reread. Attribute unused bytes to delayed
  feedback, speculative children, duplicate views or premature retirement.
- Evidence: In the a19c5b2c comparison, orbit reads rose from 14.9 to 43.4 MB, while
  total reads rose from 89.1 to 103.8 MB. Recheck both intervals on current hardware.
- Done when: Compare budget-aware retention and demand ordering on orbit, reversal and
  teleport. Reduce avoidable reads at equal committed memory without increasing p99
  frame time, visible misses or time to recover target detail. Publish per-cause totals.
- Related: std.prism.geometry.075, std.prism.geometry.076, std.prism.streaming.010,
  std.prism.streaming.045, std.prism.streaming.116

### std.prism.geometry.112 — Measure projected error for the actual GPU cluster cut

- Tags: #test #validate #gpu #rendering #3d #streaming
- Next: Capture sampled frames of the final GPU-selected cluster IDs and classic levels
  asynchronously. Reconstruct their projected error using the presented transforms,
  projection and internal viewport. Compare with a fully resident finest-level control
  before temporal filtering and measure the final silhouette at output resolution.
- Evidence: The [motion report](../bench/render-benchmark/reports/lavapipe-clusters.md)
  counts classic fallback errors. It cannot certify the detail of GPU-selected clusters.
- Next: Include disconnected foliage and repeated placements. On Electric Dreams'
  BeechFern 05 at 1976 by 1049, G-buffer input primitives fell from 584,736 at
  0.68 m to 90,638 at 3 m, 27,400 at 6 m and 8,145 at 48 m. Inspect root cost
  and leaf coverage against the finest cut. Separate shared page residency from
  per-instance triangle and shadow work. Check whether dropping small components
  during simplification preserves projected area across viewing angles.
- Evidence: The [fern measurements](../bench/render-benchmark/reports/fern.md)
  show two camera trips without classic fallback. Check the remaining area dip
  at 8049 triangles, far-distance primitive increase, shadow overflows and
  frame spikes during recovery. Compare projected alpha coverage per plant
  on both legs with fixed and adaptive raster sizes.
- Update: Layout 12 resamples separate leaves by area, which closes most holes of a single
  fern and the largest level switches ([measurements](../bench/render-benchmark/reports/fern.md)).
- Update: In a forest of 1.75 billion triangles every hierarchy now stays drawn by clusters while the
  camera moves, and all its meshes cook on a host with 5 GB free.
- Next: In that forest the shadow rows and the forward pass lead the frame, and the nearest shrub
  stays coarse for a second or two after a camera jump. Rank the pages by the area they cover on
  screen, and check how many shadow pages the arriving clusters invalidate.
- Next: The 768-fern field was unacceptable with layout 11 and has not been captured with
  layout 12. Compare the same plants at 4 to 6 m, still and in motion, before accepting the cook.
- Next: Most of the fern changes level at a few distances: a step of 2% in distance moves up to
  8% of the covered area near 13 m. Spread the switches over more distances.
- Next: Ivy, vines and twigs are closed tubes, and their rectangles cover 30 to 55% too much
  from afar. Try an axis of the tube with the width it shows on average.
- Done when: Account for both paths without double counting transitions. Report area
  above 1.05 px at a 1 px target, p99 and maximum error, longest violation and recovery
  frames after cuts. Separate residency misses from simplification and selection errors.
  Verify readback against a known CPU cut and measure instrumentation overhead.
- Related: std.prism.geometry.051, std.prism.geometry.111

### std.prism.geometry.113 — Budget simultaneous LOD transitions by screen coverage

- Tags: #optim #validate #gpu #rendering #3d
- Next: Move a grid of opaque and masked objects across the same threshold at 30, 60
  and 120 Hz. Reverse mid-fade, change internal scale and pause one secondary view.
  Compare abrupt switches and the default 0.25 s fade with staggered starts under a
  projected-area budget. Keep complementary coverage stable for each placement.
- Evidence: The [Arc grid](../bench/render-benchmark/reports/intel-arc-pixel-cost.md#geometry-lod-fade)
  reduced peak 8 × 8 mean change from 60.73 to 8.55 codes but still had a 101-code
  pixel change. Both levels cost work while the transition is active.
- Done when: Publish peak doubled triangles, shaded area, p95 GPU time, transition delay,
  single-pixel and block changes before and after temporal resolve. Bound starvation and
  verify consistent depth, velocity and selected-frame picks through a reversal.
- Related: std.prism.geometry.035,
  std.prism.geometry.037

### std.prism.geometry.114 — Bound visibility resolve storage at high internal resolutions

- Tags: #optim #robustness #memory #gpu #rendering #3d
- Next: Vary occupied tiles at fixed group counts near the list limit. Compare compact
  lists, banded dispatch and on-demand decode. Measure their GPU bandwidth and total
  frame time on hardware.
- Evidence: The 16-byte decoded record takes 126.56 MiB at 3,840 × 2,160
  and 135 MiB at 4,096 × 2,160. Dense tile lists add four bytes per 8 × 8 tile per
  resolve group, plus separate masks. A 128 MiB binding fits at most 258 such lists
  at UHD and 242 at 4,096 × 2,160.
- Progress: When the wide decode exceeds the range, preflight can fit a 12-byte
  record with the draw, permutation and face packed together. The instance and first
  index keep 32 bits. The two formats produce the same pixel records and tile masks
  for hardware and software rasterization in shader tests. A Vulkan UHD replay with
  one resolve permutation matches the wide image exactly with a 120 MiB binding
  limit. The decoded buffer drops by 31.64 MiB and the graph peak from 316.90 to
  285.26 MiB. Vulkan at 4,096 × 2,160 uses a 101.25 MiB decode and a 304.28 MiB
  graph peak under a 128 MiB binding limit. A small odd-sized view verifies fallback
  past the compact limit and recovery on return.
- Done when: Verify all ranges before binding and compare color, depth, derivatives and
  IDs at band boundaries and partial tiles. Publish peak live storage including masks,
  8-byte visibility pixels, draw records and indirect arguments, bandwidth and total
  GPU time. Exercise a resize back to a supported size and verify path recovery.
- Related: std.prism.geometry.008, std.prism.geometry.078

### std.prism.geometry.115 — Tune hybrid triangle rasterization at hardware spill boundaries

- Tags: #optim #test #validate #memory #gpu #rendering #3d
- Next: Sweep the mean bounding rectangle threshold around 32 pixel centers in
  visibilityraster.swg. Mix thin, clipped and large triangles with tiny ones at equal
  mean area. Vary depth complexity and compare hardware-only, hybrid and unavailable
  64-bit atomics on identical cuts. Include masked UV1 and vertex colors.
- Evidence: The hardware fallback reserves multiples of 64 triangles from 2^22 entries.
  In isolation 12-triangle draws fit 65,536 slots in one phase and 32,768 in two.
  At 192 triangles those limits become 21,845 and 10,922. Other reservations reduce room.
- Done when: Test each limit and its neighbors. Report actual phases, unused tail,
  fallback reasons, atomic contention, extra bytes and total GPU time. Match hardware
  coverage at shared edges, near clipping and depth ties under the defined tie rule.
- Related: std.prism.geometry.008, std.prism.geometry.082, std.prism.geometry.114

### std.prism.geometry.116 — Select indexed and mesh shader paths separately per pass

- Tags: #optim #validate #gpu #rendering #3d
- Next: Force supported indexed and mesh variants independently for camera and shadows
  on Bistro, dense scans and sparse cutouts. Hold the cut, material, prepass and sample
  count fixed. Log the actual pipeline, meshlet fill, cone rejects, vertices decoded,
  primitives emitted and task, mesh and fragment times where counters are available.
- Evidence: High and UltraHigh can select mesh shaders for shadows while keeping the
  camera indexed. The moving Bistro comparison in std.prism.geometry.001 favored indexed
  G-buffer rendering. Retest on integrated and discrete architectures.
- Done when: Document a per-pass default and capability fallback from matched frame
  distributions. Confirm equal depth, winding, masked coverage and motion for mirrored
  and double-sided meshes. Include pipeline warm-up and a device without mesh shaders.
- Related: std.prism.geometry.026, std.prism.shaders.047, std.prism.shaders.048

### std.prism.geometry.117 — Quantify which assets benefit from paged geometry cooking

- Tags: #optim #test #memory #rendering #3d #streaming
- Next: Record the first rejection reason in eagermeshcook.swg around 1,535, 1,536 and
  1,537 triangles. Vary cache availability, material variants, coverage, morph targets
  and skinning one at a time. Compare eager and explicitly paged loads separately.
  For eligible assets vary cluster packing and group size at equal projected error.
- Evidence: The eager cook has admission rules distinct from the ability of a renderer
  to consume an existing page. A fallback can retain additional classic geometry.
- Done when: Publish converted asset and visible triangle fractions, cook time, boundary
  duplication, bytes per triangle, retained classic bytes, first drawable time and
  traversal cost. Check shared borders and compare committed pool bytes after churn.
  Identify which admission or packing changes pay for their extra storage.
- Related: std.prism.geometry.028, std.prism.geometry.051,
  std.prism.streaming.010

### std.prism.geometry.118 — Compare HLOD simplification across whole city blocks

- Tags: #optim #design #validate #rendering #3d #streaming
- Next: Compare source-by-source reduction and material batching in hlodlevel.swg with
  a joint approximation of one opaque block at equal triangle budgets. Include open
  doors, nested interiors, disconnected roofs and an adjacent cell at another level.
  Replay a street crossing, aerial descent and origin shift with delayed child pages.
- Done when: Report retained hidden surfaces, draws, proxy bytes, bake and frame time,
  bidirectional surface deviation and silhouette loss against original geometry.
  Reject a proxy that seals a visible opening, exposes a seam or loses coverage while
  mounting. Document when joint reduction is suitable and when to retain source groups.
- Related: std.prism.geometry.003, std.prism.geometry.043,
  std.prism.geometry.074, std.prism.geometry.084

### std.prism.geometry.119 — Choose the impostor handoff by angular and silhouette error

- Tags: #optim #validate #memory #gpu #rendering #3d #streaming
- Next: Orbit a perforated tree and a solid landmark across azimuth wrap, ring boundaries
  and poles under rotating light. Compare the last geometric level with the default
  42 views at 128 pixels per side, fewer views and higher atlas resolution. Vary depth
  and relighting independently, then evict the atlas during an approach.
- The relit baker fits the captured depth locally at each vertex to keep a sloped silhouette
  from pulling inward. In a 61-frame 0–45° backlit orbit, the mossy rock's mean mask IoU at
  384 × 384 rose from 0.919 to 0.952 against the original mesh, with the worst pose improving
  from 0.856 to 0.918. The nearer Emerald crown rose from 0.621 to 0.633 on average. At twice
  the camera scale the crown gained mean overlap (0.646 to 0.660) and had a larger peak
  frame-to-frame error (0.422 to 0.458). The two atlases and 32 triangles per view are the
  same for each bake. The sloped cutout regression checks the baked vertex depths directly.
  On a 768 × 432 Vulkan grid of 1,024 impostors, four alternating lavapipe runs (48 timed
  frames per variant) measured a frame median of 64.17 to 68.11 ms with automatic mip
  demand, and 645,888 to 2,199,552 resident image bytes. With a 256 KiB image budget,
  both versions used 257,472 bytes and the frame medians were 68.61 and 64.98 ms.
- Done when: Record angle-to-angle color and normal changes, parallax, depth, shadow
  mismatch and silhouette error alongside resident bytes, alpha overdraw and GPU time.
  Specify entry and exit distances per asset class at a declared output error and
  verify continuous coverage with a missing atlas and a reversed transition.
- Related: std.prism.geometry.003, std.prism.geometry.113

### std.prism.geometry.120 — Scale traced geometry updates with changed placements

- Tags: #optim #validate #memory #gpu #rendering #3d #streaming
- Next: Instrument RayScene.preparePlacements and RayTracingScene with 0%, 1%, 10% and
  100% moving slots. Separate transform edits from proxy arrivals, removals and changed
  bottom levels. Compare full rebuild with incremental placement writes and supported
  top-level updates, retaining rebuilds for incompatible changes.
- Evidence: Traced proxies have their own position and triangle copies and acceleration
  structures. A smaller raster cut alone does not bound this work.
- Done when: Publish visited slots, copied bytes, build scratch, resident bytes, update
  and traversal p99 and proxy publication lag. Compare hit identity with a full rebuild
  and measure contact and reflection offsets against raster silhouettes through delayed
  proxy replacement, deformation and mirrored placements. Include software traversal.
- Related: std.prism.geometry.001, std.prism.geometry.105, std.prism.streaming.081

### std.prism.geometry.122 — Measure mesh page descriptor preparation on large scenes

- Tags: #optim #memory #validate #gpu #rendering #3d
- Next: Measure unique page buffers, references, descriptor creation, CPU time and retained index
  bytes per view and frame slot on large streamed scenes, including changes in residency.
- Evidence: The per-slot page index avoids linear searches from 32 pages onward. On a Xeon 8573C,
  eight paired single-core runs with simulated constant-time descriptor creation and retirement
  took 16.05 to 0.25 ms for 4,096 pages and four references per page. At 32 pages the same
  scenario took 1.92 to 2.12 µs. The index used 192 KiB at 4,096
  pages per slot, plus 56 bytes of metadata, and is freed when the world empties. These are
  synthetic CPU results.
- Done when: Report CPU p50/p95/p99 and peak memory on production scenes and verify descriptor
  lifetime and pixels on physical GPUs through streaming, eviction, and view churn.
- Related: std.prism.geometry.001, std.prism.streaming.081

### std.prism.geometry.123 — Match fixed streamed geometry through the visibility buffer

- Tags: #bug #validate #gpu #rendering #3d #streaming
- Evidence: On Windows Vulkan, `renderer.fixedlevel.swg:95` finds pixels different between
  the visibility-buffer frame and the classic frame on RTX 4050 and Iris Xe. It also fails
  on `17cad869ee`, before the later material-pipeline change. The reason is not yet known.
- Next: Capture both frames, count and locate the differences, and compare the drawn levels,
  visibility IDs, depth and resolve before deciding whether the test or renderer is wrong.
- Done when: Both GPUs draw the same fixed streamed geometry through both paths and the
  integration test passes without weakening its pixel comparison.

### std.prism.geometry.124 — Stabilize camera seed capacity during cluster cuts

- Tags: #bug #validate #gpu #rendering #3d
- Evidence: On Windows RTX 4050, `clusterdraws.swg:1261` intermittently reports that the
  room of the camera views does not grow to what they ask for: one failure in five runs at
  `17cad869ee`, and one failure followed by five passes at `510d90453c`.
- Next: Record the requested and reserved camera seed counts and feedback by frame, including
  delayed readback and overflow, and reproduce before changing admission or capacity growth.
- Done when: Repeated physical-GPU runs converge without camera seed overflow or lost coverage.

### std.prism.geometry.125 — Give each instance only the visibility words of its own mesh

- Tags: #optimize #gpu #3d #memory
- Evidence: The visibility of the clusters reserves, for every scene slot, the words of the largest
  mesh. In DerelictCorridor, 20,900 slots take 1,244 words each, 115 MB, while the sum of the words
  that each instance needs is 3.56 million, 14 MB.
- Next: Allocate on the GPU the words of the seeds in view, with a table from slot and primitive to
  their place, and alternate between two halves so that a frame reads the places of the previous one.
  The header that names the slot, the mesh and the stamp already validates an entry.
- Done when: The memory follows the clusters in view, occlusion keeps its two phases when the camera
  moves and when a slot is reused, and a shortage of room draws an instance as newly visible.
- Related: std.prism.geometry.124
