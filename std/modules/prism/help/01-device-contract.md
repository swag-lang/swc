# The device contract

Prism talks to the GPU through one contract, [[Prism.IDevice]], shaped after Vulkan and
Direct3D 12. Vulkan 1.3 is the one backend, [[Prism.VulkanDevice]]; [[Prism.openDevice]] fails
with the reason when the system has no such device. OpenGL was removed rather than kept as a
fallback: one backend is maintained. Direct3D 12 may follow behind the same contract. Nothing
above `src/device/` names a graphics API: a feature that works on one backend works on every
backend that reports it in [[Prism.DeviceFeatures]].

## Recording and submission

[[Prism.CommandList]] stays the portable recorder. A list is plain data that names resources by
handle and never calls the device, so any job of the frame's task graph records one. The device
thread submits lists in order to a queue with [[Prism.IDevice.submit]] and a
[[Prism.SubmitDesc]]. A backend translates each list when it is submitted:

- Vulkan encodes each list of a submission into its own primary command buffer, from command pools
  owned per worker, as parallel jobs, then submits them with one `vkQueueSubmit2`.
- Direct3D 12 does the same with one command list and allocator per list and frame.

Keeping the recorder portable costs one linear translation per list. It buys recording without
the device and tests that read the recorded commands. If the translation ever shows in a profile, a backend can encode while the
list records, behind the same recording methods.

A pass of many draws spans several consecutive lists of one submission, so that its
recording and its translation spread over the workers instead of bounding the frame by its
largest pass. The lists declare [[Prism.CommandList.declareSuspended]] and
[[Prism.CommandList.declareResumed]]; each part begins the pass with the same command and ends it,
and nothing but state changes comes between the parts. The device runs them as one pass: Vulkan
begins the parts with `VK_RENDERING_SUSPENDING_BIT` and `VK_RENDERING_RESUMING_BIT` (dynamic
rendering of Vulkan 1.3), so the clear and the multisample resolve happen once and a tiled GPU
keeps the pass on chip; Direct3D 12 maps them to the suspending and resuming flags of its render
passes. The render graph splits a pass declared with `RenderGraph.splitPass` into parts of at
least `RenderSettings.drawsPerList` draws until it has measured the pass; with
`RenderSettings.balanceLists` it then cuts the pass into parts of equal measured cost, as many as
the workers and the cost of the frame call for. To measure the translation, the graph passes
[[Prism.SubmitDesc.timings]], which a device fills with the time it spent on each list.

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

A list moves its resources with [[Prism.CommandList.barrier]], and the device inserts nothing.
The barriers cover what the commands name and what shaders reach through the tables alike, which
a device could not see by reading the commands. Work recorded outside the render graph, such as
the environment baker and the picking frame of [[Prism.Renderer]], states its barriers itself and
leaves every resource in its resting state.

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

The graph keeps one state per resource, not per level: a pass that writes the levels of a texture
in several dispatches orders them itself with `ShaderWrite` to `ShaderWrite` barriers, and leaves
the texture in the state the graph gave it. An imported resource first used on a queue other than
graphics is treated as shared: the graph records no ownership transfer for it.

When the graph aliases transients (`RenderSettings.aliasTransients`), a transient used on one
queue is placed in a heap ([[Prism.IDevice.createHeap]], `placeBuffer`, `placeTexture`,
`placeTarget`) at an offset that resources whose passes overlap do not use. A placed resource
starts `Undefined`; its first barrier of each frame discards its content and, when another
resource used the same memory before, sets [[Prism.Barrier.aliased]], which waits for every
earlier access to that memory.

## Binding model

Shaders reach resources through up to five bindless tables ([[Prism.DescriptorKind]]): sampled
textures, samplers, storage buffers, and on the devices that have them, storage textures and
acceleration structures. They index the tables with the [[Prism.Descriptor.index]] values that
their push constants carry ([[Prism.CommandList.setPushConstants]], at most 128 bytes). Push
constant blocks hold only 32-bit scalars, vectors of four and matrices of four columns. Index zero of the first three tables is a null entry; index zero of the storage texture
and acceleration structure tables is empty and must not be read.

Shaders are functions of Swag with `Swag.Shader`. A stage of [[Prism.ShaderSources]] is a
[[Prism.StageSource]]: a function that is compiled with the program, or a text that the device compiles.

### Functions of the program

`Swag.shaderOf(f)` is the way for a program or a script that knows its shaders when it is built:

```swag
struct BlurPush
{
    source: u32
    target: u32
    width:  u32
    height: u32
}

#[Swag.Shader(.Compute), Swag.Workgroup(8, 8)]
func blur!{Radius: u32}(push: BlurPush) { ... }

let shader   = Swag.shaderOf(blur!{4})
let pipeline = try device.createComputePipeline({shaders: {compute: shader}})

commands.setPipeline(pipeline)
commands.setPushConstants(BlurPush{source: from.index, target: to.index, width: width, height: height})
commands.dispatchInvocations(shader, width, height)
```

- A mistake of the shader is an error of the build, and the program and the shader share their structures and functions.
- Every stage of a graphics, compute or mesh pipeline and of its fallback takes one, beside texts when needed.
- Such a stage needs neither the compiler of the device nor a cook tier, so it works with `compileShaders` off.
- What the function tells is not said again. A `pushConstantBytes` of zero is the size that the functions read, and a
  smaller one than that fails. An empty `ShaderSources.name` is the name of the function of the mesh, vertex or compute stage.
- [[Prism.CommandList.dispatchInvocations]] takes the size of the work and rounds it up to the workgroup of the shader.
- A function given as another stage than its own fails the creation of the pipeline.
- What runs at compile time has no SPIR-V to give: create the pipeline when the program runs.

[[Prism.Canvas]] shows such shaders in a window: `examples/scripts/shaders.swgs` draws six scenes with them.

### Texts

A text is for a shader whose variants are only known while the program runs, as the materials of Prism: a line that names
its function, with the bits of its generic arguments, then the files that declare it, each after a line with its name.
The files use each other and `Swag`, and nothing else.

```swag
const Tint = """
    //@swag tint
    //@file tint.swg
    struct TintPush
    {
        color:   #simd [4] f32
        image:   u32
        sampler: u32
    }

    struct TintInput
    {
        at: #simd [2] f32
    }

    #[Swag.Shader(.Fragment)]
    func tint(push: TintPush, #[Swag.StageInput] input: TintInput)->#simd [4] f32
    {
        let image = Swag.Gpu.texture2D(0, 0, push.image)
        return Swag.Gpu.sample(image, Swag.Gpu.sampler(0, 1, push.sampler), input.at) * push.color
    }
    """
```

### What a shader reads

A parameter with `Swag.StageInput` is what the stage before gives, and the other structure is the push constants. The functions of `Swag.Gpu` take the set, the binding and
the index of an entry of a table:

| Table | Set, binding | Functions of `Swag.Gpu` |
|---|---|---|
| sampled textures | 0, 0 | `texture2D`, `texture2DArray`, `texture2DMultisampled`, `texture2DInteger`, `texture3D`, `textureCube` |
| samplers | 0, 1 | `sampler` |
| storage buffers | 0, 2 | `readBuffer` to read, `buffer` to write, `coherentBuffer` for invocations that share it |
| storage textures | 0, 3 | `image2D`, `image3D`, with [[Prism.DeviceFeatures.storageTextures]] |

With [[Prism.DeviceFeatures.rayQuery]], a ray query takes the device address of the top level
([[Prism.IDevice.accelerationStructureAddress]]), as two words of the push constants or of a buffer. A program creates a
shader that needs a feature only on a device that has it.

Push constants and the tables are the only way a shader reads resources: a stage that uses
another set fails pipeline creation. The outputs of a vertex stage and the inputs of a fragment stage meet in the order
of their declaration. A
multisampled target resolved by a pipeline of its own ([[Prism.TargetDesc.resolve]]) reads its
samples through a texture table entry the device keeps for it, whose index it pushes as
[[Prism.ResolveConstants]].

## Buffers and uploads

[[Prism.BufferDesc]] combines usages (vertex, index, uniform, storage, indirect, copy) with a
[[Prism.MemoryKind]]:

- Device memory, filled by copies, by shaders, or in submission order by
  [[Prism.IDevice.writeBuffer]].
- Upload memory, written by the CPU through [[Prism.IDevice.mapBuffer]] and
  [[Prism.IDevice.flushBuffer]].
- Readback memory, read by the CPU after [[Prism.IDevice.invalidateBuffer]].

[[Prism.UploadRing]] stages data in one upload region per frame slot. Copies on the transfer
queue move the data into buffers ([[Prism.CommandList.copyBuffer]]) and texture levels
([[Prism.CommandList.copyBufferToTexture]]). This is the path for streaming mips and mesh levels.

[[Prism.IDevice.readTextureTexels]] and [[Prism.IDevice.readTargetTexels]] return owned bytes,
dimensions and the native format. Use [[Prism.readTexture]] or [[Prism.readTarget]] when the
caller needs a Pixel image.

## Pipelines and shaders

Graphics and compute pipelines are immutable objects. Explicit backends compile the formats of
the images a graphics pipeline draws into, from [[Prism.AttachmentLayout]].

Vulkan takes SPIR-V. A function given by `Swag.shaderOf` brings its own. The device cooks the one of a text through `Prism.ShaderCache`, as an asset of `Prism.Cook`: it
looks a stage up in its local tier, in the baked set that ships with a program, built by
`tools/std/prism/shaders/bake-shaders.swgs`, and in an optional shared tier, then compiles the source with
`swc`, which Prism contains. A device opened with `compileShaders` off runs from the tiers alone. A pipeline that names fallback stages
([[Prism.PipelineDesc]]) draws with them while its own stages cook off the frame. Clip depth runs
from -1 to 1, and row zero of [[Prism.IDevice.readTargetTexels]] is the bottom row, at clip y -1.

## Resources of the lighting

The lighting of the explicit backends (screen-space and probe global illumination, reflections,
ray-traced shadows, temporal denoisers) needs more than the forward renderer. The contract states
it once, and [[Prism.DeviceFeatures]] says what a device has.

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

## Shaders of the lighting

Techniques that only the explicit backends run are written as every other Prism shader, given to a pipeline as
[[Prism.ShaderSources]].

The device compiles each stage through `Prism.ShaderCache`, so a shader that does not compile fails
the creation of its pipeline with the compiler log. The integration tests tagged
`integration.renderer.vulkan` create these pipelines on the device, under the validation layer,
and bake a shader set that a device that compiles nothing then draws from.

## Mapping

| Prism | Vulkan 1.3 | Direct3D 12 |
|---|---|---|
| `QueueKind` | graphics, async compute and transfer queue families | direct, compute and copy queues |
| `CommandList` | one primary `VkCommandBuffer` per submission | one command list per list |
| `submit`, `SubmitTicket` | `vkQueueSubmit2`, timeline semaphore per queue | `ExecuteCommandLists`, `Signal`/`Wait` on a fence per queue |
| `FrameRing` | waits on timeline values | waits on fence values |
| `ResourceState` | image layout, access and stage masks (synchronization2) | enhanced barrier layout, access and sync |
| `Barrier` | `vkCmdPipelineBarrier2` | `Barrier` groups |
| queue transfer | queue family release and acquire | fence wait only |
| `discardContent` | old layout `UNDEFINED` | layout `UNDEFINED` |
| bindless tables | one descriptor set of partially bound, update-after-bind arrays | shader-visible resource and sampler heaps |
| push constants | `vkCmdPushConstants`, 128 bytes | root constants |
| `MemoryKind` | device-local, host-visible, host-cached | default, upload, readback heaps |
| `bufferAddress` | `vkGetBufferDeviceAddress` | `GetGPUVirtualAddress` |
| pipelines | `VkPipeline` with dynamic rendering, `VkPipelineCache` | pipeline state object, one root signature |
| suspended and resumed lists | `VK_RENDERING_SUSPENDING_BIT`, `VK_RENDERING_RESUMING_BIT` | `D3D12_RENDER_PASS_FLAG_SUSPENDING_PASS`, `D3D12_RENDER_PASS_FLAG_RESUMING_PASS` |
| `beginDepthPass`, `PassRegion` | `vkCmdBeginRendering` with a depth attachment only, render area, viewport and scissor on the region | depth-only render pass, viewport and scissor on the region |
| `SamplerDesc.compare` | `compareEnable`, `VK_COMPARE_OP_LESS_OR_EQUAL` | comparison filter, `D3D12_COMPARISON_FUNC_LESS_EQUAL` |
| `dispatch`, `dispatchInvocations`, `dispatchIndirect` | `vkCmdDispatch`, `vkCmdDispatchIndirect` | `Dispatch`, `ExecuteIndirect` |
| `drawIndexed` with `instances` | `vkCmdDrawIndexed`, first instance zero | `DrawIndexedInstanced`, start instance zero |
| `drawIndirect`, `drawIndexedIndirect` | `vkCmdDraw*Indirect` | `ExecuteIndirect` |
| timestamps | timestamp query pool, `timestampPeriod` | timestamp query heap, queue frequency |
| uploads | staging buffer, `vkCmdCopyBufferToImage` | upload heap, `CopyTextureRegion` |
| shaders | SPIR-V | DXIL from SPIR-V |
| storage textures | storage image arrays, `GENERAL` layout | UAV descriptors |
| several color images | color attachments of dynamic rendering | render target views |
| 3D textures, 2D arrays | `VK_IMAGE_TYPE_3D`, array layers | 3D and array resources |
| acceleration structures | `VK_KHR_acceleration_structure` | raytracing acceleration structures |
| ray queries | `VK_KHR_ray_query` | inline ray tracing, DXR 1.1 |

## Finding a pipeline in Vulkan tools

Set `ShaderSources.name` on every graphics and compute pipeline, including pipelines prepared in advance. Use the main shader filename or a stable pass name. Pipeline creation fails for an empty name, unless its main stage is a function of the program, which gives its own. With `VK_EXT_debug_utils`, Prism labels the shader modules and native pipelines with this name and labels command buffers with their render graph pass while recording. To instrument selected shaders with Khronos GPU-assisted validation, set `VK_KHRONOS_VALIDATION_GPUAV_SELECT_INSTRUMENTED_SHADERS=1` and set `VK_KHRONOS_VALIDATION_GPUAV_SHADERS_TO_INSTRUMENT` to the matching names.
