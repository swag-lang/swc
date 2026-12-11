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

Shaders are GLSL 4.50 written against the Prism prelude, which the device inserts after the
`#version` line:

- `PRISM_PUSH_CONSTANTS { ... };` declares the push constant block;
- `prismTexture2D(name, texture, sampler)` and `prismTextureCube(name, texture, sampler)` combine
  a texture index and a sampler index into a sampler of that shape;
- `PRISM_BUFFER(Block) { ... } PRISM_BUFFER_INSTANCE(name);` declares the storage buffer table,
  and `prismBuffer(name, index)` selects one entry.

Passes written before the tables still list uniform blocks and samplers in
[[Prism.PipelineDesc]] and bind them per draw with [[Prism.CommandList.setUniforms]] and
[[Prism.CommandList.setTexture]]. Their blocks, samplers and varyings may omit bindings and
locations: the device gives them the bindings of the description by name. This path stays until
the passes move to push constants and the tables (std.prism.029).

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

## Pipelines and shaders

Graphics and compute pipelines are immutable objects. Explicit backends compile the formats of
the images a graphics pipeline draws into, from [[Prism.AttachmentLayout]].

Vulkan takes SPIR-V. The device finds it through `Shader.Cache`: in the precompiled set that ships
with a program, built offline by `tools/shaders.py`, then in the on-disk cache, then by compiling
the source with shaderc. shaderc is needed only to develop shaders and for permutations the set
does not hold: a device runs without it from the set alone. Clip depth runs from -1 to 1, and row
zero of [[Prism.IDevice.readTarget]] is the bottom row, at clip y -1.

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
| `beginDepthPass`, `PassRegion` | `vkCmdBeginRendering` with a depth attachment only, render area, viewport and scissor on the region | depth-only render pass, viewport and scissor on the region |
| `SamplerDesc.compare` | `compareEnable`, `VK_COMPARE_OP_LESS_OR_EQUAL` | comparison filter, `D3D12_COMPARISON_FUNC_LESS_EQUAL` |
| `dispatch`, `dispatchIndirect` | `vkCmdDispatch`, `vkCmdDispatchIndirect` | `Dispatch`, `ExecuteIndirect` |
| `drawIndirect`, `drawIndexedIndirect` | `vkCmdDraw*Indirect` | `ExecuteIndirect` |
| timestamps | timestamp query pool, `timestampPeriod` | timestamp query heap, queue frequency |
| uploads | staging buffer, `vkCmdCopyBufferToImage` | upload heap, `CopyTextureRegion` |
| shaders | SPIR-V | DXIL from SPIR-V |
