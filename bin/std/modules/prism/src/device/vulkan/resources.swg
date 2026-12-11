#global internal

using Core, Vulkan

// Size of the host-visible chunks that stage uploads and the uniforms of legacy draws.
const VulkanChunkSize = 4_u64 * 1024 * 1024

// A piece of host-visible memory handed out for one submission.
struct VulkanStaging
{
    buffer: VkBuffer
    offset: u64
    mapped: [*] u8
}

// One queue of the device and its timeline.
struct VulkanQueue
{
    family:         u32
    queue:          VkQueue
    timeline:       VkSemaphore
    pool:           VkCommandPool
    submitted:      u64                              // Last timeline value signaled by a submission.
    completed:      u64                              // Last timeline value known to be reached.
    graphics:       bool
    timestampMask:  u64                              // Bits of the timestamps the queue writes; zero when it writes none.
    idle:           Array!{VkCommandBuffer}          // Command buffers ready for recording.
    busy:           Array!{VulkanBusyCommands}       // Command buffers of submissions not known complete.
}

// A command buffer and the timeline value of the submission that runs it.
struct VulkanBusyCommands
{
    commands: VkCommandBuffer
    value:    u64
}

// The values every queue had reached when something stopped being used; it may be reused or
// destroyed once each queue completes its value.
struct VulkanRetirement
{
    values: [3] u64
}

// A buffer and its memory.
struct VulkanBuffer
{
    buffer:     VkBuffer
    allocation: VulkanAllocation
    size:       u64
    usage:      BufferUsage
    kind:       MemoryKind
    address:    u64
    state:      ResourceState
    live:       bool
}

// An image, its memory, the view over every subresource, and the state of each subresource.
struct VulkanImage
{
    image:      VkImage
    allocation: VulkanAllocation
    view:       VkImageView
    format:     VkFormat
    aspect:     VkImageAspectFlags
    width:      u32
    height:     u32
    levels:     u32
    faces:      u32
    samples:    u32
    states:     Array!{ResourceState}     // By level, then face.
}

// A texture: its image, and the views texture passes draw into, by level then face.
struct VulkanTexture
{
    image:      VulkanImage
    format:     TextureFormat
    renderable: bool
    passViews:  Array!{VkImageView}
    live:       bool
}

// A target: the color image passes resolve to, the multisampled image they draw into when it has
// several samples, and the depth image.
struct VulkanTarget
{
    desc:  TargetDesc
    color: VulkanImage
    msaa:  VulkanImage
    depth: VulkanImage
    live:  bool
}

// A binding of the legacy descriptor set of a pipeline: a uniform block or a sampler.
//
// A uniform block is dynamic when the device allows it: its descriptor names the buffer and the
// size of the block, and each draw gives its offset when it binds the set.
struct VulkanLegacyBinding
{
    binding:   u32
    uniform:   bool
    dimension: Shader.ImageDimension
    dynamic:   bool
}

// A graphics pipeline compiled for the formats of one kind of pass.
struct VulkanVariant
{
    color:    VkFormat
    samples:  u32
    depth:    bool
    pipeline: VkPipeline
}

// A pipeline: its shader modules, its layout, and the variants compiled from them.
struct VulkanPipeline
{
    live:            bool
    compute:         bool
    vertex:          VkShaderModule
    fragment:        VkShaderModule
    layout:          VkPipelineLayout
    legacyLayout:    VkDescriptorSetLayout       // Set one, of uniform blocks and samplers; none when unused.
    legacy:          Array!{VulkanLegacyBinding} // By binding.
    dynamicCount:    u32                         // Dynamic uniform blocks of `legacy`.
    pipeline:        VkPipeline                  // The compute pipeline.
    variants:        Array!{VulkanVariant}
    attributes:      Array!{VertexAttribute}
    cullMode:        CullMode
    frontFace:       FrontFace
    depthTest:       bool
    depthWrite:      bool
    depthCompare:    CompareOp
    colorWrite:      bool
    alphaToCoverage: bool
    blend:           BlendMode
    depthBias:       f32
    slopeBias:       f32
}

// A query pool and its size.
struct VulkanQueryPool
{
    pool:  VkQueryPool
    count: u32
}

// A host-visible buffer handed out in pieces: staging for uploads, uniforms of legacy draws, and
// readbacks.
struct VulkanChunk
{
    buffer:     VkBuffer
    allocation: VulkanAllocation
    size:       u64
    used:       u64
    active:     bool                  // Whether the next submission uses it.
    retirement: VulkanRetirement
}

// A pool of the transient descriptor sets of legacy draws.
struct VulkanDescriptorPool
{
    pool:       VkDescriptorPool
    active:     bool
    full:       bool
    retirement: VulkanRetirement
}

// Objects destroyed by the program, released once the GPU stops using them.
struct VulkanGarbage
{
    retirement:   VulkanRetirement
    buffer:       VkBuffer
    images:       [3] VkImage
    views:        Array!{VkImageView}
    allocations:  [3] VulkanAllocation
    sampler:      VkSampler
    pipelines:    Array!{VkPipeline}
    modules:      [2] VkShaderModule
    layout:       VkPipelineLayout
    setLayout:    VkDescriptorSetLayout
    queryPool:    VkQueryPool
    tableKind:    u32                  // One more than the table of a released descriptor index.
    tableIndex:   u32
}

// Returns the Vulkan format of a texture format.
func vulkanFormat(format: TextureFormat)->VkFormat
{
    switch format
    {
    case .Rgba8:        return .VK_FORMAT_R8G8B8A8_UNORM
    case .Rgba8Srgb:    return .VK_FORMAT_R8G8B8A8_SRGB
    case .Rgba16Float:  return .VK_FORMAT_R16G16B16A16_SFLOAT
    case .Rgba32Float:  return .VK_FORMAT_R32G32B32A32_SFLOAT
    case .Rg16Float:    return .VK_FORMAT_R16G16_SFLOAT
    case .Depth32Float: return .VK_FORMAT_D32_SFLOAT
    }
}

// Converts an IEEE 754 half float to a float.
func halfToFloat(bits: u16)->f32
{
    let sign     = cast(u32, bits & 0x8000) << 16
    let exponent = cast(u32, (bits >> 10) & 0x1F)
    var mantissa = cast(u32, bits & 0x3FF)
    var result: u32
    if exponent == 0x1F
    {
        result = sign | 0x7F800000 | (mantissa << 13)
    }
    else if exponent
    {
        result = sign | ((exponent + 112) << 23) | (mantissa << 13)
    }
    else if mantissa
    {
        // A subnormal half becomes a normal float.
        var shift = 0_u32
        while not (mantissa & 0x400)
        {
            mantissa <<= 1
            shift += 1
        }

        result = sign | ((113 - shift) << 23) | ((mantissa & 0x3FF) << 13)
    }
    else
    {
        result = sign
    }

    return deref cast(*f32, ref result)
}

// Reads the texel at `texel` of an image of `format` as four floats.
func readTexel(format: TextureFormat, bytes: [*] const u8, texel: u64)->[4] f32
{
    var result: [4] f32 = [0, 0, 0, 1]
    switch format
    {
    case .Rgba8, .Rgba8Srgb:
        for channel in 4
        {
            result[channel] = cast(f32, bytes[texel * 4 + channel]) / 255
        }

    case .Rgba16Float:
        let halves = cast([*] const u16, bytes)
        for channel in 4
        {
            result[channel] = halfToFloat(halves[texel * 4 + channel])
        }

    case .Rgba32Float:
        let floats = cast([*] const f32, bytes)
        for channel in 4
        {
            result[channel] = floats[texel * 4 + channel]
        }

    case .Rg16Float:
        let halves = cast([*] const u16, bytes)
        result[0] = halfToFloat(halves[texel * 2])
        result[1] = halfToFloat(halves[texel * 2 + 1])

    case .Depth32Float:
        // Depth goes to red, as for the other formats without green, blue and alpha.
        result[0] = cast([*] const f32, bytes)[texel]
    }

    return result
}

impl VulkanDevice
{
    // Returns a free slot of `table`, growing it, and the handle id naming that slot.
    func allocate!{T}(table: *Array!{T}, isFree: func(*const T)->bool)->u32
    {
        for index in table.count where isFree(ref (unwrap table.buffer)[index])
        {
            return cast(u32, index + 1)
        }

        var fresh: T
        table.add(fresh)
        return cast(u32, table.count)
    }

    mtd buffer(handle: BufferHandle)->*VulkanBuffer fail
    {
        if not handle.id or handle.id > .buffers.count or not .buffers[handle.id - 1].live
        {
            fail Errors.BadParameterError{"the buffer handle names no buffer of this device"}
        }

        return ref .buffers[handle.id - 1]
    }

    mtd texture(handle: TextureHandle)->*VulkanTexture fail
    {
        if not handle.id or handle.id > .textures.count or not .textures[handle.id - 1].live
        {
            fail Errors.BadParameterError{"the texture handle names no texture of this device"}
        }

        return ref .textures[handle.id - 1]
    }

    mtd target(handle: TargetHandle)->*VulkanTarget fail
    {
        if not handle.id or handle.id > .targets.count or not .targets[handle.id - 1].live
        {
            fail Errors.BadParameterError{"the target handle names no target of this device"}
        }

        return ref .targets[handle.id - 1]
    }

    mtd pipeline(handle: PipelineHandle)->*VulkanPipeline fail
    {
        if not handle.id or handle.id > .pipelines.count or not .pipelines[handle.id - 1].live
        {
            fail Errors.BadParameterError{"the pipeline handle names no pipeline of this device"}
        }

        return ref .pipelines[handle.id - 1]
    }

    // Returns the sampler of `handle`, or the default sampler of a texture for the zero handle.
    mtd sampler(handle: SamplerHandle, cube: bool)->VkSampler fail
    {
        if not handle.id
        {
            return cube ? .clampSampler : .repeatSampler
        }

        if handle.id > .samplers.count or .samplers[handle.id - 1] == cast(VkSampler, 0)
        {
            fail Errors.BadParameterError{"the sampler handle names no sampler of this device"}
        }

        return .samplers[handle.id - 1]
    }

    mtd queryPool(handle: QueryPoolHandle)->*VulkanQueryPool fail
    {
        if not handle.id or handle.id > .queryPools.count or .queryPools[handle.id - 1].pool == cast(VkQueryPool, 0)
        {
            fail Errors.BadParameterError{"the query pool handle names no query pool of this device"}
        }

        return ref .queryPools[handle.id - 1]
    }

    // Returns the texture of `view` and the size of its level, checking the level and the face.
    mtd textureView(view: TextureView)->(*VulkanTexture, u32, u32) fail
    {
        let texture = try .texture(view.texture)
        if view.level >= texture.image.levels or view.face >= texture.image.faces
        {
            fail Errors.BadParameterError{"the texture view names a level or a face the texture does not have"}
        }

        return (texture, Math.max(texture.image.width >> view.level, 1), Math.max(texture.image.height >> view.level, 1))
    }

    // Creates an image with its memory and its full view; every subresource starts `Undefined`.
    mtd createImage(info: VkImageCreateInfo, viewType: VkImageViewType, aspect: VkImageAspectFlags)->VulkanImage fail
    {
        var result: VulkanImage
        defer #fail .destroyImage(ref result)
        try check(.vkd.vkCreateImage(.device, ref info, null, ref result.image), "vkCreateImage")
        var requirements: VkMemoryRequirements
        .vkd.vkGetImageMemoryRequirements(.device, result.image, ref requirements)
        result.allocation = try .memory.allocate(requirements, .Device, false)
        try check(.vkd.vkBindImageMemory(.device, result.image, result.allocation.memory, result.allocation.offset), "vkBindImageMemory")

        result.format  = info.format
        result.aspect  = aspect
        result.width   = info.extent.width
        result.height  = info.extent.height
        result.levels  = info.mipLevels
        result.faces   = info.arrayLayers
        result.samples = cast(u32, info.samples)
        result.states.resize(info.mipLevels * info.arrayLayers)
        result.view = try .createView(result, viewType, 0, info.mipLevels, 0, info.arrayLayers)
        return result
    }

    // Creates a view of `image` over a range of levels and faces.
    mtd createView(image: VulkanImage, viewType: VkImageViewType, level, levels, face, faces: u32)->VkImageView fail
    {
        with var info: VkImageViewCreateInfo
        {
            .image            = image.image
            .viewType         = viewType
            .format           = image.format
            .subresourceRange = {aspectMask: image.aspect, baseMipLevel: level, levelCount: levels, baseArrayLayer: face, layerCount: faces}
        }

        var result: VkImageView
        try check(.vkd.vkCreateImageView(.device, ref info, null, ref result), "vkCreateImageView")
        return result
    }

    // Destroys an image now; the caller knows the GPU no longer uses it.
    mtd destroyImage(image: *VulkanImage)
    {
        .vkd.vkDestroyImageView(.device, image.view, null)
        .vkd.vkDestroyImage(.device, image.image, null)
        .memory.free(image.allocation)
        deref image = {}
    }

    // Returns the values every queue has submitted so far.
    mtd retirement()->VulkanRetirement
    {
        var result: VulkanRetirement
        for queue, index in .queues
        {
            result.values[index] = queue.submitted
        }

        return result
    }

    // Returns whether every queue has completed the values of `retirement`.
    mtd isRetired(retirement: VulkanRetirement)->bool
    {
        for ref queue, index in .queues where retirement.values[index] > queue.completed
        {
            var value: u64
            discard .vkd.vkGetSemaphoreCounterValue(.device, queue.timeline, ref value)
            queue.completed = value
            if retirement.values[index] > value
            {
                return false
            }
        }

        return true
    }

    // Queues objects to destroy once the work submitted so far completes.
    mtd discardLater(garbage: #move VulkanGarbage)
    {
        var item = garbage
        item.retirement = .retirement()
        .garbage.add(#move item)
    }

    // Destroys the garbage the GPU no longer uses, every item when `all`; recycles command
    // buffers, chunks and descriptor pools likewise.
    mtd collect(all: bool)
    {
        var index = 0_u64
        while index < .garbage.count
        {
            if not all and not .isRetired(.garbage[index].retirement)
            {
                index += 1
                continue
            }

            .destroyGarbage(ref .garbage[index])
            .garbage.removeAt(index)
        }

        for ref queue in .queues
        {
            var value: u64
            discard .vkd.vkGetSemaphoreCounterValue(.device, queue.timeline, ref value)
            queue.completed = value
            var busy = 0_u64
            while busy < queue.busy.count
            {
                if queue.busy[busy].value > value
                {
                    busy += 1
                    continue
                }

                queue.idle.add(queue.busy[busy].commands)
                queue.busy.removeAt(busy)
            }
        }

        for ref chunk in .chunks where not chunk.active and chunk.used and .isRetired(chunk.retirement)
        {
            chunk.used = 0
        }

        for ref pool in .descriptorPools where not pool.active and pool.full and .isRetired(pool.retirement)
        {
            discard .vkd.vkResetDescriptorPool(.device, pool.pool, cast(VkDescriptorPoolResetFlags, 0))
            pool.full = false
        }
    }

    mtd destroyGarbage(garbage: *VulkanGarbage)
    {
        for view in garbage.views
        {
            .vkd.vkDestroyImageView(.device, view, null)
        }

        for pipeline in garbage.pipelines
        {
            .vkd.vkDestroyPipeline(.device, pipeline, null)
        }

        for image in garbage.images
        {
            .vkd.vkDestroyImage(.device, image, null)
        }

        for module in garbage.modules
        {
            .vkd.vkDestroyShaderModule(.device, module, null)
        }

        .vkd.vkDestroyBuffer(.device, garbage.buffer, null)
        .vkd.vkDestroySampler(.device, garbage.sampler, null)
        .vkd.vkDestroyPipelineLayout(.device, garbage.layout, null)
        .vkd.vkDestroyDescriptorSetLayout(.device, garbage.setLayout, null)
        .vkd.vkDestroyQueryPool(.device, garbage.queryPool, null)
        for allocation in garbage.allocations
        {
            .memory.free(allocation)
        }

        if garbage.tableKind
        {
            .tableFree[garbage.tableKind - 1].add(garbage.tableIndex)
        }
    }

    // Returns `size` bytes of host-visible memory aligned to `alignment`, from a chunk the next
    // submission retires.
    mtd transient(size, alignment: u64)->VulkanStaging fail
    {
        for ref chunk in .chunks where chunk.active or not chunk.used
        {
            let offset = (chunk.used + alignment - 1) & ~(alignment - 1)
            if offset + size <= chunk.size
            {
                chunk.used   = offset + size
                chunk.active = true
                return {chunk.buffer, offset, unwrap chunk.allocation.mapped + offset}
            }
        }

        var chunk = try .createChunk(Math.max(VulkanChunkSize, size))
        chunk.used   = size
        chunk.active = true
        .chunks.add(chunk)
        return {chunk.buffer, 0, unwrap chunk.allocation.mapped}
    }

    // Creates a host-visible buffer for transfers, uniforms and indirect arguments.
    mtd createChunk(size: u64)->VulkanChunk fail
    {
        var result: VulkanChunk
        let usage = VkBufferUsageFlagBits.VK_BUFFER_USAGE_TRANSFER_SRC_BIT | .VK_BUFFER_USAGE_TRANSFER_DST_BIT | .VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT
        var info = VkBufferCreateInfo{size: size, usage: usage, sharingMode: .VK_SHARING_MODE_EXCLUSIVE}
        try check(.vkd.vkCreateBuffer(.device, ref info, null, ref result.buffer), "vkCreateBuffer")
        var requirements: VkMemoryRequirements
        .vkd.vkGetBufferMemoryRequirements(.device, result.buffer, ref requirements)
        result.allocation = try .memory.allocate(requirements, .Upload, true)
        try check(.vkd.vkBindBufferMemory(.device, result.buffer, result.allocation.memory, result.allocation.offset), "vkBindBufferMemory")
        result.size = size
        return result
    }

    // Returns the command buffer that collects work recorded outside lists, beginning it.
    mtd uploadCommands()->VkCommandBuffer fail
    {
        if .uploads == cast(VkCommandBuffer, 0)
        {
            .uploads = try .beginCommands(ref .queues[0])
        }

        return .uploads
    }

    // Returns a command buffer of `queue`, begun for one submission.
    mtd beginCommands(queue: *VulkanQueue)->VkCommandBuffer fail
    {
        var result: VkCommandBuffer
        if queue.idle.count
        {
            result = queue.idle.popBack()
            try check(.vkd.vkResetCommandBuffer(result, cast(VkCommandBufferResetFlags, 0)), "vkResetCommandBuffer")
        }
        else
        {
            var info = VkCommandBufferAllocateInfo{commandPool: queue.pool, level: .VK_COMMAND_BUFFER_LEVEL_PRIMARY, commandBufferCount: 1}
            try check(.vkd.vkAllocateCommandBuffers(.device, ref info, ref result), "vkAllocateCommandBuffers")
        }

        var begin = VkCommandBufferBeginInfo{flags: .VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT}
        try check(.vkd.vkBeginCommandBuffer(result, ref begin), "vkBeginCommandBuffer")
        return result
    }

    // Submits the work recorded outside lists, if any.
    mtd flushUploads() fail
    {
        if .uploads == cast(VkCommandBuffer, 0)
        {
            return
        }

        let commands = .uploads
        .uploads = cast(VkCommandBuffer, 0)
        discard try .submitCommands(0, [commands], [])
    }

    // Submits command buffers to a queue after its waits, and signals its next timeline value.
    mtd submitCommands(queueIndex: u32, commands: [..] const VkCommandBuffer, waits: [..] const SubmitTicket)->u64 fail
    {
        let queue = ref .queues[queueIndex]
        var buffers: Array!{VkCommandBufferSubmitInfo}
        for buffer in commands
        {
            // Every submission ends with its writes visible to the host, for readbacks.
            with var toHost: VkMemoryBarrier2
            {
                .srcStageMask  = .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT
                .srcAccessMask = .VK_ACCESS_2_MEMORY_WRITE_BIT
                .dstStageMask  = .VK_PIPELINE_STAGE_2_HOST_BIT
                .dstAccessMask = .VK_ACCESS_2_HOST_READ_BIT
            }

            var dependency = VkDependencyInfo{memoryBarrierCount: 1, pMemoryBarriers: ref toHost}
            .vkd.vkCmdPipelineBarrier2(buffer, ref dependency)
            try check(.vkd.vkEndCommandBuffer(buffer), "vkEndCommandBuffer")
            buffers.add(VkCommandBufferSubmitInfo{commandBuffer: buffer})
        }

        var waitInfos: Array!{VkSemaphoreSubmitInfo}
        for wait in waits where wait.value
        {
            let waited = .kindQueue[cast(u32, wait.queue)]
            if waited != queueIndex
            {
                waitInfos.add(VkSemaphoreSubmitInfo{semaphore: .queues[waited].timeline, value: wait.value, stageMask: .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT})
            }
        }

        queue.submitted += 1
        var signal = VkSemaphoreSubmitInfo{semaphore: queue.timeline, value: queue.submitted, stageMask: .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT}
        with var info: VkSubmitInfo2
        {
            .waitSemaphoreInfoCount   = cast(u32, waitInfos.count)
            .pWaitSemaphoreInfos      = waitInfos.buffer
            .commandBufferInfoCount   = cast(u32, buffers.count)
            .pCommandBufferInfos      = buffers.buffer
            .signalSemaphoreInfoCount = 1
            .pSignalSemaphoreInfos    = ref signal
        }

        try check(.vkd.vkQueueSubmit2(queue.queue, 1, ref info, cast(VkFence, 0)), "vkQueueSubmit2")
        for buffer in commands
        {
            queue.busy.add(VulkanBusyCommands{buffer, queue.submitted})
        }

        // What this submission used is retired with it.
        let retirement = .retirement()
        for ref chunk in .chunks where chunk.active
        {
            chunk.active     = false
            chunk.retirement = retirement
        }

        for ref pool in .descriptorPools where pool.active
        {
            pool.active     = false
            pool.full       = true
            pool.retirement = retirement
        }

        return queue.submitted
    }

    // Waits until `queue` reaches `value`.
    mtd waitQueue(queueIndex: u32, value: u64) fail
    {
        let queue = ref .queues[queueIndex]
        if value <= queue.completed
        {
            return
        }

        with var info: VkSemaphoreWaitInfo
        {
            .semaphoreCount = 1
            .pSemaphores    = ref queue.timeline
            .pValues        = ref value
        }

        try check(.vkd.vkWaitSemaphores(.device, ref info, Swag.U64.Max), "vkWaitSemaphores")
        queue.completed = Math.max(queue.completed, value)
    }

    // Submits the work recorded outside lists and waits for every queue.
    mtd finishUploads() fail
    {
        try .flushUploads()
        try .waitQueue(0, .queues[0].submitted)
        .collect(false)
    }

    // Copies `data` into `buffer` at `offset` through staging memory, in the upload commands.
    mtd stageBuffer(buffer: VkBuffer, offset: u64, data: [..] const u8) fail
    {
        let staging = try .transient(data.count, 16)
        Memory.copy(staging.mapped, data.buffer, data.count)
        let commands = try .uploadCommands()
        var region = VkBufferCopy{srcOffset: staging.offset, dstOffset: offset, size: data.count}
        .vkd.vkCmdCopyBuffer(commands, staging.buffer, buffer, 1, ref region)
    }

    // Copies `pixels` into one level and face of `image` through staging memory, in the upload
    // commands; the subresource must be in `CopyDest`.
    mtd stageImage(image: *VulkanImage, level, face: u32, pixels: [..] const u8) fail
    {
        let staging = try .transient(pixels.count, 16)
        Memory.copy(staging.mapped, pixels.buffer, pixels.count)
        let commands = try .uploadCommands()
        with var region: VkBufferImageCopy
        {
            .bufferOffset     = staging.offset
            .imageSubresource = {aspectMask: image.aspect, mipLevel: level, baseArrayLayer: face, layerCount: 1}
            .imageExtent      = {Math.max(image.width >> level, 1), Math.max(image.height >> level, 1), 1}
        }

        .vkd.vkCmdCopyBufferToImage(commands, staging.buffer, image.image, .VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, ref region)
    }

    // Records into the upload commands the barriers that move every subresource of `image` to
    // `state`.
    mtd settleImage(image: *VulkanImage, state: ResourceState) fail
    {
        let commands = try .uploadCommands()
        var barriers: Array!{VkImageMemoryBarrier2}
        .transitionImage(ref barriers, image, 0, image.levels, 0, image.faces, state, .All, false, .Undefined)
        .emitBarriers(commands, barriers.toSlice(), [])
    }
}
