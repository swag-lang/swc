# Vulkan backend of Gpu

`Gpu.VulkanDevice` implements `Gpu.IDevice` on top of Vulkan 1.3. The native bindings are under
`api/`, alongside the loader, instance and device tables, reflection and pipeline layout.
The portable contract is described in `../../help/01-device-contract.md`.

## Files

- `device.swg`: options, counters, instance, physical device choice, logical device, queues,
  caches and `features()`.
- `memory.swg`: the sub-allocator of device memory.
- `resources.swg`: resource records, retirement, garbage, transient memory and upload commands.
- `shaderreload.swg`: the reload of the shader files of a developer.
- `pipelines.swg`: shader stage resolution, binding checks, pipeline variants and the
  bindless tables.
- `commands.swg`: state tracking, barriers and the translation of a `CommandList`.
- `listruns.swg`, `encodeahead.swg`: the lists that share a command buffer, and the parallel
  translation of one or several submissions.
- `idevice.swg`: `impl IDevice for VulkanDevice`.
- `framenotifier.swg`: the thread that wakes the owner of a device when its frames complete.

## Instance and device

- Every device resolves its tables through the one loader of the process, `Vulkan.Loader.process`.
- On Linux, a device using Lavapipe keeps `libm` in the process symbol table until teardown.
  The driver's LLVM JIT uses that table to resolve math functions emitted by shaders.
- Vulkan 1.3 with dynamic rendering, synchronization2, timeline semaphores, descriptor indexing
  (runtime arrays, partially bound, update after bind, update unused while pending, variable
  count, non-uniform indexing), `VK_EXT_depth_clip_control` and host query reset. Buffer device
  addresses are used when the device has them. `open` fails, with the missing feature named, when
  no device qualifies.
- Queues: the graphics family, plus a compute-only family (`asyncCompute`) and a transfer-only
  family (`transferQueue`) when they exist. A kind without its own queue maps to the graphics
  queue. Each queue has one timeline semaphore; a ticket is a timeline value.
- Optional features, enabled when present and reported by `features()`:
  - `storageTextures`: `shaderStorageImageExtendedFormats`, storage image update after bind and
    non-uniform indexing;
  - `rayQuery`: `VK_KHR_acceleration_structure`, `VK_KHR_ray_query` and
    `VK_KHR_deferred_host_operations`, with the acceleration structure update after bind feature
    and buffer device addresses.
  - `meshShaders`: `VK_EXT_mesh_shader` with its `taskShader` and `meshShader` features; the
    limits of `VkPhysicalDeviceMeshShaderPropertiesEXT` fill the `maxMesh*` and `maxTask*`
    fields. Mesa 25.2 lavapipe reports it.
  - `volumeTextures`, `arrayTextures` and `sampledDepth` are core, and `maxColorImages` is
    `min(4, maxColorAttachments)`. Mesa 25.2 lavapipe reports all of them.
- `VulkanDeviceOptions.validation` runs under the Khronos validation layer. `validationReport()`
  copies the layer version, total and waived counts, and the 64 most recent warnings and errors
  from the messenger, including IDs, severity, type, text and associated objects. Text and object
  data have size limits and a truncation flag. Unexpected diagnostics are printed and counted in
  `stats().validationMessages`, which the integration tests check. Diagnostics of the Vulkan loader,
  such as a layer manifest that cannot be opened, describe the installation: they are printed and
  reported as waived, and not counted.

### Adapter features

`VulkanDevice.adapters()` reports device extensions and the physical feature bits for depth
clip control, mesh and task shaders, acceleration structures, ray queries and swapchain
maintenance. Compare those bits with `VulkanDevice.enabledExtensionFeatures()` for the
opened device. For example, an adapter can advertise ray queries while a device opened with
`rayQueries: false` leaves the feature disabled. The enabled extension names are available
through `VulkanDevice.enabledDeviceExtensions()`.

## Shaders

- Prism shaders are written in Swag. The text of a stage names its function and the bits of its generic
  arguments, then has its files (`device/swagshader.swg`). The renderer passes the device an
  implementation of `IStageCompiler` that compiles those texts with `swc`. Canvas supplies
  precompiled stages directly. [The design](../../../../../docs/design/shaders/README.md)
  describes the shader functions of the language.
- The tables are reached with the functions of `Swag.Shader`, through `textureAt`, `samplerAt`, `bufferAt!{T}`,
  `writableAt!{T}` and `imageAt!{format}` of `device/shaders/common.swg`. A ray query takes the address of
  its top level. A stage that declares a resource other than the tables fails pipeline creation: shaders
  read push constants and the tables only.
- A pipeline whose `ShaderSources.mesh` is set has an optional task stage, a mesh stage and the
  fragment stage, and no vertex input or input assembly state. It has no fallback and is never
  deferred, and creating one fails without `meshShaders` or with vertex attributes.
- The outputs of a vertex or mesh stage and the inputs of a fragment stage are the fields of a structure,
  whose order gives the locations.
- SPIR-V is cooked by `Prism.ShaderCache` on `Prism.Cook`: a stage is an asset keyed by its text, its
  kind and the number of the compiler, which changes with the code that it generates. The tiers are the local one, `<cacheDirectory>/shaders`; the baked set,
  read-only, `VulkanDeviceOptions.bakedShaders`, else the `SWAG_PRISM_SHADERS` variable, else
  `prism-shaders` beside the executable; and an optional shared one,
  `VulkanDeviceOptions.sharedShaders`. The embedded `swc` looks up and cooks its own compiler's
  stages. Set `VulkanDeviceOptions.compatibleShaderToolchains` to allow reuse under other compiler
  identities. With `VulkanDeviceOptions.compileShaders` off, that list selects the accepted
  identities. An empty list uses `shader-toolchains.txt` from the baked tier, falling back to the
  local tier's list when the baked tier has none.
- A pipeline whose stages no tier holds and whose `PipelineDesc.fallback` stages a tier holds is
  created from the fallback at once. Its own stages cook on a pipeline lane of the device, which
  also builds the pipeline from them, with the format variants drawn meanwhile; the next
  `submit` swaps it in under the same handle, so no frame waits for a compile. With
  `compileShaders` off the fallback stays. `VulkanDeviceOptions.shaderFallbacks` off compiles at once instead, for
  frames that are read back and must be exact: the test devices and views turn it off. The renderer gives each material permutation the neutral permutation of
  its pass as fallback (`ShaderKey.fallback`). It samples base colors and alpha coverage from the
  same material and vertex data as the specialized pipeline.
- `VulkanDevice.watchShaders` makes a device follow the shader files of a folder, at any time, until
  `unwatchShaders`. A device that has the compiler remembers which files each live pipeline is made of, each
  file once. A thread reads the folder after a change, `submit` gives the pipelines that hold a changed file to
  the lanes, and the result takes the place of the former pipeline as a cooked one does. What is compiled this
  way is published to no tier.
- `VulkanDevice.preparePipeline` and `prepareComputePipeline` build a pipeline on a pipeline lane
  ahead of its creation: its stages are found or compiled (compilations on different
  threads run in parallel), then the driver builds it.
  `createPipeline` or `createComputePipeline` of the same stages and state takes it built, or
  waits for its job when it still runs; `stats()` counts the prepared, adopted and awaited
  pipelines. The jobs start in the order the pipelines were prepared. A creation that comes
  before its job started builds the pipeline itself. `Renderer.create` prepares every fixed pass
  the device runs (`RendererOptions.preparePipelines`), so the first frame of a scene compiles
  none of them once the preparation finished.
  After shader packs arrive in a tier, `retryFailed: true` explicitly prepares a failed request
  again on a lane. A pending or ready preparation is reused.
- The pipeline lanes (`pipelinelanes.swg`) are background threads of the device, a third of the
  processors and at most eight. The shared pool admits one background job at a time when memory runs
  short, and decodes share it: pipelines on that pool ended up compiling one after the other. A lane
  takes the neutral materials of a scene first. Prepared passes and exact materials follow in
  enqueue order.
- The compiler does not inline the functions of a device shader: the driver does. Inlining every call
  before it makes the traced shaders take tens of seconds more in the driver. For the same reason a traced
  shader calls each function that traces rays from as few places as it can, through a loop when needed,
  and holds one traversal (`RayScene.traversalDefine`).
- The baked set is made by `tools/std/prism/shaders/bake-shaders.swgs`, which opens a device on an empty local
  tier, creates the renderer, its neutral permutations (`Renderer.bakeFallbacks`) and an empty
  frame at one and four samples, then draws every glTF scene of an optional directory at both
  sample counts. Its output is that local tier.

## Resources

- Memory: 64 MiB blocks per memory type, buffers and images in separate blocks, coalesced free
  ranges taken from the fullest block with room so that the others can drain and be released,
  dedicated allocations from 16 MiB. Host-visible blocks stay mapped.
  `Device` prefers `DEVICE_LOCAL`, `Upload` requires `HOST_VISIBLE`, and `Readback` prefers
  `HOST_CACHED`. A driver device-memory refusal of a pool block permits a dedicated commitment
  of the resource's aligned size. If that still cannot fit, the allocator checks other heaps
  whose memory types match the resource and the chosen memory flags. The configured byte limit
  applies to every attempt. `allocationStats()` reads committed, assigned, free and retiring
  bytes per physical heap on the device owner without querying the driver.
- Heaps: `createHeap` makes one dedicated `DEVICE_LOCAL` allocation for buffers or images.
  `bufferMemory`, `textureMemory` and `targetMemory` read requirements without creating anything
  (`vkGetDevice*MemoryRequirements`); `placeBuffer`, `placeTexture` and `placeTarget` bind at an
  offset and own no memory. An aliased barrier never skips and adds `ALL_COMMANDS` and
  `MEMORY_WRITE` to its source scope.
- Initial data, `writeTexture` and `writeBuffer` go through transient staging memory into an
  upload command buffer, flushed before the next submission or read, with the barriers that order
  it after earlier work and before later work. It goes to the graphics queue: a submission to
  another queue waits for it on the timeline.
- Targets: a color image, a multisampled color image when `samples > 1` (kept in
  `COLOR_ATTACHMENT_OPTIMAL`, resolved with the resolve attachment of `vkCmdBeginRendering`), and a
  `D32_SFLOAT` depth image. Sample counts need not be contiguous (lavapipe offers 1 and 4). A
  target with a custom resolve owns a texture table entry of its multisampled color image zero,
  written in `SHADER_READ_ONLY_OPTIMAL`; after the pass, the image moves to that layout, the
  resolve pipeline draws a full-screen triangle with the entry's index pushed as
  `ResolveConstants`, and the image returns to `COLOR_ATTACHMENT_OPTIMAL`.
- `Depth32Float` textures are `D32_SFLOAT` images of the depth aspect, depth attachments when
  renderable, with no generated mip levels. `readTexture` returns their depth in red. A sampler
  with `compare` sets `compareEnable` with `VK_COMPARE_OP_LESS_OR_EQUAL`, for `sampler2DShadow`.
  Sampled depth textures rest in `SHADER_READ_ONLY_OPTIMAL`, like color textures.
- Texture formats of the lighting: `R8` `R8_UNORM`, `R16Float` `R16_SFLOAT`, `R32Float`
  `R32_SFLOAT`, `Rg32Float` `R32G32_SFLOAT`, `R32Uint` `R32_UINT` (read back as its value),
  `Rg11B10Float` `B10G11R11_UFLOAT_PACK32`, `Rgb10A2` `A2B10G10R10_UNORM_PACK32`. Creation checks
  the format features the description needs: storage, color or depth attachment.
- `Texture3D` is a 3D image with a `3D` view, `Array2D` a 2D image of `layers` layers with a
  `2D_ARRAY` view. `TextureView.layer` selects the array layer, or the slice of a 3D copy, upload
  and readback. A texture pass draws into one layer of an array, never into a 3D texture.
- `storage` adds `STORAGE` usage. A storage image rests in `GENERAL` for both `ShaderRead` and
  `ShaderWrite`, so loads, stores and samples need no layout change; its sampled descriptor says
  `GENERAL`. Each storage descriptor is a view of one level: `2D`, `2D_ARRAY` for a cube or an
  array, `3D`.
- Targets hold `colorCount` color images (and as many multisampled ones), each resolved by its own
  attachment; a `Color` barrier moves them all. `createTargetColorDescriptor` names one of them.
  The depth image is always sampled-capable; `createTargetDepthDescriptor` writes its view in
  `DEPTH_READ_ONLY_OPTIMAL`, the layout of `DepthRead`, for a target created with `sampledDepth`.
  `sampledDepthSamples` is the intersection of the framebuffer color and depth sample counts with
  `sampledImageDepthSampleCounts`; shaders read a multisampled depth through `prismTexture2DMS`.
- Acceleration structures (`structures.swg`): one buffer of `ACCELERATION_STRUCTURE_STORAGE` usage
  sized by `vkGetAccelerationStructureBuildSizesKHR`, and a scratch buffer of the larger of the
  build and update scratch sizes, aligned to `minAccelerationStructureScratchOffsetAlignment`.
  Geometries are triangles, `OPAQUE` when `opaque`; build flags `PREFER_FAST_TRACE` or
  `PREFER_FAST_BUILD`, plus `ALLOW_UPDATE`. Input buffers carry
  `ACCELERATION_STRUCTURE_BUILD_INPUT_READ_ONLY` and `SHADER_DEVICE_ADDRESS`; builds read them by
  address at record time. `AccelerationInstance` is `VkAccelerationStructureInstanceKHR` byte for
  byte.
- Destruction is deferred until every queue has completed the work submitted before it
  (retirement); a destroyed descriptor index is reused after that.

## Bindless tables and pipeline layout

- Set 0, bound once per command buffer, from `PipelineLayout.create` over
  `Vulkan.Shader.Layout.ofTables`:
  - binding 0: `texture2D[]`, `textureCube[]`, `texture3D[]`, `texture2DArray[]`,
    `utexture2D[]` and `texture2DMS[]` aliased, so one index names a texture of any shape;
  - binding 1: `sampler[]`;
  - binding 2: storage buffers;
  - binding 3: `STORAGE_IMAGE[]`, with storage textures;
  - binding 4: `ACCELERATION_STRUCTURE_KHR[]`, with ray queries, written through
    `VkWriteDescriptorSetAccelerationStructureKHR`.
- The pool shares the smaller of the aggregate pool and per-stage resource limits across the
  enabled tables. Each table is capped by its own per-set and per-stage limits and by 16,384
  entries. A table with a tighter limit gives its unused share to the other tables.
  `descriptorStats()` reports the limits, reserved index zero, live, retiring and free entries,
  and peak occupancy from the device owner's thread, without polling the GPU.
  `Gpu.requireFreeDescriptors` checks a batch on that thread before allocation. It polls only
  when completed retirements could make the entire batch fit and reports descriptor pressure
  with requested, available and retiring counts.
- One push constant range of 128 bytes for every stage. With `meshShaders` the bindings and the
  range also name the task and mesh stages.
- Index 0 of each table holds a null entry: an opaque black 2D texture, a repeat sampler and a
  zeroed 64 KiB buffer. Index 0 of the storage image and acceleration structure tables stays
  unwritten.
- Every pipeline has this one layout: set 0 and the push constant range. No descriptor set is
  written or bound per draw.

## Commands and synchronization

- A host and Prism can use one device executor for submission and presentation while workers
  record lists. The Vulkan device orders native queue calls from the owner, the transfer and
  acceleration workers, and Linux presentation through `submitLock`. Transfer and compute
  roles can share the graphics timeline. A host task dependency orders submission on the
  device thread. Pass issued tickets in `SubmitDesc.waits` for dependencies across physical
  queues.
- `submit`: consecutive lists of one submission are translated into one primary command buffer, a
  run; the runs are submitted together with `vkQueueSubmit2`, timeline waits for `desc.waits` and a signal of the
  next value. The record of states first follows the barriers of the lists in list order
  (`recordList`), which also checks and marks the acceleration structures they build; translating a
  list then reads and writes no record. When the lists hold at least `ParallelEncodeCommands`
  commands, each run is translated by a job of the device task graph into a command buffer of its
  own lane: one command pool per job of a queue, the job resetting, beginning and ending its
  buffer. Jobs start with the run of the most commands, so the runners that take the last, short
  runs finish close together. When `desc.timings` is given, both paths write the start and end of the
  translation of each list there, which the render graph uses to balance its parts. Each
  pipeline's prebuilt attachment variant is published before translation and can be bound
  without a lock. Other variants, transient chunks and pass views share `encodeLock`. Only the
  last command buffer of a submission ends with the barrier that makes its writes visible to the host.
- `encodeAhead`: the lists of several submissions are translated together by such jobs before the
  first of them, so that short submissions share one parallel pass. Each `submit` then takes its
  command buffers, and follows the barriers of its lists in the record of states as usual.
  Pipelines whose shaders cooked are published before the translation, then not until the last of
  these submissions, since publishing retires the fallback a command buffer may name. Lists that
  build acceleration structures wait for their submission, which reserves the scratch memory.
  Any other submission, or a failure, drops what was translated, and `submit` translates again.
- Split passes: the begin command of the first pass of a resumed list gets
  `VK_RENDERING_RESUMING_BIT`, and that of the last pass of a suspended list
  `VK_RENDERING_SUSPENDING_BIT`; a resumed part of a multisampled pass skips the barrier that
  orders the writes of the multisampled images. `submit` checks that a suspended list is followed
  by a resumed one, and the encoder fails a barrier, dispatch, copy, timestamp or other pass
  between two parts. Khronos layers 1.3.275 through 1.4.328 can report the final part after a
  middle part as resuming nothing (`VUID-VkSubmitInfo2-commandBuffer-06192`). The waiver requires
  a matching queue, submission thread and command buffer index in an already checked split pass.
  The diagnostic stays in the report. The waiver expires at 1.4.329, where the layer correctly
  updates its suspension state.
- The encoder records a command only for a state that changes: the pipeline variant, each vertex
  buffer binding, the index buffer and the push constants are compared with what the command
  buffer has. `stats()` counts draws, binds and push constant writes, so tests check the number
  of Vulkan calls per draw.
- Barriers: each `Barrier` becomes a synchronization2 barrier; the old layout comes from
  `before`, and a mismatch with the device's record counts in `stats().stateMismatches`. The
  device inserts no barrier of its own for a list, except on the multisampled images of a target,
  which barriers do not name: one orders their writes from pass to pass, in a layout they keep,
  and a custom resolve moves image zero to be sampled and back. Apart from them, only the host
  barrier at the end of a submission is the device's.
- Pipelines: variants keyed by color format, samples and depth, created eagerly when
  `AttachmentLayout.samples` is set and otherwise at the first draw (`stats().variantMisses`).
  Viewport, scissor and vertex strides are dynamic. Each variant is built through a
  `VkPipelineCache` of its own, read from and saved to
  `<cache>/shaders/vulkan-<vendor>-<device>-<driver>-<pipeline>.cache` and destroyed at once: a shared one
  would keep the code of every pipeline in memory a second time.
- `beginDepthPass` begins rendering with only a depth attachment, a view of one level and face.
  The render area is the region, so the clear covers only it; the viewport and scissor are the
  region too, which a shadow atlas tile needs. Its pipelines are the variants of format
  `VK_FORMAT_UNDEFINED`, without a color attachment; `AttachmentLayout.noColor` compiles that
  variant eagerly. `depthBias` and `slopeBias` set the rasterizer's depth bias.
- Clip depth runs from -1 to 1 (depth clip control) and the viewport is not flipped, so a
  counter-clockwise front face is `VK_FRONT_FACE_CLOCKWISE`. Row zero of `readTarget` is clip y -1.
- Several color images: one rendering attachment per image or per view of a texture pass; the
  pipeline variant is keyed by the formats of every color image.
- `BuildAccelerationStructure` is `vkCmdBuildAccelerationStructuresKHR`, mode `UPDATE` with the
  structure as its own source for `updateAccelerationStructure`. The states map to
  `ACCELERATION_STRUCTURE_BUILD` with `SHADER_READ` (`AccelerationInput`),
  `ACCELERATION_STRUCTURE_WRITE` (`AccelerationWrite`), and `ACCELERATION_STRUCTURE_READ` at the
  build stage and the shader stages (`AccelerationRead`), as barriers on the structure's buffer.
- `DrawMeshTasks`, `DrawMeshTasksIndirect` and `DrawMeshTasksIndirectCount` are
  `vkCmdDrawMeshTasksEXT`, `vkCmdDrawMeshTasksIndirectEXT` and
  `vkCmdDrawMeshTasksIndirectCountEXT`, and need a mesh pipeline. With `meshShaders` the shader
  states of a barrier on the graphics queue include the task and mesh stages.
- Mipmaps are built with blits. Timestamps use `vkCmdWriteTimestamp2`, masked to the
  `timestampValidBits` of the graphics queue and scaled by `timestampPeriod`. A queue without
  valid bits fails the submission that writes one; a copy-only queue cannot reset queries.

## Not done yet

- Reversed depth.

## Device loss

The first observed loss of a device during submission, timeline polling, waits or shutdown
saves `vulkan-device-lost-<pid>-<issuer>-<tick>.txt` under the device cache directory.
`VulkanDevice.deviceLossReportPath()` returns an owned path to the device's archive after it
has been saved. `vulkan-device-lost.txt` holds the most recently saved report for existing
tools. Each report includes the reporting call, device and driver identity, the submitted and last
confirmed timeline values for each queue and the streaming timeline, and up to 128 recent timeline
submissions with graph pass names. A failed submit records its proposed signal value and the
Vulkan result on a `failed attempt` line. The queue summary shows the last accepted signal.
The report also includes the validation layer version, message and waiver counts, and the recent
diagnostics retained by the messenger. Each diagnostic keeps its identifier, text, objects and
labels, along with its waiver and truncation markers. A diagnostic's host tick and callback
thread identify when and where it entered the validation log. The host clock matches the
loss observation clock given at the top of the report.
The log orders host submissions. A pass above the last confirmed value may have completed
since the last poll, and multiple queues can overlap. Use the outstanding passes to narrow
a capture with validation enabled. They do not identify a faulting instruction.
