# Vulkan backend of Prism

This directory will hold `VkDevice`, the reference implementation of `Prism.IDevice`, over the
Vulkan binding module and shader toolchain of `std` (std.prism.010). The contract it implements
is described in `help/01-device-contract.md` and backlog entry std.prism.029. Start from this
mapping.

## Instance and device

- Vulkan 1.3 with dynamic rendering, synchronization2, timeline semaphores, descriptor indexing
  (runtime arrays, partially bound, update after bind, non-uniform indexing) and buffer device
  addresses.
- For the lighting: `shaderStorageImageExtendedFormats` and the storage image update-after-bind
  and non-uniform indexing features (`storageTextures`), `VK_KHR_acceleration_structure`,
  `VK_KHR_ray_query` and `VK_KHR_deferred_host_operations` with the acceleration structure
  update-after-bind feature (`rayQuery`).
- Queues: one graphics family queue. A compute queue from a family without graphics sets
  `asyncCompute`, and a transfer-only family sets `transferQueue`. A kind without its own queue
  maps to the graphics queue.
- `features()` fills `shaderLanguage = .Spirv`, `bindless = .Native`, `compute`, `storageBuffers`,
  `indirect`, `timestamps` and `deviceAddress` set, `maxPushConstantBytes = 128`, and the table sizes
  from the descriptor indexing limits. It also sets `volumeTextures`, `arrayTextures` and
  `sampledDepth`, `maxColorImages = min(4, maxColorAttachments)`, `storageTextures` when the
  storage image features are there, `rayQuery` when the ray query extensions are, and
  `maxBindlessStorageTextures`, `maxBindlessAccelerationStructures` from the limits.

## Resources

- Buffers: `VkBuffer` with a memory allocator. `MemoryKind.Device` maps to `DEVICE_LOCAL`, `Upload`
  to `HOST_VISIBLE` write-combined and persistently mapped, and `Readback` to `HOST_CACHED` mapped.
  `flushBuffer` and `invalidateBuffer` map to `vkFlush/InvalidateMappedMemoryRanges` when the
  memory is not coherent.
- Textures: `VkImage` plus one `VkImageView` per texture for the table and per level and face for
  texture passes.
  - `Texture3D` is `VK_IMAGE_TYPE_3D` with `depth` slices and a `3D` view; `Array2D` is a 2D image
    of `layers` array layers with a `2D_ARRAY` view; `TextureView.layer` is the array layer, or
    the `z` offset of a 3D copy. A texture pass draws into one layer of an array.
  - Formats: `R8` `R8_UNORM`, `R16Float` `R16_SFLOAT`, `R32Float` `R32_SFLOAT`, `Rg32Float`
    `R32G32_SFLOAT`, `R32Uint` `R32_UINT`, `Rg11B10Float` `B10G11R11_UFLOAT_PACK32`, `Rgb10A2`
    `A2B10G10R10_UNORM_PACK32`, besides the existing ones.
  - `storage` adds `VK_IMAGE_USAGE_STORAGE_BIT`. Such a texture lives in `VK_IMAGE_LAYOUT_GENERAL`
    for both `ShaderRead` and `ShaderWrite`, so a storage read and a sample need no layout change;
    its barriers still carry the access and stage masks. Each storage descriptor is a view of one
    level: `2D` for a 2D texture, `2D_ARRAY` for a cube or an array (every face or layer), `3D` for
    a 3D texture.
- Targets: an MSAA color image and a single-sample resolve image when `samples > 1`, plus a depth
  image. The target's `Color` aspect is the resolved image; resolution happens at `EndPass`
  through the resolve attachment of `vkCmdBeginRendering`.
  - A target of `colorCount` images has that many color attachments, image `i` of
    `colorFormat(i)`; a `Color` barrier is one image barrier per color image.
  - `sampledDepth` adds `SAMPLED` to the depth image; `DepthRead` maps to
    `DEPTH_READ_ONLY_OPTIMAL` (or `SHADER_READ_ONLY_OPTIMAL`), and the depth descriptor is a
    depth-aspect view.
- Acceleration structures: one buffer of `ACCELERATION_STRUCTURE_STORAGE` usage per structure,
  sized by `vkGetAccelerationStructureBuildSizesKHR` with the geometry of the description (update
  scratch included when `allowUpdate`), plus a scratch buffer of the device. Geometries are
  `VK_GEOMETRY_TYPE_TRIANGLES_KHR` with `VK_GEOMETRY_OPAQUE_BIT_KHR` when `opaque`; build flags
  `ALLOW_UPDATE` with `allowUpdate`, `PREFER_FAST_BUILD` or `PREFER_FAST_TRACE` after
  `preferFastBuild`. Input buffers carry `ACCELERATION_STRUCTURE_BUILD_INPUT_READ_ONLY` and
  `SHADER_DEVICE_ADDRESS` (`BufferUsage.AccelerationInput`). `accelerationStructureAddress` is
  `vkGetAccelerationStructureDeviceAddressKHR`; `AccelerationInstance` is
  `VkAccelerationStructureInstanceKHR` byte for byte.

## Bindless tables and pipeline layout

- One descriptor set, set 3 (`PRISM_BINDLESS_SET`), bound once per command buffer, as
  `src/renderer/shaders/bindless.glsl` declares it:
  - binding 0: `SAMPLED_IMAGE[]`, read as `texture2D`, `textureCube`, `texture3D`,
    `texture2DArray` and `utexture2D`; a target's color and depth images are entries too;
  - binding 1: `SAMPLER[]`, read as `sampler` and `samplerShadow`;
  - binding 2: `STORAGE_BUFFER[]`;
  - binding 3: `STORAGE_IMAGE[]` (`DescriptorKind.StorageTexture`), read as `image2D`,
    `image2DArray` and `image3D` of each storage format, and `uimage*` for `r32ui`;
  - binding 4: `ACCELERATION_STRUCTURE_KHR[]` (`DescriptorKind.AccelerationStructure`), written
    with `VkWriteDescriptorSetAccelerationStructureKHR`.
  Sets 0 to 2 stay for the uniform blocks of `prelude.glsl` while passes move to push constants.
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
- `BeginTexturePass` with several views (`CommandList.viewsOf`) is one color attachment per view.
- `BuildAccelerationStructure` maps to `vkCmdBuildAccelerationStructuresKHR`, with mode `UPDATE`
  and the structure as its own source when `keep` is set (`updateAccelerationStructure`); `count`
  is the primitive count of a top level, zero for its `maxInstances`.
- States of acceleration structures: `AccelerationInput` is `SHADER_READ` at
  `ACCELERATION_STRUCTURE_BUILD`; `AccelerationWrite` is `ACCELERATION_STRUCTURE_WRITE` at
  `ACCELERATION_STRUCTURE_BUILD`; `AccelerationRead` is `ACCELERATION_STRUCTURE_READ` at
  `ACCELERATION_STRUCTURE_BUILD` and the shader stages of the barrier. Their barriers are memory
  barriers of the structure's buffer.
- Shaders: a stage given as `glslVulkanVertex`, `glslVulkanFragment` or `glslVulkanCompute`
  (GLSL 4.60, includes already expanded) is compiled through `Shader.Cache` of `std/shader`, and
  precompiled sets come from `tools/shaders.py`. `tools/prism-shaders.py` checks every such source
  of Prism with `glslangValidator` and `spirv-val`.
- `writeTimestamp` maps to `vkCmdWriteTimestamp2` and `resetQueries` to `vkCmdResetQueryPool`.
  `readTimestamps` scales by `timestampPeriod` to nanoseconds.
- `readTarget` and `readTexture` copy into a readback buffer and wait for that submission.
