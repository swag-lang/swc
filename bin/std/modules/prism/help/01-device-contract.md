# The device contract

Prism talks to the GPU through one contract, [[Prism.IDevice]], shaped after Vulkan and
Direct3D 12. Vulkan is the reference backend. OpenGL implements the contract as a fallback until
Vulkan reaches parity, then freezes. Direct3D 12 follows. Nothing above `src/device/` names a
graphics API: a feature that works on one backend works on every backend that reports it in
[[Prism.DeviceFeatures]].

## Recording and submission

[[Prism.CommandList]] stays the portable recorder. A list is plain data that names resources by
handle and never calls the device, so any job of the frame's task graph records one. The device
thread submits lists in order to a queue with [[Prism.IDevice.submit]] and a
[[Prism.SubmitDesc]]. A backend translates each list when it is submitted:

- OpenGL replays it command by command on the context thread.
- Vulkan encodes each list of a submission into its own primary command buffer, from command pools
  owned per worker, as parallel jobs, then submits them with one `vkQueueSubmit2`.
- Direct3D 12 does the same with one command list and allocator per list and frame.

Keeping the recorder portable costs one linear translation per list. It buys recording without
the device, the same recorder for a single-threaded OpenGL context, and tests that read the
recorded commands. If the translation ever shows in a profile, a backend can encode while the
list records, behind the same recording methods.

Each submission returns a [[Prism.SubmitTicket]], a point on the queue's timeline. The CPU polls
it with [[Prism.IDevice.isComplete]] or blocks on it with [[Prism.IDevice.wait]], and later
submissions on other queues name it in their waits. [[Prism.FrameRing]] keeps a bounded number
of frames in flight with these tickets.

## Queues

[[Prism.QueueKind]] has three kinds: graphics, compute and transfer. Every device accepts all
three. A device without a separate compute or copy queue runs their work on its graphics queue in
submission order, so a frame written for three queues runs on one.

## Resource states and barriers

Every resource is in one [[Prism.ResourceState]] at a time. Textures rest in `ShaderRead`, the
images of a target in `ColorTarget` and `DepthWrite`, buffers in `AnyRead`, and readback buffers
in `CopyDest`.

A list declared explicit with [[Prism.CommandList.declareExplicit]] moves its resources with
[[Prism.CommandList.barrier]], and the device inserts nothing. Any other list is tracked: the
device moves its resources from its own record of their states. Tracked lists are the adapter
that keeps existing code running. The render graph records only explicit lists.

The render graph computes the barriers. Each pass declares its usage of each resource. The graph
derives the state the pass needs and emits a [[Prism.Barrier]] when:

- the state changes;
- the state writes, which orders a write after the earlier accesses;
- new shader stages read the content;
- the resource moves to another queue.

A queue transfer is recorded twice: the release after the last pass of the old queue, and the
acquisition before the next pass. The second submission also waits for the first. Imported
resources leave the frame in the state they entered it in. Pooled targets keep their state from
frame to frame, and their first barrier of a frame discards their content.

## Binding model

Shaders reach resources through five bindless tables ([[Prism.DescriptorKind]]): sampled
textures, samplers, storage buffers, storage textures and acceleration structures. They index the tables with the [[Prism.Descriptor.index]] values that their push
constants carry ([[Prism.CommandList.setPushConstants]], at most 128 bytes). Push constant blocks
hold only 32-bit scalars, `vec4` and `mat4`, which std140 and std430 lay out the same way. Index
zero of each table is a null entry.

OpenGL emulates the tables. They live on the CPU, and a pipeline declares a
[[Prism.DescriptorSlot]] for each index it reads from its push constants. Before each draw or
dispatch, the device reads those indices and binds the indexed entries:

- texture slots to units 16 and above, with the sampler whose index the slot names;
- buffer slots to storage bindings 0 and above.

The push constants are the uniform block `PrismPushConstants` at binding 30. An index that a
shader reads from memory instead of from the push constants cannot be emulated. The visibility
buffer and GPU-driven rendering therefore need a native backend.

## Buffers and uploads

[[Prism.BufferDesc]] combines usages (vertex, index, uniform, storage, indirect, copy) with a
[[Prism.MemoryKind]]:

- Device memory, filled by copies or by shaders.
- Upload memory, written by the CPU through [[Prism.IDevice.mapBuffer]] and
  [[Prism.IDevice.flushBuffer]].
- Readback memory, read by the CPU after [[Prism.IDevice.invalidateBuffer]].

[[Prism.UploadRing]] stages data in one upload region per frame slot. Copies on the transfer
queue move the data into buffers ([[Prism.CommandList.copyBuffer]]) and texture levels
([[Prism.CommandList.copyBufferToTexture]]). This is the path for streaming mips and mesh levels.

## Pipelines and shaders

Graphics and compute pipelines are immutable objects. Explicit backends compile the formats of
the images a graphics pipeline draws into, from [[Prism.AttachmentLayout]]. Vulkan and Direct3D 12
take SPIR-V and its reflection. OpenGL takes GLSL source: version 3.30 for graphics stages and
4.30 for compute.

OpenGL does not take SPIRV-Cross output, for three reasons. OpenGL 3.3 cannot read SPIR-V.
SPIRV-Cross is a C++ dependency that the Swag toolchain does not need anywhere else. The fallback
freezes once Vulkan reaches parity, so cross-compilation tooling built for it would be spent on a
backend that is going away. Each shader is written once in GLSL against a Prism prelude. The
prelude maps push constants, table accesses and slots to Vulkan GLSL, which compiles to SPIR-V,
or to the OpenGL form. Tests compile every shader both ways.

## Resources of the lighting

The lighting of the explicit backends (screen-space and probe global illumination, reflections,
ray-traced shadows, temporal denoisers) needs more than the forward renderer. The contract states
it once, and [[Prism.DeviceFeatures]] says what a device has; OpenGL has none of it.

- Formats for lighting data ([[Prism.TextureFormat]]): `R8`, `R16Float`, `R32Float`, `Rg32Float`,
  `R32Uint`, the packed HDR `Rg11B10Float` and the packed `Rgb10A2`, beside the 8-bit, 16-bit and
  32-bit color formats. [[Prism.TextureFormat.supportsStorage]] says which shaders can store.
- 3D textures and 2D arrays ([[Prism.TextureDimension]]), with `depth` and `layers` in
  [[Prism.TextureDesc]] and a `layer` in [[Prism.TextureView]]: probe volumes, irradiance atlases,
  lookup tables. Feature flags `volumeTextures` and `arrayTextures`.
- Storage textures: a texture created with `storage` is written by compute and fragment shaders
  through one storage descriptor per level, [[Prism.IDevice.createStorageTextureDescriptor]].
  It is in `ShaderWrite` while shaders store into it and in `ShaderRead` while they only load or
  sample it; two dispatches that write it one after the other are ordered by a barrier from
  `ShaderWrite` to `ShaderWrite`. Feature flag `storageTextures`.
- Several color images: a target of `colorCount` images ([[Prism.TargetDesc]]), drawn by one
  pass, as a depth prepass that stores normals, roughness and motion next to the scene color; a
  texture pass into several textures ([[Prism.CommandList.beginTexturePass]]); the pipeline states
  them in [[Prism.AttachmentLayout]]. The color images of a target change state together.
  [[Prism.IDevice.createTargetColorDescriptor]] gives each one a descriptor. Limit
  `maxColorImages`, at most [[Prism.MaxColorImages]].
- Sampled depth: a target created with `sampledDepth` gives its depth image a descriptor,
  [[Prism.IDevice.createTargetDepthDescriptor]], read in the `DepthRead` state. Feature flag
  `sampledDepth`.

## Ray queries

A device with `rayQuery` builds acceleration structures and lets shaders trace rays against them
with ray queries, from any stage, without ray tracing pipelines.

- [[Prism.IDevice.createAccelerationStructure]] creates a bottom level from the triangles of
  vertex and index buffers ([[Prism.AccelerationGeometry]]: format, stride, opaque flag), or a top
  level from a buffer of [[Prism.AccelerationInstance]] records, the 64-byte layout Vulkan and
  Direct3D 12 share. An instance names its bottom level by
  [[Prism.IDevice.accelerationStructureAddress]].
- [[Prism.CommandList.buildAccelerationStructure]] builds a structure;
  [[Prism.CommandList.updateAccelerationStructure]] refits one created with `allowUpdate`, the path
  of skinned meshes and moving instances.
- States: the buffers a build reads are in `AccelerationInput`, the structure it writes in
  `AccelerationWrite`, and a structure that rays trace, or that the build of a top level reads, in
  `AccelerationRead`, its resting state. [[Prism.Barrier.ofAccelerationStructure]] moves it.
- [[Prism.IDevice.createAccelerationStructureDescriptor]] writes a top level into the acceleration
  structure table that shaders index.

## Resources of the render graph

The render graph owns more than targets. A frame declares:

- transient textures and buffers (`createTexture`, `createBuffer`), pooled between frames like
  transient targets, with the bindless descriptors the graph writes for them once per pooled
  resource: a pass reads them while it records (`textureDescriptor`, `storageDescriptor`,
  `bufferDescriptor`, and for a transient target declared with descriptors `colorDescriptor` and
  `depthDescriptor`);
- persistent textures and acceleration structures of the caller (`importTexture` with a state,
  `importAccelerationStructure`), which enter and leave the frame in that state and whose writers
  always run;
- histories (`createHistory`): two textures kept between frames and swapped after each frame,
  whose current image a pass writes while it reads the previous image the last frame wrote.
  `isHistoryValid` says whether that previous image holds content, which it does not on the first
  frame, after a resize, or after `resetHistories`; the first barrier of an invalid previous image,
  and of every current image, discards its content.

A compute pass that writes a texture writes it as storage. The usages `StorageRead` and
`StorageWrite` apply to textures as to buffers, and `AccelerationInput`, `AccelerationBuild` and
`AccelerationRead` order the builds of acceleration structures and the rays that read them.

## Shaders for Vulkan

Techniques that only the explicit backends run are written once, in GLSL 4.60 (4.50 without ray
queries) for Vulkan 1.3, and given to a pipeline as [[Prism.ShaderSources.glslVulkanCompute]] and
its siblings; a SPIR-V device compiles them through `std/shader`. Each source includes
`bindless.glsl` (`src/renderer/shaders/`), which declares the five tables in set 3:

| Binding | Table | GLSL arrays |
|---|---|---|
| 0 | sampled textures | `prismTextures2D`, `prismTexturesCube`, `prismTextures3D`, `prismTextures2DArray`, `prismUTextures2D` |
| 1 | samplers | `prismSamplers`, `prismShadowSamplers` |
| 2 | storage buffers | blocks declared with `PRISM_BUFFER_TABLE`; `prismWords`, `prismTexels` |
| 3 | storage textures | `prismImages2D<Format>`, `prismImages2DArray<Format>`, `prismImages3D<Format>` |
| 4 | acceleration structures | `prismAccelerationStructures`, with `PRISM_RAY_QUERY` |

Push constants are declared with `PRISM_PUSH_CONSTANTS`. Helpers sample each kind of texture by
descriptor index (`prismSampleLod`, `prismSampleCube`, `prismSample3D`, `prismSampleArray`,
`prismSampleShadow`, `prismFetch`, `prismFetchUint`) and trace rays (`prismTraceAny`,
`prismTraceClosest`). A source names its headers with `#include`; the renderer expands them before
handing the text to the device. `tools/prism-shaders.py` compiles every such source of the module,
and each variant its `// variant:` lines name, to SPIR-V with `glslangValidator` and `spirv-val`:

```
python3 tools/prism-shaders.py
python3 tools/prism-shaders.py path/to/gtao.comp --define TAPS=8
```

## Mapping

| Prism | Vulkan 1.3 | Direct3D 12 | OpenGL fallback |
|---|---|---|---|
| `QueueKind` | graphics, async compute and transfer queue families | direct, compute and copy queues | one context; every kind runs in order |
| `CommandList` | one primary `VkCommandBuffer` per list, encoded in parallel | one command list per list | replayed on the context thread |
| `submit`, `SubmitTicket` | `vkQueueSubmit2`, timeline semaphore per queue | `ExecuteCommandLists`, `Signal`/`Wait` on a fence per queue | fence sync object per submission |
| `FrameRing` | waits on timeline values | waits on fence values | `glClientWaitSync` |
| `ResourceState` | image layout, access and stage masks (synchronization2) | enhanced barrier layout, access and sync | implicit |
| `Barrier` | `vkCmdPipelineBarrier2` | `Barrier` groups | `glMemoryBarrier` after storage writes, otherwise nothing |
| queue transfer | queue family release and acquire | fence wait only | nothing |
| `discardContent` | old layout `UNDEFINED` | layout `UNDEFINED` | nothing |
| bindless tables | one descriptor set of partially bound, update-after-bind arrays | shader-visible resource and sampler heaps | CPU tables bound per draw through slots |
| push constants | `vkCmdPushConstants`, 128 bytes | root constants | uniform block at binding 30 |
| `MemoryKind` | device-local, host-visible write-combined, host-cached | default, upload, readback heaps | buffer plus CPU copy; flush uploads the range |
| `bufferAddress` | `vkGetBufferDeviceAddress` | `GetGPUVirtualAddress` | none |
| pipelines | `VkPipeline` with dynamic rendering, `VkPipelineCache` | pipeline state object, one root signature | program object |
| `dispatch`, `dispatchIndirect` | `vkCmdDispatch`, `vkCmdDispatchIndirect` | `Dispatch`, `ExecuteIndirect` | `glDispatchCompute*`, OpenGL 4.3 |
| `drawIndirect`, `drawIndexedIndirect` | `vkCmdDraw*Indirect` | `ExecuteIndirect` | `glMultiDraw*Indirect`, OpenGL 4.3 |
| timestamps | timestamp query pool, `timestampPeriod` | timestamp query heap, queue frequency | `glQueryCounter` |
| uploads | staging buffer, `vkCmdCopyBufferToImage` | upload heap, `CopyTextureRegion` | pixel unpack buffer, `glTexSubImage2D` |
| shaders | SPIR-V | DXIL from SPIR-V | GLSL |
| storage textures | storage image arrays, `GENERAL` layout | UAV descriptors | none |
| several color images | color attachments of dynamic rendering | render target views | none |
| 3D textures, 2D arrays | `VK_IMAGE_TYPE_3D`, array layers | 3D and array resources | none |
| acceleration structures | `VK_KHR_acceleration_structure` | raytracing acceleration structures | none |
| ray queries | `VK_KHR_ray_query` | inline ray tracing, DXR 1.1 | none |

## What OpenGL cannot do

With OpenGL 3.3 only, the fallback has no compute, storage buffers or indirect commands. It
gains them when the driver offers 4.3. Mesa llvmpipe offers 4.5, and so does every desktop driver
of the last decade. At any version, OpenGL has:

- no bindless index read from memory;
- no buffer device addresses;
- one queue, so no async compute and no copy queue;
- no persistent mapping: mapped memory is a CPU copy, which costs one more copy per flush;
- no pipeline cache;
- none of the resources of the lighting: no storage textures, 3D or array textures, sampled
  depth, targets of several color images or ray queries. The fallback keeps the forward lighting
  of today and freezes.
