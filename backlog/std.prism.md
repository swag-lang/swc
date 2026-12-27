# `std/prism`

`prism` is the 3D rendering module, the counterpart of `std/pixel` for 2D. It owns the scene
model, asset import, the renderer, and the GPU abstraction under them.

## Backlogs by area

| Backlog | Work |
| --- | --- |
| [Virtualized geometry](std.prism.geometry.md) | Prism’s Nanite-like geometry path, with GPU culling, clusters, the visibility buffer and hierarchical LOD. |
| [Global illumination](std.prism.gi.md) | Indirect lighting, probes, radiance caches, reflected light, emissive sampling and signal reconstruction. |
| [Scene import](std.prism.import.md) | Coverage, diagnostics and scale validation for Maya, Blender and GoZ. |
| [Materials and transparency](std.prism.materials.md) | PBR material models, decals, water, vegetation, transparent passes, refraction and scene-specific material comparisons. |
| [Post-processing and display](std.prism.postprocess.md) | Exposure, tone mapping, camera effects, temporal upscaling, render scale and HDR output. |
| [Shaders](std.prism.shaders.md) | Correctness and performance work on the shaders, including material sampling, visibility, temporal reconstruction and post-processing. |
| [Shadows and light shapes](std.prism.shadows.md) | Classic and virtual shadow maps, shadow-caster submission, projected light shapes and direct-light penumbrae. |
| [Streaming and cooking](std.prism.streaming.md) | Mesh and texture residency, demand, virtual texturing, texture cooking, and background asset delivery. |
| [Validation and benchmarks](std.prism.validation.md) | Reference images, benchmark scenes, software oracles, and renderer test coverage. |

## Model formats

Prism imports glTF, USD, OBJ, FBX, COLLADA, 3D Studio, 3MF, STL, PLY, ZBrush GoZ,
Autodesk Maya (ASCII and Binary) and Blender. These formats are left out on purpose, so no entry tracks them:
Alembic, STEP, IGES, X3D and VRML, LightWave,
AutoCAD DXF, AMF, OFF, MagicaVoxel and MikuMikuDance. An application can still add one with
`Scene.registerImporter`.

## Names of the shaders

The shaders of Prism were written in GLSL, and are now in Swag. An entry of these backlogs that names `x.glsl`, `x.comp` or `x.frag`
speaks of the GLSL of its time, with its line numbers. The same code is in `x.swg`, or in the file of the same
`shaders` folder that declares the function named.

## Renderer architecture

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
  `runtime` under [language.parallelism.md](language.parallelism.md), so every Swag program
  gains it.
- A frame is a dependency graph of short jobs scheduled by `Core.Threading.TaskGraph`
  (std.core.064), and the render graph of passes is part of that same graph, not a
  separate scheduler: CPU jobs such as culling or command recording and GPU passes are nodes with
  data edges. Nothing in Prism blocks a worker to wait for another job.
- Schedule independent work where it can overlap other frame work. Batch small operations when
  scheduling and publishing a batch costs less than scheduling each operation. Keep work
  inline when dispatch and handoff would cost more than the overlap saves. Reuse the latest
  valid result when the consumer can tolerate its age and a newer result is still pending.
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

## Renderer and device

### std.prism.004 — Validate GPU presentation on Linux

- Tags: #test #validate #gpu #linux #3d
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

- Tags: #feature #conformance #3d
- Evidence: `Prism.Scene.load` selects an importer from a registry shaped like the `std/pixel`
  codecs. The built-in `Prism.Gltf.Importer` reads `.gltf` and `.glb` into a scene model that
  carries what modern glTF content uses: the node tree with cameras, punctual lights,
  `EXT_mesh_gpu_instancing` instance lists and `KHR_node_visibility`; meshes with every texture
  coordinate set a material reads (up to `TEXCOORD_3`), `COLOR_0`, sparse accessors, and
  `KHR_mesh_quantization` attributes decoded to floats; materials with every ratified material
  extension, `KHR_texture_transform` and `KHR_materials_variants`; textures with their samplers.
  Points, lines, line loops and line strips become the marks of their mesh (std.prism.198).
  Extensions the document uses and the importer does not read are listed in
  `Scene.ignoredExtensions`; a required one still fails the file. Both meshopt extensions are
  decoded by `Prism.Meshopt`, `KHR_draco_mesh_compression` by `Prism.Draco.GltfDecoder` and
  `KHR_texture_basisu` by `Pixel.Image.decode` without a registered decoder; `EXT_texture_avif`
  plugs in through `Prism.Gltf.registerDecoder` (`src/import/gltf/decoders.swg`), which also
  replaces a built-in decoder, and has none yet.
  Published Khronos samples for each feature are fixtures of `gltf.khronos.swg`. Animations,
  skins, morph targets and up to four `JOINTS_n`/`WEIGHTS_n` sets import (std.prism.025);
  `KHR_animation_pointer` channels import when the scene model has their property, and the extension is
  listed as ignored otherwise.
- Evidence: all 353 documents of the Khronos Sample Assets import. Over that set the importer
  ignores `KHR_materials_scatter`, `KHR_materials_retroreflection`, `EXT_lights_image_based` and the
  metadata of `KHR_xmp_json_ld`. Triangle counts agree with trimesh on every document it could
  compare, hidden nodes and strips aside.
- Evidence: specular-glossiness materials convert to a metallic-roughness material without metal, whose
  specular color is their reflectance (`gltf.images.swg`). The two bottles of SpecGlossVsMetalRough match in a
  CPU render, highlights and reflections aside.
- Evidence: scattering and retroreflection stay out of the material model for now, by choice, because
  files rarely use them. `KHR_materials_scatter` and `KHR_materials_retroreflection` are listed as
  ignored (`gltf.extensions.swg`).
- Next: import the scenes of the benchmark ladder that are not Khronos samples.
- Done when: every scene of the benchmark ladder whose extensions have decoders imports.
- Related: std.prism.013, std.prism.streaming.001, std.prism.025, std.pixel.image.082, app.scope.model.001, app.scope.model.005

### std.prism.008 — Prove the deterministic CPU render on Windows

- Tags: #test #validate #rendering #windows #3d
- Evidence: `Prism.CpuDevice` renders through `Prism.SoftGpu` and the CPU goldens under
  `std/modules/prism/tests/goldens` pass in Release on Linux. No Windows run exists, and the
  recorded images and hashes come from Linux only.
- Next: run `python tools/tool.py coverage --configuration release --suite goldens --workspace std --module prism`
  and the `softgpu` determinism tests on Windows (std.softgpu.001), and record every pixel that
  differs.
- Done when: the Prism golden pass is green on both hosts without a tolerance.
- Related: std.softgpu.001, std.prism.010, std.prism.082

### std.prism.010 — Share the Vulkan frames of Prism with the OpenGL GUI (done)

- Tags: #feature #optim #gpu #3d
- Outcome: Prism exports dedicated color allocations and two binary semaphores per slot. Pixel
  imports them on a matching OpenGL driver and GPU and releases each image after its last draw.
  Scope uses shared images whenever both APIs support the exchange and retains CPU frames for
  incompatible drivers. The native integration test checks repeat draws and resize.
- Related: std.prism.004

### std.prism.011 — Add a Direct3D 12 device backend

- Tags: #feature #gpu #windows #3d
- Evidence: Direct3D 12 is the native explicit API on Windows and the reference for some
  drivers and tools.
- Next: implement `Prism.IDevice` in `src/device/d3d12/` and share its output with the OpenGL GUI
  through `WGL_NV_DX_interop2`, or by moving the GUI to the same device.
- Done when: the same scenes render through Direct3D 12 on Windows with no change above the
  device layer.
- Related: std.prism.010

### std.prism.013 — Draw alpha modes and vertex colors (done)

- Tags: #feature #conformance #rendering #3d
- Evidence: the importer fills `Prism.Material.alphaMode` and `alphaCutoff` and
  `Prism.Primitive.colors` (`COLOR_0`, linear RGBA), but `Prism.Renderer` drew every primitive
  opaque and ignored vertex colors, so masked foliage, glass and vertex-painted models rendered
  wrong.
- Outcome: the frame follows std.prism.materials.003. Opaque and masked surfaces lay depth in a prepass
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
- Related: std.prism.006, std.prism.materials.003

### std.prism.014 — Record draw commands in parallel

- Tags: #optim #concurrency #3d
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
  `ForwardPush` overrides.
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
- Related: std.prism.geometry.001

### std.prism.021 — Compile shaders and pipeline states without hitches

- Tags: #optim #concurrency #gpu #startup #3d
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
  runs one compilation per calling thread, so the jobs compile in parallel. On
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
- Evidence: interactive draws can keep resident geometry visible with a neutral pipeline while
  the exact material is cooking. A miss in the neutral pipeline cache still calls regular Vulkan
  pipeline creation synchronously during draw preparation, even with cached shader stages.
- Evidence: during the Treatment Station demo on Vulkan lavapipe, the preparation counters stayed
  at 103 queued and two active native material pipelines over repeated polls. The camera had a
  frame, textures and meshes reported no pending cooks, and parts of the scene remained in
  fallback shading.
- Next: replay the demo with a cold native cache and record queue age, shader key, pass and
  native compile time. Check whether the opening view can prioritize the pipelines it draws
  while every pending material keeps its fallback. Verify queue completion and a navigable
  viewport on lavapipe and a hardware Vulkan device.
- Next: keep the exact material cook pending for a cold geometry layout and measure the first
  neutral pipeline separately. Prepare the required raster state off the frame path and verify
  the fallback still draws. Separate the initial base-geometry priming time from later frame
  hitches in the same capture.
- Next: state the attachments of the fixed graphics passes (output, copy, background, the
  environment filters), which still specialize their variant at the first draw: 7 variant misses
  on the Sponza first frame. Material permutations that depend on the frame's state (fog,
  ambient occlusion, probes) still compile on the frame path when material pipelines are not
  deferred. Reduce the remaining cost of trace variants for mixed materials and give the
  shaders in Swag a DXIL backend beside SPIR-V when Direct3D 12 comes.
- Done when: opening every showcase scene compiles nothing on the frame path, and a second run
  loads every pipeline from the cache.
- Related: std.prism.010, std.prism.011, std.prism.materials.002, std.prism.materials.003

### std.prism.025 — Animate skins, morph targets and nodes

- Tags: #feature #optim #gpu #rendering #3d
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
- Evidence: benchmark of 2026-12-11 (std.prism.validation.001), each scene posed with the clips the Sample
  Viewer selects at time zero: the animation tier scores a mean FLIP of 0.0131 with IoU 0.994
  (0.692 at rest pose in the first run); Fox 0.0033, MorphStressTest 0.0046, InterpolationTest
  0.0090, AnimatedMorphCube 0.0104. RiggedFigure 0.0237, BrainStem 0.0188 and CesiumMan 0.0188 differ by
  a defect of the reference, not of Prism: the Sample Viewer turns skinned normals by the mesh
  node's world transform a second time (std.prism.validation.001).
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
- Evidence: clips also animate node visibility and the properties of materials, lights and cameras
  (`AnimationPath`, `KHR_animation_pointer`). Materials are shared by the copies of a scene in one
  world, and their shaders are chosen at upload for everything the clips can turn on. On an idle
  four-core machine, 102 400 static nodes and no animated material add 0.4 us per frame to the
  material tables; 256 animated materials take 0.16 ms, and a clip that moves no node poses none (`stress/animation.properties.swg`).
- Evidence: a view follows an animated camera without the render world holding it: the pose gives its
  node and its optics, and `OrbitCamera.lookThrough` looks from there, perspective or orthographic
  (`cpu.orthographic.swg`). `Renderer.setVariant` shows the material variants (`cpu.variants.swg`).
- Lead: the shift of a lens (`Camera.xShift` and `yShift`, from the film offset of FBX and the aperture
  offsets of USD) is in the projection of the camera, but a view that looks through it stays centered.
  It needs a center in the rays that about fifteen shaders rebuild from depth, in the light grid and in
  the shadow cascades, which all assume one on the axis.
- Next: give Prism reflection probes placed by nodes as a new `NodeItem` kind. Allow an importer
  to supply a probe's authored capture and its influence volume (std.prism.gi.007).
- Next: measure the Animator on an idle machine and against the frame budget, then
  cut the CPU work the measurement shows (the hierarchy and the joint poses use full 4x4
  products of affine matrices); compare frames with the glTF Sample Viewer at fixed times in the benchmark.
- Done when: every animation-tier scene plays as in the glTF Sample Viewer, and a thousand
  skinned characters animate within frame budget.

### std.prism.026 — Report the cost of every pass and job

- Tags: #feature #optim #test #3d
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
- Related: std.prism.validation.001

### std.prism.027 — Keep debug drawing apart from the renderer

- Tags: #refactor #design #api #3d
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
- Decision: the debug path targets the explicit device contract and Vulkan only. Its shaders
  read push constants and the bindless buffer table; a device without native bindless tables, storage buffers and indirect draws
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
  SPIR-V for Vulkan 1.2, and each vertex and fragment pair links.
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

### std.prism.030 — Ground the Vulkan backend on generated bindings and a shader toolchain

- Tags: #refactor #gpu #build #3d
- Evidence: the owner made Vulkan the one backend of Prism and removed OpenGL (Direct3D 12 may
  follow, MoltenVK for macOS). `Prism.Vulkan` (`src/device/vulkan/api/`) holds bindings generated by `tools/std/vulkan/generate-bindings.py`
  from the Khronos `vk.xml` pinned by tag `v1.4.309` and SHA-256; `Vulkan.Loader` builds global,
  instance and device dispatch tables, and `Vulkan.PipelineLayout` turns a merged `Vulkan.Shader.Layout`
  into descriptor set layouts. `swc`, which Prism contains, compiles the shaders from
  Swag to SPIR-V, and `Vulkan.Shader` reflects bindings (with image dimensions), push constants and interface
  variables. `ShaderCache` keeps the binaries on disk.
  `Prism.VulkanDevice` (`src/device/vulkan/`, mapped in its `README.md`) implements the whole
  contract on lavapipe: dynamic rendering, synchronization2, timeline semaphores per queue,
  descriptor indexing tables, depth clip control for -1 to 1 clip depth, a memory sub-allocator,
  deferred destruction, MSAA resolve, mipmaps by blits, timestamps, and a `VkPipelineCache` saved
  beside the SPIR-V cache. Every Prism and Swag Scope test that draws runs on it under the
  validation layer, tag `integration.renderer.vulkan`, and fails on any validation message.
- Decision: Vulkan owns its shader toolchain under `Vulkan.Shader`. Both its pipeline layout
  API and the Prism device consume that namespace.
- Decision: the shaders are in Swag, and nothing else. A stage gives its own bindings and locations, so nothing is
  remapped by name ([design](../docs/design/shaders/README.md)).
- Decision: a shader is an asset of the assets cook cache (std.assets.001, std.prism.streaming.001 Stage 4b),
  keyed by its text with line endings normalized, its stage and the version of the code that `swc`
  generates for shaders. This replaced the earlier SHA-256 key
  (`swag.shader.key.1`) and its precompiled directory, whose key left the compiler out.
- Decision on shipping: the shader compiler is part of Prism, so every program can compile what its
  tiers miss. A device with `compileShaders` off runs from its cook tiers, among them the baked set (`VulkanDeviceOptions.bakedShaders`,
  `SWAG_PRISM_SHADERS`, or `prism-shaders` beside the executable) that
  `tools/std/prism/shaders/bake-shaders.swgs` produces; a material permutation the set lacks
  draws with the neutral permutation of its pass.
- Decision: every device of a process resolves its tables through `Vulkan.Loader.process`, the one
  loader of the process.
- Next: package the baked set with Swag Scope. It needs, first, a name that fits the publication
  rule of `AGENTS.md` (shipped executables directly in one folder, app sidecars prefixed with the
  stem): the device looks for `prism-shaders` beside the executable, which every Prism
  application of that folder would share, so either the set is one shared Prism sidecar or Swag Scope
  names `swagscope-prism-shaders` through `VulkanDeviceOptions.bakedShaders`. Second, coverage:
  the cook key holds the device features of the prelude (storage textures, ray queries), so a
  set baked on one device misses the stages of a device with other features; the bake must run
  once per feature combination, or the prelude must stop varying the key. Third, a publication
  step: bake on each host from the committed sources, and list the set's files with their sizes
  and SHA-256 beside them. Then: encode the lists of one submission as
  parallel jobs; reversed depth; HLSL or Slang input and DXIL output for Direct3D 12; MoltenVK
  through the portability enumeration extension already generated.
- Done when: Prism renders the showcase scenes through Vulkan on lavapipe and a GPU with zero
  validation messages, and a shipped Swag Scope draws them from its baked set.
- Related: std.prism.010, std.prism.021

### std.prism.032 — Light outdoor scenes with a physical sky, aerial perspective and fog

- Tags: #feature #gpu #rendering #3d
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
- Evidence: Treatment Station's sky material also stores a sun color and brightness.
  `Environment.daylightImage` gives the importer a dome aimed at the authored sun, and the
  directional light keeps its own illuminance. The panorama has no visible solar disc to
  carry the authored appearance.
- Next: let the background show a disc with scene-authored direction, color and angular size.
  Test that changing its visible brightness preserves the imported light's direct illuminance.
- Evidence: Treatment Station supplies separate fog inscattering and directional inscattering
  colors. Prism can carry its reference height and density falloff while the fog color comes
  from the renderer's sky and lights.
- Next: add scene-level inputs for authored inscattering color and a directional lobe driven
  by the imported sun. Check color versus depth for opaque, translucent and sky pixels at
  fixed height and density.
- Next: add atmospheric transmittance, multiple scattering and aerial perspective after Hillaire
  (2020). Fog the reflections of transmissive glass, and blended surfaces past `maxDistance`,
  which read only the volume. Return the light the medium scatters to the surfaces it dims. Measure
  the passes on a discrete GPU.
- Done when: Sponza shows haze over distance and light shafts through the arcades at noon and in
  the afternoon, with the same atmosphere lighting opaque and transparent surfaces.
- Related: std.prism.shadows.001, std.prism.gi.001, std.prism.gi.002

### std.prism.039 — Draw volumetric clouds

- Tags: #feature #gpu #rendering #3d
- Evidence: a physical sky (std.prism.032) still shows an empty sky; outdoor scenes of current
  engines raymarch clouds that shade the sun and the sky.
- Evidence: the serialized sky material in the Treatment Station demo supplies cloud tint,
  opacity and scroll speed. The importer can reconstruct the horizon and zenith colors, while
  the viewport's owned panorama has no animated texture layer.
- Next: allow scene-authored sky layers with a texture, tint, opacity and time-varying UVs.
  Test their ordering against the dome and solar disc while retaining the imported directional
  light and the separately configured sky contribution to scene lighting.
- Next: raymarch a cloud layer from weather and detail noise textures (after Schneider's Nubis
  and Hillaire's cloud model), lit by the sun with multiple-scattering approximation and by the
  sky, reprojected over frames at a quarter of the pixels; cast the clouds' shadow onto the scene
  and the fog through a shadow texture.
- Done when: a sunlit scene shows clouds that move, light and shadow the ground consistently, at
  a cost a mid-range GPU affords.
- Related: std.prism.032

### std.prism.044 — Overlap compute with graphics and alias transient memory

- Tags: #optim #memory #concurrency #gpu #3d
- Evidence: the render graph derives cross-queue waits, and the Vulkan device uses a dedicated
  compute queue when available. Independent graphics passes can submit ahead of the first pass
  that waits on compute. A consumer waits for its latest required producer on each queue,
  allowing later independent producer work to overlap. Ray scene builds and the G-buffer run on
  graphics. In a multi-view batch, ray builds read uploads and reuse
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
- Evidence: on Intel Arc, the render graph releases probe relocation
  and atlas blending after culling and returns their inputs and volume to graphics before
  shading. On the fixed Bistro Scooter view at 1328x747 High, the G-buffer overlaps the blends
  by 0.93 ms at the median across 210 frames. GPU frame extent rises from 55.67 to 57.77 ms
  and display rate falls from 17.39 to 16.98 FPS. The Vulkan queue comparison matches pixels
  over repeated probe updates and passes synchronization validation. The asynchronous path
  provides the cross-queue handoff needed to investigate the rest of the probe update.
- Evidence: on Intel Arc, the full probe update now starts on compute as soon as the ray scene is
  ready. The Vulkan ray tables, acceleration structures, material textures and environment radiance
  support concurrent reads. The graphics handoff orders uploads and builds before tracing, and the
  return orders lighting and the next frame's writes after tracing. At the same fixed Bistro Scooter
  camera, 1328x747 High, after 146 textures settled, the hardware trace overlapped the G-buffer by
  4.51 ms at the median across 213 frames. Its timed pass grew from 1.74 to 5.48 ms. The full GPU
  frame fell from 59.85 to 56.67 ms at the median and from 66.21 to 62.95 ms at p90. The display rate
  rose from 16.41 to 17.21 FPS (+4.9%). The stabilized captures differed by 0.70 luminance levels
  on a 255-level scale. The Vulkan queue test compares exact pixels for software and hardware rays.
- Baseline: before moving the blends, every timed pass of a Release Vulkan Crytek Sponza
  camera orbit at 1280x720 on Intel Arc ran on graphics and the median GPU
  extent was 25.7 ms. The pool reuses lifetimes in declaration order, and the first use of a
  resource assumes the queue of that pass. Moving probe updates beside geometry requires
  dependencies for pool reuse, histories across frames and graphics uploads. Measure the
  full GPU extent to account for barriers and contention.
- On the fixed Bistro Scooter view at 1328x747 High, the probe update is 2.27 ms
  and the independent camera geometry is 6.49 ms, summed per frame before taking
  their medians on graphics. The final gather reads this frame's G-buffer
  and its result is needed by opaque shading. Its cell and world-cache refreshes
  write data for later frames and take 2.73 ms together.
- Next: carry the queue and completion ticket of imported resources across uploads
  and frames, including separate color and depth ownership for targets. Validate
  upload-to-build and previous-frame read-to-rebuild dependencies for the ray scene
  on distinct queue families. Measure submission cost and the full GPU frame on Sponza
  and while streaming. Keep the
  gather cache refreshes outside this frame's shading
  dependencies by waiting at their first reader in the next frame.
  Heaps only grow, so a resize keeps the largest heap; resources used on several queues are not
  placed, and the aliasing wait covers all earlier commands rather than the passes that used the memory.
- Done when: on a GPU with an asynchronous compute queue the frame time falls measurably on
  Sponza with all lighting on.
- Related: std.prism.026

### std.prism.050 — Describe the view's settings and diagnostics to the host that shows them

- Tags: #refactor #dedup #ui #api #3d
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

### std.prism.057 — Recover from device loss and locate GPU faults

- Tags: #bug #crash #investigate #robustness #gpu #3d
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

- Tags: #optim #concurrency #gpu #3d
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
- Evidence: on Intel Arc at 1280x720, a Release Crytek Sponza orbit through a headless
  `Prism.View` measured a 26.0 ms median readback wait and a 25.7 ms median GPU extent.
  With up to two requests pending, one frame still spent 52.9 ms in two readback waits
  on the device thread before the next submission.
- Evidence: a dedicated timeline waiter now wakes the CPU readback path when a copy is ready.
  The view keeps at most two pending copies and publishes the newest completed pixels and
  their pose together. In alternating 96-request Crytek Sponza orbits at 1280x720 on Intel
  Arc, the steady captures recorded no blocking readback job after the change, against
  38.5 ms median per recorded wait before it. The closest runs by median GPU extent
  (23.4 and 23.8 ms) delivered all 96 images in 2.75 and 2.47 s, respectively.
- Evidence: Scope retains its displayed OpenGL texture while up to two Vulkan targets
  progress. The view publishes a shared image and its pose after the graphics timeline
  reaches the ownership transfer. In nine High Crytek Sponza orbits per variant at
  1317x599 on Intel Arc, the median interval between the last GPU pass of one frame
  and the first pass of the next fell from 12.0 to 0.37 ms. Pass declaration began
  before the previous GPU frame finished in 755 of 777 calibrated adjacent frames,
  against zero of 497 before. GPU render time varied between captures, so use the
  timeline intervals to assess the overlap separately from the displayed frame rate.
- Next: on a GPU that runs beside the CPU, compare the frame rate and the CPU and GPU timelines
  of the fox and the cube grid with frames overlapping and drawn one after the other. Measure
  the present-to-display interval and the input-to-photon latency through
  `VK_KHR_present_id` and `VK_KHR_present_wait` where available, select the present mode
  (FIFO, mailbox, immediate) and the number of frames in flight per use, and start CPU work for a
  frame as late as the measured GPU time allows.
- Done when: a camera moving at constant speed shows even frame intervals under load, and the
  measured input latency is reported and lower than with the default queue depth. Submission
  can continue while an older image finishes whenever a compatible slot is available.
- Related: std.prism.026, std.prism.postprocess.002

### std.prism.059 — Render stereo views for XR headsets

- Tags: #feature #gpu #rendering #3d
- Evidence: `Prism.View` renders one camera per target, while headsets need two views per frame
  with their own projections, at a fixed refresh rate.
- Next: render both eyes in one pass through `VK_KHR_multiview`, share culling, shadows and
  probe updates between them, and present to an OpenXR swapchain with its predicted poses;
  keep the temporal passes and the upscaler per eye.
- Done when: a glTF scene displays in an OpenXR runtime at the headset's refresh rate without
  dropped frames on a mid-range GPU, with the shared passes recorded once.
- Related: std.prism.postprocess.002, std.prism.058

### std.prism.062 — Run Prism on macOS through MoltenVK

- Tags: #feature #gpu #build #3d
- Evidence: Vulkan is the only backend, and macOS exposes Metal only. std.prism.030 lists
  MoltenVK through the portability enumeration extension, but no target owns the port.
- Next: open the device through MoltenVK with `VK_KHR_portability_enumeration` and
  `VK_KHR_portability_subset`, gate the features it lacks (ray queries, some descriptor indexing
  limits) through the existing device features, and present to a Metal layer.
- Done when: the showcase scenes render on macOS on Apple silicon with zero validation messages,
  and the features MoltenVK lacks fall back as on other devices without them.
- Related: std.prism.030, std.prism.gi.005

### std.prism.082 — Finish the quality levels: techniques that no level enables yet

- Tags: #feature #optim #gpu #rendering #3d
- Evidence: every level of `RenderSettings.setQuality` enables what a scene or a device can make
  free (fog only where a medium exists, emissive lighting only where a surface emits, the GPU
  culling and light clusters only on a device with compute), `High` and `UltraHigh` add temporal
  anti-aliasing and traced reflections, and `RenderQuality.Reference` turns every history, clock
  and GPU-only path off for tests and captures. Two things still belong to no level. The traced
  sun shadow (std.prism.gi.006) restarts its single ray per pixel on uncovered surfaces, 0.0170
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
- Related: std.prism.geometry.001, std.prism.gi.001, std.prism.materials.003, std.prism.gi.006

### std.prism.088 — Isolate renderer history between scenes

- Tags: #bug #design #test #rendering #api #3d
- Evidence: a `Renderer` keeps probe state and the temporal screen-space and fog histories when
  another scene is uploaded, so a second image on the same renderer differs from the same image on
  a new one. The goldens that depend on history therefore create a renderer per image, and the
  first frame of each renderer bakes the studio environment.
- Next: decide between a documented reset of the histories on upload and a public reset call, and
  add a test that renders scene A then scene B and equals B on a fresh renderer.
- Done when: one renderer renders any sequence of scenes with the output of a fresh renderer.
- Related: std.prism.validation.008

### std.prism.141 — Stop redoing the work of a still, converged frame

- Tags: #optim #gpu #rendering #3d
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
- Related: std.prism.gi.035, std.prism.gi.040

### std.prism.147 — Reuse per-view pass storage

- Tags: #optim #memory #rendering #3d
- Outcome: `Renderer.resetViewPasses` clears the recorder, pane, blend, shadow and filter arrays
  after the preceding view has submitted its lists. The next view keeps their buffers and starts
  with cleared per-view state. The renderer tests check buffer reuse and multiview submission.

### std.prism.148 — Reduce the time to open a graphics device for an interactive view

- Tags: #optim #gpu #startup #3d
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
- Related: std.prism.streaming.001, std.prism.026

### std.prism.187 — Prepare eager scene resources before device upload

- Tags: #optim #concurrency #gpu #startup #image #3d #streaming
- Evidence: the first Crytek Sponza frame in a Release Vulkan view on Intel Arc at
  1280x720 spent 4.69 s in `Upload scene resources` with eager import. `Renderer.uploadScene`
  converts and flips decoded images and builds vertex streams in the same loops that
  create device resources.
- Next: time image conversion, geometry stream construction and native upload separately.
  Batch independent CPU preparation on workers and let the device thread consume ready
  batches within the upload budget. Use a valid base representation for the first frame
  and publish the remaining resources as they become ready.
- Done when: the first useful image arrives sooner on the eager Sponza path, full residency
  matches the eager reference, and replacing or closing a scene safely discards pending
  batches within the memory budget.
- Related: std.prism.148, std.prism.streaming.001, std.prism.streaming.132

### std.prism.188 — Prepare draw data in batches before device work

- Tags: #optim #concurrency #gpu #rendering #3d
- Evidence: `prepareDraws` compacts draws and builds sort keys on the device thread while
  resolving pipeline variants. In a Release Crytek Sponza camera orbit on Intel Arc at
  1280x720 the median `draw slots` job was 0.25 ms and submission was 1.48 ms. Pass
  declaration was 0.10 ms, so splitting each declaration would target little work.
- Next: in a draw-heavy scene, measure CPU draw preparation, command encoding and native
  submission separately. Batch keys, level selection and draw records using an immutable
  frame snapshot. Keep pipeline resolution and ordered publication on the device thread,
  and compare grouped workers with the serial path including scheduling and joins.
- Done when: independent preparation overlaps other work before submission and measurably
  reduces the frame interval on draw-heavy scenes, with identical draw and picking results
  and no regression on small scenes.
- Related: std.prism.014, std.prism.058, std.prism.geometry.001

### std.prism.189 — Prepare HUD draw records outside frame declaration

- Tags: #optim #concurrency #ui #rendering #3d
- Evidence: `Overlay.declare` calls the HUD emitter on the device thread. The emitter copies
  the log and statistics, lays out text and writes glyph and rectangle records before upload.
  `Declare overlays` was 0.04 ms at the median in a Release Crytek Sponza orbit on Intel Arc
  at 1280x720, including the other declared overlays.
- Next: batch text formatting, layout, animation and record generation in one worker job.
  Publish completed records and hit areas together for the matching viewport, and reuse
  the latest ready batch when the worker is busy. Compare total CPU work, frame timing
  and pointer response with inline generation.
- Done when: a frame never waits for HUD layout, uploaded records and hit testing agree,
  and publication reduces device-thread work without increasing frame time or adding
  visible interaction lag.
- Related: std.prism.027, std.prism.058

### std.prism.193 — Finish FBX import

- Tags: #feature #conformance #rendering #3d
- Evidence: `Prism.Fbx.Importer` leaves out patches, volume lights, reflection maps and the texture
  layers over the first one, and names them in `Scene.ignoredExtensions`. The scene has no light in a
  volume, no reflection image of its own and one texture per slot.
- Evidence: the face of an area light, or the diameter of its sphere, is one unit of the file times
  the scale of its model, by choice, since no FBX file states a size. Its luminance is its intensity
  over its area, so it lights a far surface like a point light (`fbx.lights.swg`).
- Evidence: NURBS surfaces become polygons (`src/import/nurbssurface.swg`). Their trims, and the skins and
  blend shapes that move their control points, are left out.
- Evidence: the curves of visibility, materials, lights and cameras animate the converted values
  (`tests/cases/functional/fbx.animation.swg`), checked on built documents only. Animated texture
  placements are not read, and a view does not show the offset of the film (std.prism.025).
- Evidence: 6.x reading was checked on version 6100 samples only. File tangents, area lights,
  shininess maps and texture layers were checked on built data only: no sample has them.
- Next: render one textured and one animated character, and confirm the light
  intensity scale and the Stingray property names on real files.
- Done when: those characters look as in an independent viewer.
- Related: std.prism.025, app.scope.model.007

### std.prism.194 — Import the USD features a scene still loses

- Tags: #feature #investigate #conformance #rendering #3d
- Evidence: `Prism.Usd.Importer` leaves these out, and names most of them in
  `Scene.ignoredExtensions`: the animation of dome lights, the trims of NURBS patches and curves, and
  volumes. The environment of a scene is one still panorama. The size of a solid, the faces of a mesh,
  its normals when its points stay, and the display colors and texture coordinates keep the values they
  start with. An instancer that moves becomes one node per instance, up to 16384; one whose instances
  change number, prototype or identifier stays still, as does one inside a prototype. Animated shader
  inputs that would change the texels of an image, turn texture coordinates, move them to other
  tiles or set a constant occlusion are left out by name, and the size of a light keeps the scale
  its node has at the start. A variant set that changes more than material bindings stays with its
  selection. The shear of a moving instanced node is lost. Loop subdivision takes triangles only.
  `interpolateMissingClipValues` is not applied, nor array edits over an attribute that has value
  clips; both are listed. The samples of an edited array are held.
- Evidence: on 3000 random scenes with sparse arcs, composition differs from OpenUSD 26.11 on 72 of the
  2913 that both can compose. It was 102 before the specialized sites were ordered as OpenUSD does, by where
  their arcs are. One cause is that OpenUSD follows the specialized sites of a prim last, and skips an arc
  to a site already reached, while `Indexer` follows them inside of the prims that bring them. The share of the
  72 that it explains is not measured.
  Reduced scenes, where every prim named exists and is a `def`:
  - `A` inherits `/B/Y` and specializes `/B`; `B` and `/B/Y` specialize `F`: OpenUSD has no `/A/Y`.
  - `A` inherits `D` and references `/B/X`, which specializes `D`: `D` is stronger than `/B/X` there, weaker here.
  - `A` references `/D/X` and has a child `Y` that inherits `/C/Y` and has a variant; `C` references `/D/X`:
    the variant is stronger than `/D/X/Y` there, weaker here. No arc specializes.
- Evidence: holding the specialized sites of a nested index until the outer one is done was tried: it removes
  the first case and adds others, for 70 differences, so it is not worth its state alone.
- Next: resolve one of the three with the order of the arcs of `Pcp`, and measure all scenes again.
- Done when: a stage using each feature renders like `usdview`, or names what it lost.
- Related: std.prism.006

### std.prism.196 — Share one mechanism that collects changed objects for batch work

- Tags: #optim #refactor #dedup #concurrency #3d
- Evidence: several systems collect what changed before processing it in a batch, each its own way.
  `RenderWorld` appends slots to a change ring that jobs write with an atomic cursor. `DirtyRecords`
  collects marked table records on one thread, keeps duplicates and sorts them when it writes.
  `RenderWorld.casters` lists the instances of the meshes whose animated materials change their shadow.
  `AnimationRig.livelyItems` lists the items a still pose can change. `VirtualShadows` merges its page
  invalidations after a sort.
- Lead: a dense set would give them stable storage, one mark per object, an atomic append and a state
  bit: a slot array, a packed index list and a per-slot flag claimed with one atomic exchange. Reading
  it would need no sort, and a steady frame no allocation.
- Next: measure `DirtyRecords.write` and `VirtualShadows.mergeInvalidations` on a scene that changes
  ten thousand records per frame. Prototype the set for `DirtyRecords` alone, where a duplicate mark
  costs a sort, and compare both on that scene and on one that changes sixty-four records.
- Done when: the measured callers share the set and none is slower, or the measurements reject it.
- Related: std.prism.025

### std.prism.198 — Finish the points and lines of a scene

- Tags: #feature #validate #rendering #3d
- Evidence: `Mesh.marks` holds the points and lines of glTF, OBJ, FBX and colored point clouds,
  drawn by `src/renderer/marks/` in one pass and one draw call per set and instance. They are
  unlit even when the file gives normals, ignore the base color texture and the fog, keep their rest position
  under skins and morph targets, cast no shadow and are missing from traced reflections. Blended
  sets are not sorted by depth. Point clouds without colors stay lit tetrahedra, four
  vertices and twelve indices each, since points of one color show no relief. FBX NURBS curves, OBJ curves and surfaces
  are counted in `Scene.skippedPrimitives`. A USD export writes `Points` and `BasisCurves`, whose
  sizes in pixels are lost, and a USD import reads both back as shapes.
- Evidence: checked with the CPU renderer (`cpu.marks.swg`) and with Vulkan on lavapipe under the
  validation layer (`integration/marks.swg`). No hardware GPU, Windows host, FBX file with lines from
  an application or Swag Scope window has shown them, and FBX lines were read from built documents only.
- Next: open a file of each format with lines in Swag Scope on a Windows GPU. Then shade points from the depth around them, and measure it against the tetrahedra on a scan
  of several million points. Then add normals and textures if real files need them.
- Done when: an uncolored scan shows its relief as points, and every remaining gap is either read or
  stated in the documentation as a choice.
- Related: std.prism.006, std.prism.193, std.prism.194

### std.prism.202 — Explain the rare frames that take twenty times longer on the Arc

- Tags: #bug #optim #investigate #gpu #3d
- Evidence: in one of ten Swag Scope measures of the still Bistro and its camera path, Prism fell to
  0.8 frames per second for the six seconds of the capture. All passes slowed together: 1,406 ms for
  a frame of about 55, with 286 ms of final gather, 193 of forward and 79 of anti-aliasing. The next
  measure was back to 58 ms. None of ten captures of Unreal checked in the same session, alternated
  with these, holds a frame above 300 ms after its start.
- Evidence: memory use was 2.6 GB of a budget of 18.4, no page was missing, and Windows logged no
  reset of the driver. Earlier measures of older builds met the same slowdown.
- Next: record the clock and the power limit of the GPU beside the frames, then compare a slow capture
  with its neighbors. A clock at its floor points to power; a full clock points to the memory traffic.
- Done when: the cause is known, and Prism avoids it if its submissions trigger it.

### std.prism.204 — One plain number parser for the importers

- Tags: #refactor #dedup #3d
- Next: make `import/usd/textarray.swg` use `import/plainnumber.swg`.
- Done when: one parser remains and the importer tests pass.
- Evidence: the same module has two.
- Related: std.core.086

### std.prism.205 — Make the motion test of the final gather stable

- Tags: #bug #test #flaky #rendering #3d
- Evidence: on Windows, on 2026-12-25, `tests/cases/integration/finalgather.motion.swg:107` fails in every run, in
  release and in devmode, on different checks each time, each by little: the corner step of `duo-blue` and `duo-amber`
  from 4.1 to 4.9 for a bound of 4, the wall stripes of `relay-silver` and `uplink-gold` from 1.01 to 1.23 for a bound
  of 1. Only the integrations of Windows with the Vulkan SDK run it (`integration.renderer.vulkan.long`).
- Evidence: the test of the same file at line 13 failed once in devmode, its dark patches at 2.104 percent for a
  bound of 2.1.
- Evidence: the release after 0.1.1200 was published with this failure, by the choice of the owner.
- Next: see why the rendered frames differ from one run to the next, then set each bound from the frames of many runs.
- Done when: the test passes in a hundred runs of each configuration, or its checks no longer depend on the run.

### std.prism.206 — Explain the merged moving casters that once shadowed otherwise

- Tags: #investigate #flaky #linux #rendering #3d
- Evidence: the integration test of `tests/cases/integration/virtualshadows.swg` near line 451 failed once on Linux, on
  2026-12-25 ("the merged moving casters shadow otherwise than single ones"), and passed in the next full run of the
  same code.
- Next: run the case repeatedly under load and keep both images when they differ.
- Done when: the cause is known and the case passes in repeated runs on a loaded machine.

## Previous entry identifiers

Moved entries have file-scoped identifiers. Use this index to find references that still use their previous identifiers.

<details>
<summary>Moved entries by previous identifier</summary>

| Previous identifier | Current entry |
| --- | --- |
| <a name="stdprism012--render-large-scenes-from-the-gpu"></a>`std.prism.012` | [std.prism.geometry.001](std.prism.geometry.md#stdprismgeometry001--render-large-scenes-from-the-gpu) Render large scenes from the GPU |
| <a name="stdprism018--measure-prism-against-a-ladder-of-reference-scenes-and-other-engines"></a>`std.prism.018` | [std.prism.validation.001](std.prism.validation.md#stdprismvalidation001--measure-prism-against-a-ladder-of-reference-scenes-and-other-engines) Measure Prism against a ladder of reference scenes and other engines |
| <a name="stdprism019--shade-like-the-reference-gltf-renderers"></a>`std.prism.019` | [std.prism.materials.001](std.prism.materials.md#stdprismmaterials001--shade-like-the-reference-gltf-renderers) Shade like the reference glTF renderers |
| <a name="stdprism020--support-every-ratified-gltf-material-extension"></a>`std.prism.020` | [std.prism.materials.002](std.prism.materials.md#stdprismmaterials002--support-every-ratified-gltf-material-extension) Support every ratified glTF material extension |
| <a name="stdprism022--cast-shadows-from-every-light"></a>`std.prism.022` | [std.prism.shadows.001](std.prism.shadows.md#stdprismshadows001--cast-shadows-from-every-light) Cast shadows from every light |
| <a name="stdprism023--light-scenes-with-real-time-global-illumination"></a>`std.prism.023` | [std.prism.gi.001](std.prism.gi.md#stdprismgi001--light-scenes-with-real-time-global-illumination) Light scenes with real-time global illumination |
| <a name="stdprism024--stream-resources-by-priority-with-mipmaps-and-levels-of-detail"></a>`std.prism.024` | [std.prism.streaming.001](std.prism.streaming.md#stdprismstreaming001--stream-resources-by-priority-with-mipmaps-and-levels-of-detail) Stream resources by priority, with mipmaps and levels of detail |
| <a name="stdprism028--render-opaque-and-transparent-surfaces-through-separate-paths"></a>`std.prism.028` | [std.prism.materials.003](std.prism.materials.md#stdprismmaterials003--render-opaque-and-transparent-surfaces-through-separate-paths) Render opaque and transparent surfaces through separate paths |
| <a name="stdprism031--light-scenes-with-emissive-surfaces-at-interactive-rates"></a>`std.prism.031` | [std.prism.gi.002](std.prism.gi.md#stdprismgi002--light-scenes-with-emissive-surfaces-at-interactive-rates) Light scenes with emissive surfaces at interactive rates |
| <a name="stdprism033--expose-and-tone-map-high-contrast-frames-like-a-camera"></a>`std.prism.033` | [std.prism.postprocess.001](std.prism.postprocess.md#stdprismpostprocess001--expose-and-tone-map-high-contrast-frames-like-a-camera) Expose and tone map high-contrast frames like a camera |
| <a name="stdprism034--upscale-frames-temporally"></a>`std.prism.034` | [std.prism.postprocess.002](std.prism.postprocess.md#stdprismpostprocess002--upscale-frames-temporally) Upscale frames temporally |
| <a name="stdprism035--check-sponzas-response-to-a-moving-sun"></a>`std.prism.035` | [std.prism.gi.003](std.prism.gi.md#stdprismgi003--check-sponzas-response-to-a-moving-sun) Check Sponza's response to a moving sun |
| <a name="stdprism036--gather-indirect-light-per-pixel-through-a-radiance-cache"></a>`std.prism.036` | [std.prism.gi.004](std.prism.gi.md#stdprismgi004--gather-indirect-light-per-pixel-through-a-radiance-cache) Gather indirect light per pixel through a radiance cache |
| <a name="stdprism037--light-scenes-with-global-illumination-on-devices-without-ray-queries"></a>`std.prism.037` | [std.prism.gi.005](std.prism.gi.md#stdprismgi005--light-scenes-with-global-illumination-on-devices-without-ray-queries) Light scenes with global illumination on devices without ray queries |
| <a name="stdprism038--denoise-every-traced-and-screen-signal-with-one-shared-denoiser"></a>`std.prism.038` | [std.prism.gi.006](std.prism.gi.md#stdprismgi006--denoise-every-traced-and-screen-signal-with-one-shared-denoiser) Denoise every traced and screen signal with one shared denoiser |
| <a name="stdprism040--shade-skin-hair-and-dense-translucent-materials"></a>`std.prism.040` | [std.prism.materials.004](std.prism.materials.md#stdprismmaterials004--shade-skin-hair-and-dense-translucent-materials) Shade skin, hair and dense translucent materials |
| <a name="stdprism041--render-camera-effects-like-a-physical-camera"></a>`std.prism.041` | [std.prism.postprocess.003](std.prism.postprocess.md#stdprismpostprocess003--render-camera-effects-like-a-physical-camera) Render camera effects like a physical camera |
| <a name="stdprism042--present-to-hdr-displays-through-a-wide-gamut-color-pipeline"></a>`std.prism.042` | [std.prism.postprocess.004](std.prism.postprocess.md#stdprismpostprocess004--present-to-hdr-displays-through-a-wide-gamut-color-pipeline) Present to HDR displays through a wide-gamut color pipeline |
| <a name="stdprism043--project-decals-onto-surfaces"></a>`std.prism.043` | [std.prism.materials.005](std.prism.materials.md#stdprismmaterials005--validate-projected-decals-from-authored-scenes) Validate projected decals from authored scenes |
| <a name="stdprism045--cut-the-cost-of-shading-each-pixel"></a>`std.prism.045` | [std.prism.shaders.001](std.prism.shaders.md#stdprismshaders001--cut-the-cost-of-shading-each-pixel) Cut the cost of shading each pixel |
| <a name="stdprism046--sample-textures-through-virtual-texturing"></a>`std.prism.046` | [std.prism.streaming.002](std.prism.streaming.md#stdprismstreaming002--sample-textures-through-virtual-texturing) Sample textures through virtual texturing |
| <a name="stdprism047--render-particles-and-volumetric-effects-lit-like-the-scene"></a>`std.prism.047` | [std.prism.materials.006](std.prism.materials.md#stdprismmaterials006--render-particles-and-volumetric-effects-lit-like-the-scene) Render particles and volumetric effects lit like the scene |
| <a name="stdprism049--remove-the-bright-green-specks-on-sponzas-green-curtain"></a>`std.prism.049` | [std.prism.materials.007](std.prism.materials.md#stdprismmaterials007--remove-the-bright-green-specks-on-sponzas-green-curtain) Remove the bright green specks on Sponza's green curtain |
| <a name="stdprism051--render-terrain-from-height-fields"></a>`std.prism.051` | [std.prism.geometry.002](std.prism.geometry.md#stdprismgeometry002--render-terrain-from-height-fields) Render terrain from height fields |
| <a name="stdprism052--render-water-surfaces"></a>`std.prism.052` | [std.prism.materials.008](std.prism.materials.md#stdprismmaterials008--render-water-surfaces) Render water surfaces |
| <a name="stdprism053--draw-distant-scenery-through-hierarchical-proxies-and-impostors"></a>`std.prism.053` | [std.prism.geometry.003](std.prism.geometry.md#stdprismgeometry003--draw-distant-scenery-through-hierarchical-proxies-and-impostors) Draw distant scenery through hierarchical proxies and impostors |
| <a name="stdprism054--render-dense-vegetation-that-moves-in-the-wind"></a>`std.prism.054` | [std.prism.materials.009](std.prism.materials.md#stdprismmaterials009--render-dense-vegetation-that-moves-in-the-wind) Render dense vegetation that moves in the wind |
| <a name="stdprism055--shape-lights-with-photometric-profiles-and-projected-textures"></a>`std.prism.055` | [std.prism.shadows.002](std.prism.shadows.md#stdprismshadows002--shape-lights-with-photometric-profiles-and-projected-textures) Shape lights with photometric profiles and projected textures |
| <a name="stdprism056--reflect-the-scene-through-placed-probes-on-devices-without-ray-queries"></a>`std.prism.056` | [std.prism.gi.007](std.prism.gi.md#stdprismgi007--reflect-the-scene-through-placed-probes-on-devices-without-ray-queries) Reflect the scene through placed probes on devices without ray queries |
| <a name="stdprism060--extend-materials-with-custom-shader-code"></a>`std.prism.060` | [std.prism.materials.010](std.prism.materials.md#stdprismmaterials010--extend-materials-with-custom-shader-code) Extend materials with custom shader code |
| <a name="stdprism061--render-a-path-traced-reference-inside-prism"></a>`std.prism.061` | [std.prism.validation.002](std.prism.validation.md#stdprismvalidation002--render-a-path-traced-reference-inside-prism) Render a path-traced reference inside Prism |
| <a name="stdprism063--find-the-intermittent-crash-of-the-parallel-culling-stress-test"></a>`std.prism.063` | [std.prism.geometry.004](std.prism.geometry.md#stdprismgeometry004--find-the-intermittent-crash-of-the-parallel-culling-stress-test) Find the intermittent crash of the parallel culling stress test |
| <a name="stdprism064--settle-the-temporal-noise-left-by-the-high-preset"></a>`std.prism.064` | [std.prism.gi.008](std.prism.gi.md#stdprismgi008--settle-the-temporal-noise-left-by-the-high-preset) Settle the temporal noise left by the high preset |
| <a name="stdprism065--check-small-rough-metal-reflection-differences-after-the-larger-lighting-gaps"></a>`std.prism.065` | [std.prism.gi.009](std.prism.gi.md#stdprismgi009--check-small-rough-metal-reflection-differences-after-the-larger-lighting-gaps) Check small rough-metal reflection differences after the larger lighting gaps |
| <a name="stdprism066--reduce-residual-light-in-the-vestibule-after-returning-from-outside"></a>`std.prism.066` | [std.prism.gi.010](std.prism.gi.md#stdprismgi010--reduce-residual-light-in-the-vestibule-after-returning-from-outside) Reduce residual light in the vestibule after returning from outside |
| <a name="stdprism067--check-the-remaining-sky-tint-on-exposed-silk-folds"></a>`std.prism.067` | [std.prism.gi.011](std.prism.gi.md#stdprismgi011--check-the-remaining-sky-tint-on-exposed-silk-folds) Check the remaining sky tint on exposed silk folds |
| <a name="stdprism068--match-the-decorated-porcelain-under-diffuse-transmission"></a>`std.prism.068` | [std.prism.materials.011](std.prism.materials.md#stdprismmaterials011--match-the-decorated-porcelain-under-diffuse-transmission) Match the decorated porcelain under diffuse transmission |
| <a name="stdprism069--recover-the-exit-direction-of-curved-glass"></a>`std.prism.069` | [std.prism.materials.012](std.prism.materials.md#stdprismmaterials012--recover-the-exit-direction-of-curved-glass) Recover the exit direction of curved glass |
| <a name="stdprism070--make-the-rear-glass-refresh-match-a-complete-copy-on-intel-arc"></a>`std.prism.070` | [std.prism.materials.013](std.prism.materials.md#stdprismmaterials013--make-the-rear-glass-refresh-match-a-complete-copy-on-intel-arc) Make the rear glass refresh match a complete copy on Intel Arc |
| <a name="stdprism071--check-grazing-light-at-the-junction-of-the-roof-and-the-side-walls"></a>`std.prism.071` | [std.prism.gi.012](std.prism.gi.md#stdprismgi012--check-grazing-light-at-the-junction-of-the-roof-and-the-side-walls) Check grazing light at the junction of the roof and the side walls |
| <a name="stdprism072--keep-indirect-light-consistent-on-beams-at-different-scene-scales"></a>`std.prism.072` | [std.prism.gi.013](std.prism.gi.md#stdprismgi013--keep-indirect-light-consistent-on-beams-at-different-scene-scales) Keep indirect light consistent on beams at different scene scales |
| <a name="stdprism073--spread-light-from-concealed-strips-across-the-room"></a>`std.prism.073` | [std.prism.gi.014](std.prism.gi.md#stdprismgi014--spread-light-from-concealed-strips-across-the-room) Spread light from concealed strips across the room |
| <a name="stdprism074--recover-scene-intersections-with-hardware-reflections-on-intel-arc"></a>`std.prism.074` | [std.prism.gi.015](std.prism.gi.md#stdprismgi015--recover-scene-intersections-with-hardware-reflections-on-intel-arc) Recover scene intersections with hardware reflections on Intel Arc |
| <a name="stdprism075--recover-the-ceiling-bounce-above-a-suspended-panel"></a>`std.prism.075` | [std.prism.gi.016](std.prism.gi.md#stdprismgi016--recover-the-ceiling-bounce-above-a-suspended-panel) Recover the ceiling bounce above a suspended panel |
| <a name="stdprism076--remove-the-bright-edge-above-the-inclined-reflector"></a>`std.prism.076` | [std.prism.gi.017](std.prism.gi.md#stdprismgi017--remove-the-bright-edge-above-the-inclined-reflector) Remove the bright edge above the inclined reflector |
| <a name="stdprism077--round-out-the-contact-shadow-under-the-foliage-pot"></a>`std.prism.077` | [std.prism.gi.018](std.prism.gi.md#stdprismgi018--round-out-the-contact-shadow-under-the-foliage-pot) Round out the contact shadow under the foliage pot |
| <a name="stdprism078--check-the-brightness-of-light-transmitted-through-tinted-glazing"></a>`std.prism.078` | [std.prism.materials.014](std.prism.materials.md#stdprismmaterials014--check-the-brightness-of-light-transmitted-through-tinted-glazing) Check the brightness of light transmitted through tinted glazing |
| <a name="stdprism079--preserve-small-emitter-shadows-on-the-floor-of-the-sculpture-hall"></a>`std.prism.079` | [std.prism.shadows.003](std.prism.shadows.md#stdprismshadows003--preserve-small-emitter-shadows-on-the-floor-of-the-sculpture-hall) Preserve small emitter shadows on the floor of the sculpture hall |
| <a name="stdprism080--recover-soft-light-on-the-foreground-pedestals-under-spot-lights"></a>`std.prism.080` | [std.prism.shadows.004](std.prism.shadows.md#stdprismshadows004--recover-soft-light-on-the-foreground-pedestals-under-spot-lights) Recover soft light on the foreground pedestals under spot lights |
| <a name="stdprism081--show-the-lit-diffuser-on-enclosed-area-lights"></a>`std.prism.081` | [std.prism.gi.019](std.prism.gi.md#stdprismgi019--show-the-lit-diffuser-on-enclosed-area-lights) Show the lit diffuser on enclosed area lights |
| <a name="stdprism084--fit-the-prism-cpu-goldens-to-the-repository-golden-layout"></a>`std.prism.084` | [std.prism.validation.004](std.prism.validation.md#stdprismvalidation004--fit-the-prism-cpu-goldens-to-the-repository-golden-layout) Fit the Prism CPU goldens to the repository golden layout |
| <a name="stdprism085--keep-the-cpu-device-functional-tests-valid-and-cheap-in-devmode"></a>`std.prism.085` | [std.prism.validation.005](std.prism.validation.md#stdprismvalidation005--keep-the-cpu-device-functional-tests-valid-and-cheap-in-devmode) Keep the CPU-device functional tests valid and cheap in DevMode |
| <a name="stdprism086--take-the-cpu-versus-vulkan-oracle-out-of-the-default-passes"></a>`std.prism.086` | [std.prism.validation.006](std.prism.validation.md#stdprismvalidation006--take-the-cpu-versus-vulkan-oracle-out-of-the-default-passes) Take the CPU-versus-Vulkan oracle out of the default passes |
| <a name="stdprism087--add-the-prism-goldens-the-first-set-does-not-cover"></a>`std.prism.087` | [std.prism.validation.007](std.prism.validation.md#stdprismvalidation007--add-the-prism-goldens-the-first-set-does-not-cover) Add the Prism goldens the first set does not cover |
| <a name="stdprism090--make-cooked-mesh-pages-independent-of-the-program-configuration"></a>`std.prism.090` | [std.prism.geometry.005](std.prism.geometry.md#stdprismgeometry005--make-cooked-mesh-pages-independent-of-the-program-configuration) Make cooked mesh pages independent of the program configuration |
| <a name="stdprism091--cover-the-production-brdf-table-and-studio-environment-with-a-golden"></a>`std.prism.091` | [std.prism.validation.008](std.prism.validation.md#stdprismvalidation008--cover-the-production-brdf-table-and-studio-environment-with-a-golden) Cover the production BRDF table and studio environment with a golden |
| <a name="stdprism092--restore-the-cpu-sky-illumination-references"></a>`std.prism.092` | [std.prism.gi.020](std.prism.gi.md#stdprismgi020--restore-the-cpu-sky-illumination-references) Restore the CPU sky-illumination references |
| <a name="stdprism098--traverse-the-cluster-hierarchies-on-the-gpu-in-proportion-to-what-is-visible"></a>`std.prism.098` | [std.prism.geometry.006](std.prism.geometry.md#stdprismgeometry006--traverse-the-cluster-hierarchies-on-the-gpu-in-proportion-to-what-is-visible) Traverse the cluster hierarchies on the GPU in proportion to what is visible |
| <a name="stdprism100--shadow-the-sun-through-virtual-shadow-maps-fed-by-the-clusters"></a>`std.prism.100` | [std.prism.shadows.005](std.prism.shadows.md#stdprismshadows005--shadow-the-sun-through-virtual-shadow-maps-fed-by-the-clusters) Shadow the sun through virtual shadow maps fed by the clusters |
| <a name="stdprism105--carry-emitter-light-through-every-indirect-path"></a>`std.prism.105` | [std.prism.gi.021](std.prism.gi.md#stdprismgi021--carry-emitter-light-through-every-indirect-path) Carry emitter light through every indirect path |
| <a name="stdprism106--count-the-highlight-of-an-emitter-once"></a>`std.prism.106` | [std.prism.gi.022](std.prism.gi.md#stdprismgi022--count-the-highlight-of-an-emitter-once) Count the highlight of an emitter once |
| <a name="stdprism107--halve-the-cost-and-the-noise-of-direct-emissive-lighting"></a>`std.prism.107` | [std.prism.gi.023](std.prism.gi.md#stdprismgi023--halve-the-cost-and-the-noise-of-direct-emissive-lighting) Halve the cost and the noise of direct emissive lighting |
| <a name="stdprism109--resolve-one-reflection-signal-instead-of-two"></a>`std.prism.109` | [std.prism.gi.024](std.prism.gi.md#stdprismgi024--resolve-one-reflection-signal-instead-of-two) Resolve one reflection signal instead of two |
| <a name="stdprism110--let-the-hardware-commit-opaque-triangles-in-streamed-scenes"></a>`std.prism.110` | [std.prism.gi.025](std.prism.gi.md#stdprismgi025--let-the-hardware-commit-opaque-triangles-in-streamed-scenes) Let the hardware commit opaque triangles in streamed scenes |
| <a name="stdprism111--scale-and-vary-the-light-of-unlit-and-uncovered-gather-hits"></a>`std.prism.111` | [std.prism.gi.026](std.prism.gi.md#stdprismgi026--scale-and-vary-the-light-of-unlit-and-uncovered-gather-hits) Scale and vary the light of unlit and uncovered gather hits |
| <a name="stdprism112--shade-the-hits-of-probes-gather-and-reflections-alike"></a>`std.prism.112` | [std.prism.gi.027](std.prism.gi.md#stdprismgi027--shade-the-hits-of-probes-gather-and-reflections-alike) Shade the hits of probes, gather and reflections alike |
| <a name="stdprism113--keep-the-rest-pose-of-animated-meshes-out-of-the-light"></a>`std.prism.113` | [std.prism.gi.028](std.prism.gi.md#stdprismgi028--keep-the-rest-pose-of-animated-meshes-out-of-the-light) Keep the rest pose of animated meshes out of the light |
| <a name="stdprism114--share-a-lasting-cache-of-incident-light-between-traced-hits"></a>`std.prism.114` | [std.prism.gi.029](std.prism.gi.md#stdprismgi029--share-a-lasting-cache-of-incident-light-between-traced-hits) Share a lasting cache of incident light between traced hits |
| <a name="stdprism115--limit-a-scene-edit-to-the-probes-it-touches"></a>`std.prism.115` | [std.prism.gi.030](std.prism.gi.md#stdprismgi030--limit-a-scene-edit-to-the-probes-it-touches) Limit a scene edit to the probes it touches |
| <a name="stdprism116--keep-the-probe-grids-still-while-the-camera-moves"></a>`std.prism.116` | [std.prism.gi.031](std.prism.gi.md#stdprismgi031--keep-the-probe-grids-still-while-the-camera-moves) Keep the probe grids still while the camera moves |
| <a name="stdprism117--rotate-each-probes-rays-by-visit"></a>`std.prism.117` | [std.prism.gi.032](std.prism.gi.md#stdprismgi032--rotate-each-probes-rays-by-visit) Rotate each probe's rays by visit |
| <a name="stdprism118--spend-the-probe-budget-where-light-is-still-changing"></a>`std.prism.118` | [std.prism.gi.033](std.prism.gi.md#stdprismgi033--spend-the-probe-budget-where-light-is-still-changing) Spend the probe budget where light is still changing |
| <a name="stdprism119--let-the-gather-follow-a-slow-change-of-light"></a>`std.prism.119` | [std.prism.gi.034](std.prism.gi.md#stdprismgi034--let-the-gather-follow-a-slow-change-of-light) Let the gather follow a slow change of light |
| <a name="stdprism120--give-the-gather-a-ray-budget-per-frame"></a>`std.prism.120` | [std.prism.gi.035](std.prism.gi.md#stdprismgi035--give-the-gather-a-ray-budget-per-frame) Give the gather a ray budget per frame |
| <a name="stdprism121--keep-small-shapes-and-contacts-in-the-gathered-light"></a>`std.prism.121` | [std.prism.gi.036](std.prism.gi.md#stdprismgi036--keep-small-shapes-and-contacts-in-the-gathered-light) Keep small shapes and contacts in the gathered light |
| <a name="stdprism122--filter-textures-and-sky-by-the-width-of-each-ray"></a>`std.prism.122` | [std.prism.gi.037](std.prism.gi.md#stdprismgi037--filter-textures-and-sky-by-the-width-of-each-ray) Filter textures and sky by the width of each ray |
| <a name="stdprism123--bounce-the-right-amount-of-light-from-area-lights"></a>`std.prism.123` | [std.prism.gi.038](std.prism.gi.md#stdprismgi038--bounce-the-right-amount-of-light-from-area-lights) Bounce the right amount of light from area lights |
| <a name="stdprism124--keep-direct-light-in-the-screen-bounce-at-low-and-medium"></a>`std.prism.124` | [std.prism.gi.039](std.prism.gi.md#stdprismgi039--keep-direct-light-in-the-screen-bounce-at-low-and-medium) Keep direct light in the screen bounce at Low and Medium |
| <a name="stdprism125--cut-the-fixed-cost-of-the-lighting-passes-around-the-rays"></a>`std.prism.125` | [std.prism.gi.040](std.prism.gi.md#stdprismgi040--cut-the-fixed-cost-of-the-lighting-passes-around-the-rays) Cut the fixed cost of the lighting passes around the rays |
| <a name="stdprism126--trace-one-shadow-ray-per-hit-among-many-lights"></a>`std.prism.126` | [std.prism.gi.041](std.prism.gi.md#stdprismgi041--trace-one-shadow-ray-per-hit-among-many-lights) Trace one shadow ray per hit among many lights |
| <a name="stdprism127--explain-six-large-benchmark-errors"></a>`std.prism.127` | [std.prism.validation.009](std.prism.validation.md#stdprismvalidation009--explain-six-large-benchmark-errors) Explain six large benchmark errors |
| <a name="stdprism128--measure-the-stability-of-indirect-light-in-the-benchmark"></a>`std.prism.128` | [std.prism.gi.042](std.prism.gi.md#stdprismgi042--measure-the-stability-of-indirect-light-in-the-benchmark) Measure the stability of indirect light in the benchmark |
| <a name="stdprism130--bring-the-best-of-current-real-time-global-illumination-to-prism"></a>`std.prism.130` | [std.prism.gi.043](std.prism.gi.md#stdprismgi043--bring-the-best-of-current-real-time-global-illumination-to-prism) Bring the best of current real-time global illumination to Prism |
| <a name="stdprism131--make-the-cost-of-the-virtual-shadow-pages-follow-what-moves"></a>`std.prism.131` | [std.prism.shadows.006](std.prism.shadows.md#stdprismshadows006--make-the-cost-of-the-virtual-shadow-pages-follow-what-moves) Make the cost of the virtual shadow pages follow what moves |
| <a name="stdprism132--fix-the-defects-a-reading-audit-found-in-the-indirect-light"></a>`std.prism.132` | [std.prism.gi.044](std.prism.gi.md#stdprismgi044--fix-the-defects-a-reading-audit-found-in-the-indirect-light) Fix the defects a reading audit found in the indirect light |
| <a name="stdprism133--explain-the-look-of-the-bistro-exterior"></a>`std.prism.133` | [std.prism.validation.010](std.prism.validation.md#stdprismvalidation010--explain-the-look-of-the-bistro-exterior) Explain the look of the Bistro exterior |
| <a name="stdprism135--cull-instances-and-cluster-groups-hierarchically"></a>`std.prism.135` | [std.prism.geometry.007](std.prism.geometry.md#stdprismgeometry007--cull-instances-and-cluster-groups-hierarchically) Cull instances and cluster groups hierarchically |
| <a name="stdprism138--give-the-visibility-buffer-room-for-every-visible-triangle"></a>`std.prism.138` | [std.prism.geometry.008](std.prism.geometry.md#stdprismgeometry008--give-the-visibility-buffer-room-for-every-visible-triangle) Give the visibility buffer room for every visible triangle |
| <a name="stdprism139--pick-a-render-scale-for-a-weak-gpu"></a>`std.prism.139` | [std.prism.postprocess.005](std.prism.postprocess.md#stdprismpostprocess005--pick-a-render-scale-for-a-weak-gpu) Pick a render scale for a weak GPU |
| <a name="stdprism140--skip-the-emissive-lighting-where-emitters-do-not-matter"></a>`std.prism.140` | [std.prism.gi.045](std.prism.gi.md#stdprismgi045--skip-the-emissive-lighting-where-emitters-do-not-matter) Skip the emissive lighting where emitters do not matter |
| <a name="stdprism142--keep-and-stagger-the-classic-shadow-maps"></a>`std.prism.142` | [std.prism.shadows.007](std.prism.shadows.md#stdprismshadows007--keep-and-stagger-the-classic-shadow-maps) Keep and stagger the classic shadow maps |
| <a name="stdprism143--take-the-rest-of-the-streaming-integration-off-the-frame-thread"></a>`std.prism.143` | [std.prism.streaming.003](std.prism.streaming.md#stdprismstreaming003--take-the-rest-of-the-streaming-integration-off-the-frame-thread) Take the rest of the streaming integration off the frame thread |
| <a name="stdprism144--explain-the-pixel-a-paged-frame-draws-apart-from-its-synchronous-upload"></a>`std.prism.144` | [std.prism.geometry.009](std.prism.geometry.md#stdprismgeometry009--explain-the-pixel-a-paged-frame-draws-apart-from-its-synchronous-upload) Explain the pixel a paged frame draws apart from its synchronous upload |
| <a name="stdprism153--reuse-overlapping-bloom-downsample-taps"></a>`std.prism.153` | [std.prism.shaders.002](std.prism.shaders.md#stdprismshaders002--reuse-overlapping-bloom-downsample-taps) Reuse overlapping bloom downsample taps |
| <a name="stdprism158--keep-exact-opaque-hits-in-hardware-for-transparent-visibility"></a>`std.prism.158` | [std.prism.shaders.003](std.prism.shaders.md#stdprismshaders003--keep-exact-opaque-hits-in-hardware-for-transparent-visibility) Keep exact opaque hits in hardware for transparent visibility |
| <a name="stdprism167--reuse-triangle-classification-across-cluster-raster-routing"></a>`std.prism.167` | [std.prism.shaders.011](std.prism.shaders.md#stdprismshaders011--reuse-triangle-classification-across-cluster-raster-routing) Reuse triangle classification across cluster raster routing |
| <a name="stdprism168--combine-visibility-permutation-bits-within-each-tile"></a>`std.prism.168` | [std.prism.shaders.012](std.prism.shaders.md#stdprismshaders012--combine-visibility-permutation-bits-within-each-tile) Combine visibility permutation bits within each tile |
| <a name="stdprism169--reuse-the-base-probe-ray-directions"></a>`std.prism.169` | [std.prism.shaders.013](std.prism.shaders.md#stdprismshaders013--reuse-the-base-probe-ray-directions) Reuse the base probe ray directions |
| <a name="stdprism173--share-cube-texel-work-across-the-irradiance-coefficients"></a>`std.prism.173` | [std.prism.shaders.017](std.prism.shaders.md#stdprismshaders017--share-cube-texel-work-across-the-irradiance-coefficients) Share cube texel work across the irradiance coefficients |
| <a name="stdprism174--reuse-overlapping-taps-in-the-glossy-glass-spatial-filter"></a>`std.prism.174` | [std.prism.shaders.018](std.prism.shaders.md#stdprismshaders018--reuse-overlapping-taps-in-the-glossy-glass-spatial-filter) Reuse overlapping taps in the glossy glass spatial filter |
| <a name="stdprism179--mark-each-virtual-shadow-page-once-per-guard-rectangle"></a>`std.prism.179` | [std.prism.shaders.023](std.prism.shaders.md#stdprismshaders023--mark-each-virtual-shadow-page-once-per-guard-rectangle) Mark each virtual shadow page once per guard rectangle |
| <a name="stdprism185--fuse-aligned-transmission-mip-reductions"></a>`std.prism.185` | [std.prism.shaders.028](std.prism.shaders.md#stdprismshaders028--fuse-aligned-transmission-mip-reductions) Fuse aligned transmission mip reductions |

</details>
