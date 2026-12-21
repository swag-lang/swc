# `std/prism`

`prism` is the 3D rendering module, the counterpart of `std/pixel` for 2D. It owns the scene
model, asset import, the renderer, and the GPU abstraction under them.

The module is split in two by one rule. The **device layer** (`src/device/<api>/`) is the only
code that may import a graphics API module: `Vulkan` today, Direct3D 12 later. Each backend
implements one portable device contract. Everything else is **portable** and sees
only that contract: shaders as backend-neutral assets, frame and pass scheduling, the renderer,
the scene, and import. A new backend must not require a change above the device layer. A portable
feature must not reach past the contract to a backend.

Performance and parallelism are design constraints from the first line, not later
optimizations. The long-term target is a game engine, where rendering is one part of a frame whose
CPU work (simulation, animation, physics, audio, streaming) runs on every core. Prism therefore
follows these rules even while the engine is small:

- Prism uses the parallelism of the language and its runtime (`parallel for`, `Swag.Task`,
  `Swag.TaskGroup`, `Swag.Executor`) through the task graph of `std/core`, and never builds a
  scheduler, thread pool or job system of its own. When the runtime falls short, the fix goes into
  `bin/runtime` under [language.parallelism.md](language.parallelism.md), so every Swag program
  gains it.
- A frame is a dependency graph of short jobs scheduled by `Core.Threading.TaskGraph`
  (std.core.064), and the render graph of passes is part of that same graph, not a
  separate scheduler: CPU jobs such as culling or command recording and GPU passes are nodes with
  data edges. Nothing in Prism blocks a worker to wait for another job.
- Rendering never reads the authored `Prism.Scene` while it changes. An extract step copies what
  a frame needs into a render world laid out for iteration (arrays of transforms, bounds, draw
  keys), so simulation of frame N can run while frame N - 1 is recorded and frame N - 2 is on the
  GPU. The thread that changes the scene hands the slots it changed to the renderer's copy
  through a `Prism.WorldHandoff`, without a lock.
- Commands are recorded in parallel into independent `Prism.CommandList` values, one per job, and
  only submission is serialized, on the thread that owns the device (std.prism.014). The command
  list is backend-neutral data, translated by the device at submission.
- The steady state of a frame allocates nothing: per-frame memory comes from frame arenas and
  rings reset when the GPU has finished with the frame.
- Every phase is measured: a frame reports the time of its jobs and passes, and a change to a hot
  path is kept only if it wins in a measurement.

Swag Scope opens a glTF scene rendered by Prism through Vulkan. Compatible OpenGL drivers
present its targets through shared GPU memory. The CPU image path serves other drivers and
headless callers. The viewer side is tracked in [app.scope.model.md](app.scope.model.md).
Entries after std.prism.008 describe the modern engine that the first slice must not prevent.

### std.prism.004 — Validate GPU presentation on Linux

- Evidence: Scope alternates two `Prism.View` targets imported by OpenGL. The Windows main
  window swaps its own OpenGL back buffer, so the model and the composed frame stay on the GPU.
  The Linux path uses opaque file descriptors and the existing OpenGL window back buffer.
  In the tested WSL setup, Mesa's D3D12 backend exposes the Intel GPU and the OpenGL extensions,
  while the Vulkan loader provides llvmpipe without `VK_KHR_external_semaphore_fd`.
- Next: run the sharing integration test with `SWAG_TEST_REQUIRE_GPU_SHARING=1` on a Linux driver
  that exposes external memory and semaphore file descriptors, then open a glTF in Scope.
- Done when: Scope presents on Linux with no readback on a compatible driver.
- Related: std.prism.010, app.scope.model.001

### std.prism.006 — Complete glTF 2.0 import

- Evidence: `Prism.Scene.load` selects an importer from a registry shaped like the `std/pixel`
  codecs. The built-in `Prism.Gltf.Importer` reads `.gltf` and `.glb` into a scene model that
  carries what modern glTF content uses: the node tree with cameras, punctual lights,
  `EXT_mesh_gpu_instancing` instance lists and `KHR_node_visibility`; meshes with every texture
  coordinate set a material reads (up to `TEXCOORD_3`), `COLOR_0`, sparse accessors, and
  `KHR_mesh_quantization` attributes decoded to floats; materials with every ratified material
  extension, `KHR_texture_transform` and `KHR_materials_variants`; textures with their samplers.
  Extensions the document uses and the importer does not read are listed in
  `Scene.ignoredExtensions`; a required one still fails the file. Both meshopt extensions are
  decoded by `Prism.Meshopt`, `KHR_draco_mesh_compression` by `Prism.Draco.GltfDecoder` and
  `KHR_texture_basisu` by `Pixel.Image.decode` without a registered decoder; `EXT_texture_avif`
  plugs in through `Prism.Gltf.registerDecoder` (`src/import/gltf/decoders.swg`), which also
  replaces a built-in decoder, and has none yet.
  Published Khronos samples for each feature are fixtures of `gltf.khronos.swg`. Animations,
  skins, morph targets and up to four `JOINTS_n`/`WEIGHTS_n` sets import (std.prism.025);
  `KHR_animation_pointer` channels are listed as ignored and skipped. An import run as a
  cancelled `Swag.Task` fails with `Prism.ImportCancelledError`.
  Import cost scales with the document: NodePerformanceTest (10 002 nodes, 10 000 meshes and
  materials, a 12.4 MB JSON chunk) imported in 4.3 s because the JSON decoder grew its arrays
  through `Core.Reflection`, which aligned each buffer on the element size rounded up to a power
  of two. Every array of an element above 64 bytes (`PrimitiveEntry`, `MaterialEntry`, ...) then
  left the allocator pages for an operating-system reservation of its own, 10 004 of them, and the
  Linux runtime finds a reservation by walking a list on every commit and release, so freeing the
  document was quadratic. The reflection helpers now align on the largest power of two dividing
  the size, which the size of any type is a multiple of. With `prismbench <scene> o.png 64 64 1`
  (Release, lavapipe), `import_us` goes from 4 312 523 to 712 263 - 908 181 on NodePerformanceTest;
  Sponza (about 0.68 s), ABeautifulGame (about 1.1 s) and FlightHelmet (0.5 - 0.8 s) do not change
  beyond noise. `gltf.scaling.swg` imports 512 and 2 048 generated objects and bounds the
  reservations the import makes (7 and 6 measured; it fails at once without the fix). The
  generic JSON decoder then took 81% of the import instructions; it now reads objects from one
  index built over the document and resolves struct fields by plan index (std.core.065), which
  halves the instructions of the decode. `importPrimitive` copies tightly packed float attributes
  in one block and strided ones per element (`AccessorData.appendVectors`), and reads indices with
  the component switch out of the loop, checking only the largest index against the vertex count
  (`appendIndices`); `gltf.accessors.swg` covers interleaved, packed and out-of-range cases. Best
  of five `import_us` with `prismbench <scene> o.png 16 16 1` (Release, lavapipe), before and
  after, in two interleaved runs on a loaded four-core machine: NodePerformanceTest 395 908 and
  441 638 against 238 975 and 252 619; ABeautifulGame (954 296 and 978 587 against 1 004 334 and
  911 289) and Sponza (569 339 and 591 903 against 603 767 and 592 516) do not change beyond
  noise, image decoding dominating them. The importer now finds where every image is, then
  reads and decodes each one as a job of a `Threading.TaskGraph` (`ImageDecodes`,
  `src/import/gltf/imagedecodes.swg`), largest first, while materials, meshes, nodes and
  animations import on the calling thread. A job reads its external file itself and frees the
  encoded bytes once decoded; the file size counts against `maxInputBytes` before any job
  starts, and the failure of the lowest image index is reported whatever order the jobs ran in
  (`gltf.images.swg`). Registered image decoders are therefore called concurrently. The 132
  images of the four scenes below hash the same as a lone `Pixel.Image.decode` of each file.
  Best and median of five alternating `import_us` with `prismbench <scene> o.png 16 16 1`
  (Release, lavapipe, four cores, load average under 2), before and after: Sponza 576 521 /
  645 674 against 207 755 / 215 010; ABeautifulGame 937 980 / 1 091 006 against 381 457 /
  741 446; FlightHelmet 534 568 / 605 250 against 200 138 / 226 586; FlightHelmet KTX2
  311 986 / 352 608 against 160 030 / 329 830. Under a load average of 8 the gain shrinks
  (best of seven: 524 180 against 319 266, 847 291 against 643 727, 516 209 against 213 091,
  338 049 against 230 342). Decoding the images one after another takes 498, 1 040, 524 and
  333 ms of one core; the decoders themselves and the page faults that parallel decoding
  doubles are std.pixel.image.082.
- Next: read `KHR_animation_pointer` with std.prism.025.
- Done when: every scene of the benchmark ladder whose extensions have decoders imports.
- Related: std.prism.013, std.prism.024, std.prism.025, std.pixel.image.082, app.scope.model.001, app.scope.model.005

### std.prism.008 — Prove the deterministic CPU render on Windows

- Evidence: `Prism.CpuDevice` renders through `Prism.SoftGpu` and the CPU goldens under
  `bin/std/modules/prism/tests/goldens` pass in Release on Linux. No Windows run exists, and the
  recorded images and hashes come from Linux only.
- Next: run `python tools/tool.py coverage --configuration release --suite goldens --workspace std --module prism`
  and the `softgpu` determinism tests on Windows (std.softgpu.001), and record every pixel that
  differs.
- Done when: the Prism golden pass is green on both hosts without a tolerance.
- Related: std.softgpu.001, std.prism.010, std.prism.082

### std.prism.010 — Share the Vulkan frames of Prism with the OpenGL GUI (done)

- Outcome: Prism exports dedicated color allocations and two binary semaphores per slot. Pixel
  imports them on a matching OpenGL driver and GPU and releases each image after its last draw.
  Scope uses shared images whenever both APIs support the exchange and retains CPU frames for
  incompatible drivers. The native integration test checks repeat draws and resize.
- Related: std.prism.004

### std.prism.011 — Add a Direct3D 12 device backend

- Evidence: Direct3D 12 is the native explicit API on Windows and the reference for some
  drivers and tools.
- Next: implement `Prism.IDevice` in `src/device/d3d12/` and share its output with the OpenGL GUI
  through `WGL_NV_DX_interop2`, or by moving the GUI to the same device.
- Done when: the same scenes render through Direct3D 12 on Windows with no change above the
  device layer.
- Related: std.prism.010

### std.prism.012 — Render large scenes from the GPU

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
  CPU cut; the visibility buffer takes the GPU cut since the outcome of std.prism.028 that names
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
  rasterization for subpixel triangles against the current forward passes (std.prism.028).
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

### std.prism.013 — Draw alpha modes and vertex colors (done)

- Evidence: the importer fills `Prism.Material.alphaMode` and `alphaCutoff` and
  `Prism.Primitive.colors` (`COLOR_0`, linear RGBA), but `Prism.Renderer` drew every primitive
  opaque and ignored vertex colors, so masked foliage, glass and vertex-painted models rendered
  wrong.
- Outcome: the frame follows std.prism.028. Opaque and masked surfaces lay depth in a prepass
  (`DepthPrepass` in `src/renderer/forward/forwardpass.swg`) and shade at equal depth without writing it;
  a mask resolves coverage in the prepass, through alpha to coverage when the scene color is
  multisampled and by discarding below the cutoff otherwise. Blended and transmissive surfaces
  shade after them in `TransparentPass` (`src/renderer/transparency/transparentpass.swg`) with premultiplied
  blending, sorted back to front by the distance of their bounds' centers; sorting and composite
  stay separate so that order-independent transparency can replace the sort later. Vertex colors
  multiply the base color. `Prism.PipelineDesc` gained `depthCompare`, `colorWrite` and
  `alphaToCoverage` for this. Recording tests check the pass routing, pipeline states and order;
  OpenGL tests check the cutoff with one and four samples, blending, and vertex colors.
  `AlphaBlendModeTest` and `VertexColorTest` match their reference images.
- Related: std.prism.006, std.prism.028

### std.prism.014 — Record draw commands in parallel

- Evidence: `Prism.Renderer.render` walks every node and records every draw into one
  `Prism.CommandList` on one thread. `CommandList` is plain backend-neutral data, so lists can
  already be recorded anywhere and submitted later.
- Next: split rendering into extract, prepare and record phases. Cull and sort draws into a
  draw list, then record ranges of it into separate command lists from parallel jobs, and submit
  them in order on the device thread. Copy uniform data into one per-frame ring instead of one
  copy per command list.
- Done when: recording a scene of 100 000 draws scales with the number of workers, and the
  submitted result is identical to single-threaded recording.
- Evidence: recording now runs per pass in parallel jobs (`RenderGraph.execute`), but the device
  translates the lists of one submission on the submitting thread, one `VkCommandBuffer` per list
  from one command pool per queue. After the encoder stopped writing a descriptor set per draw,
  `submit` is 119 ms median on NodePerformanceTest against 14 ms of recording.
- Next: translate the lists of a submission in parallel jobs of the task graph, each into its own
  command buffer from a command pool per worker. The device state the encoder mutates must first
  become per job: transient memory and descriptor pools per worker, and the resource state record
  updated by explicit barriers in list order before or after the parallel part.
- Outcome (parallel translation): when every list of a submission is explicit and together they
  hold at least 1024 commands, `VulkanDevice.submit` first moves the resource state record
  through their barriers in list order (`recordList`, which also counts `stateMismatches` and
  checks acceleration structure updates), then translates each list as a job of a device-owned
  `Threading.TaskGraph` into a command buffer of its own lane, a command pool per list index of a
  queue. Translating an explicit list now reads and writes no record; mipmap blits take their
  states from the `CopyDest` contract. What jobs still share (transient chunks, legacy descriptor
  pools, pipeline variants, pass views) sits behind one device mutex, taken only on a miss or a
  legacy set. Counters merge after the jobs join; `stats().parallelLists` counts lists translated
  in parallel. Smaller submissions and those with a tracked list translate in order, as before.
  Guarded in `tests/cases/integration/encoding.swg`: four explicit lists that each sample the
  target of the list before translate in parallel with no state mismatch, and a renderer frame
  forced parallel records the same draws, set writes and push constants as in order.
- Evidence (parallel translation): Release `prismbench`, 640x360, lavapipe, 4 shared cores at a
  load average of 10 to 12 from other sessions. NodePerformanceTest `submit` median 57 to 75 ms
  in order against 44 to 56 ms in parallel across alternating runs; Sponza and DamagedHelmet stay
  under the threshold (0.25 to 0.3 ms and 0.08 to 0.12 ms, noise). Images are bit-identical.
  The gain is bounded by the largest list: the shadow and forward passes of NodePerformanceTest
  each hold about 10 000 draws in one list.
- Outcome (split passes): a pass of many draws is recorded and translated as several parts.
  `RenderGraph.splitPass` declares the item count of a pass, and `IRenderPass.record` receives
  the range of items (`GraphItems`) its list records: the whole pass, or one part. The graph
  splits a declared pass into `items / itemsPerList` parts (`RenderSettings.drawsPerList`, 2048
  by default, zero for whole passes), gives each part its own list and job, the barriers before
  the pass and its opening timestamp to the first part, and those after it to the last. The
  shadow, depth prepass, G-buffer, forward (the environment is its last item) and transparent
  passes are split. The device contract gains `CommandList.declareSuspended` and
  `declareResumed`: consecutive explicit lists of one submission that run as one pass, each part
  beginning it with the same command and nothing but state changes between parts. Vulkan maps
  them to `VK_RENDERING_SUSPENDING_BIT` and `VK_RENDERING_RESUMING_BIT` of dynamic rendering, so
  the clear and the multisample resolve happen once and a tiled GPU keeps the pass on chip;
  Direct3D 12 has the same suspending and resuming render pass flags. This was chosen over
  secondary command buffers because it keeps one primary command buffer per list, the unit the
  device already translates in parallel. `submit` checks the sequence, the encoder fails a
  barrier, dispatch, copy, timestamp or pass between parts, and only the last command buffer of
  a submission ends with the host barrier. Each parallel job now resets and begins its own
  command buffer (resetting a lavapipe buffer of 10 000 draws cost up to tens of ms on the
  submitting thread), and `recordList` reads only the barrier data of a list without builds.
  With it, the renderer uploads only the range of draw records that changed since the last frame
  (`ElementArray.writeAt`), and the forward and transparent passes bind the light textures with
  `LightGrid.bindTextures`, without the `LightConstants` push that every draw's
  `ForwardConstants` overrides.
  Guards: `tests/cases/functional/commandlist.parallel.swg` (part ranges, suspended and resumed
  lists, barriers in the first and last part, draws in order) and
  `tests/cases/integration/encoding.swg` (a pass split in four on a 4x multisampled target gives
  the pixels of the whole pass in order and in parallel; invalid sequences are refused; a lit
  frame with blended surfaces split into parts of seven draws is bit-identical to the whole
  frame, same draws, at least 24 more lists, no state mismatch, no validation message).
- Evidence (split passes): Release `prismbench <scene> out.png 640 360 10`, lavapipe, 4 cores
  shared at a load average of 3 to 20 (the machine rebooted mid-campaign), builds alternated
  run by run. NodePerformanceTest `submit` in the quietest runs: 27 to 32 ms before, 20 to 24 ms
  with the device changes alone (`drawsPerList` zero), 19 to 21 ms split; medians over six runs
  are dominated by load (32 to 45 ms before, 34 to 53 ms after). Instrumented translation of one
  frame: the longest job falls from 22 to 43 ms (the shadow list, 40 000 commands) to 12 to 20 ms
  (parts of 10 000), but the wall time of the jobs stays 30 to 50 ms, close to their summed time
  over the cores the other sessions leave: on this machine translation is bound by free cores,
  and the split pays where more are idle. Serial translation of the same frame takes 55 to 83 ms.
  `draw table upload` falls from 1.7 ms to 0.22 ms (Sponza 0.07 ms to 0.001 ms). Sponza
  `submit` moves from 0.24 to 0.33 ms while the upload it no longer flushes disappears (their sum
  is unchanged); DamagedHelmet is unchanged at 0.07 ms. Images are bit-identical on the three
  scenes. Lavapipe frame times are within noise.
- Validation layer: layers up to at least 1.4.304 (1.3.275 here) report the list after a part
  that both resumes and suspends as `VUID-VkSubmitInfo2-commandBuffer-06192`, because their
  `vkQueueSubmit2` path marks the suspension before checking the resumption (their main branch
  fixed the order). The device drops that one message; `submit` checks the rule itself. Remove
  the filter once the installed layer carries the fix.
- Outcome (balanced parts): with `RenderSettings.balanceLists` (on by default), a measured split
  pass is no longer cut every `drawsPerList` draws. `GraphBalance` (`src/renderer/graph/graphbalance.swg`)
  keeps, per pass name and ordinal, the commands recorded per item in sixteen slices of the item
  range (exact, so the cuts stay put) and the time of a command: the recording time the graph
  measures for each part plus the translation time the device writes into
  `SubmitDesc.timings`, followed as a lower envelope because a list is only ever slowed down
  (preemption, first-use pipeline compiles of up to 390 ms). Each pass is cut into parts of equal
  predicted commands, as many as its share of the frame's predicted cost calls for at a number of
  parts per worker that `GraphTuner` finds by trial: runs of twelve frames at the kept level and
  at a probe one step away, the probe kept when the median of record plus submit time falls by
  more than 5%. Parts record longest first, and the Vulkan device starts the translation jobs
  of a submission longest first. Guards: `tests/cases/functional/graphbalance.swg`.
- Evidence (balanced parts): lavapipe, 4 cores. Per-list translation times of identical lists
  vary up to four times between frames, and `vkResetCommandBuffer` costs in proportion to the
  previous content of the lane (up to 8 ms). On this driver, parallel translation barely scales:
  64 000 cube draws at 64x36, medians of 60 frames, `submit` 102 and 116 ms with parts of 2048
  draws, 78 and 86 ms balanced, 52 and 56 ms with whole passes; the tuner moves toward whole
  passes but needs several hundred frames there. NodePerformanceTest at 640x360: 13.3 and 12.8
  ms fixed, 12.5 and 12.1 balanced, 8.9 and 10.5 whole. Images are unchanged.
- Evidence (workers): 16 384 cubes at 32x18 on lavapipe, 4 cores at a load of 2.3 to 3, medians
  of about 25 profiled frames, worker count set by `SWAG_RUNTIME_THREADS` (capped at 3): the
  `record` job falls from 1.66 ms on one worker to 1.28 on two and 1.12 and 1.06 on three, while
  its pieces sum to about 1.5 ms throughout; `submit` stays 5.0 to 6.2 ms.
- Next: run the same comparison on a GPU driver whose recording scales (Intel Arc, Windows),
  where the tuner should settle on more parts than one per pass; then cut the cost per translated
  command (about 1 us on lavapipe).
- Related: std.prism.012

### std.prism.016 — Honor glTF samplers (done)

- Evidence: the device contract has sampler states (`Prism.IDevice.createSampler`,
  `Prism.SamplerDesc`, a sampler table entry read beside each texture),
  and the importer reads every glTF sampler into `Prism.Scene.samplers` and pairs each texture
  with one. The renderer bound no sampler, so the "texture clamp" and "texture mirror" rows of
  `TextureSettingsTest` showed red crosses.
- Outcome: `Prism.Renderer.upload` creates one device sampler per scene sampler, and a material
  binds each texture with the sampler of its glTF texture; textures without one use the glTF
  defaults (repeat, trilinear). Trilinear samplers also filter anisotropically up to 16, as
  reference viewers do. Every uploaded texture has its full mip chain. A recording test checks
  the clamped, mirrored and nearest samplers a material binds, and every row of
  `TextureSettingsTest` renders a green check.
- Related: std.prism.013

### std.prism.018 — Measure Prism against a ladder of reference scenes and other engines

- Evidence: `bench/render-benchmark` pins 90 scenes of the Khronos glTF-Sample-Assets
  repository in `scenes.json` (commit, SHA-256 of every file, licences, required extensions,
  reference image) in seven tiers: conformance, assets, animation, materials, lighting,
  showcase and streaming. `run.py prepare` fetches them into an external corpus. `run.py run`
  renders each scene with the `prismbench` driver and with the engine of the Khronos glTF Sample
  Viewer (npm `@khronosgroup/gltf-viewer` 1.2.0 in Playwright's headless Chromium, pinned
  Cannon_Exterior environment, image-based lighting, Khronos PBR Neutral tone mapping, cached per
  scene by manifest, viewer version and settings), from one explicit camera that the manifest
  owns. It scores each Prism frame with FLIP (LDR), SSIM, PSNR and the silhouette IoU, records
  import, first-frame and median frame times, and writes a sortable report per tier;
  `run.py compare old new` lists the scenes whose quality or times regressed. Camera parity holds:
  the OrientationTest silhouettes overlay with an IoU of 0.9986, and the camera `run.py` resolves
  reproduces Prism's own `OrbitCamera.fit` frame for frame.
- Evidence: first whole-corpus run, 2026-12-11, Linux sandbox without a GPU (Prism on llvmpipe,
  the reference on SwiftShader), 1280x720, 30 frames. FLIP, SSIM, PSNR and IoU are means over the
  scenes that rendered; times are medians. Both frames are composited over the dark background,
  which most of the image shows, so absolute scores flatter Prism: read them as a baseline to move.

  | Tier | Scenes | Rendered | FLIP | SSIM | PSNR dB | IoU | Import ms | First frame ms | Frame ms |
  | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
  | conformance | 21 | 21 | 0.055 | 0.969 | 27.1 | 0.957 | 7.5 | 96 | 8.2 |
  | assets | 12 | 12 | 0.033 | 0.975 | 29.4 | 0.996 | 154.2 | 192 | 14.2 |
  | animation | 8 | 8 | 0.074 | 0.939 | 22.4 | 0.692 | 7.5 | 66 | 7.2 |
  | materials | 25 | 22 | 0.044 | 0.967 | 26.3 | 0.942 | 25.2 | 122 | 16.5 |
  | lighting | 5 | 2 | 0.060 | 0.972 | 22.2 | 0.994 | 49.8 | 132 | 17.2 |
  | showcase | 9 | 8 | 0.049 | 0.962 | 26.0 | 0.985 | 228.6 | 337 | 38.0 |
  | streaming | 10 | 1 | 0.144 | 0.854 | 12.2 | 0.006 | 0.3 | 53 | 4.6 |
  | all | 90 | 74 | 0.051 | 0.964 | 26.3 | 0.921 | 27.8 | 142 | 12.9 |

  The 16 failures are required extensions Prism does not import: KHR_lights_punctual (4),
  KHR_texture_transform (3), KHR_draco_mesh_compression (3), KHR_mesh_quantization (3),
  KHR_materials_transmission (2) and KHR_texture_basisu (1).

  The ten worst scenes by FLIP, with a hypothesis for each:

  | Scene | FLIP | IoU | Likely cause |
  | --- | --- | --- | --- |
  | RecursiveSkeletons | 0.266 | 0.115 | Skins ignored: the joints collapse to the bind pose (std.prism.025). |
  | MultiUVTest | 0.193 | 0.999 | TEXCOORD_1 ignored: textures on the second UV set did not show. |
  | SimpleInstancing | 0.144 | 0.006 | EXT_mesh_gpu_instancing ignored: one cube instead of 125. |
  | USDShaderBallForGltf | 0.085 | 0.951 | Transmission, volume and specular ignored; no IBL reflections (std.prism.020, 019). |
  | PointLightIntensityTest | 0.083 | 0.995 | KHR_lights_punctual ignored: the point lights are missing (std.prism.022). |
  | TextureCoordinateTest | 0.082 | 0.998 | Tone mapping and headlight instead of PBR Neutral and IBL: shifted saturation (std.prism.019). |
  | GlassHurricaneCandleHolder | 0.080 | 0.714 | Transmission and volume ignored: the glass renders opaque (std.prism.020). |
  | MosquitoInAmber | 0.074 | 0.998 | Transmission and volume ignored: the amber is opaque and too bright (std.prism.020). |
  | TextureSettingsTest | 0.073 | 0.999 | Sampler wrap modes ignored: the clamp and mirror rows failed. |
  | AnimatedMorphCube | 0.072 | 0.999 | Lighting and tone mapping: flat hemisphere ambient against IBL (std.prism.019). |

  The animation tier's IoU of 0.69 is the rest pose against the first animation frame; the
  streaming tier fails at import for every compressed variant.
  This run predates the HDR pipeline that `Prism.RenderSettings` brought (PBR Neutral tone
  mapping by default, exposure); a run after it scores OrientationTest at FLIP 0.065 against 0.069.
- Evidence: a run measured before the Sample Viewer material model landed, once the renderer
  bound each texture's glTF sampler, read the texture coordinate set the material names and
  applied `KHR_texture_transform`. The TextureSettingsTest rows all showed green
  checks (PSNR 26.9 to 28.1 dB), and MultiUVTest went from FLIP 0.129 to 0.107 and SSIM 0.944
  to 0.982; what remains in both is lighting (std.prism.019). Lantern/glTF-Quantized, whose
  texture coordinates go through texture transforms, goes from 27.3 to 35.2 dB PSNR. The render
  world places every `EXT_mesh_gpu_instancing` instance: SimpleInstancing goes from FLIP 0.144 and
  IoU 0.006 to 0.054 and 0.996. The meshopt and BasisU variants of BrainStem, FlightHelmet and
  ChronographWatch import and score within 0.001 FLIP of their uncompressed twins (FlightHelmet
  imports in 1.0 s from KTX2 against 0.66 s from PNG). With `Prism.Draco` built in, every scene
  of the corpus imports: Avocado, ABeautifulGame and CarConcept in their Draco variants score
  within 0.0015 FLIP of their plain variants, with the same triangle counts (import 175, 1055
  and 341 ms against 118, 1481 and 79 ms, the latter two with KTX2 textures).
- Evidence: whole-corpus run on Vulkan under the reference's lighting, 2026-12-11, Linux sandbox
  without a GPU (Prism on lavapipe, the reference on SwiftShader), 1280x720, 10 frames.
  `prismbench` bakes the pinned Cannon_Exterior panorama through `View.setEnvironment` with the
  Sample Viewer's defaults, intensity 1, PBR Neutral, exposure 1, no headlight, shadows off (the
  Sample Viewer draws none), the scene's KHR_lights_punctual lights, and the clips the viewer
  selects posed at time zero. Environment orientation was tested explicitly: with the reference
  rendered at 0 and 90 degrees, Prism matches at 0 and -90 (MetalRoughSpheres FLIP 0.0084 and
  0.0087, DamagedHelmet 0.0092 and 0.0089) and every other quarter turn scores 0.027 to 0.045. The
  equirectangular mappings agree; the Sample Viewer turns the lookup direction by its angle and
  Prism turns the environment, so `run.py` passes the opposite angle. Parity first held on six
  conformance scenes (FLIP 0.0055 to 0.0112, OrientationTest IoU 0.9986) before the whole run.
  The benchmark now derives Prism's coverage, like the reference's, from a frame over black and
  one over white, so glass that shows the background counts as uncovered in both
  (GlassHurricaneCandleHolder IoU 0.71 to 0.98), and adds a covered FLIP, the mean over the pixels
  either frame covers. Every scene renders; a pass under the validation layer (`--validation`)
  reported nothing. Reports, images and `results.json`, outside the repository:
  `/tmp/claude-0/s/183536819959/scratchpad/agentQ/baseline-2026-12-11/` (the validation pass
  beside it in `validation-2026-12-11/`); judge a change with `run.py compare` against its
  `results.json` on the same machine.

  | Tier | Scenes | Rendered | FLIP | Covered FLIP | SSIM | PSNR dB | IoU | Import ms | First frame ms | Frame ms |
  | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
  | conformance | 21 | 21 | 0.0091 | 0.066 | 0.9943 | 40.4 | 0.995 | 6.7 | 191 | 31.2 |
  | assets | 12 | 12 | 0.0077 | 0.086 | 0.9934 | 42.0 | 0.996 | 139.8 | 284 | 45.8 |
  | animation | 8 | 8 | 0.0131 | 0.184 | 0.9932 | 36.5 | 0.994 | 7.9 | 136 | 25.2 |
  | materials | 25 | 25 | 0.0096 | 0.091 | 0.9945 | 40.8 | 0.981 | 20.4 | 339 | 90.5 |
  | lighting | 5 | 5 | 0.0068 | 0.064 | 0.9969 | 39.5 | 0.995 | 2.0 | 156 | 65.4 |
  | showcase | 9 | 9 | 0.0099 | 0.083 | 0.9919 | 40.5 | 0.996 | 142.5 | 1648 | 292.1 |
  | streaming | 10 | 10 | 0.0092 | 0.127 | 0.9906 | 37.3 | 0.978 | 125.6 | 807 | 297.9 |
  | all | 90 | 90 | 0.0094 | 0.094 | 0.9936 | 40.0 | 0.989 | 33.2 | 292 | 68.6 |

  Against the first run (OpenGL, studio-like key light and hemisphere, rest pose), the mean FLIP
  went from 0.051 to 0.0094 and the IoU from 0.921 to 0.989. Times include the read-back and
  come from a machine shared with other agents: the same images measured an hour apart gave a
  showcase first frame of 797 against 1648 ms, so rank times only within one run. The profile
  lines give the GPU passes: on the scenes below the forward pass is 45 to 75 % of the GPU time
  and the depth prepass 15 to 35 % (Sponza 413 and 105 ms of 561, DamagedHelmet 45 and 12 of 62,
  CommercialRefrigerator 261 and 82 of 417 plus 26 transparent and 22 transmission copy).

  The twenty worst scenes by FLIP, each looked at side by side with its FLIP map:

  | Scene | FLIP | Covered | IoU | Cause, with the owner |
  | --- | --- | --- | --- | --- |
  | RiggedFigure | 0.0237 | 0.394 | 0.995 | Reference defect: the Sample Viewer 1.2.0 skips the model matrix for skinned positions but applies the mesh node's normal matrix to skinned normals, so normals turn twice under a rotated parent (the Z_UP node). With skin and animation stripped, the reference matches Prism (FLIP 0.0039); skinned, it does not (0.022) while Prism draws both alike. |
  | SheenChair | 0.0233 | 0.266 | 0.995 | Sheen: Prism's fabric is more saturated and brighter, the reference's whiter and duller (std.prism.020). |
  | CommercialRefrigerator | 0.0209 | 0.124 | 0.999 | Transmission through the door glass: the refracted bottles are blurred and offset differently (std.prism.020, 028). |
  | MultiUVTest | 0.0190 | 0.085 | 0.999 | Diffuse image lighting: same image, a uniform shift of 1 to 3 codes on flat diffuse faces, SH irradiance against the viewer's Lambertian cube (std.prism.019). |
  | BrainStem (and its Meshopt variant) | 0.0188 | 0.397 | 0.988 | Reference skinned-normal defect, as RiggedFigure (skinned mesh under a rotated node). |
  | CesiumMan | 0.0188 | 0.389 | 0.992 | Reference skinned-normal defect, as RiggedFigure. Fox, whose skinned mesh has no rotated parent, scores 0.0033 (covered 0.079). |
  | RecursiveSkeletons | 0.0164 | 0.053 | 0.997 | Was 0.0639: primitives without normals were shaded smooth; fixed in this run (flat normals, std.prism.019). The rest is edge aliasing on thin boxes. |
  | DiffuseTransmissionPlant | 0.0139 | 0.162 | 0.989 | The two firefly point lights are animated but Prism's animation did not move light nodes. Fixed: the pose moves every node item, lights included; now FLIP 0.0069, covered 0.078 (std.prism.025). |
  | NodePerformanceTest | 0.0137 | 0.268 | 0.838 | Thousands of sub-pixel nodes: coverage and aliasing of tiny triangles under 4x MSAA, Prism's box resolve of HDR samples (std.prism.019). |
  | CompareAnisotropy | 0.0135 | 0.134 | 0.998 | Anisotropic environment reflection at grazing angles: the rim of the second sphere (std.prism.020). |
  | IridescenceLamp | 0.0135 | 0.114 | 0.996 | Was 0.0156 with IoU 0.86 before the matte coverage. Rest: glass bulb transmission and the iridescent base (std.prism.020). |
  | TextureSettingsTest | 0.0133 | 0.074 | 0.999 | Every row passes; errors only on glyph edges: texture minification, Prism's 16x anisotropic filtering against SwiftShader's sampling. Not a defect. |
  | ChronographWatch (KTX-BasisU, 0.0115 plain) | 0.0129 | 0.097 | 0.998 | The dial under the watch glass is brighter and crisper in Prism: transmission and Fresnel of the cover glass (std.prism.020, 028). |
  | ToyCar | 0.0128 | 0.175 | 0.996 | Sheen of the red cloth, more saturated, as SheenChair (std.prism.020). |
  | SheenWoodLeatherSofa | 0.0127 | 0.105 | 0.997 | Sheen fabrics, as SheenChair (std.prism.020). |
  | VertexColorTest | 0.0126 | 0.071 | 0.998 | Every check passes; a slight hue shift on the blue panel and check-mark edges (std.prism.019 diffuse light, aliasing). |
  | CompareSheen | 0.0122 | 0.117 | 0.998 | The sheen sphere's rim glow is weaker in Prism (std.prism.020). |
  | PointLightIntensityTest | 0.0120 | 0.073 | 0.995 | Point light falloff and colors match; errors on the small unlit labels' text and frame edges (filtering, aliasing). |
  | SpecularTest | 0.0120 | 0.072 | 0.990 | Specular spheres match closely; errors on label text and sphere edges (filtering, aliasing; std.prism.020 for the colored specular row). |

  The skinned-normal defect of the reference inflated the animation tier's covered FLIP: three of
  its eight scenes (and BrainStem's Meshopt variant) cannot match without copying the defect.
  `scenes.json` now flags those four variants with `referenceDefect: skinned-normals`, a defect
  of the top-level `referenceDefects` that names the package and the versions that have it
  (`@khronosgroup/gltf-viewer` 1.2.0, the vertex shader multiplying the skinned normal by the
  mesh node's normal matrix). The scenes still render and score; the report shows the defect
  beside them, the tier means leave them out, and `compare` lists their image changes as
  `flagged` unless `--include-reference-defects`. Pinning a version the defect does not list
  scores them again. Prism is not changed to match.
- Evidence: the Sample Viewer has image-based lighting only, so it cannot judge global
  illumination. The manifest's `gi` entry adds fixtures that can: `sponza` reuses the pinned
  Sponza files under rigs the manifest owns (`noon` and `afternoon`, a 100000 lux punctual sun at
  two positions under a constant sky, and `lamp`, one 2000 cd point light at night) and five
  pinned cameras. `gireference.py` renders the ground truth with the pinned Mitsuba 3.6.4
  (`llvm_ad_rgb`, `volpath`, 12 vertices, a BSDF with the formulas of `shadeLight`), both the full
  transport and the direct light of the punctual emitters, cached by manifest entry, settings and
  source; `prismbench -sky` renders the same rig through `Prism.Renderer` and saves linear
  brackets; `run.py gi-reference` and `run.py gi-run` score each view (README, "Global-illumination
  fixtures"; baseline in std.prism.023). The direct light, which Prism computes as the reference
  does, agrees within 0.3 to 7 % under the sun and 4 to 17 % under the point light, which validates
  the conversion, the camera and the shadow maps.
- McGuire's Crytek Sponza has its own in-repository Vulkan lighting benchmark. The external
  quality ladder uses Khronos Sponza and its Mitsuba reference.
- Next: pin a Sample Viewer release without the skinned-normal defect once one is published, and
  drop the flag (the defect lapses by itself when the pinned version changes). Compare frames at several animation times,
  not only time zero, once the reference can be stepped the same way. Run the scenes with
  punctual lights a second time with Prism's shadows on, as their own measure, since the reference
  has none. Add Filament and Babylon.js as further references. Add an optional tier for large
  published environments (Intel's Sponza with its curtains and ivy, Amazon Lumberyard Bistro,
  other NVIDIA ORCA scenes, McGuire's San Miguel). The benchmark README lists
  [external sources and Cloud import steps](../bench/render-benchmark/README.md#external-scenes).
  Add a repeatable forward-transparency campaign for Vitrine, Bistro, Commercial Refrigerator,
  A Beautiful Game, Stained Glass Lamp and ChronographWatch. Pin the original assets, camera
  paths, daylight or punctual-light rigs, exposure and reference settings beside each scene
  in the [benchmark documentation](../bench/render-benchmark/README.md#forward-transparency).
  Score the affected regions as well as the whole image. Check reversed submission, motion
  and disocclusion. Use Cycles for transport and a real-time reference that supports the
  effect being scored, including off-screen reflections for the glass tests. Record importer
  and reference limitations with the captures. Keep the large assets in the external cache.
  The [Intel Arc corpus](../bench/render-benchmark/reports/intel-arc-corpus.md) scored all 90 scenes and gives
  the median and p95 of each active pass. Repeat this configuration on comparable desktop NVIDIA,
  AMD and Intel GPUs, and capture the glass ray passes with traced lighting enabled.
- Done when: one command produces, on a GPU machine, a report with an image score and frame
  times for every scene of every tier, and a change to Prism is judged by the score and the
  times it moves.
- Related: std.prism.006, std.prism.008, std.prism.019, std.prism.020,
  std.prism.022, std.prism.024, std.prism.025

### std.prism.019 — Shade like the reference glTF renderers

- Evidence: the forward shader lit a surface with one key light and a sky and ground hemisphere, and
  the Compare* conformance scenes looked flat next to their reference images. The image-based
  lighting it needs exists in `src/lighting/`: `Prism.EnvironmentBaker` turns an equirectangular
  radiance image into a `Prism.Environment` through the device contract, with no compute shader: a
  radiance cube with its mips, a GGX-prefiltered specular cube (the Sample Viewer's 256 texels and
  16-texel last level), and the split-sum BRDF table. `Prism.Environment.glslSource` holds the
  Sample Viewer's `getDiffuseLight`, `getIBLRadianceGGX` and `getIBLGGXFresnel` with Fdez-Aguera
  multiple-scattering compensation.
- Decision: diffuse light is nine spherical-harmonic coefficients (bands 0 to 2, convolved with
  the clamped cosine over pi) in a 9 by 1 float texture, not the Sample Viewer's Lambertian cube.
  Irradiance is low-frequency, so L2 harmonics keep its average error near one percent
  (Ramamoorthi and Hanrahan 2001, also Filament's choice); 27 floats per probe let a grid of
  thousands of lighting probes (std.prism.023) share the representation and its GPU projection,
  where a cube per probe would not fit. Very directional environments (an unclipped sun) can ring
  negative; the shader clamps at zero.
- Decision: with no environment given, the renderer bakes a procedural neutral studio
  (`Prism.Environment.studioImage`: a gray cyclorama brighter toward the zenith over a darker
  floor, a key, a fill and a top soft box), so materials read correctly without an HDR file and
  without shipping one. `Prism.Renderer.setEnvironment` bakes a caller's HDR instead; the last
  few baked environments stay cached, keyed by a hash of the image and the options, so switching
  back bakes nothing. `Prism.RenderSettings` adds the environment's intensity and rotation, an
  optional headlight, and `background`, which draws the environment's radiance behind the scene
  instead of the clear color.
- Progress: frames render in linear HDR. The forward pass writes pre-exposed radiance into a
  multisampled RGBA16F scene color; the output pass resolves it, applies the tone mapper of
  `Prism.RenderSettings` (the Khronos PBR Neutral reference by default, the Sample Viewer's ACES
  Hill fit, or a plain clamp), encodes sRGB exactly, and composites over the display background
  by coverage. `Prism.Exposure` derives its scale from EV100 or from aperture, shutter time and
  ISO. Surfaces are lit by the bound environment through the material functions of
  `src/renderer/shaders/material.glsl` (std.prism.020), times occlusion; the hemisphere is gone.
  An OpenGL white furnace test checks that a white dielectric and a smooth white metal under a
  uniform environment reflect what an unlit white surface shows. Side by side with the reference
  screenshots, `DamagedHelmet`, `FlightHelmet`, `MetalRoughSpheres` and the Compare* scenes read
  as the same materials; remaining differences come from the reference environment, which is not
  in the corpus, and from the camera framing of the benchmark.
- Cost: on llvmpipe at 1280 by 720, interleaved with the previous build on a loaded sandbox
  (best of three frames), DamagedHelmet takes about 2.5 times the hemisphere shader (220 to 285
  against 88 to 109 ms); 16x anisotropic filtering is most of the gap on a CPU rasterizer (1.8
  times without it), and the rest is the image-based lighting and the depth prepass. Sponza moved
  within the noise (283 against 266 ms in the quieter run). On a GPU anisotropy is close to
  free; the numbers are recorded to compare later changes, not to tune for llvmpipe.
- Progress: direct and image-based light take three terms beyond the Sample Viewer: specular
  antialiasing widens roughness by the screen-space variance of the normal (Tokuyoshi and
  Kaplanyan 2021) for the base and clearcoat lobes, direct GGX light is compensated for
  multiple scattering with the directional albedo of the split-sum table (Fdez-Aguera 2019, as
  the environment already is), and specular occlusion follows Lagarde's approximation from the
  ambient occlusion. A stage that defines `PRISM_AMBIENT_OCCLUSION` and
  `ambientOcclusion(Surface)` hands in a bent normal and visibility (the hook for a later GTAO
  pass); without it the material's occlusion texture is the visibility and the normal the bent
  normal.
- Evidence: benchmark of 2026-12-11 under the reference's lighting (std.prism.018): the
  conformance tier scores a mean FLIP of 0.0091 (covered 0.066) and the assets tier 0.0077
  (covered 0.086); the Compare* scenes score 0.0046 to 0.0136. Primitives without normals were
  shaded with smoothed vertex normals where glTF requires flat ones: RecursiveSkeletons went from
  FLIP 0.0639 to 0.0164 once the forward shader took the triangle's normal from the derivatives of
  the world position (`ShaderKey.FlatNormalBit`, tested in `tests/cases/integration/materials.swg`).
  Remaining, by scene: MultiUVTest 0.0190 and VertexColorTest 0.0126 show a uniform shift of 1 to
  3 codes on flat diffuse faces, the L2 harmonics against the viewer's Lambertian cube;
  NodePerformanceTest 0.0137 (IoU 0.84) is sub-pixel geometry, measured while a box resolve of
  HDR samples weighed bright samples more than the reference's resolve of display values (now
  tone-mapped weights, below; not yet scored again).
- Decision: the specular cube is prefiltered by filtered importance sampling (Colbert and
  Krivanek) whose samples read the radiance mip one level finer than their footprint, with 256
  samples per texel on the sharpest filtered level and twice as many on each rougher one (the
  studio takes 128). Reading the mip of the full footprint, as the Sample Viewer does with 1024
  samples on every level, blurs the lobe by a bias that only falls as 1 / samples. Against the
  converged integral (16384 samples), RMS error per level from roughness 0.25 to 1 on
  Cannon_Exterior: 0.56/0.78/1.24/1.96% before, 0.54/0.42/0.36/0.33% now; studio
  1.25/1.73/2.79/4.67/8.48% before, 1.20/0.96/0.79/0.68/0.61% now. Two levels finer is better
  still on smooth panoramas (0.45% to 0.18% with 128 samples) but lets a small bright sun alias
  between samples (8% to 37% on a synthetic 1.8-degree sun of radiance 2000, against 2% to 32%
  before and 3% to 9% at one level finer). DamagedHelmet renders within 1/255 of the previous
  bake under Cannon_Exterior and 6/255 under the studio (mean FLIP 0.0003 and 0.001).
- Cost: baking on lavapipe (4 shared cores), each step submitted and waited for: Cannon_Exterior
  (1024 by 512, 256-texel cubes) loads in 5 ms, uploads and draws its radiance cube with mips in
  35 ms, prefilters its specular cube in 1.1 s (2.5 to 2.75 s with the former 1024 samples), its
  sheen cube in 55 ms and its harmonics in 3 ms; the BRDF table (256 texels, 512 samples) takes
  about 200 ms and the studio 0.26 s. On a GPU each of these is a few milliseconds; the numbers
  order the work, not its absolute cost.
- Decision: baked environments and the BRDF table are cached on disk
  (`Prism.EnvironmentBakerOptions.cacheDirectory`, `src/lighting/environmentcache.swg`), one
  versioned file per result: a header (magic, version, kind, key, payload size and xxHash64), then
  the radiance, specular and sheen cubes in their format (16-bit floats by default) and the
  harmonics. The key hashes the image, the options, the device identity
  (`Prism.DeviceFeatures.identity`: vendor, device, driver version) and the filter shader sources,
  so another driver or shader never reads a stale result; a file of another version or key, or a
  damaged one, is baked again and replaced through a temporary file renamed over it. A cached
  environment costs a file read and an upload on the renderer's thread, bit-identical to the bake
  (Vulkan tests compare every texel). The renderer puts cooked content in `cache` under
  Prism's default cache root, beside the device's SPIR-V and pipeline caches. Windows uses
  `%LOCALAPPDATA%/Swag/Prism`; when local application data is unavailable, the root is
  `swag-prism` under the temporary directory. Tests use no implicit cooked-content cache.
  The renderer bakes the studio at the
  first frame without an environment, not in `Renderer.create`. Measured on lavapipe with
  DamagedHelmet at 640 by 360 under Cannon_Exterior (`prismbench -environment`, quiet machine,
  three runs each): device open and renderer 0.25 s, environment 1.05 to 1.3 s before; 0.23 to
  0.27 s and 0.87 to 1.09 s on a cold cache; 0.11 s and 0.05 s once cached. `Renderer.create`
  alone: about 125 ms before (the BRDF table and the studio submitted, not waited for), 115 ms
  cold, 3.5 ms cached; a first frame lit by the studio 0.28 s cold (the bake, then reading it
  back for the file) and 34 ms cached. A cold bake now waits for the GPU to read the result back:
  the cost the old path hid behind other work.
- Decision: the sheen filter draws half vectors from the Charlie lobe truncated at 45 degrees,
  the only ones that reflect the normal above the horizon (sampled whole, all but 2% of the
  samples were wasted at a sheen roughness of a third), and reads the radiance one level finer
  than the footprint. Against the converged integral for a 7-degree sun of radiance 40 (levels 1
  to 3 of a 32-texel cube): 8192 samples err by 26/4.9/2.8% before and 0.47/0.28/0.23% now; the
  default 64 samples by 59/40/36% before and 24/26/26% now, the noise of the samples on the sun
  (16% with 128, 9% with 256). CompareSheen goes from FLIP 0.0149 to 0.0145 against the Sample
  Viewer; SheenChair, SheenWoodLeatherSofa and ToyCar move within 0.0002.
- Progress: `Prism.ToneMapper.Agx` adds AgX (Sobotka's base transform, Wrensch's polynomial fit
  of its sigmoid, default look), with a Vulkan test that a gray ramp from -8 to +3 stops maps
  monotonically and that colors match a CPU reference. `Prism.RenderSettings.autoExposure`
  meters the scene: a compute pass builds a 64-bin histogram of log2 luminance over a half-size
  copy of the scene color, a one-thread pass averages it between the 10th and 90th percentiles
  (Unreal's histogram exposure), clamps the result to an EV100 range, applies the compensation
  and adapts toward it exponentially in time; the output pass reads the exposure from a buffer,
  so nothing goes back to the CPU. Off by default: manual exposure stays the reference. A Vulkan
  test checks the stored EV100 against a CPU meter of the same histogram for a uniform and a
  split image, within 0.001 EV.
- Progress: the environment cache is bounded and its write leaves the renderer's thread. Its
  files live in the local tier of the cook cache, which keeps `CookOptions.localBudget` (4 GiB by
  default) by evicting the least recently written or read files, those of keys no longer
  computed included; the first write of a process also removes the `.prismibl` files of the
  format before the cook cache, which no key reads and the cook cache never evicted.
  `IDevice.readTextureBytes` reads a level back as the texture stores it, so the cubes reach the
  payload without a round trip through 32-bit images, and `EnvironmentCache.write` hands the
  payload to a `Swag.Work` of the shared pool, which packs, compresses and publishes it through a
  temporary file renamed over the final one. A read of a result still being written waits for
  it; the renderer, the baker and the cache wait for pending writes before the cook cache goes.
  Headless tests cover eviction order, the budget at open and after a write, recency on read,
  old keys, the legacy files, a reader polling a file while it is written, and a drop with a
  write in flight. The bake still waits for the GPU to read the cubes back.
- Decision: the multisampled scene color resolves with tone-mapped weights (Karis): each covered
  sample weighs `alpha / (alpha + luma)` of its premultiplied radiance, which averages
  `c / (1 + luma(c))` and inverts it, while the coverage in alpha stays the plain average the
  output pass composites with (`src/renderer/shaders/sceneresolve.frag`). The device contract
  gained a custom resolve (`TargetDesc.resolve`): the Vulkan device leaves color image zero out
  of the attachment resolve and, once the last part of each pass over the target ends, draws the
  pipeline into it with the multisampled image on unit zero, so every reader of the resolved image
  (output pass, TAA and upscalers, screen-space copies, transmission copy, readbacks) sees the
  weighted value. A single-sample target, or a device that cannot sample that sample count,
  ignores it. Tested by `tests/cases/integration/sceneresolve.swg` (lavapipe: every pixel of a
  bright edge over a dark opaque background equals the analytic weighted value for the covered
  samples the box resolve counts; over uncovered samples the coverage stays the box share) and by
  the recorded wiring in `tests/cases/functional/renderer.swg`.
- Cost: on lavapipe (4 shared cores) a cleared pass over a 1280 by 720 target of four RGBA16F
  samples takes 14 to 15 ms with the attachment resolve and 20 to 25 ms with the tone-mapped one;
  a pbr-material-gallery frame at 1280 by 720 (screen-space effects off, read back) moved within
  the noise, 211 to 218 ms best and 252 to 256 ms median against 211 to 212 and 258 to 268 ms.
  The resolve runs after every pass over the scene color, the depth prepass included, whose
  result the forward pass replaces: as the attachment resolve did.
- Next: raise the sheen samples, or spend them by level as the specular filter does, once
  measured on fabric scenes (64 samples still err by a quarter on a small sun). Resolve the scene
  color only after the passes whose result a reader takes (not after the depth prepass), and score
  NodePerformanceTest again with the tone-mapped resolve. Extract the sun of an HDR environment into a directional light instead of clamping
  radiance beyond the 16-bit float range (which would also remove the sun aliasing above), and
  dering the harmonics. Score the Compare* and assets tiers against the Sample Viewer under its own
  environment once std.prism.018 can render it.
- Done when: the Compare* scenes and the assets tier match the glTF Sample Viewer under the same
  environment within an agreed FLIP score.
- Related: std.prism.018, std.prism.020, std.prism.023, std.prism.028

### std.prism.020 — Support every ratified glTF material extension

- Evidence: `Prism.Material` carries the parameters and textures of every ratified material
  extension and the importer fills them, with `KHR_texture_transform` and
  `KHR_materials_variants`; `Material.features()` and `Material.textureMask()` give the bits a
  shader permutation is built from. The renderer drew only the metallic-roughness core.
- Decision: material evaluation is a set of GLSL functions that do not depend on the pass
  (`src/renderer/shaders/material.glsl`): `evaluateMaterial` turns interpolated surface
  attributes into a `MaterialInfo`, and `shadeEnvironment`, `shadeLight` and `shadeEmission`
  turn it into radiance, after the glTF Sample Viewer's formulas and in its layer order. The
  opaque, transparent and any later pass (a visibility buffer resolve, std.prism.028) call the
  same functions. Material parameters are one std140 record per material in a material table
  (`MaterialRecord` in `src/renderer/forward/forwardpass.swg`), indexed per draw, with each texture's
  coordinate set and transform rows; it is laid out to become a storage buffer read by index when
  the Vulkan backend arrives. Blocks and samplers carry explicit set and binding numbers in a GLSL
  4.50 form (`src/renderer/shaders/prelude.glsl`) that a 3.30 prelude maps to names.
- Progress: the forward shaders read texture coordinate sets 0 to 3 with `KHR_texture_transform`,
  `COLOR_0`, the three alpha modes, double-sided lighting, emissive strength and unlit, then
  clearcoat, specular, IOR, sheen (the Charlie sheen albedo in the BRDF table's alpha channel
  and a Charlie-prefiltered sheen cube baked by `Prism.EnvironmentBaker`), iridescence,
  anisotropy, transmission, volume, diffuse transmission and dispersion, each a shader feature bit
  (std.prism.021). Transmission samples a copy of the opaque scene color with its mip chain,
  made by a declared render graph pass after the opaque passes, at a level chosen from roughness
  and IOR; transmissive surfaces draw in the transparent pass after it. Side by side with the
  reference screenshots, `CompareClearcoat`, `CompareSheen`, `CompareIridescence`,
  `CompareAnisotropy`, `CompareTransmission`, `CompareVolume`, `TransmissionTest`,
  `DragonAttenuation`, `SheenChair`, `ClearCoatCarPaint`, `IridescenceLamp`,
  `DiffuseTransmissionPlant`, `EmissiveStrengthTest`, `MultiUVTest` and `TextureSettingsTest`
  show each effect. An OpenGL test checks a texture transform and a second coordinate set.
- Progress: punctual, sun and area lights go through the same `shadeLight` with every layer.
  For area lights the base and clearcoat specular lobes are LTC integrals, diffuse the cosine
  integral of the shape; sheen, transmission, diffuse transmission and iridescence use the
  direction toward the light's center with its integrated irradiance, and anisotropic lobes the
  isotropic LTC of the geometric mean roughness. These approximations are documented in
  `material.glsl` (std.prism.022).
- Evidence: benchmark of 2026-12-11 (std.prism.018), materials tier mean FLIP 0.0096 (covered
  0.091), every scene rendered. Defects seen side by side with the reference, by scene and FLIP
  (covered FLIP): sheen is too saturated and too dark at the rim, the reference's fabric whiter and
  duller: SheenChair 0.0233 (0.266), ToyCar's cloth 0.0128 (0.175), SheenWoodLeatherSofa 0.0127
  (0.105), CompareSheen 0.0122 (0.117); suspect the sheen albedo scaling (the viewer reads
  `lut_sheen_E.png`) and the Charlie environment term. Anisotropic reflections differ at grazing
  angles on CompareAnisotropy's second sphere, 0.0135 (0.134). Transmission: the dial under
  ChronographWatch's glass is brighter and crisper than in the reference, 0.0115 (0.086); the
  bottles behind CommercialRefrigerator's door are blurred and offset differently, 0.0209 (0.124);
  the roughest column of TransmissionRoughnessTest is darker, 0.0118.
- Evidence: what transmission owes in those scenes, measured on copies of the scenes with the
  glass removed or changed, rendered by both renderers (1280x720, against one build). Most of the
  error is not in the glass: CommercialRefrigerator scores FLIP 0.0213 with its door glass and
  0.0197 without it, ChronographWatch 0.0149 with its cover glass and 0.0139 without it; the rest
  is the opaque interior, its lighting and the aliasing of thin bottles and dial marks. The glass
  part comes from how the Sample Viewer builds its transmission source: a 1024 by 1024 RGBA8
  texture of linear radiance, so values above one are clipped (the watch hands' highlights read
  darker through its glass), magnified without filtering at level 0 (its smooth glass shows the
  dial resampled, Prism's shows it sharp), mipmapped by a box filter and read at level
  `10 r`, a lobe that covers `2^(10 r) / 1024` of the width and of the height: wider than high on
  a wide view, where a refrigerator door of uniform roughness 0.4 shows horizontal streaks in the
  reference and round blur in Prism. Prism keeps the HDR copy at the view's resolution and a
  round lobe; these differences stay.
- Progress: rough transmission blurs over the same share of the view at every resolution. Prism
  read its copy at level `log2(max(width, height)) r`, a lobe of `max(width, height)^(r - 1)` of
  the view, which shrinks as the resolution grows (at r = 0.5, 1/36 of a 1280-pixel view and 1/62
  of a 3840-pixel one). The lobe now covers `(2^(10 r) - 1) / 2^10` of the view's mean extent
  `sqrt(width height)` beyond one texel (`transmissionFootprint` in `material.glsl`): the area of
  the Sample Viewer's lobe, round, and no blur for a smooth surface at any size. Vulkan tests
  (`tests/cases/integration/transmission.swg`) show it: behind a slab of roughness 0.7 a step
  rises over 0.102 of a 128-pixel view and 0.100 of a 512-pixel one (0.188 and 0.150 before);
  smooth surfaces and an index of 1 do not blur it; a volume turned 35 degrees shifts it to where
  the refracted ray leaves the thickness, given in node units (7.8 pixels predicted, 8.1
  measured, the same with half the thickness under a node scaled twice). Benchmark against the
  same build without the change: TransmissionRoughnessTest FLIP 0.0120 to 0.0116,
  CommercialRefrigerator 0.0213 and ChronographWatch 0.0149 unchanged, DragonAttenuation 0.0090
  to 0.0088, GlassHurricaneCandleHolder 0.0131 to 0.0137, CompareTransmission, CompareVolume,
  TransmissionTest, AttenuationTest, MosquitoInAmber, GlassVaseFlowers and USDShaderBallForGltf
  within 0.0001.
- Progress: the levels of the transmission copy keep the mean of the scene. The copy has the
  size of the view, whose levels are rarely halves of each other (720 rows give 45, 22, 11, 5, 2),
  and the linear blits of `generateMipmaps` read a fixed two by two neighborhood: five texels down
  to two read four of them and skip the middle one, and coarser levels compound it. On
  TransmissionRoughnessTest's frame the 1x1 level read 0.032 where the scene's mean is 0.040, the
  middle of the view, where the object is, lost; on a 200x120 view a white square in the middle
  read 0.36 instead of 0.017. A compute dispatch per level (`shaders/downsample.comp`, through
  storage images) now averages the exact area each texel covers, the box filter the Sample
  Viewer's power-of-two source gets from `generateMipmap`; a device without storage textures
  keeps the blits. A Vulkan test puts the roughest glass in front of a white square on black and
  in front of a white wall, at 200x120 and 160x90: it transmits the square's share of the view
  (0.045), where the blits gave 0.49. Benchmark against the build of the previous step:
  TransmissionRoughnessTest 0.0116 to 0.0112 (its two roughest columns from 47 and 40 codes to 53
  and 46 against the reference's 59 and 50, middle row), CommercialRefrigerator 0.0213 to 0.0211,
  the other transmission scenes within 0.0001. The Vulkan device bound a storage texture given
  to a texture unit with the read-only layout although it keeps storage images in `GENERAL`;
  the unit now takes the image's layout.
- Remaining for transmission, by scene, against the build before these two steps:
  TransmissionRoughnessTest 0.0120 to 0.0112, CommercialRefrigerator 0.0213 to 0.0211,
  ChronographWatch 0.0149 and IridescenceLamp 0.0155 unchanged (their error is outside the
  glass: the lamp's shade and the watch's metal), GlassHurricaneCandleHolder 0.0131 to 0.0137
  (its thick glass rim, attenuated to near black, reads slightly less blurred). The gaps that stay
  are the differences of the Sample Viewer's source listed above, chiefly its lobe stretched with
  the aspect of the view. A physically based blur would grow with the distance from the surface
  to what it refracts, read from the scene depth, as the volume thickness of the next step would.
- Evidence: on AnisotropyBarnLamp with the same camera and constant sky, the clear bulb nearly
  disappears in Prism. It has a dark silhouette in Babylon.js and a visible glass outline in
  Cycles. The bulb has no ambient occlusion texture, and the node is unscaled. A bounded
  ray-query grid restores a smooth pane's reflection of an off-screen panel, but does not
  change the bulb. On the isolated bulb mask, the Cycles transmission pass supplies about
  90% of the luminance. A two-interface prototype on the same camera lowers the bulb crop's
  mean absolute display error from 13.94 to 12.65 codes even at full resolution, with much
  of the outline still missing. The raster path uses the prefiltered environment for projected
  exits outside the opaque scene copy. Separate the exit Fresnel and subsequent internal paths
  in the bulb reference before adding rays to the real-time path.
- Evidence: the amber beads of the intact Stained Glass Lamp are lit mainly by transmission.
  With the aligned Cannon Exterior panorama at 640x400, yaw -30, pitch 15 and vertical FOV
  45, the Cycles light passes attribute 82 percent of the linear luminance on the 1,118-pixel
  bead mask to transmission and 10 percent to glossy reflection. PBR Neutral display-linear
  mean luminance is 0.047 in Prism and 0.100 in Cycles. Reducing the Cycles transmission-bounce
  limit to one, two or four leaves 82, 86 or 98 percent of the reference luminance, respectively.
- A geometric trace of those pixel centers on the original asset finds 387 rays that leave the
  beads for the sky directly and 71 that do so after one internal reflection. For the direct
  exits, sampling the HDR along the exit direction yields mean linear luminance 0.124 after
  tint and both Fresnel terms. Sampling along the camera direction with the same weights
  gives 0.029, and Cycles gives 0.130 for the same pixels. The rest hit other geometry after
  exiting or need another intersection test. The bead draw's projected world bounds cover
  11,842 pixels in this view. The mirror grid's quarter-rate footprint has even one eligible
  sky-exit neighbor for only 245 of the 458 sky-exit pixels, before depth rejection.
  Prototype full-resolution exit queries within a fixed budget for small visible volumes.
  Compare two interfaces and one internal reflection against the same probe-lit scenes.
- The single-sample traced view now gives smooth volumes a full-resolution sky exit pass.
  Up to 40,960 dispatch pixels are admitted, including padding. The pass finds the entry and
  exit of the same instance and may follow one total internal reflection. Outgoing rays that
  hit geometry retain the layered scene copy, including when that geometry uses alpha blend.
  The nearest pane depth restricts the primary query where that depth is already available.
  The integration control checks the filtered sky, opaque and blended blockers, and the budget.
  Under the aligned panorama the amber mask mean rises from 0.047 to 0.082 in display-linear
  units (Cycles 0.100). Submission reversal matches at yaw -60, -30 and 0, and a camera orbit
  runs 18 frames. Vitrine, Commercial Refrigerator and A Beautiful Game match the previous
  pixels in three views each. The new pass takes a median 13.6 ms across three 640x400
  software Vulkan runs, down from 22.2 ms in the initial prototype before seeding the entry
  ray with the pane depth. Measure the pass on a hardware GPU and examine radiance from
  scene hits and longer internal paths on the remaining dark parts of the beads.
- Sky exit queries reject candidates behind the opaque G-buffer before tracing. With a
  nearest-pane depth image, that depth locates the candidate. A view without one uses the
  nearest depth of the projected volume bounds as a conservative lower bound. Deformed draws
  disable the bounds-based rejection. Views without opaque draws skip the extra depth read.
  A cropped volume-only depth pass preserved pixels, but the raster cost offset the ray
  savings on the lamp and increased the combined time on the sphere arrays. Reusing the
  existing depths preserves all twelve public-scene views and the lamp's reversed submission.
  At 640x400 on software Vulkan, the median of three pass medians drops from 13.53 to
  10.70 ms on the lamp, and from 7.35 to 6.50 ms on a sphere array partially hidden by
  an opaque panel. Both image pairs are pixel-identical.
- Progress: the glass reflection pass stores and dispatches only the workgroups covered by
  the projected glass bounds. It keeps the same camera rays and forward filter, including at the
  viewport edge. The mirror panel, the panel moved to the edge of the view and AnisotropyBarnLamp
  give identical pixels at 640x400. Software Vulkan pass medians in those views fall from
  0.83, 0.70 and 0.77 ms to 0.57, 0.45 and 0.54 ms; hardware timings are still needed.
- The glass reflection pass shades its reflected hits with the same direct-light evaluation as
  the opaque reflection tracer. It traces shadows for the directional lights already selected
  by the raster light grid, up to four, on the bounded mirror grid. The native regression uses
  a red panel outside the camera and a blocker on its light path. The lit panel and its shadow
  appear in Prism and Cycles. The Babylon.js test without world-space rays shows no panel.
  The reversed submission matches all pixels at yaw -12, 0 and 12 degrees. On software
  Vulkan at 384x384 with one directional light, the median of three glass pass medians is
  0.70 ms before and 0.75 ms after. Vitrine, Commercial Refrigerator, A Beautiful Game and
  Stained Glass Lamp under the shared panorama keep their previous pixels at three angles.
- The glass reflection pass finds point and spot lights in a world-space hierarchy over their
  positions. Bounding each branch's incident irradiance lets the traversal skip it once two
  stronger candidates have been found. The pass visits up to 24 nodes and traces up to two local
  shadows per reflected hit. It rebuilds the hierarchy when the local light records change.
  In the off-screen panel control, the mean red channel rises from 0 to 114 display codes.
  Cycles gives 126 and Babylon.js stays near zero in the same patch. A blocker darkens the
  panel in both Prism and Cycles. The captures match with 128 remote lights added, and 18
  orbit frames match after reversing submission. At 800x500 on software Vulkan, the median
  glass pass goes from 1.11 to 1.17 ms with one light and from 1.14 to 1.99 ms with 128 remote
  lights added. With 129 nearby lights the new pass takes 2.40–3.36 ms across three runs and
  matches across reversed submission. A dense group of nearby lights still needs a way to
  estimate contributions beyond the two selected lights.
- The hierarchy also bounds the range of each branch. The traversal skips the branch when
  every light center is farther from the hit than the longest light range. An unlimited
  member keeps the branch eligible. At 800x500 on software Vulkan, the median glass pass
  drops from 1.87 to 1.40 ms with 128 remote lights added. The single-light pass takes
  1.25 ms in both versions, and a compact group of 129 off-screen lights goes from 2.23 to
  2.27 ms. The two versions produce identical pixels in the four paired workloads.
- The foremost glass now traces a GGX sample above roughness 0.1 within its existing ray grid.
  Four neighboring cells cover different strata, which rotate when the view accumulates frames.
  The forward resolve uses a depth-aware tent for the glossy samples and fades to the probe or
  environment reflection between roughness 0.25 and 0.30 at the default limit. A missed ray
  leaves its share to that fallback. The smooth glass keeps its four-tap resolve. The rear pane
  uses its probe and environment fallback because the grid represents the nearest pane.
- The direct transmission lobe now requires light behind the glass and beyond the refraction
  exit. The two placements of the punctual control isolate that lobe from specular reflection.
  In the off-screen panel view at roughness 0.18, the mean red signal above green and blue in
  the central patch rises from 0 to 81 display codes. Cycles gives 84 with the same camera and
  lamp. Reprojecting reflections through the virtual hit reduces the mean frame-to-frame
  change at the reflected panel's edges from 7.1 to 2.3 display codes in an 18-frame orbit.
  History is rejected when placements move, so an animated reflection needs the reflected
  target's previous position to get the same benefit.
- At 800x500 on software Vulkan, the median sum of the glass passes for the roughness 0.18
  control is 11.20 ms before and 13.62 ms after. For the 32-pane control at 384x384 the sum is
  220.37 and 208.33 ms. The refrigerator's opaque forward medians are 35.08 and 35.10 ms.
- Progress: with the G-buffer available, transmission reads its opaque depth at the projected
  exit. A sample in front of the glass falls back to the unobstructed view at the entry pixel.
  The Vulkan regression moves a red card from in front of a clear pane to behind its exit point.
  The card's screen-space duplicate disappears in the first position and its refracted image is
  visible in the second. The existing G-buffer supplies depth without another pass or ray.
  The lookup also checks the four contributing texels of the bilinear footprint. A foreground
  tap uses the view through the entry point, with the existing clamped G-buffer sampler.
  The native control removes a 13-code fringe at the silhouette, while the card moved behind
  the pane stays visible. Reversing submission gives identical images at yaw -12, 0 and
  12 degrees. At 512x512 on software Vulkan, three median transparent pass samples range
  from 4.94 to 5.16 ms before the fix and from 4.89 to 5.19 ms after it. In the three views
  each of Commercial Refrigerator, A Beautiful Game, Stained Glass Lamp and Vitrine, at most
  0.34 percent of pixels change by more than two display codes.
- Traced reflections carry light through a smooth, fully transmitting thin pane along the original
  ray. The traversal retains the nearest eligible pane before the shaded hit and applies its base
  color and dielectric Fresnel without another ray. A Vulkan regression compares a green pane with
  an opaque pane in the same position. On ChronographWatch, the mean displayed luma of the dial
  rises from 17.9 to 34.5 codes out of 255 (42.2 in the Sample Viewer); the original GLB's hands and
  gold numerals are visible under the glass in the hybrid path. At 640x400, whole-frame FLIP falls
  from 0.0495 to 0.0449 on the plain GLB and from 0.0495 to 0.0456 on the KTX-BasisU variant. The
  vase, hurricane candle holder and commercial refrigerator have the same scores.
  [ChronographWatch GLB and reference image](../bench/render-benchmark/README.md#modern-material-references)
- The forward glass reflection accumulates the tint and Fresnel transmission of up to two
  thin sheets on the reflected leg. The off-screen panel control retains 79 percent of its
  green radiance through one sheet against 83 percent in Cycles, and 44 percent through two
  against 60 percent in Cycles. Paths with three or more sheets before the hit and paths through
  rough or thick glass still use the forward fallback. Keep those cases distinct when comparing
  multiple panes with a fixed ray budget.
- The shadow ray from a hit in a forward glass reflection to a punctual or directional light
  transmits through up to two smooth thin sheets. It stops at an opaque hit or a third sheet,
  using the same query. Transmission on the reflected and light paths multiplies independently.
  The Vulkan control covers clear and blocked light, one and two light filters, overflow, and
  a different sheet on each path. On the lit off-screen panel, the mean absolute linear RGB
  error against Cycles goes from 0.076 to 0.021 for one light filter and from 0.043 to 0.016 for
  two. The Babylon.js 9.39 OIT capture shows the punctual highlight without the off-screen
  panel's reflection. At 800x500 on software Vulkan, the median glass reflection pass goes
  from 3.00 to 3.13 ms with one filter and from 7.72 to 7.97 ms with 32 filters. The Sponza
  control schedules no glass reflection pass and its images match.
- Alpha blend films encountered on that shadow ray multiply their uncovered fractions. The
  off-screen panel with 12 films at 16 percent opacity retains 9.5 percent of the unobstructed
  signal in Prism and Cycles with 32 transparent bounces. With a green pane plus a 50 percent
  opacity film, Prism retains 44 percent of the green-pane signal and Cycles retains 21 percent.
  Isolate the film's effect on Cycles shadow caustics before using the mixed result to tune
  Prism's transmission.
- The reflected ray composites the nearest two unlit blend films in depth order. A thin
  sheet filters the film radiance behind it. Lit films and the tail beyond the two retained
  films still sample coverage. Blender's glTF importer exposes unlit materials only to camera
  rays. The mirror comparison also exposes those films to singular reflection rays while
  keeping the authored colors and opacity.
- On Mesa lavapipe 25.0.7 the watch clasp's anisotropic base-color fetch returns a non-finite
  value over 1,078 pixels. Those pixels render white even with the environment intensity at zero.
  The same executable and GLB on lavapipe 26.1.6 give black at zero intensity and a finite silver
  reflection with the benchmark environment. Babylon.js 9.39 shows a silver clasp and reads
  the same baked occlusion there. The Khronos Sample Viewer shows a darker clasp. Use the
  updated driver for these comparisons.
- Evidence: a depth-scaled Snell/GGX cone makes a near and a far stripe pattern distinguishable
  through the same frosted pane. The far pattern's display contrast is 49 codes with one filtered
  sample and 56 with two GGX quantiles, against 58 in Cycles and 26 with Prism's current fixed
  footprint. Babylon.js gives 174 at both distances. The prototype makes the refrigerator's
  bottles too sharp: its FLIP against the Sample Viewer rises from 0.0375 to 0.0411, and its mean
  luma error in the door region against Cycles rises from 25.4 to 29.6 codes. Keep the existing
  filter until the cone accounts for more than the nearest depth at its center.
- Evidence: generated tangents are not the cause of CompareAnisotropy's cap. The importer now
  generates missing tangents with MikkTSpace (`Primitive.generateTangents`, `src/scene/geometry/mikktspace.swg`)
  instead of the renderer's per-vertex average. In devmode its corners match the Sample Viewer's
  MikkTSpace build to 6e-7 on the 18 corpus scenes that need generated tangents, except one
  SheenWoodLeatherSofa corner that a double-precision port of the C code also gets differently.
  Release, which contracts into fused multiply-adds, also flips 51 of PlaysetLightTest's 367,383
  corners and one of DamagedHelmet's, on near-degenerate faces. Rendered before and after, 15 of
  those scenes and three with stored tangents keep the same FLIP to 0.0001; CompareAnisotropy
  stays at 0.0149 (covered 0.148) with at most 5 codes changed. In a
  close-up, the reference's spiral cap still shows bright radial wedges and Prism's weaker wedges
  under concentric rings. The generation adds about 130 ms to ToyCar's import (108,936
  triangles, 42 to 175 ms) and 115 ms to PlaysetLightTest's (129,693 triangles).
- Progress: emissive strengths above the display range glow through
  `Prism.RenderSettings.bloom`: the downsample chain of Jimenez 2014 (13 taps, the Karis average
  left out so the chain keeps the mean) and a tent upsample, in compute over storage buffers,
  mixed into the scene color as `color * (1 - k) + bloom * k`, which conserves energy. A Vulkan
  test lights an 8 by 8 square in a 64 by 64 frame and checks that the chain keeps its mean
  within 0.1 percent over four levels and that the displayed total stays within 2 percent.
  Emissive surfaces also light the scene as area lights (std.prism.031).
- Decision: the sheen is one lobe everywhere, Charlie with the visibility of Estevez and Kulla.
  The prefiltered sheen light is scaled by that lobe's directional albedo, the same value the
  layers under the sheen lose (`iblSheenAlbedo`), clamped to one where the visibility fit
  overshoots at low roughness and grazing angles. Before, the light was scaled by the albedo of
  a Charlie lobe with Ashikhmin's visibility, as the Sample Viewer does, which differs from the
  share removed by up to a quarter of the light: under a uniform environment a white sheen over a
  white layer reflected 1.17 of the light at sheen roughness 0.3 seen at cosine 0.2, and 0.93 at
  roughness 1 and cosine 0.5. `tests/cases/integration/environment.swg` checks that white
  furnace and the table against an independent integration of the lobe.
- Evidence: the sheen differences with the reference come from the reference. Decoded, the Sample
  Viewer's `lut_sheen_E.png` holds the sRGB encoding of this directional albedo (to three
  decimals for sheen roughness 0.4 to 1, with the roughness clamped near 0.26 below), and the
  viewer reads it as linear: at roughness 0.5 seen at cosine 0.5 the base layer loses 0.47 of its
  light instead of 0.19, hence the whiter, duller fabric. Its Charlie table (`u_CharlieLUT`, baked
  in `ibl_filtering.frag`) draws half vectors from the Charlie distribution without dividing by
  their density, and evaluates the distribution with the perceptual roughness where the samples
  use its square, so its sheen light is 10 to 40 percent above the integral of its own lobe (1.65
  against 1.19 at roughness 0.1, cosine 0.05). Neither is reproduced. The consistent lobe moves
  the four sheen scenes further from the reference (2026-12-11, FLIP and covered FLIP, before ->
  after): SheenChair 0.0233 (0.266) -> 0.0260 (0.297), SheenWoodLeatherSofa 0.0132 (0.108) ->
  0.0145 (0.119), ToyCar 0.0132 (0.181) -> 0.0166 (0.228), CompareSheen 0.0123 (0.117) -> 0.0149
  (0.141); no other scene of the corpus has a sheen, and the GGX channels of the table are
  unchanged. These scenes cannot pass the image score against this reference without copying its
  defects; they need a reference that integrates the lobe.
- Evidence: the anisotropic GGX (distribution, height-correlated visibility, `alphaT = mix(alpha,
  1, strength^2)`, `alphaB = alpha`), the direction from the texture and rotation, and the bent
  normal of the image-based term are the Sample Viewer's formulas. CompareAnisotropy's second
  sphere still differs: on its spiral cap the reference shows bright radial wedges, Prism a darker
  cap with concentric rings. Suspect the tangent frame on the cap, where the texture coordinates
  converge: Prism averages face tangents per welded vertex (`computeTangents` in
  `src/renderer/renderer.swg`), the viewer unwelds the mesh and runs MikkTSpace.
- Next: on CompareAnisotropy's spiral cap, compare the anisotropy direction and strength Prism
  reads from the anisotropy texture with the Sample Viewer's, then the normal map's ring grooves
  under its sampling; the tangent frame already matches. Add
  `KHR_materials_variants` switching from the viewer; volume thickness from the scene's depth
  instead of the authored factor alone.
  For mixed reflections, extend the ordered path to lit alpha layers using the existing
  material, probe and light evaluation. Measure how to share the shadow-ray budget between
  layers. Test colored lighting and film composition with a moving camera, a moving film and
  a moving reflected object. Reduce the remaining noise beyond the two retained films.
  Compare the mixed film and tinted-glass shadow with and without Cycles shadow caustics.
  Measure reflected detail and history rejection on the watch's dial, hands, numerals and clasp,
  and at the edges of glossy panes. Use the intact Commercial Refrigerator to check rough
  refraction at several depths and the rejection of foreground samples. Use the closed glass
  in A Beautiful Game to check exit distance and chromatic attenuation. On the Stained Glass
  Lamp, separate radiance after the exit from the contribution of subsequent internal paths,
  then test the missing bead energy under the existing ray budget. Measure the effect of more
  than two thin sheets, rough sheets and closed volumes in reflection and light paths before
  changing the current fallbacks.
- Evidence: `transmissionSample` tests the four opaque depths at level zero before sampling
  the color at the roughness-dependent LOD. A foreground card outside those four depths can
  still contribute to the coarse color mip that the glass reads. Add a rough pane over a
  blue backdrop and move a red opaque card through the outer part of its refraction footprint.
- Done when: every scene of the materials tier passes the image score of std.prism.018.
- Related: std.prism.013, std.prism.019, std.prism.021, std.prism.028

### std.prism.021 — Compile shaders and pipeline states without hitches

- Evidence: the renderer compiles one GLSL program per pipeline on the device thread. A material
  model with extensions, skinning, morphing and alpha modes needs many permutations, and
  compiling them on first use stalls a frame.
- Progress: a pipeline is named by a 64-bit `ShaderKey` (`src/renderer/forward/pipelinecache.swg`): the
  texture slots a material reads, its feature bits, alpha mode, the primitive's vertex streams,
  double-sidedness, mirroring, the pass and multisampling. Material factors are not in the key;
  they come from the material table. The depth prepass keeps only the bits that decide coverage,
  so every opaque material shares a few depth pipelines. `PipelineCache` compiles a key the first
  time it is met and keeps it for the life of the renderer, and `Prism.Renderer.upload` warms it
  with the permutations of the scene's materials, so frames of a loaded scene compile only the
  mirrored variants they meet. A recording test checks that materials differing only in factors
  share one pipeline and that later frames compile nothing.
- Progress: interactive Vulkan views queue the material shaders and their native pipeline state
  for the pass's attachment formats and sample count. A frame draws the materials that are ready.
  Graph recording, Vulkan encoding, light-grid building and shadow culling join only their own
  partitions, so the render thread cannot pick up an unrelated mesh or texture cook.
- Measured: at 960×540 in High with GI, the streamed Crytek Sponza fixture at cold cache stalled
  for up to 6.52 s after its first frame. Two runs with the changes above kept subsequent frames
  under 50 ms during streaming and reached full detail in 4.08–4.40 s (previously 13.53 s). Another
  run showed much longer GPU timings and frame waits, for a cause still unverified. In each run
  with the changes, all 38 shader stage compiles after the first frame ran in the background.
  The 986 MB Bistro exterior kept subsequent frames under 50 ms through the 1,200-frame run, with
  12 shader stages cooked in the background. Streaming was still underway at the cutoff, with
  11 primitives reported as failed.
- Progress: `Prism.View.start` returns before Vulkan and the renderer open on the view thread.
  Swag Scope launches the scene import in parallel, presents its opening indicator until the
  first frame and retains any opening failure until the workers have retired. In a cold Bistro
  comparison, the asynchronous call returned in 0.3 ms and import finished at 119 ms. The
  waiting call returned in 1.37 s, before starting import.
- Progress: `Renderer.create` prepares the pipeline of every fixed pass the device runs, whatever
  the settings select (`RendererOptions.preparePipelines`): `VulkanDevice.preparePipeline` and
  `prepareComputePipeline` cook the stages and build the native pipeline as jobs of the shared
  task pool, and `createPipeline` or `createComputePipeline` of the same stages and state takes
  the built pipeline, or waits for its job instead of compiling twice. `Vulkan.Shader.Compiler`
  keeps one shaderc compiler per concurrent compilation, so the jobs compile in parallel. On
  lavapipe, the cold Sponza first frame compiled 24 fixed stages and created their native
  pipelines on the render thread (one probe trace pipeline alone took 279 ms); with the
  preparation it compiles none (`blockingCompiles`), waits for 4 to 7 jobs still running
  (`awaitedPipelines`) and adopts 35 of 58 prepared pipelines. The first-frame time stayed within
  the noise of the shared machine (cold, alternated, three runs each: 2.74 to 3.14 s before, 2.79
  to 3.33 s after; warm: 2.16 to 3.01 s before, 1.71 to 2.83 s after): at 960×540 in High the
  frame itself dominates. An integration test checks that frames after the preparation compile
  nothing on their thread and wait for nothing, and that a second run compiles nothing.
- Progress: the prepared jobs first went to the pool all at once. The pool admits background
  work in submission order, so the decode of a streamed image submitted after them waited until
  the driver had built every prepared pipeline: on lavapipe the world streaming test's first
  texture stayed decoding for more than 1,000 frames, against 3 frames without the preparation.
  The device now keeps two prepared jobs on the pool and submits the next as one finishes; a
  creation that comes before its job started builds the pipeline itself. The decode then waits
  for at most the two jobs ahead of it: about 120 frames of the same test on the shared machine.
- Evidence: on Windows Intel Arc 7D55 (101.9261), creating the two general probe trace pipelines
  for Courtyard took 26 s and 29 s with overlap. A separate 75 s delay reproduced in the first
  acceleration-structure build barrier with a single triangle and no application shader.
  An interactive renderer now primes this driver on a private command buffer and can display
  frames with software traversal while it finishes. Probe passes compile only the selected
  traversal and can omit coverage, transmission and glossy sampling for an opaque diffuse scene.
  The first build still stalls in the Intel compiler with indirect builds, a dedicated compute
  queue, or a single AABB or unindexed triangle. This device has no host build capability.
  A local BLAS and TLAS cook for small static scenes bypasses construction, including address
  relocation and Vulkan compatibility checks. With a cold driver cache, Intel still compiles the
  deserialization kernels when the first copy is recorded. Prism can show a software preview while
  it does so. Diagnose where that compile can be avoided when the driver has not cached it.
- Evidence: on the same Arc, one Bistro frame stalled for 49.3 s after assets had become ready.
  Of 75 instruction-pointer samples on the busy thread, 58 were in the Intel shader compiler
  and 14 in its Vulkan driver. Starting with an empty native pipeline cache and warm asset and
  SPIR-V caches also produced long driver compilations. The second run with that cache reached
  full detail in 16.4 s, compared with 64.4 s in the first. Trace the native calls that trigger
  these compilations at first use.
- Native call trace: a Bistro frame spent 42.408 s inside `vkCmdPipelineBarrier2` and a later
  frame spent 7.966 s in `vkCreateComputePipelines` for `probetrace.comp`. Streamed BLAS
  recording and submission now run on a separate worker. The frame polls completion and
  temporarily limits software probe updates while the hardware path is pending. With a
  controlled 42.408 s delay on that worker, the assets reached full detail in 19.30 s, the
  render loop advanced by more than 990 frames during the delay, and hardware probes resumed
  afterwards. Two runs after the driver had cached the native code reached full detail in
  14.59 and 17.92 s, with no frame over 250 ms.
- Evidence: the `Prism Proxy` track puts the first Bistro batch's recording and submission
  at 1 ms in some openings and 7.8 or 24.2 s in others. One 43 s capture presented frames
  and finished the geometry transfers without observing a completed native proxy batch.
  The first-batch spans pinned a 9.16 s stall on the Arc to recording the barrier after the
  build command. The build command, command-buffer end and submission together took 0.044 ms.
  Another recording entered that barrier and did not return before the capture ended.
  A streamed-only view warmed only the top-level builder. Recording the indexed opaque
  bottom-level fast-build variant on the proxy worker after presentation took 3.80 s in a
  Bistro capture. The first real proxy used the same preference and opacity, and its barrier
  took 0.081 ms. The frame was presented at 1.362 s and the first hardware probe ran on the GPU
  at 5.30 s. In a separate capture, the warmup barrier was still recording at 40 s. Compare the
  same builder on a second view in the process to see which driver preparation survives a new
  logical device.
- Evidence: in two same-name Scope launches of the Bistro on Arc, CPU declaration of the first
  graph took 109.30 and 135.54 ms. The sharpening pipeline took at most 0.01 ms. Debug overlays
  prepared every depth variant and built the HUD font's distance-field atlas on the frame thread.
  Overlays now create only the pipelines used by their draws. A worker prepares the CPU font atlas
  while Vulkan opens. Two captures put atlas preparation at 86.36 and 88.78 ms, entirely during
  instance creation. First graph declaration took 9.83 and 5.62 ms. Time to presentation still
  varies with startup work elsewhere.
- Next: state the attachments of the fixed graphics passes (output, copy, background, the
  environment filters), which still specialize their variant at the first draw: 7 variant misses
  on the Sponza first frame. Material permutations that depend on the frame's state (fog,
  ambient occlusion, probes) still compile on the frame path when material pipelines are not
  deferred. Reduce the remaining cost of trace variants for mixed materials and describe shaders
  once in a backend-neutral form to generate GLSL, SPIR-V and DXIL.
- Done when: opening every showcase scene compiles nothing on the frame path, and a second run
  loads every pipeline from the cache.
- Related: std.prism.010, std.prism.011, std.prism.020, std.prism.028

### std.prism.022 — Cast shadows from every light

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
  `Prism.LightGrid` (16 by 9 tiles, 24 logarithmic slices, built on the CPU, as TaskGraph jobs
  from 2048 local lights) and shaded by `src/lighting/shaders/lights.glsl` with the Sample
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
- Evidence: on Intel Arc the Vulkan point-light share assertion in `integration/lights.swg`
  fails on both the clustered-light change and its `9d5e403e5d` baseline. Isolate the cause
  before using that assertion as a hardware photometry reference.
- Decision: the light data is an upload-memory storage buffer of 16-byte texels (header,
  lights, shadow views, cluster ranges, light indices) indexed through the push constants, the
  same for the opaque, transparent and a future compute resolve; each frame slot keeps its own
  buffers, one per view drawn in the frame, so an upload never writes what the GPU may still
  read; the atlas is a Depth32Float texture read through a comparison sampler. A light counts
  until its illuminance falls below 1/4096 of display white after exposure. Depth bias is
  pipeline state, read when the shadow pipelines compile and recompiled when the settings
  change; no draw reads it from a uniform.
- Decision: `RenderSettings.gpuLightClusters` (off by default) leaves the cluster table and the
  index list to three compute passes (`src/lighting/shaders/lightclusters.comp`: count, scan,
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
  `lights.glsl` and the volumetric fog count the views of the kept faces before the sampled
  one. A rect facing the ground draws five views; its shadow and the ground beside it match the
  six-view result on lavapipe, under the caster and on the open ground.
- Evidence: the sun's cascades blend over the last 7.5% of each window. On lavapipe a roof's
  shadow edge on the ground, seen across two cascade boundaries (`integration/lights.swg`),
  sits 0.25 m off its line in the farthest cascade and 0.07 m in the nearer ones; the blend
  spreads that 0.32 m shift over about ten rows, whose largest row-to-row step is 0.12 m, the
  texel staircase within the farthest cascade. With the blend removed the edge jumps 0.33 m
  between two rows and the test fails.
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
- Evidence: benchmark of 2026-12-11 (std.prism.018), the lighting tier with the scenes'
  KHR_lights_punctual lights and Prism's shadows off, as the Sample Viewer draws none: mean FLIP
  0.0068 (covered 0.064), DirectionalLight 0.0031, PlaysetLightTest 0.0035, LightsPunctualLamp
  0.0073, LightVisibility 0.0079, PointLightIntensityTest 0.0120 with its falloff and colors
  matching (its errors are on label text). DiffuseTransmissionPlant's animated firefly lights do
  not move (std.prism.025). Shadows have no reference in this benchmark.
- Next: run the lighting-tier and Sponza-with-sun scenes on Vulkan, measure the GPU cluster
  build on hardware and turn `gpuLightClusters` on by default where it is faster, extend static
  shadow reuse to mutable render worlds and streamed casters. Import IES profiles as a 1D
  angular texture per light; replace the isotropic lobe of anisotropic surfaces under area
  lights with an anisotropic LTC; add textured rect lights (prefiltered emission image) for
  screens and windows. Where the device has ray queries, trace the sun's shadow through the
  shared traced scene (std.prism.023), with the penumbra of its 0.53 degree disk and no cascade
  seams; measure and tune the screen-space contact-shadow pass against the lighting-tier and
  Sponza scenes. Trace the shadows of area lights the same way where PCSS only approximates
  their penumbra. Without ray queries, replace the sun's cascades by virtual shadow maps (a
  sparse page table of 16K by 16K texels, pages drawn when the view first needs them and cached
  while nothing moves).
- Done when: every lighting-tier scene and Sponza under a sun render their shadows on Vulkan
  without acne or swimming as the camera moves, and a scene with ten thousand point lights stays
  within frame budget with the clusters built on the GPU.
- Related: std.prism.019, std.prism.023, std.prism.028

### std.prism.023 — Light scenes with real-time global illumination

- Next: check the BVH and triangle tables against the same storage descriptor limit as the
  vertex table when importing larger scenes. The original Bistro exterior requires a
  140,154,192-byte vertex buffer, split into descriptor ranges where the Vulkan limit is
  134,217,728 bytes. Add a scale control that reaches the next table limit independently.

- Ray materials use the same affine texture mappings as the forward passes. Each mapped slot
  applies its transform before sampling the ray hit's first UV set. The material table grows
  by 224 bytes per material, with no change to traced vertices or the ray budget. A Vulkan
  regression puts an off-screen emitter on the transparent part of its transformed alpha map.
  Its false red reflection drops from 248 to 50 codes, matching the clear control. A second
  case reads the black part of an emissive map after applying its transform. Selecting UV
  sets beyond the first in the traced geometry remains separate work.

- Ground-truth ambient occlusion evaluates the directional limit of a mirror lobe against the
  open cone around the bent normal. Finite lobes use their actual area to normalize the
  overlap. In the Vulkan white furnace, enabling ambient occlusion on an open mirror used
  to reduce a pixel from 188 to zero. The test now retains 188 at both zero and 0.05 roughness.
  The change uses the same depth input, reflection budget and rendering passes.

- Screen-space reflection rays reject the camera-facing color of a surface whose normal faces
  away from the ray. The depth walk can still find a later hit within its original step budget.
  A Vulkan mirror test sees a red panel when tilted toward it and loses the red when it sees only
  the panel's back. On ChronographWatch, the count of pixels with every display channel above 240
  after 32 frames falls from 6,341 to 5,918 with screen reflections alone. Reusing the camera's
  outgoing specular radiance in a different direction remains the larger error.
- Metallic screen hits weight the stored radiance by the overlap of the ray and camera lobes.
  The G-buffer's existing two alpha bits carry metallicity, and the hybrid path uses the same
  weight to fill the uncovered lobe with traced radiance. A directional light makes the Vulkan
  mirror fixture's metal panel read 255 from the camera. Its false reflected red falls from
  214 to 25 while the same unlit panel remains visible in reflection. The ChronographWatch count
  after 32 frames falls further to 5,048 with screen reflections alone. The hybrid frame recovers
  much of the gold on the upper strap; the clasp still clips under the benchmark HDR environment.

- Probe rays and their shadow rays transmit through the nearest smooth thin pane with dielectric
  Fresnel and material tint. Placement still measures the geometry. A white emitter outside a
  sealed room gives a green floor value of 165 out of 255 through a green ceiling and zero through
  the opaque ceiling. A second test sends sunlight through a green pane and a diffuse roof into
  a corridor, yielding wall RGB 13, 53, 13. Both software traversal and ray queries preserve the
  filtered sunlight within four codes. The traversal uses the existing ray budget.
- The raster shadow filter evaluates the same thin pane from the light's view. The existing
  per-view filter stores its absorption and depth, with no change to the opaque atlas. A Vulkan
  fixture checks the colored ground inside the directional shadow and the unchanged light beside
  it. On a matched thin-sheet fixture, a display pixel in the shadow changes from RGB 196, 196, 196
  to 39, 183, 39; a Cycles render using the two-sided dielectric Fresnel gives 40, 185, 40.

- Probe rays evaluate diffuse transmission on thin materials. A backlit cloth sends tinted
  radiance into the room, and a shadow ray can transmit light through the nearest sheet
  to a second surface while an opaque blocker still extinguishes it. Both use the material
  color, transmission factor and nonmetallic share. Placement rays only evaluate geometry.
  The Vulkan corridor regression lights a vertical wall through a red or blue ceiling, then
  covers the ceiling to check the indirect contribution vanishes.

- On Khronos Emissive Strength Test, a rare ray hitting a bright cube could make a patch
  of wall pulse during cold start. Probes now average the first-hit emission independently
  of the faster bootstrap of light that has bounced. The existing ray payload carries the
  emitted RGB, and eight extra RGBA16F rows per tile row store its directional history.
  Across 160 consecutive High Vulkan frames at fixed exposure, the largest one-frame
  darkening on five wall patches fell from 11.45 to 3.25 display codes out of 255. The
  strongest panel averaged 165 at frames 17–32 and 163 at frames 145–160. Averaging the
  entire signal instead left the enclosed Sponza gallery below its lighting reference.
- On Khronos Emissive Strength Test, raising the orbit camera pulled the finest probes outside
  the scene. The same back-wall patch ranged from 57 to 168 on an 8-bit luminance scale while
  the cube itself stayed constant. Scrolling cascades now follow the nearest point of the live
  geometry bounds to the eye. Across 140 consecutive High Vulkan frames rising to 38 degrees,
  holding, and returning, the patch stayed between 163 and 168 with fixed exposure. The
  regression measures the wall and the emitter separately. The Sponza orbit and travel tests
  still pass.
- Evidence: indirect light is the environment, unshadowed: Prism lights an arcade under the sky as
  if it stood in the open. Interiors such as Sponza need bounce light, occlusion and reflections
  that follow the lights and geometry as they change.
- Evidence: baseline of the `sponza` GI fixture (std.prism.018), 2026-12-11, Linux sandbox without
  a GPU, Prism through Vulkan on lavapipe, reference at 640x360 and 256 samples per pixel (the
  pinned 1280x720 at 1024 takes about 1.5 h per view on four cores; this run took 3 to 9 min per
  view on a loaded machine). Radiance errors are on 4x4 blocks of linear luminance: Rel. is the
  mean absolute error over the mean reference, Energy the ratio of means, Indirect the full light
  minus the light of the sun and point lights. Ref. noise is the path tracer's own relative error.

  | Rig | Camera | FLIP | SSIM | PSNR dB | Rel. | Energy | Direct rel. | Indirect rel. | Indirect energy | Ref. noise | Frame ms |
  | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
  | noon | arcade | 0.967 | 0.050 | 2.7 | 38.9 | 39.9 | 0.019 | 46.1 | 47.1 | 0.084 | 735 |
  | noon | gallery | 0.961 | 0.051 | 3.4 | 48.6 | 49.6 | 0.003 | 48.6 | 49.6 | 0.108 | 784 |
  | noon | atrium | 0.399 | 0.434 | 16.3 | 1.09 | 2.09 | 0.024 | 2.21 | 3.21 | 0.020 | 1017 |
  | noon | floor | 0.417 | 0.398 | 16.0 | 0.49 | 1.49 | 0.030 | 6.50 | 7.50 | 0.015 | 944 |
  | noon | court | 0.298 | 0.264 | 19.5 | 1.01 | 2.01 | 0.038 | 4.71 | 5.71 | 0.017 | 694 |
  | afternoon | arcade | 0.970 | 0.010 | 2.3 | 270 | 271 | 0.043 | 333 | 334 | 0.152 | 807 |
  | afternoon | gallery | 0.957 | 0.118 | 4.1 | 9.89 | 10.9 | 0.074 | 20.5 | 21.5 | 0.053 | 749 |
  | afternoon | atrium | 0.481 | 0.166 | 14.7 | 3.30 | 4.30 | 0.038 | 4.32 | 5.32 | 0.017 | 886 |
  | afternoon | floor | 0.494 | 0.222 | 14.9 | 5.38 | 6.38 | 0.036 | 10.2 | 11.2 | 0.036 | 724 |
  | afternoon | court | 0.252 | 0.607 | 20.9 | 0.50 | 1.50 | 0.030 | 2.58 | 3.58 | 0.014 | 694 |
  | lamp | arcade | 0.076 | 0.523 | 28.0 | 0.49 | 0.65 | 0.170 | 0.79 | 0.23 | 0.060 | 480 |
  | lamp | gallery | 0.062 | 0.545 | 30.8 | 0.30 | 0.76 | 0.129 | 0.82 | 0.21 | 0.049 | 533 |
  | lamp | atrium | 0.080 | 0.806 | 29.0 | 0.19 | 0.95 | 0.139 | 1.02 | 0.02 | 0.034 | 721 |
  | lamp | floor | 0.092 | 0.766 | 30.4 | 0.09 | 0.93 | 0.042 | 1.01 | 0.01 | 0.017 | 674 |
  | lamp | court | 0.052 | 0.877 | 36.1 | 0.13 | 0.92 | 0.066 | 0.99 | 0.03 | 0.018 | 720 |

  Under the sun the indirect light is 3 to 334 times too bright: the unshadowed sky fills the
  arcades and galleries, which see little of it. At night it is 2 to 23 % of the reference: the
  point light does not bounce. The response error of the indirect light from `noon` to
  `afternoon` is 1.000 in all five views: Prism's indirect light does not follow the sun at all.
- Decision: the screen-space half of the hybrid lighting reads a G-buffer of its own, drawn by
  a pass of the opaque and masked draws before the forward pass: single-sampled whatever the scene
  color has, octahedral normal and perceptual roughness in `Rgb10A2`, motion in texture units in
  `Rg16Float`, and a sampled depth. Motion uses the previous transform of each instance slot (kept
  with its generation by the renderer's `TemporalState`, since the render world is const during a
  frame), the previous view, and for skinned and morphed draws the previous frame's joint matrices
  and weights, which `DeformationResources` keeps in a second element array. The G-buffer stays
  independent of MSAA; a single-sampled frame draws it before the scene color and copies its depth
  into the scene color with a full-screen pass (`shaders/depthcopy.frag`, `gl_FragDepth` from the
  sampled 32-bit depth, bit for bit) instead of a depth prepass, so the opaque draws rasterize
  their depth once. The G-buffer and forward vertex stages share `invariant gl_Position`, so the
  forward pass's test for equality keeps exactly the fragments a prepass keeps; a multisampled
  frame keeps its prepass.
- Evidence: on the PBR Sponza fixture at native 640x360 High, the ten depth levels take three
  dispatches. On Vulkan lavapipe the median time for the pyramid over 24 frames fell from
  4.21 to 3.51 ms in the atrium and from 4.35 to 3.54 ms in the gallery. Both fixed views
  and four captures during camera motion matched the previous renderer byte for byte.
- Decision: the passes are compute passes of the render graph, one recorder type
  (`ScreenDispatch`) whose descriptors are filled from the graph during execution, each in its own
  pass so that the graph derives every barrier: the hierarchical depth (min and max, `Rg32Float`,
  first level half the next power of two, `HzbLayout`) builds up to four levels per dispatch.
  An 8x8 workgroup reduces its tile in shared memory, and the first level also writes the
  full-resolution linear depth history. GTAO (Jimenez et al. 2016: horizon search per slice,
  closed-form cosine-weighted integral, bent normal, multiple-bounce fit) at half or full
  resolution, then a temporal pass with min-max clamping whose upsample also blurs it (a Gaussian
  of one signal texel over three by three texels, weighted by depth and normal: the blur fused into
  the accumulation); reflections drawn from the GGX distribution of visible normals (Heitz 2018),
  traced through the hierarchical depth, resolved at the resolution of the rays by reusing the rays
  of neighbors with the ratio estimator (sum of f/pdf times light over sum of f/pdf, Stachowiak
  2015) and Karis weighting, the light read from the previous frame's lit scene at the reprojected
  hit, then a temporal pass clipping in YCoCg; diffuse light with the same tracer and resolve over
  cosine rays, a 5x5 edge-aware blur at the ray resolution, and the temporal pass. Only the temporal
  passes work at full resolution: they upsample from the three by three signal texels around each
  pixel, by the bilinear tent (with a small floor, so that a matching texel further away stands in
  where the nearest ones lie on another surface) times closeness in depth and normal. A guide of
  each signal resolution (`shaders/guide.comp`, `Rgba32Float`: linear depth, octahedral normal and
  roughness of the pixel each signal texel stands for this frame) replaces the G-buffer reads of
  the resolves, the blur and the upsample, and the blur and temporal passes load their texels and
  guides once per workgroup into shared memory.
  Histories are graph histories: linear depth, lit scene with mips (copied after the transparent
  pass), occlusion, reflections, diffuse light; a frame of another size or after a frame without
  the passes starts them over. Reflections and diffuse light start on the second frame.
- Decision: the shading reads the results through one input, `screenTextures` of the frame
  (texture entries of occlusion, reflections, diffuse light, then a sampler; zero for none). The
  occlusion goes through the lights' `PRISM_AMBIENT_OCCLUSION` hook, which the opaque pass provides
  from it: its bent normal turns the diffuse lookup and brings the ground-truth specular occlusion
  (cone-cone intersection, Oat and Sander 2007), taken relative to the open hemisphere so that open
  floors seen at grazing angles stay lit, and its visibility the multiple-bounce fit, apart from the
  material's occlusion map. Composition rule: specular is the fallback (environment or probes,
  through `indirectSpecularFallback`) times the specular occlusion, moved toward the screen-space
  reflection by the share of the lobe its hits cover; diffuse is, with screen-space diffuse light,
  its light for the share `h` of the hemisphere its hits cover plus the fallback along the bent
  normal times `min(visibility, 1 - h)`, and without it the fallback times the multiple-bounce
  visibility. Probes (worldgi) replace the fallback hooks (`indirectDiffuseFallback`,
  `indirectSpecularFallback`) and take the misses of the rays; the screen keeps what it sees.
- Decision: `RenderSettings.screenSpace` (`ScreenSpaceSettings`) turns the passes on per frame,
  with occlusion, reflection, diffuse and
  temporal settings and a debug view (occlusion, bent normals, reflections, diffuse light, hit
  coverage, motion, normals, roughness) drawn over the display after the output pass. They run where
  the device has compute, storage textures, storage buffers, sampled depth and two color images; the
  frame graph is unchanged elsewhere.
- Decision: the screen-space passes are on by default (`ScreenSpaceSettings.enabled`, occlusion and
  reflections), and every level of `setQuality` enables the diffuse light too. A program or test
  that compares frames asks for `RenderQuality.Reference` (`RendererOptions.quality`, or
  `RenderSettings.setQuality`): the histories make each frame depend on the ones before it. The
  render benchmark starts from `Reference`, so its direct and GI baselines are unchanged.
- Decision: temporal anti-aliasing (`ScreenSpaceSettings.antiAliasing`, `AntiAliasingSettings`, off
  by default) resolves the Halton jitter of the projection, which it turns on: a compute pass
  (`shaders/taa.comp`) after the transparent pass and the lit scene copy, before post-processing,
  reads the resolved scene color (a target declared with descriptors, multisampled or not), takes
  the motion of the nearest surface of the three by three neighborhood (the background reprojected
  at the far plane), reads its history (graph history "anti-aliased scene") with a Catmull-Rom
  filter of five bilinear taps, clips it toward the neighborhood's mean in YCoCg and coverage
  within `clipGamma` deviations and its bounds (Salvi), scales it by the exposure ratio, and blends
  with weights divided by luminance (Karis 2014). Post-processing and the output pass read the
  anti-aliased texture (`bindColor`). It needs the G-buffer's motion, so it runs with the
  screen-space passes.
- Decision: transparent surfaces get a reactive mask, not motion, for the anti-aliasing
  (2026-12-12). The G-buffer holds the opaque surfaces alone, so the pixels of a transparent
  surface follow the surface behind it, and where the clipping box is wide (fine detail behind
  it) a moving transparent surface leaves a trail. A frame with transparent draws and
  anti-aliasing copies the resolved scene color before the transparent pass (`opaque scene copy`,
  `shaders/opaquecopy.comp`); the anti-aliasing takes the largest change of the three by three
  neighborhood between that copy and the final color, in tone-mapped color (`x / (1 + x)`), times
  `AntiAliasingSettings.transparencyResponse` (4), as the reactive mask of the pixel (the automatic
  reactive mask of FidelityFX Super Resolution 2), keeps it as graph history "anti-aliasing
  reactive mask", and raises the weight of the current frame toward one by the larger of the mask
  now and the mask the previous frame left at the reprojected place: where the surface is, and
  where it was. Motion of the transparent surfaces would need a second motion target written by
  the transparent pass, and would still not say which of two layers a pixel follows; the mask
  costs one full-resolution copy, only in frames that draw transparent surfaces.
- Decision: a camera cut is told from the depth history (2026-12-12). From the second frame, one
  workgroup (`camera cut`, `shaders/cut.comp`) tests sixteen by sixteen pixels spread over the
  frame: each static surface it finds (whose G-buffer motion is the camera's within a pixel) is
  reprojected into the previous frame, and the linear depth stored there is compared with the depth
  the point had then, within `temporal.depthTolerance`; a point behind the previous camera or
  farther off misses, one that reprojects off screen is not counted (an ordinary turn uncovers
  those). More than half of at least 16 counted points missing makes the frame a cut, and the one
  texel it writes makes the temporal passes of occlusion, reflections and diffuse light and the
  anti-aliasing drop their histories. The per-pixel depth test of the temporal passes already drops
  most of a cut; the flag also drops the pixels whose depth happens to match, and gives the
  anti-aliasing, which has no per-pixel depth test (its jittered edges would fail one), a cut at
  all instead of the clipping alone.
- Progress: on lavapipe under the validation layer (no message), `integration/screenspace.swg`
  checks that the occlusion darkens the inner corner of a floor and a wall (debug view: visibility
  0.77 at the corner against 0.99 on the open floor) and the lit corner (189 to 121 of 255 in red)
  while the lit open floor keeps its light (228 to 223), that a mirror floor shows an emissive red
  cube where its mirror image is seen (reflection view 196 red, 0 beside it), and that a cube moved
  by 0.1 m between two frames has motion toward +X (184 of 255, 128 being none) while the floor has
  none. `functional/screenspace.swg` checks the Halton jitter, the jittered projection, the
  reprojection, the previous transforms by slot and generation, the hierarchical depth sizes, the
  slice integral, the multiple-bounce fit, the specular occlusion, and the graph on the recording
  device: the passes of the first and second frames, the histories, the G-buffer target, nothing
  without the setting or without storage textures, and the restart after a resize; that every
  pass before the histories writes at the signal resolution, that a single-sampled frame has a
  depth copy and no prepass and a multisampled one the reverse, and that anti-aliasing jitters the
  frame and the output reads its history, with one or four samples.
- Progress: on lavapipe under the validation layer (no message), the depth copy shows exactly the
  frame of the depth prepass (0 pixels differ, two materials, overlapping boxes); temporal
  anti-aliasing of a glowing box against black, after 16 frames, gives 78 partly covered edge
  pixels against 84 with four samples per pixel and 0 single-sampled, within 32 of 255 of the
  four-sample value on average, and keeps the inside exact; a glowing cube resting 12 frames then
  moving 0.35 m per frame leaves no trail where it rested and where it passed (71 of 255 with and
  without anti-aliasing) and shows at once where it arrived (250 and 250).
- Progress: cost of each pass on lavapipe at 320x180 (four shared cores, the last frame of twelve,
  occlusion, reflections and diffuse light at half resolution, a room of four boxes): G-buffer
  0.62 ms, hierarchical depth 1.64 ms (all levels), GTAO 1.11 ms, its blur 2.11 ms, its temporal
  pass 2.08 ms, reflection trace 2.10 ms, resolve 3.13 ms, temporal 1.40 ms, diffuse trace 1.50 ms,
  resolve 5.29 ms, blur 4.67 ms, temporal 2.63 ms, lit scene copy 1.29 ms; the frame's GPU median is
  44.3 ms against 4.2 ms without. lavapipe runs compute on the CPU, so these weigh the passes
  against each other, not against a GPU; the full-resolution passes (resolves, blurs, temporal
  passes) dominated.
- Progress: the same scene after the resolves, the diffuse blur and the guides moved to the ray
  resolution and the occlusion blur into its temporal pass, 2026-12-12, measured as each pass's
  shortest time over 40 frames after 8 of warm-up (the cost test now keeps minima, which other work
  only lengthens), the best of two runs alternating the master build and this one on a machine at a
  load of about 20 on four cores: G-buffer 0.83 to 0.83 ms, hierarchical depth 1.09 to 1.17, guide
  (new) 0.25, GTAO 1.91 to 1.84, its blur 2.39 to none, its temporal pass 2.48 to 3.32, reflection
  trace 2.54 to 2.84, resolve 5.83 to 1.80, temporal 2.59 to 4.17, diffuse trace 2.55 to 2.70,
  resolve 21.0 to 5.17, blur 19.8 to 0.96, temporal 2.54 to 3.45, lit scene copy 0.90 to 0.92. The
  passes that were at full resolution (resolves, blurs, temporal passes) fall from 56.6 to 18.9 ms,
  the screen-space passes from 65.6 to 28.6 ms, the frame's best GPU time from 150 to 92 ms (10 ms
  without the passes). The load inflates the heavy passes of the master build most (its diffuse
  resolve and blur measured 10.7 and 4.8 ms in a quieter run), so the ratio is uncertain, not its
  direction. The temporal passes cost more than before: nine guided taps and a shared tile.
- Progress: the `sponza` fixture with probes and screen (`gi-run --frames 120`, `-gi` and
  `-screen-space`), 2026-12-12, master build to this one: noon atrium FLIP 0.0745 to 0.0749, SSIM
  0.788 to 0.789, PSNR 30.22 to 30.21 dB, Rel. 0.0881 to 0.0879, indirect rel. 0.153 to 0.152,
  indirect energy 0.953 to 0.952; lamp atrium FLIP 0.0598 to 0.0599, SSIM 0.867 to 0.867, PSNR
  29.94 to 29.94 dB, Rel. 0.1405 to 0.1406, indirect rel. 0.445 to 0.444, indirect energy 0.870 to
  0.867. The master build reproduces the earlier table exactly; the screen-space change is
  neutral in quality.
- Progress: one temporal pass for the three signals (one G-buffer read and one reprojection test
  per pixel, each signal's tile in shared memory, the three histories written by one dispatch of
  128 bytes of push constants), 2026-12-12, measured against the three passes in the same build and
  run (two renderers alternating frames, 640x360, a room of four boxes, 120 paired frames after 8 of
  warm-up, a machine at a load of 12 to 16 on four cores): the median ratio of the merged pass to
  the sum of the three is 1.03 (quartiles 0.87 and 1.24; medians 79.6 and 75.1 ms). Separate runs
  of the master build and the merged build at 320x180 ranged 8.6 to 15.0 ms for the three passes
  and 12.6 to 15.8 ms for the merged one. On lavapipe the shared reads are a small part of passes
  whose nine guided taps and clipping run per signal anyway, so the merge does not win and was not
  kept: the three passes stay, each with the camera cut. It may win on a GPU, where the G-buffer
  reads are memory traffic; it needs a GPU timing, as does the other route, accumulation at the
  signal resolution with the upsample moved into the shading.
- Progress: on lavapipe under the validation layer (no message), 2026-12-12: a smoky transparent
  box (black, alpha 0.7) resting 12 frames over white bars three pixels apart, then moving 0.35 m
  per frame, leaves a trail where it rested without the reactive mask (linear red 0.620 against
  0.706 where no box passed) and none with it (0.706); where it arrives it shows as the same box at
  rest does (0.103 and 0.103), where the mask of the pixel alone, without the neighborhood, kept
  the bars' history inside the box (0.134; 0.128 without a mask). After twelve frames of a grey
  wall, a camera that jumps through it to a fine black and white checker further away, which
  reprojects onto the wall, shows the checker at once with the cut (deviation of red 118 against
  120 for a frame without history), where the clipping alone keeps the grey (deviation 32). The
  graph tests check that the cut pass runs from the second frame and that the anti-aliasing reads
  its flag, and that the opaque copy and the reactive mask exist only with transparent draws and a
  positive response.
  After the merge of master's anti-aliasing (the current frame read at its unjittered position,
  the history of moving pixels dropped by depth), the same day: the box leaves a trail without the
  mask (0.620 against 0.703) and none with it (0.708), and shows as at rest (0.103 and 0.103,
  0.131 without the mask). The depth test of the moving pixels now drops the wall at the jump by
  itself, so the cut test compares with a frame without history drawn with the same jitter
  (equal, deviation 88), and adds a change of scene under a still camera, which moves no pixel:
  there only the cut drops the wall (deviation 88, as without history; 32 with the cut flag
  forced off). The cut pass costs 0.05 ms at 320x180 on lavapipe.
- Progress: sharpness of the anti-aliasing, 2026-12-12, lavapipe: white bars six pixels apart,
  standard deviation of linear red over the middle of the frame after 24 frames: 0.430 with one
  sample, 0.396 with four, 0.399 resolved and still, 0.353 resolved while moving a third of a pixel
  per frame (89 % of still). The Catmull-Rom fetch keeps a still frame as sharp as four samples and
  softens a slowly moving one by a tenth; a sharpening pass would sharpen still frames past the
  reference as well, for a loss the moving camera hides, so none is added. The measure is a test
  (`integration/screenspace.swg`, moving contrast at least 80 % of still). It found a bias instead:
  the weights divided by luminance darken the partly covered pixels of a bright edge, which
  converge to 52 and 81 of 255 at a still edge of a glowing box where four samples give 120.
  With master's anti-aliasing the resolved bars keep 0.378 still and 0.376 moving (99 %): reading
  the current frame at the unjittered position costs a little of the still contrast and makes the
  motion cost nothing, so the decision stands.
- Decision: temporal anti-aliasing belongs to `High` and `UltraHigh` only, and `Reference` keeps four
  samples per pixel without it (2026-12-12), judged on the `sponza` fixture with probes and screen (`gi-run --frames 120`, `-gi`
  and `-screen-space`, 640x360 against the cached 256-sample reference, lavapipe, a machine at a
  load of 12 to 16), four samples against one sample with anti-aliasing (`prismbench -samples 1
  -anti-aliasing true`):

  | View | FLIP | SSIM | PSNR dB | Rel. | Energy | Indirect energy | Frame median ms |
  | --- | --- | --- | --- | --- | --- | --- | --- |
  | noon atrium, 4 samples | 0.0761 | 0.785 | 29.87 | 0.0967 | 1.024 | 1.030 | 2340 |
  | noon atrium, TAA | 0.0757 | 0.785 | 30.10 | 0.0931 | 1.018 | 1.016 | 1450 |
  | lamp atrium, 4 samples | 0.0601 | 0.865 | 29.91 | 0.1414 | 1.027 | 0.853 | 2009 |
  | lamp atrium, TAA | 0.0594 | 0.866 | 30.23 | 0.1359 | 1.008 | 0.648 | 1298 |
  | noon arcade, 4 samples | 0.1216 | 0.531 | 25.30 | 0.4800 | 0.824 | 0.789 | 1680 |
  | noon arcade, TAA | 0.1208 | 0.538 | 25.39 | 0.5197 | 0.741 | 0.646 | 1100 |

  The anti-aliasing wins on FLIP, SSIM and PSNR in the three views and costs about a third less
  per frame (one sample, a depth copy instead of a prepass, then one pass), but it loses light: the
  arcade's energy falls from 0.824 to 0.741 (0.858 with one sample and no anti-aliasing, so the
  loss is the anti-aliasing's), its Rel. rises from 0.480 to 0.520, and the indirect energy of the
  lamp atrium falls from 0.853 to 0.648 (the indirect light is the full frame less the direct one,
  so a small loss of the full frame shows large there). A plain blend instead of the weights
  divided by luminance recovers half of the arcade's loss (energy 0.783, Rel. 0.480, FLIP 0.1203;
  lamp atrium FLIP 0.0594, indirect energy 0.681); the rest is likely the clipping of sub-pixel
  highlights that one jittered sample shows in some frames only. A default that darkens the
  reference views is not taken; the tests that compare frames need no change. The master build
  and this one give the same four-sample frames (noon atrium FLIP 0.0761, lamp atrium 0.0601, every
  score equal): the camera cut and the reactive mask leave the screen-space lighting as it was.
  The traced reflections denoise through the shared temporal pass, so a camera cut resets
  their accumulation as it resets occlusion, reflections and diffuse light.
- Progress: the `sponza` fixture with the screen-space passes on (`gi-run --prism-option=-screen-space
  --prism-option=true`, occlusion, reflections and diffuse light at their defaults, five steady
  frames), 2026-12-11, lavapipe, 640x360 against the cached 256-sample reference, four views:

  | Rig | Camera | FLIP | SSIM | PSNR dB | Rel. | Indirect rel. | Indirect energy | Frame ms |
  | --- | --- | --- | --- | --- | --- | --- | --- | --- |
  | noon | arcade | 0.967 to 0.946 | 0.050 to 0.057 | 2.7 to 3.9 | 38.7 to 28.1 | 45.9 to 33.3 | 46.9 to 34.3 | 277 to 421 |
  | noon | atrium | 0.394 to 0.292 | 0.442 to 0.561 | 16.4 to 19.1 | 1.07 to 0.71 | 2.18 to 1.42 | 3.18 to 2.42 | 333 to 475 |
  | lamp | arcade | 0.076 to 0.078 | 0.523 to 0.473 | 28.0 to 28.5 | 0.49 to 0.47 | 0.79 to 0.76 | 0.23 to 0.26 | 237 to 365 |
  | lamp | atrium | 0.078 to 0.072 | 0.811 to 0.825 | 29.5 to 29.8 | 0.17 to 0.16 | 1.02 to 0.82 | 0.02 to 0.28 | 274 to 417 |

  The occlusion takes a quarter of the excess sky light out of the sun rigs, and the screen-space
  diffuse light brings the lamp rig's bounce from 2 to 28 % of the reference in the atrium, where
  the lit walls are on screen. The arcade stays 34 times too bright: its sky is hidden by geometry
  beyond the occlusion radius and off screen, which only world-space visibility (probes) removes.
  The lamp arcade's SSIM falls with the noise of the diffuse rays after five frames.
- Decision: the GI benchmark compares Prism's real-time lighting to the offline Mitsuba
  reference. Emissive surfaces light opaque surfaces through reservoir resampling on the
  shared traced scene (std.prism.031).
- Decision: the world-space half is a probe volume after Majercik et al. (DDGI, 2019 and 2021),
  `RenderSettings.globalIllumination` (`GlobalIlluminationSettings`, off by default): cascades of
  probes around the eye, three by default of 16x8x16 probes one meter apart in the finest, each
  twice as coarse as the one before; they scroll with the eye through modulo storage, and a probe
  whose stored grid coordinate is not its current one is fresh and gives no light until it updates.
  Each probe has an 8x8 octahedral irradiance map (`Rgba16Float`) and a 16x16 map of the mean and
  mean square distance (`Rg16Float`), with a one-texel border, in two atlases. A ray budget
  (131072 rays of 128 per probe by default) updates the probes by priority (below), along a spherical Fibonacci
  set turned by a random rotation each frame; 32 fixed rays per probe relocate it out of walls and
  classify it (inactive in open space or inside a wall: traced with its fixed rays only, never
  read). Updates blend with a hysteresis per frame and a ramp for new probes (below). Shading reads the
  eight probes of the cell of each cascade around the point moved toward the viewer and along the
  normal, weighted by a backface term, Chebyshev visibility with weights below 0.2 crushed, and
  trilinear weights, interpolated in the square root of irradiance; inner cascades fade into the
  next over their last cell, the last one fades out one cell beyond its probes, and the environment
  lights what no cascade covers. Four compute passes of the frame graph, in `lighting/`: trace,
  relocation and classification, irradiance blend, distance blend.
- Decision: one traced scene. `RayScene` (std.prism.031) keeps the triangles, materials,
  instances and lights. The probes walk its BVH in compute, including the shadow rays they
  launch after a hit. For emissive lighting and traced reflections,
  `RayTracingScene` provides hardware acceleration on devices with ray queries. The hardware
  path for probe rays returned almost no bounce for Crytek Sponza on Intel Arc 101.8860, while
  the compute traversal passed the test with the same cameras and lights. A masked candidate
  uses the same alpha test in both traversals.
- Open: hardware ray queries on Windows, Intel Arc Graphics driver 32.0.101.8860, Release
  (2026-12-12). The one-triangle ray query in `tests/cases/integration/lighting.swg` read back
  zeros for both the known hit and the known miss. The control shader that wrote a constant to the
  same output returned that constant. The failure reproduced with validation disabled and with the
  builds submitted and completed before dispatch. In `tracedreflections.swg`, a metal floor showed
  no red reflection of the off-screen emissive slab. Changing only that ray to the GPU software
  BVH gave mean RGB (248, 72, 72) at the expected reflection, with the control patch still gray.
  The slab test also failed before the Sponza material update. The cause within the hardware query
  path remains open. The one-triangle test then built and traced in a list whose barriers the
  device derived; it now states them itself, so rerun it on that driver first.
- Decision: a probe ray that hits a surface brings its emission plus its diffuse light: the punctual
  lights with traced shadows, the probes themselves (every further bounce), and the environment
  times one minus the probes' coverage; one-sided back faces store a negative distance a fifth of
  the hit's, which relocation reads; a miss brings the environment. Emissive surfaces reach the
  probes through these hits, not through next-event estimation of the emissive list: the volume's
  rays already integrate the hemisphere, and sampling the emissive list at each hit as well would
  count a surface twice.
- Decision: composition with the screen. The probes are the screen-space lighting's fallback,
  through `indirectDiffuseFallback` (their irradiance over pi where they cover the point) and
  `indirectSpecularFallback`: the environment's prefiltered reflection occluded by the ratio of
  the irradiance the probes hold toward the reflection to the environment's, up to one, moving to
  the probes' radiance toward the reflection as roughness goes from 0.5 to 1. The screen-space rule
  above is unchanged: its light replaces the fallback for the share of the lobe or hemisphere its
  hits cover, the fallback lights the rest, so nothing counts twice. `sampleProbeRadiance` of
  `lighting/shaders/probes.glsl` is the lookup for any other pass that needs the probes' light from
  a direction.
- Decision: `GlobalIlluminationSettings.debugView` draws a sphere per probe the volume reads,
  shaded with its stored irradiance (red when inactive, coarse cascades hidden where a finer one has
  a probe), or the irradiance or distance atlas over the frame, after the forward pass
  (`lighting/probedebug.swg`).
- Progress: on lavapipe under the validation layer (no message), `integration/globalillumination.swg`
  checks that probes filled by hand light a white floor with their irradiance over pi (to 0.02) and
  inactive ones not at all, that turning the volume off frees it, the three debug views, a closed
  room lit only by its glowing ceiling (black without the glow, the floor lit through the probes,
  the red and green walls bleeding onto the floor on opposite sides, about the same floor light with
  the screen-space lighting), and a sun moving from overhead to a red wall (the red bounce grows and
  settles within a few frames); no explicit barrier disagrees with the device's state except the
  shadow passes' one per frame, which predates the volume. Cost on lavapipe at 64x64, one cascade of 150 probes of 64 rays,
  every probe each frame, the last of twelve frames: top level 1.58 ms, trace 1.75 ms, relocation
  0.18 ms, irradiance blend 7.00 ms, distance blend 1.82 ms, forward 5.56 ms; frame GPU median
  15.1 ms against 0.95 ms without. These were the last frame alone, on a loaded machine: the
  medians below do not show the irradiance blend dominating.
- Progress: the `sponza` fixture with the probe volume (`gi-run --prism-option=-gi
  --prism-option=true --frames 120`, default settings), 2026-12-12, lavapipe, 640x360 against the
  cached 256-sample reference; the baseline above to the volume. Frame times are the medians of 120
  frames on a loaded machine against 5 for the baseline: they only show the order of the cost.

  | Rig | Camera | FLIP | SSIM | Rel. | Indirect rel. | Indirect energy | Frame ms |
  | --- | --- | --- | --- | --- | --- | --- | --- |
  | noon | arcade | 0.967 to 0.116 | 0.050 to 0.513 | 38.9 to 0.49 | 46.1 to 0.57 | 47.1 to 0.87 | 734 to 413 |
  | noon | gallery | 0.961 to 0.094 | 0.051 to 0.524 | 48.6 to 0.41 | 48.6 to 0.41 | 49.6 to 0.84 | 784 to 394 |
  | noon | atrium | 0.399 to 0.082 | 0.434 to 0.767 | 1.09 to 0.12 | 2.21 to 0.22 | 3.21 to 1.12 | 1017 to 534 |
  | noon | floor | 0.417 to 0.078 | 0.398 to 0.809 | 0.49 to 0.05 | 6.50 to 0.45 | 7.50 to 1.13 | 943 to 524 |
  | noon | court | 0.298 to 0.043 | 0.264 to 0.846 | 1.01 to 0.09 | 4.71 to 0.28 | 5.71 to 1.14 | 693 to 471 |
  | afternoon | arcade | 0.970 to 0.030 | 0.010 to 0.810 | 270 to 0.58 | 333 to 0.67 | 334 to 0.77 | 806 to 399 |
  | afternoon | gallery | 0.957 to 0.170 | 0.118 to 0.421 | 9.89 to 0.25 | 20.5 to 0.38 | 21.5 to 1.06 | 748 to 422 |
  | afternoon | atrium | 0.481 to 0.035 | 0.166 to 0.892 | 3.30 to 0.13 | 4.32 to 0.12 | 5.32 to 1.05 | 885 to 532 |
  | afternoon | floor | 0.494 to 0.038 | 0.222 to 0.868 | 5.38 to 0.16 | 10.2 to 0.24 | 11.2 to 0.94 | 723 to 501 |
  | afternoon | court | 0.252 to 0.062 | 0.607 to 0.885 | 0.50 to 0.06 | 2.58 to 0.21 | 3.58 to 0.95 | 694 to 477 |
  | lamp | arcade | 0.076 to 0.050 | 0.523 to 0.808 | 0.49 to 0.36 | 0.79 to 0.45 | 0.23 to 0.91 | 480 to 383 |
  | lamp | gallery | 0.062 to 0.040 | 0.545 to 0.830 | 0.30 to 0.21 | 0.82 to 0.42 | 0.21 to 0.71 | 532 to 401 |
  | lamp | atrium | 0.080 to 0.063 | 0.806 to 0.855 | 0.19 to 0.15 | 1.02 to 0.50 | 0.02 to 0.85 | 721 to 520 |
  | lamp | floor | 0.092 to 0.060 | 0.766 to 0.898 | 0.09 to 0.06 | 1.01 to 0.39 | 0.01 to 0.81 | 674 to 473 |
  | lamp | court | 0.052 to 0.040 | 0.877 to 0.897 | 0.13 to 0.10 | 0.99 to 0.47 | 0.03 to 0.69 | 719 to 456 |

  The response error of the indirect light from `noon` to `afternoon` falls from 1.000 to 0.61
  (arcade), 0.60 (gallery), 0.43 (atrium), 0.67 (floor) and 0.49 (court): the bounce follows the
  sun. Two steps made the arcades: the probes' occlusion of the environment's reflections (before
  it, the noon arcade's indirect energy was still 14, the walls' sheen of the open sky), and the
  third cascade (with two, the far end of the arcade lay outside the volume and kept the sky's
  light: energy 1.84, then 0.70 with three after 40 frames and 0.80 after 120). The remaining
  error is mostly the reference's glossy bounces, which the volume does not trace, and convergence:
  the lamp rig's bounce is 69 to 91 % of the reference after 120 frames.
- Progress: the same views with the screen-space lighting as well (`--prism-option=-screen-space
  --prism-option=true`), probes alone to probes and screen: indirect energy noon arcade 0.87 to
  0.58, gallery 0.84 to 0.68, atrium 1.12 to 0.95, floor 1.13 to 0.99, court 1.14 to 0.99;
  afternoon arcade 0.77 to 0.49, gallery 1.06 to 0.90, atrium 1.05 to 0.93, floor 0.94 to 0.79,
  court 0.95 to 0.87; lamp arcade 0.91 to 0.70, gallery 0.71 to 0.60, atrium 0.85 to 0.87, floor
  0.81 to 0.89, court 0.69 to 0.71. Indirect rel. improves in eleven views of fifteen (noon atrium
  0.22 to 0.15, floor 0.45 to 0.36), and the response error falls to 0.59, 0.47, 0.31, 0.57 and
  0.46; the frame median rises by about 130 ms. The screen darkens the enclosed views (the arcades
  most): its occlusion applies to probe light that already holds the arcade's occlusion beyond the
  probe spacing, and its diffuse hits read the previous frame's dark arcade.
- Decision: over probes, the screen measures the near field only. With the volume active, the
  occlusion radius and the reach of the diffuse rays are limited to half the spacing of the finest
  cascade (`nearFieldSettings`, `renderer/screenspace/nearfield.swg`; 0.5 m and 0.5 m instead of 1 m and 3 m
  by default), since the probes' rays and Chebyshev visibility already hold how farther geometry
  hides the light; the diffuse composition rule is unchanged. The screen's specular occlusion (the
  bent-normal cone) gives way to the material's own where the probes cover the point
  (`materialSpecularOcclusion`, mixed by the coverage `indirectDiffuseCoverage` returns): the
  probe fallback already occludes the reflection by the probes' light toward it. Without probes
  nothing changes, by construction. Measured on noon arcade (indirect energy; probes alone 0.87,
  probes and screen 0.58): screen reflections off 0.59, the diffuse occlusion ignored over probes
  0.59, the screen's diffuse light ignored over probes 0.65, the occlusion without the screen's
  diffuse light 0.66, the radius limited to 0.5 m and the reach to 1 m 0.65, plus the specular
  occlusion given way 0.73, the reach at 0.5 m as well 0.76 (this decision), the radius at 0.25 m
  0.77, reading the probes along the normal rather than the bent normal 0.77, and every screen
  occlusion and diffuse hit ignored over probes 0.82. The near field the screen still measures,
  the bent normal and the reflections keep the enclosed views below the probes alone.
- Progress: `integration/probeocclusion.swg` pins the rule on lavapipe under the validation layer:
  probes half a meter apart light a closed gray corridor 0.9 m wide by its glowing ceiling; the
  middle of the floor keeps the probes' light within 5 % with the screen-space occlusion (0.178 to
  0.178; 0.168 before) and with the screen-space diffuse light (0.175; 0.129 before), and the inner
  corner still darkens (0.212 to 0.171 with the occlusion). The whole fixture, same settings as
  above, 2026-12-12, probes alone, probes and screen before, and after:

  | Rig | Camera | Indirect rel. | Indirect energy |
  | --- | --- | --- | --- |
  | noon | arcade | 0.565, 0.561, 0.545 | 0.869, 0.583, 0.759 |
  | noon | gallery | 0.411, 0.423, 0.404 | 0.836, 0.683, 0.783 |
  | noon | atrium | 0.223, 0.153, 0.170 | 1.121, 0.953, 1.041 |
  | noon | floor | 0.449, 0.364, 0.391 | 1.134, 0.994, 1.072 |
  | noon | court | 0.282, 0.219, 0.232 | 1.136, 0.989, 1.072 |
  | afternoon | arcade | 0.669, 0.627, 0.642 | 0.767, 0.487, 0.661 |
  | afternoon | gallery | 0.381, 0.304, 0.347 | 1.064, 0.900, 1.019 |
  | afternoon | atrium | 0.124, 0.102, 0.105 | 1.047, 0.931, 1.007 |
  | afternoon | floor | 0.237, 0.291, 0.239 | 0.942, 0.790, 0.877 |
  | afternoon | court | 0.209, 0.217, 0.197 | 0.947, 0.868, 0.933 |
  | lamp | arcade | 0.451, 0.437, 0.443 | 0.912, 0.695, 0.852 |
  | lamp | gallery | 0.416, 0.454, 0.423 | 0.714, 0.598, 0.677 |
  | lamp | atrium | 0.497, 0.445, 0.441 | 0.851, 0.870, 0.898 |
  | lamp | floor | 0.391, 0.335, 0.338 | 0.812, 0.889, 0.866 |
  | lamp | court | 0.471, 0.395, 0.416 | 0.686, 0.710, 0.677 |

  Indirect rel. is now below the probes alone in thirteen views of fifteen (lamp gallery 0.416 to
  0.423 and afternoon floor 0.237 to 0.239 are the two left), against eleven before; the energy
  is closer to one than with the probes alone in seven views (noon atrium, floor and court,
  afternoon gallery and atrium, lamp atrium and floor) and closer than before the change in eleven
  (not noon floor and court, lamp floor and court, where the double occlusion had brought it near
  one). The arcades and galleries stay darker than with the probes alone (noon arcade 0.76
  against 0.87, afternoon 0.66 against 0.77), and part of the screen's gain in the open views is
  given back (noon atrium 0.15 to 0.17, floor 0.36 to 0.39): it came in part from the same
  double occlusion, which also pulled the probes' excess there toward one.
- Observation: the screen-space diffuse rays read darker light than the probes predict along the
  same rays, so no composition that trusts them keeps the enclosed views as bright as the probes
  alone. Tried on noon and afternoon arcade (indirect energy; probes alone 0.869 and 0.767, the
  near-field rule above 0.759 and 0.661, 0.761 again after the merge of the TAA and the resolve at
  the ray resolution):
  - a miss of the diffuse resolve brings the probes' light along the ray (`sampleProbeRadiance`)
    instead of the hemisphere mean: the corridor's floor fell from 0.178 to 0.114, since that
    estimate is the irradiance of a surface facing the ray over pi, a radiance blurred by a cosine
    that a second cosine gathering blurs again, which loses a third of light coming from a narrow
    cone;
  - a ratio estimator in the resolve, the probes' irradiance on the surface times the ratio of the
    rays' light (screen at the hits, the probes' estimate elsewhere) to the probes' estimate along
    the same rays, so that the blur divides out (the corridor's floor 0.175, the corner 0.114):
    0.747 on noon arcade, and 0.720 and 0.637 with the near-field multiple-bounce visibility on it;
    the hits within half a meter (columns, walls) are darker than the estimate, partly because the
    previous frame's arcade they read already lacks the light the reference has, partly because
    the estimate's sample point moves toward the ray by a third of the spacing, past near
    geometry;
  - the near field taken from coarser cascades: bounded by a reach of the whole finest spacing
    (1 m) instead of half, noon arcade 0.761 to 0.713 (indirect rel. 0.545 to 0.570) and court
    1.069 to 1.061 (0.231 to 0.229); a per-cascade reach would darken the far arcade for no gain
    in the court, and is not done.
  With every screen occlusion and diffuse hit ignored over probes, noon arcade reaches 0.82; the
  rest of the gap to 0.87 is the bent-normal lookup and the reflections. The arcades are darker
  than the reference with the probes alone already (glossy bounces the volume does not trace), so
  the screen cannot reach the probes' energy there by measuring the near field more faithfully.
- Progress: cost of the blends. Both already ran one probe per workgroup with the rays of the
  probe gathered in shared memory; the 7.0 ms above was one frame. The pass timing test now prints
  the median of the recent frames, for 150 probes of 64 rays and for 1200 of 128 (the default ray
  count); under the load of four agents the medians still move by a factor of two from run to run,
  so the two blends were compared in one process, alternating every four frames (1200 probes of
  128 rays, about 20 frames each): irradiance 8.6 to 8.7 ms, distances 32.1 to 23.0 ms, trace
  29.7 and 28.8 ms. The distance blend raised the cosine to the power 50 with `pow` for each texel
  and ray; it multiplies squares now, after dropping cosines below one half (a lobe under 1e-15),
  whose powers otherwise fall to denormal numbers that a processor handles slowly: without that
  cutoff, the products made the pass slower than `pow` (162 ms against 100 in the same kind of
  run). Each blend reads a radiance or a clamped distance and square prepared once per ray in the
  gather. The irradiance blend, a dot product and a multiply-add per texel and ray, is no faster:
  its cost on lavapipe is the reads of shared memory, not arithmetic.
- Progress: convergence. On `sponza` with the default volume (6144 probes, 1024 updated per
  frame, so each probe every sixth frame), indirect energy and indirect rel. after 10, 30, 60 and
  120 frames from a cold start: noon arcade 3.34 / 2.48, 0.79 / 0.58, 0.88 / 0.57, 0.87 / 0.57
  (before the probes update, the environment lights the arcade); lamp atrium 0.81 / 0.50, 0.80 /
  0.48, 0.80 / 0.48, 0.85 / 0.50. The lamp rig's 69 to 91 % is therefore not slow convergence: the
  atrium holds about 0.8 from the tenth frame on, and the remaining gap is bias, likely the glossy
  bounces the volume does not trace, as in the sun rigs.
  After a light change it was slow: the blend kept `min(h, 1 - 1/updates)` of the past and cut
  the hysteresis by 0.75 only for a texel whose update differed from it by a quarter of its
  irradiance, a test that noise passes and gradual changes do not. `prismbench -before-sun
  -before-frames` renders 120 frames of the noon sun, then the afternoon rig (`run.py gi-run
  --prism-option=...`). Afternoon arcade, indirect energy and indirect rel. after the move (the
  noon state lights it three times too bright):

  | Frames after the move | 1 | 10 | 30 | 60 | 120 |
  | --- | --- | --- | --- | --- | --- |
  | Per-texel test (before) | 2.99 / 2.39 | 1.48 / 0.84 | 0.96 / 0.66 | 0.90 / 0.76 | 0.87 / 0.66 |
  | Probe test, own noise, 1.5 to 3, 0.5 | 3.37 / 2.83 | 2.02 / 1.53 | 1.08 / 0.73 | 0.82 / 0.68 | 0.69 / 0.69 |
  | Probe test, own noise, 1.25 to 2, 0.3 | | | 0.78 / 0.65 | | 0.64 / 0.68 |
  | Probe test lasting two updates | | | 0.97 / 0.69 | | 0.72 / 0.68 |
  | Probe test of the previous update, 1.25 to 2 | | | 1.12 / 0.65 | | 0.90 / 0.66 |
  | Probe test of the previous update, 1 to 1.5 (kept) | | | 1.11 / 0.65 | | 0.89 / 0.65 |

  The per-texel test was already quick on Sponza, whose noisy probes passed it at most updates:
  it converged by noise, and flickered (below). The probe-wide variants that weigh an update by
  what that update itself shows kept sinking after 30 frames: an update whose rays all missed a
  small bright source (a sun patch) has halves that agree, so a small noise, and lies far below
  the history; it read as a change and pulled the probe dark. Requiring the change to last two
  updates halved that drift (0.64 to 0.72) without removing it. A weight chosen from the sample it
  weighs biases the mean of a skewed signal either way (the per-texel test, which caught bright
  outliers more than dark ones, likely biased it bright); a weight chosen from the previous update
  alone does not. With it the arcade reaches 0.89 after 120 frames, about nine tenths of the way
  from the noon state after 30, and its indirect rel. matches the per-texel test (0.65 against
  0.66). From a cold start, 120 frames, indirect energy / indirect rel., per-texel test to the
  kept rule: noon arcade 0.87 / 0.565 to 0.90 / 0.578, afternoon arcade 0.77 / 0.669 to 0.83 /
  0.624, lamp atrium 0.85 / 0.497 to 0.81 / 0.484. A cold start converges more slowly than with the
  per-texel test, which took most noisy early updates fast: the corridor of
  `integration/probeocclusion.swg` reads 0.156 on its floor after twelve frames, against 0.178.
- Decision: a variance-guided hysteresis for irradiance. The blend sums, over the whole probe, the
  luminance difference between the update and the stored irradiance, and half the difference
  between the irradiance of the update's even and odd rays, which has the spread of the update's
  noise, the noise floored at 2 % of the larger luminance. Each update keeps how far beyond its
  noise it lies, from zero at a ratio of one to one at 1.5, in the alpha channel of its irradiance
  texels, and the next update of the probe takes a hysteresis that falls by that much toward 0.3:
  the update that finds a change never sets its own weight, so the mean stays unbiased, at the
  cost of one update of delay. The per-texel test is gone. Tried and dropped: a per-probe noise
  taken from past changes (the settling of a new probe left it too high, and a light change six
  updates later went undetected), the larger of the update's noise and a stored mean of it (the
  sun test of four frames failed), the update's own test (dark drift above), and thresholds of
  1.25 and 2 (the corridor test of the screen's diffuse light failed, 7.6 % against 5 %, on probes
  slower to converge from a cold start). The default hysteresis stays 0.97 and the distance blend
  keeps the ramp alone.
- Progress: `integration/globalillumination.swg` moves the sun with the ray budget updating each
  probe every sixth frame and reads the red bounce on the ground over a 7x7 block (one pixel moved
  by whole codes of the 8-bit target): it reaches nine tenths of its new value after 14 frames,
  against 91 before, and then stays within 1.3 % of the change over 30 frames, against 8.8 %
  before (the per-texel test flickered); the test requires 30 frames and 10 %. The older sun test,
  every probe each frame, still settles within four frames.
- Decision: the second pipeline of the probe debug pass is explained, and it is ours, in the
  renderer, not in the device or lavapipe. The debug pass runs after the forward pass and before
  the transparent pass, and the test's floor is blended: a pipeline without the depth test writes
  no depth (`PipelineDesc.depthWrite` applies only with the test), so the transparent floor, drawn
  afterwards, covered the atlas. Reproduced by restoring the second pipeline with `depthTest:
  false` (the atlas view test fails) and with `depthCompare: .Always` (it passes: the depth is
  written at the near plane); the `Always` case of the observation must have written no depth.
  `integration/pipelines.swg` draws pipelines that differ only by depth state, created one after
  another from the same shaders, in resumed passes on lavapipe under the validation layer: each
  draws. The pass keeps its one depth-tested pipeline, documented in `probedebug.swg`.
- Decision: glossy reflections are traced through the shared traced scene where the screen cannot
  see (`RenderSettings.tracedReflections`, `TracedReflectionSettings`, off by default; it needs
  ray queries and the screen-space frame, whose G-buffer and view record it reads). Three compute
  passes in `renderer/raytracing/tracedreflections.swg`, one delimited block of the frame graph after the
  screen-space passes: a trace of one ray per texel at half resolution (each texel taking its two
  by two block in turn) drawn from the GGX distribution of visible normals and walked with
  `traceClosest`, whose hit is shaded as the probe rays shade theirs plus the lights' specular
  (emission, punctual lights through `traceEvaluate` with `traceAny` shadows, the probes'
  irradiance for the diffuse part and their radiance toward the mirror direction times Fresnel for
  the specular part, the environment beyond the volume), a miss bringing the environment; a
  full-resolution resolve with the ratio estimator over six neighboring rays and Karis weights,
  as the screen-space resolve; an accumulation whose history keeps each texel's linear depth for
  the disocclusion test, clipped in YCoCg, which also writes the reflection input of the shading.
  Each traced ray records whether the screen-space reflections cover it (its hit projects inside
  the image, within the screen tracer's thickness of the stored depth and its distance, from a
  surface no rougher than the cut); the resolve estimates the light of the uncovered rays, so the
  composition is: below `screenRoughness` (0.4), the screen-space light for the share `a` of the
  lobe its hits cover plus the traced light of the missed rays for `1 - a`; above it, the traced
  light alone; the probe and environment fallback no longer lights a traced lobe, and the traced
  input carries no specular occlusion, being traced visibility. `material.glsl` is unchanged: the
  composite replaces the screen-space reflections in `screenTextures`.
- Progress: on lavapipe under the validation layer (no message), `integration/tracedreflections.swg`
  renders a metallic floor of roughness 0.2 under a red emissive slab above the top of the image:
  with the screen-space lighting alone the floor at the slab's mirror image reads 51 in red (the
  environment), with the traced reflections 246 red against 63 green, and the floor away from it
  keeps 49. `functional/tracedreflections.swg` checks on the recording device the passes, their
  order after the screen-space passes and before the forward pass, the extra history, every
  resource state, and that nothing is traced without the setting, without the screen-space lighting
  or without ray queries. Cost at 320x180, the last of twelve frames, two loaded runs: top level
  1.1 and 12.2 ms, trace 1.7 and 1.8 ms, resolve 13.9 and 17.2 ms, accumulation 3.9 and 16.0 ms;
  the CPU-run full-resolution passes dominate, as for the screen-space passes.
- Progress: the `sponza` fixture with the probe volume and the screen-space lighting, without and
  with the traced reflections (`gi-run --frames 120 --prism-option=-gi --prism-option=true
  --prism-option=-screen-space --prism-option=true`, then `--prism-option=-traced-reflections
  --prism-option=true`, default settings), 2026-12-12, lavapipe, 640x360 against the cached
  256-sample reference, all fifteen views; the frame times are medians on a machine shared by
  four agents and only show the order of the cost.

  | Rig | Camera | FLIP | SSIM | Rel. | Indirect rel. | Indirect energy | Frame ms |
  | --- | --- | --- | --- | --- | --- | --- | --- |
  | noon | arcade | 0.113 to 0.107 | 0.533 to 0.551 | 0.48 to 0.47 | 0.56 to 0.55 | 0.58 to 0.58 | 2983 to 3354 |
  | noon | gallery | 0.096 to 0.090 | 0.515 to 0.545 | 0.42 to 0.43 | 0.42 to 0.44 | 0.68 to 0.68 | 2207 to 3256 |
  | noon | atrium | 0.074 to 0.072 | 0.788 to 0.782 | 0.09 to 0.09 | 0.15 to 0.16 | 0.95 to 0.96 | 3094 to 3748 |
  | noon | floor | 0.070 to 0.069 | 0.827 to 0.833 | 0.05 to 0.05 | 0.36 to 0.39 | 0.99 to 0.91 | 3058 to 1703 |
  | noon | court | 0.041 to 0.037 | 0.849 to 0.878 | 0.07 to 0.07 | 0.22 to 0.21 | 0.99 to 0.92 | 932 to 1630 |
  | afternoon | arcade | 0.030 to 0.028 | 0.807 to 0.823 | 0.53 to 0.54 | 0.63 to 0.64 | 0.49 to 0.51 | 754 to 2524 |
  | afternoon | gallery | 0.157 to 0.147 | 0.429 to 0.433 | 0.21 to 0.23 | 0.30 to 0.35 | 0.90 to 0.81 | 1582 to 2224 |
  | afternoon | atrium | 0.035 to 0.033 | 0.892 to 0.907 | 0.10 to 0.12 | 0.10 to 0.11 | 0.93 to 0.94 | 2260 to 2962 |
  | afternoon | floor | 0.042 to 0.040 | 0.858 to 0.866 | 0.18 to 0.19 | 0.29 to 0.30 | 0.79 to 0.77 | 1576 to 1412 |
  | afternoon | court | 0.064 to 0.049 | 0.883 to 0.891 | 0.06 to 0.05 | 0.22 to 0.18 | 0.87 to 0.91 | 970 to 1188 |
  | lamp | arcade | 0.049 to 0.043 | 0.815 to 0.841 | 0.34 to 0.31 | 0.44 to 0.36 | 0.69 to 0.83 | 884 to 872 |
  | lamp | gallery | 0.040 to 0.035 | 0.832 to 0.872 | 0.22 to 0.20 | 0.45 to 0.37 | 0.60 to 0.75 | 600 to 777 |
  | lamp | atrium | 0.060 to 0.060 | 0.867 to 0.868 | 0.14 to 0.14 | 0.44 to 0.43 | 0.87 to 0.92 | 1100 to 835 |
  | lamp | floor | 0.055 to 0.055 | 0.908 to 0.908 | 0.05 to 0.05 | 0.33 to 0.32 | 0.89 to 0.95 | 799 to 883 |
  | lamp | court | 0.036 to 0.035 | 0.915 to 0.914 | 0.09 to 0.08 | 0.39 to 0.33 | 0.71 to 0.81 | 635 to 1216 |

  FLIP improves in fourteen views and is equal in one, SSIM in twelve. At night the traced
  reflections carry the lamp's light into the glossy lobes the probes blurred: indirect rel. falls
  from 0.44 to 0.36 (arcade), 0.45 to 0.37 (gallery), 0.39 to 0.33 (court), and indirect energy
  rises from 0.69 to 0.83, 0.60 to 0.75 and 0.71 to 0.81. Under the sun the relative errors are
  flat or slightly worse in the galleries and on the floors (afternoon gallery indirect energy 0.90
  to 0.81): the traced lobes are darker than the fallback they replace there. Part of it is the
  Karis weights of the resolve, which favor dark rays where sunlit and shaded hits mix: the
  afternoon gallery without them reads indirect energy 0.86 and indirect rel. 0.34 (0.35 with them,
  0.30 without the traced reflections); the rest is the hit shading, whose further bounce is the
  probes' diffuse irradiance.
- Observation: why the screen's diffuse hits read darker than the probes, measured on noon and
  afternoon arcade (`gi-run --frames 120`, `-gi` and `-screen-space`, 2026-12-12, lavapipe, before
  the merge of the radiance cache; indirect energy / indirect rel.). Probes alone 0.897 / 0.578 and
  0.827 / 0.624; probes and screen 0.789 / 0.554 and 0.723 / 0.597. Each part of the composition
  ignored over probes alone: the screen's diffuse hits 0.813 and 0.738; the bent normal (probes read
  along the normal) 0.797 / 0.562 and 0.738 / 0.600; the ambient visibility 0.806 and 0.736; the
  screen reflections 0.819 / 0.574 and 0.752 / 0.614. With the ratio estimator of the observation
  above (multiple-bounce visibility on it), the probes' estimate along each ray sampled where it was
  (biased a third of a spacing along the ray) 0.747 and 0.696, at the ray's origin without the bias
  0.753 and 0.698, at the hit itself (looking from just before it toward it) 0.754 and 0.698: the
  sample point moves the result by less than 0.01, and the hits stay darker than the probes'
  estimate at the very surface they hit. The Karis weights of the resolve, which a sample's own
  luminance sets, are not it either (all weights one: 0.790 and 0.724). The hits read the previous
  frame's lit scene; lit instead with the probes' light at the hit, the arcades reach 0.861 / 0.547
  and 0.782 / 0.600. The deficit is in the light the hits read back: a shaded hit's light is mostly
  the frame's own indirect light, which carries every darkening above (occlusion, bent normal,
  reflections, the hits themselves) into the next frame. Bounding this feedback apart from a
  possible excess of the probes' estimate at a hit was not measured.
- Decision: over probes, the screen's diffuse hits are lit by the probes. The diffuse resolve
  (`shaders/resolve.comp` with `SCREEN_PROBES`, the probe lookup reached through
  `shaders/screenprobes.glsl` and `ScreenProbes` of `renderer/screenspace/nearfield.swg`) reads, for each hit
  of a ray, the probes' irradiance over pi at a point just before the hit, facing the hit, mixed
  toward the previous frame's light by the probes' coverage there; the composition in
  `material.glsl` is unchanged. Within the near field the screen says which directions nearby
  geometry blocks, the probes how bright it is. The bent-normal lookup stays: reading the probes
  along the normal raises the arcades' energy by 0.01 to 0.015 but raises their indirect rel. in
  both (0.554 to 0.562, 0.597 to 0.600). The ratio estimator is not kept.
- Progress: before the merge of master's radiance cache, with the change, `gi-run --frames 120`,
  probes and screen, the fifteen views against probes alone (current hysteresis where measured,
  the table of the near-field rule above otherwise; the probes-alone run was stopped after seven
  views to free the machine), indirect rel. and indirect energy:

  | Rig | Camera | Indirect rel. alone | Indirect rel. | Indirect energy alone | Indirect energy |
  | --- | --- | --- | --- | --- | --- |
  | noon | arcade | 0.578 | 0.547 | 0.897 | 0.861 |
  | noon | gallery | 0.373 | 0.369 | 0.925 | 0.889 |
  | noon | atrium | 0.221 | 0.191 | 1.113 | 1.062 |
  | noon | floor | 0.440 | 0.400 | 1.143 | 1.100 |
  | noon | court | 0.262 | 0.230 | 1.104 | 1.070 |
  | afternoon | arcade | 0.624 | 0.600 | 0.827 | 0.782 |
  | afternoon | gallery | 0.359 | 0.331 | 1.162 | 1.116 |
  | afternoon | atrium | 0.124 (old) | 0.113 | 1.047 (old) | 1.020 |
  | afternoon | floor | 0.237 (old) | 0.219 | 0.942 (old) | 0.885 |
  | afternoon | court | 0.209 (old) | 0.221 | 0.947 (old) | 0.896 |
  | lamp | arcade | 0.451 (old) | 0.438 | 0.912 (old) | 0.888 |
  | lamp | gallery | 0.416 (old) | 0.424 | 0.714 (old) | 0.680 |
  | lamp | atrium | 0.497 (old) | 0.443 | 0.851 (old) | 0.855 |
  | lamp | floor | 0.391 (old) | 0.335 | 0.812 (old) | 0.827 |
  | lamp | court | 0.471 (old) | 0.453 | 0.686 (old) | 0.667 |

  The arcades reach 0.861 and 0.782 (goal 0.85 and 0.75; 0.789 and 0.723 before); indirect rel. is
  below the probes alone in all seven views measured against the current probes and in thirteen
  of fifteen counting the older table (afternoon court and lamp gallery are the two left, which
  were afternoon floor and lamp gallery before). On lavapipe under the validation layer, the
  functional suite (281) and the Vulkan integration suite (98) pass; the corridor of
  `integration/probeocclusion.swg` keeps its floor within 3.6 % of the probes alone with the
  screen-space diffuse light (0.1506 against 0.1563). These were measured on the branch before the
  merge of master's radiance cache and probe lookup (whose irradiance lookup now biases along the
  normal only; the resolve starts its lookup 1.6 biases before the hit so that the point read
  stays 0.6 of a bias in front of it, as before): the merged tree compiles its resolve to SPIR-V
  but could not be built or scored here, as the prebuilt compiler predates master's `pixel`
  module, and the 15-view table was not re-run on it.
- Decision: the traced reflections resolve at the resolution of their rays and the shared temporal
  denoiser upsamples them, as the screen-space signals do. The resolve reads the guide of the rays'
  resolution (`ScreenSpaceLighting.guide`: the screen-space passes' own when they declared it, else
  declared for the traced reflections after their trace) instead of the G-buffer, and rough lobes
  reuse more rays: `samples` for a mirror, twelve at roughness one, the last four further away.
  The shared denoiser receives the ray resolution and its scale, so its guided three by three
  upsample replaces the full-resolution resolve; the composition pass is unchanged. (The
  measurements below were taken with the traced reflections' own accumulation, which upsampled
  the same way from a shared tile, before master moved them to the shared denoiser.)
- Decision: the Karis weights of the traced resolve give way to a bound of the brightest ray: by
  sixteen times the weighted mean luminance of the other rays, but never below the second brightest
  ray nor below sixteen times the white of the exposure. Only an isolated ray far above white is
  bounded, so lobes that mix sunlit and shaded hits keep their mean. On the six arcade and gallery
  views (120 frames) a bound of four times the others alone cost noon arcade indirect rel. 0.477 to
  0.511 and energy 0.80 to 0.70, and lamp arcade 0.364 to 0.406; eight times with four times white
  still cost noon arcade 0.477 to 0.485; sixteen and sixteen stay within 0.002 of no bound at all
  (noon arcade 0.479, noon gallery 0.346 against 0.343). The afternoon gallery, which lost energy
  to the Karis weights (0.90 to 0.81 in the table above), now reads indirect energy 0.98 and
  indirect rel. 0.290 with the traced reflections (`screenRoughness` 0 and 0.6) against 1.11 and
  0.321 without, FLIP 0.134 against 0.143; the lamp arcade keeps its gain, indirect rel. 0.433
  without against 0.364 with, energy 0.86 against 0.94 (120 frames, current master).
- Decision: `screenRoughness` stays 0.4. On the six arcade and gallery views, 0, 0.4 and 0.6 differ
  by at most 0.002 in indirect rel. and 0.0005 in FLIP: Sponza's surfaces are rough enough that the
  screen-space hits hardly ever cover a traced lobe, and 0.4 keeps the screen's exact hits where a
  glossier scene has them. `prismbench -screen-roughness` overrides it.
- Decision: hits keep the probes' irradiance for their diffuse part and the probes' radiance
  toward the mirror direction for their specular part (the optional radiance-cache shading is not
  needed: the second glossy bounce already reads the probes' radiance).
- Progress: cost at 320x180 on lavapipe under the validation layer, the last of twelve frames
  (`integration/tracedreflections.swg`), before then after: trace 1.6 then 1.0 ms, resolve 17.3
  then 1.4 ms, accumulation 4.2 then 3.5 ms, the three passes 23.1 then 5.9 ms (a quarter); the
  mirror image of the slab reads 247 red against 66 green (246 and 63 before), the floor away from
  it 48. After the merge with the shared denoiser: trace 1.0 ms, resolve 1.3 ms, shared denoiser
  3.5 ms, composition 0.7 ms, 6.5 ms in all; the frame's GPU median 24.3 ms without the traced
  reflections, 32.2 ms with them. `functional/tracedreflections.swg` checks that half resolution
  shares the screen-space guide and that full resolution declares the full-resolution guide between
  the trace and the resolve.
- Progress: Sponza with the probe volume and the screen-space lighting, without then with the traced
  reflections, 2026-12-12, lavapipe, 640x360 against the cached 256-sample reference,
  `--frames 60`. The fifteen-view table was not re-run (benchmark budget of the campaign); the three
  views below are the campaign's reference views; frame times are medians on a machine shared by
  four agents. FLIP, SSIM and indirect rel. improve in all three, rel. is equal; the afternoon
  arcade's indirect energy falls from 0.96 to 0.88 while its indirect rel. falls from 0.615 to
  0.558, the lamp atrium's rises from 0.84 to 0.90.

  | Rig | Camera | FLIP | SSIM | Rel. | Indirect rel. | Indirect energy | Frame ms |
  | --- | --- | --- | --- | --- | --- | --- | --- |
  | noon | arcade | 0.107 to 0.093 | 0.539 to 0.563 | 0.46 to 0.39 | 0.527 to 0.446 | 0.76 to 0.76 | 1136 to 1269 |
  | afternoon | arcade | 0.027 to 0.026 | 0.831 to 0.837 | 0.53 to 0.48 | 0.615 to 0.558 | 0.96 to 0.88 | 1187 to 1015 |
  | lamp | atrium | 0.060 to 0.059 | 0.866 to 0.869 | 0.14 to 0.14 | 0.433 to 0.415 | 0.84 to 0.90 | 1381 to 1465 |

- Decision: traced reflections turn on with the probe volume, at `High` and `UltraHigh` through
  `RenderSettings.setQuality`, where the device can trace. The numbers allow it: no scored view is
  worse, and the three passes cost a quarter of what they did. The hits' further bounces are the
  probes', which every level enables, so the upload already builds the traced scene.
- Decision: the probes a frame updates are scheduled on the GPU. A schedule pass of one workgroup
  (`lighting/shaders/probeschedule.comp`, before the trace) lists them in a buffer by three sweeps
  over every probe in turn, within the ray budget: the fresh probes (entered the volume, or woke up
  and were never blended there), then those whose last irradiance update lay at least twice beyond
  its noise (`ProbeVolume.ChangePriority`, the excess the blend now keeps in the probe data), then
  every other probe. A probe that traces every ray costs the rays per probe; an inactive probe
  traces its 32 fixed rays only and costs those, not a slot. The first probe the budget no longer
  covers ends the schedule and becomes the cursor of its sweep, each sweep keeping its own, so a
  flood of fresh probes (a moving camera) does not skip the turn of the others. The pass writes the
  arguments of the indirect dispatches of the trace (twice: the probes that trace every ray, then
  the fixed-ray ones), the relocation and the two blends; ray results are packed by slot, so the
  ray buffer holds the budget. The probe data grew to three texels: the frame of the last blend, the
  frames since the one before, and the last excess. After the merge with master's pending state,
  the fresh sweep also lists pending probes (moved, or woken from their fixed rays, waiting for a
  complete ray set), and master's update count, which restarts whenever a probe leaves the active
  state, replaces the branch's separate blend count. `ProbeVolume.scheduled` is the CPU
  statement of the rule.
- Decision: the hysteresis is per frame. `GlobalIlluminationSettings.hysteresis` (now 0.995) is
  raised to the frames since the probe's previous blend, 0.970 for a probe updated every sixth
  frame, so the history lasts as long whatever the budget and the priority give a probe; a volume
  updated whole each frame keeps 0.995 per update. A light change is handled by the lighting edit
  below, not by the noise estimate.
- Decision: the cold start weighs a new probe's irradiance updates by the cube of their rank
  (`min(h, 1 - 4 / (updates + 3))`) rather than equally: the early updates read probes that do not
  hold the further bounces yet, and the plain mean kept them, a bias decaying as one over the
  updates; with weights of power a it decays as one over the updates to the a + 1. A model of the
  bounce iteration (an update brings `e + rho * stored`) after 12 updates: rho 0.5, mean 0.84 of
  the converged light, linear weights 0.92, squares 0.96, cubes 0.97; rho 0.7, 0.64, 0.76, 0.82,
  0.86. The price is noise while the ramp lasts, four times as many blends before it reaches the
  hysteresis. The distance blend keeps the mean.
- Progress: `functional/probevolume.swg` checks the rule (each probe once per round, fresh then
  changed probes first whatever the turn, a flood of fresh probes leaving the other cursors in
  place, inactive probes costing their fixed rays: seven slots of 64 rays serve three active and
  eight inactive probes). `integration/globalillumination.swg` checks the GPU pass on lavapipe
  under the validation layer against that statement, frame by frame, from the probe data and
  cursors the previous frame left: 512 fresh probes served once each over eight frames of 64
  slots, then more probes than slots per frame once the yard's inactive probes are known, and the
  plane of probes entering the volume as the camera moves by one probe served first. The sun-move
  test reaches nine tenths of the change after 9 frames (14 before) and stays within 2.9 % of it
  (1.3 % before, the ramp's noise; the test asks 10 %). The corridor of
  `integration/probeocclusion.swg` after twelve frames: probes 0.168 (0.156 before), with the
  screen's diffuse light 0.162 (0.151), so 3.7 % of its 5 % (3.6 % before); with linear weights
  4.6 %, squares 4.9 %.
- Observation: the corridor's gap is the screen's lag, not the probes' cold start. Over 128 frames
  the probes alone read 0.154, 0.168, 0.165, 0.188 at frames 6, 12, 24, 48 and 0.168 on average
  over frames 64 to 128 (master: 0.147, 0.156, 0.162, 0.198, mean 0.168): the probes now hold
  their settled light by frame 12 (93 % before). The screen's value, 3.7 % below the probes at
  frame 12, is 3.6 % above them at frame 48. The floor's 3x3 block swings by up to 9 % of its mean
  between frames once settled (8 % on master), the noise of 32 random rays per update read by few
  probes; the noise of those rays sets the margin.
- Observation: square-root interpolation in the probe volume contributes to the lamp rig's
  bias. In the lamp atrium, the raster direct light holds 1.050 of the offline reference's direct
  light (std.prism.022), and the probe frame's full energy is 1.021. Interpolating the
  irradiance linearly instead of in its square root raises the lamp's indirect energy from 0.798
  to 0.857 (atrium) and 0.850 to 0.987 (arcade): the Jensen gap of the square root is largest
  where a point light makes neighboring probes differ most. It is not the fix: indirect rel rises
  (0.480 to 0.489, 0.448 to 0.474), and under the sun the square root is what keeps the sunlit
  probes from leaking into the arcades (noon arcade indirect energy 0.868 to 1.357, indirect rel
  0.576 to 0.714; afternoon after noon 0.870 to 1.128, 0.664 to 0.772). The glossy bounces add
  about five points (lamp atrium 0.87 to 0.92 with the traced reflections, above). The Chebyshev
  weights and the octahedral resolution normalize their weights and lose no energy by
  construction. The traced point light uses the punctual falloff and shadow ray in
  `tracePunctual` and `traceAny`.
- Progress: Sponza with the probes alone (`gi-run --frames 120 --prism-option=-gi --prism-option=true`),
  2026-12-12, lavapipe, 640x360 against the cached 256-sample reference, master (b50d9162 and
  later) then this change; the afternoon arcade "after noon" view renders 120 noon frames first
  (`-before-sun 0.309017 0.951057 0 -before-frames 120`), then the frames given:

  | View | FLIP | Indirect rel. | Indirect energy |
  | --- | --- | --- | --- |
  | noon arcade | 0.126 to 0.111 | 0.578 to 0.576 | 0.897 to 0.868 |
  | afternoon arcade, 30 frames after noon | 0.034 to 0.031 | 0.649 to 0.682 | 1.110 to 0.955 |
  | afternoon arcade, 120 frames after noon | 0.030 to 0.029 | 0.655 to 0.664 | 0.887 to 0.870 |
  | lamp atrium | 0.062 to 0.062 | 0.484 to 0.480 | 0.811 to 0.798 |
  | lamp arcade | 0.051 to 0.054 | 0.433 to 0.448 | 0.919 to 0.850 |

  After the sun moves, the arcade holds 0.955 of the reference's indirect energy 30 frames later
  where master still held the noon excess (1.110). Lamp arcade without the changed sweep reads
  0.901 / 0.451, with the plain mean ramp 0.874 / 0.436: both parts move it by about the noise of
  one run. The fifteen-view table was not re-run: the run was stopped after thirteen views to
  spare the shared machine (lamp floor and court missing). Against the probes-alone table above
  (before the variance-guided hysteresis), FLIP / indirect rel. / indirect energy: noon gallery
  0.094 to 0.109 / 0.411 to 0.475 / 0.836 to 0.764, noon atrium 0.082 to 0.081 / 0.223 to 0.213 /
  1.121 to 1.103, noon floor 0.078 to 0.077 / 0.449 to 0.445 / 1.134 to 1.134, noon court 0.043
  to 0.042 / 0.282 to 0.271 / 1.136 to 1.117, afternoon gallery 0.170 to 0.147 / 0.381 to 0.336 /
  1.064 to 1.148, afternoon atrium 0.035 to 0.036 / 0.124 to 0.127 / 1.047 to 1.047, afternoon
  floor 0.038 to 0.041 / 0.237 to 0.223 / 0.942 to 0.940, afternoon court 0.062 to 0.062 / 0.209
  to 0.208 / 0.947 to 0.939, lamp gallery 0.040 to 0.040 / 0.416 to 0.424 / 0.714 to 0.697.
- Decision: an edit of the lighting (master's hash of the lights and environment) stamps its frame
  in the volume constants, and each probe blends the plain mean of its updates since the edit,
  never below a hysteresis of 0.3, so an animated light keeps master's 0.3. The excess of an update
  over its noise now only orders the schedule's changed sweep and no longer lowers the hysteresis.
  On the merged tree, `integration/globalillumination.swg`'s sun move reached nine tenths of the
  change after 35 frames (master 022ac559: 37): the light arrived within two frames but swung by up
  to 12 % of the change once settled. Master's relighting window (0.3 for every blend for two
  rounds of the budget) left every probe as noisy as one update, which 0.97 per update then
  averages out over some 200 frames; and the variance-guided hysteresis fired on 20 to 40 % of a
  settled scene's active probes at any frame (half of 32 random rays is a coarse estimate of the
  noise). Without the window: 71 frames (spikes of 20 %); the window as a restarted cube ramp: 35;
  without the variance-guided hysteresis: 28, spread 1 %; with the plain mean: 8, spread 2 %.
- Decision: a probe that moved but stays inside geometry or far from any surface stays inactive;
  only a probe that shading would read becomes pending (master made every moved probe pending).
  Relocation reads the fixed rays alone, so the full rays of a pending probe bought nothing, and a
  probe deep in a wall or the ground steps out over several traces: in the yard, 64 to 128 probes
  stayed pending for dozens of frames, each taking a full slot of the fresh sweep, which starved the
  other sweeps under a small budget. The sun-move test then reaches nine tenths after 3 frames,
  spread 2.4 % of the change.
- Next: score the probe-lit diffuse hits on the merged tree (noon arcade, afternoon arcade, lamp
  atrium) once a compiler builds it, and the fifteen views against probes alone on one build;
  bound the feedback of the lit scene into the hits apart from the probes' estimate at a hit (a
  hit lit by the current frame's direct light plus the probes' light needs the hit's albedo, which
  the G-buffer does not keep); keep the sunlit hits' direct light, which the probes blur (lamp
  gallery and afternoon court are the views left above the probes alone); the screen reflections
  now cost the arcades the most (0.03 of energy each). Shorten the screen's
  temporal lag from a cold start, which sets the corridor test's margin now that the probes hold
  their settled light by frame 12. Probes: an interpolation that keeps the leak control of the
  square root without its Jensen loss where a point light makes neighbors differ (interpolate
  linearly among the probes the visibility test trusts, or correct the square root's mean by the
  spread of the eight values); lower the noise of an update (more random rays, or the fixed rays
  in the irradiance with their own weight), which the faster ramp exposes; place the probes of a
  floor at its height, or weigh them by the height of the point, where they now read 14 % bright
  in the corridor; time the schedule pass on a GPU and split it across workgroups for volumes of
  many probes (one workgroup walks every probe three times); prioritize inactive probes that wake
  up; then the 15 views.
  Traced reflections: continue the screen-space rays that leave the screen or pass behind a surface
  in the traced scene from where they stopped, instead of tracing a second ray and classifying it;
  find why the traced lobes of the sunlit arcades read darker than the reference (noon arcade
  indirect energy 0.76 with or without them), with the hit shading's further bounce as the probe;
  turn them on by default with the probe volume; re-run the fifteen views once the campaign's
  benchmark budget allows.
  Screen-space: time the passes on a GPU, where the shared tiles should pay, and on an idle machine
  for a firm ratio; there, measure again one temporal pass over the three histories (one G-buffer
  read, one reprojection test), which did not win on lavapipe, against accumulation at the signal
  resolution with the upsample moved into the shading. Find the light the anti-aliasing loses on
  Sponza (the weights divided by luminance, half of it in the arcade, and the clipping of sub-pixel
  highlights), also the bias of those weights at bright edges, then judge it against four samples
  again for the default, with the anti-aliasing of master since 2026-12-12 (the current frame
  read at its unjittered position, moving pixels rejected by depth), which the table above
  predates.
  Measure higher probe-ray budgets with hardware ray queries on a mid-range GPU, against the
  pinned offline reference and an interactive frame-time budget. Render the pinned 1280x720,
  1024-sample reference once on a workstation and keep its cache.
- In the Bistro comparison, shaded facades and planters are brighter than Cycles. On the oblique
  view, screen-space reflections alone keep the rough stone close to the probes, while the
  geometry-traced reflections cause most of its excess brightness. Measure the incident glossy
  lobe at the same camera and sky, including sky misses and the light returned by second hits.
  The original GLB's black material occlusion maps expose gaps in traced coverage wherever the
  renderer falls back to the environment.
  [Bistro fixture and public renders](../bench/render-benchmark/README.md#external-scenes)
  Keep the Vitrine floor under the tabletop as a near-field visibility control in the same
  campaign. Run the existing probe-lit recipe at all three angles and check the same patches
  with probes disabled and after a camera cut. Compare the occluded floor and exposed floor
  under the same sky when adjusting probe visibility or screen-space contact shading.
- The repaired 986 MB FBX2glTF exterior on the workstation is a separate Bistro control.
  Its almost grey materials reproduced on Intel Arc and on lavapipe with the same camera,
  lights and exposure. All 274 textures arrived, including 132 BC5 normals. Decoding the
  missing blue channel as a negative Z turned the normals inward, including in cached
  texture packs. Reconstructing Z from XY in the material shader restores the painted
  scooter, red awnings, foliage and paving on the Intel Arc with the same packs and on
  lavapipe with freshly cooked textures.
  Compare the remaining differences with Cycles using the corrected normals before tuning
  probe visibility and bounced irradiance on this scene.
- Done when: in Sponza, moving the sun changes the bounced light in the galleries within a few
  frames, at interactive frame times on a mid-range GPU, and the image stays close to the path-
  traced reference.
- Geometry: streamed primitives are traced through a fixed proxy level of detail, built and
  measured in std.prism.024 (stage 9); what remains of it is listed there.
- Related: std.prism.019, std.prism.022, std.prism.012

### std.prism.024 — Stream resources by priority, with mipmaps and levels of detail

- Evidence: import decodes every buffer and image before the first frame, the whole scene is
  uploaded at once, and textures are decoded to RGBA8; FlightHelmet and Sponza wait for every
  texture before showing anything. The decoders exist as components that glTF import uses
  without registration:
  `Prism.Meshopt` (`src/import/gltf/meshopt.swg`) decodes every `KHR_`/`EXT_meshopt_compression`
  bitstream and filter, bit-exact with the reference scalar decoder on BrainStem and
  MeshoptCubeTest. Attribute groups decode through the byte-shuffle path of the reference SIMD
  decoder (`Math.Simd.shuffle`), about 2.2 times the former scalar path on 16 MB of output;
  the delta reconstruction is still scalar, where the reference transposes and sums four
  lanes at once (`decodeDeltas4Simd`). `std/pixel` decodes KTX2 UASTC (Zstandard or not) to RGBA8
  for every level (`decode/basisu/uastc.swg` through `TextureBlocks`), 51 Mtexel/s with
  Zstandard on FlightHelmet. It also decodes BasisLZ (ETC1S) to RGBA8, alpha slices included
  (`decode/basisu/etc1s.swg`): the five ETC1S textures of FlightHelmet reach 34.9 to 38.7 dB
  PSNR against their source PNGs at 2048x2048, about 10 ms each inside the decoder (420
  Mpixel/s, one thread, Linux release; slice decoding is 4 to 5 ms of it, serial Huffman).
  `ImageReader.readCompressedTexture` transcodes ETC1S to BC7 mode 5 blocks with their layout
  (a CPU-side `CompressedTextureSource`), about 7.5 ms for 2048x2048 with per-selector cached
  fits and SIMD endpoints, decoding to 43 to 53 dB PSNR of the RGBA8 path. The reader layers
  around both add 1 to 3 ms per image. UASTC transcodes to BC7 the same way
  (`decode/basisu/uastc.bc7.swg`, a port of the reference transcoder): each of the 19 modes becomes
  the BC7 mode that keeps its weights, with p-bits picked per endpoint. Random blocks of every mode
  decode within 42 to 55 dB of the UASTC texels and the FlightHelmet normal crop within 53 dB; a
  2048x2048 texture of random blocks takes about 16 ms (260 Mtexel/s, one thread), against 8 ms
  to decode it to RGBA8 (a vector palette, exact in 16-bit lanes), with table-driven p-bit searches, indices packed as one word, and the
  fused rounding of the release build reproduced exactly so every configuration writes the same
  blocks. `DecodeOptions.transcodeTarget` also sends UASTC to ASTC 4x4
  (`uastc.astc.swg`: the coded endpoints, weights and partition seeds rewritten under each mode's
  ASTC block mode, subsets that would trip blue contraction swapped, solid blocks as void
  extents), which decodes to exactly the UASTC texels for every mode and for the FlightHelmet
  crop, and to ETC2 RGB or RGBA (`uastc.etc2.swg`: ETC1 colors from the encoder's flip,
  intensity and bias hints, EAC alpha from its table hint), about 28 dB on that crop, 2 dB under a
  search of every flip and intensity. The 2048x2048 random texture takes about 11 ms to ASTC
  (380 Mtexel/s), 14 ms to ETC2 RGB and 19 ms to ETC2 RGBA, with SIMD subblock sums, bias,
  thresholds and selector ranks, a vector EAC search and the ASTC weights reversed as whole
  words, writing the same bytes in every configuration. `std/pixel` decodes
  ASTC 4x4 LDR and ETC2 RGB/RGBA (ETC1, T, H, planar and EAC) blocks on the CPU, also read from
  KTX2 Vulkan formats 147/148, 151/152 and 157/158. ETC1S takes the same three targets:
  ETC2 RGB exactly (an ETC1 differential block with a zero delta), its alpha slice as EAC blocks
  searched once per alpha endpoint and set of used levels, and ASTC from the BC7 least-squares
  fit, with 8-bit endpoints when opaque and a dual plane of 48-level endpoints with alpha (the
  layouts of UASTC modes 1 and 11), 32 to 58 dB on the FlightHelmet levels. With slice decoding,
  the 2048x2048 MetalParts base color reads in about 5.4 ms to ETC2, 7.4 ms to BC7 and 8.4 ms to
  ASTC. The ETC1S global codebooks are decoded again for each
  image read; cache them per file when mip streaming needs it. `Prism.Draco` (`src/import/gltf/draco/`)
  is a native port of Draco 2.2 mesh decoding: sequential and Edgebreaker connectivity
  (standard and valence traversals, attribute seams), rANS and tagged/raw symbol coding, and
  every attribute prediction of 2.2 (difference, parallelogram, multi- and constrained
  multi-parallelogram, portable texture coordinates, geometric normals, wrap and octahedron
  transforms). It decodes all 253 Draco primitives of the 16 glTF-Draco sample models with the
  same triangles as their plain glTF variant within quantization, at about 4 Mtri/s or 41 MB/s
  of compressed input (134,483 faces in 33.7 ms, one thread, Linux release), with vertex fans
  gathered once, rANS decoded in registers and SIMD for its tables and zigzag decoding. `decode` takes
  `Limits` on faces, points and bytes, and `Draco.GltfDecoder` implements
  `Gltf.IPrimitiveDecoder` for `KHR_draco_mesh_compression`, which the glTF importer uses
  unless another decoder is registered. The device contract takes block formats:
  `TextureFormat` has BC1 to BC7 (BC6H unsigned and signed), ASTC 4x4 and ETC2 (RGB and RGBA)
  with their sRGB variants, `DeviceFeatures` says which of the three families (BC, ASTC, ETC2) the device samples and
  `preferredTextureCompression` picks BC7, then ASTC, then ETC2. `createTexture` takes every
  level of a compressed texture, largest first, and `writeTexture` takes whole blocks; compressed
  textures are never renderable, 3D or read back. The Vulkan device enables the BC, ASTC LDR and
  ETC2 features and reports one only when both encodings can be sampled, filtered and copied
  into. `ImportOptions.textureCompression` makes the glTF importer keep, next to the RGBA8 image,
  the transcoded block chain of each KTX2 image (`Scene.compressedImages`), and the stored chain
  of a KTX2 or DDS texture of BC, ASTC or ETC2 blocks, turned top-down by
  `Pixel.CompressedTextureSource.turnTopDown`; `Renderer.upload` uploads that chain when the
  device samples its format, else the RGBA8 image. A color read needs an sRGB variant, so BC4,
  BC5 and BC6H blocks go up only for data reads, and BC4 reads as red on the GPU and as gray when
  decoded, so its blocks go up only for images every material reads through its red channel.
  Pixel extracts BC6H blocks from DDS and KTX2 and decodes them to RGB half floats. HDR
  environment panoramas are still baked from decoded images.
  A recording test checks the contract, the import of the FlightHelmet lenses KTX2 to each target
  and the fallback; an integration test (`integration/compressedtextures.swg`) draws each format
  the device samples and compares it with the CPU decode: the transcoded lenses texture within 1,
  BC1 to BC5 within 2 (BC3 alpha, BC4 and BC5 interpolation rounds differently across decoders),
  BC6H exactly. It passes on lavapipe (Mesa 25.2, Linux) for BC7 and BC1 to BC6H under the
  validation layer; lavapipe has no ASTC or ETC2, which still wait for a GPU.
  Pixel's OpenGL renderer uploads BC1 to BC7 blocks directly, BC6H included as RGB half floats:
  blocks that cannot turn bottom-up go up top-down, and the base shader flips their vertical
  texture coordinate while readback reverses their rows. It keeps decoding ETC2 and ASTC on the
  CPU.
- Decision: streaming is two layers. The generic part is `Prism.Streaming` in `std/prism` (`src/assets/`; it began as the `std/assets`
  module, merged into Prism, see std.assets.md), which also holds the pack format (`Prism.Streaming.Pack`) and cooking (`Prism.Cook`,
  std.assets.001) and depends on nothing but core (threads, files, Zstandard, hashing). It began
  in core; the owner moved it out: streaming and cooking are engine capabilities shared by audio,
  physics, gameplay data, tools and servers without a GPU, so they cannot live in Prism, and they
  are too large and too specialised for core. It knows nothing of Prism:
  a `Streaming.Loader` takes requests for byte ranges of named resources, each with a priority,
  dependencies, a coalescing key and an optional decode function, and hands back bytes ready to
  use. Prism plugs resource kinds in as decode functions and keeps GPU residency to itself. A
  request is a handle with a generation; one handle per holder, so identical requests (same key)
  share one entry, counted by its handles, whose priority is the highest of its holders and of
  the requests that depend on it. An entry moves through `Queued` (in a priority heap whose keys
  change in place), `Reading`, `Waiting` (read, its dependencies not yet ready), `Decoding` (a
  `Swag.Work` at `Background` priority, a bounded number at a time, highest priority first),
  `Ready`, or `Failed`; uploading, partially resident and resident are the owner's states on top
  of `Ready`. Releasing the last handle cancels: a queued entry leaves the heap at once, a read in
  flight or a decode finishes its stage, then frees its memory and delivers nothing, and a
  dependency stays alive while a dependent holds it. A failed or cancelled dependency fails its
  dependents. Completions are delivered only by `Loader.pump`, on the thread the owner chooses
  (the renderer calls it once per frame); between pumps, stage transitions happen on the thread
  that finishes a stage, so a frame never waits and a level does not wait a frame per stage. A
  manual mode advances only inside `pump`, decodes included, for deterministic tests. Staging
  memory (read buffers and decoded output) is charged to a budget: a read starts only while it
  fits and fewer than the configured reads are in flight, so an owner that does not consume
  ready data stops new reads (back-pressure). The task graph needs no external completion for
  this: the frame does not wait on loads, it pumps them, and a decode that wants parallelism runs
  a graph of its own inside its `Work`; std.core.064 keeps external completions for a frame job
  that must start after a GPU or loader event in the same frame. All I/O is batched, for the
  fast-SSD stacks: a `Streaming.ISource` takes a batch of `Streaming.Read` records and completes
  them in batches through a completion queue (the DirectStorage queue and io_uring model), never
  one blocking read per call. A read declares its stored range, its codec, its uncompressed size
  and its destination (staging memory the loader owns, or an opaque device buffer target of the
  owner), and a source says which codecs it decompresses itself; the loader decompresses the
  rest on the CPU before the decode. The file source submits batches to an `io_uring` ring on
  Linux and to I/O threads of its own elsewhere, so no pool worker blocks; the Windows I/O ring
  replaces those threads behind the same interface. DirectStorage on PC (GDeflate decompressed on
  the GPU into a destination buffer), Xbox Velocity (DirectStorage with BCPack) and the PS5 I/O
  complex (Kraken in hardware) each become a source that accepts reads of its codec with a device
  destination; nothing above the source changes. On the GPU, a streamed texture is reallocated
  to change its resident levels: going finer creates a texture of the new size, writes the new
  levels, copies the resident ones into it on the GPU (`IDevice.copyTextureLevels`), takes a new
  table entry and writes it into the material records that read the texture, and retires the old
  texture and entry through the device's deferred destruction. A frame makes at most one change
  per texture: its tail, or every finer level ready in a row, within a per-frame upload budget. A table entry
  in use by a submitted frame is never rewritten (update-unused-while-pending forbids it), and the
  material records are written in queue order, so no pipeline, shader key or CPU material changes:
  the shader key lists a streamed slot from the start and reads a neutral 1x1 texture (white,
  black for emission, a flat normal) until the texture's tail is resident. Eviction is the same
  move toward a smaller allocation: over the GPU budget, the texture of lowest priority (ties:
  the least recently raised) drops its finest level first, never its tail. Sparse residency,
  where a device has it, would replace the copy behind the same renderer contract. The tail is
  the run of levels at most 128 texels on a side, read and uploaded as one request; finer levels
  are one request each, at a priority that falls with their size, so across a scene every tail
  comes first and every level 0 last. KTX2 stores the smallest levels first behind its header,
  so the header and the tail are two short reads. Images without levels (PNG, JPEG) stream as one
  request decoded on a worker, whose mip chain the GPU builds; their lasting answer is the cooked
  container.
- Cooked container: one versioned file format for everything Prism derives from source assets,
  not one per kind. It absorbs the environment cache of std.prism.019 (`PRISMIBL` files: version,
  kind, key, size, xxHash64, cube levels as half floats): a header with a magic, a format version,
  the producer's identity (compiler build, device identity where the content depends on it) and
  the content key; then a table of sections (texture, mesh buffers, environment cubes and
  harmonics, BRDF table), each a list of resources, each resource a list of levels or ranges;
  then the payload, stored as independently decompressible chunks of at most 64 KiB of output,
  each starting on a 4 KiB boundary, with a chunk table giving the file offset, stored size,
  output size and codec (none or Zstandard now; GDeflate, Kraken or BCPack written by a platform
  cooker), so any range is read and decompressed chunk by chunk by a CPU or a hardware path.
  Texture levels are stored smallest first in the device's block format, so a streamed texture
  reads its tail and each level as a byte range exactly as from KTX2 (stage 4, done). Migration of the
  environment cache (`src/lighting/environmentcache.swg`, done in stage 4): its `.prismibl` files of kind
  `Environment` and `BrdfTable` become environment and BRDF sections of this container under the
  same key, which already hashes the device and the filter shaders; `EnvironmentCache` keeps its
  read and write contract and reads its payload through the container's reader (an `ISource`),
  and a file of the old format is treated as a miss and rewritten once.
- Stage 1 (done): `Prism.Streaming` (loader, batched `ISource`, `FileSource`, `MemorySource`) with
  headless tests of priority, reprioritization, cancellation in each stage, coalescing,
  dependencies, failure propagation, budget back-pressure and a stress run; `Pixel.Ktx2Levels`
  reads one KTX2 level from its own byte range; `ImportOptions.deferImageFiles` leaves external
  image files to the renderer (`Scene.imageFiles`), and `Renderer.upload` streams them
  (`src/renderer/streaming/imagestreaming.swg`): header and level index, then the tail, then each finer
  level, decoded on loader workers to the block format the device samples (the importer's rules)
  or RGBA8, raised as above; PNG and JPEG files arrive whole. `Renderer.setImagePriority` (zero
  pauses an image, cancelling its pending levels), `setImageUploadBudget` (64 MiB a frame by
  default) and `imageStreamingStats` are its controls. The Vulkan device now retires an object
  released while upload commands are recorded only once they are submitted: destroying a
  texture right after writing or copying it had invalidated the pending upload buffer. A Vulkan
  test on lavapipe checks the neutral, tail and full frames, every level's content after the
  copies, equality with the synchronous upload (RGBA8 and BC7), pause and resume, with no
  validation message.
- Measured (prismbench `-load`, FlightHelmet at 640x480 on lavapipe, 4 shared cores, warm file
  cache, three runs each; times from the start of the import, device already open): KTX2
  BasisU decoded at import (`Decoded`, GPU-built mips) reaches its first frame at 1.20 to 1.28 s,
  transcoded at import to BC7 (`Blocks`) at 1.47 to 1.51 s; streamed, the first frame (neutral
  texels) ends at 0.80 to 0.84 s, every level is read and decoded by then (31.6 MB read, peak
  staging 72 MB), and full detail follows at frame 3: 2.01 to 2.10 s with the default 64 MiB
  budget, 1.50 to 1.56 s at frame 2 with an unlimited one. The PNG variant: 1.25 to 1.29 s
  decoded; streamed, first frame 0.81 to 0.85 s, data ready 0.93 to 1.06 s, full detail at
  1.27 to 1.30 s unlimited, 1.54 to 1.59 s (frame 5) with the default budget. The final streamed
  frame equals the `Blocks` frame (KTX2) and the `Decoded` frame (PNG) pixel for pixel. A
  lavapipe frame of this scene costs 0.4 to 0.7 s on the CPU, so time to full detail here is
  counted in frames: on a GPU it is the data-ready time plus two frames. The header round trip
  costs one of them (the level requests are issued by the frame that sees the header).
- Stage 2 (done): priorities from the frame and a GPU memory budget
  (`src/renderer/streaming/imageresidency.swg`). After culling and sorting, a frame job ("image demand")
  measures each streamed image its camera draws read: the most screen pixels one unit of its
  texture coordinates covers (log2, from the nearest point of each draw's world box, the
  largest axis scale of the instance, and the texture units per local unit of the primitive's
  coordinate set, computed once at upload from triangle and UV areas, times the slot's
  `KHR_texture_transform` scale), and the share of the screen the boxes cover. The next pump turns
  it into priorities: a level of side `s` is needed as much as `demand + coverage + log2(caller
  priority) - log2(s)`, so near, large images and magnified levels come first and an image no
  draw read ranks below every visible one (`setImagePriority` now scales the demand; zero still
  pauses). Each pump then plans, within `Renderer.setImageMemoryBudget` (1 GiB by default):
  tails, whole images (PNG, JPEG) and failed images are fixed; the finer levels of every image
  are taken most needed first while they fit, a resident level counting one level more needed
  so that levels do not trade places on a small change of view, and an image whose next level
  does not fit takes no finer one. Requests follow the plan: levels down to the target are
  requested, finer ones cancelled, priorities refreshed when the demand moved by a quarter level,
  and an image that waits for nothing releases its header and reads it again (its recorded size)
  when it needs a level later. Raises are made most urgent first within the upload budget; a
  finer level goes up only where the budget holds it once the levels beyond their plan are
  dropped, and the frame drops exactly what its raises and any overrun need, the least needed
  level first (ties: the least recently raised), never a tail, each image in one reallocation
  with `copyTextureLevels` toward a smaller texture (`Renderer.lowerResidency`). Byte counts use
  the delivered format, or before the tail the one expected from the KTX2 `vkFormat`
  (`Pixel.Ktx2Levels.vkFormat`, new) and the device's compression. `ImageStreamingStats` gained
  `settled`, `visible`, `visibleSettled`, `evicted` and `resident`. Tests: a headless one checks
  the measured demand against the projection, the ranking of a visible and an unseen image and
  the priority factor; another drives two textures under a budget of both tails and one level
  zero through three camera moves (recording device: resident bytes within the budget after
  every frame, the visible one complete, the other at its tail, one level dropped per move, the
  header read again); a Vulkan test on lavapipe repeats the moves and reads every level of both
  textures after each drop and re-raise, with the frame showing the finest resident level and no
  validation message.
- Stage 5 (done): `DirtyRecords` (`src/renderer/world/deformation.swg`) marks changed records of an
  `ElementArray` and writes each run of consecutive marked records once, or the whole array when
  it grows. The forward material table and the traced material array (`RayScene.retexture` marks,
  `RayScene.writeMaterials` writes once per pump) write only the records a residency change
  touched; a test checks the runs, and the streaming tests that no write after the upload reaches
  the default material's record in either table.
- Measured (prismbench `-load Streamed -memoryBudget <MiB> -orbitFrames <n>`, 640x480 on
  lavapipe, 4 cores shared with a load average near 12, so times are indicative): FlightHelmet
  KTX2 BasisU (15 streamed images, 71.3 MB resident unlimited) reaches full detail at frame 3 as
  in stage 1 (3.4 to 4.6 s here against 3.4 to 8.0 s for the stage 1 build run alternately);
  under 24 MiB it holds at most 24.9 MB, reads 15.7 of 31.6 MB and settles at frame 5, under
  12 MiB 12.3 MB, 9.1 MB read. Every image stays visible while the camera turns around the helmet,
  so nothing is evicted. Sponza with its textures written as RGBA8 KTX2 with full chains at half
  resolution (69 images, 91 MB of files; at full resolution the files pass the importer's 256 MiB
  input limit, below), seen from inside the atrium and turned through 24 frames: unlimited, 95.1
  MB resident and 99.5 MB read; under 24 MiB, at most 25.08 MB (budget 25.17 MB) over every frame,
  12 levels evicted and read again as the walls come into view, 42.6 MB read; the 65 visible
  images hold their planned levels at frame 3 in both.
- Stage 3 (done): `ImportOptions.deferMeshBuffers` leaves the geometry of primitives stored in
  buffer files, or in the binary chunk of a GLB read by `Scene.load`, in its file: the primitive
  keeps its material and the box of its position accessor, and `Primitive.deferred`
  (`src/scene/primitivefile.swg`) records its byte ranges, merged per primitive across gaps of
  up to 64 KiB, each with its meshopt encoding, and a recipe: the primitive's accessors and views
  remapped into a small glTF document (`src/import/gltf/deferral.swg`) that a worker decodes with
  the importer's own geometry path (`Parser.importGeometry`), Draco included, so the result is the
  synchronous import's, tangent generation included. The parser now reads buffers and views
  lazily when deferring. `Renderer.upload` streams such primitives
  (`src/renderer/streaming/meshstreaming.swg`): one loader request per range, keyed by an xxHash64 of its
  place and encoding so shared ranges read once, meshopt views decoded by the range's decode
  function, then a request of zero bytes (new in `Prism.Streaming`: it reads nothing and decodes
  once its dependencies are ready) that decodes the primitive and builds its vertex streams on
  the worker; each frame writes the ready primitives within `setMeshUploadBudget` (64 MiB by
  default, at least one a frame), and a primitive not resident is not drawn or shadowed.
  `setMeshPriority` (zero pauses a mesh) and `meshStreamingStats` are its controls. Skinned and
  morphed primitives, sparse accessors, data URIs, positions without a box and GLB bytes given in
  memory stay synchronous; the ray-traced scene (probe volumes, reflections, emissive lights)
  is built at upload and sees only the primitives resident then. Headless tests check the merged
  ranges, the decoded geometry against the synchronous import (plain, meshopt, Draco, GLB chunk,
  tangents) and the cases left synchronous; a Vulkan test on lavapipe checks the paused frame,
  one primitive a frame under a budget of one byte, and the final frame equal to the synchronous
  upload pixel for pixel, with no validation message.
- Measured (prismbench `-load ... -defer-meshes`, 640x360 on lavapipe, 4 cores shared at a load
  of about 10, one run each, so within roughly 30%; times from the start of the import, without
  then with deferred meshes; full detail is every image and primitive resident):
  Sponza (103 primitives, 10.2 MB read), images decoded at import: first frame 2.50 to 1.74 s,
  full 2.50 to 2.66 s; images streamed: first frame 1.33 to 0.18 s, full 3.68 to 2.58 s (meshes
  resident at 1.48 s). Sponza through gltfpack `-cc` (meshopt, 25 primitives, 1.9 MB): decoded
  images 4.35 to 1.63 s first, 4.35 to 2.36 s full; streamed images 1.20 to 0.15 s first, 3.34
  to 2.63 s full. ABeautifulGame GLB (15 primitives, 24 MB of geometry; its JPEGs are in the GLB
  and still decode at import): first frame 5.75 to 2.84 s, full 5.75 to 3.99 s. Its ETC1S and
  Draco GLB: import 1.65 to 0.64 s, first frame 4.96 to 3.16 s, full 4.96 to 5.58 s (frame 3).
  CarConcept KTX2 and Draco (109 primitives): first frame 2.32 to 0.11 s, full 3.58 to 3.26 s.
  Avocado Draco (one primitive): first frame 0.21 to 0.13 s, full unchanged at 0.77 s. Without
  geometry the first frame also skips pipeline compilation, which moves to the frames that
  receive the primitives.
- Decision (levels of detail): no scene of the corpus carries `MSFT_lod` (none of its glTF
  documents names the extension), so source levels have nothing to stream yet. Generated levels
  are the next step and belong with the cooked container: simplify each primitive meshopt-style
  (edge collapse under a quadric error, attribute seams and borders locked, an error bound per
  level) at cook time, store the levels coarsest first, stream the coarsest with the box and draw
  the finest resident level the screen error asks for; `MSFT_lod` then maps onto the same levels.
- Stage 4 (done): the cooked container is `Prism.Streaming.Pack` (`std/prism` `src/assets/pack/`), not
  a Prism type: it depends only on core (files, Zstandard, xxHash64), it is the storage
  counterpart of `ISource`, and any consumer that derives data from sources (audio, GUI
  thumbnails) can cook into it; section kinds are `u32` tags the
  producer defines, and Prism names its own (`CookedSection`: texture, mesh buffers,
  environment, BRDF table, in `src/renderer/cook/cooked.swg`). Format 1: a 64-byte header (magic
  `SWAGPACK`, version, index size, producer, key, table counts, xxHash64 of the index), then the
  section table sorted by kind, the resource table (name, opaque descriptor bytes, parts as
  ranges, chunk span, size), the parts, the chunk table (file offset, stored size, output size,
  codec, xxHash64 of the stored bytes) and the strings; then the chunks, each at most 64 KiB of
  output on a 4 KiB boundary, Zstandard where it is smaller and stored otherwise. A part that
  does not fit the open chunk starts a new one, so a level is never split across more chunks
  than its size needs. `Streaming.Codec` gains `GDeflate`, `Kraken` and `BcPack` as reserved
  values; the loader fails a read in a codec neither it nor its source decompresses.
  `Pack.Writer` builds a pack in memory and saves it through a temporary file and a rename;
  `Pack.Index` checks the version (a newer one is `UnsupportedFormatError`), every table bound
  and the index hash; `Streaming.Pack.Source` is an `ISource` over another source (normally a
  `FileSource`): each read becomes one inner read of the chunks it spans, and its completion
  checks each chunk's hash and decompresses chunk by chunk into the destination, partial chunks
  through a scratch buffer; `readResource` reads a whole resource synchronously for caches.
  The producer identity of Prism's packs hashes the layout version and the compiler build
  (`cookedProducer`); the key is the caller's. The environment cache now writes one pack per
  bake (environment or BRDF section, same key, same `.prismibl` names, same `EnvironmentCache`
  contract); an old `PRISMIBL` file, a damaged chunk, a cut file, another version or another
  producer is a miss, and the next bake rewrites the file once. `std/pixel` gained a BC7 encoder
  (`TextureBlocks.encodeBc7`, mode 6 with a principal-axis fit refined by least squares,
  p-bits forced for opaque and transparent blocks so alpha stays exact, rows in parallel;
  `CompressedTextureSource.encode`): a 67x33 gradient within 36 dB. PNG and JPEG streamed by a
  renderer with a cache directory are cooked once (`src/renderer/cook/texturecook.swg`):
  the whole file is decoded on a loader worker, its chain built by 2x2 boxes (in linear light
  for images only read as color), encoded to BC7 where the device samples it and RGBA8
  otherwise, written smallest level first as one texture resource of a pack
  `texture-<key>.swagpack` whose descriptor gives format and size, and uploaded whole that
  first time. The key hashes the path, the byte range, the file size and modification time
  (`ImageFile.modified`, which the glTF importer fills), the format and the filtering. Later
  runs read the first 4 KiB of the pack, check producer, key, descriptor and part sizes, and
  hand a `LevelIndex` to the same path as KTX2 (tail, then each finer level, under stage 2's
  priorities, budget and eviction); a missing or unusable pack cooks again, and a pack whose
  levels fail to read is deleted and cooked again. Fixes found on the way: compressed Vulkan
  textures are now created as copy sources (and block formats are reported only when
  `TRANSFER_SRC` is supported), since a streamed BC7 texture copies its resident levels into
  the next allocation; the thread backend of `FileSource` kept one completion queue per lane,
  so two owners posting before a drain sent the first's reads to the second's queue; and the
  runtime's `helpUntil` before the pool started computed an underflowed home list (a devmode
  panic). Tests: `assets` `functional/pack/pack.swg` (round trip through the loader, chunk
  layout and reads across chunk boundaries, damaged chunk, cut pack, damaged index, newer
  version, short prefix, not a pack, file save and replace, reserved codec) and the two-queue
  `FileSource` test on both backends; `pixel` `image.blocks.bc7encode.swg`; `prism`
  `functional/environmentcache.swg` (warm path, old file rewritten once, misses) and the
  environment cache integration tests; a Vulkan test (`integration/streaming.swg`) cooks a
  300x200 PNG once, checks the pack, streams it by level in a second renderer (three changes)
  to the same final frame as the cold one and as the cooked blocks uploaded at once, and cooks
  a damaged pack again, with no validation message.
- Measured (stage 4, prismbench `-load Streamed`, FlightHelmet glTF with its 15 PNG textures,
  640x480 on lavapipe, 4 shared cores, environment cache warm, three runs each): cold (no
  texture packs) first frame 0.89 to 1.05 s, data ready 8.8 to 9.8 s and full detail 9.4 to
  11.5 s (12 to 14 frames), the cost being the BC7 encode of 15 images, 12 of them 2048x2048
  (earlier runs at a higher load: 12.9 to 13.7 s data ready); the packs take 47.3 MB against
  45.2 MB of PNG. Warm: first frame 0.99 to 1.06 s, every level read and decompressed by then
  (71.4 MB of levels), the visible levels at 1.01 to 1.09 s and full detail at frame 2, 1.68 to
  1.80 s, the same with an unlimited upload budget; decoding the PNG at import (`Decoded`)
  gives its single frame at 1.24 s. The warm frame equals the cold one pixel for pixel and is
  within 52.5 dB PSNR of the `Decoded` frame (BC7 against RGBA8).
- Stage 4 follow-up (done): the Pixel BC7 encoder (`textureblocks.bc7.swg`) fits mode 6 first and
  keeps it when its squared error is within 128 per block; otherwise an opaque block also tries
  modes 3 and 1 (two subsets, 4 and 8 steps) and a block with alpha modes 5 (separate alpha, best
  rotation) and 7 (two subsets with alpha), keeping the smallest error. The partition is chosen
  without fitting all 64: the texels split in two clusters along the principal axis (two k-means
  moves), the 8 partitions nearest that split are ranked by the residual variance of their subsets
  around their own axes, and the best is fitted. Fits are generic over channels and index bits
  (unrolled), indices are found exactly for 2 and 3 bits, endpoints refined twice by least squares,
  and the anchor bits fixed by mirroring. Blocks are encoded in runs of 64 on the pool. Measured on
  the 15 FlightHelmet PNGs, level zero, 4 shared cores, mode 6 only against the new encoder: RGB
  PSNR mean 44.7 to 47.3 dB (each image 0.2 to 4.6 dB better but the flat lens normal map, above 99
  dB both ways; normals 34.8 to 38.4, 37.9 to 42.2, 43.8 to 47.2; occlusion-roughness-metal 41.3 to
  45.8; the lens base colour alpha 46.0 to 48.4 dB), encode wall time 2.8 to 3.9 s and CPU time 4.9
  to 10.0 s for all 15 (one 2048x2048 image 0.14 to 0.89 s, the noisy leather normal map the
  slowest). Earlier stage timing showed the encode is not where a cold cook spends its seconds
  (about 0.17 s of encode per 2048x2048 image before): the frames on lavapipe are.
  `Streaming.Pack.Source` no longer checks or decompresses on the I/O completion thread: its
  completion copies the stored chunks out of its staging block into the read (`Read.stored`,
  `Read.chunks`, public `ReadChunk`; a block handed over instead would have to outlive the source,
  which a renderer drops while its loader may still hold the read) and the loader runs
  `Read.unpackChunks` (hash, then None copy or Zstandard into the destination, partial chunks
  through scratch) on its decode worker before the decode; staging charges the stored bytes until
  then, and `readResource` unpacks after its wait. Tests: `assets` `functional/pack/pack.swg` (a
  read submitted to a `Pack.Source` holds its chunks unwritten until `unpackChunks`, which matches
  the levels and fails a damaged chunk); `pixel` `image.blocks.bc7encode.swg` (two-gradient opaque
  blocks choose mode 1 or 3, crossed colour and alpha ramps choose 5 or 7, each above 40 dB).
- Stage 4 remaining: qualify role-specific encoders on more scenes. Sponza's opaque color
  textures have a wide spread in BC1 error. The cooker accepts BC1 only when every mip meets
  its RGB error limit. Benchmark first-load cost on detailed color corpora, where the trial
  still costs time if most candidates fall back to BC7. Packed occlusion, roughness and metal
  stay BC7 because the channels need independent detail. BC4 is selected for images every
  material reads through the red channel.
- Stage 4 normal maps: Prism cooks normal-only images to BC5 XY and a BC4 Z plane on devices
  that sample both. It filters the original XYZ before packing and samples both planes with the
  same mip bias. The raster shader recovers the length of the filtered mean for specular
  antialiasing. On Sponza the pair cut cold full-detail time from 8.04 s to 5.79 s and
  improved PSNR against uncompressed normals in both views. The extra plane added 13.33 MiB
  of resident texture payload. Evaluate normal residency on scenes with tight texture budgets. Pre-encoded KTX2 can stream BC,
  ASTC or ETC2, or transcode Basis Universal. Direct PNG and JPEG cooking on ASTC and ETC2
  devices still falls back to RGBA8.
- Stage 4 GPU option: the opt-in Vulkan mode 6 base-level cooker reads its blocks back on a
  loader worker and falls back to CPU encoding. An isolated Sponza prototype encoded all 704
  mips with one queue submission per texture and matched separate dispatches byte for byte.
  Lavapipe measured 5.27 s for that batch and 5.35 s for separate submissions. Color PSNR
  at mips 4 to 10 fell from 40.76 dB with CPU BC7 to 34.44 dB with mode 6. Compare on physical
  hardware with separate cold cook caches, including first usable mip, full detail and frame
  times. Improve or qualify the fit on noisy maps and cutout alpha before enabling mode 6
  on coarse mips. The uncooked RGBA8 upload builds mips on the GPU.
- Stage 4b (done): the three cookers run on the assets cook cache (std.assets.001). Textures
  (`prism-texture`), mesh levels (`prism-mesh`) and environments and the BRDF table
  (`prism-environment`, `prism-brdf`) are results of `Prism.Cook.Cache`, keyed by the MD5 of the
  content of their sources (the image file, the byte ranges of a primitive, the panorama's
  pixels), their parameters and the compiler build, never by path or time; packs of the earlier
  names and producers are not found. An image or primitive starts with a lookup through its
  loader (`Cache.requestLookup`): known sources are keyed from the source index, others hashed
  on the loader workers, then the key is found in the tiers or cooked; a damaged pack is removed
  and cooked again. `Prism.CookOptions` (`RendererOptions.cook`) replaces `cacheDirectory` and
  `diskCache`: `enabled`, `directory` (default `cache` under Prism's cache root, none in tests),
  `shared` with `sharedAccess` and `copyShared`, `localBudget` (4 GiB, LRU),
  `sharedTimeout`, `racyWindow`, `onDemand` (cook what no tier holds, or stream the source
  as it is), and `textures`, `meshes`, `environments`. `Renderer.cookStats` reports the cache;
  `prismbench` takes `-cache-directory`, `-shared-cache` and `-cook-on-demand` and prints the
  hits, misses and bytes hashed. The BC7 agent's alternative (stream a key-matching pack first,
  verify the source afterwards at low priority) was weighed: with the source index a warm start
  hashes nothing, so the content check costs about 2 us a file and needs no later recook; a cold
  start hashes each source once at about 600 MB/s before its lookup.
- Measured (stage 4b, prismbench `-load Streamed` 640x480 on lavapipe, 4 shared cores, one run
  each): FlightHelmet glTF, cold (empty local tier) first frame 1.20 s, data ready 7.75 s, full
  detail 8.38 s, 45.1 MB of PNG hashed, 17 results published (48 MB); warm local first frame
  0.56 s, full detail 2.55 s, nothing hashed, 17 local hits; shared only (a second machine's
  empty local tier, a shared directory a first machine published to) first frame 0.55 s, full
  detail 2.24 s, 17 shared hits copied local, the sources hashed once into its own index.
  Sponza with `-defer-meshes`: cold first frame 0.43 s, meshes ready 16.8 s, full detail 17.4 s,
  174 results (87 MB), 248 source ranges hashed (53.4 MB); warm first frame 0.10 s, meshes ready
  1.09 s, full detail 1.33 s; shared only first frame 0.08 s, meshes ready 1.05 s, full detail
  1.61 s, 170 shared hits.
- Stage 4b shaders (done): shader compilation is a cooker of the assets cook cache (std.assets.001
  states the key and the toolchain lists). `Shader.Cache` cooks each stage as a `shader` asset
  with its `#include` files as discovered `shader-include` assets, through a `Cook.Graph` that
  runs on the calling thread (`GraphOptions.concurrent` off). `VulkanDeviceOptions` replaces
  `shaderDirectory` and `shaderSources` with three tiers: the local one under `cacheDirectory`
  (`shaders`), the baked set (`bakedShaders`, else `SWAG_PRISM_SHADERS`, else `prism-shaders`
  beside the executable, read-only) and an optional shared one (`sharedShaders`);
  `compileShaders` still turns shaderc off. `PipelineDesc.fallback` names stages drawn while
  those of `shaders` cook: when no tier holds the stages and a tier holds the fallback's, the
  device builds the pipeline from the fallback at once, queues the real stages on its cook
  thread (an `Executor` of its own, so the cook never runs on the frame), which compiles them
  and builds the pipeline with the format variants the handle gained meanwhile (it reads only
  state the device never changes after opening), and the next `submit` swaps it in under the
  same handle; a variant drawn after the cook started sends it back for that variant first.
  Destroying the pipeline cancels its cook; closing the device waits for them. Without shaderc
  the fallback stays. `shaderFallbacks` (on `VulkanDeviceOptions`, `DeviceOptions` and
  `View.open`) off compiles at once instead: a frame read back must be exact, so the tests'
  devices and views, and the benchmark's scored frames, turn it off. With it on, a test drew a
  probe-lit floor with the neutral permutation of an earlier test from the shared local tier. The renderer gives each material permutation the neutral permutation of
  its pass as fallback (`ShaderKey.fallback`: pass, alpha mode, deformation, flat normals and
  coverage, without textures, features, vertex colors, extra coordinate sets or probes).
  `VulkanDeviceStats` counts `shaderCompiles`, `shadersFound`, `blockingCompiles` (compiled
  while the creating thread waited), `fallbackPipelines`, `pendingPipelines`,
  `swappedPipelines` and `failedCooks`; `VulkanDevice.waitForShaderCooks` is for tools and
  tests.
- Decision (baked set): it is not committed. SPIR-V packs are build output, and the set must
  match the renderer's shader text byte for byte, so a committed copy would go stale with any
  change to a shader and miss silently. `tools/std/prism/shaders/bake-shaders.swgs` produces it at packaging time
  from the code itself: it opens a device on an empty local tier, creates the renderer, its
  neutral permutations (`Renderer.bakeFallbacks`, every pass, alpha mode, deformation, flat
  normal and coverage combination) and an empty frame at one and four samples, then draws the
  glTF scenes of an optional directory; its output is that local tier, with the toolchain list
  that lets a build without shaderc key its lookups. Without scenes it holds about 120 shaders,
  3 MB, baked in 7 s on lavapipe. Sync is kept by a test rather than by review: `shaders.swg`
  bakes the set in the test itself and requires that a device without a compiler draw a textured
  material from it with zero compiles, so a renderer change that leaves a pass outside the bake
  fails there. A stale shipped set degrades instead of breaking: lookups miss, and a build with
  shaderc compiles, one without fails the pipeline with the reason.
- Measured (stage 4b shaders, prismbench `-load Decoded` 640x480 on lavapipe, 4 shared cores,
  median of three; the renderer's own cook cache warm; the first frame excludes the upload):
  | Scene | Run | Device and renderer | First frame | Compiles (blocking) | Fallback, swapped |
  | --- | --- | --- | --- | --- | --- |
  | FlightHelmet | cold, empty tiers | 236 ms | 867 ms | 24 (24) | 0 |
  | FlightHelmet | warm local tier | 123 ms | 924 ms | 0 | 0 |
  | FlightHelmet | baked set, no shaderc | 46 ms | 900 ms | 0 | 4, 0 |
  | FlightHelmet | baked set, shaderc | 120 ms | 802 ms | 8 (0) | 4, 4 after 483 ms |
  | Sponza | cold, empty tiers | 255 ms | 1002 ms | 24 (24) | 0 |
  | Sponza | warm local tier | 124 ms | 1073 ms | 0 | 0 |
  | Sponza | baked set, no shaderc | 48 ms | 1001 ms | 0 | 4, 0 |
  | Sponza | baked set, shaderc | 124 ms | 1072 ms | 8 (0) | 4, 4 after 718 ms |
  shaderc compiles a Prism stage in about 4 ms, so on lavapipe the compiles move the device and
  renderer creation by about 110 ms and the first frame by less than its noise: the frame is
  lavapipe's pipeline creation and the texture work. Loading the shaderc library costs about
  75 ms of the device opening even when nothing compiles (warm against no shaderc). Each scene
  draws 4 material permutations: cold, they compile on the frame; with the baked set, none
  does, they draw neutral (untextured) for 0.5 to 0.7 s, then swap.
- Stage 4b remaining: a scene cooked ahead of time by a tool through `Cook.Graph`; a cold start
  could stream the source while hashing it instead of hashing before the lookup; load shaderc
  only at the first compile, which would take its 75 ms out of a warm start; the pipeline cook
  layer (`VkPipelineCache` by device identity, design in std.assets.001); compute pipelines and
  the renderer's fixed passes have no fallback, so a cold start without the baked set still
  compiles them where they are created.
- Stage 6 (Linux done): `Streaming.FileSource` takes `FileSourceOptions` (`backend`
  `Automatic`, `Threads` or `Ring`, `threads`, `queueDepth`) and answers `backend()`. On Linux it
  creates an `io_uring` ring of its own (raw `io_uring_setup`/`io_uring_enter`, both queues in one
  mapping, bindings in `std/linux` `linux.io_uring.swg` and `sys.eventfd.swg`; kernel 5.6 and
  later, checked through the reported features) driven by one I/O thread
  (`src/streaming/filesource.linux.swg`): `submit` only queues the batch and writes an eventfd
  whose read stays armed in the ring, so the thread sleeps in `io_uring_enter` whether it waits
  for reads or for work; it opens the files (64 kept open, never one with a read in the ring),
  keeps at most `queueDepth - 1` reads in flight, continues short reads and splits ranges above
  1 GiB, fails a range that passes the end of its file, and pushes each pass of completions as
  one batch per queue. `Automatic` falls back to the threads where the kernel or a seccomp policy
  refuses the ring (and at compile time); `Ring` then fails every read with the reason.
  `CompletionQueue.take` is public, for owners other than the loader. The `ISource` contract is
  unchanged. Tests (`assets` `functional/streaming/filesource.swg`, and the loader's file test)
  run on both backends where the ring exists: ranges ending at and past the end of the file, a
  range read in 7-byte operations, 3 000 reads of 4 to 64 KiB in one batch through a 32-entry
  ring, 100 files read twice through an 8-entry ring, destroying the source with 500 reads in
  flight, releasing half of 400 requests while they are read, and a refused ring.
- Measured (stage 6, `FileSource` alone, four 32 MiB files, random aligned ranges, one batch,
  best of 7; Linux 6.18 in a VM with a virtio disk, 4 shared cores at load 8 to 12; threads with
  2 and 4 I/O threads against the ring). Cold cache (`POSIX_FADV_DONTNEED` before each batch):
  8192 reads of 4 KiB take 28 to 42 ms on the ring against 98 to 497 ms on threads (3.1 to
  3.5 us of process CPU per read against 8.4 to 14.6), 16 KiB 65 to 71 ms against 149 to
  585 ms (6.2 to 6.5 us against 10.3 to 15.2), 2048 reads of 64 KiB 46 to 48 ms against 64 to
  576 ms (19 to 20 us against 26 to 36), 512 of 256 KiB 38 to 59 ms against 124 to 499 ms (67
  to 75 us against 87 to 110). One read per `submit` (a loader starting reads one at a time)
  keeps the gap: 4 KiB cold 26 ms against 132 to 212 ms. Warm cache, the copy dominates: 4 KiB
  costs 0.59 us of CPU per read on the ring against 0.91 to 1.10 us, larger reads the same CPU,
  but the ring copies cached data on its one thread, so 16 to 256 KiB batches take 1.1 to 1.5
  times the wall time of 2 to 4 threads (about 4 to 5.5 GB/s against 4.4 to 8.6). Forcing
  worker threads for reads of 64 KiB and more (`IOSQE_ASYNC`) recovered the warm wall time
  (256 KiB in 10 ms against 11 to 12) but cost cold CPU and latency (64 KiB cold 70 ms, 27 us
  per read), so it is not used. FlightHelmet KTX2 streamed (`-load Streamed`, 640x480,
  lavapipe, at load 8 to 12, 16 runs of each, 5 of them cold): no difference above the noise, first
  frame 0.67 to 1.58 s on the ring against 0.63 to 1.19 s on threads, full detail 2.0 to 4.9 s
  (one run 8.1 s) against 2.2 to 7.0 s; the scene reads 31.6 MB in about 45 reads, and decode
  and lavapipe frames dominate.
- Stage 6 staging (done): the loader's reads land in a `StagingArena`
  (`std/prism` `src/assets/streaming/staging.swg`): page-aligned blocks in size classes (whole pages up to
  16 KiB, then four classes per doubling, so at most a quarter is wasted), kept on a free list per
  class once used, and trimmed largest first so that free blocks never exceed the budget left
  beside the bytes held; `LoaderStats.stagingCapacity` reports them. Sources receive the whole
  block (a `Read.destination` may now be larger than its bytes). A range with nothing to decode or
  inflate is ready as it lands and is delivered from its block, without a task on the pool; a
  Zstandard range inflates into a block. `Pack.Source` reads its chunk spans into an arena of its
  own, kept up to the most bytes it had in flight. `FileSourceOptions.direct` makes the Linux ring
  read a range that starts on a 4 KiB boundary into memory aligned the same way (pack chunks and
  loader blocks qualify) through a second descriptor switched to `O_DIRECT`, rounded up to whole
  blocks; an unaligned range, a read cut short off a block boundary, and a file system that
  refuses direct reads go through the page cache. The loader's overshoot for dependency chains
  (a request linked by a dependency starting beyond the budget when nothing is in flight) fired
  whatever held the budget, so an owner holding delivered data made the loader read one more range
  each time it went idle (full-resolution Sponza held 385 MB of staging against 256 MiB): it now
  starts only if it fits beside the data not held for a pending dependent. Tests: size classes,
  block reuse and trimming, reads landing in the same block, free blocks bounded by the budget,
  the overshoot held back by owner data, direct reads of aligned, end-of-file, unaligned and
  failing ranges on both backends, a pack read through a direct source.
- Measured (stage 6 staging, the loader with 64 reads in flight and a 64 MiB budget over four
  32 MiB files, random aligned ranges, requests released as delivered, one loader kept across
  7 timed batches; same VM at load 5 to 8, before and after alternately, ranges per read over
  both backends). Warm, no decode: 4 KiB 5.2 to 31 us of CPU per read before, 1.7 to 2.6 after;
  64 KiB 20 to 41 against 8.5 to 11; 256 KiB 89 to 153 against 28 to 36 (the source alone takes
  37), 36 to 62 ms against 9 to 18 ms for 512 reads; 1 MiB 367 to 485 against 116 to 151. Page
  faults per read fall from 9 to 24 (256 KiB) and 99 (1 MiB) to about one or none, and context
  switches per read from up to 3.9 to none. With a decode that touches each page: 256 KiB 68 to 89
  against 36 to 50, 1 MiB 418 to 454 against 139 to 212. Direct reads on the ring, cold
  (`POSIX_FADV_DONTNEED` before each batch): CPU per read 4.4 against 2.5 us (4 KiB), 19 against
  6.3 (64 KiB), 60 against 14 (256 KiB), 288 against 63 (1 MiB), wall 25 against 17 ms for 4096
  reads of 4 KiB but 48 against 69 (64 KiB), 37 against 51 (256 KiB) and 38 against 82 ms
  (1 MiB) on this virtio disk; warm they read the device every time (2.3 to 9 times the wall time).
  FlightHelmet KTX2 streamed, 6 runs of each warm and cold at load 6 to 8: no difference above
  the noise (first frame 0.65 to 1.13 s against 0.67 to 1.18 s, full detail 2.5 to 5.0 s against
  2.6 to 6.1 s); decode and lavapipe frames dominate. Sponza with its images as RGBA8 KTX2 at full
  resolution (69 images, 363 MB of files, which no longer count against the import limit, see
  Next) streams from inside the atrium through a 24-frame turn: unlimited, 380 MB resident and
  385 MB read with at most 268.4 MB of staging (256 MiB budget); under 64 MiB, at most 67.02 MB
  resident (budget 67.11 MB), 11 levels evicted, 126 MB read, full detail at frame 5; under
  24 MiB, at most 25.08 MB, 42 MB read, full detail at frame 4.
- Stage 6 remaining: batched OS reads on every platform, in `Prism.Streaming`, are
  std.assets.002.
- Stage 7 (done): generated levels of detail and mesh priorities from the frame.
  `Scene.MeshSimplifier` (`src/scene/geometry/simplifier.swg`) reduces an indexed mesh by quadric edge
  collapse, meshopt-style: area-weighted plane quadrics per position, candidates sorted by error,
  passes of independent collapses (no shared triangle) cheapest first, a collapse refused when it
  turns a triangle over or breaks the link condition, so a closed oriented surface stays closed
  and oriented. Borders and edges of more than two triangles are locked; a position held by two
  vertices (an attribute seam) moves only along its seam, both vertices at once, each onto the
  vertex of its own side, and a position held by more is locked. It reports the largest error
  it accepted, and stops at a target index count or an error bound. `MeshCook`
  (`src/renderer/cook/meshcook.swg`) cooks each deferred primitive into its own `Prism.Streaming` pack
  (`mesh-<key>.swagpack` in the cache directory, keyed by the primitive's recipe, ranges and the
  size and time of its files, section `MeshBuffers`): level 0 as imported, then up to seven
  coarser levels that halve the triangles under an error of at most half the box radius, each
  kept only below 85% of the previous one and above 16 triangles; a descriptor gives each level's
  bytes, index count and error, and the parts are stored coarsest first. `MeshStreaming` reads
  the descriptor, then the levels coarsest first, a finer level waiting until the next coarser
  one is resident; a pack that fails to read is deleted and cooked again, and a primitive that
  cannot be cooked streams whole as before. Each level is its own vertex, extra and index
  buffers. The streaming-demand job, now before the draw sort, measures every draw of a streamed
  primitive in the camera's kept list (screen scale of a unit of object space at its box's
  nearest point, coverage of its box) and the sort draws the coarsest resident level whose error
  times that scale stays within `setMeshLevelError` pixels (one by default), so the finest level
  the screen asks for when it is resident and the best resident one otherwise; shadows draw the
  same level. Coverage sets each primitive's priority, and each level's priority follows how
  much the screen wants it; unseen primitives fall behind and paused ones last. `MSFT_lod` is not
  mapped: no corpus scene uses it. Headless tests check the simplifier (a closed icosphere
  halved five times keeps Euler characteristic 2, orientation and its deviation within twice
  the reported error, deterministically; a flat grid with a seam collapses with no error, its
  border kept and its seam coarsened on both sides alike) and the cook and stream (levels
  coarsest first, cooked once and read warm, the far view holding fewer levels, priorities of
  seen against unseen primitives); a Vulkan test on lavapipe streams cold and warm, holds fewer
  levels from afar, and at a level error of zero draws the synchronous upload pixel for pixel,
  with no validation message.
- Measured (stage 7, prismbench `-load Streamed -defer-meshes true`, 640x360 on lavapipe, 4
  shared cores at a load of about 5, one run each, so within roughly 30%; textures cooked;
  `-far-factor` moves the camera that many times farther; GPU memory is the resident level
  buffers): Sponza (103 primitives, 395 levels): first frame 0.11 to 0.14 s warm (0.81 s before
  levels), meshes resident 0.79 to 0.92 s (0.86 s), full detail 1.43 to 1.70 s (1.55 s); mesh
  cook 1.1 s extra in the cold run. Triangles drawn per frame 222,097 at level error zero (every
  level 0), 70,753 to 76,671 at the default view, 42,249 at four times the distance and 39,927
  at sixteen; resident geometry 21.7 MB at level error zero (24.8 MB every level), 7.4 to 8.0 MB
  at the default view, 3.5 MB and 3.1 MB from afar; read 8.5 MB warm (10.2 MB before levels).
  Before seams could move, Sponza's coarsest levels stayed at 93,311 triangles from afar.
  ABeautifulGame GLB (15 primitives, 89 levels): first frame 2.26 to 2.44 s warm (2.35 s
  before), meshes 2.74 to 2.93 s (2.61 s), full 3.13 to 3.31 s (3.31 s); cold 2.53 s first, 6.29
  s meshes, so about 3.4 s of cook. Triangles drawn 1,499,072 at level error zero, 145,166 at
  the default view, 114,466 at four times and 87,774 at sixteen; resident geometry 62.5 MB at
  level error zero and every level, 14.1 MB at the default view, 11.0 MB and 7.4 MB from afar;
  read 14.1 MB warm (24.0 MB before).
- Stage 8 (done): crossfades between levels, a mesh memory budget, and shadow casters with their
  own levels. Crossfade: a draw whose level changes draws both levels for
  `setMeshLevelFade(duration, unit)` (a quarter of a second by default, or a count of frames) in
  the same pass, through complementary masks of an 8x8 Bayer dither of the screen position:
  the push constant `ForwardConstants.levelFade` holds the incoming share (positive for the
  incoming draw, negated for the outgoing one, zero outside a fade), and `forward.frag`
  discards against the rank of its pixel. The dither depends on the screen pixel alone, so it is
  stable from frame to frame, and the two masks cover every pixel exactly once, so the depth
  prepass (where the clip runs too, under the same key) and the `EQUAL` shading pass agree and
  temporal anti-aliasing integrates the dither into a blend. One shader-key bit
  (`ShaderKey.LevelFadeBit`, only on primitives with levels, cleared for shadow pipelines) adds
  `LEVEL_FADE`, and the neutral fallback permutations keep it (`bakeFallbacks` bakes both): no
  other permutation, no descriptor and no state change; the incoming draw is
  appended after the compaction of the camera's list and sorted with it, so the parallel
  recording and split passes need nothing new. `LevelFades` (`src/renderer/visibility/levelfade.swg`) keeps
  the level each draw shows, per instance and primitive, starts, reverses or continues a fade,
  forgets the draws a frame no longer draws, and switches at once when the level it showed was
  released. Hysteresis (`setMeshLevelHysteresis`, 0.25 by default): a finer level is taken at
  once, a coarser one only when its error covers at most three quarters of the allowed pixels,
  so a camera at a boundary does not alternate. Budget: `setMeshMemoryBudget` (512 MiB by
  default), separate from the image budget of stage 2: the two have different measures of need
  (screen error against texel density), one budget would let a texture-heavy view evict
  geometry the silhouette needs, and an engine keeps them apart the same way (a texture pool
  and a geometry streaming pool). The plan follows stage 2: the bytes of the primitives drawn
  whole and of every coarsest level are fixed (never evicted, so the floor of the budget is
  their sum); the finer levels of every primitive are taken in order of need (the error of the
  next coarser level against what the screen and the shadows allow, on a log scale, resident
  levels with a bonus of one), each primitive's levels contiguous, until the budget is spent.
  A seen primitive releases the levels finer than both what it drew and what it wants
  (`released`); over budget, the least needed finest level goes first (`evicted`), unseen
  primitives keeping theirs until the bytes are needed; a level dropped is read again from its
  pack when the plan takes it back (the pack is reopened at its descriptor). Cooked deliveries
  write the coarsest level and the finer ones only while the plan wants them.
  `meshStreamingStats` reports `shadowTriangles`, `fading`, `evicted`, `released` and
  `memoryBudget`.
- Decision (geometry of shadows): each shadow view chooses a caster's level from its own
  projection, the size of its texels at the point of the caster's box nearest the light, with
  the camera's rule (`setMeshShadowLevelError`, one texel by default) and no camera input, so a
  caster's level changes only when its cascade or the light changes; the choice is the coarsest
  resident level within the error, without hysteresis state (an orthographic cascade's texel
  size does not move with the camera, so there is nothing to oscillate). Shadows switch levels
  without a crossfade: a dithered caster in a depth map gives a dithered shadow that filtering
  turns into a partial shadow for the length of the fade, and doubles the shadow draws, for a
  change that happens only when a cascade or the light moves. The mismatch between a coarse
  caster and the finer receiver is handled by moving the caster away from the light by its
  level's error times the instance's largest scale (`ForwardConstants.casterOffset`, applied in
  `forward.vert` for the shadow pass along the view's depth axis), not by a global bias: a level
  of error `e` lies within `e` of the surface, so the offset removes the self-shadowing and costs
  no light leak on full-detail casters, whose error is zero. The levels shadows ask for stream
  with the camera's (the need is the larger of the two).
- Decision (geometry of global illumination): the traced scene uses a fixed proxy level per
  streamed primitive, the coarsest whose error stays below a fraction of the spacing of the finest
  probe cascade (`GlobalIlluminationSettings.proxyError`, half by default, as
  `ProbeOcclusionReach`), always resident and counted as a fixed cost of the mesh budget. Probes
  integrate over their spacing, so finer geometry changes nothing they can resolve, and a fixed
  level keeps the traced scene and the probes' history stable (no flicker from camera-driven
  levels). Traced reflections keep the same proxy: a second, camera-driven traced level would
  rebuild the hierarchy whenever the camera moves; mirror-like surfaces keep the screen-space
  reflection, which sees the drawn level, and a finer reflection level is a later option for the
  hardware path, whose instance rebuilds are cheap.
- Done (stage 9, the GI proxy): `startMeshStreaming` gives each streamed primitive, when the
  traced scene is built at upload (probes, traced reflections, emissive lights or the path
  tracer), a bound of `proxyError` times the finest spacing divided by the largest scale its mesh
  is placed at;
  `proxyLevelOf` takes the coarsest cooked level under it when the pack's index arrives. The
  proxy and every coarser level are fixed costs of the plan (`proxyBytes`), never evicted, and
  load at the coarse priority less one, right after the coarsest levels. A proxy written to the
  GPU is staged in `RayScene` with its CPU copy; `RayScene.update` adds the staged proxies in
  one batch (65,536 triangles, eight frames, or at once when no other proxy is on its way),
  appending their hierarchies and writing only the appended tails (`ElementArray.writeGrowing`),
  removes primitives whose levels were released, and compacts the arrays once departed
  triangles equal live ones. Each update bumps `revision`, which the probes take as a lighting
  edit. On a device with ray queries the bottom levels of
  the entered proxies are built with the next scene structures (`RayTracingScene.enter`), the
  others never rebuilt. Each instance carries its proxy's error times its largest scale: probes
  lengthen their visibility distances by it (`probeRayOffset`, a second texel per ray), and a
  traced reflection skips hits on faces nearly parallel to its surface within that distance
  along its normal (`traceGuard` in `raytrace.glsl`, on both traversals). Nothing runs without a
  traced scene: no bound, no proxy, no staging. `meshStreamingStats` reports `proxies`,
  `stagedProxies`, `proxyBytes`, `tracedTriangles`, `tracedBytes`, `tracedUpdates` and
  `tracedUpdateTime`; prismbench `-gi-proxy-error` sets the fraction and its loading line adds
  them with `proxies_traced_us`.
- Measured (stage 9, prismbench `-load Streamed -defer-meshes true -gi true`, Sponza, 640x360 on
  lavapipe, warm cook cache, two runs each): with the default proxy the traced scene holds
  42,078 triangles in 4.36 MB (hierarchies, vertices and triangles) against 262,268 in 18.5 MB
  with a proxy error of 1e-6 (every finest level); the proxies' fixed cost above the coarsest
  levels is 0.36 MB against 21.7 MB, and the resident geometry 8.0 MB against 24.8 MB. Every
  primitive is traced 1.3 to 1.7 s after the start (one update of 26 to 27 ms of CPU) against
  3.0 to 3.7 s (three updates, 169 to 236 ms in all); full detail is reached at 1.9 to 2.5 s
  against 3.4 to 4.1 s. Over 30 orbit frames the probe trace pass takes a median of 16.0 ms
  against 16.7 ms (the ray budget, not the hierarchy, bounds it on lavapipe); the traced scene
  job a median of 0.06 ms in both, its p95 0.4 ms against 47 ms. Before the update that runs
  when the last proxy arrives, the eight-frame batch made the default proxies enter after full
  detail. Without global illumination the traced scene job takes 0.3 us and nothing is staged.
- Stage 9 tests: headless (`functional/renderer.tracedproxy.swg`) check the proxy level chosen
  from the bound, the fixed cost and priorities in the plan, the batching (two small proxies
  in one update after eight frames, a full batch at once, the last proxy at once, a replaced
  proxy, a withdrawn one, the compaction keeping live geometry), and end to end the proxies of
  cooked spheres placed at scale two, their instance errors, a traced scene unchanged while the
  camera orbits, and no proxy without global illumination. On lavapipe with no validation
  message (`integration/tracedproxy.swg`): a streamed Cornell room converges to the probe light
  of the imported room (floor 0.198 against 0.191, 193 traced triangles against 768, one
  update), and turning the camera moves the floor's light no more than the imported room's
  (range 0.017 in both); a rippled metal floor lit by probes and traced reflections through a
  proxy of error 0.56 darkens by 65 codes on average without the offset and by 8.7 with it,
  against its exact proxy.
- Stage 9 remaining: an emissive proxy emits its material's radiance evenly, the emissive map is
  not read on the CPU; proxies are captured only when the traced scene is built at upload, so a
  renderer that enables tracing later traces no streamed primitive until the
  next upload; the bound uses the largest scale of a mesh's placements and the spacing at upload
  (a scene whose probe volume changes keeps its proxies); the batch sizes are not tuned on a GPU;
  a finer reflection level for the hardware path, above.
- Measured (stage 8, prismbench `-load Streamed -defer-meshes true`, Sponza, 640x360 on lavapipe,
  4 shared cores at a load near 5, one run each, warm cook cache): orbit of 24 frames with the
  default budget held 8.09 MB at most (194 of 395 levels); under budgets of 6, 4 and 3 MiB it
  held 6.28, 4.18 and 3.15 MB at most (154, 112 and 103 levels; 66,852, 50,567 and 39,927
  triangles drawn against 75,294), the 3 MiB run at the floor of its coarsest levels
  (3,147,540 bytes, 1,812 over, as the plan keeps them). A level change of eight times the level
  error with the camera still: without a fade one frame changes a pixel by up to 87 codes and the
  mean of an 8x8 block by up to 18.1; with a fade of eight frames the pixels change by the same
  amount (each pixel switches once) but the block means by at most 6.9, 40 draws drawing twice at
  most; with the default quarter second (one to two frames at lavapipe speed) 14.5. Frames during
  a fade took a median of 242 ms against 187 ms still (lavapipe, within the noise of the shared
  cores), the cost being the doubled draws of the fading primitives. Released levels: 80 when
  the error was raised. Sun shadows (`-sun 0.3 1 0.2`): shadow casters 262,267 triangles at a
  shadow error of zero (24.8 MB resident, every level), 162,245 at one texel (16.1 MB, 329
  levels) and 66,757 at four (8.0 MB); shadow pass median 73.6, 62.7 and 11.4 ms; the frames at
  zero and one texel differ by more than 16 codes on 0.06 % of the pixels. Global illumination
  is not measured: the traced scene holds no streamed primitive. A proxy level would trace
  between 39,927 triangles (every coarsest level) and 75,294 (the default view's levels) against
  222,097 at full detail; at about 16 bytes of triangle, 26 of vertex and up to 64 of nodes per
  triangle that is 4 to 8 MB of hierarchy against about 23 MB.
- Stage 8 tests: headless (`functional/renderer.levelfade.swg`) check the hysteresis of the
  level choice, a fade's progress, reversal, eviction and forgetting, a duration of zero, and
  the plan: need order, eviction of the least needed finest level, release of unneeded fine
  levels, unseen primitives kept; `renderer.meshlevels.swg` holds fewer levels from afar and
  reads finer ones near. On lavapipe with no validation message (`integration/meshstreaming.swg`):
  the middle frame of a four-frame fade takes each pixel from one level or the other with both
  present, and the last equals the frame of the new level drawn alone; three spheres visited in
  turn under a budget of the coarsest levels plus a quarter keep the resident bytes within it on
  every frame, evict, and draw at the end the frame of an unlimited renderer; a sunlit wave
  field cast by its coarsest level darkens 5,466 of 16,384 pixels of the fine frame without the
  caster offset, and none with it.
- Stage 8 remaining: the loader cooks independent primitives in parallel. Profile a large
  single primitive before parallelizing candidate construction and scoring within a pass.
  The ordered collapses share topology and each level starts from its predecessor. The cook
  keeps every attribute of a vertex, so seams of normals on hard edges keep their vertices
  doubled at every level. Measure the frame costs of the fade on a GPU.
- Next, in stages that can proceed in parallel:
  2b. GPU mip feedback: the demand measured from boxes assumes the texture spans its primitive's
     coordinates evenly and that every uncovered draw shows its nearest point. A feedback buffer
     gives the level each texture was actually sampled at. Design: the forward and G-buffer
     shaders write, for a dithered subset of pixels (one in 8x8, rotating each frame), the
     texture-table index of each streamed slot they sample and the level `textureQueryLod` gives,
     as an `atomicMin` into a storage buffer indexed by streamed image (finest level wanted),
     cleared at the start of the frame and read back two frames later through the frame ring;
     the demand of an image is then the finer of the measured one and the sampled one, so the
     box measure keeps working for frames whose feedback is not back yet and on devices without
     storage writes from fragment shaders. Needs a streamed-image index in the material record
     (one per slot) and a readback ring; the plan and eviction above do not change. Also make
     the measure a part of the culling jobs once scenes reach thousands of streamed draws (it is
     one pass over the camera's kept draws now).
  3. Let GLB bytes given in memory defer geometry and images through a `MemorySource` with an
     explicit lifetime. `Scene.load` already reads GLB files by range when deferral is enabled.
  6. Batched OS I/O: the Windows I/O ring, fixed buffers, direct reads by default and platform
     sources (DirectStorage, Velocity, PS5), in std.assets.002.
  10. Extend mounted world packs with independently cooked geometry levels and texture tiles.
      The current packs stream deferred geometry and images from a self-contained GLB resource.
      Give the catalog independent resource identities so cook outputs can be shared across
      mounts. Supply a camera-route policy that queries a spatial index by the current and
      predicted position, using hysteresis at cell boundaries. Let a loaded cell place its
      instances in the render world through `RenderWorld.add` and `remove`, so a cell costs its
      own instances and reaches a view through its `Prism.WorldHandoff`, not a new extraction.
  11. Bound the work of individual uploads within the Vulkan memory ceiling. Stream bounded
      chunks through `UploadRing` on the transfer queue where available, including assets larger
      than one frame's upload budget. Measure p95 and p99 streaming CPU time, frame time, time
      to coarse visibility, peak memory and bytes read for cancelled requests along a sustained
      route with boundary crossings and teleports on a hardware GPU, with cold and warm caches.
  Import: image files that `deferImageFiles` leaves to the renderer no longer count against
  `ImportOptions.maxInputBytes`; the renderer's streaming budgets bound what they hold.
- Draco: deferred primitives decode on loader workers (stage 3); the synchronous import still
  decodes them one after another on the importing thread.
- Evidence: on Intel Arc, an eight-frame geometry fade in a warm streamed grid reduced the
  largest 8 × 8 mean channel change from 60.73 to 8.55 codes. The seven active frames cost
  about 0.45 ms at the median, compared with 0.25–0.27 ms during immediate replacement.
  [LOD measurement](../bench/render-benchmark/reports/intel-arc-pixel-cost.md#geometry-lod-fade)
- Evidence: on the same adapter with warm Crytek Sponza, a larger GI proxy batch cut the number
  of updates from four to two. The default had the shorter median proxy load time in the warm
  runs. [GPU measurements](../bench/render-benchmark/reports/intel-arc-ray-queries.md)
- Done when: every streaming-tier scene loads, the first frame of every showcase scene appears
  within a fixed time from its coarsest data whatever the scene size, and GPU memory stays within
  the configured budget while the camera moves through Sponza and traverses the cell route.
- Related: std.prism.006, std.prism.012, std.prism.018

### std.prism.025 — Animate skins, morph targets and nodes

- Evidence: the importer reads animations (LINEAR, STEP and CUBICSPLINE samplers on
  translation, rotation, scale and morph weights), skins, morph targets (position, normal and
  tangent deltas with default weights) and joint influences into `Scene.animations`,
  `Scene.skins`, `Primitive.targets` and `Primitive.influences`. `src/animation/` evaluates them:
  an `AnimationRig` is built once per scene, an `AnimationInstance` poses one copy of it from
  `AnimationPlayer`s (time, speed, loop, pause, weighted blending over the rest pose) and writes
  node transforms, joint palettes, morph weights and bounds into the `RenderWorld`; an `Animator`
  runs instances in batches of task-graph jobs without steady-state allocation. Deformation data
  lives in one array of the render world, one range per instance (three columns per joint, then
  the weights), uploaded once per frame. An animated instance writes joint poses (joint to node
  space, `RenderWorld.setJointPoses`); the renderer's palette pass (`shaders/jointpalette.comp`),
  a compute pass declared before any draw, multiplies each by its inverse bind matrix in place,
  one workgroup per instance, and a device without compute completes them on the CPU with the
  same arithmetic (`jointMatrixColumns`). On lavapipe the pass matches that reference within
  the rounding of its four-term sums (largest difference 9.5e-7 on three foxes). The forward pass
  selects a `Deformed` pipeline variant whose vertex shader (`forward.deformed.vert`) skins with
  every influence set (the first four joints as a vertex attribute, `JOINTS_1` to `JOINTS_3`
  from a storage array of the primitive; `skin-eight-influences.gltf` covers it) and adds morph
  deltas. The arrays are storage buffers of the buffer table behind `ElementArray`, indexed
  through the `Deform` block. Bounds are
  conservative: per-joint boxes of the skinned vertices under the posed joints, grown by the
  morph deltas at the current weights. `RenderWorld.extract` poses skinned scenes at rest, so a
  scene without players draws as the importer saw it. A node placed several times
  (`EXT_mesh_gpu_instancing`) deforms every placement with the pose of the node, each in its own
  range, in the render world and in an `AnimationInstance`. `Prism.View.setAnimation` poses the scene of
  a view, and Swag Scope plays it (app.scope.model.007). Fixtures `animated-morph-cube.glb`,
  `interpolation-test.glb`, `rigged-figure.glb` and `fox.glb` cover import, interpolation against
  hand-computed keyframes, GPU skinning and morphing equal to the same cube moved by its node,
  and posed frames that differ. AnimatedMorphCube, BrainStem, CesiumMan, Fox, RiggedFigure,
  RecursiveSkeletons, InterpolationTest and MorphStressTest import and render posed at a quarter,
  half and three quarters of their first clip. The `stress` test animates 1000 Fox instances in
  about 7.2 ms per frame on a loaded four-core sandbox, with no parallel gain measurable there.
- Evidence: on Intel Arc, packing 1,000 Fox palettes in one storage buffer cut the upload from
  16,384,000 to 1,152,000 bytes per frame and its median from 0.98–0.99 to 0.066–0.069 ms. The
  median frame period at 1280x720 fell from 5.64–5.74 to 4.57–4.64 ms.
  [Scale report](../bench/render-benchmark/reports/intel-arc-scale.md#packed-joint-palettes-and-morph-weights)
- Evidence: the joint palette compute pass, measured on the `stress` test (Release, four shared
  cores, load average 11 to 14) in three alternating runs before and after: 7.57, 5.28 and
  6.05 ms per frame in jobs (9.11, 7.14, 9.02 on one thread) against 5.71, 6.90 and 6.38 (7.53,
  8.92, 9.14): the inverse bind product it moves off the CPU, 24 000 matrix products a frame,
  is below the noise there. One instrumented single-thread run split 9.2 ms into sampling 3.0,
  blending and the node hierarchy 3.1, placing items 0.2, and joint poses with culling boxes
  2.8. Sampling stays on the CPU: the boxes culling reads and the items the nodes place need the
  posed hierarchy on the CPU in the same frame, so sampling on the GPU would add a readback, or
  GPU culling of deformed instances, to save at most a third of the work.
- Evidence: opaque depth, shading and shadow passes can batch deformed instances of one
  primitive. At 1,000 Fox on Arc, the repeat's median CPU submission fell from 0.37–0.40 to
  0.13–0.14 ms and the median frame period from 5.18–5.30 to 4.69–4.75 ms.
  [Scale report](../bench/render-benchmark/reports/intel-arc-scale.md#instanced-skinned-and-morphed-draws)
- Evidence: benchmark of 2026-12-11 (std.prism.018), each scene posed with the clips the Sample
  Viewer selects at time zero: the animation tier scores a mean FLIP of 0.0131 with IoU 0.994
  (0.692 at rest pose in the first run); Fox 0.0033, MorphStressTest 0.0046, InterpolationTest
  0.0090, AnimatedMorphCube 0.0104. RiggedFigure 0.0237, BrainStem 0.0188 and CesiumMan 0.0188 differ by
  a defect of the reference, not of Prism: the Sample Viewer turns skinned normals by the mesh
  node's world transform a second time (std.prism.018).
- Evidence: a posed node moves everything it places through one path. The render world names
  what a node places with an internal `NodeItem` (kind, slot, generation: a mesh instance or a
  light today) and moves it with `RenderWorld.placeItem`, the only switch on the kind;
  extraction and refresh move existing instances and lights through it too. The rig lists its
  items (each mesh placement with its `EXT_mesh_gpu_instancing` offset, then the light of every
  shown node, hidden subtrees excluded as extraction does), an `AnimationInstance` holds one
  `NodeItem` per rig item (`bind` takes the extracted ones, `attach` adds its own instances and
  lights), and `write` places every item, then deforms the skinned and morphed instances. It
  allocates nothing per frame, and the `Animator` batches still write disjoint slots. Tests:
  the functional `animation.swg` firefly scene (a light under a node a clip translates and turns,
  checked at 0, 1 and 2 s in position and direction, bound and attached, through an `Animator`);
  the Vulkan `integration/lights.swg` case where the lit spot on the ground follows the posed
  light from frame to frame (it fails before the change). DiffuseTransmissionPlant with
  `-animation FirstFrame` went from FLIP 0.0139, covered 0.162, PSNR 34.1 dB to 0.0069, 0.078,
  40.5 dB: the fireflies light the leaf as the reference does. The other animation and lighting
  scenes and DamagedHelmet kept their image scores exactly.
- Next: give the render world cameras and reflection probes placed by nodes, as new `NodeItem`
  kinds, so animated cameras and probes follow their nodes (the view takes its camera from the
  caller today); measure the Animator on an idle machine and against the frame budget, then
  cut the CPU work the measurement shows (the hierarchy and the joint poses use full 4x4
  products of affine matrices); read `KHR_animation_pointer` (until then it stays listed in
  `Scene.ignoredExtensions` and its channels, animated visibility among them, are dropped);
  compare frames with the glTF Sample Viewer at fixed times in the benchmark.
- Done when: every animation-tier scene plays as in the glTF Sample Viewer, and a thousand
  skinned characters animate within frame budget.

### std.prism.026 — Report the cost of every pass and job

- Evidence: `Prism.FrameProfiler` (`src/debug/profile/`, guide `help/02-frame-profiling.md`) measures
  every frame of a `Prism.Renderer`. CPU jobs are scoped marks (`beginJob`, `beginWait`, `endJob`)
  that cost one atomic increment, no lock and no allocation, from any worker, with thread, start
  and end, into a fixed table of 512 per frame. The renderer marks `cull` (and its `cull batch`
  jobs), `sort`, `deformation upload`, `lights` (`light grid`, `shadow culling`), the wait
  `frame wait` and `declare passes`; the render graph marks `compile graph`, `record` with one
  child per pass on the task-graph workers, and `submit`; `Prism.View` marks `extract`, `upload`,
  `animation` and the wait `readback`. GPU passes are timed by two timestamps the graph writes
  around each live pass, the first before the barriers that precede it, the second after those
  that follow it, so the passes of a queue partition its time. Queries live in one pool per
  frame-ring slot and are read when the slot's submissions are complete, which `FrameRing.begin`
  guarantees: the profiler never waits, and a frame is published one or two frames later.
  `VulkanDevice` masks timestamps to `timestampValidBits`, and refuses a timestamp on a queue
  without them and a reset on the copy queue; devices without timestamps report CPU jobs only.
  `Prism.FrameStats` gives per pass GPU ms, per job CPU ms, the frame period, the CPU span, the
  sums of working and waiting frame jobs, the GPU span, the sum of the passes and the critical
  path (working frame jobs through their longest child, then the GPU time), each with min,
  median, p95, max and mean over 120 frames (`Prism.TimingStats`). `Renderer.frameStats`,
  `View.frameStats` (a copy under the view's lock, for a UI) and `View.setProfiling` expose them;
  `Prism.FrameTrace` writes frames as a Chrome trace for `chrome://tracing` and Perfetto.
  `prismbench` prints them as a `profile` line, which `run.py` stores per scene in `results.json`
  and summarizes in the report.
- Evidence: on the sandbox (lavapipe, 4 shared cores), 640x360: DamagedHelmet passes 7.4 ms depth
  prepass, 31.7 ms forward, 1.8 ms output; CPU work 0.2 ms per frame (submit 0.12, record 0.05,
  cull and sort under 0.01), the rest of the frame is the readback wait. Sponza: depth prepass
  45 ms, forward 96 ms, submit 1.3 ms. In a 10-frame benchmark run, the passes of the last frame
  add up to 28.17 ms of a 28.30 ms GPU span (Avocado), and its frame period of 30.25 ms is 0.21 ms
  of work, 29.71 ms of wait and 0.33 ms between marks. Profiling on against off, median frame of
  40 frames, three alternated runs: DamagedHelmet 46.1, 31.2 and 31.3 ms against 55.6, 32.3 and
  31.3 ms, Sponza 167, 136 and 144 ms against 145, 139 and 145 ms; the cost is below the noise of
  the machine.
- Decision: jobs are scoped marks, not `Core.Threading.TaskGraph` hooks. Task-graph nodes have no
  names, and several jobs worth measuring (view extraction, readback) are not task-graph jobs; a
  mark is cheaper than a hook on every node and leaves `std/core` unchanged. The frame is one
  task graph, and each job body marks itself.
- Evidence: Vulkan calibrated timestamps place GPU passes on the CPU timeline when the device
  exposes compatible GPU and host clocks. The profiler publishes the maximum deviation and falls
  back to anchoring the passes at submission when calibration is unavailable. The integration
  test exercises the calibrated path on Intel Arc with the Vulkan validation layer.
- Evidence: on Windows with both Iris Xe and RTX 4050 Laptop adapters, the Vulkan loader can
  expose the KHR calibrated-timestamp entry point even when the selected Intel adapter only
  advertises the EXT form. Resolving each command by the selected adapter's extension restores
  device startup on Iris Xe. Vulkan Release rendering was checked on both adapters and the two
  profiler integration cases passed.
- Evidence: opt-in Vulkan pipeline statistics count assembled primitives, clipping and shader
  invocations per pass. The view and benchmark expose the counters. The Intel Arc integration
  checks split graphics passes, compute-only queues and validation-clean transfer-only copies.
- Next: a panel in Swag Scope's model viewer (lead, app.scope.model) drawing `View.frameStats`:
  one bar per pass and frame job with its median and p95, frame, CPU, GPU and critical-path
  medians, and a switch over `View.setProfiling`. Run the per-pass benchmark on GPU machines.
  Calibrate the D3D12 backend when it lands. Time copy-queue passes (the copy queue cannot reset
  queries: reset them from the host instead).
- Done when: a benchmark report on a GPU machine gives, per scene, the time of each pass and job,
  and Swag Scope shows them live.
- Related: std.prism.018

### std.prism.027 — Keep debug drawing apart from the renderer

- Evidence: tools need drawings a shipped game never shows: the reference grid of Swag Scope,
  and later bounds, normals, light volumes, wireframes, collision meshes, cascade and cluster
  views, and the pass timings of std.prism.026. Drawn inside the renderer, each of them would add
  a branch to the frame code and stay in every game. Tools also draw them in very large numbers
  (every bound of a scene, every contact of a physics frame), so the cost of one line or one
  marker must stay at a few tens of nanoseconds on the CPU and nothing per draw call.
- Decision: debug drawing lives in `src/debug/draw/` under the `Prism.DebugDraw` namespace, and
  nothing else in the module refers to it. The renderer knows only overlays
  (`Prism.IRenderOverlay`): after the opaque scene, each overlay declares its own passes and
  buffers in the frame's render graph through `Prism.OverlayGraph` (draw passes resume the scene
  color and depth; compute passes and buffer usages are declared like the renderer's own), so
  the graph orders them, places their barriers and records them in parallel. A game that never
  builds an overlay declares no pass and pays nothing; deleting `src/debug/draw/` and its tests
  leaves the module compiling. The view HUD uses `DebugDraw` panels. Prism builds the content of
  its own `Gui` tools in `src/view/options.swg` (std.prism.050); the application hosting the view
  places them. The namespace is not `Debug`, which would hide `Core.Debug` in
  generic code instantiated inside the module.
- Outcome: screen draws are declared alongside scene overlays, then run after tone mapping and
  screen-space debug views. The first screen draw keeps the display color and clears its depth.
  Debug records positioned in screen pixels use that phase, including text from retained batches.
  Their draw constants use the display dimensions. A Vulkan pixel test checks the bottom and
  right HUD margins at full resolution and with a smaller internal render target.
  World-space debug draws still use the depth of the opaque scene.
- Outcome: the HUD uses a shared placement and style for its panels, with active modes grouped in
  the top left. The bottom-right log has stable category and message columns and shows actual
  cooking activity, failures, and first-frame timing. Cache hits stay silent. The log favors the
  newest entries, counts the hidden entries, and animates the remaining rows as older entries fade.
- Decision: the debug path targets the explicit device contract and Vulkan only. Its shaders are
  Vulkan GLSL 4.50 (push constants, the bindless buffer table at set 0 binding 2,
  `gl_VertexIndex`); a device without native bindless tables, storage buffers and indirect draws
  draws no debug geometry. OpenGL is not served: Swag Scope shows no grid on it until the Vulkan
  backend (std.prism.030) runs.
- Decision: records, not meshes. A line or a point is one 32-byte record (two `uvec4`: ends or
  center, RGBA8 color, width or size in pixels). Records live in blocks of 256 of one kind and
  style (depth mode, fade distance), reserved from a per-frame pool by one atomic add, so any
  number of `DebugDraw.Writer`s fill one frame from parallel jobs without a lock. A frame has one
  record budget; past it, blocks are refused and records counted as dropped. The overlay keeps
  three frames (written, published, read) and swaps them under a lock, so the producer and the
  device thread never wait for each other; a published frame stays drawn until replaced.
  `DebugDraw.IEmitter`s (the grid) write the camera-dependent part on the device thread after the
  published records. Each frame is copied into an upload buffer of its frame slot
  (`OverlayContext.frameSlot`, from the renderer's `FrameRing`), grouped by kind and depth mode;
  vertices pull their record from storage (six vertices a record, expanded on screen with an
  antialiased edge, segments clipped at the near plane), and each group is one `drawIndirect`
  over its blocks. Depth modes: tested, in front, and x-ray (hidden parts drawn dimmed with a
  `Greater` test, then the rest tested). A style can also place records in pixels on the view,
  in front of the scene, for what a tool shows over the image.
- Decision: text follows the same path. It is laid out on the CPU into one record per glyph (pen
  position in pixels from an anchor in the scene or on the view, size in pixels), with one
  rectangle record behind it when its background is visible, so text shares the budget, the
  writers and the indirect draws. The font is Roboto Mono reduced to printable ASCII (12 KB,
  `src/debug/draw/fonts/`), rendered once by `std/truetype` into an atlas of multi-channel signed
  distance fields (an em of 32 texels, a reach of 4), which the glyph shader reads by the median
  of its channels, so the edges stay sharp at every size. The atlas is a static texture the
  overlay creates once and samples through the bindless texture and sampler tables; a glyph table
  in storage gives each glyph its atlas box and its bearings.
- Progress: step 1 is in place. `DebugDraw.Frame`, `Writer` (lines, polylines, points with four
  shapes, boxes, axes, circles, spheres, arrows, crosses, frusta), `Budget`, `Stats` and
  `Overlay`, with recording-device tests for packing, blocks, budgets, rewinds, eight parallel
  writers, the declared pass and its indirect arguments. A stress test writes 4 million lines
  with 8 writers in 119 ms on 4 cores (first frame, blocks allocated), keeps the 3 million the
  budget allows, and draws them in one indirect draw. `DebugDraw.Grid` is a separate overlay
  that filters lines on the infinite plane and crossfades grid levels. Three ground strips keep
  the grid visible across the scene depth limits and let the GPU test depth before shading.
- Progress: text. `Writer.text` and `screenText` with `TextStyle` (size, color, background color,
  padding, horizontal and vertical alignment on the anchor, pixel offset, several lines),
  `Writer.rect` and `screenRect`, and `DebugDraw.measureText`. Tests cover the font atlas, the
  measures, the records and the draws through the renderer. A CPU copy of the glyph shader
  renders the font cleanly from 9 to 64 pixels.
- Decision: shapes are instances of a shape stored once on the device, not lines written by the
  CPU. A shape instance is two records (a 3x4 transform, RGBA8 color, edge width) in a block of
  one shape, so it shares the budget, the writers and the stats. The overlay keeps one storage
  buffer of shape geometry: each shape's edges (two `vec4` each) and its faces (three `vec4` a
  triangle). The built-in shapes (box, sphere, half sphere, cylinder, tube, cone, disc, plane) are
  always in it, and `Overlay.registerShape` adds a mesh, such as a collision mesh, with its
  corners merged by position and only its outline and creases kept as edges. A block of shapes
  is one indirect draw entry {shape vertices, shapes in the block, first shape vertex, first
  shape}, so one `drawIndirect` still draws a whole group; wire shapes reuse the line expansion of
  the line records, and solid shapes take a flat light from their face normal toward the camera,
  both sides alike. Faces draw first, under the lines. Each part of the buffer keeps room past
  what it holds: shapes registered later are written after the others in place, and a released
  shape's range is emptied; only shapes that do not fit go to a new buffer of the live shapes,
  with half as much room again, and the one it replaces is destroyed once no frame in flight
  reads it. Draws use `firstInstance`, which Vulkan exposes as the `drawIndirectFirstInstance`
  feature.
- Progress: step 2, shapes. `DebugDraw.Shape`, `ShapeMode` (wire, solid, both), `Writer.shape`,
  `box`, `sphere`, `cylinder`, `cone`, `capsule` (a tube and two half spheres) and `disc`, and
  `Overlay.registerShape` and `releaseShape`; `Stats` counts wire and solid shapes. Tests cover
  the built-in geometry, mesh edges, instance records, eight parallel writers, the draws and
  their arguments through the renderer, and the replacement of the shape buffer. A stress test
  writes a million shapes with 8 writers in 10 ms on 4 cores. Every debug shader now compiles to
  SPIR-V for Vulkan 1.2 with `glslangValidator`, and each vertex and fragment pair links.
- Decision: static debug geometry is a retained batch. The caller writes a `DebugDraw.Frame` of
  its own with any number of writers, and `Overlay.addBatch` copies its blocks, laid out as an
  upload is. The device thread uploads a batch once to a storage buffer of its own (records then
  block styles) and frees the copy in memory; each frame it writes only the indirect arguments of
  the batches drawn, into the upload slot after the frame's, since the shape ranges they depend
  on may change. A draw source (records and styles descriptors, groups, first argument) is the
  frame or a batch; the draws go kind by kind and depth mode by depth mode, the frame then each
  batch, so a batch adds one indirect draw a group it fills and no pipeline order. A removed
  batch's buffer is destroyed once no frame in flight reads it; releasing the overlay forgets
  its batches. `Overlay.placeBatch` gives a batch a transform: its rows follow the block styles
  in its buffer, a move writes those 48 bytes, and the draws and the culling pass place the
  batch's scene positions and bounds through them.
- Progress: step 3, retained batches. `DebugDraw.Batch`, `Overlay.addBatch`, `removeBatch` and
  `showBatch`; `Stats` counts the batches drawn with their records. Tests cover the layout of a
  batch, its single upload, its draws and arguments after the frame's, hiding, removal and its
  deferred destruction, and batches drawn with no frame. A stress test fills a batch of 4
  million lines with 8 writers: the frame that uploads it takes 81 ms on the recording device,
  the next ones 0.4 ms and 250 KB of indirect arguments.
- Evidence: the retained batch integration in `tests/cases/integration/debug.swg` can exhaust
  a 16-entry Vulkan buffer table with one visible batch. Compare the descriptor lifetimes of the
  batch's persistent storage with the allocations made for its frame slots.
- Decision: blocks are culled on the GPU. Each block keeps, as it is written, the box around the
  anchors of its records (or the origins of its shapes), how far its records reach on screen in
  pixels, and the largest scale of its shapes; the shape buffer carries each shape's radius. A
  compute pass, one dispatch for the frame and one per batch, one invocation per block, writes
  every indirect argument into a device buffer of the frame slot, with no instance for a block
  whose grown box lies wholly past one side of the view (each side a half-space of the clip
  coordinates, moved out by the pixel reach) or behind the clip depth. Blocks placed on the view
  are never culled. The draws read that buffer, so the CPU writes no argument for the batches: a
  frame that only draws batches uploads nothing. A device without compute pipelines keeps the
  CPU-written arguments and draws every block; `Overlay.setCulling(false)` does the same.
- Progress: step 4, culling. `cull.comp` compiles to SPIR-V for Vulkan 1.2; tests cover the block
  bounds, the shape radii, the culling pass, its dispatches and the draws reading its output,
  the bounds in the upload, and the fallback without compute. On Vulkan (lavapipe, under the
  validation layer), an integration test checks that a sphere centered out of view and a point
  anchored past an edge still draw, and that the image is the same with culling and without.
- Progress: step 5, Swag Scope (app.scope.model.004). The model viewer writes the bounds of
  each placed mesh and of the scene, the vertex normals (at most 65536, one vertex out of every
  so many) and the wireframe (one registered shape a primitive of a placed mesh) into three
  retained batches when a scene shows, removes them and releases the shapes when another shows,
  and shows or hides each batch from its options; an emitter writes `Overlay.stats` in debug
  text at the bottom left of the view. Tests cover the records, the budget of the normals, the
  batches replaced and released, and the statistics text; the pictures are not checked on a
  GPU yet.
- Evidence: on Intel Arc, culling wholly off-screen blocks removed 16,400 bytes of indirect
  arguments per frame and reduced the debug draw median from 0.38–0.40 to 0.02 ms, plus 0.016 ms
  for the cull pass. In the same report a fractional glyph layout offset varied the integrated
  luminance of the 5 px text by 35%, with the anchor fixed. A snapped-anchor control kept luminance
  stable. [Measurements and workloads](../bench/render-benchmark/reports/intel-arc-pixel-cost.md#debug-draw-culling-and-glyph-sampling)
- Evidence: on lavapipe, 5, 7 and 9 px text anchored in the scene keeps exactly the same coverage
  while the camera moves by quarter pixels over three pixels: the snapped anchor moves the glyphs
  by whole pixels, so the atlas needs no mipmaps for camera motion (`integration/debug.swg`).
- Next: add a Vulkan pixel test for line coverage, depth, front and x-ray modes, and text. Cull
  per shape instance when blocks of shapes spread wide: the cull pass would write a list of the
  visible instances of each block and the shape vertex shaders read their instance through it,
  but `DrawPush` already fills the 128 bytes of push constants, so measure the GPU time of
  off-screen instances first. Icons (screen-space images from an atlas) are not done yet. The
  per-record write cost and the single-threaded upload copy are the first things to measure again
  at scale.
- Done when: Swag Scope shows the grid and its debug views through Vulkan, a test renders debug
  lines over a model and checks coverage and depth, and the renderer has no debug-specific code.
- Related: std.prism.026, std.prism.030, app.scope.model.008

### std.prism.028 — Render opaque and transparent surfaces through separate paths

- The forward transparency benchmark includes Vitrine, an assembly of five public models behind
  independently placed glass panes and translucent films. At 640x400, 46,411 pixels from the front
  orbit see transparent fragments from at least two of the nine object groups. A pixel sees up to
  five groups and nine fragments. Babylon.js shows both films through the front pane. The
  original Prism capture missed them in this layout. The [checked-in fixture and reference
  views](../bench/render-benchmark/README.md#forward-transparency) cover three orbit angles
  with the same daylight panorama and display enclosure in Prism, Babylon.js and Cycles.
- Measured at one sample per pixel, the original Bistro has up to 223 alpha fragments in the
  oblique street view and 234 in the front view at 640x360. The Stained Glass Lamp has up to six
  refractive fragments at 640x400. A bounded compositor needs an overflow strategy for the dense
  cases. In a separate two-plane alpha test, reversing the roots changes 14,020 pixels at
  256x256 in the center-sorted path. The physical front surface switches at the crossing.
- One primary query keeps up to two lit blend receivers in front of opaque geometry. A
  single receiver gets both short visibility rays. When
  a third receiver is visible, the primary query retains coverage sampling for the stack.
  The spatial filter follows a placement across slot changes. In the 128-film control,
  keeping only the nearest films lifted the mean of the central patch from 94 to 122 sRGB
  codes. Coverage sampling retains 94, compared with 89 in Cycles. The Prism pictures
  match across reversed submission in both the dense control and the two-film orbit.
- At 800x500, three paired runs on software Vulkan put the sum of the median pass times at
  2.04 to 2.25 ms for the crossed films and 19.96 to 20.77 ms for the 128-film control.
  The grid still caps dispatch at 320 by 180 with at most three
  queries per active cell. Its extra sample and filtered result use at most 1.10 MiB.
  In the 18-frame two-film orbit with TAA, the mean frame-to-frame luminance step near the
  blocker drops from 6.73 to 3.30 display codes.
- Two receivers share the short rays according to their alpha compositing weights. Two
  comparable contributors get a ray each. A weaker one keeps a fraction of the second ray
  across a spatial group, with unsampled cells reconstructed by placement and depth. In the
  18-frame orbit with a 4% foreground film, the mean frame-to-frame luminance step at the rear
  contact drops from 5.81 to 3.73 display codes with TAA. Reversing submission gives the same
  frames. All frames of the separate orbit with a 50% foreground film match the previous
  allocation. The contact remains softer than in Cycles with the same HDR and camera.
- The contact patch on the 4% foreground control retains 0.89 of its open-side luminance in
  Prism under a uniform sky and 0.88 under the HDR. Cycles gives 0.76 and 0.65 respectively
  with the same camera. These are ratios of decoded display luminance. Using the first moment
  of the blocked rays to steer the probe's diffuse lookup brings the HDR ratio to 0.66 with
  two rays, but raises the mean 18-frame luminance step at the contact from 3.73 to 8.04
  display codes with TAA. Fixed spatial sample directions recover the motion stability and
  give a ratio of 0.84, with more visible spatial noise in the contact.
- Accumulating the directional moment before forward shading gives a contact ratio of 0.78
  with uniform light and 0.71 under the HDR. After 48 settling frames, the mean frame-to-frame
  luminance step at the rear contact in the HDR orbit drops from 4.15 to 2.48 display codes.
  The two coverage slots share history by placement, transform, side and reprojected depth.
  Clamping accumulated visibility to the current footprint brings the vacated contact up
  from 0.70 to 0.93 of its open-side luminance on the first frame after moving the blocker.
  The ray budget remains two short samples per active cell. Its history textures use at most
  2.64 MiB per view at the capped grid size.
- At 800x500 with TAA, three paired runs on software Vulkan put the summed median visibility
  pass times at 2.38 to 2.68 ms on the crossed films. The 128-film control gives 21.19 to
  20.69 ms and retains its previous mean within one sRGB code.
- Fully metallic alpha-blended surfaces use their short visibility rays for the visible GGX
  lobe. The grid keeps diffuse and reflected visibility separate across both depth slots and
  through history. On the dark-blocker control under HDR, the polished film's reflected
  luminance relative to the same patch with the blocker removed goes from 0.96 to 0.12.
  Cycles gives 0.15 and Babylon.js OIT gives 1.00. The rough film goes from 0.96 to 0.36
  compared with 0.34 in Cycles. Both films give identical 18-frame orbits after their scene
  roots are reversed. The visibility attenuates the environment portion of the reflected
  light and retains the local radiance from probes or traced reflections.
- At 800x500 under HDR, three paired Vulkan software runs give 3.08 to 3.09 ms for the
  two visibility passes on the polished film, with the same two short rays per grid cell.
  The crossed-film visibility passes take 2.68 to 2.78 ms, and the opaque forward pass
  takes 10.70 ms in both versions.
- The short GGX rays on two metallic films now return emission from their first covered hit
  in an emissive scene. In the HDR control, subtracting the dark-panel view gives reflected
  luminance gains of 0.33 and 0.43 after the change, up from 0.03 and 0.02. Cycles gives 0.39
  and 0.46 with the same camera. The two films keep identical images over an 18-frame orbit
  after reversing their submission. Moving the emitter out of the reflection clears the
  bright image on the first frame. The filter keeps emission and its coverage in the
  existing reflection samples and limits history to emission present in the current footprint.
- At 800x500 under HDR, the two visibility passes on the emitter control take 2.52 to 2.78 ms
  over three paired runs on software Vulkan. A 128-film metallic stack with an emissive
  background takes 14.63 to 14.37 ms in two paired runs at 640x400. The near-field pass uses
  the two short rays it already casts and the same history textures.
- Ordered metallic films trace emitters beyond the near field when the reflected lobe is
  narrow enough, with a reach capped at four times the probe contact radius. Dense stacks
  keep the short reach. With the emitter 1.15 m from the rear film, the reflected luminance
  gain under HDR is 0.33, up from 0.04. Cycles gives 0.36. An opaque card between the film and
  emitter brings the gain down to 0.04 in Prism and zero in Cycles. The orbit matches across
  reversed submission. On software Vulkan, the two visibility passes rise from 2.63 to
  2.98 ms at 800x500 on the emitter control and from 14.10 to 15.08 ms at 640x400 on the
  128-film metallic stack, whose pixels are identical.
- Newly sampled emission enters the history in proportion to its spatial coverage. In the
  18-frame HDR orbit, aligning the crops to the projected mirror image gives a mean frame
  step outside the bright stripe of 2.5 display codes, down from 8.5. The stripe retains a
  decoded luminance gain of 0.33, compared with 0.36 in Cycles. Moving the emitter reduces the
  old patch's gain to 0.033 on the first frame. The orbit matches across reversed submission.
  Finer reflected edges still fluctuate. Check reflection hit-distance reprojection within
  the two-ray budget before raising the sample count.
- The two alpha films in Vitrine cover 31,963 pixels at 640x400. Of those, 5,528 see both
  films and none see a third alpha fragment. In Bistro, more than two alpha fragments reach
  13,100 of 20,901 covered pixels from the front and 7,864 of 16,546 from the oblique view.
  Allocating more exact layers to every pixel is a poor match for both scenes.

- Evidence: blending needs the surfaces behind a fragment to be drawn first, so transparent
  surfaces cannot share the opaque path. The glTF material extensions (clearcoat, sheen,
  iridescence, anisotropy, transmission, volume) carry too many parameters for a G-buffer, and
  a G-buffer rules out MSAA at a sane cost. The micro-polygon goal makes per-triangle overdraw
  and material cost the limit at scale.
- Decision for opaque and alpha-masked surfaces: no classic G-buffer deferred path. The target
  is a visibility buffer, as Nanite and the meshlet renderers use. Geometry rasterizes instance
  and triangle identifiers, then a compute resolve shades each pixel once per material. Shading
  cost then no longer depends on triangle count or overdraw, which is the step toward meshlets
  and virtualized geometry. Until compute exists (OpenGL 3.3 today), the opaque path is
  clustered forward behind a depth prepass. Both share the same pass-independent material
  functions and the same cluster light lists (std.prism.022), so moving to the visibility buffer
  changes the pass, not the shading. Alpha mask stays in this path, with alpha-to-coverage under
  MSAA.
- Decision for transparent surfaces: a separate forward pass after the opaque passes, shaded
  with the same material functions and cluster lights. Draws are sorted back to front, which is
  what the glTF reference does. Sorting and compositing are separate steps, so order-independent
  modes can replace the sort while keeping the shading. Keep the nearest layers exact and
  accumulate deeper alpha fragments with weighted color and multiplicative transmittance.
- A Vulkan prototype uses two 64-bit atomic minima per pixel. Each minimum stores a packed
  depth and HDR sample. An insertion passes the displaced sample to the second slot and then
  to the weighted accumulation. Reversed submissions give identical slots at yaw angles of
  0 and ±15 degrees in the two-plane test. Its sampled linear red and blue agree with Cycles
  within 0.001, and Babylon.js depth peeling puts the same surface in front at each pixel.
  On llvmpipe with Bistro's measured fragment counts reproduced at 640x360, the HDR capture
  and weighted accumulation took 36.6–38.9 ms front and 18.1–19.9 ms oblique, versus 27.7 and
  9.9 ms for the sorted draw. Those timings cover synthetic geometry with constant material
  inputs and exclude the final resolve.
- Decision for transmission and volume: they do not blend. A graph pass copies the opaque scene
  color into a mip chain, and transmissive surfaces sample it with roughness-based level of
  detail in the transparent pass, as the glTF Sample Viewer does. The copy keeps the view's
  resolution and HDR range, where the Sample Viewer's is a 1024-texel square of clipped 8-bit
  values; its levels are exact box means of the level above, built by compute, so that views of
  any size keep their mean; and a lobe covers a share of the view that does not depend on the
  resolution, round, with the area of the Sample Viewer's (std.prism.020).
- The copy includes the prefix of sorted alpha draws whose depth bounds are entirely behind
  all the transmissive surfaces. Prism draws that prefix before its existing copy and resolves
  the remaining draws in their existing order. The extra pass is present only in views with
  such a prefix. It shades each draw once and uses the existing copy, mip chain and ray budget.
  This covers separated layers.
- In a single-sample view with overlapping alpha draws and depth-writing glass, one depth
  image locates the nearest pane at each pixel. Alpha behind it enters the existing color
  copy. Alpha in front, or outside the coverage of the panes, is composed after the glass.
  The two alpha passes shade disjoint fragments and share the original mip chain. The Vulkan
  test checks a crossing on both sides, reversed draw order, and a masked-out pane. Multiple
  refractive layers, alpha against alpha, and multisampled mixed coverage still need a layered
  technique.
- The Vitrine stand uses two single-surface panes with glTF volume thickness. Blender's
  import binds color absorption to the volume of each mesh. A control render in Cycles
  at the same camera and daylight closed the panes at their declared 12 and 18 mm
  thicknesses. A patch through the side pane went from RGB (14, 51, 55) to (83, 106, 116)
  after PBR Neutral tone mapping. Closed-volume attenuation should be compared on A Beautiful
  Game while the Vitrine keeps its original geometry for ordering.
- Transmission reads the captured HDR color at the view's exposure and converts it back to
  scene radiance before shading the glass. With exposure set to 0.5, a half-opacity red card
  behind a pane transmitting half its red gives the expected display value 99; the green card
  in front stays at 137. On the untinted bench, Prism and Cycles both give RGB 186, 56, 75 on
  the red card behind the glass. Babylon.js gives 184, 59, 76 at the same point.
- Evidence: benchmark of 2026-12-11 (std.prism.018). Prism's coverage now comes, like the
  reference's, from a frame over black and one over white, so the background seen through
  transmissive surfaces counts as uncovered in both: GlassHurricaneCandleHolder went from FLIP
  0.0140 and IoU 0.714 to 0.0100 and 0.982, IridescenceLamp from 0.0156 and 0.862 to 0.0135 and
  0.996, CompareTransmission's IoU from 0.962 to 0.997. GlassVaseFlowers keeps an IoU of 0.62
  with FLIP 0.0113: its glass covers about half of each pixel, where the half-coverage threshold of
  the IoU is unstable. TransmissionRoughnessTest's roughest column is darker than the reference
  (std.prism.020).
- Single-sample Vulkan views containing only alpha-blended transparent draws use two ordered
  layers per pixel. The existing material shader runs once per covered fragment. Early opaque
  depth testing excludes hidden fragments before insertion. The exact layer buffer is capped at
  32 MiB per view, plus two tail attachments that hold 10 bytes per pixel. Views exceeding the
  budget and devices without the required fragment atomics and blend support draw sorted alpha.
  The integration test checks the crossing, a coplanar tie, the weighted tail and opaque depth.
  The crossing images are unchanged when reversing scene submission at 0 and ±15 degrees.
- The intact Bistro at 640x360 on software Vulkan took 215 to 232 ms for the alpha work in
  the front view and 77 to 89 ms in the oblique direct-light view. With the daylight HDR, the
  oblique alpha work took 55 to 61 ms. These timings include clear, shading, accumulation and
  resolve. Commercial Refrigerator, A Beautiful Game, Stained Glass Lamp and the three Vitrine
  orbit angles gave identical images in the existing mixed path.
- Mixed single-sample views reuse the same alpha storage before and after the nearest pane.
  The rear resolve feeds the transmission mip chain. Wholly rearward draws join the rear
  ordered layers and also fill the source outside the pane silhouettes. The front resolve
  composites over the glass. Empty pixels skip the resolve and the tail is read only after
  both ordered layers are occupied. Integration tests check intersecting pairs on both sides,
  pane cutouts, and a ray sampling a rear card just outside the pane silhouette.
- The synthetic crossing with two panes changed up to 15,422 pixels of 65,536 on reversed
  submission before ordered alpha, and zero after at 0 and ±15 degrees. On a separate
  one-pane emissive crossing, the central patch at 0 degrees has mean absolute linear RGB
  error 0.021 against Cycles, down from 0.075. Babylon.js 9.39 with four OIT peel passes shows
  the front crossing while the rear cards are weaker through the pane.
- At 768x480 in Vitrine under the shared HDR, the sum of the median alpha pass times goes
  from 3.3–3.8 ms to 7.2–8.5 ms on software Vulkan. At the front angle, opaque forward
  shading goes from 112.70 to 112.76 ms and the G-buffer goes from 119.20 to 120.05 ms.
  Changes are localized to the overlapping films. Commercial Refrigerator, A Beautiful
  Game and Stained Glass Lamp have identical pixels to their previous captures.
- A geometry count at 640x400 finds two visible refractive depths in 9,346, 34,604 and
  44,727 Vitrine pixels at yaw -28, 0 and 28 degrees. At 16x16, those pixels occupy 70,
  176 and 215 of 1,000 tiles. With the public assets in their authored poses, Stained Glass
  Lamp has 12–16 such tiles, and Commercial Refrigerator and A Beautiful Game have zero
  from the three sampled views. The count tests against opaque triangles and omits alpha masks.
- The daylight comparison under the Vitrine table uses the floor below the glass frame.
  At 768x480 with screen reflections disabled, the mean display luminance of the patch
  relative to the open floor is 0.87 with screen-space occlusion and 0.20 with probe GI.
  The Cycles view gives 0.20. Both ratios use decoded sRGB after PBR Neutral tone mapping.
  A 2 m screen-space radius with four slices and ten steps gives 0.17 and adds about 12 ms
  to the horizon search on software Vulkan. The shared daylight recipe uses probe GI and
  the standard occlusion settings.
- A separate check isolates the floor directly under the Vitrine tabletop. With the same
  HDR and the front camera at 768x480, the ratio to open floor is 0.52 with Prism screen AO,
  0.057 with Prism probe GI, 0.079 in Cycles and 0.78 with Babylon.js SSAO2. The two floor
  patches have `(x, z)` ranges `[-0.11, 0.45] × [0.05, 0.38]` and
  `[1.76, 1.98] × [0.12, 0.43]` in the fixture. The lateral views show the same loss of
  skylight below the tabletop with probe GI.
- A single-sample view of depth-writing panes can compose two refractive layers. The nearest
  pane depth clips the rear pass, where the scene depth keeps the nearest layer behind that
  pane. Prism refreshes the same transmission mip chain before shading the nearest pane.
  Rear alpha draws that sit wholly behind the panes enter the first copy. Views with alpha
  draws crossing the panes use the existing split around the nearest pane.
- The rear pass needs overlapping projected bounds and a budget of 32,768 pane triangles and
  2,097,152 view pixels. The extra pane depth is at most 8 MiB. The native test checks the
  combined tint, reversed submission and an opaque card between the panes. At 256x256 in
  the flat two-pane control, the overlap transmits both tints at yaw -15, 0 and 15 degrees.
  The reversed submissions match all pixels. Cycles also transmits both tints and Babylon.js
  9.39 shows the front tint alone in this control.
- On software Vulkan at 640x400, the sum of median transmission pass times goes from 7.8 ms
  to 16.7 ms on the Stained Glass Lamp. Commercial Refrigerator and A Beautiful Game keep
  their previous pixels and schedule no rear pass. The three probe-lit Vitrine views match
  their previous pixels through the mixed alpha path.
- Mixed views with two panes peel a second depth image and use it to classify alpha behind,
  between and in front of the panes. The rear copy uses the rear alpha resolve. The foreground
  copy contains the shaded rear pane and the alpha between the panes. All three resolves reuse
  one alpha buffer and the glass reuses one mip chain. The two depth images together stay
  within 8 MiB, and the pane triangles and overlapping blend triangles share a 65,536-triangle
  budget. Views outside that budget use the split around the nearest pane.
- The analytic card test checks all three depth intervals and a pixel covered by one pane.
  Reversed submission matches all pixels on the emissive crossing at 0 and ±15 degrees.
  At 768x480 with probe GI, the sum of median transparency passes in Vitrine goes from
  64 to 92 ms from the front and from 51 to 82 ms from the right on software Vulkan.
- The second color copy refreshes only the union of projected pane bounds and the texels of
  each transmission mip that depend on that region. Unknown bounds use the full copy.
  Native testing compares the cropped and full copies pixel for pixel at 131x127 with a rough
  front pane. The Vitrine views at yaw -28, 0 and 28 degrees and the three public glass
  scenes keep their previous pixels. On software Vulkan, the median second copy in Vitrine
  at 768x480 goes from 2.29 to 1.51 ms from the front. The 257x259 crossing control goes
  from 1.29 to 0.70 ms and matches with reversed submission.
- Evidence: Intel Arc crossed the 32 MiB alpha-layer and 8 MiB mixed-depth budgets and used
  the expected fallback passes under MSAA. The three-pane control matched after reversing
  submission. [Transparency measurements](../bench/render-benchmark/reports/intel-arc-pixel-cost.md#transparency-budget-boundaries)
- Evidence: projected bounds restrict the clear and resolve of each exact-alpha stage. At
  1080p on Intel Arc, the AlphaBlendModeTest GPU median fell from 1.32 to 0.58 ms. The two-pane
  mixed control fell from 1.90 to 0.97 ms and the full-view control kept its timing. Every
  before/after pair produced identical pixels.
- Outcome (visibility buffer prototype): `RenderSettings.visibilityBuffer` (off by default,
  Vulkan, needs the new `DeviceFeatures.primitiveIds`, which is the `geometryShader` feature)
  replaces the depth prepass of a single-sampled scene with a `visibility` pass
  (`src/renderer/visibility/visibilitybuffer.swg`). Every opaque and masked draw writes its depth and an
  `Rg32Uint` texel: its position among the frame's opaque draws plus one over the bit of the
  face seen, then `gl_PrimitiveID`; masked draws test their alpha there as in the prepass. A
  depth copy hands the depth to the scene color. Inside the forward pass, one full-screen
  triangle per resolve permutation (an uber resolve per permutation, not per-material binning)
  fetches the indices and vertices of its pixel's triangle from storage views of the existing
  vertex buffers, rebuilds the barycentrics and their screen derivatives analytically, and
  shades through the same `evaluateMaterial`, cluster lights, probes and environment as forward,
  writing HDR color. Texture lookups use `textureGrad` with the interpolated gradients; the
  specular anti-aliasing and the light footprint take their derivatives from the same analytic
  values, plus, under a normal map, one more lookup a pixel away in the direction the pixel
  quad would difference. Deformed (skinned or morphed) draws, mesh levels and their crossfades,
  cluster draws (std.prism.012) and transparent draws keep their forward shading, tested against
  the visibility depth; MSAA frames keep the depth prepass (GPU culling: see the outcome
  below). With screen-space effects on, the G-buffer still draws its own
  geometry and the visibility pass draws it again, so the flag only pays without them. The
  baked shader set (std.prism.030) does not include the two new passes.
  `tests/cases/integration/visibilitybuffer.swg` renders forward then through the buffer at
  160x120 on lavapipe under the validation layer (zero messages) and checks the graph (no
  prepass, one depth copy, the forward pass samples the buffer): the textured cube, the masked
  fixture and the skinned rigged figure match bit for bit; NormalTangentMirrorTest differs by a
  mean of 1.30 codes, at most 31, 34 of 2,547 pixels beyond 8 codes, on the rims of its bumps,
  from the level of detail of quad versus analytic gradients.
- Evidence (visibility buffer, lavapipe, 640x480, one sample, screen space off, two
  alternating 20-frame runs per mode on 4 shared cores, GPU timestamps, forward then
  visibility): cube 17.8 to 30.4 ms against 24.3 to 42.8 ms (the pass and the depth copy add
  about 3 to 6 ms to a scene of 12 triangles); NormalTangentMirrorTest 18.0 to 22.3 ms against
  18.0 to 21.1 ms; MetalRoughSpheresNoTextures 548 to 680 ms against 402 to 577 ms, where the
  forward pass falls from 219 to 274 ms to 16 to 28 ms but the visibility pass takes 246 to
  347 ms against 162 to 199 ms for the depth prepass; ClearCoatCarPaint 39.0 to 40.9 ms against
  42.2 to 44.8 ms. Lavapipe numbers only, noisy under load; no GPU measurement yet.
- Evidence: on a streamed scene the resolve of the visibility buffer takes only draws without
  levels (`level == NoLevel`, `renderer.draws.swg`), so the Bistro exterior draws its levels and
  cluster pages three times, in the G-buffer, the visibility pass and the forward pass, which
  shades them again (15.6 ms of forward, 5.2 of visibility). Counting the draws left to the forward
  pass decides between turning the visibility buffer off for such scenes and resolving them.
- Next: use the Vitrine overlap and dense Bistro views to limit depth, shading and storage
  to occupied tiles where useful. Exercise near-coplanar layers, opaque blockers and occlusion
  at the glass silhouette. Check what happens when
  the compositor exceeds its layer, triangle or memory budget. Keep stable depth ordering
  for independent objects and verify rendered pixels after reversing submission.
  Compare fixed and adaptive layer budgets on dense foliage and layered cards before
  increasing capacity. Track the cost of the glass reflection pass with many nearly clear
  films, including cases where accumulated opacity leaves most rays alive. Track opaque
  forward and G-buffer costs in the same runs with an opaque-only scene.
  Keep camera orbits, moving casters and disocclusions in the regression suite. Measure
  temporal stability of contact shading on blended surfaces and of small reflected highlights,
  including layers with different motion. Coordinate motion and history changes with
  std.prism.034 and reserve a bounded path for the effects in std.prism.047.
- Outcome (visibility buffer, software rasterization): `RenderSettings.softwareRaster` (off by
  default; needs the visibility buffer, compute, indirect draws and 64-bit buffer atomics)
  rasterizes small triangles in compute (`src/renderer/visibility/visibilityraster.swg`,
  `shaders/visibilityraster.comp`). Each pixel of a 64-bit buffer holds the window depth bits
  in its high word and a payload in its low word (a 25-bit chunk of 64 triangles of one draw,
  the 6-bit triangle in the chunk and the face seen), and `atomicMin` keeps the nearest, the
  first draw on a depth tie as the hardware `Less` test does. The compute pass takes the
  triangles of undeformed, unmasked draws the resolve shades, culls those outside one plane
  of the frustum and the back faces of single-sided ones, and rasterizes the triangles whose
  box of pixel centers holds at most 32 of them (`VisibilityRaster.smallPixels`) with 8
  subpixel bits and the top-left rule, with the depth the hardware writes in clip-control
  [-1, 1]. Triangles that cross a plane of the frustum or are larger are appended to a tail
  that one indirect draw adds to the `visibility` pass, beside the masked and other draws it
  keeps; a merge folds that pass into the 64-bit buffer, a depth copy writes its depth into
  the scene color, and the resolve reads the 64-bit buffer.
  `tests/cases/integration/visibilityraster.swg` renders each fixture forward, through the
  hardware visibility buffer and through software rasterization at thresholds of 0, 32 and
  2^20 pixel centers, at 160x120 on lavapipe under the validation layer (zero messages): the
  textured cube, NormalTangentMirrorTest, the masked fixture, the negative-scale fixture, the
  rigged figure and a dense scene of 298,114 triangles (a faceted sphere of 147,456 triangles
  with one color per triangle, a double-sided sphere, a mirrored copy and a wall) match the
  hardware visibility buffer bit for bit at every threshold; at 32, the tail holds 64 of 5,240
  triangles of NormalTangentMirrorTest and 2 of the dense scene.
- Evidence (software rasterization, lavapipe, 640x480, 4 shared cores, two alternating runs
  of 10 frames per mode, medians of GPU timestamps, hardware against software): dense scene,
  `visibility` 116.0 and 130.8 ms against 2.1 and 2.4 ms plus 27.8 and 11.6 ms of compute
  rasterization and 1.8 and 2.4 ms of merge, whole frame 420 and 357 ms against 266 and 174
  ms; MetalRoughSpheresNoTextures, 538.9 and 548.2 ms against 3.1 and 1.9 plus 45.1 and 42.1
  plus 3.5 and 1.9 ms, frame 878 and 867 against 418 and 405 ms; NormalTangentMirrorTest, 7.7
  and 3.9 ms against 2.5 and 2.6 plus 1.1 and 1.0 plus 2.7 and 1.9 ms; Sponza, 66.5 and 78.0
  ms against 22.4 and 28.6 plus 8.9 and 11.3 plus 1.5 and 4.3 ms, frame 332 and 392 against
  333 and 430 ms, within the noise of the forward pass. Lavapipe rasterizes on the CPU, so
  these numbers say little of a GPU, where the hardware rasterizer is far faster.
- Next (visibility buffer): measure the prototype on a GPU, where the extra fixed cost of the
  `Rg32Uint` pass and depth copy should be small. Classify pixels into tiles per resolve
  permutation in compute so each pixel is read once, then resolve in compute. Let the G-buffer
  take its geometry from the visibility buffer instead of drawing it again, write motion
  vectors from it, and resolve deformed draws (from the deformed vertex buffers), mesh levels and
  streamed mesh pages (std.prism.012) so that the forward geometry pass of opaque draws goes away.
  Support MSAA by storing per-sample identifiers or by resolving edges separately. Add the two
  passes to the baked shader set. Replace `gl_PrimitiveID` where the geometry shader feature is
  missing (a per-triangle identifier from a mesh shader or a cluster index).
- Outcome (visibility buffer with GPU culling): `visibilityBuffer` and `gpuCulling` combine.
  The visibility pass draws the GPU-culled buckets after the CPU draws and the software tail;
  with `gpuOcclusion` in the forward path it takes the role of the depth prepass (first lists,
  pyramid from its depth, "visibility, second phase" drawing the second lists, then the merge
  and depth copy); in the screen-space path the G-buffer runs both phases and the visibility pass
  draws the full first lists. The `Rg32Uint` texel keeps its format: identifiers below the CPU
  draw count name CPU draws, the next ones name entries of the culled lists (first lists, then
  second lists in the same layout), so the vertex stage is unchanged. Bucket records follow the
  CPU records in `VisibilityDraw` with their first entry; the resolve binary-searches the bucket
  and reads the slot from the culled buffer. Budget (`VisibilityPass.MaxIds`): 2^31 - 1
  identifiers, triangles in their own 32-bit word; `cullFilter` keeps GPU culling off for a
  frame whose lists could exceed 2^30 entries (slots times the most eligible primitives per mesh,
  times two), and a frame whose CPU draws overflow the rest leaves the visibility buffer for the
  forward path (`leaveVisibilityBuffer`). With `softwareRaster`, buckets keep the hardware: the
  merge stores the reserved payload `VisibilityCulled` (the last chunk, so `MaxChunks` is now
  2^25 - 1) and the resolve reads the texture there; the pyramid reduces hardware depth only,
  which is conservative. On lavapipe under validation: the cube through the buffer with GPU
  culling matches forward GPU culling bit for bit (5,572 pixels); `gpuculling.swg` renders the
  crowd through the buffer with GPU and CPU culling, forward and screen-space paths, before and
  after moves, removals and additions, byte-identical with every bucket resolved;
  `gpuocclusion.swg` renders the wall camera path (12 steps, adds, removes, restart) through the
  buffer with CPU, GPU frustum and GPU two-phase culling, forward, screen-space and software
  raster with CPU-drawn cubes among the buckets: byte-identical among the three, and 6 to 26 of
  24,576 pixels off the forward frame by 1 code, as the buffer was before; with history the
  first phase drew 13 of 173 instances and the second phase 3 to 54.
- Outcome (GPU cluster cut in the visibility buffer): `CullFilter.clusters` no longer turns off
  for visibility frames. Each cut bucket (primitive, mirroring, pool chunk) gets the visibility
  pipeline and, when its chunk's buffers can be read as storage
  (`Renderer.clusterVisibilityStorage`), the resolve pipeline; it takes its capacity of
  identifiers after the CPU draws (`CullBucket.entry`), and a frame whose CPU draws and cut
  capacity overflow `VisibilityPass.MaxIds` leaves the buffer. A cluster's identifier is its
  draw in the bucket: the resolve reads the instance from the slot and the cluster's first
  index from the indirect arguments (`VisibilityDraw.commands`), then the triangle from the
  pool chunk's index and vertex buffers. The per-pixel binary search over buckets is replaced by
  a table of the bucket of the first identifier of each block of 64 (`VisibilityPass.LookupBlock`),
  from which the resolve walks the few buckets starting in the block. On lavapipe under
  validation, `clusterdraws.swg` draws the waves at two cameras after streaming settles with
  the CPU cut through the buffer, the GPU cut forward and the GPU cut through the buffer, all
  single-sampled: the three images are byte-identical, the buffer frame has one visibility pass
  and no depth prepass, and every cut bucket is resolved. `visibilitybuffer.swg`,
  `visibilityraster.swg`, `clustercut.swg`, `gpuculling.swg` and `gpuocclusion.swg` pass with the
  block lookup. Cost was not measured.
- Outcome (software rasterization of the buckets): with `softwareRaster`, the first lists of the
  buckets the resolve shades whose material is not masked leave the visibility pass for
  `visibilityraster.comp`. Each such bucket takes, after the chunks of the CPU draws, the chunks
  of the most instances or clusters its list holds (`VisibilityRaster.addBucketChunks`; a
  cluster counts `MeshPageCook.ClusterTriangles`, 192 triangles, three chunks), up to
  `MaxBucketTriangles` (2^22) per frame, the room of their tail; the other buckets keep the
  hardware. `VisibilityDraw` grew to four vectors: `live` names the word counting a bucket's
  first list and the flag `Software` marks it. The clear pass sums the chunks of the live
  instances and clusters per bucket into the tail buffer and writes the arguments of one
  `dispatchIndirect`, which follows the dispatch of the CPU chunks; each group finds its bucket by
  a binary search over those sums, reads the instance from the slot and, for a cluster, its
  first index and triangle count from its indirect arguments. A payload past the CPU chunks
  decodes, by a binary search over the buckets' first chunks, into the identifier of the
  instance or cluster and its triangle, which the resolve shades as before. The large triangles
  join the hardware tail under their identifiers, and the merge marks them `VisibilityCulled`.
  The occlusion pyramid's first level takes per pixel the nearer of the hardware depth and the
  64-bit buffer's depth (`hzb.comp`, `ScreenBindingKind.Buffer`). On lavapipe under validation:
  `visibilityraster.swg` renders the dense spheres with GPU culling: 5 of 5 buckets in compute,
  every threshold byte-identical to the hardware visibility buffer over 3,024 pixels, and the
  visibility pass draws 2 triangles at the default threshold against 298,114 through the
  hardware; `clusterdraws.swg` draws the waves' GPU cut at both cameras with 1 of 1 bucket in
  compute and 0 pixels different from the hardware buffer; `gpuocclusion.swg` passes. On the wall
  path with software raster in the forward path, the drawn and second-phase counts equal those
  of the hardware buffer at all 12 steps; with the pyramid reading the hardware depth alone,
  steps 7 to 9 drew 110 instances instead of 107 to 108. Cost was not measured.
- Outcome (second lists in compute): in the forward path with occlusion, the second lists of
  the software buckets leave the second phase of the visibility pass too. After the second phase
  culled, "visibility raster, second phase" lays out the chunks of the second lists in one
  invocation and rasterizes them through its own `dispatchIndirect` and hardware tail ("visibility
  tail, second phase"), which the second phase of the visibility pass draws after its buckets.
  The instances of a second list take chunks after those of the first list (a bucket of
  instances takes twice the chunks of its capacity) and decode to the identifiers of the second
  lists; a cluster of a second list, which the cut also appends to the first list, takes the
  chunks of its place there. `VisibilityDraw` names the capacity, the count and the list of the
  second list (flag `Second`), and the counts of both lists are clamped to the capacity, as the
  cut counts the draws a full bucket refuses. The screen-space path keeps its second lists in the
  G-buffer. On lavapipe under validation: `clusterocclusion.swg` gained a variant with software
  raster through the visibility buffer, which keeps both lists of its 1 bucket in compute,
  rejects 18 of 27 clusters in view with the sheet hidden and draws 7 of 25 by the second phase
  after the move, and matches the hardware visibility buffer byte for byte in both frames;
  `gpuocclusion.swg` requires the second raster pass in the forward software variants, and its
  drawn and second-phase counts equal those of the hardware buffer at every step. Cost was not
  measured.
- Outcome (tile classification): the resolve no longer decodes the visibility buffer. A compute
  pass, "visibility classify", runs after the visibility pass and the merge
  (`visibilitytiles.swg`, `shaders/visibilityclassify.comp`). It decodes each pixel once, through
  the 64-bit buffer's chunks, the bucket chunks' binary search and the block lookup of identifiers,
  into 16 bytes: the record of the draw or bucket, the instance's draw record, the first index of
  the triangle, and the permutation with the face. It then marks the permutation in a mask per
  tile of 8 by 8 pixels, and lists each tile once per permutation of its mask in the indirect
  draw arguments of that permutation. Each resolve permutation draws, with one `drawIndirect`,
  two triangles per tile of its list (`shaders/visibilitytiles.vert`) instead of one triangle over
  the view, and reads the decoded pixel. A pixel is thus decoded once, and read only by the
  resolves of the permutations present in its tile. The frame adds 16 bytes per pixel, a mask word
  per 32 permutations per tile, a list of every tile per permutation, and 16 bytes of arguments
  per permutation. On lavapipe under validation, `visibilitybuffer.swg`, `visibilityraster.swg`,
  `clusterocclusion.swg`, `clusterdraws.swg` and `gpuocclusion.swg` pass unchanged: their images
  stay byte-identical to the hardware visibility buffer and to the forward path where they compare
  them. The tile count per permutation was not read back, and cost was not measured.
- Next (visibility buffer with GPU culling): size the tails of the buckets by what the lists
  hold instead of their capacity. The counts are only known on the GPU after culling, so the CPU
  would need last frame's counts or a GPU-sized tail. Resolve in compute over the tile lists.
- Next (software rasterization): measure it on a GPU and pick `smallPixels` there. The exact
  match rests on lavapipe's 8 subpixel bits and depth interpolation; check other drivers,
  whose subpixel precision and depth plane evaluation may differ by one bit, and read the
  precision from `VkPhysicalDeviceLimits.subPixelPrecisionBits`. Rasterize deformed draws,
  mesh levels and streamed cluster pages from their deformed or paged buffers, and masked
  draws with a coverage lookup. Cull in compute against the two-phase occlusion pyramid,
  bin triangles per tile instead of one thread per triangle, and drop the merge by having the
  hardware tail write the 64-bit buffer from its fragments. Clip near-plane triangles in
  compute. Frames past 2^25 chunks fall back to the hardware pass. Within the tail, coplanar
  ties resolve in the order its triangles were appended, not in draw order.
- Done when: the transparency and transmission scenes of the benchmark match the reference
  within the benchmark thresholds, and the opaque pass shades each covered sample once.
- Evidence (visibility buffer on Vitrine, lavapipe, 4 shared cores, load 10 to 14, 640x360,
  48 frames, [report](../bench/render-benchmark/reports/lavapipe-clusters.md)): the visibility pass took
  237 to 340 ms plus 3 ms of depth copy against 180 to 189 ms for the depth prepass, and the
  forward pass fell from 363 to 365 ms to 75 to 108 ms. Against forward, a median frame differs
  in 87,804 of 230,400 pixels (mean 0.36 codes per channel), and the worst in 107,428 pixels,
  994 beyond 8 codes, at most 197 codes.
- Related: std.prism.020, std.prism.022

### std.prism.030 — Ground the Vulkan backend on generated bindings and a shader toolchain

- Evidence: the owner made Vulkan the one backend of Prism and removed OpenGL (Direct3D 12 may
  follow, MoltenVK for macOS). `Prism.Vulkan` (`src/device/vulkan/api/`) holds bindings generated by `tools/std/vulkan/generate-bindings.py`
  from the Khronos `vk.xml` pinned by tag `v1.4.309` and SHA-256; `Vulkan.Loader` builds global,
  instance and device dispatch tables, and `Vulkan.PipelineLayout` turns a merged `Vulkan.Shader.Layout`
  into descriptor set layouts. `Vulkan.Shader` compiles GLSL to SPIR-V through shaderc loaded at run
  time, reflects bindings (with image dimensions), push constants and interface variables,
  renumbers bindings and locations by name (`Vulkan.Shader.Remap`), and caches binaries on disk.
  `Prism.VulkanDevice` (`src/device/vulkan/`, mapped in its `README.md`) implements the whole
  contract on lavapipe: dynamic rendering, synchronization2, timeline semaphores per queue,
  descriptor indexing tables, depth clip control for -1 to 1 clip depth, a memory sub-allocator,
  deferred destruction, MSAA resolve, mipmaps by blits, timestamps, and a `VkPipelineCache` saved
  beside the SPIR-V cache. Every Prism and Swag Scope test that draws runs on it under the
  validation layer, tag `integration.renderer.vulkan`, and fails on any validation message.
- Decision: Vulkan owns its shader toolchain under `Vulkan.Shader`. Both its pipeline layout
  API and the Prism device consume that namespace.
- Decision: Prism GLSL follows `Vulkan.Shader.Dialect.Implicit`: blocks, samplers and varyings may omit
  bindings and locations, each stage compiles on its own with names kept, and the device remaps
  them by name. glslang's relaxed rules for OpenGL GLSL are not used: they turn the combination
  of a table texture and a table sampler into a new combined sampler, which breaks the tables.
- Decision: a shader is an asset of the assets cook cache (std.assets.001, std.prism.024 Stage 4b),
  keyed by its text with line endings normalized, its includes, stage, dialect, defines, target
  environment, compiler identity and device features. This replaced the earlier SHA-256 key
  (`swag.shader.key.1`) and its precompiled directory, whose key left the compiler out.
- Decision on shipping: shaderc is a development dependency. A device opens without it and runs
  from its cook tiers, among them the baked set (`VulkanDeviceOptions.bakedShaders`,
  `SWAG_PRISM_SHADERS`, or `prism-shaders` beside the executable) that
  `tools/std/prism/shaders/bake-shaders.swgs` produces; a material permutation the set lacks
  draws with the neutral permutation of its pass. This replaced the offline route through
  `SWAG_PRISM_SHADER_SOURCES`, glslangValidator and `tools/shaders.py`, removed with it.
- Decision: every device of a process resolves its tables through `Vulkan.Loader.process`, the one
  loader of the process.
- Next: package the baked set with Swag Scope. It needs, first, a name that fits the publication
  rule of `AGENTS.md` (shipped executables directly in `bin/`, app sidecars prefixed with the
  stem): the device looks for `prism-shaders` beside the executable, which every Prism
  application in `bin/` would share, so either the set is one shared Prism sidecar or Swag Scope
  names `swagscope-prism-shaders` through `VulkanDeviceOptions.bakedShaders`. Second, coverage:
  the cook key holds the device features of the prelude (storage textures, ray queries), so a
  set baked on one device misses the stages of a device with other features; the bake must run
  once per feature combination, or the prelude must stop varying the key. Third, a publication
  step: bake on each host from the committed sources, and list the set's files with their sizes
  and SHA-256 in `bin/published/release-manifest.json`. Then: encode the lists of one submission as
  parallel jobs; reversed depth; HLSL or Slang input and DXIL output for Direct3D 12; MoltenVK
  through the portability enumeration extension already generated.
- Done when: Prism renders the showcase scenes through Vulkan on lavapipe and a GPU with zero
  validation messages, and a shipped Swag Scope draws them with no shaderc installed.
- Related: std.prism.010, std.prism.021

### std.prism.031 — Light scenes with emissive surfaces at interactive rates

- Evidence: `RenderSettings.emissiveLights` lights opaque surfaces with world-space emissive
  triangles through spatiotemporal reservoir resampling (ReSTIR DI). The pass samples triangles
  by power through a Vose alias table, then uniformly in area. It reuses visible samples from the
  previous frame and nearby pixels with matching surfaces.
- Decision: probes, emissive lighting and traced reflections share `RayScene` and
  `shaders/raytrace.glsl`. They use a hierarchy per primitive and a hierarchy of the instances.
  The trace shader traverses either the GPU buffers or acceleration structures where supported.
- Evidence: on Intel Arc, the ray-query configuration with 8,192 emissive triangles took
  0.81–0.93 ms at 640x360 and 9.61 ms at 1920x1080 for the emissive pass.
  [Ray-query measurements](../bench/render-benchmark/reports/intel-arc-ray-queries.md#emissive-lighting)
- Next: verify occlusion against an opaque blocker on hardware after isolating std.prism.037.
  Sample punctual, sun and area lights through the same reservoirs where that wins. Evaluate the
  full forward material shading on the kept sample, denoise the radiance and extend the pass to
  transparent surfaces.
- Done when: scenes with thousands of emissive triangles light opaque and transparent surfaces
  at interactive frame times on a mid-range GPU.
- Related: std.prism.019, std.prism.020, std.prism.022, std.prism.023

### std.prism.032 — Light outdoor scenes with a physical sky, aerial perspective and fog

- Evidence: `RenderSettings.solarSky` supplies a Preetham clear sky and an attenuated directional
  sun to raster and traced lighting. At noon it follows the first authored directional light's
  bearing. It has no view-dependent atmospheric scattering along the ray to geometry.
- Evidence: `environmentIntensity` scales the solar sky's dome but not its sun, which stands in
  for the first authored directional light and is lit like one. A renderer therefore has no
  environment light only with `environmentIntensity = 0` and `solarSky.enabled = false`, and
  `Renderer.setEnvironment` lights it only with the sky off. The Vulkan integration tests written
  before the sky became the default turn it off: emissive lighting, probes and punctual lights
  without environment light, the white furnace and the ambient occlusion under their own
  environment. Leaving the sun unscaled is consistent, since that scale never touched authored
  lights, but the two settings are easy to miss: one switch for "no environment light" that also
  drops the sun would be clearer.
- Evidence: `RenderSettings.volumetricFog` (off by default) keeps height fog in a froxel volume.
  The fog is lit by the scene's directional lights through their shadow cascades. It is also lit
  by the clustered local lights of each cell, eight at High, and their shadow views. Its ambient
  is the probe volume's radiance, evaluated once per two-by-two block of cells, and the sky's
  average radiance outside it. Its density noise drifts with `wind`.
  A column-depth pass skips the cells behind the farthest visible surface. The integrated volume
  is blended over the opaque scene before the transparent stages. Blended surfaces read it at
  their own depth through the frame uniforms.
  Light reaching a cell is dimmed by the analytic optical depth of the height profile on its way,
  and the share it lost scatters once more isotropically, an approximation of multiple
  scattering. Past `maxDistance` the medium goes on analytically to each opaque surface, or to
  `horizon` for the sky, lit without shadows. The slices start at a hundredth of the far depth.
  `RenderWorld.addFogVolume` adds boxes and spheres of extra density with stable handles. Cells
  are lit as deep as their column and its neighbors reach, so filtering at a column edge reads lit
  cells.
  `dimsSunlight` (off by default) dims the directional light reaching surfaces by the same
  analytic transmittance, read from the light data header; the light the medium scatters does not
  reach them. Transmissive glass shows the fogged scene behind it, since the composite precedes
  the transmission copy; its own reflections are not fogged.
  The presets vary columns, slices, local lights, local shadows, noise and temporal blend. On
  lavapipe at 480x270, Sponza's four fog passes take about 6 ms at Low and Medium, 8 at High and
  28 at UltraHigh, the probe ambient and the distant medium included.
- Evidence: on Intel Arc at 1280x720 High, the median times of Sponza's four fog passes add to
  1.57 ms. The solar sky is sampled inside lighting and output passes.
  [Pixel cost report](../bench/render-benchmark/reports/intel-arc-pixel-cost.md#solar-sky-fog-and-local-exposure)
  The cube background control kept the output pass near 0.11 ms when switching from a clear
  color to the procedural sky. [Sky measurement](../bench/render-benchmark/reports/intel-arc-shader-experiments.md#procedural-sky-in-the-background)
- Next: add atmospheric transmittance, multiple scattering and aerial perspective after Hillaire
  (2020). Fog the reflections of transmissive glass, and blended surfaces past `maxDistance`,
  which read only the volume. Return the light the medium scatters to the surfaces it dims. Measure
  the passes on a discrete GPU.
- Done when: Sponza shows haze over distance and light shafts through the arcades at noon and in
  the afternoon, with the same atmosphere lighting opaque and transparent surfaces.
- Related: std.prism.022, std.prism.023, std.prism.031

### std.prism.033 — Expose and tone map high-contrast frames like a camera

- Evidence: a 1280x720 render of Sponza's noon atrium with the metered exposure
  clipped the sky and the sunlit floor nearly white and flattened the contrast between sun and
  shade: one global exposure over a histogram average cannot hold a sunlit court and shaded
  arcades at once.
- Evidence: at 1280x720 High on Intel Arc, local exposure strength 0.25 costs 0.031 ms median
  and 0.039 ms p95 in Sponza's clear noon atrium. Halo evaluation and afternoon views remain open.
  [Pixel cost report](../bench/render-benchmark/reports/intel-arc-pixel-cost.md#solar-sky-fog-and-local-exposure)
- Next: compare local strengths on the noon and afternoon Sponza views with exposure compensation
  fixed; tune the bilateral radius and luminance range to preserve highlight and shadow detail
  without halos, then measure the pass on GPU. Add a color grading lookup table after AgX once the
  local operator meets that image and frame-time budget.
- Done when: the noon atrium keeps detail in the sky, the sunlit floor and the arcades in one
  frame without manual compensation, and the local operator does not halo along the arches.
- Related: std.prism.023, std.prism.031

### std.prism.034 — Upscale frames temporally

- Evidence: the scene passes render at a render size bounded by a pixel budget per quality level,
  moved by dynamic resolution, and the temporal upscaler (`upscale.comp`) brings them to the
  output size before sharpening, post-processing and the screen overlays. Thin features lock
  every output texel they are the nearest sample of, so one lock spans a line across its width,
  as in FSR 2; in motion, a lock keeps only a history within the luminance of its feature and the
  neighborhood. A still texel drops its history when the previous depth around it shows a nearer
  surface and the nearest surface in front of it now moves. A reactive mask lowers the history
  where transparent draws change the scene and where the G-buffer pass marks the surface (the
  fourth channel of motion, 0.9 on a material that shows a view), in the upscaler and the
  temporal anti-aliasing alike.
- Evidence: against a frame supersampled twice, a fence of bars a few render texels wide at half
  size stays within 6 of 255 where the spatial upscale is near 19, and bars under one render
  texel within 4 where it is near 10. On lavapipe (2026-12-14), slanted thin bars measure 2.67
  with 1.17 of light beside them, bars sliding before a still camera 3.66 one jitter sequence
  after they stop, and a monitor whose feed jumps by half a stripe 11.9 upscaled and 7.8
  anti-aliased at full size.
- Evidence: on Intel Arc integrated graphics in Release, alternating the old and new upscale
  kernels on the same Sponza camera path at High quality (1724x1203 to 1920x1340, GI on)
  reduced the median reconstruction time from 3.20 to 2.70 ms. With sharpening the median
  went from 3.65 to 3.12 ms and p95 from 8.54 to 8.21 ms (192 samples per kernel). The shader
  reuses each row of the nine-tap Lanczos footprint and searches neighboring depths only on
  background texels. Over 112 matching fence frames at rest, in motion, during scale changes
  and after disocclusion, the mean RGB difference was 0.0053 on an 8-bit scale. Swag Capture
  recorded the moving Sponza and emissive-strength fixtures in the Release viewer.
- Evidence: at 67% linear scale on Intel Arc, the atrium's median forward pass cost fell 36–47%
  across two pairs; p95 varied and mean FLIP against the native frames was about 0.046.
  [Pixel cost report](../bench/render-benchmark/reports/intel-arc-pixel-cost.md#lighting-at-reduced-render-resolution)
- Evidence: both Linux Release CPU tests in `cpu.temporal.swg` pass at `ff680fc4fd` and fail
  at `aac9dd4e7e` with the same compiler and host. Four moving or settled captures differ.
  `upscale-5` changes 1,604 of 4,096 pixels beyond tolerance, with a maximum channel delta of
  122. The first TAA capture still matches. Review the intended image changes before refreshing
  the references.
- Evidence: `upscale.comp` gives full history support to in-frame reprojection during a turn
  in place without reading previous depth. An animated foreground can uncover the wall during
  that turn even though the wall's motion follows the camera rotation.
- Next: use a turning camera and a moving occluder in the temporal tests, then inspect the
  changed CPU captures. Preserve subpixel coverage while rejecting the occluder's history.
- Next: time skipping the five current-color cubic taps in `taa.comp` when motion is zero.
  In `upscale.comp`, prototype staging the nine-tap color and optional opaque neighborhoods in
  workgroup memory. At half scale an 8 by 8 output group addresses at most 49 source texels per
  image across 576 reads in the current kernel. Compare equal pixels and GPU time at rest and
  in motion, with transparency on and off.
- Next: repeat the lighting-pass comparison along the Sponza camera path on a GPU, measure
  temporal quality there, and measure the cost of the still-texel depth test of the upscaler,
  which gathers the previous depth of every still texel and searches the neighborhood of those
  next to a nearer surface.
- Done when: Sponza rendered at 67 % of 1280x720 and upscaled stays within an agreed FLIP of the
  native frame, thin geometry does not shimmer under a moving camera, the moving occluder leaves
  no trail, the reviewed CPU references pass, and the lighting cost falls with render resolution.
- Related: std.prism.023, std.prism.026

### std.prism.035 — Check Sponza's response to a moving sun

- Evidence: the in-repository Sponza integration checks direct illumination and probe bounce
  for its authored lighting rig and both cameras. It cannot catch a stale indirect image
  after the sun direction changes.
- Next: move the fixture's sun during the Vulkan integration, measure the response in
  the gallery and arcade patches, and check the new steady values and the convergence time.
- Done when: bouncing the old sun past a bounded number of updates fails the test without
  the external benchmark.
- Related: std.prism.008, std.prism.018, std.prism.023

### std.prism.036 — Gather indirect light per pixel through a radiance cache

- Evidence: the probe volume (std.prism.023) gives diffuse light at its spacing, one meter in the
  finest cascade, so contact bounces, thin occluders and glossy indirect light come from the
  screen, which forgets what leaves it. A persistent hashed cache gathers probe-ray hits and
  traced-reflection hits. A Vulkan integration test enables the optional cache and passes with the
  validation layer; the Sponza traced-reflection pipeline also compiles and renders on lavapipe.
  On its noon arcade view at 640x360, 32 spp and 120 steady frames, this change keeps indirect
  relative error at 1.058 versus 1.057 on the synchronized `HEAD`; the reference noise is 0.225.
  The adaptive final gather still needs a comparison across the Sponza views.
- Evidence: in `color-bleed`, the steady indirect energy is within 6 % of the reference at one
  meter spacing, while the error in the change when the lamp moves is 0.629. Halving the spacing
  at the same ray budget and probe count brings this response error down to 0.300, at the cost of
  halving the volume's reach on each axis. A single energy ratio hides this spatial error.
- Evidence: in the documented oblique Bistro view, matched lighting at 640x360 gives mean
  linear luminance 4.5 times Cycles on the Italian cypress and 8.7 times on the hedge. The
  masonry on the same shaded side is 5 to 15 % brighter. Isolating the directional sun leaves
  the leaves dark in both renderers. Disabling the probes with screen-space lighting off also
  leaves them dark in Prism. Their occlusion maps are black and their alpha-blended surfaces
  bypass the opaque G-buffer used by screen-space occlusion. This makes the foliage a case
  for testing visibility of indirect light among overlapping leaf surfaces.
- Evidence: a reduced-resolution ray-query grid restores nearby occlusion for the front
  layers of alpha-blended surfaces. It samples up to two short diffuse visibility rays per
  receiver, within half a probe spacing. The corridor test picks up the wall's indirect shadow
  on the blended floor and keeps its open center lit. Bistro foliage farther behind the sampled
  layer still draws light from the probes without local visibility, and the hedge remains much
  brighter than in Cycles. Eevee with screen traces and fast GI also lights these regions more
  strongly than Cycles under the matched camera, sun and sky.
- Evidence: normalizing by attenuated weights restored almost all of the interpolated light when
  every contributing probe was occluded. Bounding the divisor by the minimum unobstructed wrap
  weight uses the same visibility data and lowers `sky-sealed` leakage from 0.0285 to 0.0209.
  The daylight response error in Sponza's gallery falls from 0.529 to 0.517. In that gallery the
  afternoon indirect error falls from 0.375 to 0.351, and the noon error rises from 0.349 to 0.361.
  The interpolant still cannot recover the local bounce distribution at a shadow boundary.
- Evidence: on Intel Arc in the Crytek Sponza atrium, using the optional cache with 65,536
  software probe rays raised GPU median time by 0.42–1.01 ms. The cache update pass took about
  0.12 ms and the image changed, so quality needs a transport-reference comparison.
  [Shader experiment](../bench/render-benchmark/reports/intel-arc-shader-experiments.md#sponza-probe-radiance-cache)
- Evidence: at 37767f77a6, High, 960x720 and 160 frames, the mean RGB error against Cycles over 44
  rooms of the [quality archive](../bench/render-benchmark/reports/quality-replay.md) is 6.7 codes,
  against 22.7 for the archived Lumen captures. Only SunBlind, Slit and Blackout score worse than
  Lumen. The emissive rooms lead the list of errors and of noise.
- Order: the light that indirect paths still miss (105, 112), then the cost and the noise of emitters
  (107), edits and cache (115, 114), and last the changes that spend the time recovered (120, 121).
  std.prism.128 gives the measures.
- Next: isolate small emissive sources in ArcadeGlow and HallSmall with the cascaded DDGI
  volume and the directional screen probes. Three spatial passes with adaptive elevation
  barely changed convergence at higher cost. Test how the rays acquire light before adding
  more filtering. Compare each change separately at equal ray budgets.
  - Audit the mesh-light and hemisphere sampling paths in `probetrace.comp`. Test multiple
    importance sampling where both paths can reach the same emitter. Account for the direct
    term already supplied by ReSTIR DI and check energy against a path-traced reference.
  - Test spatial and temporal reuse of emissive samples at indirect hits with ReSTIR GI.
    Recheck visibility and sample weights at the new receiver. Reject stale reservoirs
    when an emitter moves, a blocker changes or a probe slot changes world cells.
  - Measure direct emission and later bounces separately. Test independent history weights
    for rare bright samples and propagated light, including a light switch and a camera stop.
- Next: compare master and each candidate on Porch, Atrium, Patio, Vestibule, Gallery, Oculus,
  HallSmall, HallPin and ArcadeGlow. Match camera paths, fixed exposure and PBR Neutral output.
  Verify glTF emission in raw HDR before comparing with Lumen. Investigate HallPin's missing
  indirect light in software Lumen before including it in cross-engine aggregates. Measure
  error 16 frames after each stop against frame 80, temporal noise, dark patches against
  Cycles and median and P95 GPU time in motion and after stopping.
- Next: measure the response in `color-bleed`, leakage in `thin-divider`, daylight in `sky-aperture`, and
  foliage visibility in the oblique Bistro view, then score it against probes plus screen on
  Sponza. Separate shaded masonry, the cypress and the hedge on the intact Bistro, then repeat
  on the front and overview cameras. Measure what reaches the deeper blended leaves after
  the front layers occlude the light. Check both leaked energy and loss of valid bounce light
  when changing probe visibility or coverage limits.
- Done when: Sponza's indirect light is closer to the path-traced reference than probes plus
  screen in every view, without the arcades' dark bias, at a cost a mid-range GPU affords.
- Related: std.prism.023, std.prism.031, std.prism.038, std.prism.105 to std.prism.129

### std.prism.037 — Light scenes with global illumination on devices without ray queries

- Evidence: `RayScene` and the trace shader already provide software BVH traversal, and probes now
  use it when `rayQuery` is absent; a Vulkan integration test compares the Cornell probe result
  through software BVH traversal and ray queries on lavapipe. It verifies the software run has no
  built structures, both runs trace probes, and their center floor luminance differs by less than
  0.05 after eight frames. Vulkan lavapipe 25.0.7 on this machine exposes `VK_KHR_ray_query`, so its
  640x360 noon arcade run measures the ray-query path: lowering the probe budget from 131072 to
  16384 changes median frame time from 633 ms to 530 ms, but indirect relative error rises from
  1.058 to 5.128 after 120 frames. A GI-only Sponza comparison at 131072 rays per frame gives the
  same indirect relative error (1.281) for software BVH and ray queries after 120 frames; median
  frame time is 491 ms and 459 ms respectively. The Cornell integration comparison also passes.
  These runs exercise software traversal but do not measure it on a ray-query-free device. Traced
  reflections still require ray queries; there is no scene reflection capture or offline probe bake.
- Evidence: on Intel Arc, Sponza with hardware ray queries matched the GI-off image at all three
  tested ray budgets. Software traversal produced diffuse bounce. The Cornell comparison failed
  on the same adapter, and the isolated one-triangle query returned a zero result.
  [Ray-query measurements](../bench/render-benchmark/reports/intel-arc-ray-queries.md#sponza-diffuse-gi)
- Evidence: compiling only software traversal for frames without a top-level acceleration
  structure reduced Sponza's median probe trace by 6.6–7.1% on Intel Arc across two cameras
  and two ray budgets. The renderer selects the traversal pipeline from the acceleration
  structure available to the frame.
- Evidence: on Windows Intel Arc at `18170bd97a`, the Vulkan integration test in
  `globalillumination.swg` reached the hardware traversal of the emissive room and failed
  at `vkQueueSubmit2`. The same call failed with the cell-relative distance atlas.
  Validation reported a timeline value of 18446744073709551615 before signal 44.
  The software traversal and the synthetic visibility checks passed on both versions.
- Next: isolate the one-triangle failure on Intel before comparing traversal cost. Measure the
  software path on a ray-query-free device. Add parallax-corrected reflection captures and
  offline-baked probes for static scenes.
- Done when: Sponza with ray queries turned off keeps the probes' bounce within an agreed error
  of the ray-query path, at a cost a device without ray tracing affords.
- Related: std.prism.023, std.prism.031

### std.prism.038 — Denoise every traced and screen signal with one shared denoiser

- Evidence: screen-space reflections, diffuse light and occlusion share the temporal screen pass;
  traced reflections now use it too, followed by their own composition pass. The temporal pass
  tracks per-pixel history length and adapts its blend to the depth/normal support of the current
  neighborhood, while keeping reflection coverage in its own alpha channel. Diffuse now uses the
  same edge-aware upsample filter. The shared spatial filter receives R32F hit-distance sidecars
  from screen and traced resolves and rejects neighbors with different hit distances. A clipped
  color history keeps only the share of its samples the clipping left (persistent confidence).
  The optional traced ambient occlusion (`AmbientOcclusionSettings.traced`) feeds the same
  denoiser in frames that trace the scene.
- Evidence: on lavapipe, against 256 spp references at 640x360, noon rig, 120 steady frames with
  probes, screen-space lighting and traced reflections, the shared denoiser scores indirect
  relative error 0.332 in the arcade (reference noise 0.084) and 0.296 in the gallery (0.108).
  Persistent confidence moved the arcade from 0.334 to 0.332 and left the gallery unchanged; 16
  frames after moving the sun from the afternoon position, the arcade went from 0.383 to 0.381.
  Traced occlusion with 2 rays, each frame drawing new points of its sample sequence, lowers
  indirect error to 0.330 and 0.293 and FLIP in the gallery from 0.0709 to 0.0705, but costs about 100 ms per frame on lavapipe against 10-18 ms for the
  horizon search, so it stays off by default. These are CPU Vulkan timings on a shared machine.
- Rejected: a variance-guided a-trous pass (one 5x5 iteration, luminance sigma 4, variance from
  the temporal neighborhood scaled by the blend) after the temporal pass left indirect error at
  0.334 and 0.296 after 120 frames, and 0.787 and 0.725 instead of 0.786 and 0.724 after 8, while
  adding about 140 ms of the 163-199 ms denoiser time per frame. Replacing the Karis weights of the
  screen resolve with the traced resolve's mean-preserving bound on the brightest hit changed no
  Sponza score by more than 0.0001. Weighting the temporal clipping moments by spatial, depth,
  normal and hit-distance supports raised the arcade's indirect error at 32 spp from 0.802 to 0.890.
- Sponza's shaded floor at grazing incidence exposed a separate source of flicker. A few new
  reflection rays could clip the accumulated radiance to a bright arcade or a dark wall on
  successive frames. The reflection history now uses the projected GGX lobe width to weight
  clipping and its response to motion. In the 960x540 High Vulkan regression, the fraction of
  floor pixels changing by over 12/255 between adjacent frames fell from 17.87% to 0.19%
  across eight jitter phases. The mirror reflection and camera-cut checks also pass.
- On Bistro exterior, a turn in place was clipping rough reflection history solely because
  the receiver moved across the screen. Subtract camera rotation before measuring lobe
  motion, keep screen motion for coverage, stratify directions and bound borrowed ray weights.
  Reduced lighting signals keep at least 480 texels on their shorter axis when the frame
  allows it. High and UltraHigh budget 33.3 ms of GPU work per frame.
- Filter the normal and roughness maps at shading resolution, share the two probe lookups
  at each ray hit and transition to directional probes earlier on rough dielectrics.
- Swag Capture, RTX 4050, High, 1457x779 output, camera 2 from the scooter. Over frames
  180-207 at 30 Hz, mean absolute luma change after optical-flow alignment in the shaded
  pavement crop (x 50-209, y 570-614 in the 1460x900 window) fell from 16.1/255 to 9.2
  with full-rate reflections alone and 2.65 with the combined changes. Repeated frames are
  excluded. This measures a moving region, including registration error and real light changes.
- Swag Scope can keep a second request in flight during CPU readback while playing a clip.
  Collect its serial with the image so the displayed camera follows the correct request.
  Without recording, the first nine seconds rose from 21.2 to 28.6 rendered fps between
  the initial temporal fix and the final build at the same median 801x428 internal size.
  Median GPU time changed from 29.2 to 28.8 ms. The turn at 16.5-19.5 s reached 31.6 fps.
- On the Khronos emissive strength fixture, the temporal resolve repeatedly clipped valid
  samples of the grouted panels and emissive silhouettes while the camera stood still.
  At 640x360 High after 160 frames, consecutive-frame luminance RMS over 32 frames fell from
  5.84 to 0.87 display codes out of 255. The stronger emitter still lights the receiving
  panel four times as brightly as the weaker one at the measured patches.
- On the PBR Sponza banners, losing a screen reflection removed even the low-frequency
  incident light from polished metal in a black environment. Local probe radiance now
  supplies that fallback. After a translation and turn at 960x540 High, smooth pixels
  changing by over 10% between the moving frame and the settled view fell from 1.24% to
  0.019%. The same regression after a slow orbit measured 0.078%.
- Evidence: the optional traced sun shadow (`ShadowSettings.traced`) replaces the shadow map and
  contact shadows of the brightest directional light in frames that trace the scene. It samples
  the sun's angular disk, lets thin panes transmit, and denoises through the shared
  temporal pass, whose history restarts when the light turns by more than its angular radius. A
  multisampled edge whose pixel holds another surface takes the shadow of the neighbor pixel
  nearest in depth. The light gets no cascades unless the frame has transparent surfaces, which
  keep the cascades of the settings, or volumetric fog, which takes one cascade over the whole
  depth; a recording-device test checks both cases. An analytic Vulkan test checks the penumbra
  of a slab edge against the integrated sun disk within 0.05.
- Evidence: on lavapipe at 640x360 against 256 spp references, 120 frames with probes,
  screen-space lighting and traced reflections, the traced shadow moves direct FLIP from the
  shadow map's 0.00067 to 0.00034 in the noon arcade, from 0.00031 to 0 in the noon gallery and
  from 0.0167 to 0.0135 on the floor view; floor relative error falls from 0.0341 to 0.0326 and the
  afternoon gallery's from 0.164 to 0.157. Taking edges from the neighbor pixels instead of the
  shadow map removed the gallery's remaining leaks (0.00011). On the floor view the trace and its
  history cost 94-160 ms against 121-203 ms for the sun's four cascades in the same rounds, and
  frames took 810-1273 ms against 850-1592 ms with the map, on a machine loaded by another job;
  `prismbench -direct-screen-shadows true` reproduces the scores. With fog, one cascade costs
  56-89 ms against 130-205 ms for four, and changes the fogged image by FLIP 0.0020 (floor) and
  0.0002 (arcade). The traced shadow stays in no quality level all the same: turned on, the Sponza
  Vulkan regression's first frame after travelling through the atrium differs from the settled
  view by 0.0170 in mean display luminance against 0.0160 with the shadow map (limit 0.016), as
  its single ray per pixel restarts on the uncovered surfaces. These are CPU timings: a GPU with
  hardware ray queries may rank the trace and the map differently.
- Rejected: tracing at half resolution cut the trace from 37 to 12 ms but raised the floor view's
  direct relative error to 0.0240, worse than the shadow map. Keeping the history when the sun
  moved left floor indirect error at 0.358 instead of 0.325 sixteen frames after the move, because
  edge pixels whose neighborhood straddles the shadow cannot be clipped. Letting the fog fall back
  to its screen-space march instead of drawing a cascade lit the arcade's fog through the unseen
  roof (FLIP 0.61 against the fog with cascades). Four fog cascades of a quarter or a half of the
  size changed the image by FLIP 0.0033 and 0.0022 on the floor but kept 81% and 90% of the
  cascades' cost; one cascade of half the size cost 47-77 ms but doubled the change to 0.0045.
- Next: carry colored glass and diffuse-transmission filtering through the shadow rays. Give the
  transparent surfaces a traced shadow too (ray queries in their shading, or a trace of the
  nearest transparent layer), so that they no longer bring back the sun's cascades. Steady the
  traced shadow where its history restarts (more rays there, or a wider spatial support) until
  the Sponza travel check passes with it on. Measure traced occlusion, traced shadows and the
  shared passes on a GPU with hardware ray queries before deciding their defaults; a spatial
  pass should be retried only against a metric that sees the residual noise, such as
  frame-to-frame flicker after a camera cut.
- Done when: the screen and traced signals share one denoiser, Sponza's scores are no worse than
  with the separate filters, and the passes cost less in total.
- Related: std.prism.023, std.prism.031

### std.prism.039 — Draw volumetric clouds

- Evidence: a physical sky (std.prism.032) still shows an empty sky; outdoor scenes of current
  engines raymarch clouds that shade the sun and the sky.
- Next: raymarch a cloud layer from weather and detail noise textures (after Schneider's Nubis
  and Hillaire's cloud model), lit by the sun with multiple-scattering approximation and by the
  sky, reprojected over frames at a quarter of the pixels; cast the clouds' shadow onto the scene
  and the fog through a shadow texture.
- Done when: a sunlit scene shows clouds that move, light and shadow the ground consistently, at
  a cost a mid-range GPU affords.
- Related: std.prism.032

### std.prism.040 — Shade skin, hair and dense translucent materials

- Evidence: the material model covers the ratified glTF extensions (std.prism.020), including
  diffuse transmission and volume, but light does not scatter under a surface across pixels, and
  strands have no hair model.
- Next: subsurface scattering for skin, wax and marble: a screen-space Burley diffusion profile
  pass on the diffuse light of marked materials, with offline random-walk scattering as its reference; then a hair BSDF (Marschner, with the dual-scattering approximation) for
  strand geometry and cards.
- Done when: a skin and a marble test scene match the offline reference within the
  benchmark's thresholds, and a strand head renders with highlights that move with the light.
- Related: std.prism.020, std.prism.031

### std.prism.041 — Render camera effects like a physical camera

- Evidence: the frame ends with bloom, exposure and a tone curve; depth of field, motion blur and
  lens artifacts are missing, though the G-buffer already holds depth and motion.
- Next: gather-based depth of field with a physical aperture and focus distance (near and far
  fields at half resolution, bokeh by scatter-as-gather), reconstruction-filter motion blur
  (McGuire 2012) from the motion vectors and tiles of maximum motion, then optional chromatic
  aberration, vignetting and film grain, all after the anti-aliasing and before tone mapping.
- Done when: a moving camera and moving objects show depth of field and motion blur that match
  an offline camera reference at matching settings, without halos at depth edges.
- Related: std.prism.023, std.prism.033

### std.prism.042 — Present to HDR displays through a wide-gamut color pipeline

- Evidence: frames are tone mapped to standard dynamic range sRGB; HDR displays and wide gamuts
  receive the same image.
- Next: present through an HDR10 (PQ, Rec. 2020) or scRGB swapchain where the display reports
  HDR, with a tone mapper that targets the display's peak luminance and an SDR path that stays as
  today; keep the working color space explicit (linear Rec. 709 today, Rec. 2020 as an option)
  and convert material colors at import.
- Done when: a scene presented on an HDR display shows highlights above SDR white without
  shifting mid-tones, and the SDR output is unchanged.
- Related: std.prism.033, std.screen.005

### std.prism.043 — Project decals onto surfaces

- Evidence: there is no way to add stains, signs or damage to surfaces without editing meshes,
  which scene authors and games rely on.
- Next: clustered decals: oriented boxes binned in the light clusters, sampled in the material
  functions before lighting with their base color, normal, roughness and emission, blended by
  their own masks and angle fade.
- Done when: decals placed on Sponza's walls and floor shade like the surfaces under them, follow
  their normals, and cost per pixel only where they lie.
- Related: std.prism.022

### std.prism.044 — Overlap compute with graphics and alias transient memory

- Evidence: the render graph derives cross-queue waits, and the Vulkan device uses a dedicated
  compute queue when available. Independent graphics passes can submit ahead of the first pass
  that waits on compute. A consumer waits for its latest required producer on each queue,
  allowing later independent producer work to overlap. Ray scene builds, probe updates and
  the G-buffer run on graphics. In a multi-view batch, ray builds read uploads and reuse
  acceleration structures read by earlier views on that queue. On Sponza's atrium at 640x360 High, lavapipe spends
  about 60 ms tracing probes and 51 ms drawing the G-buffer. It exposes one queue.
  On first use of an imported resource the graph starts on the consuming queue. Its wait list
  covers only producers declared in the same frame; Vulkan uploads run outside that graph on graphics.
- Transient memory is aliased by lifetime: `RenderSettings.aliasTransients` (on by default) places
  each transient used on one queue in a device heap per queue and kind, at the lowest offset free
  of resources whose passes overlap. The first barrier of a placed resource discards its content
  and, where earlier resources shared its memory, waits for every earlier access. Heaps grow by
  replacement and the replaced heap is destroyed once no pooled resource uses it.
  `Renderer.transientMemoryStats` reports the bytes of the frame's transients, the bytes live at
  its busiest pass, the bytes its transients occupy and the heap bytes. At 640x360 on lavapipe,
  transient bytes fell from 17.1 to 12.9 MB on the vitrine at Medium (busiest pass 11.6 MB), from
  31.5 to 23.1 MB on the vitrine at High, from 13.7 to 12.5 MB on Sponza at Medium and from 26.6 to
  22.7 MB on Sponza at High (busiest pass 21.4 MB), with no state mismatch, no validation or
  synchronization message and no allocation in a steady frame.
- Evidence: an Intel Arc prototype overlapped the G-buffer with probe relocation and atlas blends
  by 0.65–0.69 ms in the recorded frames, with clean synchronization validation. Its image varied
  between compute runs while the graphics controls matched.
  [Queue experiment](../bench/render-benchmark/reports/intel-arc-ray-queries.md#queue-and-linux-capability-checks)
- Evidence: the built-in passes use the graphics queue. The pool reuses lifetimes in declaration
  order, and the first use of a resource assumes the queue of that pass. Moving compute to a
  separate queue requires dependencies for pool reuse, histories across frames and graphics
  uploads.
- Next: validate upload-to-build and previous-frame read-to-rebuild dependencies for the ray
  scene on distinct queue families. Isolate the blend mismatch, including the previous frame's
  reads, before comparing total frame time on hardware.
  Heaps only grow, so a resize keeps the largest heap; resources used on several queues are not
  placed, and the aliasing wait covers all earlier commands rather than the passes that used the memory.
- Done when: on a GPU with an asynchronous compute queue the frame time falls measurably on
  Sponza with all lighting on.
- Related: std.prism.026

### std.prism.045 — Cut the cost of shading each pixel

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
- Related: std.prism.026, std.prism.034

### std.prism.046 — Sample textures through virtual texturing

- Evidence: streaming loads whole mip levels by priority (std.prism.024); scenes with many large
  textures still hold texels the view never samples.
- Next: sparse textures or an indirection page table of 128 by 128 texel pages, filled from the
  pages a feedback pass records as sampled, with tile-based transcoding from the cooked pack and
  a fixed physical page cache.
- Done when: a scene whose textures exceed GPU memory several times renders without visible
  blur at the camera, within a fixed texture memory budget.
- Related: std.prism.024

### std.prism.047 — Render particles and volumetric effects lit like the scene

- Evidence: Prism draws meshes, but smoke, fire, sparks and dust, which games and visualizations
  need, have no path, and transparent surfaces miss the volumetric lighting of the scene.
- Next: GPU-simulated particle buffers drawn as soft particles (depth-faded billboards and
  meshes), lit per vertex or per tile from the light clusters, the probes and the fog volume
  (std.prism.032), sorted or drawn through the order-independent transparency of
  std.prism.028, with flipbook motion vectors for the temporal passes. Add a scene with
  interpenetrating smoke, sparks and independent glass panes. Check attenuation and lighting
  in front of, behind and between the panes, then compare reversed submissions and moving
  emitters. Set a memory and work budget for high overlap before increasing particle counts.
- Done when: the scene's lights and probes illuminate the effects, the glass and opaque
  surfaces occlude them at the correct depths, and the dense moving view meets its GPU budget
  with stable color and coverage.
- Related: std.prism.028, std.prism.032

### std.prism.049 — Remove the bright green specks on Sponza's green curtain

- Evidence: under the solar sky at noon, short vertical dashes one pixel wide, about twice as
  bright as the cloth around them, appear on the green curtain of the east arcade, on a Windows
  GPU and under lavapipe. All of them lie on parts of the curtain whose back faces the sun and
  whose shadow lookup at the final frame reports the sun hidden. Setting the curtain's diffuse
  transmission to zero removes them all, and so does dropping only the back-lit sun term of
  `shadeLight` in `material.glsl`. Turning off contact shadows, the screen-space passes or the
  sheen changes nothing. Forcing the coarsest shadow levels of detail, or turning off
  `casterOffsets`, gives the same image. Measuring the transmitted light by the interpolated
  normal instead of the mapped one leaves the specks as they are. Not flipping the shadow
  normal for light from behind moves them without removing them.
- Next: find which frames pass the shadow test at a speck pixel, for example by drawing the
  opaque and filter visibility of each tap without temporal resolve. Then check whether the sun
  crosses texel-wide gaps between the arcade's casters, or whether the self-test of the filter
  atlas lets the sheet's own back through.
- Done when: the green curtain shows no pixel brighter than its lit neighborhood at rest.

### std.prism.050 — Describe the view's settings and diagnostics to the host that shows them

- Evidence: Swag Scope's model viewer restates Prism's vocabulary by hand: the cases of
  `Prism.ScreenSpaceDebugView`, `Prism.ProbeDebugView` and `Prism.RenderQuality`, their labels,
  their availability on the device and the command names that select them
  (`viewers/model/viewer.swg`, `scope.model.setDiagnostic`). A view Prism adds reaches no host
  until each host copies it, and each host words and groups it differently. std.prism.027 keeps
  `Gui` tools with the application, and `Prism.ViewCommands` already gives camera, picking and
  timing operations to any host through `Core.Commands` without a GUI.
- Decision: `prism` imports `gui` and builds the content of its own tools, never their window.
  `gui` sits on `pixel`, which `prism` already imports, so the import brings no new graphics
  dependency, and Prism is the module that knows how a setting reacts: which ones the renderer
  reads only on upload, which ones the device cannot draw, which ones a preset governs. A host
  receives grid rows, pages or a `Wnd` and chooses their placement: a section of its options
  page, a docked panel, a dialog, or nothing. These tools live in `src/view/options.swg`, apart
  from any future in-game interface.
- Progress: `Prism.RenderOptions` lists every setting of a view for a property grid, grouped by
  subject, with the quality preset first; a row is at its default when it holds the preset's
  value, and choosing a preset sets every setting it governs. `Prism.ViewOptions` edits the
  settings of one live view: changes reach the view at once or a host callback that composes
  them, `hide` removes the rows of settings the host drives, screen-space rows are disabled
  when the device cannot draw them, and a setting marked `Prism.AppliesOnLoad` never reloads
  the scene: its row says it applies when the next scene is loaded while it differs from
  `Prism.View.uploadedSettings`. Swag Scope shows the defaults in its general options and, when
  a model is shown, that view's options first, opened from the viewer's options sheet.
- Next: describe what a view lets a host change beside `Prism.ViewCommands`: for each setting a
  canonical `prism.view.*` command name, a family (look, inspect, diagnostic, performance), a
  kind (switch, exclusive choice, step, action), its values, its availability on the current
  device and English wording, registered on the view's target so a lens, an MCP client and a
  console reach them. Fill `OptionSheet.Page`s and lens entries from it, add a frame-timing
  panel as an ordinary `Wnd`, and translate the setting names the grids show (French strings
  are missing for every Prism row). Diagnostics that need no host keep using the in-frame HUD
  of `Prism.DebugDraw`.
- Done when: Swag Scope's model viewer lists its inspection views, quality presets and renderer
  diagnostics from Prism's description instead of its own tables, a view Prism adds appears in
  its lens and its options without a change to the viewer, and a headless test lists and runs the
  same settings through `Core.Commands`.
- Related: std.prism.027, app.scope.model.004

### std.prism.051 — Render terrain from height fields

- Evidence: Prism draws authored meshes only. Open worlds, which std.prism.024 streams by
  cells, need ground that spans kilometers with continuous detail, and a glTF mesh per cell
  cannot provide it without seams or a fixed resolution.
- Next: draw a height field through geometry clipmaps centered on the camera, with morphing
  between rings, heights and splat weights paged from the streamed world cells, and layered
  materials blended by weight, slope and height through the existing material functions. Give
  the traced scene and the shadow views the same rings at a coarser level.
- Done when: a terrain of at least 16 by 16 km streams under a moving camera without cracks or
  popping, casts and receives shadows and global illumination, and its GPU cost stays flat as the
  terrain grows.
- Related: std.prism.012, std.prism.022, std.prism.023, std.prism.024

### std.prism.052 — Render water surfaces

- Evidence: transmission and refraction exist for glass (std.prism.028), but no surface moves
  like water, and lakes, rivers and seas have no path.
- Next: an FFT ocean spectrum in compute, sampled as displacement and normal cascades on a
  camera-projected grid; shade it with the transparent path's refraction, reflections from the
  screen, the probes and traced rays, depth-based absorption and foam; let bounded water bodies
  reuse the same shading on authored meshes.
- Done when: a sea and a bounded lake render with waves that stay stable under camera motion,
  refract and reflect the scene consistently with glass, and show depth-dependent color, at a
  cost a mid-range GPU affords.
- Related: std.prism.023, std.prism.028, std.prism.032

### std.prism.053 — Draw distant scenery through hierarchical proxies and impostors

- Evidence: streaming (std.prism.024) loads cells near the camera and the global illumination
  traces fixed proxy levels, but cells beyond the streaming radius draw nothing, so large worlds
  end at the horizon of loaded cells.
- Next: cook a merged proxy mesh with baked materials per group of cells (hierarchical levels of
  detail, coarser groups further away) and octahedral impostors for isolated objects; select
  them by screen error in the render world, cross-fade with the cells they replace, and keep them
  resident at a fixed memory cost.
- Done when: the horizon of a streamed world shows its distant cells with no visible hole or
  popping as the camera crosses cell boundaries, within a fixed memory and draw budget.
- Related: std.prism.012, std.prism.024

### std.prism.054 — Render dense vegetation that moves in the wind

- Evidence: masked foliage and diffuse transmission render correctly (std.prism.013, 022), but
  leaves and grass stay static and each instance costs a classic draw, so fields of grass and
  forests exceed the draw budget.
- Next: procedural wind deformation of vegetation materials (trunk sway, branch and leaf
  flutter from vertex weights) in the deformation passes, with motion vectors for the temporal
  passes; GPU-placed grass instances from terrain density maps, culled and drawn indirectly.
- Done when: a forest scene with a grass field moves in the wind without temporal smearing,
  shadows and global illumination follow the motion, and the instance count does not raise the
  CPU frame cost.
- Related: std.prism.012, std.prism.025, std.prism.051

### std.prism.055 — Shape lights with photometric profiles and projected textures

- Evidence: punctual lights follow the glTF range window and spot cone, and area lights use LTC,
  but architectural and product scenes describe real fixtures by IES or EULUMDAT profiles, and
  games project patterns through light cookies.
- Next: import IES and EULUMDAT files into a profile atlas sampled by direction in the light
  shader, the volumetric fog and the traced light; add a projected texture to spot and
  directional lights, sampled with the shadow view's projection.
- Done when: a fixture rendered with a manufacturer's IES profile matches an offline render of
  the same profile within the benchmark thresholds, and a cookie shapes the light on surfaces and
  in the fog alike.
- Related: std.prism.022, std.prism.032

### std.prism.056 — Reflect the scene through placed probes on devices without ray queries

- Evidence: glossy reflections come from the screen and from traced rays. Without ray queries
  (std.prism.037), off-screen objects reflect only the environment, and interiors show the sky
  in their mirrors and floors.
- Next: capture local reflection probes placed by nodes (std.prism.025) as prefiltered cube
  maps, relit over frames from the G-buffer of their faces, with parallax correction against
  their boxes; blend them by influence volume under the screen reflections and use them as the
  fallback where traced rays are disabled.
- Done when: Sponza with ray queries turned off reflects its arcades in the floor and the glass
  instead of the sky, within an agreed error of the traced reflections.
- Related: std.prism.023, std.prism.025, std.prism.037

### std.prism.057 — Recover from device loss and locate GPU faults

- Evidence: a GPU hang, a driver reset or a removed device ends the Vulkan device with no record
  of the pass or draw that faulted, and the view cannot continue.
- Evidence: on Windows Release at `3758a2402c`, the Bistro exterior loses the Intel Arc device
  (`32.0.101.9261`, `LiveKernelEvent 141`). A copy with corrected Draco accessor counts still
  loses the device, including with CPU readback instead of shared Vulkan/OpenGL frames. Disabling
  software rasterization alone or mesh shaders alone also reproduces the failure. Disabling the
  visibility buffer alone completed one 60-second run with 752 frames. The submission reporting
  the loss does not identify which visibility pass stalled.
- Evidence: on Windows Release at `f28626b316`, the corrected Bistro completed 65 seconds and
  1,051 frames with shadows disabled and the visibility buffer enabled. Disabling GPU shadow
  culling, GPU instance culling or transient allocation aliasing individually still reproduced the
  failure. The earlier bisect and cascade-only reproduction are recorded in `22dbff4e63`.
- Fixed a separate synchronization hazard reported by Vulkan validation: cluster traversal and
  late occlusion traversal wrote the same readback buffer without a transfer write dependency.
  Both passes now declare the feedback buffer to the render graph. The three Vulkan tests in
  `clusterocclusion.swg` passed with synchronization validation enabled. The Bistro still lost the
  device after the fix, with no further feedback-buffer hazard reported.
- Evidence: a diagnostic build submitting and waiting for each pass separately first received
  device loss when submitting `lit scene copy`. The error occurred at submission, before that pass
  could be waited on. Disabling both screen-space lighting and volumetric fog removed that pass
  from the frame profile and still reproduced `LiveKernelEvent 141` after 14.5 seconds. The
  Windows Release Vulkan test `visibilityraster.swg:487` also reproduced
  `VK_ERROR_DEVICE_LOST` on its generated masked cards, with no synchronization warning. A rerun
  with per-draw logging passed all five tests. Whether the two reproductions have the same cause
  remains open.
- Evidence: a diagnostic build forced `PRISM_NO_SHADOW_MAPS` only in the visibility resolve
  permutation, leaving the shadow passes active. The corrected Bistro rendered 891 frames over
  110 seconds without device loss. Frames still sometimes exceeded one second on the GPU. This
  narrows the search to the resolve's shadow sampling or the change in GPU scheduling its cost
  entails. The diagnostic build is not a rendering fix.
- The visibility resolve now reads the four shadow atlas texels at mip zero and applies the
  original depth comparisons and filter weights. The original Bistro ran for 600 seconds from
  its first ready frame on Windows Release with the same Intel Arc driver, shadows enabled,
  59 camera orbits and 11,070 completed frames. Its 285 mesh cook failures remained visible.
  With the Draco accessor counts repaired the Bistro completed 2,087 frames in 150 seconds
  with zero mesh cook failures. The five Vulkan forward/visibility comparisons in
  `visibilitybuffer.swg` passed on Windows Release.
- Evidence: on Windows Vulkan Release, the RTX 4050 Laptop GPU (555.99) also loses the device
  during a 1869 × 1100 Sponza camera run with extra scene lights. It happens with virtual shadows
  and with cascades, before and after the gather-cache queue fix. The corresponding 640 × 376
  captures complete. The NVIDIA event log records `nvlddmkm` event 153. The failing submission
  contains several passes, so the responsible GPU work remains unidentified.
- The device-loss logs had recorded a completed timeline at the maximum 64-bit value while the
  queue had submitted fewer than 400 signals. Graphics queue timelines now retain their last
  known completion when a query returns a value greater than the last submitted signal. The
  retirement regression checks both the impossible success value and the subsequent device-loss
  error.
- Next: retest the Sponza camera now that rejected visibility fragments exit before shading.
  Use `VK_AMD_buffer_marker` or `VK_NV_device_diagnostic_checkpoints` where available to report
  the last completed pass on `VK_ERROR_DEVICE_LOST`. Recreate the device and re-upload the scene
  from the render world and the cook cache without restarting the host.
- Done when: a deliberately hung test pass is named in the report, and Swag Scope shows the
  scene again after the device is recreated.
- Related: std.prism.026

### std.prism.058 — Pace frames and bound the latency from input to display

- Evidence: frames are timed by the GPU passes they contain (std.prism.026), but the interval
  at which they reach the display and the delay between input and the frame that shows it are
  not measured or controlled, which decides whether interaction feels smooth.
- Evidence: a frame is one `Core.Threading.TaskGraph`. With a completion, frame N + 1 updates
  its world, culls, prepares its draws, uploads its deformation and material tables and places
  its traced scene while frame N records and submits, then records while the GPU runs N. On
  lavapipe the overlap does not show in the frame rate: the frames are GPU-bound (the passes of
  the animated fox take 17 ms at 64x64 against under 0.5 ms of CPU jobs, those of a 16 384-cube
  grid 177 to 200 ms against about 10 ms), and a `Prism.View` overlaps only when a request
  already waits as the frame before ends.
- Next: on a GPU that runs beside the CPU, compare the frame rate and the CPU and GPU timelines
  of the fox and the cube grid with frames overlapping and drawn one after the other. Measure
  the present-to-display interval and the input-to-photon latency through
  `VK_KHR_present_id` and `VK_KHR_present_wait` where available, select the present mode
  (FIFO, mailbox, immediate) and the number of frames in flight per use, and start CPU work for a
  frame as late as the measured GPU time allows.
- Done when: a camera moving at constant speed shows even frame intervals under load, and the
  measured input latency is reported and lower than with the default queue depth.
- Related: std.prism.026, std.prism.034

### std.prism.059 — Render stereo views for XR headsets

- Evidence: `Prism.View` renders one camera per target, while headsets need two views per frame
  with their own projections, at a fixed refresh rate.
- Next: render both eyes in one pass through `VK_KHR_multiview`, share culling, shadows and
  probe updates between them, and present to an OpenXR swapchain with its predicted poses;
  keep the temporal passes and the upscaler per eye.
- Done when: a glTF scene displays in an OpenXR runtime at the headset's refresh rate without
  dropped frames on a mid-range GPU, with the shared passes recorded once.
- Related: std.prism.034, std.prism.058

### std.prism.060 — Extend materials with custom shader code

- Evidence: every material is a glTF material evaluated by Prism's built-in material functions,
  so an application cannot add a procedural surface, an animated effect or a custom lighting
  response without changing the module.
- Next: let a material carry a shader fragment that overrides the inputs of the material
  functions (base color, normal, roughness, emission, opacity, deformation), compiled as a
  permutation through the cook cache (std.prism.021), reloaded when its source changes, and
  evaluated in the forward, shadow, prepass and traced material passes alike.
- Done when: a test material defined by a fragment renders identically in the raster and traced
  passes, and editing its source updates the running view without a hitch.
- Related: std.prism.020, std.prism.021, std.prism.023

### std.prism.061 — Render a path-traced reference inside Prism

- Evidence: global illumination is judged against Mitsuba renders of pinned rigs
  (std.prism.018), which requires a conversion per scene and cannot judge an arbitrary view in
  Swag Scope.
- Evidence: a throwaway version in place of `restir.comp` traced two paths per pixel and frame with
  light sampling, `traceEvaluate` and a depth of 12. On Cove after 200 frames its error against
  Cycles was 6.02 codes, mostly noise, and 1.38 after a 17-pixel blur, with a bias of +0.70. The
  traced scene and its material functions are therefore close enough to judge the real-time
  light. It lacked thin glass and diffuse transmission.
- Next: add a progressive path tracer over the traced scene (`RayScene`) that uses the same
  material and light functions as the raster passes and accumulates while the camera rests,
  selectable as a view mode and from `prismbench`.
- Done when: Sponza's path-traced view converges within the benchmark thresholds of the Mitsuba
  reference, and Swag Scope can switch any view between real-time and path-traced rendering.
- Related: std.prism.018, std.prism.023, std.prism.036

### std.prism.062 — Run Prism on macOS through MoltenVK

- Evidence: Vulkan is the only backend, and macOS exposes Metal only. std.prism.030 lists
  MoltenVK through the portability enumeration extension, but no target owns the port.
- Next: open the device through MoltenVK with `VK_KHR_portability_enumeration` and
  `VK_KHR_portability_subset`, gate the features it lacks (ray queries, some descriptor indexing
  limits) through the existing device features, and present to a Metal layer.
- Done when: the showcase scenes render on macOS on Apple silicon with zero validation messages,
  and the features MoltenVK lacks fall back as on other devices without them.
- Related: std.prism.030, std.prism.037

### std.prism.063 — Find the intermittent crash of the parallel culling stress test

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

### std.prism.064 — Settle the temporal noise left by the high preset

- Reproduction: the [quality regression map](../bench/render-benchmark/reports/quality-replay.md)
  links the original boards, commits, fixed inputs, camera paths and remaining checks
  for 064–081. Compare the candidate with the previous Prism image and with Cycles.
  Keep the archived controls unchanged when isolating a temporal difference.
- Evidence: after the noise reduction of the anti-aliasing, its thin-feature locks, the
  screen-space denoiser and the probe bootstrap, still frames of the Khronos sphere grid keep a
  speckle of the half-resolution ambient occlusion on the far sides of the spheres, and objects
  seen through the glass of the vitrine scene still flicker on 0.3% of the pixels.
- Evidence: the speckle comes from the box clamp of `temporal.comp` at rest. When the two slices
  of every half-resolution texel of a three by three neighborhood miss a nearby occluder in the
  same frame, the neighborhood shows no deviation and clamps a converged visibility back to one,
  which then decays over many frames. Without the clamp at rest, the debug view of the occlusion
  flickers on 2.2% of the pixels instead of 8.7%; relaxing the clamp would make the occlusion and
  the traced shadow, which share the denoiser, trail behind moving objects.
- Evidence: `gtao.comp` drew its step offsets from a white hash of the texel, so whole
  neighborhoods could miss an occluder in the same frame. Slice angles and step offsets now come
  from one R2 sequence indexed along a 64 by 64 Hilbert curve and advanced each frame, as in
  XeGTAO: the debug view of the occlusion flickers on 6.5% of the pixels instead of 8.7%, and the
  final image of the sphere grid on 0.08% instead of 0.11%, with the same converged mean; Sponza
  is unchanged. Measured and rejected: ten steps instead of six (7.1%, more steps find the
  occluder more irregularly), a step offset decorrelated per slice (6.6%), and a thickness
  heuristic on the falloff (no change, the occluders lie within the radius). Four slices reach
  4.7% and three 5.7%, at twice and one and a half times the cost of the search.
- Evidence: `temporal.comp` now clamps a still visibility history to the box of the frame only
  when it already left the box the frame before, a state kept beside the history length of the
  visibility signals. The debug view of the occlusion flickers on 3.2% of the pixels instead of
  6.5%, and the sphere grid on 0.07%; a cube removed from a floor leaves its contact occlusion
  one frame longer, then fades as before. Holding two frames reached 2.5% but delays the traced
  shadow of a moving caster by two frames. Shortening the history instead of clamping reached
  5.0% and left the contact line for three frames.
- Evidence: after a removed occluder, the faint visibility left inside the box of the frame, between
  its low bound and the mean minus the clip deviations, fades over ten frames, before and after.
- Evidence: behind the vitrine glass, the reactive mask of `taa.comp` took the largest change of a
  texel of the neighborhood; refracted edges seen through a still transmission glass differ from
  the opaque texel behind them by what the jitter shows of them, so the mask flickered on 7 to 10%
  of the glass pixels each frame as if the glass moved, and reset their history. It now compares
  the mean colors of the neighborhood: 0.13% of the pixels flicker instead of 0.35%, and a box
  moving over thin bars still leaves no trail. A range test against the previous mask of the three
  by three neighborhood reached 0.20% but let the box arrive with its old history.
- Evidence: the anti-aliasing and the upscaler reprojected the background through a point on the
  far plane rebuilt with the inverse of the jittered transform; its rounding gave a still view a
  motion of 0.01 to 0.05 texel over most of the sky, in rings. They now reproject the direction of
  the view ray, and a still sky has no motion.
- Evidence: the plume beside the candle holder of the vitrine came from the screen-space diffuse
  light, not from the glass: rays from the wall that hit the holder in front of it give a coverage
  whose rectification fired nearly every frame. The resolve reuses the rays of neighboring texels,
  so one frame's neighborhood deviates less than the frame's noise, and each clipping cut the
  history length. A still texel of the diffuse light now also lets its history stay within the
  noise measured over its frames (the mean distance of the history to the frame, over about eight
  frames, kept beside the history length). The plume flickers on 1.1% of its pixels instead of
  6.9%, and Sponza after convergence on 0.13% instead of 0.60%, with the same converged image.
  Measured and rejected: the same for the reflections (fireflies at the plinth of the vitrine
  stayed in the history), a widening capped at twice the deviation of the neighborhood (2.4%), and
  no hit-distance weight in the neighborhood (no change).
- Evidence: cf6e63f0 applies the near visibility of the screen-space occlusion to the sky part of
  a probe reflection. On the smooth floor of the vitrine, which reflects a bright sky, the noise of
  the occlusion and of its bent-normal cone at the foot of the plinth now flickers in the
  reflection: 4.8% of a band of pixels along that edge, none before it.
- Evidence: Sponza's travel through the atrium flashed on 0.59% of the settled view after
  aa1340b7 (limit 0.1%; 0.02% before it, bisected). Its last frame left the camera just behind a
  one-sided surface. The focus rays hit its back at 6 to 13 cm, which the raster culls, and
  asked for a near grid at 1.6 cm, five levels finer. The focus now ignores the back of one-sided
  surfaces, as the probe traces do, and measures 0.83 m there.
- Evidence: the travel still fails, now on 3.1%. The near level then changes from 0.5 m to 1 m two
  frames after the stop (wanted 0.83 m against a coarsening threshold of 0.80 m). This is not
  convergence: the view 47 and 247 frames after the stop agrees (no flash), and the first frame
  after the stop differs from both on 2.8%. Converged lighting differs between the two pitches.
  Freezing the level after the first placement gives 0.017%.
- Courtyard exposes visible bands under camera translation. Pan the authored camera in
  `courtyard-porch.glb` 5.98 m along -X over 36 frames with Scope's overcast sky and High
  preset. At 854 × 560 the image at the stop differs from the same pose 108 frames later by
  22.54 mean RGB codes with auto exposure, 2.81 with fixed exposure, and 2.78 with fixed
  exposure and screen-space effects off. A Scope MCP round trip between X = -5.98 and +5.98
  at eye Y = 1.45, Z = -2.5 reproduces the local fluctuations at fixed exposure. The pitches
  stay at 0.5, 1.5 and 4 m. Holding the three origins while continuing to update the probes
  reduces the first-frame error at the return. Check larger moves that exceed the history
  retained outside the active grids, and moves that actually change the pitch.
- Evidence: in Scope at 1320 × 840, move the eye from (-5.35, 1.65, -6.25) to
  (-5.35, 1.65, -3.4) over 12 s with yaw 70° to 77° and back, and pitch -5° to -3°
  and back. The plaster between the red panels darkens as the camera moves. Keeping
  visibility moments valid for relocated corner probes and normalizing toward clearly
  visible probes reduces false occlusion. At fixed exposure, raising High from 64 to
  128 rays per probe cuts local dark excursions over four luma codes from 1.48% to
  0.57% with the visibility fixes applied. With the full change and default High,
  the two Swag Capture replays measure 2.03% to 1.06% over the moving wall after image
  registration and removal of the global brightness shift. Some patches still move.
- On the slow wall path the strongest remaining darkening coincides with the finest grid
  shrinking from 0.5 m to 0.25 m at about five seconds. The visible span still needs about
  0.32 m at that pose. Only refine when the smaller grid can cover the measured span.
  At grazing angles even the open parts of that wall picked up GTAO noise from integrating
  the whole hemisphere with two rotating slices. Integrate the blocked part against the
  exact open hemisphere to preserve the open visibility and bent normal.
- Evidence: on the same slow Porch replay, camera-centered fixed grids at 0.5, 1 and
  2 m keep their probe history but leave a dark band along the ceiling. At 0.75, 1.5
  and 3 m the band disappears and fewer wall pixels darken by four luma codes.
  Some patches remain. When comparing scrolling layouts, check the corner coverage
  as well as the temporal error on the wall.
- Next: decide whether a still view may change pitch. The options are rescaling only while the
  view moves, a wider dead band toward coarser pitches, or a crossfade of the near cascade.
- Next: settle that band, as a filtered near visibility for smooth reflections or a visibility
  the probe reflection reads from the denoised occlusion only.
- Done when: the per-pixel deviation of sixteen still frames of the sphere grid, the vitrine
  and Sponza after convergence stays below two levels of eight bits on every pixel but edges.

### std.prism.065 — Check small rough-metal reflection differences after the larger lighting gaps

- Next: when revisiting metal reflections, repeat the fixed-camera pairs in the companion
  benchmark's `render-benchmark/reports/silhouettes/report.html` with warm pipelines. Compare
  the painted metal and terrace crops against repeated captures of the same build before
  attributing a visible change to the dominant reflection direction.
- Evidence: mean absolute luma error against Cycles (0–255) changed from 2.892 to 2.932 on
  Clear Coat Car Paint, 8.760 to 8.812 on Bistro terrace and 11.784 to 11.785 on the scooter.
  The rough sphere contour control improved from 19.67 to 15.36. The report includes the
  source fixtures, camera settings and the 15% outer ring used for that control.
- Done when: repeated captures show no reproducible visible loss, or the affected highlights
  match Cycles more closely without losing the rough sphere contours.

### std.prism.066 — Reduce residual light in the vestibule after returning from outside

- Control: the two continuous 401-frame paths in the [replay protocol](../bench/render-benchmark/reports/quality-replay.md)
  differ by 0.36 and 1.55 RGB units out of 255 between settled stops in Vestibule
  and Atrium. Examine the moving frames as well. A small end-to-end difference
  cannot exclude a flash during a probe grid transition.
- Next: in the companion benchmark's `render-benchmark/reports/night/report.html`, compare
  frames 48 and 400 with probe coverage and irradiance displayed at the inner door. Separate
  the light stored by the middle cascade from the contribution of the newly positioned grid.
- Evidence: on the same 16 m walk, the vestibule at rest after the return has a mean absolute
  RGB error against Cycles of 2.38 with automatic placement and 1.56 at a fixed meter
  (0–255, images reduced to 240 × 180). The gallery improves from 4.56 to 4.24 on the way out.
  The separate `render-benchmark/reports/courtyard/report.html` compares three stationary
  960 × 720 views. Widening the intermediate grid and tracking the visible receivers
  restored indirect light along the arcades. Error fell from 7.33 to 3.41 in the court,
  9.12 to 4.99 under the pergola and 5.27 to 5.04 inside. The distant columns still
  lose light in the last view. On the original walk's stationary controls, the gallery
  moved from 4.08 to 4.53 and the vestibule from 1.18 to 1.21. Terrace error fell from
  4.72 to 4.66. Check these transitions in motion as well.
  Two 401-frame round trips exposed a separate sky flash on startup. Merging
  the first measured occlusion into the environment fallback reduced the largest
  frame-to-frame change in mean RGB from 48.89 to 2.35 in the vestibule and 38.97
  to 5.72 at the entrance to the court. See `render-benchmark/reports/startup/report.html`.
  The fourth frame of the sealed light well test dropped from 102.97 to 1.29 green
  while the settled value stayed at 0.12. Small bright patches remain where no probe
  has reported yet. The exterior terrace's first twelve frames averaged 5.33 error
  against Cycles, up from 5.15. After the return to the vestibule, error rose from
  1.24 to 1.26 and the initial settled view improved from 1.14 to 1.10.
- Done when: the return no longer brightens the vestibule compared with the initial view,
  while the gallery and the chessboard on the 20 m floor retain their indirect light.

### std.prism.067 — Check the remaining sky tint on exposed silk folds

- Next: compare the top folds of Specular Silk Pouf under Cannon Exterior in the companion
  benchmark's `render-benchmark/reports/fabric/report.html`. Check the Charlie filter against
  the receiving hemisphere before changing its visibility for open surfaces.
- Evidence: on foreground pixels the mean absolute RGB error against Cycles goes from 6.06
  to 6.08 (0–255) outdoors, while the side-window scene improves from 3.27 to 2.42.
- Done when: repeated views agree within render noise outdoors and the cloth still darkens
  with the window sealed.

### std.prism.068 — Match the decorated porcelain under diffuse transmission

- Next: compare rear probe visibility at the rim and the decorated wall across the three
  teacup views. Check transitions between the two finest grids.
- Evidence: `render-benchmark/reports/porcelain/report.html` reconstructs the missing Cycles
  lobe with both packed alpha maps and approximate Fresnel. Reducing the rear visibility
  offset lowered object RGB mean absolute error from 34.43 to 20.80 out of 255 in the
  three-quarter view but left a bright rim and interior patches. The experiment was reverted. The
  controlled paper panels in `render-benchmark/reports/paper/report.html` use explicit Cycles
  translucent nodes. Unreal 5.9 reports that its importer ignores the extension.
- Done when: both renderers use the same transmission maps and the remaining difference in
  contrast is explained or corrected without darkening backlit paper beside a front occluder.

### std.prism.069 — Recover the exit direction of curved glass

- Next: compare the second interface of the USD shader ball with the direction inside
  the volume. Check thickness-map attenuation separately from the lighting at the exit.
- Evidence: in `render-benchmark/reports/glass-exits/report.html`, lighting bent rays over
  a solid background reduces foreground RGB mean absolute error against Cycles from 15.76
  to 9.75 on amber and 36.00 to 30.87 on the candle holder. The shader ball edges brighten
  too much (40.84 to 42.56 out of 255). Sunglasses change from 36.12 to 36.20 and retain a
  separate iridescence hue discrepancy. Their coated lenses have no volume thickness.
- Clear shells: `render-benchmark/reports/olive-dish/report.html` compares the Wayfair
  dish at three angles. Passing probe rays straight through the nearest fully transmitting
  nonabsorbing shell with two Fresnel losses reduces foreground error from 41.06 to
  34.34, 26.58 to 21.00 and 41.82 to 36.02. The four glass controls were byte-identical
  before and after this change. The rim still looks uniformly gold and the lid reflection
  lacks detail. Check the masked leaf layer and the normal map separately. Probe rays
  now retain two clear layers (std.prism.078) and still omit caustics.
- Evidence: `RayScene.place` creates one traced instance per primitive, and `traceGlassExit`
  requires the exit to have the entry hit's exact instance index. Splitting a watertight shell
  into two primitives can therefore turn a valid exit into the screen-space fallback even with
  identical materials. Compare the same shell in one primitive and with its rear faces grouped
  separately, and check which ray hit supplies the exit.
- Done when: both the base and silhouette of the ball approach Cycles without losing the
  amber improvement or showing sky through a wall.

### std.prism.070 — Make the rear glass refresh match a complete copy on Intel Arc

- Next: capture each mip before the foreground pane draws. Compare the first modified
  level and its synchronization against a complete copy on the same frame.
- Evidence: `integration/transmission.swg` compares a 131 × 127 view of an offset rear
  pane behind rough glass. The equality check failed before the backdrop change and
  again after it. Two instrumented runs differed at 332 and 556 pixels, with green errors
  up to 108 out of 255. A full compute dispatch passed once. Expanding just the base level
  or just the mip chain did not fix the comparison. Keep the existing equality assertion.
- Done when: repeated runs on Intel Arc match the full copy byte for byte with the
  regional dispatch enabled on odd-sized targets.

### std.prism.071 — Check grazing light at the junction of the roof and the side walls

- Next: compare the visibility moments of probes beside the upper ends of the columns
  with the ray distances to the roof. Check both wall normals at the same corner.
- Courtyard side arcade: use `courtyard-porch.glb` with the eye at (-6.25, 1.5, 8.5), looking
  down -Z at a vertical field of view of 58 degrees. With Scope's overcast sky, probe shadows
  at the nearest pillar bases are softer than in Cycles. At 760 × 500 with PBR Neutral and
  fixed exposure, mean RGB error in the floor patch (300, 306) to (416, 350) is 9.72 out of
  255. Compare the probe diffuse contribution and screen occlusion separately in this patch.
  At the opposite arcade, Scope's authored camera translated 5.98 m along +X shows a broad
  dark band at the wall and ceiling joint with a fixed 1 m probe pitch. It persists after
  three seconds at rest and disappears with automatic spacing in the same 1706 × 1121
  viewport. When Scope opens the scene at a fixed pitch and then resets the view to Auto,
  the bands can persist across the floor, wall and ceiling. The upload had skipped the
  scene bounds needed by the adaptive middle cascade. The renderer now retains those
  bounds when probe lighting is enabled, regardless of the initial pitch. The Vulkan
  Courtyard test checks that the reset can select a 1.5 m middle cascade instead of 1 m.
  At 1320 × 840 on Intel Arc, the floor patch in that band rose from below 1 to 75–78
  luma codes out of 255 after 95 frames for a direct move, a 36-step pan and a detour.
  With the scene already loaded in Auto, the same settled poses changed by at most
  1.6 mean absolute RGB codes. The direct arrival can still differ transiently.
  At eye (-5.98, 1.45, -2.5) with the same heading and field of view, a narrow black band
  remains where the floor meets the back wall after reopening Scope in Auto. Disabling
  the screen-space passes leaves it visible. Disabling probe GI removes it. At the
  1.5 m pitch, the depth filter mixes near-floor rays with rays that reach the wall. The
  visibility variance now allows that spread for probes well in front of the receiver and
  nearly normal to it. The limit at grazing angles and the default bias stay the same.
  In a matched Scope GPU capture, the share of near-black pixels in the seam goes from
  81% to 5%. The sealed-room and beam-edge controls retain their probe shadows.
- Evidence: at 1317 × 629, import the unmodified Courtyard GLB into Unreal 5.9 and use
  Scope's overcast sky with fixed exposure in both engines. Compare from eye X = ±5.98,
  Y = 1.45, Z = -2.5, down -Z at a vertical field of view of 58 degrees. Lumen gives the
  floor a smoother gradient under the columns in both its hardware and software modes.
  Disabling Prism's screen-space occlusion removes part of the ceiling halo. With all
  screen effects off, the floor and the foot of the back wall still show local darkening
  absent from Lumen's capture with its GI screen traces off. Raising probe bias from
  0.30 to 0.45 creates a new dark patch at the near bench and cannot serve as a fix.
  At rest with the cascades drawn separately, the dark streak across the floor beside
  the large pillar follows the fine grid's edge. The two grids estimate different
  irradiance there. Widening the fine grid's handoff reduces the streak. For the
  remaining dark spots at the wall and floor junction, compare each grid's visibility
  to the ray distances independently of the blend.
- Evidence: `render-benchmark/reports/light-well/report.html` compares the same room under
  three roofs. Fading probes behind the receiver reduced full-image RGB mean absolute
  error against Cycles from 9.42 to 5.08 with an opening, 9.00 to 4.69 with slats and
  8.08 to 2.63 out of 255 with a solid roof. A faint band remains at the top corners.
  The opaque paper lattice control moved from 0.47 to 0.48. The two translucent controls,
  silk room, chair and leather sofa all moved closer to Cycles.
  Limiting depth variance subsequently lowered the three room errors to 4.35, 3.85 and
  1.72. The sealed room still has isolated bright corners. The lattice improved to 0.30,
  while the side-lit silk control moved from 2.27 to 2.34.
    In `render-benchmark/reports/sky-visibility/report.html`, giving sky misses one
    eighth of the weight of measured distances brought these errors to 3.54, 2.94 and
    0.44. Under the Forge skylight with traced reflections the polished, satin and
    matte views moved from 4.62, 4.71 and 5.29 to 3.42, 3.24 and 3.92. A thin blue
    line remains in the sealed room and the slats look too dark. The chair moved
    from 1.75 to 1.83, silk from 2.34 to 2.37, gallery from 4.05 to 4.08, terrace
    from 4.70 to 4.72 and lanterns from 4.13 to 4.14. The three emissive salon views
    were unchanged to two decimals. Subtracting half a standard deviation from all
    depths raised the vertical strip error to 16.41 and produced dark wedges.
- Done when: the sealed room remains dark under the exterior HDRI at the ceiling and
  along both side walls without losing indirect lighting through the open roof.

### std.prism.072 — Keep indirect light consistent on beams at different scene scales

- Next: isolate the extra blue light under the ceiling in the 1.2 m and 12 m depots.
  Inspect visibility across the thin beams and the bright patch near the right crate
  in the 120 m hall. Check the transition while the outer grid changes scale.
- Evidence: `render-benchmark/reports/depot/report.html` uses identical framing and an
  exterior HDRI for a uniformly scaled scene. Expanding the last cascade lowered the
  120 m view's full-frame RGB mean absolute error against Cycles from 65.88 to 3.23
  out of 255. The two smaller images stayed byte-identical at 6.42 and 5.63 respectively.
  In `render-benchmark/reports/beam-visibility/report.html`, storing the distance moments
  in cell units and bounding their variance reduced these to 2.49 and 3.60. The hangar
  moved from 3.233 to 3.234. A thin blue edge remains beneath the middle beam.
- Done when: all three views show comparable indirect light below the roof and the
  far wall remains shaded as the camera moves between near and distant surfaces.

### std.prism.073 — Spread light from concealed strips across the room

- Next: compare energy on the center table and back wall under the salon cove lights.
  Separate probe relocation beside the narrow recess from subsequent diffuse bounces.
- Evidence: `render-benchmark/reports/salon/report.html` compares the same room and camera
  under three pairs of emissive materials without an environment. Retaining a scene-scale
  camera grid for emitters restored the missing ceiling light. Against Cycles, full-image
  RGB mean absolute error dropped from 32.19 to 18.08 for the cove, 23.76 to 15.07 for
  vertical strips and 6.01 to 5.60 for panels. The middle of the room remains too dark.
  Applying the same spacing to scenes without emitters raised the paper screen error
  from 5.15 to 6.83, so these scenes keep their previous spacing.
  In `render-benchmark/reports/salon-bounce/report.html`, linear irradiance interpolation
  during probe tracing for mesh lights lowered the cove error to 14.84 and the strip
  error to 14.63. Panel error rose to 5.66. Keep square-root filtering for display and
  sky-only scenes. Using linear interpolation everywhere raised the sealed light well
  error from 1.72 to 2.17. A second cosine ray reduced cove error to 11.97 but left
  visible noise on the floor and walls and added a traversal per diffuse hit.
- Done when: both colors reach the table without brightening the ceiling panels or
  changing the lighting of the three paper controls.

### std.prism.074 — Recover scene intersections with hardware reflections on Intel Arc

- Next: compare the corrected hardware and software paths on the three Forge fixtures.
  Recheck on driver 101.8860 before removing its device exclusion.
- Evidence: `render-benchmark/reports/forge/report.html` compares the same 48 frames
  with traced reflections enabled. On Intel Arc the hardware path lights the interior
  as though the walls were missing. Forcing opaque hits, all mask bits and a 1000 m
  limit did not change the polished view. A diagnostic build walking the software
  BVH in the same shaders restored the colored wall reflections. RGB mean absolute
  error against Cycles fell from 75.04 to 4.62 for polished metal, 76.42 to 4.71
  for satin and 71.64 to 5.29 for matte. With traced reflections off the original
  errors were 7.85, 6.78 and 4.98. The software experiment still shows bright seams
  under the roof and noise on satin.
- On Intel 8086:7D55 with driver 101.9261, `SHADER_STORAGE_WRITE` left the triangle
  readback one submission behind. With `SHADER_WRITE` the readback saw the current
  result, exposing a second failure. A standalone Vulkan query hit with the same
  top level at array slot zero and missed at slot one. Prism's traced passes now
  use the top-level device address, which passes the triangle and update test.
  Driver 101.8860 still takes the software path until verified. The low-level
  acceleration-structure descriptor array still needs coverage across array slots.
- The software BVH covers film coverage and glass exits when ray queries are unavailable.
  `render-benchmark/reports/forge-arc/report.html` reproduces the software results on
  the shipping path. At 960 × 720, GPU medians were 14.83, 16.37 and 13.02 ms versus
  7.87, 8.31 and 8.02 ms with screen-space reflections alone.
- Done when: hardware traversal preserves the room shadows and reflected panels on
  all three fixtures and agrees with software on the first hit of controlled rays.

### std.prism.075 — Recover the ceiling bounce above a suspended panel

- Next: compare irradiance in the narrow gap between the bulb and the ceiling against
  the room grid. Check the floor for uneven light and distant shadows for depth precision.
- Evidence: in `render-benchmark/reports/workshop/report.html`, a 36 cd point source at
  unit exposure reached 384 m. Its near plane at 0.768 m excluded both the panel and the
  partition. Limiting the near plane to 1 cm lowered mean RGB error against Cycles from
  24.05 to 14.04 above the panel and 24.95 to 5.04 behind the partition. The open lamp
  stayed at 4.59. The ceiling remains too dark near the side walls. In the separate
  `render-benchmark/reports/studio/report.html` daylight controls the errors are 1.59,
  1.21 and 0.61 as the window narrows. With the slit, the mean is still 0.73 versus 0.32.
  Linear interpolation during local-light bounces improved the panel from 14.04 to
  10.17 but raised the partition error from 5.04 to 9.26. Keep the existing interpolation.
- Done when: ceiling bounce improves without adding a direct shadow on the floor,
  increasing the light behind the partition or washing out the daylight controls.

### std.prism.076 — Remove the bright edge above the inclined reflector

- Next: check the ceiling seam in the dark control first. Separate probe visibility
  at the wall junction from screen-space reflections on the ceiling and the mirror.
- Evidence: `render-benchmark/reports/periscope/report.html` compares a 45-degree
  reflector under a skylight. One shadow ray toward the reflected sky at polished
  metallic hits lowered mean RGB error against Cycles from 12.82 to 7.23 on silver
  and 11.39 to 6.43 on copper. The polished forge improved from 6.79 to 5.78.
  The black panel, satin and matte controls were byte-identical across the change.
  The mirror image still shows bands and the bright lines at both sides of the
  ceiling persist in the black control.
- Mesh light: `render-benchmark/reports/arcade/report.html` isolates the same
  effect without a sky. Gathering emission at the first reflected hit lowered
  mean RGB error from 18.18 to 11.97 on silver and 15.59 to 10.40 on gold.
  The black panel stayed at 7.37. The ceiling blue channel measured 93, 57 and
  48 respectively in the Vulkan test. The sculptures remain too bright, and
  the reflected segment initially missed diffuse light from non-emissive walls.
- Spotlights: `render-benchmark/reports/uplink/report.html` replaces the emitters
  with two matte strips illuminated by ten upward spots. Shading the reflected
  hit with shadowed punctual lights reduced error from 23.80 to 13.09 on silver
  and 19.05 to 9.90 on gold. The black panel stayed at 7.66. The ceiling blue
  channel measured 66, 37 and 31 in the Vulkan test. The floor is still dark.
- Recessed strips: `render-benchmark/reports/relay/report.html` hides two
  emitters above the trim. Looking up the atlas at the reflected hit only
  lowered error from 28.33 to 26.04 on silver and 26.22 to 24.45 on gold.
  Sampling the mesh emitter there instead reached 15.73 and 14.14. Black
  stayed at 13.86. The walls remain dark and colored patches mark the edge
  of the ceiling. With exposed strips the silver and gold errors rose from
  12.48 to 12.89 and 10.62 to 10.91. Check mixed lighting since the explicit
  mesh sample replaces the entire atlas term at the reflected hit.
  Without emitters, keeping the atlas bounce separate from direct light
  lowered the spotlight cases from 13.09 to 10.81 and 9.90 to 8.31.
- Done when: remove the lines without losing the tinted ceiling or lighting the sealed well.

### std.prism.077 — Round out the contact shadow under the foliage pot

- Next: inspect the floor where the fine grid blends into the camera grid. The angular
  shadow remains with screen-space effects disabled and disappears without probes.
- Evidence: `render-benchmark/reports/foliage/report.html` compares a backlit plant,
  side lighting and daylight. Cycles uses a translucent lobe with the leaf tint map,
  cutout and 0.1 transmission factor. Keeping the camera grid at scene spacing when the
  finest pitch drops to a quarter reduced mean RGB errors from 4.61 to 3.71, 2.91 to
  2.59 and 4.62 to 3.67. The daylight floor crop improved from 11.31 to 9.26.
  The chair, silk and leather rooms improved from 1.83 to 1.26, 2.37 to 1.93 and
  1.50 to 1.34. Switching after the first halving also changed the paper screen
  from 5.16 to 6.83, so the first halving retains the old pitch. Matched builds
  retained all three olive views. Since the earlier glass board their full-frame
  errors have risen from 4.41, 4.18 and 8.24 to 4.61, 4.28 and 8.56.
- Done when: the tabletop darkens smoothly under the pot without a corner pointing
  toward the camera or a dark line where the rear wall meets the floor.

### std.prism.078 — Check the brightness of light transmitted through tinted glazing

- Next: check the corners of the filter shadow under the pendant, where direct
  and indirect light meet. Test multiple raster casters at distinct depths.
- Evidence: `render-benchmark/reports/canopy/report.html` compares the same sky through
  two sheets with unit IOR. Probe rays previously applied only the nearest tint. Keeping
  two layers reduced RGB mean absolute error from 29.11 to 15.44 with amber first and
  27.78 to 15.46 with cyan first. The single-sheet control was byte-identical. Under a
  uniform sky the Vulkan floor sample is (18, 61, 20) in both orders and (79, 66, 22)
  under amber alone. The room remains darker and more saturated than Cycles. The Lumen
  import shows no tint on the floor. Probe rays still ignore layers beyond the second
  and treat one clear volume instance as one layer, including its exit.
- Calibration: in Blender 5.3.1 an isolated Principled interface with unit IOR and
  a white world returned 0.291548 in linear blue for a glTF input of 0.085. It takes
  the square root of the tint. Squaring the input for single sheets restored 0.085
  and the two-pane product (0.06, 0.6003, 0.0816) in both orders. The calibrated
  Cycles board in `render-benchmark/reports/canopy-linear/report.html` retains the
  same Prism captures. Their errors are 4.86 and 4.71. The original board is intact.
- Direct light: `render-benchmark/reports/pendant/report.html` compares a 26 cd bulb
  behind a clear volume. Using both interface losses in the raster shadow filter
  lowered the ruby error from 16.54 to 7.40 and blue from 14.21 to 7.59. The white
  control was byte-identical. For this closed, unit-IOR filter Cycles uses a straight
  transparent shader with a square root per face. The raster map still retains only
  the nearest filtering surface and approximates the angle at the exit by the entry.
- Absorbing glass: `render-benchmark/reports/dyes/report.html` compares the
  same roof at 8 and 24 cm. Using the mesh-space ray length to scale Beer-Lambert
  absorption in the shadow filter and probes lowered mean RGB error from
  27.57 to 3.34 for amber, 23.25 to 3.24 for blue and 26.50 to 2.91 for
  thick amber. The Cycles reference uses transparent boundaries at unit IOR
  and volume absorption from the authored attenuation distance and color.
  The estimate assumes constant thickness and parallel faces. Check curved
  exits and overlapping panes separately. The unglazed slat controls are in
  `render-benchmark/reports/sunroom/report.html`.
- Overlap: `render-benchmark/reports/duo/report.html` compares two absorbing
  panes and a partial overlap. A second depth pass for views with multiple
  filter draws reduced error from 11.52 to 2.28 with amber below blue, from
  11.87 to 2.29 in the opposite order and from 4.86 to 3.43 for the partial
  overlap. The Vulkan test reads (40, 132, 35) in both orders. The two
  nearest filters each compare their depth to the receiver. A single draw
  still stores one layer, and nearly coincident faces can merge within the
  half-float tolerance. Check thin gaps at grazing angles and curved exits.
- Done when: preserve the order-independent floor tint for two raster filters
  without brightening surfaces behind opaque walls or tinting receivers in front.

### std.prism.079 — Preserve small emitter shadows on the floor of the sculpture hall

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

### std.prism.080 — Recover soft light on the foreground pedestals under spot lights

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

### std.prism.081 — Show the lit diffuser on enclosed area lights

- Control: compare ShadeWarm and ShadeBlack with the [fixed-frame replay](../bench/render-benchmark/reports/quality-replay.md).
  Check frames 49–53 in `convergence.csv` before attributing a small difference to a
  lighting change. The opaque control must stay dark as the warm diffuser converges.
- Next: check the faint mottling on the diffuser edges in motion, curved
  sheets and scenes with many overlapping leaves competing for cache slots.
- Evidence: `render-benchmark/reports/shades/report.html` compares four closed
  ceiling boxes with amber, blue and opaque covers. Tracing a cosine-weighted
  segment behind diffuse transmission hits lowered mean RGB error against
  Cycles from 68.06 to 28.15 for amber and 66.81 to 28.93 for blue. The opaque
  control stayed at 0.22. The Vulkan test measured red and blue of 142 and 44
  on the amber floor, 46 and 127 on blue, and below 1 with opaque covers.
  The six paper and open panel controls remained byte-identical.
- Visible covers: `render-benchmark/reports/shades-visible/report.html` reuses
  the transmitted light sampled by the probes on the sheet itself. Eight
  frames of surface samples occupy 256 KiB per volume. Amber fell from 28.15
  to 6.60 and blue from 28.93 to 6.79. The opaque control and eight other
  captures were unchanged. Four frames after moving the left pair of emitters
  outside the room, the red channel measured 56 on the left and 255 on the
  right. A hash collision can discard a sample and leave ordinary probe
  lighting in its place. Check coplanar sheets sharing a transform.
- Done when: both covers glow with their transmitted tint while the floor keeps
  its color, the opaque boxes stay black and the room stays dark with lights off.

### std.prism.082 — Finish the quality levels: techniques that no level enables yet

- Evidence: every level of `RenderSettings.setQuality` enables what a scene or a device can make
  free (fog only where a medium exists, emissive lighting only where a surface emits, the GPU
  culling and light clusters only on a device with compute), `High` and `UltraHigh` add temporal
  anti-aliasing and traced reflections, and `RenderQuality.Reference` turns every history, clock
  and GPU-only path off for tests and captures. Two things still belong to no level. The traced
  sun shadow (std.prism.038) restarts its single ray per pixel on uncovered surfaces, 0.0170
  against the 0.016 limit of the Sponza regression. Dynamic resolution follows the clock, so a
  level that enabled it would make frames depend on the machine. Two costs of an enabled fog
  without a medium remain: the fog pipelines are prepared when the setting is enabled
  (`ScreenSpaceLighting.prepareEffects`), and `fogShadows` plans a single shadow cascade for it
  when the traced sun shadow is on, because neither reads the world's fog volumes. The G-buffer is
  drawn for fog when the screen-space passes are off, for the same reason.
- Next: make `prepareEffects` and the fog shadow planning wait for the first frame that holds a
  medium, then bring the traced sun shadow under the Sponza limit and give it the `High` and
  `UltraHigh` levels.
- Done when: every technique is enabled by a level, or removed.
- Related: std.prism.012, std.prism.023, std.prism.028, std.prism.038

### std.prism.083 — Cook the CPU-device shaders so a golden needs no shaderc

- Evidence: `Prism.CpuDevice` compiles GLSL to SPIR-V through `Vulkan.Shader.Compiler`, which loads
  `libshaderc.so.1` or `shaderc_shared.dll`. A host without it cannot run any CPU golden or
  CPU-device functional test, and the test runner does not probe for it.
- Next: read baked SPIR-V from the existing `bakedShaders` tier (`SWAG_PRISM_SHADERS`) for the
  permutations the goldens draw, check the baked set into the test tree or generate it in a stage
  before the golden pass, and tag every test that still needs the compiler `needs.shaderc`
  (repo.tooling.015).
- Done when: the Prism golden pass passes on a host with neither shaderc nor the Vulkan SDK.
- Related: std.prism.008, repo.tooling.015

### std.prism.084 — Fit the Prism CPU goldens to the repository golden layout

- Evidence: `pixel`, `gui` and the applications name goldens `topic.variant.png` or `.txt` in one
  flat `tests/goldens` folder and keep one `cases/golden/<topic>.swg` per topic. The Prism goldens
  use `cpu/<family>/<name>.png`, `graph/<name>.txt`, test files named both `cpu.<family>.swg` and
  `cpu<family>.swg`, and five near-identical helpers (`cpugolden.<family>.swg`). One helper keeps a
  `#static if #cfg == "release"` branch although a golden test never runs outside Release.
- Next: choose flat dotted names or document the folders as the module convention, name the test
  files one way, merge the helpers into one `GoldenRig` over `renderScene`, remove the
  configuration branch, and describe the golden tests, the reduced BRDF table (std.prism.091) and
  the first-frame cost in `bin/std/modules/prism/tests/README.md` and `tools/README.md`.
- Done when: a reader finds a Prism golden by the same rule as a `gui` golden and the module has
  one golden helper.
- Related: std.prism.085, std.prism.091

### std.prism.085 — Keep the CPU-device functional tests valid and cheap in DevMode

- Evidence: `cpudevice.draw`, `cpudevice.render`, `cpudevice.resources` and `cpudevice.targets`
  carry no tag, so the default `functional` pass runs them in DevMode, where they were never run.
  `cpudevice.render` bakes the studio environment and renders frames through the interpreter, which
  costs seconds in Release.
- Next: run them with `-bc devmode`, measure, keep the cheap behavioral cases in `functional`, and
  tag renders that only prove a golden `golden` or `stress`.
- Done when: the `functional` pass of `prism` stays within its current duration and passes in
  DevMode.
- Related: std.prism.084

### std.prism.086 — Take the CPU-versus-Vulkan oracle out of the default passes

- Evidence: `cpuoracle.swg` and `cpugi.oracle.swg` carry `integration.renderer.vulkan`, which the
  default integration selection runs, and `cpuexplore.swg` (`integration.renderer.cpu`) writes
  scratch PNGs into `tests/goldens/scratch` inside the module tree. A comparison tool should not
  leave files in the sources.
- Next: assert the comparison with `Pixel.Testing.assertRenderersAgree`-style tolerance, or
  write the scratch output outside the tree, and register one capability tag in the integration
  campaign.
- Done when: the integration pass leaves the working tree clean and the oracle has a named campaign.
- Related: std.prism.084

### std.prism.087 — Add the Prism goldens the first set does not cover

- Evidence: no image golden turns on `visibilityBuffer` or `softwareRaster`. Ray queries and
  mesh shaders are not reported by the CPU device, so traced shadows and reflections draw
  nothing. The Draco fixture exists only as a raw `.drc` without a glTF that references it.
  There is no golden of HLOD page residency, no animation graph dump, and local-light shadows
  inside volumetric fog are untested.
  `shade-black` renders entirely black.
- Next: add the missing text and image goldens that the CPU device can draw, build a glTF that
  references the Draco stream, and decide per item whether it waits for std.softgpu.002.
- Done when: every renderer feature that the CPU device reports has an image or graph golden.
- Related: std.softgpu.002

### std.prism.088 — Isolate renderer history between scenes

- Evidence: a `Renderer` keeps probe state and the temporal screen-space and fog histories when
  another scene is uploaded, so a second image on the same renderer differs from the same image on
  a new one. The goldens that depend on history therefore create a renderer per image, and the
  first frame of each renderer bakes the studio environment.
- Next: decide between a documented reset of the histories on upload and a public reset call, and
  add a test that renders scene A then scene B and equals B on a fresh renderer.
- Done when: one renderer renders any sequence of scenes with the output of a fresh renderer.
- Related: std.prism.091

### std.prism.090 — Make cooked mesh pages independent of the program configuration

- Evidence: `MeshPageCook` pack and cluster byte sizes differ between a Release and a DevMode
  build (3,801,896 against 3,802,040 total) while cluster counts and residency steps match.
  The cooker's floating-point results depend on the program configuration, and the cook cache key
  may not.
- Next: find the expressions whose result depends on fused multiply-add (`Swag.mulAdd`) and decide
  whether the cook output must be identical or the key must include the configuration.
- Done when: both configurations cook identical bytes, or a cache cannot mix them.
- Related: compiler.optimization.166, std.softgpu.007

### std.prism.091 — Cover the production BRDF table and studio environment with a golden

- Evidence: the CPU goldens use `RendererOptions.brdfTableSize 64` with 128 samples because the
  default 256 by 256 table with 512 samples takes about a minute on the CPU device, and the studio
  environment bake dominates every first frame. The goldens therefore do not cover the shipped table.
- Next: cook the default BRDF table and the studio environment once, load them as fixtures, or
  speed the passes up (std.softgpu.006), and add one golden at the default size.
- Done when: a golden renders with the default BRDF table.
- Related: std.softgpu.006, std.prism.088

### std.prism.092 — Restore the CPU sky-illumination references

- Evidence: `cpu.gi.sky.swg` fails on Windows Release at 8f3fc4a274. The
  `light-well-blackout` capture differs from its reference on 636 pixels,
  with a maximum channel difference of 169.
- Next: compare the light well on the CPU device and Vulkan before replacing
  the CPU reference.
- Done when: the CPU sky-illumination goldens pass and agree with the
  corresponding Vulkan lighting behavior.
- Related: std.prism.086

### std.prism.098 — Traverse the cluster hierarchies on the GPU in proportion to what is visible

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
  pixels. Since the GPU allocates the pages (std.prism.100), one view draws the casters of each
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
- Related: std.prism.012, std.prism.094, std.prism.100

### std.prism.100 — Shadow the sun through virtual shadow maps fed by the clusters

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
  (`ShadowView.key`, std.prism.098), so the existing caster culling and the cluster cut measure it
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
  three frames. See std.prism.131 for what a slot costs.
- Next: An empty slot still costs its draws (std.prism.131), and the guess is late by the readback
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
- Related: std.prism.012, std.prism.022, std.prism.038, std.prism.098

### std.prism.105 — Carry emitter light through every indirect path

- Evidence: with ReSTIR on (`directMesh`), `probetrace.comp` removes the emission of probe hits
  from the atlas, because ReSTIR lights opaque receivers directly. Other readers of the atlas
  then miss the light that goes from an emitter to a surface and on to the eye:
  - blended surfaces and `volumetricfog.comp` get no direct emitter light, except the near emission
    that a fully metallic blended surface reflects (`transparentvisibility.comp`);
  - glass shows an emitter only in its traced reflections, which already return its emission: do
    not add that part twice.
- Evidence: `probeSecondaryLight` returns before its atlas lookup when the scene has an emitter.
  Its comment says the atlas holds emitter light, which is false in `directMesh` mode. One small
  lamp therefore removes the sky light and all later bounces that reach the second hit, behind
  polished metal and diffuser sheets. The direct light of the sun and the lamps there is kept.
- Evidence: gather hits and reflected hits now sample the emitters (`traceMeshIrradiance`). High,
  960x720, 160 frames, mean RGB error against Cycles: Ribbons 10.65 to 7.92, Salon 6.77 to 5.18,
  HallSmall 4.38 to 3.00, ArcadeDark 6.10 to 5.37, RelayDark 7.58 to 5.32, Cove 7.67 to 7.04. On the
  Arc, the gather pass costs about 0.6 ms more in Cove and Ribbons.
- Evidence: ArcadeGlow and ArcadeGold are too bright, by +7.7 and +5.4 codes. With the gather off, the
  probes alone give the same excess (+7.1 and +5.0), and with the emissive pass off it grows (+11.5
  and +9.1). It lies along the ceiling edges, between the wall strips and on the contacts of the
  boxes, where thin recesses get light that should not reach them.
- Next: keep the atlas lookup in `probeSecondaryLight` under `directMesh`. For fog and transparent
  surfaces, store the emitter part of each probe batch apart and add it only for those readers.
  Give it back the power samples of `probeSampleEmitter`, which `directMesh` turns off: in
  std.prism.079, adding them to the uniform probe rays lowered the error from 19.14 to 6.21 with
  6 cm panels.
- Next: at hits in emissive scenes, interpolate the atlas linearly as `propagateEmission` does for
  the probes. std.prism.073 limits this to hits: everywhere, it raised the sealed well from 1.72
  to 2.17.
- Next: find the cause of the excess of the two arcades in the probes, not in the gather. Compare
  the probe irradiance inside a wall recess with the reference first.
- Done when: the two arcades score under 6, and a lamp lights the fog and a glass pane.
- Related: std.prism.031, std.prism.036, std.prism.073, std.prism.076, std.prism.079, std.prism.106

### std.prism.106 — Count the highlight of an emitter once

- Evidence: by reading, `restir.comp` integrates the diffuse and specular response to an emitter,
  and `forward.frag` adds all of it. A traced reflection that hits the same emitter returns its
  emission again, and a screen reflection reads it from the previous lit image. The error grows
  as roughness falls.
- Next: write the diffuse and specular parts separately from ReSTIR, as two packed RGB values in
  the present 16 bytes per pixel. Scale the specular part by `1 - screen.reflection.a`, taken
  after the `probeShare` fade of `shadeEnvironment`, because the atlas holds no direct emitter
  light.
- Done when: a glossy floor beside a panel matches the reference at roughness 0.1, 0.3 and 0.6
  with traced reflections on and off.
- Related: std.prism.031, std.prism.105

### std.prism.107 — Halve the cost and the noise of direct emissive lighting

- Evidence: the `emissive lighting` pass is the most expensive GI pass on the Arc. At 960x720, packed
  surfaces and reservoirs (96 bytes per pixel with their history, instead of 192) took it from 6.2
  to 4.5 ms in Cove, 7.0 to 5.6 in Ribbons and 6.5 to 4.8 in HallSmall, with the same scores. With
  `emissiveLights` off, frame-to-frame noise falls by 3 to 10 times. Salon, Ribbons, the halls and
  the arcades are the noisiest of 44 scenes.
- Evidence: `restir.comp` traces a camera ray per pixel although the G-buffer holds the camera hit,
  then a candidate ray and a final ray for one pixel in two.
- Evidence: a version without the candidate ray, which cleared a reservoir when its final ray was
  blocked, saved no time and darkened the rooms: Ribbons 7.93 to 8.85, HallSmall 3.00 to 4.11.
- Evidence: the reuse between pixels darkened the rooms. A post and the wall behind it shared their
  samples, and the result went back into the history. Samples are now shared on the same plane
  only, and the history keeps the reservoirs from before the sharing. Mean RGB error: Ribbons
  7.96 to 5.07, Salon 5.23 to 4.42, ArcadeDark 5.32 to 4.64. The change between two still frames
  falls by 14 to 38 %, and the error 80 frames after a camera stop by 8 to 16 %.
- Evidence: dividing by the count of the neighbors that face the light adds nothing to this. Exact
  integration of the diffuse light of each triangle (Heitz et al. 2018) costs about 1 ms in Cove
  and Ribbons and does not lower the error. It is kept only for a triangle whose longest edge
  exceeds the distance to its center, where it removes the grainy rim around the panels of Salon.
- Evidence: a third dispatch averages the light, divided by the reflectance, over 32 frames and 12
  pixels of the same plane. It pays for itself with 4 candidates instead of 8 and one pixel in two
  sampled per frame. Change between two still frames: Salon 0.205 to 0.030, Ribbons 0.153 to 0.036,
  HallSmall 0.084 to 0.024, ArcadeDark 0.108 to 0.027. Error right after a camera stop: Salon 3.56
  to 1.35, Ribbons 3.36 to 1.95, HallSmall 2.12 to 1.03. Mean RGB error: Salon 4.42 to 3.18,
  HallSmall 2.79 to 2.16. ArcadeGlow goes from 9.07 to 9.24 and Cove from 7.18 to 7.26.
- Evidence: lowest time of six alternated runs, before and after the filter: Ribbons 4.94 and 4.55 ms,
  HallSmall 4.42 and 4.48, Cove 4.17 and 5.32. The filter adds 32 bytes per pixel.
- Evidence: the passes `emissive samples`, `emissive shading` and `emissive filter` now have their own
  times: 1.75, 1.34 and 1.16 ms in Cove with 4 candidates. In the first, the camera ray and its
  surface take about 0.8 ms, the candidates of half the pixels 0.6 and the shadow ray 0.1. In the
  filter, the reprojection takes 0.4 ms and the 12 neighbors less than 0.1. With 2 candidates
  the first pass takes 0.3 ms less and the scores move by 0.05 at most. Over the whole effect, Cove
  stays 1 ms above its cost before the filter, and HallSmall 0.3 ms.
- Evidence: tried without gain in the filter: fewer neighbors once the history is long, one pipeline per
  dispatch, and the final light packed in 8 bytes.
- Evidence: what the filter must keep, each found by a defect:
  - the past is bounded by the luminance around the pixel, not by each color. A bound per color loses
    the light that is drawn rarely, and leaves orange and blue grain on the floor of Salon;
  - a pixel without any sample in a frame keeps its past and its count. Counting it as black darkens
    thin shapes;
  - a neighbor counts only if the opposite pixel is in the image too, or the borders darken;
  - the radius follows the height of the image.
- Evidence: the first dispatch now takes the surface of a dielectric from the G-buffer
  (`drawnSurface` in `restir.comp`), four steps of the stored depth nearer; a sky pixel casts no
  ray. Metals, emissive and unlit surfaces, scenes with proxies and frames without a G-buffer of
  three colors keep the camera ray. The three passes go from 4.32 to 3.86 ms in Cove and 4.12 to
  3.75 in Ribbons (lowest of six alternated runs); error and noise of six rooms do not move, and
  no shadow acne shows. An opaque surface behind a blended pane now gets the light: the camera
  ray stopped on the pane.
- Evidence: the three passes still take the most of the lighting in a strip room: samples 1.78,
  shading 1.37, filter 1.24 ms in Cove, against 2.06 for the gather and 3.05 for the forward pass.
- Evidence: keeping the evaluation of the sample a reservoir picks, instead of evaluating it
  again before its shadow ray, is identical and saves nothing measurable (3.92 and 3.97 ms).
- Next, each checked by reading the code and not yet timed:
  - the metals: store their base color, or F0, where the G-buffer has room, and drop the camera
    ray altogether. The later dispatches could then read the G-buffer too, and the record of a
    surface shrink to the depth and normal the next frame compares;
  - the reads of the previous surfaces (`loadReceiver`) take the first 16 bytes of a 32-byte
    record, and the light record is written for the sampled half only: split the first and halve
    the second, about 33 MB less to move a frame;
  - a pixel the checkerboard does not sample runs the candidate path masked. Dispatch the two
    halves apart; the half that draws nothing only merges its past reservoir;
  - `traceTriangleNear` is true over most of Cove, whose strips are boxes 5 m long cut in 12
    triangles: every evaluation pays the closed form. Bounding it by area is not free of bias,
    since one shadow ray then stands for the whole triangle; time it with the test forced false
    before anything else.
- Next: give the light without the reflectance to the forward pass, which would multiply it by that
  of its own material. The textures would stay sharp and the filter would not read the surface
  material. `shadeSurface` must then return the reflectance.
- Done when: the pass costs under 3 ms in Cove at 960x720 on the Arc, the noise of Salon stays below
  0.1 code, and the shadow edges of the halls are no softer.
- Related: std.prism.031, std.prism.038, std.prism.079, std.prism.106

### std.prism.109 — Resolve one reflection signal instead of two

- Evidence: at High, screen-space and traced reflections each have a trace, a resolve and a history.
  The screen trace accepts roughness up to 0.6, but the composition ignores it above 0.4 as soon
  as a traced ray exists. `tracedreflections.trace.comp` shades a hit with shadow rays and probe
  lookups before testing whether the screen already shows it. std.prism.023 records that
  `screenRoughness` 0, 0.4 and 0.6 differ by at most 0.002 in indirect error, but on Sponza only,
  whose surfaces are too rough for screen hits to cover a traced lobe. It kept 0.4 for glossier
  scenes, so this figure does not show that the screen trace is useless.
- Next: measure traced reflections alone on the arcades, the relays and Sponza, then on a streamed
  scene and an animated character. Rays meet a streamed mesh through its coarse proxy, so
  std.prism.024 keeps the screen reflection on mirrors, and they meet a character in its rest pose
  (std.prism.113). If all the images hold, stop declaring the screen trace, its resolve and its
  history in frames that trace reflections, then the hierarchical depth and the lit scene copy when
  nothing else reads them. Keep them at Medium and in scenes that are not traced, where they are
  the only reflections. Otherwise, merge both hits before one resolve and test screen coverage
  before shading.
- Next: in `reflectedIndirectLight`, replace the two probe walks by one `sampleProbeLobes` call. Its
  specular result is `ProbePi` times the value of `sampleProbeRadiance`.
- Done when: one reflection history runs per frame and the glossy scenes score no worse.
- Related: std.prism.023, std.prism.038, std.prism.125

### std.prism.110 — Let the hardware commit opaque triangles in streamed scenes

- Evidence: `traceHardware` adds `gl_RayFlagsNoOpaqueEXT` to a guarded ray when an instance of the
  scene stands for a finer mesh (`traceFrame.counts.w`). Every candidate triangle of the ray that
  leaves the pixel then returns to the shader, even where it meets no proxy. Scenes without proxies
  no longer pay for it.
- Next: try `AccelerationInstanceFlags.ForceNoOpaque` on the proxy instances alone in place of the
  ray flag. It acts on every ray: probe, shadow and sky rays, which have no guard, would then return
  each proxy triangle to the shader too. Keep it only if the probe, gather and reflection passes gain
  together. Then compile the software walk out of the pipelines used with a top-level structure.
- Done when: a streamed Bistro gives an identical image with a measured gain in the gather and
  reflection passes.
- Related: std.prism.023, std.prism.036

### std.prism.111 — Scale and vary the light of unlit and uncovered gather hits

- Evidence: by reading, `finalgather.comp` does not multiply the light of an unlit hit by
  `GlobalIlluminationSettings.intensity`, as its other branches do. The slots of a tile that repeat a
  receiver draw the same sky directions where probes do not cover their hits.
- Next: multiply the unlit branch. Add the slot to the pixel given to `sampleNoise` for the sky ray.
  Do not add it to the index, which already runs from 0 to 23 over the rays of one slot: index plus
  slot is the index of another ray.
- Next: skip every light when the hit reflects nothing.
- Done when: an intensity of 2 doubles the light an unlit panel gives through the gather, and the
  noise of a scene under the open sky falls.
- Related: std.prism.036, std.prism.126

### std.prism.112 — Shade the hits of probes, gather and reflections alike

- Evidence: by reading, three shaders light the same surface differently, and the composition mixes
  their results by confidence, so the difference shows as a change of brightness:
  - the gather is built without `TRACE_THIN_GLASS`: a window pane stops its primary, sky and
    shadow rays, and daylight through glazing is lost;
  - the gather lights back faces that the probes and the reflections leave black;
  - the gather and the reflections ignore diffuse transmission, so a backlit curtain is dark
    in a mirror;
  - reflected hits stop the sun and lamps at a pane, and take the unoccluded environment where
    no probe covers them, which lets sky light into rooms after a camera cut.
- Evidence: the gather now gives metals the rule of the probes, with one more ray for a polished one
  (`gatherMirror`). UplinkSilver goes from 10.58 to 8.48, UplinkGold from 7.50 to 6.21, RelaySilver
  from 9.05 to 8.65. ArcadeGlow and ArcadeGold rise by 1.5 and 1.2, where the probes are already
  too bright (std.prism.105).
- Next: give the gather the back-face rule. Screen hits (`gatherScreenTrace`) read the reflectance that
  `forward.frag` writes scaled by `1 - metallic`, so metals stay black there until that output
  changes. `trace.comp` reads that output too.
- Evidence: the gather now follows its rays and shadow rays through thin panes and clear shells
  (`TRACE_THIN_GLASS`, `TRACE_GLASS_SHELLS`) and scatters light through diffuse sheets
  (`TRACE_DIFFUSE_TRANSMISSION`, `gatherScatter`). The three macros no longer depend on
  `PROBE_TRACES`. DyeHoney 4.11 to 2.68, DuoAmber 2.55 to 2.04, Canopy 23.10 to 20.61. Without
  them, the gather that replaces the probes left these rooms black (DyeHoney 14.5).
- Next: the shadow rays of `traceMeshIrradiance` still stop at a pane. Share one hit-shading
  function between the three shaders, and compile the glass and sheet variants only for scenes
  that hold such materials, as `diffuseTrace` does for the probes. Their cost in opaque scenes was
  not measured apart.
- Next: at a reflected hit with probe alpha below one, trace one sky ray scaled by the missing share.
  It replaces the environment texel of `reflectedIndirectLight` that std.prism.122 would replace by
  the nine-coefficient irradiance, which no ray occludes: do only one of the two.
- Done when: a glazed room, a metal room and a curtained window agree with the reference in the
  gather and in a mirror, and opaque scenes cost the same.
- Related: std.prism.023, std.prism.036, std.prism.078, std.prism.081, std.prism.122

### std.prism.113 — Keep the rest pose of animated meshes out of the light

- Evidence: by reading, deforming instances sit in the traced scene in their bind pose with mask 2.
  Probes trace with mask 1 and skip them. Every other traced pass uses mask 3: the gather, ReSTIR,
  the reflections, and also glass, traced shadows, traced occlusion and
  `transparentvisibility.rays.glsl`, which passes 3 itself. A walking character leaves a still,
  invisible copy that blocks and reflects light, and its own rays hit that copy. `RayScene.place`
  also lists the emissive triangles of a deforming mesh in their bind pose, so ReSTIR lights the
  scene from there whatever the mask.
- Next: give the gather the probe rule in both the hardware and the software walk. Do the same for
  the shadow rays of ReSTIR and the reflections, after ReSTIR reads its receiver from the G-buffer
  (std.prism.107): its camera ray would otherwise pass through the character.
- Next: in frames with a deforming instance on screen, run `gatherScreenTrace` before the ray query,
  so that the current pose darkens its surroundings.
- Done when: a skinned box moved away from its bind pose leaves no shadow or bounce there, checked
  by an integration test.
- Related: std.prism.107

### std.prism.114 — Share a lasting cache of incident light between traced hits

- Evidence: the gather now keeps the light at its hits in world cells that last (`gathersurface.glsl`,
  `gatherIncident` in `finalgather.comp`). One table of 131,072 entries of 16 bytes. The key is a
  cell whose size doubles with the distance to the eye, the geometric normal quantized to a quarter
  per component, and the cell size. An entry holds the incident light as RGB9E5, a count of at most
  24 frames, the frame of its last refresh, and the two stamps (placements, lighting), which only
  shorten the count to 4 and 1 instead of emptying the table.
- Evidence: the first ray of a frame that meets a cell refreshes it with the direct light and one
  more ray that adds the light of the cell it meets, up to three cells in a row
  (`GatherCellChain`). The cells so hold every bounce, and the probes light a hit only before its
  cell exists. The other rays read the cell and trace nothing. A chain of one settles too slowly:
  Cove reached 0.75 of the reference light after 8 frames, against 0.79 with three.
- Evidence: the gathered light now replaces the probes wherever a screen probe lies on the plane of
  the pixel (`gatherfilter.comp`). It kept 30 to 100 % before, and the rest came from probes that
  miss half of the bounced light near a recessed strip. Measured in Cove by mean scene light against
  Cycles, after undoing the tone curve: 0.79 before, 0.92 with exact paths at the hits.
- Evidence: a hit scatters its specular lobe too, by a mean fitted over the roughness (0.085 to
  0.017 for an index of 1.5), and a metal scatters all it does not mirror. A refresh ray that meets a
  polished metal follows the mirror once: UplinkSilver went from -12.4 to -2.6 codes of bias.
- Evidence: High, 960x720, 28 scenes, 120 frames, mean RGB error against Cycles: 5.59 to 4.46. Still
  noise 0.039 to 0.034. Error 8 frames after a cut: 11.87 to 3.90. Cove 7.26 to 3.69, Ribbons 4.70
  to 2.70, Salon 3.22 to 2.36, UplinkSilver 8.51 to 5.40, RelayDark 5.22 to 3.13, ArcadeGlow 9.23
  to 7.51, ShadeWarm 6.60 to 3.39. Worse: Periscope 5.52 to 6.57, WallLamp 3.62 to 4.58 (its noise
  falls from 0.082 to 0.031), Porch 2.69 to 2.80. Error right after a camera stop, mean of 8 scenes:
  1.58 to 1.47. The gather pass costs the same on the Arc (minimum of alternated runs: Cove 1.99 and
  2.04 ms, ArcadeGlow 3.10 and 2.98, HallSmall 2.18 and 2.16).
- Evidence: ruled out as causes of the dark Cove before this change: the bound of the gather
  history, `traceGuard`, the specular light of the camera ray, and a bias of `traceMeshIrradiance`
  (a path tracer built on it matches Cycles within 7 %).
- Next: add a debug counter of hits that read a cell, refresh one, or fall back to the probes, and a
  view of the cells. Without it the share of rays that trace no shadow ray is unknown.
- Evidence: Periscope (+5.9), WallLamp (+4.5) and BounceLamp (+6.0, from -5.7) are now brighter
  than the reference. The reference stops diffuse paths at 6 bounces (`diffuse_bounces=6` in
  `protocols/Night/cycles.py`), which removes about a quarter of the bounced light of a closed
  room with walls of albedo 0.8. The cells hold every bounce.
- Next: render these three rooms again with 32 diffuse bounces before changing anything in Prism.
- Next: read the cells from the probes, then drop the probe lookup at hits (item 1 of
  std.prism.130). Shade the cells in their own pass within a budget.
- Evidence: the traced reflections were made to read the cells at their hits, in place of the
  shadow rays and of the probes. Nothing is gained: the pass takes 0.3 ms either way, the error
  over 8 rooms stays within the spread between runs (4.95 to 5.11), and a wall seen in a glossy
  one trades a fine mottle (p99 2.9 codes in RelayGold) for slow patches the size of a cell (2.3).
  The mottle comes from the one emissive sample of `traceMeshIrradiance` at each reflected hit.
- Evidence: that sample is now kept among 16 points drawn by power instead of 4, at reflected hits
  only: the strips nearest to a hit were seldom among four. The deviation of the worst pixels
  (p99 over 16 still frames) falls from 2.5 to 1.4 codes in RelayGold, 1.8 to 1.3 in RelaySilver
  and 2.6 to 1.4 in RelayDark, for 0.03 to 0.08 ms in the reflection passes. 32 points give 1.2.
  The same 16 points at gather hits cost 0.17 ms and change nothing there: the cells average.
  Uplink and Arcade do not change: their flicker is not at reflected hits.
- Evidence: 64 frames a cell instead of 24 changes neither the error nor the noise (0.038 against
  0.039).
- Next: the cells flicker themselves: one emissive sample and one bounce a frame. Give each cell a
  reservoir of light samples (item 7 of std.prism.130) before more passes read them.
- Evidence: where the 2.0 to 2.8 ms of the gather went, by builds that leave a part out (Cove
  and UplinkSilver, lowest of six alternated runs): no ray 0.07 ms; the rays, their hit surface
  and the key of its cell 0.4; with the refresh of the cells inline 2.0 and 2.8. In a settled
  view 7 to 13 % of the rays met a cell due for its refresh, under 0.1 % an empty cell or no
  entry: the tries of the table (4) are not a cost. The lanes of a thread run in step, so most
  ray steps waited for the few lanes that lit a cell.
- Evidence: a ray now only claims the refresh of a due cell (`gatherClaim`), and the pass
  `gather cell refresh` does the claims together, one a lane, up to 32768 a frame
  (`GATHER_REFRESH` in `finalgather.comp`; the claims follow the table in its buffer). Gather and
  refresh together, at rest: Cove 2.03 to 1.51 ms, BounceLamp 2.30 to 1.66, UplinkSilver 2.79
  to 2.22, Porch 2.20 to 1.93. During a fast turn: Cove 2.55 to 2.11, Porch 3.17 to 2.68, but
  UplinkSilver 3.19 to 3.60: every ray that meets a new cell lights it in full
  (`gatherUncached`) until the pass has refreshed it, and no longer reads what the first ray
  wrote in the same frame.
- Evidence: the settled light does not change, but the rooms used to settle over hundreds of
  frames: Cove read 29.1 codes on average after 120 frames and 30.2 after 400, Periscope 40.6
  then 41.5. A cell of fewer than four frames does not hold its light yet, and the cells that
  read it followed it a bounce at a time. A refresh path now goes on through the surface of
  such a cell when it cannot refresh it, and leaves the cell alone: Cove reads 30.2 after 31
  frames, BounceLamp its settled level after 63. Error after 120 frames: Cove 3.70 to 3.14;
  ArcadeGlow 7.49 to 7.79 and Periscope 6.57 to 7.54 only reach sooner the level they had after
  400 frames (7.83 and 7.46), which the six bounces of the reference do not hold. A cold start
  settles in two thirds of the frames (error 16 frames after it 6.0 to 4.8 over four rooms).
- Next: a budget of 16384 claims saves 0.15 to 0.2 ms more at rest (Porch claims about 22000 a
  frame) by refreshing each cell less often: measure the noise and the response to a light
  before lowering it.
- Next: make an empty cell cheap to read in motion: the cell of twice the size at the same
  place, which the view had before it came closer, instead of `gatherUncached` with its shadow
  rays.
- Evidence: a new cell was made to start from the light of the probes, counted for 4 or 8 frames.
  The error after a fast turn does not move (1.68 and 1.71 against 1.70 at the stop over 6 rooms),
  nor the cold start: new cells are not what lasts after a turn.
- Next: a light switched off still shows for up to 24 frames in cells no stamp reaches: measure it.
- Evidence: `gatherStamps` had its two stamps crossed: the frame of the lighting edit went to the
  placement half and the frame of the placements, with the intensity, to the lighting half. An
  edited light bounded a cell to 4 frames (`GatherCellMoved`) and a moved object to one
  (`GatherCellRelit`). Each now reads its own frame, and the intensity stays with the lighting.
- Evidence: Cove is brighter without the emissive lights pass (`-emissive-lights false`): mean
  29.8 against 31.6 codes at 60 frames. The reservoirs of the direct emissive light give less
  than the emission the gather finds along its own rays. Not explained: it may be part of the
  dark bias of Cove.
- The optional `radiancecache.glsl` is not a base for this: it stores outgoing light, returns it as
  incident light, and has no side in its key, so both faces of a thin wall share an entry. It
  cost 0.42 to 1.01 ms (std.prism.036).
- Done when: most gather hits in a settled view trace no shadow ray, a moving box does not empty the
  table, and a light switched off leaves no visible light after 16 frames.
- Related: std.prism.036, std.prism.115, std.prism.126, std.prism.130

### std.prism.115 — Limit a scene edit to the probes it touches

- Evidence: by reading, `globalillumination.swg` hashes the bytes of all instances and materials,
  including texture indices and deforming instances that probes do not trace. One moving
  object then stamps the whole volume every frame:
  - all probes trace their 32 fixed rays again, and `limitSettledUpdates` never halves the budget;
  - `probeGuide` rejects all probes but those updated in the frame, so receivers near other probes
    lose the probe part of their ray guiding and the light moments that reduce its noise; the
    guiding by the gather's own history stays;
  - `probeschedule.comp` clears the probes kept outside the grid, which prevent popping when
    the camera returns;
  - the gather cache empties and the sheet history falls from eight frames to one.
- Evidence: any change to a light sets `lightingFrame`, which holds the history of every probe at
  0.3. One flickering torch makes the whole scene noisy. A moving or fading emissive mesh does the
  opposite: it counts as placement, so the old light fades slowly.
- Next: remove deforming instances and texture indices from the hash, except the base color and
  opacity maps of masked and blended materials: these decide which triangles the fixed rays hit.
- Next: keep one stamp for geometry uploads and pass moved instances as a few boxes, old and new
  bounds together. Test them in the schedule against all active and kept probes, with a margin of
  three spacings: distance maps hold 2.5 cells and probes move by up to 0.45. Leave the guide, the
  kept probes, the gather cache and the sheet history on the geometry stamp.
- Next: give a local light the region of its range. Scale the restart after a change of the sun or
  the environment by the size of the change. Stamp the emission and transforms of emissive meshes
  as lighting, and restart only the probes whose signed `drift` (`probeupdate.comp`) confirms it.
  Do not use the excess for this: it has no sign, and std.prism.023 measured that a history
  shortened by it fired on 20 to 40 % of the active probes of a settled scene.
- Done when: with a box moving in one room of Sponza, probes in the other rooms trace as many rays
  and show as little noise as in the static scene.
- Related: std.prism.023, std.prism.081, std.prism.114

### std.prism.116 — Keep the probe grids still while the camera moves

- Evidence: by reading, cascade 0 follows the median of 25 focus rays without smoothing and with
  a dead band of a quarter cell. A change of level changes the key of its 2,048 probes. Without
  emissive meshes, the spacing of cascade 1 also depends on that level in two cases: between levels
  0 and 1 in a room of at most 12 by 12 m whose scene spacing is 1 m, and between levels 1 and 2
  when the scene spacing is below 1 m. Both cascades then restart in one frame and leave the last
  one alone for several frames. In a scene wider than 12 m on both axes, such as Sponza, only
  cascade 0 restarts. std.prism.064 measured there a level change two frames after
  a stop: 2.8 % of the pixels differ, against 0.017 % with the level frozen.
- Next: smooth the focus and bound its speed. Change a level only while the view moves, and one
  cascade at a time: keep the level that drives cascade 1 apart and update it once cascade 0 is
  warm. Keep a dead band: `adaptFocus` now coarsens when the wanted pitch passes 1.6 times the
  present one, and refines when it is at most half of it. A single limit on depth over spacing, such
  as 14, leaves no band: coarsening halves the ratio to 7, and refining is allowed again below 7.
  Two tests of `functional/probevolume.swg` expect both pitches to change in the same frame.
- Camera-centered grids at 0.5, 1 and 2 m left a dark band in std.prism.064, and grids at 0.75, 1.5
  and 3 m did not. In std.prism.080, two 1 m grids on the same lattice were worse than a 1 m grid
  with a 1.5 m one. Keep the 1.5 m middle grid that `wideGrid` selects. These runs do not support a
  factor of 1.5 between all neighbors: the good grids of std.prism.064 have a factor of 2.
- Done when: the Sponza travel and the Porch pan of std.prism.064 show no change after the stop.
- Related: std.prism.064, std.prism.080

### std.prism.117 — Rotate each probe's rays by visit

- Evidence: `rayRotation` draws one white-noise rotation per frame for all probes, up to four sign
  patterns. At High a probe is visited every 6 frames, or 12 at rest, when all 6,144 probes are
  active. Inactive probes cost 32 rays instead of 128, so most scenes have shorter and uneven
  intervals. The noise of a probe follows the frame and neighbors share it.
- Next: offset one low-discrepancy rotation per probe by its grid key and advance it by visit, with
  an index the schedule writes once for the trace and both updates. Do not advance it by frame:
  the second R3 constant times 6 is 4.026, so the angle would turn by 9 degrees per visit and the
  noise would become a slow drift of about four seconds.
- Done when: the probe irradiance of a settled room varies less between frames at the same ray
  count, with no slow oscillation over ten seconds.
- Related: std.prism.023, std.prism.064

### std.prism.118 — Spend the probe budget where light is still changing

- Evidence: by reading, the schedule serves fresh probes, then probes with a high excess, then the
  rest. A probe that has not seen a lighting edit has no excess yet and waits in the last group.
  It charges 128 rays per probe although 32 fixed rays are skipped when placement is current. With
  `emissiveLights` off and emissive meshes in the scene, these 32 slots each trace a ray toward an
  emitter instead. An inactive probe with a current placement is charged 32 rays and traces none.
  `probeupdate.comp` averages distances with a fixed weight, so visibility keeps moving in a
  scene where nothing moves.
- Next: order probes as fresh, not updated since the edit, high excess, then the rest. The two-bit
  codes of `sharedClasses` have no value left for a fourth sweep, so widen them. Charge the rays
  really traced, and size the ray buffer by slots: `rayCapacity` now stops at the ray budget, while
  `probeRayBase` gives 128 rays to each probe that traces every ray. At 96 rays charged, 1,365
  probes fit the budget of 131,072 and need room for 174,720 rays. Update `ProbeVolume.scheduled`,
  the CPU statement of the same rule.
- Next: move all that the irradiance update writes to the probe data (the excess, and the two
  directional texels with their drift) out of the buffer that the distance update reads, to remove
  a false dependency. Moving the excess alone keeps the barrier.
- Next: after std.prism.115, average distances as a plain mean, restart it on relocation or an edit,
  and stop the distance pass once it has settled. Let the relocation pass keep the count in the word
  the excess leaves. The only free word today is in the second directional texel, and the irradiance
  update sets it to zero at every visit.
- Done when: a light edit reaches every active probe once before any probe is updated twice, and a
  settled scene runs no distance update.
- Related: std.prism.023, std.prism.115

### std.prism.119 — Let the gather follow a slow change of light

- Evidence: in `temporal.comp`, the gather history settles at a weight of 0.0082 on quiet surfaces and
  0.0049 on noisy ones, or 121 and 203 frames. A change under about 5 % is not detected: a step of
  4 % still leaves at least a third of its error after 100 frames. The error after a camera stop
  falls slowly in the benchmark: from 3.47 to 2.40 codes in 80 frames in Ribbons, 3.76 to 3.24 in
  Salon.
- Next: compare the history with an estimate averaged over a longer window than the present one, and
  restore a true 1/N average when they drift apart. A lower instant threshold would follow ray
  noise. Check the rounding of the Rgba16F store, which can stall small steps.
- Evidence: a patch of the ceiling of ArcadeGlow, 30 pixels wide with a ragged edge, drifted to 7.6
  codes above its surroundings in 8 frames and stayed for 60. The response to a persistent change
  caused it: its burst (a weight of 0.22 for a few frames) kept the mean of those few frames, then
  the weight fell back to 1/64. With the response off the patch stays within 0.5 code.
- Evidence: the response now cuts the history to 16 frames (`GatherRestartLength`), which then goes
  on as a plain mean, and a noisy receiver no longer triggers it sooner. The patch peaks at 2.9
  codes and is gone after 25 frames. Still noise and the error after a camera stop are unchanged
  over 8 scenes (0.038 and 1.47 to 1.49).
- Evidence: tried on that patch without effect: a bound on each ray of 4 or 8 times the mean
  radiance of its receiver (the patch stays at 5.4 and 7.2, and UplinkSilver loses 3 codes,
  BounceLamp 5), a sector history of 4 or 8 frames instead of 1.5, no second probe in a tile
  (4.1), no control term from the probe moments (same noise and error: it can be removed), no
  cells, no luminance test in `probeSupport`.
- Next: no measure covers a light that changes in a still view. Add a lamp step to the benchmark
  before tuning the response again.
- Evidence: a step of the intensity of the indirect light from 1 to 0.4 in a still view (the one
  lighting change the work-area driver can make: `-step N -step-intensity X`), as the mean
  distance to the final image in codes after 1, 2, 4, 8, 16, 32, 64 and 128 frames: BounceLamp
  33.6, 33.5, 33.2, 32.4, 28.8, 15.6, 6.2, 2.5 of a change of 35.8, UplinkSilver 16.1, 16.0, 15.8,
  15.4, 13.2, 6.5, 2.6, 1.2 of 17.6. Nothing moved for 8 frames. The response needs the frames to
  lie on the same side of the history about ten times in a row, whatever the size of the change:
  its evidence is clamped at 0.44 deviation of the noise, so it is a test of signs.
- Evidence: that test also fired on the noise of the rays in a still view, and each false restart
  to 16 frames left a patch (std.prism.128). With the response and the `change` weight off, two
  settled frames 50 apart differ by 0.21 code instead of 0.26, and 0.5 % of the pixels differ by
  more than one code instead of 1.1 %.
- Evidence: the history now takes the edit from the application. `GlobalIllumination.lightingAge`
  gives the frames since the lighting hash changed, which now covers the intensity too, and the
  gather history counts no more frames than that, or 8 (`GatherEditLength`, `editAge` in
  `temporal.comp`). The still threshold of the sign test rose from 0.86 to 0.97, sixteen frames in
  a row. The same step: BounceLamp 32.9, 31.4, 27.6, 20.9, 14.8, 9.8, 6.1, 2.9, UplinkSilver 15.4,
  14.5, 12.3, 8.8, 5.6, 3.5, 2.3, 1.3. Still frames 50 apart: 0.23 code, 0.8 % beyond one code.
  The error at the stop of a fast turn and the cold start are unchanged (1.88 against 1.92).
- Evidence: edits less than five frames apart are one animation (`LightingAnimationGap`): its
  frames keep their histories as before, since a history cut to 8 frames at every frame would
  never settle. No measure covers an animated light: the length a history should keep during one
  is not chosen.
- Evidence: the input of the history lags too. Without any history (`pc.blend` forced to one), the
  same step leaves 29.8, 23.1, 16.7, 12.2, 8.9, 6.4, 5.1, 4.4 of 37.9 in BounceLamp: 44 % after 4
  frames, 24 % after 16, and the mean level of the indirect view of UplinkSilver goes from 22.4 to
  10.0 by 19.4, 16.1, 14.2, 13.7, 13.1 over the first five frames, then 11.3 at 16. The probes,
  whose blend restarts at the edit, and the bounces read from cells of the frame before carry it.
- Evidence: tried and dropped: a test on the trend of the difference measured in units of its own
  noise, with restarts to 4, 6 or 16 frames (no faster than the stamp at 16 frames, and 1.2 to
  2.0 % of still pixels beyond one code); a history that is a plain mean up to its longest length;
  dropping the sector history of the gather probes at the edit (no change).
- Next: animate a light in the benchmark (a lamp that dims over 60 frames, one that moves), then
  choose the length of the history during an animation and at its end.
- Next: shorten the lag of the input: update first the probes a gather ray can reach after an edit,
  and let a cell that is `Relit` wait for its refresh instead of serving the light before the edit.
- Next: an edited material or a moved instance changes the light too and only dates the
  placements: the history does not hear of it. A moved object should restart the histories near
  it, not the whole view.
- Done when: a 4 % change of a lamp is 90 % complete after 32 frames and static noise does not rise.
- Related: std.prism.036, std.prism.064

### std.prism.120 — Give the gather a ray budget per frame

- Evidence: by reading, `finalgather.comp` dispatches 32 lanes for every 16x16 tile, sky and empty
  slots included. It goes from two to three packets in motion, so a tile can reach 96 rays when a
  small GPU has the least time. `gatherplace.comp` duplicates a receiver when its squared
  variation passes 1e-6, about 0.1 % contrast, which is almost always.
  `gatherfilter.comp` gives a neighbor a weight of about 0.073, so neighbors hardly help.
- Next: append valid receivers in `gatherplace.comp`, dispatch them indirectly with four per
  group, and set a budget per frame. Store the tile and the slot with each receiver: the shader
  reads them from the group index today. Clear the atlas cells of empty slots in
  `gatherplace.comp`: `finalgather.comp` does it now, and without it old receivers stay in the
  atlas. Give the third packet to tiles with a short history or a high error.
- Next: raise the duplication threshold to a variation of 3 to 5 %, merge the rays of a duplicate into
  its twin, and raise the weight of compatible neighbors in the same change. Duplicates do lower
  noise today, by about 1.4 times on those tiles.
- Next: place no receiver on a pixel whose diffuse albedo is zero (full metal, unlit, black, full
  transmission): the forward pass multiplies its gathered light by zero, yet its tile traces 32
  to 96 rays. Bind the third color of the G-buffer to `gatherplace.comp` and test it beside the
  depth. A metal covers 10 to 40 % of the Uplink, Relay and Arcade rooms. The debug view of the
  indirect light will show holes there.
- Next: record a histogram of the tile error on the benchmark rooms before choosing how many rays a
  quiet tile loses. Test a larger control variate: the present 0.6 acts like a fifth of the best
  coefficient. Correct the ray counts documented in `screenspacesettings.swg`.
- Done when: the gather costs the same in motion as at rest within 20 %, and less than now on views
  with sky, at equal noise.
- Related: std.prism.036, std.prism.114

### std.prism.121 — Keep small shapes and contacts in the gathered light

- Evidence: by reading, `gatherfilter.comp` reduces the eight sectors of a receiver to one color
  before pixels read it, so a normal map cannot turn toward the light.
- Evidence: with the gather, the probe part is now `(1 - a) * multiBounceVisibility(ambientVisibility)`.
  ArcadeGlow goes from 9.45 to 9.11, ArcadeGold from 7.68 to 7.47, and the mean of 12 rooms from 5.99
  to 5.96. The same occlusion on the gathered part, whole or by half, gives no better mean.
- Next: run `gatherNeighborhood` once per half-resolution texel in its own pass instead of inside
  `temporal.comp`. With the time saved, keep a first-order directional result from the sectors
  and evaluate it with the normal of the pixel.
- Done when: a bumpy wall lit by one bounce shows its relief, contacts under 16 pixels stay dark, and
  the passes cost no more in total.
- Related: std.prism.023, std.prism.036

### std.prism.122 — Filter textures and sky by the width of each ray

- Evidence: traced hits read textures at level 0, and `traceEnvironmentRadiance` reads level 0 of a
  cube of up to 1,024 texels, for 16 to 128 wide rays. A small sun in a panorama becomes a rare,
  very bright hit. Reflected hits outside the probes use one such texel times Pi as irradiance.
- Next: choose the sky level from the solid angle of the ray, for the probes and the gather together
  so that they agree. Stop at faces of 32 to 64 texels, which is level 4 or 5 of a cube of
  1,024 and level 0 or 1 of a cube of 64 (faces go from 16 to 1,024): a coarser texel would leak
  the sun through an opening that does not see it. Do the same for textures from the hit distance
  and the texel density of the triangle. Keep level 0 for alpha tests and smooth reflections.
- Next: replace the single texel in `reflectedIndirectLight` by the nine-coefficient irradiance of the
  raster path. The distance floor of punctual lights at hits is in std.prism.123.
- Done when: a room lit by a panorama with a visible sun shows no bright flashes, with the same mean
  light as the reference, and trace times do not rise.
- Related: std.prism.036, std.prism.119

### std.prism.123 — Bounce the right amount of light from area lights

- Evidence: by reading, `rayscene.swg` copies a rectangle or disk light without its area or its
  two-sided flag, and `tracePunctual` treats it as a point. The raster path multiplies by the area
  and the cosine at the light, so the indirect light is wrong by the area and appears behind a
  panel too. A tube is in candela and has no area factor in the raster path: its energy is right.
  Imported glTF lights are not concerned.
- Next: store the area, the side and the larger extent in the three free words of `TracedLight`, and
  apply the formula and distance floor of `localIlluminance` in `volumetricfog.comp`. Apply the
  area and the side to rectangles and disks only. For a light with no size and no range, that
  floor is only 1 mm, against 1e-6 m in `tracePunctual` today: choose a larger one.
- Done when: a room lit by a rectangle light bounces the same energy as the same emissive panel, and
  nothing is lit behind it.
- Related: std.prism.031

### std.prism.124 — Keep direct light in the screen bounce at Low and Medium

- Evidence: by reading, without the gather, `trace.comp` gives a diffuse screen hit only the probe
  irradiance of that point, which holds no direct sun or lamp. The result replaces the probe light
  of the receiver, so a wall beside a sunlit floor darkens. The opposite happens at an emitter:
  its zero reflectance alpha makes `resolve.comp` read the previous lit image, and ReSTIR adds the
  same light again.
- Next: add to the probe estimate only the direct light of the hit, from a history that holds direct
  light alone or by shading it with the reflectance of the G-buffer. Do not read the whole previous
  lit image: std.prism.023 measured that its indirect light feeds back and darkens the arcades.
- Next: when ReSTIR runs, leave out the emission of a hit on an emitter. Unlit surfaces write the same
  zero alpha but are not ReSTIR lights: mark them apart, and keep the previous lit image for them.
- Done when: at Medium, the wall foot beside a sunlit floor brightens, and the surroundings of a lit
  screen keep their brightness when it leaves the view.
- Related: std.prism.023, std.prism.105

### std.prism.125 — Cut the fixed cost of the lighting passes around the rays

- Evidence: on the Arc at 960x720, forward shading takes 2.2 to 4.1 ms in the rooms, and calls
  `sampleProbeLobes` (eight corners per cascade) at each full-resolution pixel. The histories of
  occlusion and gather take about 0.45 and 0.55 ms and repeat the same reprojection and weights.
  The guide of the half-resolution signals uses Rgba32F and the history lengths Rg32F.
- Next: time forward shading with a constant probe result to learn the share of the lookup. If it is
  large, evaluate the probe terms at half resolution and upsample them with the gather.
- Next: merge the occlusion and gather histories, with their constants in the view buffer. Expect 0.2
  to 0.35 ms. std.prism.023 rejected a merge of three signals, measured on lavapipe only.
- Evidence: a reflection whose whole share the probes give traces no ray (`TracedProbeShare`). On a quiet
  machine this saved 1.8 ms in RelaySilver and 1.9 ms in ShadeWarm, but each pass still visits
  every tile: 0.40 ms of trace, 0.10 of resolve and 0.2 for each of the two histories.
- Next: build indirect lists of the tiles that trace reflections. Widen them by the reach of the
  resolve and the history, about five ray texels, and clear the history of the others. Build the
  lists of the screen reflections from their own roughness limit of 0.6.
- Next: store the guide as depth plus the 10:10:10 bits of the G-buffer in Rg32Uint, lengths in
  Rg16F, and the screen depth pyramid in R32F. Dispatch only the cells the view covers in the
  pyramid.
- Next, around the rays themselves, each checked by reading and not yet timed:
  - the gather, the emissive lighting and the reflections test `traceFrame.topAddress` in every
    `traceClosest` and `traceAny`, and compile the software walk with its two stacks of 40 words
    beside the ray query. Compile it out of the pipelines of a frame that has a top level, as
    `PROBE_TRACES` does; the report measured 6.6 to 7.1 % on the probe trace. The frames before
    the first top level need the software variant ready, or that frame hitches;
  - one `rayQueryEXT` at module scope instead of one per call of `traceHardware`, and the opaque
    flag where no candidate is tested: a few lines each, gain unknown on this driver;
  - `traceSurface` fetches the tangent and the emissive map before knowing a caller reads them:
    the emissive lighting never reads the emission of its receiver;
  - `finalgather.comp` keeps the hit distance of each sector in shared memory behind a barrier,
    and in two more rows of the atlas. The alpha of each sector texel is a constant: store the
    distance there. The graph goldens record the atlas size.
- Done when: these passes cost 1 ms less in Porch and Cove at 960x720 with equal scores.
- Related: std.prism.023, std.prism.044, std.prism.045

### std.prism.126 — Trace one shadow ray per hit among many lights

- Evidence: at every hit, probes and reflections trace one shadow ray per contributing punctual
  light, and so does the gather unless its cache holds the hit. With 16 lights without a range, one probe update goes from 96 rays to
  1,632 at most, when every light faces every hit. The ray budget counts only the primary rays.
- Next: above two contributing lights, keep one by weighted reservoir on its unshadowed light, and
  trace only that one. Leave the sun out of the reservoir. In the probe version, keep the side of
  the picked lobe for the sheet test of `probeDirectRadiance`. Keep the loop for smooth
  reflections with few lights. Beyond about 32 lights, build a world-space list of lights per cell:
  the clusters of `LightGrid` cover only the view frustum, and these hits are often outside it.
- Done when: the GI passes cost within 30 % of the two-light scene with 64 lights, with the same mean
  light and no more noise after settling.
- Related: std.prism.114

### std.prism.127 — Explain six large benchmark errors

- Evidence: six scenes stay far from Cycles and do not change with the visibility buffer or the virtual
  shadow maps: Canopy 23.02 (bias -17.98), ExhibitWide 12.65 (-12.00), UplinkSilver 10.56 (-7.93),
  RelaySilver 10.30 (+0.51), WhiteLamp 8.83 (+6.02) and BounceLamp 8.21 (-4.82).
- Evidence: in ExhibitWide the largest error is a dark arc along the edge of each spot on the wall,
  where light is direct. The archived Prism capture of Canopy scores 4.86 against the calibrated
  reference of std.prism.078 (`reports/canopy-linear/Canopy-linear.png` in the archive) and 15.44
  against the original one (`protocols/Night/Canopy-cycles.png`). Both are below 23.02, so the tint
  convention does not explain the whole error.
- Next: compare the cone falloff of the spots with Blender's blend, and score the
  present Canopy capture against the calibrated reference, then find what darkened it since the
  archived capture. Then measure the two lamps, UplinkSilver and RelaySilver with indirect light
  removed on both sides, to separate direct light from the bounce. Nothing excludes the bounce yet:
  std.prism.075, std.prism.076 and std.prism.080 already describe missing indirect light in
  BounceLamp, UplinkSilver, RelaySilver and ExhibitWide.
- Done when: each of the six errors has a named cause with its own entry, or a corrected reference.
- Related: std.prism.075, std.prism.076, std.prism.078, std.prism.080

### std.prism.128 — Measure the stability of indirect light in the benchmark

- Evidence: `run.py gi-run` scores settled images. Its `results.json` holds the median and p95 of
  each GPU pass, the gather included, and `run.py compare --passes` compares them. It gives no
  lowest time, noise between frames, convergence after 8 and 32 frames, or error after a camera
  stop. The archive of `reports/quality-replay.md` has the convergence of four rooms only. The
  campaign of std.prism.036 used a separate program for them, outside the repository.
- Next: add to `prismbench` a run that saves chosen frames, measures the change between consecutive
  still frames, moves the camera over N frames and compares 0, 2, 8, 16 and 80 frames after the
  stop, and prints the lowest GPU time of each pass beside the median and p95 of `profileJson`.
  Score it in `replay_quality.py`, which compares 59 archived views with Cycles through the driver
  of the archive: `run.py gi-run` scores other scenes against Mitsuba. The `walk` program of the
  archive already records 401 frames of a moving camera with two stops.
- Next: compare two builds only with alternated runs on an idle machine, and use the fastest of three:
  the same image varied by a factor of two or more under load.
- Evidence: the benchmark applies the Khronos PBR Neutral curve, which is quadratic under 0.08
  (6.25 x squared). A sum or a difference of two captures means nothing until the curve and the
  sRGB encoding are undone. A light balance by quarters of the image, done this way, found the
  missing bounce of Cove (std.prism.114).
- Next: add the mean scene light against the reference, after undoing the curve, to the report.
- Evidence: the mean over the image hid a flicker of its borders. The deviation of each pixel over
  16 still frames was 5.2 codes on the top row and 2.5 on the left column of ArcadeGlow against
  0.17 inside, and ten times the inside in Sponza. `previousRasterUV` sent these pixels up to a
  pixel out of the previous raster on the frames whose jitter points outward, and every history
  dropped them. It now keeps them on the border: 0.28 on the top row, 0.45 on the left column, and
  the mean change between frames falls from 0.028 to 0.024 over four rooms.
- Evidence: on ArcadeGlow at 320 x 188 in Vulkan Release on an RTX 4050 Laptop GPU, the
  diffuse diagnostic uses 24 x 14 block means and a common reference averaged over frames
  289 to 320 of two baseline runs. Adapting the cold gather blend to its local noise lowers
  the mean RGB error at frames 8, 16 and 32 from 2.266, 1.747 and 1.194 to 2.055, 1.639 and
  1.126 codes over two runs. First-frame variation across 100, 70, 85, 50, 100, 70 and 100 %
  averages 0.372 code with either shader. The mean error against the common reference at
  those transitions goes from 0.358 to 0.372 code. Interpolating the history state in the
  same footprint as radiance reduced the jumps slightly but increased the reference error
  further. [Vulkan regression](../bin/std/modules/prism/tests/cases/integration/finalgather.scale.swg).
- Evidence: a shared ArcadeGlow tape compares Prism with NRD RELAX 4.18.0 in Vulkan Release. The
  filters are close at frame 16. RELAX has lower late pixel error and Prism has lower frame-to-frame
  variation through the six forced scale changes. GPU timestamps include each filter's passes and
  leave the shared rays outside the timed interval.
  [ArcadeGlow RELAX comparison](../bench/render-benchmark/reports/prism-nrd-relax-arcade-glow.md).
- Evidence: a later RTX 4050 Laptop Vulkan Release run feeds the same diffuse gather, depths and
  normals to both filters on ArcadeGlow, CourtyardPorch and UplinkSilver, with a camera move and
  six scale changes. The fixed-size settled mean luminance error against the shared raw average
  is 1.55, 2.41 and 1.60 codes in Prism and 0.82, 1.19 and 1.00 in RELAX. Through ArcadeGlow's
  scale changes, the luminance variation between reprojected images is 0.11 to 0.15 codes in
  Prism and 0.40 to 0.62 in RELAX. Stricter history matching by normal improves settled detail,
  while the variation on a stationary ArcadeGlow rises from 0.05 to 0.21 codes even when the new
  matching is limited to still pixels. A same-pixel history lookup after the camera stops has
  a similar trade-off. Keep the static variation and the first visible frame as separate scores
  when testing a reconstruction that retains converged details.
- Evidence: weighting the wide gather taps by local coverage reduces the late pixel error on
  that same capture from 2.444 to 2.233 RGB codes and the one-pixel gradient error from 0.767 to
  0.751. The mean jump at a scale change increases by 0.008 code. Using cubic reprojection instead
  produced conspicuous temporal variation on the settled view.
- Next: report the deviation per pixel beside the mean change, with the borders apart, and a map
  of it. A column that stays high is a silhouette along the border, as on the right of ArcadeGlow.
- Evidence: after a camera stop, more pixels are darker than the settled image than brighter:
  5.0 % against 1.8 % beyond 3 codes in ArcadeGlow, 4.5 % against 2.2 % in Ribbons, where the wall
  between the strips is mottled by the emissive light. In Sponza both are near 5 % and lie on
  edges.
- Evidence: after a turn of 60 degrees in 40 frames, the image at the stop differs from the settled
  one by 1.0 to 2.5 codes, and still by 0.5 to 1.3 after 16 frames. The gathered light and the
  ambient occlusion carry it, along silhouettes: 5.8 codes on edges against 1.2 and 0.1 on flat
  surfaces in Porch. The gathered light shows a dark line on one side of each column and a bright
  one on the other, and patches 40 pixels wide on the floor that entered the view.
- Evidence: on ArcadeGlow in Vulkan Release, the gather had at least 90 % coverage and hid a
  brighter world-probe estimate for 69 % of the dark outliers one frame after a pan and strafe.
  The median history length of the dark pixels was 28, so history length alone missed many of
  them. Keeping some of the probe light when recently moving receivers lose light reduces the
  wall pixels more than eight levels too dark from 2.58 to 1.02 % over the first ten frames after
  a 22-degree turn. A faster 40-degree turn goes from 3.21 to 1.53 %, with some more bright outliers.
  The mean gradient of the settled image stays within the spread of two baseline runs.
  [Camera-motion regression](../bin/std/modules/prism/tests/cases/integration/finalgather.motion.swg).
- Evidence: the length of a history grows to its maximum during a motion whose weight averages
  about 15 frames. Bounding the length by the inverse of that weight, or by twice it, changes
  nothing after the stop (1.70 and 1.69 against 1.70): the histories of `temporal.comp` are not
  what settles slowly.
- Next: the debug views pass through the anti-aliasing too, and the lines along silhouettes look
  like its history rebuilding the edges. Measure the same turn without it before touching the
  gather for motion.
- Evidence: Sponza of the PrismLumen protocol runs in the same benchmark: error 5.66 against Cycles
  (Lumen 18.0), deviation 0.06 and p99 0.5. Its right curtain is the one large difference:
  green 18 codes against 1.1 in Cycles and 0.3 in Lumen. Without the light scattered from behind
  the sheet it falls to 6.6. The west lamp hangs behind this curtain. The reference may ignore
  diffuse transmission: check how Blender imported the fabrics before changing Prism.
- Evidence: the lit shades of ShadeWarm and ShadeCool were the most unstable surfaces of the
  rooms: deviation 3.8 and 4.2 codes (p99 over 16 still frames), 11 % of the image beyond one
  code. The light behind a sheet was the plain sum of the probe rays of eight frames. Each cell
  now keeps a running mean over 32 frames of rays at its own rate (`sheetBlend`, folded by
  `probeschedule.comp`): deviation 0.8 code, 1.3 % beyond one code, frame-to-frame change 0.12 to
  0.02, error 3.4 to 3.2, and 1.6 to 1.5 at the stop of a fast turn. A reader fetches two tables
  instead of eight. RicePaper and Lanterns have no emitter and do not use these cells.
- Next: the mean follows a change of light behind a sheet in about 32 frames, against 8 before.
  Measure it once the benchmark can switch a lamp (std.prism.119).
- Evidence: a still image drifts slowly, which the deviation over 16 consecutive frames (0.06 to
  0.17 code) does not show. Two settled frames differ by 0.2 to 0.4 code 50 frames apart and 0.3
  to 0.7 code 250 apart, in patches about 40 pixels wide: the size of a tile of the gather after
  its filter. Over BounceLamp, UplinkSilver, Porch and Cove between frames 750 and 1000: 0.26 code
  50 apart, 0.39 code 250 apart, 99th percentile 0.97, 1.1 % of the pixels beyond one code.
- Evidence: what does not cause it, each tried alone: the cells frozen after 140 frames (0.25), the
  probes frozen (0.27), twice the rays (0.25: the still history averages longer where the frames
  are noisier, so the settled drift hardly depends on the ray count), no history of the gather
  sectors (0.24), no jitter of the tile grid (0.33, worse), the anti-aliasing, the emissive
  lights, the traced reflections and the occlusion. A still history of 24 frames gives 0.72 and
  12.5 % beyond one code. The change detectors of the gather history were the one cause found
  (std.prism.119): 0.21 without them, 0.23 as committed.
- Evidence: the gathered light of one frame, without history, deviates by 6.7 codes of 71 in
  BounceLamp and 4.6 of 22 in UplinkSilver over 64 frames. A mean over 33 pixels keeps 70 % of
  it: the noise is at the scale of a tile, not of a pixel. Consecutive frames correlate by 0.21
  to 0.27, and not beyond. Twice the rays multiply it by 0.67.
- Next: the remaining drift is that noise through a history of 140 to 200 frames. Lower the noise
  of a frame at the scale of a tile: a wider filter between the probes of neighbouring tiles
  where their receivers agree, rays drawn toward the sectors that carried light (the sector
  history only weights them today), or a reservoir per receiver.
- Evidence: the error at the stop of a fast turn splits in two. On edges 2.2 to 4.8 codes at the
  stop and 1.0 to 2.2 after 16 frames; without the anti-aliasing 1.7 to 3.9 and 0.7 to 1.5. On
  flat surfaces 0.8 to 1.7 then 0.45 to 0.9, with or without it. The anti-aliasing carries about
  half of the edge error, and the gather all of the flat one, in the same 40-pixel patches.
- Evidence: tried and not kept, a wider filter between tiles after motion (neighbour tiles at full
  weight while the recent motion `state.w` is high): the mean error at a stop went from 1.91 to
  1.76 codes, the pixels over 8 codes from 2.64 to 2.12 %, and the error on flat surfaces stayed
  at 1.70 against 1.66. A first trigger on the pixel history length never engaged, since that
  length stays at its maximum in motion.
- Next: the work-area driver also loads a scene as the viewer does (`-streamed true` for deferred
  mesh buffers and images, `-fallbacks true` for the fallback shaders, `-animate true` to play
  the first clip a sixtieth of a second a frame) and prints `View.virtualShadowStats` and
  `View.cookStats`; `prismbench` has none of the three. `tools/scopemcp.py`, `scopestats.py` and
  `scopeshot.py` drive `swagscope.exe --mcp` (open a file, run `prism.view.frameStats`,
  `prism.view.virtualShadows`, `prism.animation.set`, grab the window): the only way found to
  measure a scene as the application draws it.
- Next: the work area holds the measures to move into `prismbench`: `drift.py` (still frames 50
  and 250 apart after 600 frames), `turnsplit.py` (edges and flat surfaces at a stop), `step.py`
  (the step of std.prism.119), `rawstat.py` (64 consecutive frames without history).
- Done when: the list of the 44 rooms is in the repository (only their number is written today, and
  Canopy is not among the 59 archived views), and one command compares two builds on them for
  error, bias, noise, response and time per pass.
- Related: std.prism.018, std.prism.036, std.prism.061

- Evidence: ArcadeGlow Vulkan Release at 640 by 376, with the same gather ray schedule. World-guided
  directions and a same-plane consensus for dark outliers reduce the share of wall pixels more than
  eight levels too dark in the ten frames after a 22-degree pan from 2.43 to 2.13 %. Guiding alone
  measures 2.32 %. On the two lateral paths, the same threshold over the first twelve frames of
  visibility near the pillars goes from 4.74 to 4.31 % and from 6.18 to 5.51 %. The consensus lowers
  the strong bright outliers on those paths relative to guiding alone. Blending the world probe
  estimate in the material lowers the dark rate further after the pan and raises bright outliers
  during lateral motion. An opposing pair of taps is less reliable than three agreeing taps on the
  same plane on the return path.

### std.prism.130 — Bring the best of current real-time global illumination to Prism

- Evidence: a study of published systems (December 2026) gives these costs for diffuse indirect light.
  No source gives a time on an Intel Arc. The Xbox Series S is the nearest machine.
  - id Tech 8: 2.11 ms on Series S at 900p.
  - Frostbite surfels: 2.5 ms on Series X at 1440p.
  - Assassin's Creed Shadows: 5.22 ms on Series S at 900p.
  - Lumen: 4 ms at High and 8 ms at Epic on consoles at 1080p, with reflections and fog.
- Evidence: the systems under 3 ms share three rules. They do not shade inside the gather ray, they
  bound the length of the rays, and they trace about a quarter of a ray per pixel or less. Prism
  follows the third rule only.
- Order, by expected gain against cost, with the entry that holds each item:
  1. One lasting world cache of light, shaded apart from the rays within a budget (id Tech 8, SHaRC,
     GI-1.0, the World Cache of Lumen): std.prism.114.
  2. Cheaper rays on Xe: opaque first, no shared memory around ray queries: std.prism.110, 125.
  3. A fixed ray budget, spent where the history is short or the light changes: std.prism.118, 119, 120.
  4. A directional result read with the normal of the pixel, and short contacts: std.prism.121.
  5. Noise made for the filter that follows it (FAST): no entry yet, test it in `sampleNoise`.
  6. A directional far field that ends the gather rays after a few meters. Lumen leaks light into sealed
     rooms with it, so check `sky-sealed` first.
  7. Reservoirs of light samples per cache cell, after item 1: std.prism.036.
  8. One probe cascade per frame: std.prism.116, 118.
- Evidence: not retained: ReSTIR GI per pixel with a full denoiser, surfels, radiance cascades and
  distance field tracing. Each costs more than the budget of a small GPU or needs over 200 MB.
- Evidence: the presentations of Lumen (2021 and 2022), Assassin's Creed Shadows and the next
  Call of Duty were read through extracts only. Read them before copying a constant.
- Sources: [id Tech 8](https://www.advances.realtimerendering.com/s2025/content/SOUSA_SIGGRAPH_2025_Final.pdf),
  [Frostbite](https://advances.realtimerendering.com/s2024/content/EA-GIBS2/Apers_Advances-s2024_Shipping-Dynamic-GI.pdf),
  [GI-1.0](https://ar5iv.labs.arxiv.org/html/2310.19855),
  [SHaRC](https://github.com/NVIDIA-RTX/SHARC/blob/main/docs/Integration.md),
  [kajiya](https://github.com/EmbarkStudios/kajiya/blob/main/docs/gi-overview.md),
  [FAST](https://media.contentapi.ea.com/content/dam/ea/seed/presentations/seed-id3-2024-spatio-temporal-sampling-paper.pdf),
  [Intel ray tracing guide](https://www.intel.com/content/www/us/en/developer/articles/guide/real-time-ray-tracing-in-games.html),
  [Lumen costs](https://dev.epicgames.com/documentation/en-us/unreal-engine/lumen-performance-guide-for-unreal-engine).
- Done when: the diffuse indirect light takes at most 4 ms at 960x720 on the Arc, and each item above is
  in Prism or rejected with its measure.
- Related: std.prism.036

### std.prism.131 — Make the cost of the virtual shadow pages follow what moves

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
  slots instead of 1296. The slot planner is described in std.prism.100.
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
      readback all go away, as the Next of std.prism.100 asks. The CPU then only sends the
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
- Done when: the animated Bistro exterior spends under 4 ms a frame on its shadow pages at
  960x720 on the Arc with none waiting, and a scene of 2000 moving instances stays within the
  budget of item 2. A static frame spends under 1 ms on the whole virtual shadow path (marks,
  allocation, culling) and draws no page. The commands recorded for the pages do not grow with the
  number of meshes or of pages. No CPU work and no readback grows with the pages.
- Related: std.prism.098, std.prism.100

### std.prism.132 — Fix the defects a reading audit found in the indirect light

- Evidence: five readers went through the shaders of the gather, its history, the probes and the
  emissive lighting, and a second reader checked each finding against the code. All 24 were
  confirmed by reading. Runtime results are recorded next to the corresponding findings.
- Leads, gather placement and trace:
  - `traceTriangleLight` normalized a zero edge when every vertex was at or under the receiver's
    horizon. In Vulkan Release on an RTX 4050 Laptop GPU, the integral returned NaN for both a
    triangle under the horizon and a coplanar one. Both now return zero, and `traceMeshIrradiance`
    rejects invalid weights before adding them to the resampling sum. The regression also covers
    an edge clipped at the receiver and a lit triangle above the horizon. See std.prism.114 for
    the separate report of a missing emissive bounce in Cove.
  - `gatherprobe.glsl:13` and `:44`, `temporal.comp:182`: the plane distances of `planeSupport`,
    `probeSupport` and `gatherNeighborhood` use the normal-mapped G-buffer normal
    (`forward.frag:244`). On a mapped or smooth-shaded wall, points of the same plane reject each
    other from a tilt of 9 to 15 degrees: no sector history, no neighbour tile, and pixels given
    to the probes times the occlusion. Publish a geometric normal from the depth with each
    receiver and use it for the distances only.
  - `gatherprobe.glsl:47`: the radial weight of `probeSupport` is in world footprints while the
    receivers are spaced in pixels; at 75 degrees of incidence the old sectors keep 15 % in
    place of 50 %, and the vertical neighbours of `gatherfilter` weigh nothing. Measure the
    offset across the view ray.
  - `gatherplace.comp:127` and `:182`: a tile that keeps one receiver duplicates it, and the copy
    never matches its own sector history: half the rays of such tiles leave the history.
  - `gatherClaim` stamped every claimed cell as refreshed before admitting it to the queue. At
    1869 × 1100 in Vulkan Release on an RTX 4050 Laptop GPU, Sponza attempted 34,530 to 39,572
    claims in each of 84 measured frames against 32,768 slots. A refused claim now restores its
    old timestamp. The regression fills all but one slot and checks the admitted cell and the
    cell immediately after it.
  - `gatherScreenTrace` now initializes `diffuseTransmission` to zero when it returns a hit from
    the reflectance buffer. A Vulkan Release dispatch on the RTX 4050 Laptop GPU verified the
    accepted hit and its zero transmission. This path supplies the software gather and frames
    without a hardware acceleration structure.
- Leads, history (`temporal.comp`):
  - `:122` and `:400`: the gather and occlusion histories are read with the linear sampler at the
    jitter-shifted position every frame, with a depth test only: a recursive blur of 5 to 7
    pixels over 200 frames that crosses creases.
  - `:415`: in a still view a silhouette pixel loses its history once per jitter cycle (support
    of 0.25 or more), and the reset spreads into the surface.
  - `:503`: the share of the kernel on the surface divides the history length, so creases,
    silhouettes and thin parts never reach the long history.
- Leads, probes:
  - `probes.glsl:589`: the lookup goes black at full coverage when the probes that keep weight
    hold under 10 to 20 % of the cell. A candidate for the dark stains.
  - `probes.glsl:536`: the Chebyshev weight switches within less than the noise of the stored
    mean distance.
  - `probetrace.comp:158`: with the emissive pass on, each probe hit lights itself with one
    unbounded area sample.
  - `probeupdate.comp:188`: after a lighting edit the old light leaves the probes as 0.3/n.
- Leads, emissive reservoirs:
  - `restir.comp:543`: the spatial reuse counts empty, shadowed neighbour reservoirs in M: a
    dark, noisy fringe on the lit side of each shadow.
  - `restir.comp:412`: the luminance bound of the filter erases the history when the taps of the
    frame are dark, and is one deviation whatever the tap count.
  - `restir.comp:336`: in a still view the filter and the temporal reuse read the history of the
    same pixel only, so the jitter restarts the history of edge pixels.
  - `restir.swg:55`: the shadow rays of the emissive pass stop at clear panes while the gather
    drops the emission it finds behind them.
  - `raytrace.glsl:1127`: a shading normal that faces away from the eye zeroes the whole emitter
    light, diffuse included.
- Next: start with the NaN guard and the geometric normal for the plane distances, which touch
  the most pixels, and measure each on the 44 rooms with `drift.py` and the stop error
  (std.prism.128) before keeping it.
- Done when: each lead is fixed with its measure or rejected with it.
- Related: std.prism.114, std.prism.119, std.prism.128

### std.prism.133 — Explain the look of the Bistro exterior

- Evidence: the scene draws flat in Swag Scope (procedural sky, noon): no shadow of the sun on
  the street, bright lines along the foot of the walls and the kerbs. The shadow pages are not the
  cause: with the clip paused every asked page is cached (432 of 432) and the look is the same.
- Lead: the file comes from `FBX2glTF v0.9.7`. Its directional light (`directionalLight1`, node
  2, color 0.73 0.58 0.38, intensity 150) has a rotation of 28.8 degrees about X, so along the
  local -Z of glTF it travels upward, (0, 0.48, -0.88). The node sits at (0, 18.45, 10.14), and
  the direction from there to the origin, (0, -0.876, -0.482), is exactly its local -Y: the
  exporter keeps the FBX orientation of lights. Headless without a sky the walls are lit
  from below and light passes under them, which gives the bright lines. In v0.9.7,
  `ReadLight` in `src/fbx/Fbx2Raw.cpp` attaches the
  light without rotating it, and `src/gltf/Raw2Gltf.cpp` copies the node rotation unchanged.
  The two ancestors in this GLB have identity rotations. Autodesk documents local -Y as the
  FBX light axis.
- At noon `prepareFrameEnvironment` uses only the authored light's horizontal bearing.
  `frameSun` emits downwards (Y = -0.940) and replaces that light in the light grid.
- Lead: the `direct` and `unshadowed` diagnostics of Swag Scope show a dark cloud-like image on
  this scene, not its surfaces.
- Evidence: at rest in Swag Scope (1280x800, High, Arc) the frame takes 84 to 87 ms of GPU:
  forward 13.7, emissive samples 12.8, adaptive final gather 11.4, virtual shadow marks 9.4,
  traced reflection trace 6.3, lit scene copy 6.0, traced reflections 4.4, g-buffer 4.1.
- Next: decide the rule for lights from this exporter once the convention is confirmed, then
  look at the sun of the sky and the two diagnostics.
- Done when: the street shows the sun and its shadows as the reference pictures of the scene do,
  or each lead is explained.
- Related: std.prism.131

### std.prism.135 — Cull instances and cluster groups hierarchically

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
- Related: std.prism.094, std.prism.098

### std.prism.138 — Give the visibility buffer room for every visible triangle

- Evidence: visibility identifiers hold 31 bits (`visibilitybuffer.swg`); a frame past that limit
  falls back to the per-draw path (std.prism.098).
- Next: measure when a dense scene reaches the limit, then widen the identifier (64-bit payload
  with depth) or page the identifiers by bucket.
- Done when: a scene past today's limit stays on the visibility buffer with the same pixels.
- Related: std.prism.098

### std.prism.139 — Pick a render scale for a weak GPU

- Evidence: in a warm Windows Bistro capture at the settled view, the graphics queue was busy
  for a median 37 ms per frame over 198 frames. The G-buffer pass averaged 6.9 ms and had the
  largest total, ahead of the forward pass at 5.2 ms and emissive samples at 4.3 ms. Measure the
  graphics pass at fixed render scales and separate raster work from barriers before changing it.
  A separate orbit capture started at 739×384 internal pixels for a 1478×768 output, the 0.5
  scale floor.
- Evidence: at High, `maxPixels` is 1920x1080 (`rendersettings.swg`), so Swag Scope rendered the
  Bistro exterior at its full 1280x800 on the integrated Arc, about 85 to 95 ms a frame at rest.
  About 70 ms of that frame scales with the pixels (forward, final gather, emissive samples, traced
  reflections, histories, anti-aliasing).
- Evidence: four alternating fixed-scale captures of the settled Bistro at High, with 1478×768
  output, gave median sums of GPU pass times of 48.2–48.3 ms at 739×384 and 70.2–86.2 ms at
  1109×576. At the larger size, `forward` averaged 13.0–14.2 ms, `emissive samples` 9.6–12.5 ms,
  `g-buffer` 9.5–12.0 ms, `adaptive final gather` 8.3–9.8 ms and `traced reflection trace`
  8.3–9.2 ms. The `forward` timing includes the visibility-buffer resolve, opaque draws and the
  background when enabled. The G-buffer averaged 10.2 ms in both 739×384 captures.
- Evidence: every level but `Reference` now turns dynamic resolution on (`setQuality`). The
  controller follows the GPU time of the frame, or its critical path when the frame is not timed
  (`FrameMeasure.of`), not the interval between presents. It ignores its first 4 frames, so a
  test of a few frames keeps its size. `Reference`, the render benchmark (`applyQuality` in
  `prismbench.swg`) and `probecourtyard.swg`, which renders 124 frames at High, keep a fixed size.
  A device that holds `targetMs` (16.6 ms) stays at the largest size.
- Next: measure the Bistro exterior at High on the Arc, at rest and in motion, with the scale the
  controller settles on. It should stop at the preset's `minScale` (0.5).
- Next: a crossed step changes the render size, and the histories at that size start over
  (`RenderGraph.isHistoryValid`): the final gather, the emissive lighting, the reflections and the
  fog converge again from one frame. Reproject them across a change of scale, or keep the
  histories at the largest render size, and measure the noise after a step.
- Next: let the host give its own `targetMs`. A viewer such as Swag Scope may aim at 33 ms where a
  game aims at 16.6. Classify the device (integrated, shared memory, `deviceLocal` heap size) only
  to start a weak one at its `minScale`, so the first frames do not wait for the controller.
- Done when: the Bistro exterior at High on the Arc renders below its window size by default and
  holds a stated frame budget, a discrete GPU keeps its native resolution, and a step of the scale
  leaves no visible burst of noise.
- Related: std.prism.034, std.prism.082

### std.prism.140 — Skip the emissive lighting where emitters do not matter

- Evidence: the emissive ReSTIR runs as soon as a surface emits (`renderer.lighting.swg`), at full
  render resolution, with a camera ray for metals and materials the G-buffer does not cover. On the
  Bistro at noon it costs 12.1 ms of samples and 2.5 ms of filtering, though the sun and the
  exposure probably make the garlands negligible (not checked in the debug view).
- Next: measure the share of the emissive term in the final image at noon, then skip the effect,
  or the tiles, whose emitted power at the frame's exposure falls under a threshold (a grid of
  the emitters' reach per tile), and offer a half-resolution mode. Separate sample, shade and
  filter kernels alone gave no repeatable frame-time gain in fixed-scale Bistro captures.
- Done when: the Bistro at noon spends under 2 ms on emissive lighting with no visible change, and
  the same scene at night keeps its garlands.
- Related: std.prism.107

### std.prism.141 — Stop redoing the work of a still, converged frame

- Evidence: with the clip paused and the camera still, every frame of the Bistro exterior repeats
  work that cannot change the image: the adaptive final gather traces every tile, sky included,
  each frame (15.7 ms), its cell refresh dispatches a fixed `GatherClaims / 64` groups
  (`screenspace.swg`), the page marks run again (1.2 ms), and the lit scene copy rebuilds its
  whole mip chain at full resolution (2.4 ms, `transparentpass.swg`). The traced reflections visit
  every tile (9.5 ms of trace).
- Next: once a history is long, refresh a share of its tiles per frame (one in two, then one in
  four) for the final gather and the traced reflections; skip the sky and empty tiles through an
  indirect list; skip the marks when the depth, the camera and the windows have not moved; limit
  the lit copy to the mips the frame reads, at half resolution.
- Done when: a still converged Bistro frame costs under half of today's 85 ms on the Arc with no
  visible change, and moving the camera brings the full rates back the next frame.
- Related: std.prism.120, std.prism.125

### std.prism.142 — Keep and stagger the classic shadow maps

- Evidence: `retainShadows` is false while the mesh or image streaming has active elements
  (`renderer.frame.swg`), which stays true for a streamed scene, and any pose change drops the
  whole atlas (`viewworlds.swg`). Every cascade follows the camera each frame and no local light
  slows its updates with distance. At Medium the Bistro redraws its 7.2 ms of shadows each frame
  at rest.
- Next: invalidate on the residency events of the streaming, as the virtual pages do, rather than
  on its activity; invalidate a view by the boxes of the instances that moved; update the far
  cascades in turn (the first each frame, the second every other frame, the last two every fourth,
  each read with the matrix it was drawn with); lower the update rate of local light shadows with
  their distance and size on screen.
- Done when: the Bistro at Medium draws no shadow view at rest, and in motion its cascade cost
  falls by half with no visible lag of the near cascade.
- Related: std.prism.022, std.prism.131

### std.prism.143 — Take the rest of the streaming integration off the frame thread

- Evidence: opening the Bistro exterior streams 337 MB of mesh levels and 1.35 million proxy
  triangles into the traced scene. Vulkan reads prepared texture packs into mapped upload buffers.
  Geometry uploads count payload bytes and advance large meshes in pieces. Proxy workers convert
  snapshots of the source geometry. CPU array growth, compaction and these snapshots can still
  move a large amount of data on the frame thread.
- Texture preparation: Vulkan creates streamed images and views on a device executor. The render
  thread admits bounded batches of ready replacements. Retirement waits for the GPU timeline and
  sends native destruction back to the executor. Across three paced lavapipe runs of all 405
  prepared Bistro textures, the median peak of publication falls from 263.1 to 1.9 ms. The median
  peak of the entire streaming job falls from 266.6 to 20.6 ms. Texture planning and admission
  still exceed 5 ms on some frames. The full scene reached the benchmark timeout before its first
  frame on that host.
- Read submission: a paced Bistro texture frame spent 22.25 ms of stream preparation dispatching
  reads to sources. The Vulkan texture loader now submits selected batches on a worker and keeps
  cancelled packs alive through their outstanding reads. In paired lavapipe runs with two Swag
  workers and one llvmpipe worker, median peak submission falls from 7.93 to 1.26 ms and detail
  arrives in 2.80 s instead of 3.21 s. Some frames still spend over 5 ms in total streaming. The
  wider worker configuration has a higher median detail time in the paired runs.
- Frame boundary: visibility emits demand. Vulkan residency plans for images, meshes and pages
  run on a renderer scheduler outside the frame graph. The device admits ready changes between
  graphs, and admits streamed bottom levels by completed submission tickets. The admission clock
  stops between operations. Vulkan allocation, reclamation and scheduling can still exceed it.
- Loader contention: on the full Bistro, a geometry loader batch took 72.99 ms elapsed and
  0.052 ms of frame-thread CPU. Frame-boundary admission now skips busy loaders, and workers
  validate mesh pack indices and prepare their sources before the device takes the results.
- Transfer tickets: Vulkan records asset copies on a worker and submits ready batches with a
  timeline value separate from the frame's value. Prepared textures keep their mapped reads.
  Mesh levels, cluster pages and ray proxies commit after their upload tickets complete. In the
  full lavapipe Bistro run, the peak streaming phase falls from 24.60 to 16.60 ms and detail
  arrives in 107.22 s, compared with 170.61 s in the earlier run. Frame 32 spends 10.78 ms
  in preparation with zero time recorded in writes.
  A synchronous control compiled from the same source reached a 49.27 ms peak and had
  settled 291 of 405 textures at its last sample before the 250 s cutoff.
- Asset I/O uses one pool shared by the residency policies. Recorded Vulkan batches submit
  on the worker with their own timeline, independently of draw submission. Admission and
  publication still run between frame graphs. On the Arc at 1280×800 in High and 16 MiB per
  upload budget, completed runs without a long driver stall reached full detail in 14.2 to
  14.6 s with the new path, against 15.2 to 16.6 s before. A separate run of the new path exceeded
  the 120 s cutoff with one 116.8 s frame spent in the driver compiler (std.prism.021).
- The Scope viewer from the authored Bistro scooter camera exposed a later visual completion
  than the asset benchmark. At 20.8 s the scooter, awnings and foliage still used placeholders
  before the change. With view-driven mip requests and initial tails published before upgrades,
  those surfaces show their textures at the same time and render size. In a separate slow
  control run the synthetic acceleration warmup was still active at 52.9 s. While it was active,
  the software final gather, reflections and emissive passes pushed GPU frames up to 520 ms.
  Streamed-only scenes warm the top level and record their real bottom levels on the worker.
  The view uses probes and screen-space lighting while hardware tracing is pending.
- Overlapped frames can start CPU preparation with the published assets while the previous
  graph finishes. `Renderer.serviceStreaming` lets the render owner advance uploads between
  draw requests while simulation publishes through `WorldHandoff`. A native Vulkan integration
  test reaches full texture detail with completed transfer tickets before any draw.
- Two before-and-after Swag Scope Release comparisons used the Bistro scooter camera and
  the same viewport, with the run order reversed for the second pair. Relative to the last
  capture of the first control, the center of the image stayed within 15 RGB levels of mean
  error from 8.5 and 9.0 s with the new path, against 11.8 and 14.1 s before. The first image
  took longer in the new runs, and final lighting convergence and GPU frame time varied.
- Evidence: in four warm-cache Bistro openings, the last streamed file read and decode ended
  4.9–8.1 s before the opening streaming milestone. The device was still running the streaming
  pump and traced-scene update in its final service step. Identify what keeps `streamingNeedsService`
  true during that tail, and separate publication that changes the image from retirement.
- Evidence: reserving append capacity for traced proxy geometry reduced the transfer volume from
  2.00–2.11 GB to 1.21–1.29 GB over 26–28 batches. In the matched longer captures, the geometry
  transfers ended at 6.9 s and 5.3 s, and the opening settled at 14.1 s and 9.7 s, respectively.
  The hardware probes started before the last geometry transfer in both captures. With adaptive
  native batching, the same 1,591 Bistro proxies took 118 batches at a 1.245 ms GPU budget and 71
  at 4.995 ms. The last native batch completed within 20 ms of the streaming milestone in the
  earlier completed captures. The first batch's recording can still dominate this path
  (std.prism.021).
- Next: measure between-graph publication on a hardware device, isolate the worst driver calls,
  and move dedicated allocation retirement off that path while keeping it charged through
  completion. Write mesh deliveries into mapped buffers from the loader and lend the source
  geometry to proxy workers. Size the traced CPU arrays from the proxy levels of the headers or
  split them into fixed pages. Cook the proxy hierarchies with the levels.
- Done when: no frame of the Bistro opening spends more than 5 ms of the frame thread on
  streaming, measured from `prism.view.frameStats` jobs in Swag Scope.
- Related: std.prism.024, std.prism.141

### std.prism.144 — Explain the pixel a paged frame draws apart from its synchronous upload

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

### std.prism.146 — Keep Vulkan shader compiler types behind the device layer

- Evidence: `View.open` and `View.start` publicly expose `Vulkan.Shader.ICompiler` in
  `view/view.swg`. `tests/cases/functional/boundary.swg` now exempts that file as backend
  orchestration, while the module contract still places graphics API names under `src/device/`.
- Next: trace the view's device-selection path and decide whether `View` belongs to backend
  orchestration; then align its public compiler option, the boundary test and the device-layer rule.
- Done when: the public view signatures and the boundary test enforce one documented backend
  boundary while an application can still provide its shader compiler.

### std.prism.147 — Reuse per-view pass storage

- Outcome: `Renderer.resetViewPasses` clears the recorder, pane, blend, shadow and filter arrays
  after the preceding view has submitted its lists. The next view keeps their buffers and starts
  with cleared per-view state. The renderer tests check buffer reuse and multiview submission.

### std.prism.148 — Reduce the time to open a graphics device for an interactive view

- Evidence: a warm-cache Bistro opening in a fresh Swag Scope process on Windows presented its
  first frame at 2.32 s. The Prism View thread spent 867 ms inside `vkCreateInstance`, 220 ms
  reading the graphics pipeline cache file, and 98 ms creating the native pipeline cache object.
  The first submitted frame included 191 ms declaring passes and 167 ms uploading scene resources.
- Evidence: in two same-process Bistro pairs, the first `vkCreateInstance` took 771–820 ms and
  the second took 6–12 ms. A shared-instance prototype removed the second call and the instance
  setup around it, 11–17 ms in total. The first presented frame varied more than that saving.
  The interactive views keep independent instances.
- Outcome: once the adapter is chosen, a worker reads the pipeline-cache file while the view
  creates the device and opens the shader cache. In four Bistro openings the 176–197 ms read
  overlapped 110–125 ms of setup, leaving 61–81 ms of wait before native cache creation. The file
  is replaced atomically when saved. Variance across openings masked any first-image gain.
- Next: investigate the cost of the first Vulkan instance in a fresh process. Compare moving work
  before the first open request with repeated scene opens at the same camera and resolution.
  Measure time to first presentation and time to settled streaming separately.
- Done when: warm openings measurably reach the first presented frame sooner with the same
  rendering features and without delaying an unrelated view or retaining resources after close.
- Related: std.prism.024, std.prism.026

### std.prism.149 — Match raster material inputs in traced coverage

- Evidence: `TracedVertex` stores UV0 and no vertex color. `traceAlphaCoverage` therefore reads
  UV0 for base color and opacity and omits vertex alpha. Raster coverage selects the coordinate
  set of each map in `materialTexCoord` and multiplies by `COLOR_0.a` in `evaluateBaseColor`.
  The traced surface and emissive triangle records likewise use UV0 for their maps.
- Next: extend the masked fixture with a texture on UV1 and a separate mask driven by vertex
  alpha. Compare the raster mask with the software and hardware trace results before changing
  the traced vertex and material records.
- Done when: both traversals agree with raster coverage on the fixtures, and traced color and
  emission sample the authored coordinate sets in resident and streamed geometry.
- Related: std.prism.020, std.prism.028, std.prism.122

### std.prism.150 — Preserve tangent handedness in mirrored ray hits

- Evidence: `forward.vert` and `visibility.glsl` flip the tangent sign for mirrored instances.
  `traceSurface` uses the object tangent's sign after transforming its direction to world space.
  Mirroring along X therefore flips the world-space Y contribution of a tangent-space normal
  tilted toward positive bitangent in the traced result.
- Next: extend the mirrored normal-map fixture to read a secondary hit from each traversal.
- Done when: the raster and both traced paths tilt the normal to the same side for ordinary and
  mirrored transforms, for both signs of the authored tangent.
- Related: std.prism.020, std.prism.112

### std.prism.151 — Reject invalid cells before reusing fog history

- Evidence: in `volumetricfog.comp`, a point behind the previous camera can project to an
  in-frame UV. `fogSliceOf` clamps its negative depth to `near` and selects the first slice.
  The history also checks the negative extinction sentinel after trilinear filtering, where
  it can be hidden by valid neighbors and contaminate their color and extinction.
- Next: test a turn that places froxels behind the previous camera and a silhouette that
  exposes an unlit cell beside valid history. Check previous clip depth and each contributing tap.
- Done when: both cases reuse only valid previous froxels and ordinary stationary interpolation
  remains continuous.
- Related: std.prism.032, std.prism.034

### std.prism.152 — Keep the bloom mean at the edges of odd levels

- Evidence: exact tap weights for the storage-buffer downsample in `bloom.comp` give an input
  mean of `1/81` for a unit impulse on a 9 by 9 level. A top-left impulse gives `41/2048`
  after downsampling and a bottom-right impulse gives `1/256`. The centered bloom fixture
  does not exercise the asymmetry from edge clamping and the fixed two-texel stride.
- Next: extend the bloom energy test with corner impulses at odd and even sizes. Revisit the
  kernel coverage and edge weights on the measured cases.
- Done when: corner and interior impulses retain the same mean through the chain within the
  bloom energy test's tolerance.
- Related: std.prism.020, std.prism.153

### std.prism.153 — Reuse overlapping bloom downsample taps

- Evidence: the storage-buffer path in `bloom.comp` reads 52 values from 36 distinct interior
  coordinates per output texel. The shared-box prototype reduced median bloom time by 19 to
  22 percent on Sponza on Intel Arc. [Bloom measurements](../bench/render-benchmark/reports/intel-arc-pixel-cost.md#experimental-reuse-of-bloom-downsample-boxes)
- Next: find the first divergent dispatch at 903 by 903 using repeated raw level readbacks.
  The prototype and the baseline both diverged on repeats at that size, so isolate that case
  before timing the shared path again.
- Done when: the shared path matches a repeatable reference at odd and even sizes and reduces
  median bloom GPU time on Sponza.
- Related: std.prism.152

### std.prism.154 — Resolve visible triangles that cross the camera plane

- Evidence: `visibilityBarycentrics` starts by dividing each original clip-space vertex by its
  `w`. Hardware clipping can still produce a visible polygon when one original `w` is zero.
  For clip vertices `(0, 0.5, -1, 0)`, `(-0.5, -0.5, 0, 1)` and `(0.5, -0.5, 0, 1)`,
  the point at NDC `(0, -0.25)` survives clipping and has barycentric weights of `1/3` each.
  The visibility resolve reads the original vertices and divides by zero at that pixel.
- Next: compare forward and visibility-buffer shading for a textured triangle whose first
  vertex moves through the camera plane. Reconstruct the weights without dividing by the
  individual vertex depths, or retain the clipped interpolation data for the resolve.
- Done when: the ordinary visibility path and the compute raster's hardware tail retain
  finite attributes and gradients throughout the crossing and agree with forward shading.
- Related: std.prism.028, std.prism.138

### std.prism.155 — Mark the virtual shadow pages receivers sample after normal offset

- Evidence: `lightVirtualPlace` applies the configured `ShadowSettings.normalOffset` in texels.
  `VirtualShadowMaps.writeRecord` passes it through, but `virtualMarkAround` uses a fixed
  two-texel guard. With a receiver at light-space X 109.9 on a 112-texel page and an offset of
  four texels along X, the marks stop at 111.9 and the shader samples the next page at 113.9.
- Next: add a receiver next to a page boundary with a normal displacement beyond two texels.
  Use the configured displacement to bound the requests and check the page actually read.
- Done when: after the allocation settles, receivers with valid large offsets get their fine
  shadow page across the boundary and the default-offset fixture retains its page budget.
- Related: std.prism.100, std.prism.131

### std.prism.156 — Integrate downward fog rays through the base height

- Evidence: `opticalDepth` in `volumetricfog.comp` and `lightMediumTransmittance` in
  `lights.glsl` split rays that start below the base height. A descending ray starting above
  it keeps integrating the exponential below the base, where the profile specifies constant
  density. At density 0.1, falloff 0.5, start two units above base and a 12-unit vertical descent,
  the computed optical depth is 29.61 instead of 1.1264.
- Next: add analytic upward, downward and horizontal segment checks, then share the piecewise
  integral between surface directional lighting and fog scattering.
- Done when: both paths give the same finite transmittance for segments that cross the base in
  either direction and agree with the constant-density limit.
- Related: std.prism.032

### std.prism.157 — Keep dense HDR alpha tails within the blend range

- Evidence: the weights attachment of `AlphaResources` is `Rgba16Float`. For 64 tail fragments
  with decoded radiance 59,904, alpha near 0.9 and depth near 0.1, the shader sums a numerator
  of about 78,610 and a denominator of 1.312. `alpharesolve.frag` clamps the overflowing
  numerator to 65,504 and resolves roughly 49,917 instead of 59,904.
- Next: read the raw tail attachment and HDR resolve in a dense emissive card fixture with
  repeated equal colors and reversed submission. Compare accumulation formats or scaling
  without losing faint layers.
- Done when: the tail stays finite and retains the reference HDR color and alpha in the dense
  case, while the existing sparse transparency fixtures retain their coverage.
- Related: std.prism.028

### std.prism.158 — Keep exact opaque hits in hardware for transparent visibility

- Evidence: `traceTransparentVisibility` forces `gl_RayFlagsNoOpaqueEXT` for any guarded ray.
  The TLAS already forces only simplified instances with a positive error offset to report
  opaque candidates, as `traceHardware` relies on. `traceCandidateGuarded` never skips an
  instance with a zero offset.
- Evidence: the candidate classification flags now come from the TLAS record offset.
  `traceTransparentVisibility` still spells out the instance and primitive reads before its
  alpha test. Check whether the compiled shader already defers those loads to candidates with
  coverage.
- Next: compare the transparent near-field query with and without the ray-wide flag on a
  streamed scene with both exact opaque blockers and guarded proxies. Check the visibility
  results before timing the pass.
- Done when: the query keeps the same results for exact blockers, guarded proxies and masked
  or blended hits, and guarded frames spend less GPU time in transparent visibility.
- Related: std.prism.028, std.prism.074, std.prism.125

### std.prism.159 — Keep reused emissive samples tied to their light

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
- Related: std.prism.031, std.prism.107, std.prism.132

### std.prism.160 — Choose transparent visibility taps by lobe before depth

- Evidence: `transparentVisibility` in `forwardocclusion.glsl` picks the closest depth from
  the two grid receivers before checking whether the tap stores diffuse or reflected visibility.
  At fragment depth 10, a diffuse tap at 10.01 suppresses a reflected tap at 10.02 even with a
  reach of 0.1. The spatial filter in `transparentvisibility.filter.comp` similarly picks
  by placement and depth before checking the lobe.
- Next: exercise crossing diffuse and metallic blended cards whose depth order changes within
  the filter footprint. Select the nearest compatible tap and compare against isolated cards.
- Done when: each visible card retains valid visibility on either side of the crossing and
  the filter never borrows the other lobe's signal.
- Related: std.prism.028

### std.prism.161 — Match raster sidedness when choosing transparent ray receivers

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
- Related: std.prism.028, std.prism.150

### std.prism.162 — Count each reused reflection ray once

- Evidence: `tracedreflections.resolve.comp` rejects off-grid sample addresses to keep clamping
  from counting a bright ray twice. The rotated pattern can repeat an interior address after
  rounding. At 75 degrees and unit spread, zero-based taps 6 and 11 both round to `(1, -2)`.
  The duplicate can count as the second brightest ray and defeat the isolated-firefly bound.
- Next: inject a single bright ray at the repeated address of an interior 12-tap resolve.
  Compare a unique-address pattern or a deduplicated gather at matching sample budgets.
- Done when: a repeated address cannot disable the firefly bound, and distinct bright rays
  still retain their light.
- Related: std.prism.109

### std.prism.163 — Keep temporal upscaler locks finite across exposure changes

- Evidence: `upscale.comp` rescales the saved lock luminance by the current-to-previous
  exposure ratio and writes the product of luminance and remaining lifetime to `Rgba16Float`.
  A retained lock of 40,000 with a twofold exposure increase and a decay of one eighth writes
  70,000, beyond the finite range of the history format. Its next bilinear read can carry an
  infinity into the lock comparison, or a NaN when the lifetime reaches zero.
- Next: build a narrow HDR feature that leaves a lock, then step exposure by one stop as the
  feature flattens. Read both the weight and color histories before tone mapping.
- Done when: the history stays finite and a valid HDR lock keeps its intended lifetime and
  color through the exposure step.
- Related: std.prism.034

### std.prism.164 — Keep GPU streaming coverage from wrapping

- Evidence: `instancecull.comp` adds per-instance coverage to a 32-bit word per primitive in
  units of 1/65,536. With 65,536 measured instances of the same primitive at full coverage,
  the sum wraps to zero while the separate maximum scale remains positive. `GpuCulling.readDemand`
  forwards that zero to the image and mesh priority calculations.
- Next: read back demand for a shared primitive below, at and above the wrap point. Compare
  a saturating sum with a wider accumulator, keeping the coverage available for the host's
  per-view weighting before the priority cap.
- Done when: adding measured coverage cannot lower the reported coverage, including in
  low-weight views, and ordinary scenes keep their current streaming priorities.
- Related: std.prism.024, std.prism.135

### std.prism.165 — Reconstruct local exposure at the actual edge cell centers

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
- Related: std.prism.033

### std.prism.166 — Preserve local exposure when bilateral weights are tiny

- Evidence: `localLuminance` in `tonemap.frag` floors the denominator at 1e-6 while keeping
  the weighted log luminance unchanged. When the four cells all have center and filtered logs
  of -4 and the pixel has log luminance 8, the weights sum to 2^-24. The shader returns
  about -0.238 instead of -4. With a global log of -4 and local strength 1, the shader
  applies a two-stop darkening although the local and global estimates agree.
- Next: exercise a small HDR highlight between map samples. Compare stable normalization
  with an explicit global fallback when there is too little support for a local estimate.
- Done when: equal local and global estimates produce no exposure correction at any pixel
  luminance, and the low-support case stays finite and stable.
- Related: std.prism.033, std.prism.165

### std.prism.167 — Reuse triangle classification across cluster raster routing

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
- Related: std.prism.028, std.prism.098, std.prism.138

### std.prism.168 — Combine visibility permutation bits within each tile

- Evidence: every covered pixel with a nonzero resolve group in `visibilityclassify.comp`
  atomically ORs its group bit into the mask word owned by its 8-by-8 workgroup. A full
  tile with a single permutation issues 64 atomic operations to set the same bit.
- Next: compare reducing permutation bits within the workgroup or subgroup before publishing
  each mask word. Include uniform and mixed tiles, group indices across word boundaries,
  empty pixels, invalid records and partial edge tiles.
- Done when: the tile masks, decoded pixels and optional counters match the current pass
  and classification is faster on representative scenes.
- Related: std.prism.028, std.prism.138

### std.prism.169 — Reuse the base probe ray directions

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
- Related: std.prism.023, std.prism.117, std.prism.125

### std.prism.170 — Keep per-sample coverage in the tone-mapped MSAA resolve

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
- Related: std.prism.019, std.prism.028

### std.prism.171 — Clip glossy glass history against the current receiver surface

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
- Related: std.prism.028, std.prism.064

### std.prism.172 — Keep distant glass and shadow depth guides representable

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
- Related: std.prism.022, std.prism.028, std.prism.069

### std.prism.173 — Share cube texel work across the irradiance coefficients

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
- Related: std.prism.019, std.prism.091

### std.prism.174 — Reuse overlapping taps in the glossy glass spatial filter

- Evidence: `glassreflections.spatial.comp` reads a placement and a packed depth and
  radiance sample for each tap of its 3-by-3 filter. A full interior 8-by-8 workgroup
  on a single pane visits 576 tap addresses across its invocations, with only 100
  distinct addresses. It also decodes the same packed guides in several invocations.
- Next: compare staging a tile and its one-cell halo once per workgroup against the
  direct reads. Profile dense planar panes and sparse or folded panes, where the direct
  path can stop early, and compare the filtered radiance, coverage and inverse depth.
- Done when: the filter preserves its edge and layer rejection and runs faster in the
  dense case without increasing the cost of the sparse case.
- Related: std.prism.028, std.prism.171

### std.prism.175 — Keep near ray hits under scene translation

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
- Related: std.prism.022, std.prism.023, std.prism.074

### std.prism.176 — Preserve cutout coverage in the Vulkan BC7 base level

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
- Related: std.prism.024, std.prism.149

### std.prism.177 — Keep narrow directional shadow disks from collapsing to a ray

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
- Related: std.prism.022, std.prism.035

### std.prism.178 — Accumulate open-ray moments for traced bent normals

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
- Related: std.prism.023, std.prism.035, std.prism.064

### std.prism.179 — Mark each virtual shadow page once per guard rectangle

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
- Related: std.prism.100, std.prism.131, std.prism.155

### std.prism.180 — Keep normals finite when skinning flattens a surface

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
- Related: std.prism.025, std.prism.181

### std.prism.181 — Preserve tangent handedness through mirrored joints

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
- Related: std.prism.025, std.prism.150, std.prism.180

### std.prism.182 — Keep occlusion mip selection consistent when maps are shared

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
- Related: std.prism.020, std.prism.034

### std.prism.183 — Include the full extent of odd-sized cooked texture levels

- Evidence: `TextureCook.halve` floors the destination dimensions but
  `filterRows` reads fixed pairs starting at the first row and column. An odd
  dimension greater than one loses its last texel. A 5-by-1 linear data texture
  with codes (0, 0, 0, 0, 255) cooks to (0, 0) and then 0, while the normalized
  area average is 51. The filter feeds both raw and compressed packs.
- Next: use the area-weighted transmission downsample as a reference for odd
  extents. Check raw and compressed texture packs, including single-axis extents,
  sRGB color, normal channels and cutout alpha, and account for existing cooked packs.
- Done when: every source texel contributes to the coarse levels, and even-sized
  inputs retain their expected output and fast path.
- Related: std.prism.020, std.prism.024, std.prism.176

### std.prism.184 — Match the viewport-edge blend to the refracted mip footprint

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
- Related: std.prism.020, std.prism.028

### std.prism.185 — Fuse aligned transmission mip reductions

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
- Related: std.prism.020, std.prism.028, std.prism.153
