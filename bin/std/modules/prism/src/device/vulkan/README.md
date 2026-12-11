# Vulkan backend of Prism

This directory will hold `VkDevice`, the reference implementation of `Prism.IDevice`, over the
Vulkan binding module and shader toolchain of `std` (std.prism.010). The contract it implements
is described in `help/01-device-contract.md` and backlog entry std.prism.029. Start from this
mapping.

## Instance and device

- Vulkan 1.3 with dynamic rendering, synchronization2, timeline semaphores, descriptor indexing
  (runtime arrays, partially bound, update after bind, non-uniform indexing) and buffer device
  addresses.
- Queues: one graphics family queue. A compute queue from a family without graphics sets
  `asyncCompute`, and a transfer-only family sets `transferQueue`. A kind without its own queue
  maps to the graphics queue.
- `features()` fills `shaderLanguage = .Spirv`, `bindless = .Native`, `compute`, `storageBuffers`,
  `indirect`, `timestamps` and `deviceAddress` set, `maxPushConstantBytes = 128`, and the table sizes
  from the descriptor indexing limits.

## Resources

- Buffers: `VkBuffer` with a memory allocator. `MemoryKind.Device` maps to `DEVICE_LOCAL`, `Upload`
  to `HOST_VISIBLE` write-combined and persistently mapped, and `Readback` to `HOST_CACHED` mapped.
  `flushBuffer` and `invalidateBuffer` map to `vkFlush/InvalidateMappedMemoryRanges` when the
  memory is not coherent.
- Textures: `VkImage` plus one `VkImageView` per texture for the table and per level and face for
  texture passes.
- Targets: an MSAA color image and a single-sample resolve image when `samples > 1`, plus a depth
  image. The target's `Color` aspect is the resolved image; resolution happens at `EndPass`
  through the resolve attachment of `vkCmdBeginRendering`.

## Bindless tables and pipeline layout

- One descriptor set, bound once per command buffer:
  - binding 0: `texture2D/textureCube[]`;
  - binding 1: `sampler[]`;
  - binding 2: storage buffer array.
- One push constant range of 128 bytes for all stages. Every pipeline shares this single
  `VkPipelineLayout`.
- `create*Descriptor` writes an array element. `destroyDescriptor` frees the index only once the
  tickets of the submissions that could read it are complete.
- Index 0 of each array holds a null resource.
- `DescriptorSlot` is ignored: shaders index the arrays.
- Legacy `setUniforms` and `setTexture` (tracked lists of existing passes) need an adapter. It
  writes uniforms into a per-frame ring buffer reached through a dynamic-offset uniform set, and
  writes per-draw combined image samplers to a push descriptor set. It goes away when passes move to
  push constants (std.prism.029 migration).

## Commands and synchronization

- `submit(SubmitDesc)`: encode each list into its own primary command buffer, from per-worker
  `VkCommandPool`s, as jobs of the task graph. Then call `vkQueueSubmit2` once, with timeline waits
  for `desc.waits` and a signal of the next timeline value of the queue.
  - `SubmitTicket.value` is that timeline value.
  - `isComplete` reads `vkGetSemaphoreCounterValue`; `wait` calls `vkWaitSemaphores`.
- `Barrier` maps to `VkImageMemoryBarrier2` or `VkBufferMemoryBarrier2`. Each `ResourceState`
  gives a layout, an access mask and a stage mask, narrowed by `beforeStages` and `afterStages`.
  - `discardContent` sets the old layout to `UNDEFINED`.
  - A queue transfer sets the queue families: the release half runs on the old queue, the acquire
    half on the new one.
  - A run of consecutive barriers becomes one `vkCmdPipelineBarrier2`.
- Tracked lists: the device keeps the state of every resource as of submission order and inserts
  barriers before commands that need another state. Explicit lists update that record from their
  barriers' `after` states.
- `BeginPass`/`BeginTexturePass` map to `vkCmdBeginRendering`; the clear goes in the load
  operation, and `resumePass` loads.
- Pipelines: `VkPipeline` from SPIR-V modules, with `VkPipelineRenderingCreateInfo` taken from
  `AttachmentLayout`. A zero sample count compiles a variant at the first draw and records a cache
  miss. Pipelines go through a `VkPipelineCache` saved to disk (std.prism.021).
- `writeTimestamp` maps to `vkCmdWriteTimestamp2` and `resetQueries` to `vkCmdResetQueryPool`.
  `readTimestamps` scales by `timestampPeriod` to nanoseconds.
- `readTarget` and `readTexture` copy into a readback buffer and wait for that submission.
