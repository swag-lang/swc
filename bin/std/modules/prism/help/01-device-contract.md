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

Shaders reach resources through three bindless tables, of textures, samplers and storage
buffers. They index the tables with the [[Prism.Descriptor.index]] values that their push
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

## What OpenGL cannot do

With OpenGL 3.3 only, the fallback has no compute, storage buffers or indirect commands. It
gains them when the driver offers 4.3. Mesa llvmpipe offers 4.5, and so does every desktop driver
of the last decade. At any version, OpenGL has:

- no bindless index read from memory;
- no buffer device addresses;
- one queue, so no async compute and no copy queue;
- no persistent mapping: mapped memory is a CPU copy, which costs one more copy per flush;
- no pipeline cache.
