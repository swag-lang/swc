# `std/prism`

`prism` is the 3D rendering module, the counterpart of `std/pixel` for 2D. It owns the scene
model, asset import, the renderer, and the GPU abstraction under them.

## Backlogs by area

| Backlog | Work |
| --- | --- |
| [Animation and crowds](std.prism.animation.md) | Clip playback, bulk movement, locomotion, CPU and GPU poses, skinning and morph targets. |
| [Sky, atmosphere and clouds](std.prism.atmosphere.md) | Solar lighting, atmospheric scattering, aerial perspective and weather. |
| [Frame graph and game engine integration](std.prism.frame.md) | RenderWorld, entity synchronization, large worlds, host ownership, task scheduling, command recording, graph compilation and cache locality. |
| [Virtualized geometry](std.prism.geometry.md) | Prism’s virtualized geometry path, with GPU culling, clusters, the visibility buffer and hierarchical LOD. |
| [Global illumination](std.prism.gi.md) | Indirect lighting, probes, radiance caches, reflected light, emissive sampling and signal reconstruction. |
| [Graphics backend and GPU abstraction](std.prism.gpu.md) | Device capabilities, shared queues, resource lifetime, native execution and presentation. |
| [Scene import and asset cooking](std.prism.import.md) | Format fidelity, dependency tracking, derived data, reimport and game delivery. |
| [Materials and transparency](std.prism.materials.md) | PBR material models, decals, water, vegetation, transparent passes, refraction and scene-specific material comparisons. |
| [Particles](std.prism.particles.md) | CPU and GPU simulation, emitters, sprites, ribbons, smoke, spray and coverage budgets. |
| [Post-processing and display](std.prism.postprocess.md) | Volumetric fog, exposure, tone mapping, camera effects, temporal upscaling, render scale and HDR output. |
| [Shaders and GPU compiler](std.prism.shaders.md) | Shader quality, SPIR-V generation, variant coverage, offline cooking, pipeline scheduling and live editing. |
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

The Vulkan device layer is the only code that may import the Vulkan API. Shader assets,
frame and pass scheduling, rendering, scenes and import use the device contract.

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

Swag Scope opens a glTF scene rendered by Prism on the GUI application device. The native
window samples the scene texture directly. Headless callers can request CPU readback. The viewer side is tracked in [app.scope.model.md](app.scope.model.md).

## Renderer and device

### std.prism.004 — Validate GPU presentation on Linux (done)

- Tags: #test #validate #gpu #linux #3d
- Outcome: Scope displays a glTF test cube under Xvfb and lavapipe. The picture comes from a
  borrowed target on the application device. Pixel checks distinguish the cube from its backdrop.
  Frame replacement retires the previous lease and the run reports no validation errors.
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

### std.prism.010 — Share scene textures with GUI (done)

- Tags: #feature #optim #gpu #3d
- Outcome: `Prism.View` can borrow the GUI's device. The painter samples its completed color
  targets directly and hands each lease back with the last graphics ticket that used it.
- Related: std.prism.004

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
  the clear and the multisample resolve happen once and a tiled GPU keeps the pass on chip.
  Each list keeps its own primary command buffer for parallel translation. `submit` checks
  the sequence, the encoder fails a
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
- Evidence (recording jobs): A CPU control matched 172,800 samples with one, two or four lists
  per host job, three workers, and zero or two workers held. Two lists per job cut recording
  p95 from 746 to 313 µs for 512 one-command lists with the workers available. With two held,
  p95 rose from 50 to 57 µs for 32 lists of 32 commands.
  The renderer replay adds 128 empty screen passes to the 8,192-placement host scheduling
  workload. It groups recording jobs in pairs only above 127 lists and matches 34,560 sampled
  ticks across separate builds and a same-executable switch. With 131–134 lists and two workers
  held, median recording fell from 106 to 91 µs and from 110 to 92 µs. Whole-tick p99 moved
  from 6.52 to 7.74 ms in the separate builds and from 6.45 to 5.97 ms with the switch. In the
  latter six pairs it improved twice. The small-list control also varied with grouping inactive.
  Keep one job per list pending a repeatable improvement in whole-tick tails.
- Next: run the same comparison on a GPU driver whose recording scales (Intel Arc, Windows),
  where the tuner should settle on more parts than one per pass; then cut the cost per translated
  command (about 1 us on lavapipe).
  Compare whole, fixed and balanced passes with 1, 2, 4 and 8 available workers.
  Sweep 4,095 and 4,096 items at the default 2,048 setting before learning, then vary
  command density within a pass. Track last worker completion, resumed passes, binds
  per list, native translation and frame interval. Include std.prism.frame.012.
- Related: std.prism.geometry.001

### std.prism.021 — Compile shaders and pipeline states without hitches

- Tags: #optim #concurrency #gpu #startup #3d
- Evidence: Swag stage compilation and native Vulkan pipeline creation can run on pipeline
  lanes. A stage cache hit does not ensure the native variant is ready for its first draw.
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
- Evidence: `VulkanDevice.waitForShaderCooks` directly runs a prepared pipeline job that has not
  started, and `takePrepared` drops such a job so ordinary creation compiles on its caller.
  Both violate the requirement that a cook always runs asynchronously. Keep jobs queued when
  lanes or memory are unavailable and make consumers use a ready pipeline or a drawable fallback;
  an explicit wait must never execute the cook itself.
- Evidence from the frame path: when no prior frame is in flight and streaming needs service,
  `advanceStreaming` submits its device step and waits for it before constructing the next frame.
  With a frame in flight, publication instead runs in the device job after handover. The streaming
  time budget is checked between operations, so one device or driver call can overrun it. Capture
  `Wait for streaming step` and `Publish streamed assets` alongside frame times on a cold large
  scene to establish how much each path contributes before changing their synchronization.
- Evidence: `ImagePlanner.hasPendingInput` scans all demanded textures to recognize an unchanged
  sample after the demand frame advances. In one native Release process on this shared Linux
  machine, five hot samples of 25 scans took 392–542 µs with 10,000 sequential entries and
  4,201–4,785 µs with 100,000. These isolated scans are not frame times; the check occurs on
  streaming service and settled queries, not unconditionally on every frame. In a separate process,
  a fixed permutation of the indices took 12,442–14,815 µs for 25 scans of 100,000 entries;
  the 10,000-entry samples varied from 495 to 3,248 µs. Profile an actual large scene and its
  access pattern before adding state to avoid the scan.
- Progress: before reusing a material's last drawn pipeline, the renderer checks that it is still
  usable. A shader-stage failure now falls back instead of returning the failed pipeline to the
  draw. On Vulkan llvmpipe the visibility-buffer fault-injection test failed at the next render
  on the previous code and passes with this check, including forward coverage and device-loss
  propagation. The same test failed on the parent and passed on RTX 4050 at `3b4a9091b3`;
  the cell-transition pipeline test passed there too.
- Evidence: on Windows at `3b4a9091b3`, the visibility-buffer integration's masked compute case
  stopped at its capability assertion on Intel Iris, and its streamed classic-level case reached
  the assertion that no classic level was drawn on RTX 4050. The latter waits for drawn regions,
  a count that can include packed cluster pages. On llvmpipe at `bb435f17b0` the same assertion
  failed with zero classic draws, 3,460 resolved pixels and no differences from the forward image.
  Compare against the parent on hardware and establish which geometry path was selected before
  changing the test or renderer.
- Terrain flight, RTX 4050 Laptop: an exact-pipeline trace at `839e200c12` recorded a 2.4 s
  submit interval with no individual GPU pass longer than 5.3 ms across the observed spikes.
  The GPU timestamp span includes the gap between submissions, so it does not establish a
  2.4 s GPU workload. A later 120-frame trace at `1461b59fa3` did not reproduce the spikes:
  its maximum frame was 17.5 ms, with no blocking shader compiles or budget denials. The
  fixture warms the camera before measurement and uses exact pipelines; `Prism.View` instead
  enables shader fallbacks and deferred material pipelines. Compare both policies and record
  the initial view separately before attributing the stall to pipeline compilation.
- A later exact-pipeline trace on the same RTX at `8acb1965bc`, with the driver cache warmed by
  a preceding run, measured a 72.3 ms maximum and a 2.87 ms median over 120 flight frames. In
  the slow frame, CPU `build camera draws` took 67.0 ms, while GPU timestamps spanned 3.09 ms
  and visibility-pipeline preparation took 0.0001 ms. The frame recorded three attachment-variant
  misses and no blocking shader compilation. The misses do not establish where the CPU time went;
  distinguish material pipeline creation from other work inside the draw loop.
- A second exact-pipeline RTX trace at `27e46af408`, also after warming the driver cache, had a
  19.7 ms maximum. In its slowest frame, `build camera draws` took 14.4 ms; twelve material
  pipeline preparations totalled 14.3 ms, including 13.6 ms in device pipeline creation. This
  identifies native pipeline creation as the main cost on that frame even though no shader
  compilation blocked. Measure the interactive deferred policy separately before applying
  the result to `Prism.View`.
- Interactive terrain flight at `ccdbc6a28c`, Vulkan llvmpipe 25 with reused packs and caches:
  the renderer reported zero drawn triangles for steps 0–101 of 120, whose frame intervals
  totalled 6.55 s on the shared machine. A separate captured 20-step run showed the terrain
  absent in frames 10 and 19. Pending material pipelines fell from four to zero at step 101;
  triangles returned at step 102. No blocking shader compile or budget denial was recorded.
  The material readiness change at `1ad5f2d9e7` could discard a surface already visible while
  another cached variant builds. The separate `worldfadepipelines` test exercises that case;
  this terrain capture alone does not establish that its surfaces were previously visible.
- After the retained-variant change at `281ae44586`, the focused `worldfadepipelines` test
  passed with Vulkan validation on llvmpipe 25, but the same interactive terrain flight still
  reported zero drawn triangles for 99 of 120 steps. On an RTX 4050 Laptop at 192x108, a
  single 120-step run reported zero drawn triangles on every step and zero shadow triangles
  on the first 16; six pipelines remained pending at the end. No blocking compile or budget
  denial was recorded. The low frame times of that run do not measure a complete scene.
  The software flight also ended without near-field terrain patches. A separate exact-pipeline
  run at the same viewport and with reused packs and caches passed with five peak patches;
  the two streaming paths need not progress at the same rate, so this alone does not establish
  the cause. The async warm-up considered its resources settled with 10/10 meshes and 12/12
  images resident while reporting zero drawn triangles. Initial cached pipelines are allowed to
  delay their first surface; the flight's warm-up must also wait for coverage before timing motion.
- After that warm-up was corrected, one interactive-policy flight on RTX 4050 at `ca918f1d16`
  reported no frames without drawn geometry or shadow casters over 120 steps, median 2.43 ms,
  p95 3.87 ms and maximum 5.89 ms. It failed the final scatter coverage check, so these numbers
  do not validate the complete scene. The fixture submits through synchronous `Renderer.render`,
  not the asynchronous `Prism.View` path; compare a loaded view separately.
- Progress: `VulkanDevice.isCompiling` indexes pending material cooks by their full pipeline
  handle instead of scanning all jobs on every query. Duplicate jobs for one handle still use the
  first match in the current array, including cancelled jobs, and a reused slot's generation stays
  distinct. In five native synthetic processes, each querying all 10,000 fake pending jobs five
  times, the median fell from 2.255 s for the original scan to 1.562 ms for indexed lookups;
  these are isolated CPU measurements, not frame timings. At 10,000 simultaneous distinct handles
  the table held 32,768 slots of 32 bytes (1 MiB); its capacity remains available after jobs
  finish. On RTX 4050 at 192x120, a terrain flight with the same pose, one warm-up and three
  alternating samples per version gave maximum handoff times of 10.46/9.58/8.43 ms before and
  14.71/11.04/9.04 ms after. This shows no gain above noise; the flight created only about 31
  pipelines at its peak and pending jobs were not counted. Measure a cold, large-queue scene and
  its frame percentiles before attributing a visible gain.
- Progress: checking whether a material cook waits for a lane no longer searches the waiting
  array for each job during publication. A flag under the same pipeline lock follows each
  enqueue, lane admission and queue clearing at shutdown; a lane still takes the job and submits
  its work under that lock. In five native synthetic processes with 10,000 waiting jobs and
  50,000 uncontended-lock queries, the median fell from 81.4 ms for the scans to 2.49 ms for the
  flag, with flag samples from 1.23 to 77.6 ms under host contention. These are isolated wall
  times, not frame timings. The flag occupies existing padding in the measured 4,240-byte job.
- Progress: a material cook now retains its error in the result pipeline's existing error owner
  instead of reserving a second owner in every job. On the native Release build used for this
  audit, `VulkanCookJob` shrank from 4,240 to 2,944 bytes, saving 12.36 MiB for 10,000 live jobs
  before allocator overhead. This is object storage, not a process RSS measurement. Vulkan tests
  retain and report a failed deferred cook after its job is freed and exercise failed and recovered
  shader reloads.
- Progress: a Vulkan pipeline allocates its retained error owner only when cooking fails. Copies
  retain independent ownership, and an error is still available after the originating cook job
  is destroyed. On this native Release build, `VulkanPipeline` shrank from 1,808 to 520 bytes
  and `VulkanCookJob` from 2,944 to 1,656 bytes. Each reduction saves 1,288 bytes per live object;
  these are structure sizes rather than RSS measurements, and a failure allocates its error owner.
  Memcheck 3.24 reported conditional reads in `Swag.__closeMessages` for both error tests; the same
  report also occurs with an ordinary `catch` that does not use this owner, and is being investigated
  separately. No other Memcheck errors were reported in these tests; the custom allocator limits
  what its heap leak report covers.
- Progress: material pipeline storage grows beyond the previous 16,384-entry assertion through
  stable blocks in a lazily allocated directory. The first 64 blocks retain their in-place fast
  path. A Release stress test crosses 16,384 and 65,536 entries, resolves an alias beyond the old
  limit, releases and reuses the cache, and reads older blocks on another thread during growth.
  The sort key retains only low bits as a grouping hint; batching compares full pipeline state.
  A Vulkan test draws with actual indices beyond 16,384 after placeholder cache entries and
  matches a reference image, without allocating thousands of native pipelines. On this native
  Release build the cache object grows from 744 to 752 bytes and the first overflow directory
  adds 6,144 bytes, excluding its actual pipeline blocks. Across five processes of five
  synthetic samples of two million lookups among 8,192 entries, sequential medians were 2.17 ms
  before and 2.54 ms after; the other access pattern gave 2.97 ms and 2.53 ms. These isolated
  lookup measurements do not establish a frame-time change. Memcheck 3.24 reported zero errors
  in the two native stress cases; the custom allocator limits what its heap leak report covers.
- Evidence: a profiled `Prism.View.start` with 20,000 repeated triangles at 96x64 on llvmpipe 25
  returned its first image in 11.61 s with a separate XDG cache and 1.03 s with that cache reused,
  one process per state. The test harness disables Prism's local cook cache, so this is not a
  cold-versus-warm asset-cook comparison. The image was not verified complete. On the
  separate-cache run, scene extraction took 7 ms, scene upload 1.85 ms, environment preparation
  1.59 s and graph binding 0.49 s. A second separate-cache run placed 1.56 s of environment work in its command submission
  and saw three first-draw Vulkan variants. Preparing the default filter formats removed those
  three misses in another run, but its submission still took 1.39 s: no latency improvement is
  established. GPU spans on this software device include CPU execution and submission gaps. The
  environment-variant Vulkan regression also passed on RTX 4050 at `557c5bde13`.
- Evidence: a bounded worker look-ahead for per-primitive UV-density calculation was tested
  during `prepareSceneGeometry` on 128 distinct meshes totaling 640,000 mapped triangles, using
  the recording device. The isolated calculation fell from about 5.9–6.7 ms serial to 2.8–3.0 ms
  in one three-sample sweep, but five alternating process pairs showed no clear full-upload gain:
  the median of each process's third upload was 64.5 ms before and 62.8 ms with the prototype,
  with much larger outliers in both. The prototype was discarded; these synthetic numbers do
  not measure GPU upload or first visible frame. Profile larger file-backed scenes before
  introducing parallel work or delaying the first primitive to calculate every density in advance.
- Evidence: RTX 4050 `prismbench` on a file-backed tern inlet at 960x540, with fresh local
  asset-cook and shader caches then reused, returned its first readback at 3.30 s cold and
  45/44 ms warm, measured from import. Device and renderer opening took another 1.92 s cold
  and 246/253 ms warm. The driver cache was not cleared. The cold first frame counted 99
  shader compilations, including six on a pipeline-creating thread; this does not attribute
  the entire delay to compilation. The benchmark uses synchronous `Renderer.render`, shader
  fallbacks enabled and no deferred material pipeline preparation, unlike `View`. Its resource
  `full_detail_us` was 9.53 s cold and 68/73 ms warm, but the reported cold frame drew 12,000
  triangles versus 56,814 warm; neither result establishes a first complete image. The benchmark
  now rechecks mesh readiness when it finishes and can enable deferred material preparation;
  repeat with the same caches and measure final visual coverage separately.
- Evidence: during the Treatment Station demo on Vulkan lavapipe, the preparation counters stayed
  at 103 queued and two active native material pipelines over repeated polls. The camera had a
  frame, textures and meshes reported no pending cooks, and parts of the scene remained in
  fallback shading.
- Evidence: an imported corridor in Scope Release on an integrated Intel Arc at 2,400x1,400,
  Medium quality, textured direct light and no shadows averaged 86.8 ms over 34 images. The
  reported GPU time was 65.9 ms, including 24.6 ms forward and 19.5 plus 3.3 ms G-buffer;
  CPU time was 14.6 ms, including 1.35 ms streaming. CPU and GPU were constrained by the test
  machine, so these are indicative only. After changing `material.swg`, with meshes and textures
  cached, 187 pipelines remained queued after 82 s with seven lanes; none completed in a 25 s
  capture and the walls still used fallback materials. Measure individual cook stages and the
  moving camera before attributing the delay to the queue, shader compiler or driver.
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
  deferred. Reduce the remaining cost of trace variants for mixed materials.
  Build a level manifest of canonical variants and replay cold, SPIR-V-only warm and
  native-warm entries. Change driver identity and one shader source separately. Count
  synchronous builds, neutral fallback frames and first correct material at each camera.
  Exercise high indices and aliases during zone changes with old lists in flight on hardware.
  Verify draw sorting, coverage and picking, and measure grouping when different full indices
  share the sort key's low pipeline bits. Never reuse a live slot.
  Include actual attachment formats and sample counts in the manifest. Separate shader
  generation, native variant creation and binding. Inject truncated and read-only stores.
  Verify temporary pipelines preserve depth, shadows, alpha coverage and transparent
  ordering. Evaluate pipeline libraries or binaries only on supported
  drivers where native creation dominates. When supported, collect creation feedback and try
  fail-on-compile-required before entering the driver on a frame thread. Test wrong cache UUID
  and driver upgrades with recovery from portable stages.
- Done when: opening every showcase scene compiles nothing on the frame path, and a second run
  loads every pipeline from the cache.
- Related: std.prism.010, std.prism.materials.002, std.prism.materials.003,
  std.prism.gpu.006, std.prism.gpu.014, std.prism.shaders.084, std.prism.shaders.094,
  std.prism.shaders.098, std.prism.shaders.108

### std.prism.025 — Animate skins, morph targets and nodes

- Tags: #feature #optim #gpu #rendering #3d
- Lead: the shift of a lens (`Camera.xShift` and `yShift`, from the film offset of FBX and the aperture
  offsets of USD) is in the projection of the camera, but a view that looks through it stays centered.
  It needs a center in the rays that about fifteen shaders rebuild from depth, in the light grid and in
  the shadow cascades, which all assume one on the axis.
- Next: give Prism reflection probes placed by nodes as a new `NodeItem` kind. Allow an importer
  to supply a probe's authored capture and its influence volume (std.prism.gi.007).
- Next: use the [animation backlog](std.prism.animation.md) to establish equal-work CPU
  timings and whole-clip references first. Check skipped views, moving occluders and traced
  deformation before selecting faster paths. Compare bulk movement and pose reuse before
  introducing approximate crowd representations.
- Done when: all eight animation scenes match the glTF Sample Viewer within recorded sequence
  tolerances and 1,000 skinned characters meet a declared frame budget on named hardware.
  Publish the rig, view and pass configuration, CPU and GPU costs and frame p95.
- Related: std.prism.animation.001, std.prism.animation.002, std.prism.animation.003,
  std.prism.streaming.105, std.prism.gi.028, std.prism.import.005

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
- Progress: Per-view timings carry the serial of their submission report, including when GPU
  timestamps arrive after a later submission. Frame trace spans include the same serial.
- Progress: A published world snapshot tags its views with the simulation tick, including tick
  zero. Each accepted view report and its delayed timing sample carry that tick. The sample retains
  the accepted ticket on each queue. The minimap hand-off fixture matches the measured submission
  to the presented serial while checking that its final presentation copy has a separate ticket.
  GPU samples that complete during a newer CPU-only frame are collected before the newer sample
  advances the published statistics. Owned and borrowed view timings identify the request
  that produced them, even when resolved during a later request. The trace includes that serial,
  the simulation tick when known, and the last ticket on each queue that submitted work.
- Progress: The [host scheduling trace](../bench/render-benchmark/host/README.md#view-preparation-trace)
  separates animation and physics dispatch delay from worker time with opt-in `TaskGraph`
  readiness timestamps. The default scheduler leaves the readiness clock disabled, and the
  node footprint is unchanged on Linux x64.
- Progress: The [offline CPU report](../tools/std/prism/profile/README.md#summarize-cpu-jobs)
  reports median, p95 and p99 job durations and runnable-to-start intervals separately.
  It keeps the original job names, identifies wait jobs and leaves dispatch distributions
  empty when no readiness times were recorded.
  Its optional frame totals sum repeated job names within complete frames and report separate
  work and wait totals from scopes with no visible parent. A duplicate frame marker or dropped
  profiler jobs excludes that frame. Two existing captures and synthetic repeated and nested
  scopes check that a measured zero counts and that JSON and gzip results agree.
- Progress: A host graph with runnable timing enabled records when each view's submission
  job starts on a pinned executor or on the caller. The dispatch mark has zero duration
  and precedes any in-place recording. Its ready-to-start interval measures queue delay.
  The existing `submit` scope measures flushing and submitting commands. The recording
  fixture checks both dispatch paths and the default without runnable timing. The Vulkan
  host fixture matches six pinned dispatch marks to their submission serials and checks
  their thread and order relative to the submit scopes.
- Evidence: The [host replay](../bench/render-benchmark/host/README.md#view-preparation-trace)
  compares the caller with a dedicated executor. Across 28,800 matched recording-device
  ticks with three pool workers, simulation totals, indexed work and submission counts agree.
  In the changing-allowance mode with one worker held, main-view dispatch p95 was 19.5 µs
  on the caller and 38.2 µs on the executor. Submit work p95 was 9.6 and 15.5 µs.
  With no workers held, main-view dispatch p95 was 21.7 and 37.7 µs. Results are medians
  of four run p95s for each owner and occupancy. Two matched Lavapipe rounds per owner
  with synchronization validation covered another 1,440 ticks. At the automatic allowance,
  main-view dispatch p95 was 32.5 µs on the caller and 39.6 µs on the executor. Submit work
  p95 was 4.31 and 3.72 ms, respectively. All compared frames supplied complete profiler data.
- Evidence: The native host trace records the last command-list job to finish and the later
  end of the recording scope in the submission job. Both paths supplied complete timestamps
  across 1,440 matched Lavapipe ticks. With the automatic allowance, the interval between
  those events had a median run p95 of 31.2 µs on the caller and 46.5 µs on the executor.
  The runner preserves the two-column report for captures that only recorded scope end and
  ticket observation.
- Progress: `FrameStats.timedPassMs` returns no sample for a pass without a GPU measurement,
  including untimed transfer passes. A measured zero has its own value. Frame traces flag
  whether GPU timing is present separately from whether the clocks were calibrated.
  Calibration checks clamp the uncertainty window to representable CPU times, including
  a sample with a large enough deviation to cross either end of the clock range.
- Progress: The [offline profile report](../tools/std/prism/profile/README.md#summarize-measured-gpu-passes)
  counts measured and unmeasured frames. Per-pass GPU medians and p95 use recorded samples,
  including measured zero, and sum repeated pass names within each frame.
- Progress: The per-view profile timeline records changed presentation notifications on a host
  track. A request serial joins each notification to its measured frame and submission ticket
  when available. The capture counts presentation events and records when its storage limit is
  reached. The timestamp is the host notification time.
  A view's delayed sample keeps the tick of the applied world packet through frame handover.
  The native trace matches request and tick for presented and discarded frames, including tick zero.
- Progress: The view capture records each published timing independently of host request rows.
  A two-slot replay retires both GPU samples in one poll and matches each submission serial,
  request serial, graphics ticket and origin revision. A frame submitted before the capture is
  excluded even when its GPU work completes during the capture.
- Progress: An owned view polls its timer queries when it retires the image readback. A borrowed
  owner step polls after the submitted target is ready, including with no new request queued.
  The timing sample for the final request keeps its render ticket independently of the readback.
  A Vulkan capture on llvmpipe kept all four requests in both view modes; the owned capture
  previously kept the first three. The recording device distinguishes the render ticket from
  the copy ticket and verifies that profiling adds no queue wait.
- Progress: An owned view continues polling when an independent GPU queue outlives the readback.
  The recording device releases the graphics readback first and the compute ticket later. The
  completed image is available while the timing still describes the preceding request. The final poll
  publishes the original request and compute ticket, with no new submission or wait. The checked
  poll also preserves a typed device loss.
- Evidence: opt-in Vulkan pipeline statistics count assembled primitives, clipping and shader
  invocations per pass. The view and benchmark expose the counters. The Intel Arc integration
  checks split graphics passes, compute-only queues and validation-clean transfer-only copies.
- Next: a panel in Swag Scope's model viewer (lead, app.scope.model) drawing `View.frameStats`:
  one bar per pass and frame job with its median and p95, frame, CPU, GPU and critical-path
  medians, and a switch over `View.setProfiling`. Run the per-pass benchmark on GPU machines.
  Time copy-queue passes and reset their queries from the host.
  Distinguish runnable delay, worker time, device executor waits, slot reuse and actual
  presentation. Preserve missing transfer timestamps as unavailable. Check a trace with
  overlapping queues and a dropped frame against the host in std.prism.frame.018.
- Done when: a benchmark report on a GPU machine gives, per scene, the time of each pass and job,
  and Swag Scope shows them live.
- Related: std.prism.validation.001, std.prism.gpu.022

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
- Decision: the Vulkan debug path uses the device contract. Its shaders read push constants
  and the bindless buffer table. Debug geometry requires native bindless tables, storage buffers
  and indirect draws.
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
- Evidence: `Prism.Vulkan` (`src/device/vulkan/api/`) holds bindings generated by
  `tools/std/vulkan/generate-bindings.py` from the Khronos `vk.xml` pinned by tag `v1.4.309`
  and SHA-256. `Vulkan.Loader` builds global,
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
  and SHA-256 beside them. Then exercise reversed depth (std.prism.frame.033).
- Done when: Prism renders the showcase scenes through Vulkan on lavapipe and a GPU with zero
  validation messages, and a shipped Swag Scope draws them from its baked set.
- Related: std.prism.010, std.prism.021, std.prism.gpu.006, std.prism.gpu.014,
  std.prism.gpu.020, std.prism.shaders.090, std.prism.shaders.095,
  std.prism.shaders.096, std.prism.shaders.097

### std.prism.032 — Light outdoor scenes with a physical sky, aerial perspective and fog

- Tags: #feature #gpu #rendering #3d
- Next: Combine the physical sky and local medium in Sponza and a valley with a lake.
  Verify the clear atmosphere before adding local density. Lock exposure and capture noon and
  grazing light with and without clouds.
- Evidence: The Preetham dome and the height profile have separate controls. Blended surfaces
  already read FogTail in blended.swg. Glass reflection, refraction and reflected sky each need
  their own path length.
- Done when: The same solar direction, sky radiance and extinction explain the visible horizon,
  shadowed arcade shafts, distant ridges, reflections and transparent surfaces. Show the
  separate contributions in a capture and retain the economical daylight path.
- Related: std.prism.atmosphere.004, std.prism.atmosphere.005, std.prism.atmosphere.012,
  std.prism.postprocess.020, std.prism.validation.026, std.prism.shadows.001, std.prism.gi.001,
  std.prism.gi.002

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
  Use std.prism.frame.005 to check imports before moving more work. Compare probes
  on graphics, blends only on compute and the complete update on compute at fixed
  quality. Collect overlap, total GPU span, p90, bandwidth, clocks and power. Test a
  glass view and a single-queue fallback. Gate each move on whole-frame cost.
- Done when: on a GPU with an asynchronous compute queue the frame time falls measurably on
  Sponza with all lighting on.
- Related: std.prism.026, std.prism.gpu.015, std.prism.gpu.022

### std.prism.050 — Describe the view's settings and diagnostics to the host that shows them

- Tags: #refactor #dedup #ui #api #3d
- Evidence: Swag Scope's model viewer restates Prism's vocabulary by hand: the cases of
  `Prism.ScreenSpaceDebugView`, `Prism.ProbeDebugView` and `Prism.RenderQuality`, their labels,
  their availability on the device and the command names that select them
  (`viewers/model/viewer.swg`, `prism.view.render.diagnostic.set`). A view Prism adds reaches no host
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
- Progress: The headless frame-timings command returns the identity of the measured request,
  including the simulation tick, origin revision and hosted submission serial when available.
  The command catalog and MCP tests query delayed measurements after a newer view completes.
  The device-profile command exposes the negotiated Vulkan adapter and capabilities through
  the same catalog, including whether startup has completed.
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
- Asset transfers now apply the same bound to their separate timeline. An invalid counter leaves
  the last known completion and keeps the recording slot and staging occupied. When loss has
  already been observed, collection uses the saved completion without querying the device.
  A Vulkan regression holds the graphics queue, returns an impossible counter for a pending asset
  copy, then opens the queue and confirms publication and exact readback on the real signal.
  Standalone asset servicing now returns the terminal Vulkan error when polling first observes
  device loss. Subsequent stream checks return the same error without starting more GPU work.
  The simulated lost stream keeps the last successful completion and the pending recording.
- Progress: A borrowed view propagates device loss in the owner step whose submission failed.
  The failed request keeps its render completion timestamps. A queued or later request is retired
  without them. The native fixture accepts the first Vulkan submission, fails the second and
  checks that the held earlier frame can still be released and no new frame is handed to the host.
- Progress: An owned view also retires its newest request when its readback detects device loss.
  The failing copy retains its timestamps. A newer queued request and later requests complete
  with the same error and zero timestamps, and the worker stops admitting frames.
- Progress: An owned frame's job reports device loss through both asynchronous rendering and
  synchronous picking. The view publishes its terminal state with the failed result. An already
  prepared successor inherits the terminal error at handover before it draws.
- Progress: Device loss retires each pending pick as unavailable against the frame it selected.
  A late copy cannot replace this result. A new pick on the lost view also returns its requested
  frame serial, including the resolved latest frame when that was requested by default.
- Progress: `ViewStatus.deviceLost` exposes terminal device loss to the host independently of an
  ordinary frame failure. An owned pick wait can report the loss while no frame copy is active.
  The last completed frame keeps its timestamps when the pick finds the loss.
  The status also keeps the first loss observation's host time and originating frame serial
  as later requests are retired. Polling can report a loss before any frame starts, leaving
  the originating serial zero.
- Progress: The Vulkan flight log keeps at most 2 KiB of pass names per submission and marks
  omitted names. It counts every submitted command even after reaching the name budget, and
  clears the truncation marker when a ring slot is reused. The loss report includes the
  process, ticket issuer, adapter UUID and host monotonic time so diagnostics from multiple
  devices can be correlated with the view's terminal observation. Render graph submissions
  and borrowed view handoffs carry the host request serial or accepted render serial when
  available. The Vulkan log keeps these values with the queue ticket and pass names.
  A submit that returns device loss records its proposed signal as a failed attempt with the
  Vulkan result. The queue summary retains the last accepted ticket. A native fixture accepts
  the first submission, fails the second and checks both values and the request serial on the
  failed line. A recorder test checks that a reused trace entry clears the failed result.
  Each lost device keeps a report named for its process, issuer and observation time.
  The compatibility path is replaced atomically. Two devices sharing a cache retain both
  reports, and later errors on the first device keep its original report.
  `VulkanDevice.deviceLossReportPath()` returns an owned path to that device's saved
  archive. Two devices sharing a directory return separate paths after the compatibility
  report is replaced. An unwritable cache leaves the archive path empty.
  `View.deviceLossReportPath()` gives the host the archive of an owned or borrowed view
  without a driver query. The borrowed view keeps the same path after retiring more
  requests on the lost device and while a replacement device opens.
- Next: retest the Sponza camera now that rejected visibility fragments exit before shading.
  Use `VK_AMD_buffer_marker` or `VK_NV_device_diagnostic_checkpoints` where available to report
  the last completed pass on `VK_ERROR_DEVICE_LOST`. Recreate the device and re-upload the scene
  from the render world and the cook cache without restarting the host.
  Inject failure before recording, between two submissions and during presentation
  while a target is leased. Verify the host receives one terminal result per frame and
  a stale ticket cannot unlock a target after device recreation (std.prism.frame.007).
  Correlate the flight log with device generation, host frame, queue, submission and pass.
  Preserve the last completed value and pending work even when querying the lost device fails.
  Verify the first restored image after rebuilding descriptors, pipelines, streamed assets and
  temporal histories.
- Done when: a deliberately hung test pass is named in the report, and Swag Scope shows the
  scene again after the device is recreated.
- Related: std.prism.026, std.prism.gpu.002, std.prism.gpu.020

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
  Replay a fixed input sequence with one to four frame slots where supported.
  Measure event-to-present p50/p95/p99, missed refreshes, queue depth, repeated images
  and simulation stalls. Compare FIFO and latest-ready policies with a slow presenter.
  Keep CPU completion, GPU completion and actual presentation separate.
  Compare XCB FIFO and Windows DirectComposition under the same load. Separate
  acquire, shared timeline waits, presents and displayed
  timestamps. Mark unavailable observations explicitly. Include resize, minimize, occlusion and
  restoration with the host driving the only pacing loop.
- Progress: ViewStatus reports host request and publication timestamps for its completed
  serial. A discarded readback keeps the previous timing, and a request retired by device
  loss has no completion timing. Native borrowed cases cover both published success and failure.
- Progress: `ViewStatus` also reports the presented serial and the monotonic timestamp of the
  host's notification through `setPresentedFrame`. A failed newer request and a repeated
  notification leave that pair intact. The timestamp measures the notification made by the
  presenter, which can occur while painting before hardware display.
- Progress: The [offline presentation report](../tools/std/prism/profile/README.md#summarize-host-presentation-latency)
  joins per-view trace events by request. It reports median, p95 and p99 separately from the
  request and CPU submission to the host notification. Each distribution counts missing events
  independently. A completed draw can provide its request time even when its GPU timing is pending.
  The same report counts pending requests replaced before rendering. It follows each recorded
  chain to its last observed replacement and checks whether that request has a completed draw.
  Publication markers separate request-to-publication from publication-to-notification. An
  owned view records when its image is published. A borrowed view records when its target
  offer is visible, before any remaining graphics-ticket wait. The native delayed-overlay
  replay matches 32 publications to 31 notifications. An owned-view fixture records two
  publications and one notification when the newer CPU image replaces an unread one.
  The take markers split the interval again. The borrowed replay takes 32 frames and notifies
  31, with a median 4.50 ms from publication to take and 0.44 µs from take to notification.
  The owned fixture takes only the newer CPU image and gives the older one no take marker.
- Progress: The view status identifies its pending render request and counts borrowed offers
  awaiting the presenter and frames held by it. The snapshot reads exchange state without a
  device query. The native fixture checks request replacement and consuming the newest offer.
- Done when: a camera moving at constant speed shows even frame intervals under load, and the
  measured input latency is reported and lower than with the default queue depth. Submission
  can continue while an older image finishes whenever a compatible slot is available.
- Related: std.prism.026, std.prism.postprocess.002, std.prism.gpu.010, std.prism.gpu.018,
  std.prism.gpu.019, std.prism.gpu.022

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
- Progress: Scene upload resets the default and retained views' histories, fog clock, temporal
  phase and scene-dependent light caches. An upload on the device thread runs before the first
  camera reads that view state. Picks and their snapshots carry the scene revision of their frame.
  A late completion from a replaced scene expires instead of supplying a selection for the new one.
- Evidence: The Vulkan scene-switch fixture compares the new scene pixel for pixel with a fresh
  renderer for the standalone view, a pair of views with a skipped secondary view, and upload
  within the prepared frame. The earlier display target stays readable and keeps its pixels.
- Next: Compare exposure, motion and probe convergence with a fresh renderer across an interrupted
  LOD fade and a camera cut. Include a presenter reading a prior target while the new scene draws.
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
- Progress: Hybrid screen reflections read the base level of the lit scene history. The copy
  now writes just that level when no screen-space resolve reads coarser levels. The two banks
  use 10.54 MiB fewer texels at 1080p and 42.19 MiB fewer at 4K. Screen-space reflection and
  diffuse resolves still build the chain. Reactivating either resolve regenerates the history.
- Validation: 24 matching odd-size Vulkan captures across hybrid, hybrid plus diffuse, and
  screen-space reflection modes are byte-identical while the camera turns. A native test
  switches among the three modes and checks both bank descriptions and the recorded mip builds.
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
- Progress: decoded images use neutral bindings until background preparation publishes them.
  With texture cooking enabled, dedicated workers build their mip chains, including separate color
  and data levels for shared uses. Scene-owned views retain the source without copying it.
  Scenes whose images are all decoded no longer scan geometry for texture demand, which needs no
  per-vertex density for whole images.
- Evidence: snapshots of decoded pixels through borrowed `Renderer.upload`, `GeometryStreams.build`,
  eager mesh keys and device resource creation still happen during scene integration. With texture
  cooking disabled, the device still generates mipmaps after background pixel preparation. Replacing
  a scene also joins its abandoned streaming work. These paths can still delay a frame. Borrowed
  images retain their snapshot charges while waiting: if the snapshots and even one complete cook
  workspace cannot fit the configured budget together, no queued image can start. An image whose
  workspace alone exceeds that budget can also wait indefinitely, including in an owned view.
  Guarantee forward progress without a synchronous fallback or exceeding safe host memory, while
  retaining parallel admission for all cooks that fit; this needs bounded incremental preparation
  or another way to release source memory, not merely a retry of the same reservation.
- Measured: `renderer.maskframes.swg` uses a RecordingDevice and four decoded 1024-square
  masks, with ten alternating fresh processes on the cloud host after other sessions paused
  their builds. From b1a507d81a to 820b26f246, median upload fell from 18.6 to 16.2 ms, but
  the first render call rose from 100.4 to 132.1 ms and mask settlement from 18.6 to 148.4 ms.
  The median of each run's 30-frame p95 rose from 1.65 to 2.16 ms. First frames ranged from
  68 to 764 ms before and 71 to 431 ms after. The host allowed five affinity CPUs with a
  four-CPU cgroup quota; concurrent cooks may compete with frame work. These revisions include
  other changes and the recording device measures neither GPU execution nor presentation, so
  profile a real view and quantify scheduler and quota contention before attributing the frame
  regression.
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
  Sweep 8,191, 8,192 and 8,193 draws with and without separate shadow and transparent
  lists. Time serial pipeline resolution, compaction, stable key generation, sort and
  publication. Verify equal keys retain order and compare worker time with elapsed time.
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
  Reuse the same HUD overlay instance in four cameras. Compare per-view storage with
  the separate frame slot fallback of beginViewBatch. Trace waits at slot wrap and
  verify mapped records stay unchanged until their final reader retires.
- Done when: a frame never waits for HUD layout, uploaded records and hit testing agree,
  and publication reduces device-thread work without increasing frame time or adding
  visible interaction lag.
- Related: std.prism.027, std.prism.058

### std.prism.193 — Finish FBX import

- Tags: #feature #conformance #rendering #3d
- Evidence: `Prism.Fbx.Importer` leaves out patches, volume lights and the texture layers over
  the first one, and names them in `Scene.ignoredExtensions`. The scene has no light in a volume
  and one texture per slot.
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
  Separate the journal path from DrawTable.refreshAll. With an already sized table,
  expire the cursor and change only the first and last of a million records. The span
  exceeds the quarter-table threshold, so 288 useful bytes can lead to a 137.33 MiB
  draw write. Compare a block bitmap and merged runs at 0.01%, 1%, 10% and 100% dirty,
  clustered and scattered. Report bytes, ranges, CPU time and cull hierarchy validity.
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
  measure was back to 58 ms. None of ten captures of the reference engine checked in the same session, alternated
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
  release and in safe, on different checks each time, each by little: the corner step of `duo-blue` and `duo-amber`
  from 4.1 to 4.9 for a bound of 4, the wall stripes of `relay-silver` and `uplink-gold` from 1.01 to 1.23 for a bound
  of 1. Only the integrations of Windows with the Vulkan SDK run it (`integration.renderer.vulkan.long`).
- Evidence: the test of the same file at line 13 failed once in safe, its dark patches at 2.104 percent for a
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

### std.prism.207 — Explain the CPU device tests that never end in a parallel Release pass

- Tags: #bug #test #flaky #windows
- Evidence: on Windows (20 cores, 14 GB), on 2026-12-27, `tool.py batches -bc release --module std/prism` stopped twice at the
  1200 s limit: on `4153f1c4a2` in `shaderstages.traceprobes.swg:55`, `shaderstages.transparency.swg:25` and
  `cpu.shaderchecks.swg:44`, then on `ec241f091b` in `shaderstages.visibility.swg:169`. Each test passes alone.
- Evidence: the stopped process had used 0.6 s of CPU. Its main thread waited on a condition variable, under the test, and its 19
  workers slept in one other wait: a wait that nothing ends, not a long computation. The build had no symbols.
- Evidence: not reproduced since. The one batch of the last case ran 900 times alone without it, and eight whole passes on
  `024f596e1a` and `64d3d1a3f0` had none, four of them with a print on the joins of `runtime/scheduler.swg` that wait more than 30 s.
- Evidence: on 2026-12-28 the golden pass stopped the same way in `golden/cpu.animation.properties.swg:58`: 0.7 s of CPU,
  21 threads, until the 1200 s limit. The test passes alone. The build had no symbols.
- Evidence: Four Linux Release debug replays, two in parallel, reached their 75 s limit after
  82–97 seconds of CPU time and completed three or four tests per process. A stack showed the
  main thread running the software vertex interpreter. These runs did not reproduce the idle
  wait seen on Windows.
- Progress: A native timeout now keeps the totals of tests that already completed. A Linux
  replay passed nine tests before the timeout, which the previous driver reported as zero.
- Progress: `tool.py batches -bc release --debug --module std/prism` builds the optimized
  batches with symbols and preserves each executable in the directory named by its batch log.
- Evidence: A symbolized Linux Release replay used two batches in parallel and three runtime
  workers per process with shader checks disabled. It completed in 1,089 seconds with 2,047
  tests passing. The one failure was the graphics API boundary check on the explicit Vulkan
  error type in mesh streaming. Process CPU was sampled every two seconds, with stack capture
  armed after 15 seconds of inactivity. The replay produced no idle captures.
- Next: when the idle wait happens again, capture its stacks from a symbolized Release batch.
- Done when: the wait that nothing ends is named and corrected, with a test that shows it.

### std.prism.208 — Hold a very large imported level in less memory

- Tags: #optim #memory #rendering #3d
- Evidence: one minute after opening, a level of about two million instance slots and 0.85 million traced instances
  takes about 7 GB of private memory in Swag Scope, on a laptop with 14 GB and a GeForce RTX 4050 of 6 GB.
- Next: the largest blocks left, each named by the stack of its allocation:
  - The draw records on the GPU, 279 MB: 144 bytes for each instance slot. Derive the normal matrix in the shader, or
    page the table so that empty and distant slots cost nothing.
  - The memory of the driver for command buffers, several hundred megabytes in blocks of 32 MB. Record fewer commands
    for the shadow casters; `trimCommands` in `gpu/src/vulkan/resources.swg` only returns what an unusual frame left.
  - The indirect draws of the virtual shadow slots, 130 MB, and their table, about 45 MB in each frame slot: they hold
    room for every caster of a group in every slot of that group.
  - The scratch memory of the top level acceleration structure, 65 MB, kept between two builds. Release it once the
    instances stay still. A change that does so passes its tests, but waits for std.prism.209: one of its three trials
    lost the device.
  - The staging memory of the first upload, about 280 MB for a short time: write directly to device memory that the
    host can map. This can only help a GPU that shares all its memory with the host, and none was measured.
- Done when: each block above is reduced, or its size is justified by a measure of the frame time.

### std.prism.209 — Explain the device losses and the giant buffer on a very large imported level

- Tags: #bug #investigate #flaky #gpu #3d
- Evidence: on 2026-12-30, on Windows with a GeForce RTX 4050 Laptop GPU and driver 32.0.15.5599, Swag Scope lost the
  Vulkan device three times while it showed a level of about two million instance slots, each time with an error 153 of
  `nvlddmkm` in the system log.
- Evidence: the last loss came 53 s after the start, at frame request 192. `vkQueueSubmit2` returned the error on a
  list of one command, and every earlier submission was reported complete. Each frame of the report submits a group of
  about 85,000 commands, from the G-buffer to the readback of the virtual shadows.
- Evidence: the first two losses precede the changes of that afternoon to the memory of Prism. The third had an
  unpublished change that releases idle build scratch memory, which is not excluded as its cause.
- Evidence: in another trial, 29 s after the start, one storage buffer of 1125 MB was created in device memory, then
  the application released its scene and stayed at 1 GB. No device loss was reported. The two next trials did not do it.
- Evidence: a later probe attributes that buffer to the visibility history of the cluster cut.
  `GpuClusterCut.reserveVisibility` counts every instance slot times the words of the largest seeded mesh, and
  `GpuCullBuffer.grownWords` adds half. One run asked for 1124, 1125 and 3868 MB. A bound for it is being tested.
- Evidence: the cut buffer (`GpuClusterCut.prepare`) had three rooms without a bound, each now within a share of the
  device, and a repair without end: the views the CPU queues (1.3 million, 5 GB), the resolved records of the seeds (1.8 GB), the groups of the
  views that nothing gates (2.9 GB), and the repair of the shadow pages at every frame once the seeds were at their limit.
- Evidence: a fourth loss, with a change not yet published, came right after a gated view could write its values past
  the pool. The CPU test of the shader showed that write, and it is corrected. One trial of 41 s and one of 43 s
  followed without a loss, which does not prove the cause. The three first losses had not this change.
- Evidence: the longest pass measured on the GPU took 378 ms, and a frame up to 2.6 s.
- Evidence: a large cut buffer now grows by less and shrinks, and one instanced command draws each classic level. The
  largest cut of a trial falls from 883 to 694 and 679 MB, and the largest buffer from 1692 to 738 and 721 MB. Two
  trials of 55 s had no loss. The frames did not get faster.
- Evidence: in these trials most frames take 0.7 to 2.8 s. The virtual shadow rows take about 750 ms of the GPU, the
  G-buffer 155 ms and the virtual shadow allocation 125 ms. No shadow page view is retained from a frame to the next.
  Classic buckets of more than 8192 casters are not listed for each page, so each page draws all of them.
- Evidence: the process commits 9 to 10 GB on a machine of 13.7 GB, with about 5 GB in its working set.
- Evidence: on Linux, `renderer.meshpages.swg:1202` fails at times with "no caster cut the hierarchy" (2 of 3 full
  release runs at 67fc7c19af). The bounds of the cluster views are suspected, without a bisection.
- Next: explain that test failure first. Find why no shadow page is retained while the scene streams, and bound what a
  page draws of a large classic bucket. Give the classic levels of a primitive one room for all, rather than one for
  every instance in each level. Then repeat the openings.
- Done when: the cause of each is known, and repeated openings of such a level keep the device and bounded buffers.

### std.prism.210 — Keep Electric Dreams navigable from the first preview through streaming

- Tags: #optim #investigate #gpu #rendering #streaming #3d #test
- Progress: without a usable occlusion snapshot, camera demand skips the screen-space box
  measure of a draw with neither a streamed mesh nor a streamed material image. The depth
  feedback path still measures every candidate. A native synthetic replay with 200,000
  distinct instances at the same transform and two primitives, one percent streamed, measured
  three 20-frame averages of 3.74–3.92 ms before and 0.28–0.33 ms after. With all draws streamed
  the ranges were 3.67–4.69 ms and 3.82–4.15 ms. These are isolated CPU measurements, not full
  frames; measure mixed and all-streamed imported views separately.
- Evidence: `Renderer.streamingAllowsOverlap` rejects early preparation whenever any image or
  mesh streaming entry is active, including fully resident entries. The functional renderer test
  confirms that an active cell disables overlap and that it resumes after the last cell retires.
  This is a conservative ownership boundary: publication at handover can change the resources
  and lists that early preparation reads. Separate or snapshot those reads and mutations before
  allowing a loaded streamed world to overlap frames; measure the effect on a moving `View`
  with identical poses and residency. The test proves the scheduling choice, not its cost.
- Evidence: a native Linux probe of `RaySelection.update` with one million slots compared the
  existing temporary bitmap with an in-place bitmap and atomic change flag. Across five
  alternating process pairs, each reporting three 20-update averages, the median stable-selection
  cost was 1.46 ms before and 1.49 ms after; when half the slots changed each update it was
  2.82 ms before and 3.12 ms after. The in-place variant was discarded. Avoiding only the
  125,000-byte temporary bitmap did not improve this scan; investigate spatial selection or
  reuse across small camera moves, preserving boundary changes and ray identity.
- Evidence: on Windows at `34350ef9c6`, Release Swag Scope, i7-13700H, 13.7 GiB usable RAM,
  RTX 4050 Laptop 6 GiB, open `filesamples/samples/scene3d/ElectricDreamsEnv/Content/Levels/ElectricDreams_Env.umap`
  with `--mcp`, `open_files` at 1280 by 720. Scope reported a 1320 by 720 window, 1263 by 491
  output and, under load, 632 by 246 rendering. With existing caches, `get_camera` first reported
  ready at 2.78 s from launch with scene radius 2,306. By 14.16 s the radius was 82,874
  and orbit distance had gone from about 231 to 8,287. The preview obscures the cost of the
  handoff. Check how a turn made during it survives the change of pivot.
- Evidence: after the radius change, issue `prism.view.camera.move` with `yawDegrees: 2` and
  `forward: 1` four times then reverse both. Poll `get_camera` every 50 ms for each returned
  revision. From command reply to observed display the first three took 1.25, 5.47 and 63.55 s.
  Requests 262 and 263 still showed revision 2 before 264 showed 3. Polling itself stalled.
  These are end-to-end observations, not GPU times. A repeat gave 6.11, 7.20, 6.70, 6.70 and
  10.66 s. Record presentation and input timestamps inside Scope to separate both delays.
- Evidence: samples of `prism.view.frameStats` during loading, in ms. The runs differ in cache
  and residency. They isolate paths but cannot establish a speedup by subtraction.
  - Default, request 66 of the repeat took 3,144 including 1,636 in streaming demand.
    Request 69 took 2,082 with 77 CPU and 1,635 GPU. Virtual shadow rows totalled 1,237
    and allocation 209. Nearby `virtualShadows` reported 64 slots drawing, 20,152,900
    caster draws against 34,221,191 before culling and 134 pages waiting. A later sample had
    516,926 changed casters, 64 invalidations and zero cache hits. Counters are sampled
    separately and caster counts are not Vulkan command counts. Request 78 reported 2,982 ms
    GPU against 1,582 ms frame time. Check query retirement, serial association and overlapping
    passes before using GPU totals as wall time.
  - With `render.shadows.virtual.enabled: false`, request 169 took 3,138 with 2,597 GPU.
    Two classic shadow passes alone took 718 and 704. Switching shadow techniques is insufficient.
  - With `render.shadows.enabled: false`, request 96 took 10,489 with 10,138 CPU, 8,418 in
    prepare draws, 1,655 in streaming demand and 347 GPU in the G-buffer. The first move
    took 25.63 s. By request 105 the frame took 156 ms. The `lights` interval overlaps
    draw preparation in `scheduleViewPreparation`. Do not add it or the nested demand timers.
- Next: work in this order, with the memory guard in std.prism.211 from the start.
  1. Automate this route with a held movement, stop and return. Capture preview, world swap,
     first useful full view, streaming and settled frames separately. Join request, revision,
     queue waits, CPU tasks, GPU timestamps and present. Fix the invalid JSON returned by
     `prism.view.deviceProfile` for `features.name` and `identity` and test the complete MCP reply.
     Replay with frozen residency, fixed resolution and identical poses for each shadow mode.
  2. Split the CPU timers in `renderer.streaming.swg` and `renderer.draws.swg`. Count candidate
     items, occlusion tests, level choices, pipeline misses, waits and accepted draws.
     `measureViewDemand` can transform every item and `cullOccludedDraws` walks keys again
     with up to 32 proofs per candidate. Isolate these from `prepareDraws` before choosing
     the fix. Reuse visibility by cell and changed instance, aggregate demand by asset and
     cap integration per frame. Keep a drawable coarse level while refinement waits.
  3. Resolve std.prism.209 before expanding the cut. In `lighting/virtualslots.swg` measure
     buckets bypassing page lists above 8,192 entries or the 16 MiB list limit. Tile large
     buckets spatially, retain unaffected pages on stream completion and schedule by measured
     caster work and GPU time as well as pages. Bound classic cascades too. With shadows off,
     measure submitted triangles, overdraw and coarse fallback cost at fixed pixel count.
  4. Coalesce obsolete camera requests before expensive preparation, preserve the newest pose
     across the preview swap and bound work already queued. Measure GUI event gaps independently.
- Fixed-camera checkpoint (still open). Use `py tools/tool.py apps mcp swagscope`, the same
  map and window, HUD log and frame rate on, pipeline statistics enabled. Collect the view
  status, memory, cookStats and frameStats every half second. Compare the same camera and
  report missing assets with each measurement. The owner paused movement tests until this
  view is complete. These are sampled submissions, not percentiles of all displayed frames.
  - Before coarse-first delivery the G-buffer reached 526,141,297 input primitives.
    SM_MoneyPlant_04 and _05 alone drew 60,707 × 3,035 and 76,044 × 1,721 triangles
    while waiting for their hierarchies. Their first cuts have 188 and 107 triangles.
    Eager streamed geometry now waits for its base. Root requests, caster invalidation and
    shadow refresh share work across frames. The first 13.7 M sample still lacked most assets.
  - With coarse-first delivery the median of 44 samples after 11.5 s was 291 ms.
    After adding adaptive LOD and mip demand, CPU preview and retry, 39 samples after
    11.5 s gave 291 ms median and 1,099 ms worst. At 44.6 s, 632 × 246 to 1263 × 491,
    a 175 ms frame still drew 193.5 M input primitives. 365 of 729 visible meshes and
    337 of 401 visible textures were missing. Cache progress and coverage differ across
    runs. No sustained frame-time gain established.
  - The current map path bypasses world streaming. Scope hands a Scene to View, which
    extracts every visible node and activates streams on upload. The actor file windows
    limit concurrent import reads only. An instrumented camera pass found 124,655
    placements of one primitive, 30,515 distinct transforms inside the frustum, 22,066
    projected boxes under a pixel along both axes at 632 × 246, and 16,362 possible
    occlusions. The CPU proof rejected none. A primitive with no GPU seed now chooses
    a classic level by screen error. This fallback cannot replace spatial aggregation.
  - Swag Scope's import report now reads the root WorldPartition export and follows
    RuntimeHash to its spatial grids. ElectricDreams_Env explicitly sets bEnableStreaming
    false. Its MainGrid has 256 m cells, 768 m loading range and a null HLODLayer.
    No WorldPartitionHLOD actor reference was found in the external actor packages.
    Applying that inactive range as a cutoff would remove scenery without replacement.
  - Prioritize spatial selection before individual instance processing. Keep a compact
    index of static placements outside RenderWorld. Traverse from coarse cells by
    projected error and screen coverage. Give the camera neighborhood priority, mount
    distant HLOD parents and admit child catalogs only as measured time and memory allow.
    Preserve uncooked coverage until its replacement is ready. Carry source identity,
    baked lighting, wind, material variants and shadow reach across changes. Measure
    active cells, live slots, parent coverage, missing bases, activation and retirement
    separately. Test the borrowed and standalone view paths. Exclude animated nodes from
    static aggregation. The first step honors authored end distances for static instanced
    nodes (app.scope.model.022). This leaves most of the world active. The next fixed
    run still reached 202 M input primitives. The measurement harness stopped the run
    after 25 s as available memory fell to 733 MiB. No speed or memory gate passed.
  - Fixed camera, spatial leaves for instances with an authored end distance. Morton
    ordering in each node keeps source indices stable. Of 409,045 placements in 6,475
    leaves, 91,029 were in fully covered leaves and 50,792 in partly active leaves.
    All remaining leaves had no live slots. 1,717,762 slots still live across the world.
    At 28.8 s the frame took 276 ms with 445 visible meshes still missing. The memory
    guard stopped the run at 29.5 s with 766 MiB available. No sustained gain claimed.
    Discarded a separate CPU draw filter for boxes missing every pixel center. It ran
    too late to save streaming and visibility work and showed no stable frame gain.
  - Share bounds between streaming occlusion and screen measurement in the existing
    parallel batches. Compact the measures and draws together in source order. Swag
    Scope at the fixed camera, 12 to 22 s, 10 distinct frames with depth feedback per
    run. Median combined CPU cost of measure draws and occlusion demand fell from
    37.17 to 6.08 ms. Median frame time was 305.57 then 279.09 ms. Different streaming
    progress prevents attributing the full frame difference to this change. The latter
    run still had 500 of 726 visible meshes missing at 21.9 s. The memory guard stopped
    it at 22.8 s. Retrying stalled cluster cuts as one group reduced only two of the
    sixteen measured attempts over 1,000 triangles. Discarded that experiment.
  - Local source editor 5.9, RTX 4050, same umap opened directly.
    World Partition initialized in 75 s. MapCheck reported zero errors and warnings.
    Engine initialization took 251.32 s. The editor logged 20 over-budget asset
    compilation messages. Our external memory watchdog terminated it at 253.3 s with
    10,094 MiB private commit and 195 MiB available system RAM. No verified viewport
    or frame rate. This was not an editor crash.
  - Rejected a one-instance HLOD per Morton subtree. The displacement bound at a
    pixel retained all 1,705,672 eligible live placements. At 32 pixels it would
    still need 880,197. Preserve multiple surfaces in distant aggregate geometry.
    Single-sample Vulkan now rejects spatial nodes that miss every sample before
    generating GPU lists and cluster seeds. A fixed run at 40.6 s had 156 M G-buffer
    inputs, 169 ms frame time, 384 of 684 visible meshes missing. A traced placement
    pass alone reached 620 ms. Different coverage still prevents a controlled speedup claim.
  - Game mode of that editor on the same level still waited for static meshes (62/830) at
    107.1 s. The watchdog stopped the trial at 308 MiB free, 10,417 MiB private.
    No playable frame observed. Two handled EDSMixManagerSubsystem PostInitialize
    assertions preceded this. Asset compilation ran over its estimate of free memory.
  - Respect explicit per-instance ray tracing mode 3 in the configuration of the source project.
    This project sets 100 m to the nearest box and 2 degrees apparent radius. The
    static view selected 10,577 of 1,717,762 slots for secondary rays independently of
    rasterization. On two fixed-camera runs, 10–41 s, peak observed traced placement
    job fell from 620 to 55 ms, traced scene from 108 to 2 ms. Frame medians of
    233 and 252 ms respectively do not show an overall gain. GPU spikes remain.
  - Reuse the selected ray coverage seeds across proxy arrivals. The same 10–41 s
    window showed 1.83 ms peak sampled placement work compared with 55 ms. Median
    total frame time was still 266 ms, with a 1.10 s spike. Do not equate this CPU
    saving with a faster frame or a complete view.
  - The Vulkan cluster merge prepares a distant camera index range with its root.
    Both CPU and GPU camera selection test the added displacement in projected pixels.
    The original root stays resident for close instances, shadows and tracing. On the
    same fixed view, 25–45 s, the median G-buffer dropped from 161.5 M triangles and
    95.1 ms to 29.6 M and 21.6 ms. Median frame time fell from 345 to 71 ms. These
    are warm, still incomplete views with different residency. Shadow rows alone
    still reached 563 ms during startup. This is per-mesh LOD, not a cell HLOD.
    Check thin surfaces, disconnected foliage and silhouettes against a complete
    reference. Cold deliveries without a cluster merge still lack this range.
  - Virtual shadow pages compact classic instances and caster offsets into one
    indirect draw per run. Remove the 8,192-entry exclusion and share a device-sized
    scratch allocation across pages. With timing alone, eight simultaneous pages
    still lost filtering (3.36 M casters). Pace grants against the peak observed
    list size too. The repeat sampled at most 88,205 casters and 41 ms of shadow
    rows before the RAM guard at 39 s. A frame at 16.8 s still took 1.92 s, with
    1.02 s in light upload and 502 ms declaring visibility/depth passes. Audit
    the CPU fallback while roots are pending and frames that cannot fit one list.
  - While a virtual caster awaits its cluster root with just the merged base
    available, send its instances straight to the classic GPU buckets alongside
    seeded primitives. The repeat sampled a 292 ms worst frame after 11 s
    (124 ms light upload) vs 1.92 s previously. RAM guard at 33 s. A 2.04 GiB
    cook reservation and 160 queued textures were unchanged for over ten seconds
    without an active cook. Check for a staging and cook admission cycle.
  - Release source staging for streamed texture retries and sample the remaining
    shared cook allowance. This drained the queue but left one 2.04 GiB reservation
    for an unread mesh. Check staging before claiming a mesh workspace as well.
    On repeat at 35 s no reservation remained, 23 visible textures lacked pixels
    and 80 needed another cook. At 28 s without the mesh check 353 lacked pixels.
    The guard stopped the repeat at 35.5 s with 9.72 GiB private and 740 MiB free.
    Recheck starvation for large sources and account for retained scene memory.
  - Give visible opacity maps priority until the first mip arrives. At 39 s the
    fixed view had no missing textures but still lacked 49 meshes. The RAM guard
    stopped it. Reserve the validated table counts for mesh clusters and packs
    and index resource names in place. Two subsequent openings reached 58 and
    55 s without the guard. On the instrumented openings, live large allocation
    payloads at 36 s were 3,861 MiB before and 3,269 MiB after. Residency differed
    (381 missing textures before and zero after), so repeat on matched content.
    At 45 s and later the median frame took 74 and 89 ms respectively. The second
    still lacked 44 meshes, with 34 million triangles in the G-buffer. Neither
    opening qualifies as a complete first frame.
  - External single-range decoders can now supply a temporary mesh when the normal
    cook does not fit. The source editor welds corners inside each material slot and Prism
    produces a sequence of increasingly coarse cuts delivered in reverse order.
    One provisional level alone reached 321 million G-buffer triangles late in
    the trial. Two levels left a large jump on cliffs. With intermediate cuts
    and workspace accounting, the 45-65 s median was 30 million, 22 ms in the
    G-buffer and 104 ms per frame with 19 of 720 meshes missing. All 459 visible
    images had pixels. Peak sampled scene transition was 1.84 s. The preview
    still reads the description arrays, can smear attributes at seams and only
    retries full geometry on reactivation. Replace with adaptive range reads,
    preserve seams and allow live recovery before closing this item.
  - Propagate loader cancellation through editor package range reads and mesh decoding.
    A fixed-view trace still spent 775 ms stopping the preview mesh loader.
  - The full scene lost both occlusion phases because history used the largest
    cluster bitset stride across all slots. At 1,717,762 slots and 1,122 words
    each, the request exceeded 7 GiB against 370 MiB. Keep instance occlusion
    in the G-buffer when this happens. Retest previously hidden gated instances
    against current depth, draw newly exposed ones at a resident level and
    resume normal cuts next frame. Camera lists omit the shadow offset array.
    After 54 s, median G-buffer time including the second phase went from
    22.3 to 12.2 ms and triangles from 30.1 to 19.2 million. Median GPU time
    went from 40.6 to 30.9 ms but frame time from 94.1 to 96.1 ms. Residency
    differed (about 30 meshes still absent versus 19). The guard stopped the
    repeat at 61 s with 652 MiB free. A previous transition still exceeded
    240 million triangles. Keep tracking CPU time and residency separately.
  - Stop atlas invalidation when no nonpaged draw can be invalidated. On late
    fixed samples shadow planning fell from 12.6 to 5.9 ms. Use missed target
    intervals to adjust detail feedback and interactive texture admission.
    Keep deterministic texture counts for fixed replay only. The Vulkan
    prefetch cases verify zero detail reads ahead of the tails.
  - A pending preview request supplied the old camera to the new scene. A
    0.3 mm difference on its next request changed distance membership, kept
    1,717,762 CPU draw records and allocated two temporal transform arrays.
    Submit the replacement request before borrowed extraction. The full view
    then stayed static with zero retained CPU draw records. The 65 s run
    reached all 459 visible textures but still missed 25 meshes. After 54 s
    median frame time was 95.5 ms, GPU 30 ms, both G-buffer phases together
    10.4 ms and 13.5 million triangles. Peak private commit was 10.5 GiB.
    Missing geometry and white surfaces still preclude visual acceptance.
  - Adapt the preview grid to available workspace. This reduced missing meshes
    to eight in a 65 s capture. For editor mesh descriptions, retain attribute
    offsets and read normals, colors and UVs only for selected corners, sorted
    by source index. The subsequent fixed capture still lacked six meshes but
    had all visible textures at 70 s. From 60 s onward median submission time
    was 73.5 ms, CPU 37.8 ms, GPU 29.4 ms and G-buffer 6 ms. These are separate
    openings with different residency. The decoder still holds positions,
    corner indices and triangle arrays. Stream these in windows before expecting
    the largest sources to fit. Check the remaining white and black surfaces.
  - In a longer fixed opening, 48 samples at 75–105 s gave a median 80.9 ms
    per frame, 45.1 ms CPU and 25.7 ms GPU. Three visible meshes were still
    missing at the end. Bypassing cluster seeds when the distant mesh passed
    the coarsening threshold increased the median cluster pass from 9.2 to
    11.3 ms and total GPU time to 26.1 ms. Discarded that experiment. Measure
    spatial rejection before expanding instances instead. The lights timer
    includes waits for draw preparation and must not be added to it.
  - Bound camera lists with spatial blocks in still worlds. The full fixed
    view on Electric Dreams reserved against 876,992 candidate placements
    instead of 1,717,761 before expanding levels and material sections.
    This is a conservative capacity, not the draw count. Shadow views keep
    their own capacities. Sorting dense camera placements in Morton order
    before forming the blocks further reduced that bound to 569,408 while
    retaining source-indexed handles. Both runs ended under memory pressure
    before a stable timing comparison. The first stopped at 44 s with
    about 743 MiB free while another build was active. Recheck steady time
    independently. The source placements and the draw table are still global.
  - Also isolate work at the coarsest cut. A diagnostic frame still placed 906 triangles
    of SM_LichenedForestBoulder_01 30,515 times and 5,635 triangles of SM_DryRiverBed_01
    2,659 times. Measure root reduction, spatial visibility and group-level LOD for these
    repeated draws. Slice the remaining full traced placement rebuild and compare complete
    fixed views before resuming the route.
  - Scope now exposes `prism.view.render.view.clusters`. Colors identify packed
    cluster pages, gray marks conventional levels. At a fixed 3 m on one isolated
    SM_MassiveSandstoneCliff_03, the old inspection path shaded the whole scene
    before replacing it. The debug draw itself took 0.11 ms. Median GPU time
    for clusters and normals fell from 29.28 and 28.02 ms (1561 x 829) to
    5.64 and 5.75 ms (1976 x 1049), same 2769 x 1470 output, dynamic resolution.
    The lit path still took 32.01 ms (1699 x 902). These are isolated samples,
    not a full scene run. Raw surface views now skip temporal jitter.
  - Audit the cluster versus classic choice. At 23 m a candidate with 2,071,935
    triangles exceeded the savings threshold, so the renderer submitted the
    entire 2,499,999 triangle level. Compare projected error, visible coverage
    and measured cost against coarser resident cuts, including while pages
    are missing. Keep CPU, GPU and streaming decisions consistent.
  - Camera cuts now stay on clusters when drawable. Retain intermediate
    pages and recycle spare room for visible meshes after zooming out.
    Dynamic presets project the estimated spacing of child triangles onto
    the current raster grid, with the view's timing feedback. The estimate
    distributes the mean projected area of the bounding box over the mesh.
    Compare against local triangle area on thin or unevenly tessellated meshes.
    In Swag Scope the isolated Electric Dreams cliff at 23, 70, 140 and 280 m
    submitted 615,440, 76,673, 17,737 and 3,685 camera triangles. At 23 m
    (1976 x 1049 internal, 2769 x 1470 output), median lit GPU time fell
    from 14.20 to 12.91 ms, displayed intervals stayed near 17 ms.
    The first sample 160 ms after returning from 280 m had 615,440 triangles
    again with 34.1 MiB cached. Check every frame under memory pressure,
    shadow and ray tracing demand, then repeat with the full map.
- Done when: proposed gate on this PC, three cold and three warm runs, default lighting,
  same output and recorded internal resolution. Show the preview within 3 s and a controllable
  full view within 10 s. Over a 60 s route from handoff, target p95 displayed intervals
  at most 50 ms, p95 input to present at most 100 ms and no stall above 250 ms. Report
  misses and worst cases per run. Check matched frames for holes, missing foliage, shadow
  loss and detail recovery after stopping. Also pass std.prism.211 without device loss.
- Related: app.scope.model.035, app.scope.model.049, std.prism.058, std.prism.geometry.007,
  std.prism.shadows.006, std.prism.shadows.020, std.prism.streaming.003, std.prism.209, std.prism.211.

### std.prism.211 — Admit large worlds against host and device memory together

- Tags: #memory #robustness #streaming #gpu #3d #test
- Fixed-camera checkpoint (still open). One repeat recorded 251 texture and 31 mesh
  failures with exactly as many CPU memory limits, no damaged packs and no cache-full event.
  A 4096-square texture was charged 512 MiB plus twice its input before the first mip.
  Full cooks now compete against measured physical and commit headroom. A temporary texture
  tail can stay resident pending a full cook. Recheck visible requests against headroom
  before rereading. In the latest sample 37 texture cooks remained queued and 12 meshes
  failed. Private memory still peaked at 9,977 MiB and available RAM fell to 1,196 MiB.
  Measure time to first mip separately from time to full publication. Bound package reads
  and provide a low-memory geometry path for encoded sources that cannot use the plain
  accessor preview. Count a missing base separately from a visible temporary level.
- Evidence: on the repeat in std.prism.210, sampling the process every 200 ms, private commit
  reached 9,956 MiB at 45.95 s with 4,926 MiB resident. Available system RAM fell to 1,456 MiB.
  At 49.39 s `prism.view.memory` reported 3,837 MiB local usage against a 5,156 MiB budget,
  830 MiB nonlocal, about 38 MiB mesh and 1 MiB image resident, 700 MiB streaming share,
  zero manual overcommit and no warnings. It still reported 314 meshes and 53 images missing.
  `cookStats` reported six mesh failures. Identify each asset and reason before attributing
  them to oversize cooks. These samples neither prove a leak nor show a local heap overrun.
- Evidence: DerelictCorridorMegascans cold in Swag Scope Release, 16 GB of RAM (14 GB visible), RTX 4050, fixed
  camera, one run each. With a finished delivery still counted as a running cook, no mesh cooked for 45 s while
  15 waited, and 6 still waited at 177 s. With the charge of a cook kept whole until it ends, and its delivery no
  longer holding the others, no mesh was missing at 130 s; peak private commit was 7,463 MiB and least free RAM
  2,469 MiB, against 8,121 and 1,570. About 3.4 GB of device memory remained in use. Attribute the rest of the commit next.
- Evidence: same map and machine from a warm cache, Medium, no global illumination, camera `GreenHallway_Shot_01`.
  Near the end of the load the streaming repeated itself, 8,000 to 20,000 cluster pages a second. Pages left a
  chunk that had to go and went back into it, a memory sample up to 100 ms old moved the budget by 100 MB, and a
  312 MB level that only a shadow asks for was cancelled and restarted every 4 to 8 s. With closed chunks, a
  corrected sample and arriving levels held, about 400 pages a second remain: three meshes with levels of 45 to
  49 MB take turns at the edge of the budget, which wants 1,132 MB and has 1,024. Give those a stable order next.
  The render thread also froze for 12 to 47 s in the cache of freed blocks of the allocator, now constant in time.
- Evidence: `assets/cook/memory.swg` bounds the estimated concurrent cook workspace by the free RAM minus a
  reserve. `CookOptions` can set a lower limit; none is set by default. `StreamingBudgets.streamingShare` subtracts fixed local usage and reserves an
  eighth of the local budget. Neither caps total host commit. Process, driver and Vulkan
  counters can overlap. Adding them would double count shared or mapped memory.
- Next:
  1. Sample private commit, working set, available RAM, commit headroom, hard faults and both
     Vulkan heaps on one timeline with std.prism.210. Attribute live, reserved and retiring
     bytes to preview and full worlds, import, caches, cooks, staging, draw and cut tables,
     shadows, acceleration structures, frame slots and driver pools. Reconcile deltas against
     allocation stacks, including the unexplained balance. Expose peaks and denials by owner.
  2. Set independent host and heap limits from startup headroom and live pressure. Reserve
     before allocation including old plus replacement until fence retirement. Reject or
     defer work before crossing either limit. First throttle prefetch and parallel cooks,
     then evict cold detail and shrink optional pools with hysteresis. Keep visible bases,
     split oversized meshes and report a reason when even a base cannot fit.
  3. Reduce the measured dominant allocations in std.prism.208. Test preview cancellation,
     repeated swaps, travel back through streamed cells, idle, close and reopen in the same
     process. Inject low limits to prove admission and recovery without exhausting the host.
- Done when: proposed initial targets for the same route and PC with about 5 GiB RAM available
  at launch are at most 6 GiB peak private commit and at least 1.5 GiB system RAM available.
  Stay within each reported heap budget including replacement peaks. After three open/close
  cycles retain only attributed bounded caches, with no upward drift, unexplained cook failure,
  permanently missing visible base or eviction loop. Meet the latency and quality gates together.
- Related: app.scope.model.035, std.prism.208, std.prism.209, std.prism.210,
  std.prism.streaming.168, std.prism.streaming.178, std.prism.streaming.179.

### std.prism.212 — Release host data that loading and streaming no longer read

- Tags: #optim #memory #3d #streaming
- Progress: frame-only world mirrors in `View` release the producer's node parents, world
  transforms, reachability, visibility and refresh revisions after a full handoff. The producer
  keeps them; placement maps and deformation palettes stay in the mirrors for rays and drawing.
  Public `WorldHandoff.receive` and `receiveFrame` keep their previous full snapshot. The first
  handoff still copies those arrays before releasing them; later relays from the reduced mirror
  do not copy them.
- Evidence: a native Linux synthetic run with 200,000 nodes, one producer, one mirror and two
  frame relays retained 46.8 MB of these arrays before and none in the render-only mirrors.
  Across three alternating process pairs, resident and peak RSS at the final snapshot fell by
  31–44 MiB. The individual node transforms were simple translations. This is not a measurement
  of an imported level, and the first copy's transient peak remains. A single-mirror sample
  returned the arrays to the allocator but did not reduce RSS.
- Evidence: a reading audit of 2026-12-31, not measured. The first upload of a still world now writes its draw
  records in chunks and keeps no mirror; its upload staging, about 280 MB for two million slots, still lives until
  the submission. `RenderWorld` keeps per-slot columns that stay zero in a still world, about 25 bytes a slot, and
  the mirrors of a moving world copy the per-node arrays that only the source reads, about 86 bytes a node. A view
  keeps the pixels of eagerly uploaded images, and the vertex arrays of a large scene loaded from a format without
  deferred geometry.
- Next: measure each block on a two million instance level. Release view data only after listing every later
  reader: emissive map averages, impostor cooks, a second upload after a device change, primitive bounds and the
  public view commands.
- Done when: each block is reduced, or kept with its reader named, without a slower load or frame.
- Related: std.prism.208, std.prism.211.

### std.prism.213 — Pass the Vulkan suite on the Linux software device

- Tags: #bug #3d #test
- Evidence: 2026-12-31, Linux, Release, lavapipe under Xvfb, at 542c351cf7, with
  `python tools/tool.py std test prism -bc release --test-tag integration.renderer.vulkan`. The run stops at the
  first failure, so most of the suite had not run there before. Passing each failure in turn: `clusterdraws.swg`
  `clustershadows.swg` lines 151, 256 and 429 (GPU and
  CPU cuts shadow other pixels), `drawtable.pages.swg:136`, `geometry.admission.swg:387` (an abandoned trim retired
  a visible page), 60 s hangs at `gpustreaming.swg` lines 204 and 289 and on a streamed view settling,
  `meshstreaming.swg` lines 42 and 712, and `asset cooking exceeds the CPU memory budget` at `probeocclusion.swg:880`
  and `profiler.swg:118`, late in one long process. At 7deb81749d `clustershadows.swg` also fails at line 338
  (retained shadows differ) and line 147 replaces line 151. The files after `profiler.swg` have not been run.
- Next: run each failing file alone, and on a hardware device, to separate the software device from defects.
  Run the files after `profiler.swg`.
- Done when: the suite passes on lavapipe, or each test that needs a hardware device says so.
- Regression: `clustershadows.swg` passes its seven cases on lavapipe at `swc-0.1.1202`, with two later causes in its
  first case. Its line 151 (GPU and CPU cuts shadow other pixels) passes at `9c069ea55d` and fails at `9d5b8bf9d1`,
  inside the series of 2026-12-30 that bounds the cluster and seed rooms. Since `aa7c82aa37` the case stops earlier,
  at line 147: a caster takes a classic level only when it is already resident, so the test's ground draws none.
  Both show with `python3 tools/tool.py std test prism -bc release --test-file clustershadows.swg --test-tag
  integration.renderer.vulkan`.
- Outcome: the GPU cut now rounds caster offsets to the same upward steps as the CPU cut. The first
  case checks the actual GPU offsets and again compares the frame exactly; it no longer assumes a
  classic level is resident. A separate seeded-caster case exercises that classic choice. On llvmpipe
  25 with validation, the first case passes and its offset check fails with the previous shader.
  The separate seeded-caster case reached its classic-level assertion but still failed its
  fourth-cascade depth comparison after the offset fix; investigate that difference and the
  remaining cases independently.
- Outcome: the CPU shadow cut also keeps clusters when the classic fallback it would select is
  not resident, as the GPU gate already did. The first case now compares the depths of all four
  cascades exactly, as well as the final frame; it passes on llvmpipe 25 with validation. A hard
  virtual-shadow cut can still select its coarser resident classic level at the normal shadow
  error. The seeded-caster depth discrepancy remains open.
- Outcome: `clusterpages.swg` now waits for the finest drawn representation instead of every
  classic level. Its zero-error paged frame still matches the quantized reference pixel for pixel,
  and the test asserts that pages were drawn. On llvmpipe 25 with validation, all five tagged
  cases pass; the former wait timed out after the shadow cut stopped loading unnecessary levels.
- Outcome: the seeded-caster retirement test compares the coarsest classic geometry on both
  renderers. Only the GPU-cut renderer had prepared an optional, much smaller distant tail, so
  selecting it on one side made the two frames differ despite matching shadow depths. The test
  temporarily excludes those tails for the fallback comparison and restores them before root
  re-admission; its exact image and depth checks pass on llvmpipe 25 with validation.
- Outcome: the retained-shadow test compares a retained frame and atlas with a fresh draw by the
  same renderer, so its residency cannot differ between the two sides. It also checks the retained
  image over 360 frames per error and compares a moved instance with a fresh draw. On llvmpipe 25
  with validation the selected case passes; two independent renderers had different resident levels
  and produced different depths, while forcing a redraw of the retained cut changed none at either error.
  The seven `integration.renderer.vulkan` cases of `clustershadows.swg` pass together, including
  mesh stages and virtual pages; `shadowclassic` and `shadowchunks` pass separately.
- Outcome: an instanced classic shadow bucket now records before the cluster buckets whose draw
  counts the GPU writes. On llvmpipe 25 with validation, the seeded case previously left its fourth
  cascade empty despite an indirect command for 145 casters; after reordering, all four depths match
  the CPU cut exactly. The focused `integration.renderer.vulkan.shadowclassic` case exercises an
  empty cluster bucket followed by classic casters. The existing seeded case's later retirement
  comparison is covered separately above.
- Tradeoff to measure: in the first software Vulkan case this rule changed the CPU shadow list
  from 39 to 67 casters as the fourth cascade kept clusters instead of one classic draw. It
  avoids selecting a nonresident preferred level and matches the GPU cut, but can add CPU draw
  work; compare loaded scenes with many casters before attributing a performance gain to it.

### std.prism.214 — Lower the CPU cost of the cluster draws on Bistro

- Tags: #3d #optimization
- Evidence: 2027-01-02, Windows, Release, RTX 4050 laptop, at `f8e792d602`, with `prismbench` on the Bistro
  exterior, `-load Streamed`, Medium, 1920x1080, default camera. The CPU takes 8 to 11 ms a frame against 6 to
  7.5 ms for the GPU: `submit` 2.2 to 2.4, `draw slots` 1.1 to 2.3, `record` 0.55 to 0.67. The frame holds about
  15000 commands. The G-buffer records 2247 indirect draws and its second phase 1627, of which about 1800 and
  1230 are instanced classic draws. `prepareClusterDraws` adds a bucket for each resident level of each gated
  primitive and mirroring, in both phases. The number of draws that stay empty is not measured.
- Outcome: bounding on the CPU the levels that the GPU can choose does not pay. For 360 gated primitives, 1296
  slots and a still camera, a bound per mesh from its nearest and farthest instance in view kept 250 to 360 of
  658 resident levels, and no instance drew a classic level. Alternated in one process over 480 frames, the
  graph submission took 1.18 ms in both variants, and the bound cost 0.09 ms. It was dropped. The levels of a
  primitive cannot share one indirect draw either: each has its own vertex and index buffers.
- Outcome: `prepareClusterDraws` took 1.03 ms on that frame: preparing the cut buffers 0.27, shadow buckets and
  records 0.21, camera gates 0.15, feedback 0.08, cluster buckets 0.07, classic buckets 0.06, the rest 0.19. The
  relocation of the gate and shadow records read the mapped upload memory back. Without these reads it takes
  24 us instead of 210 to 240, alternated in one process over two runs.
- Correction: the first evidence above was taken while other programs ran on the machine. At `1bbe0a6cfa` with
  none beside it, the same scene takes 3.8 ms of CPU still and 4.1 moving, 0.8 of it for the image readback of
  the bench, against 6.0 ms of GPU: the GPU bounds it. `submit` takes 0.8 ms and `draw slots` 0.6 to 0.7.
- Evidence: the submission, 0.82 ms, is 0.47 for the parallel translation, 0.22 in the native submission and the
  rest in the checks, uploads and states of the four submissions. The longest list, 2850 commands, translates in
  0.24 ms, so splitting lists would not shorten the pass much.
- Evidence: 2027-01-02, RTX 4050 laptop, Release, Medium, 1920x1080, still camera, three alternated runs of each
  variant. Recording one barrier before each indirect step of the GPU pass `cluster cut` instead of three, by letting
  a shader write also reach the indirect arguments, brings nothing: 0.44 ms before and 0.46 after on Sponza, 0.60 and
  0.595 on Bistro. The control pass `bloom` was 5% slower in the Sponza runs of the variant, so the difference there
  is the clock of the GPU. The change was dropped.
- Next: nothing urgent. The pipelines of the camera gates depend on about twenty renderer states, so keeping them
  from one frame to the next risks a stale draw for about 0.1 ms.
- Done when: a scene bounded by the CPU on a quiet machine shows `submit` or `draw slots` among its longest jobs,
  and its cause is removed, or no such scene is found in `filesamples`.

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
| <a name="stdprism085--keep-the-cpu-device-functional-tests-valid-and-cheap-in-safe"></a>`std.prism.085` | [std.prism.validation.005](std.prism.validation.md#stdprismvalidation005--keep-the-cpu-device-functional-tests-valid-and-cheap-in-safe) Keep the CPU-device functional tests valid and cheap in Safe |
| <a name="stdprism086--take-the-cpu-versus-vulkan-oracle-out-of-the-default-passes"></a>`std.prism.086` | [std.prism.validation.006](std.prism.validation.md#stdprismvalidation006--take-the-cpu-versus-vulkan-oracle-out-of-the-default-passes) Take the CPU-versus-Vulkan oracle out of the default passes |
| <a name="stdprism087--add-the-prism-goldens-the-first-set-does-not-cover"></a>`std.prism.087` | [std.prism.validation.007](std.prism.validation.md#stdprismvalidation007--add-the-prism-goldens-the-first-set-does-not-cover) Add the Prism goldens the first set does not cover |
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
