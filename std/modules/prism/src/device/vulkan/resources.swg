#global internal

using Core, Vulkan

// Size of the host-visible chunks that stage uploads and readbacks.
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
    family:        u32
    queue:         VkQueue
    timeline:      VkSemaphore
    pool:          VkCommandPool
    submitted:     u64     // Last timeline value signaled by a submission.
    completed:     u64     // Last timeline value known to be reached.
    graphics:      bool
    timestampMask: u64     // Bits of the timestamps the queue writes; zero when it writes none.
    idle:          Array!{VkCommandBuffer}        // Command buffers of `pool` ready for recording.
    busy:          Array!{VulkanBusyCommands}     // Command buffers of submissions not known complete.
    lanes:         Array!{VulkanLane}             // Pools of the lists after the first of a parallel submission.
}

// A command pool that one encoding job uses at a time, and its command buffers ready for
// recording. Lane zero is the pool of the queue itself.
struct VulkanLane
{
    pool: VkCommandPool
    idle: Array!{VkCommandBuffer}
}

// A command buffer, the lane whose pool allocated it, and the timeline value of the submission
// that runs it.
struct VulkanBusyCommands
{
    commands: VkCommandBuffer
    value:    u64
    lane:     u32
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
    lastStream: u64
}

// An image, its memory, the view over every subresource, and the state of each subresource.
//
// `faces` counts the array layers: the six faces of a cube, the layers of an array, one for a 2D
// or a 3D image. A storage image rests in `GENERAL` for both `ShaderRead` and `ShaderWrite`.
struct VulkanImage
{
    image:      VkImage
    allocation: VulkanAllocation
    view:       VkImageView
    format:     VkFormat
    aspect:     VkImageAspectFlags
    width:      u32
    height:     u32
    depth:      u32     // Slices of a 3D image, else one.
    levels:     u32
    faces:      u32
    samples:    u32
    storage:    bool
    sharedRead: bool
    concurrent: bool
    states:     Array!{ResourceState}     // By level, then face.
}

impl VulkanImage
{
    mtd describe(info: VkImageCreateInfo, aspect: VkImageAspectFlags)
        where ends .states
    {
        .format     = info.format
        .aspect     = aspect
        .width      = info.extent.width
        .height     = info.extent.height
        .depth      = info.extent.depth
        .storage    = (info.usage & .VK_IMAGE_USAGE_STORAGE_BIT) != 0
        .concurrent = info.sharingMode == .VK_SHARING_MODE_CONCURRENT
        .levels     = info.mipLevels
        .faces      = info.arrayLayers
        .samples    = cast(u32, info.samples)
        .states.resize(info.mipLevels * info.arrayLayers)
    }
}

// A texture: its image, the views texture passes draw into, by level then face, and the storage
// views of its levels.
struct VulkanTexture
{
    image:        VulkanImage
    format:       TextureFormat
    dimension:    TextureDimension
    renderable:   bool
    passViews:    Array!{VkImageView}
    storageViews: Array!{VkImageView}
    prepared:     bool
    lastStream:   u64
    live:         bool
}

// A heap: one dedicated allocation that placed buffers or images share.
struct VulkanHeap
{
    allocation: VulkanAllocation
    typeIndex:  u32
    kind:       HeapKind
    live:       bool
}

// The image a texture or one image of a target creates: its creation info, view type and aspect.
struct VulkanImageInfo
{
    info:     VkImageCreateInfo
    viewType: VkImageViewType
    aspect:   VkImageAspectFlags
}

// Where a placed resource binds: a range of a heap.
struct VulkanPlacement
{
    heap:   maybe *const VulkanHeap
    offset: u64
}

// A target: the color images passes resolve to, the multisampled images they draw into when it
// has several samples, and the depth image.
struct VulkanTarget
{
    desc:    TargetDesc
    colors:  [MaxColorImages] VulkanImage
    msaa:    [MaxColorImages] VulkanImage
    depth:   VulkanImage
    samples: u32     // Texture table index of multisampled color image zero, which a custom resolve reads; zero without one.
    live:    bool
}

// An acceleration structure: the buffer that holds it, the scratch memory of its builds, and what
// its builds read.
struct VulkanStructure
{
    structure:         VkAccelerationStructureKHR
    buffer:            VkBuffer
    allocation:        VulkanAllocation
    scratch:           VkBuffer
    scratchAllocation: VulkanAllocation
    scratchAddress:    u64
    address:           u64
    storageSize:       u64
    level:             AccelerationLevel
    geometries:        Array!{AccelerationGeometry}
    instanceBuffer:    BufferHandle
    instanceOffset:    u64
    maxInstances:      u32
    flags:             VkBuildAccelerationStructureFlagsKHR
    allowUpdate:       bool
    concurrent:        bool
    built:             bool
    state:             ResourceState
    live:              bool
}

// A graphics pipeline compiled for the formats of one kind of pass.
struct VulkanVariant
{
    colors:   VulkanPassFormats
    samples:  u32
    depth:    bool
    pipeline: VkPipeline
}

// The color formats of a pass: none for a depth pass.
struct VulkanPassFormats
{
    formats: [MaxColorImages] VkFormat
    count:   u32
}

impl VulkanPassFormats
{
    // Returns the formats of one color image, or of none for `VK_FORMAT_UNDEFINED`.
    func one(format: VkFormat)->VulkanPassFormats
    {
        var result: VulkanPassFormats
        if format != .VK_FORMAT_UNDEFINED
        {
            result.formats[0] = format
            result.count      = 1
        }

        return result
    }

    mtd const opEquals(other: VulkanPassFormats)->bool
    {
        if .count != other.count
        {
            return false
        }

        for index in .count where .formats[index] != other.formats[index]
        {
            return false
        }

        return true
    }
}

// Names of the entry points of the stages of a graphics pipeline, `main` for a text, whose variants are made later.
struct VulkanEntryPoints
{
    vertex, fragment, task, mesh: String
}

// A pipeline: its shader modules, its layout, and the variants compiled from them.
struct VulkanPipeline
{
    name:             String     // Debug name shared by the attachment variants.
    live:             bool
    cookError:        Swag.Error     // Failure of a pipeline requested asynchronously.
    stageError:       bool           // Only shader preparation failed, before any device call.
    compute:          bool
    vertex:           VkShaderModule
    fragment:         VkShaderModule
    task:             VkShaderModule        // Task stage of a mesh pipeline, or none.
    mesh:             VkShaderModule        // Mesh stage of a mesh pipeline, which then has no vertex stage.
    entries:          VulkanEntryPoints     // Names of the functions that the stages start with.
    layout:           VkPipelineLayout      // The layout every pipeline shares; none until the pipeline is built.
    pipeline:         VkPipeline            // The compute pipeline.
    variants:         Array!{VulkanVariant}
    attributes:       Array!{VertexAttribute}
    cullMode:         CullMode
    frontFace:        FrontFace
    depthTest:        bool
    depthWrite:       bool
    depthCompare:     CompareOp
    colorWrite:       bool
    alphaToCoverage:  bool
    blend:            BlendMode
    depthBias:        f32
    slopeBias:        f32
    dynamicDepthBias: bool
    dynamicFrontFace: bool
}

// A query pool and its size.
struct VulkanQueryPool
{
    pool:       VkQueryPool
    count:      u32
    statistics: bool
    queue:      u32     // Queue index of a pipeline statistics pool.
}

// A host-visible buffer handed out in pieces: staging for uploads and readbacks.
struct VulkanChunk
{
    buffer:     VkBuffer
    allocation: VulkanAllocation
    size:       u64
    used:       u64
    active:     bool     // Whether the next submission uses it.
    retirement: VulkanRetirement
}

// Objects destroyed by the program, released once the GPU stops using them.
struct VulkanGarbage
{
    retirement:    VulkanRetirement
    afterStream:   u64
    buffer:        VkBuffer
    buffers:       Array!{VkBuffer}
    images:        Array!{VkImage}
    views:         Array!{VkImageView}
    allocations:   Array!{VulkanAllocation}
    structure:     VkAccelerationStructureKHR
    sampler:       VkSampler
    pipelines:     Array!{VkPipeline}
    modules:       [4] VkShaderModule
    queryPool:     VkQueryPool
    tableKind:     u32     // One more than the table of a released descriptor index.
    tableIndex:    u32
    preparedImage: bool
    afterUploads:  bool     // Released while upload commands that may use it were recorded: retires once they are submitted.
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
    case .R8:           return .VK_FORMAT_R8_UNORM
    case .R16Float:     return .VK_FORMAT_R16_SFLOAT
    case .R32Float:     return .VK_FORMAT_R32_SFLOAT
    case .Rg32Float:    return .VK_FORMAT_R32G32_SFLOAT
    case .R32Uint:      return .VK_FORMAT_R32_UINT
    case .Rg32Uint:     return .VK_FORMAT_R32G32_UINT
    case .Rg11B10Float: return .VK_FORMAT_B10G11R11_UFLOAT_PACK32
    case .Rgb10A2:      return .VK_FORMAT_A2B10G10R10_UNORM_PACK32
    case .Bc1:          return .VK_FORMAT_BC1_RGBA_UNORM_BLOCK
    case .Bc1Srgb:      return .VK_FORMAT_BC1_RGBA_SRGB_BLOCK
    case .Bc2:          return .VK_FORMAT_BC2_UNORM_BLOCK
    case .Bc2Srgb:      return .VK_FORMAT_BC2_SRGB_BLOCK
    case .Bc3:          return .VK_FORMAT_BC3_UNORM_BLOCK
    case .Bc3Srgb:      return .VK_FORMAT_BC3_SRGB_BLOCK
    case .Bc4:          return .VK_FORMAT_BC4_UNORM_BLOCK
    case .Bc5:          return .VK_FORMAT_BC5_UNORM_BLOCK
    case .Bc6hUfloat:   return .VK_FORMAT_BC6H_UFLOAT_BLOCK
    case .Bc6hSfloat:   return .VK_FORMAT_BC6H_SFLOAT_BLOCK
    case .Bc7:          return .VK_FORMAT_BC7_UNORM_BLOCK
    case .Bc7Srgb:      return .VK_FORMAT_BC7_SRGB_BLOCK
    case .Astc4x4:      return .VK_FORMAT_ASTC_4x4_UNORM_BLOCK
    case .Astc4x4Srgb:  return .VK_FORMAT_ASTC_4x4_SRGB_BLOCK
    case .Etc2Rgb:      return .VK_FORMAT_ETC2_R8G8B8_UNORM_BLOCK
    case .Etc2RgbSrgb:  return .VK_FORMAT_ETC2_R8G8B8_SRGB_BLOCK
    case .Etc2Rgba:     return .VK_FORMAT_ETC2_R8G8B8A8_UNORM_BLOCK
    case .Etc2RgbaSrgb: return .VK_FORMAT_ETC2_R8G8B8A8_SRGB_BLOCK
    }
}

// Converts an unsigned float of `mantissaBits` bits of mantissa and five bits of exponent, as
// packed in `B10G11R11_UFLOAT`, to a float.
func smallFloatToFloat(bits: u32, mantissaBits: u32)->f32
{
    let exponent = (bits >> mantissaBits) & 0x1F
    let mantissa = bits & ((1_u32 << mantissaBits) - 1)
    var result: u32
    if exponent == 0x1F
    {
        result = 0x7F800000 | (mantissa << (23 - mantissaBits))
    }
    else if exponent
    {
        result = ((exponent + 112) << 23) | (mantissa << (23 - mantissaBits))
    }
    else if mantissa
    {
        // A subnormal value: mantissa times two to the power of -14 - mantissaBits.
        return cast(f32, mantissa) / cast(f32, 1_u32 << (14 + mantissaBits))
    }

    return deref cast(*f32, ref result)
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
            shift    += 1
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

    case .Depth32Float, .R32Float:

        // Depth goes to red, as for the other formats without green, blue and alpha.
        result[0] = cast([*] const f32, bytes)[texel]

    case .R8:
        result[0] = cast(f32, bytes[texel]) / 255

    case .R16Float:
        result[0] = halfToFloat(cast([*] const u16, bytes)[texel])

    case .Rg32Float:
        let floats = cast([*] const f32, bytes)
        result[0] = floats[texel * 2]
        result[1] = floats[texel * 2 + 1]

    case .R32Uint:

        // Integers read as their value, not normalized.
        result[0] = cast(f32, cast([*] const u32, bytes)[texel])

    case .Rg32Uint:
        let words = cast([*] const u32, bytes)
        result[0] = cast(f32, words[texel * 2])
        result[1] = cast(f32, words[texel * 2 + 1])

    case .Rg11B10Float:
        let packed = cast([*] const u32, bytes)[texel]
        result[0] = smallFloatToFloat(packed & 0x7FF, 6)
        result[1] = smallFloatToFloat((packed >> 11) & 0x7FF, 6)
        result[2] = smallFloatToFloat(packed >> 22, 5)

    case .Rgb10A2:
        let packed = cast([*] const u32, bytes)[texel]
        result[0] = cast(f32, packed & 0x3FF) / 1023
        result[1] = cast(f32, (packed >> 10) & 0x3FF) / 1023
        result[2] = cast(f32, (packed >> 20) & 0x3FF) / 1023
        result[3] = cast(f32, packed >> 30) / 3

    // Block formats are never read back: readTexture fails before reading them.
    case .Bc1, .Bc1Srgb, .Bc2, .Bc2Srgb, .Bc3, .Bc3Srgb, .Bc4, .Bc5, .Bc6hUfloat, .Bc6hSfloat,
         .Bc7, .Bc7Srgb, .Astc4x4, .Astc4x4Srgb, .Etc2Rgb, .Etc2RgbSrgb, .Etc2Rgba, .Etc2RgbaSrgb:
        break
    }

    return result
}

impl VulkanDevice
{
    // Returns a free slot of `table`, growing it, and the handle id naming that slot.
    func allocate!{T}(table: *Array!{T}, isFree: func(*const T)->bool)->u32
        where ends table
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

    mtd heap(handle: HeapHandle, kind: HeapKind)->*VulkanHeap fail
    {
        if not handle.id or
           handle.id > .heaps.count or
           not .heaps[handle.id - 1].live or
           .heaps[handle.id - 1].kind != kind
        {
            fail Errors.BadParameterError{"the heap handle names no heap of this kind on this device"}
        }

        return ref .heaps[handle.id - 1]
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

    // Returns the sampler of `handle`.
    mtd sampler(handle: SamplerHandle)->VkSampler fail
    {
        if not handle.id or
           handle.id > .samplers.count or
           .samplers[handle.id - 1] == cast(VkSampler, 0)
        {
            fail Errors.BadParameterError{"the sampler handle names no sampler of this device"}
        }

        return .samplers[handle.id - 1]
    }

    mtd queryPool(handle: QueryPoolHandle)->*VulkanQueryPool fail
    {
        if not handle.id or
           handle.id > .queryPools.count or
           .queryPools[handle.id - 1].pool == cast(VkQueryPool, 0)
        {
            fail Errors.BadParameterError{"the query pool handle names no query pool of this device"}
        }

        return ref .queryPools[handle.id - 1]
    }

    // Returns the texture of `view` and the size of its level, checking the level, the face and
    // the layer.
    mtd textureView(view: TextureView)->(*VulkanTexture, u32, u32) fail
    {
        let texture = try .texture(view.texture)
        let image   = ref texture.image
        var valid   = view.level < image.levels
        switch texture.dimension
        {
        case .Cube:      valid = valid and view.face < 6 and view.layer == 0
        case .Array2D:   valid = valid and view.face == 0 and view.layer < image.faces
        case .Texture3D: valid = valid and view.face == 0 and view.layer < Math.max(image.depth >> view.level, 1)
        default:         valid = valid and view.face == 0 and view.layer == 0
        }

        if not valid
        {
            fail Errors.BadParameterError{"the texture view names a level, a face or a layer the texture does not have"}
        }

        return (texture, Math.max(image.width >> view.level, 1), Math.max(image.height >> view.level, 1))
    }

    // Returns the memory range `requirements` takes at `placement`, or fails when it does not fit
    // the heap, its memory type or its alignment.
    mtd const placedRange(placement: VulkanPlacement, requirements: VkMemoryRequirements)->VulkanAllocation fail
    {
        let heap      = unwrap placement.heap
        let alignment = Math.max(requirements.alignment, 1)
        if (requirements.memoryTypeBits & (1_u32 << heap.typeIndex)) == 0 or
           placement.offset % alignment != 0 or
           placement.offset + requirements.size > heap.allocation.size
        {
            fail Errors.BadParameterError{"a placed resource does not fit its heap: its memory type, its alignment or its range"}
        }

        return VulkanAllocation{memory: heap.allocation.memory, offset: placement.offset, size: requirements.size, placed: true}
    }

    // Creates an image with its memory and its full view; every subresource starts `Undefined`.
    //
    // With a heap in `placement`, the image binds to the heap's memory from its offset instead of
    // memory of its own.
    mtd createImage(info: VkImageCreateInfo, viewType: VkImageViewType, aspect: VkImageAspectFlags, sharedColor: bool = false, placement: VulkanPlacement = {}, concurrentRead: bool = false)->VulkanImage fail
    {
        var result: VulkanImage
        defer #fail .destroyImage(ref result)
        var createInfo = info
        let families   = .graphicsComputeFamilies()
        if concurrentRead and families[0] != families[1]
        {
            createInfo.sharingMode           = .VK_SHARING_MODE_CONCURRENT
            createInfo.queueFamilyIndexCount = 2
            createInfo.pQueueFamilyIndices   = ref families[0]
        }

        var external = VkExternalMemoryImageCreateInfo{handleTypes: ExternalMemoryType}
        if sharedColor
        {
            try .checkExternalImage(info)
            createInfo.pNext = ref external
        }

        try check(.vkd.vkCreateImage(.device, ref createInfo, null, ref result.image), "vkCreateImage")
        var requirements: VkMemoryRequirements
        .vkd.vkGetImageMemoryRequirements(.device, result.image, ref requirements)
        if placement.heap
        {
            result.allocation = try .placedRange(placement, requirements)
        }
        else
        {
            result.allocation = sharedColor ?
                                try .allocateExternalImage(result.image, requirements) :
                                try .memory.allocate(requirements, .Device, false)
        }

        try check(.vkd.vkBindImageMemory(.device, result.image, result.allocation.memory, result.allocation.offset), "vkBindImageMemory")

        result.describe(createInfo, aspect)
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

    // Retires an image that may already be named by a recorded upload.
    mtd retireImage(image: *VulkanImage)
    {
        var garbage: VulkanGarbage
        garbage.images.add(image.image)
        garbage.views.add(image.view)
        garbage.allocations.add(image.allocation)
        .discardLater(#move garbage)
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

    // A failed timeline query leaves its output undefined. Never recycle storage from it.
    mtd sampleTimeline(index: u32)->u64
    {
        let queue  = ref .queues[index]
        var value: u64
        let status = .vkd.vkGetSemaphoreCounterValue(.device, queue.timeline, ref value)
        if status != .VK_SUCCESS
        {
            .observeStatus(status, "vkGetSemaphoreCounterValue", index, queue.submitted)
            return queue.completed
        }

        // A queue timeline can only advance to a value signaled by one of our submissions.
        // A device about to report loss can return a larger value even with VK_SUCCESS.
        if value > queue.submitted
        {
            return queue.completed
        }

        Swag.atomicStore(ref queue.completed, value)
        return value
    }

    // Returns whether every queue has completed the values of `retirement`.
    mtd isRetired(retirement: VulkanRetirement, refresh: bool = true)->bool
    {
        for ref queue, index in .queues where retirement.values[index] > queue.completed
        {
            if not refresh
            {
                return false
            }

            let value = .sampleTimeline(cast(u32, index))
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
        item.retirement   = .retirement()
        item.afterUploads = .uploads != cast(VkCommandBuffer, 0)
        for allocation in item.allocations where not allocation.placed
        {
            .counters.retiringBytes += allocation.size
        }

        .garbage.add(#move item)
    }

    // Destroys the garbage the GPU no longer uses, every item when `all`; recycles command
    // buffers, chunks and descriptor pools likewise.
    mtd collect(all: bool)
    {
        // Share one timeline sample per queue across all objects considered during collection.
        for ref queue, index in .queues
        {
            let value = .sampleTimeline(cast(u32, index))
            var busy  = 0_u64
            while busy < queue.busy.count
            {
                if queue.busy[busy].value > value
                {
                    busy += 1
                    continue
                }

                .recycle(queue, queue.busy[busy].commands, queue.busy[busy].lane)
                queue.busy.removeAt(busy)
            }
        }

        .collectImageRetirements(all)
        .collectStreamTransfers()
        .collectRetiredProxyRecordings(all)
        var index = 0_u64
        while index < .garbage.count
        {
            if not all and
               (.garbage[index].afterUploads or
                not .streamDone(.garbage[index].afterStream) or
                not .isRetired(.garbage[index].retirement, false))
            {
                index += 1
                continue
            }

            if not all and .garbage[index].preparedImage
            {
                if .imageRetirements.count >= PendingImageLimit
                {
                    index += 1
                    continue
                }

                .retireStreamedImage(ref .garbage[index])
            }
            else
            {
                .destroyGarbage(ref .garbage[index])
            }

            .garbage.removeAt(index)
        }

        for ref chunk in .chunks where not chunk.active and chunk.used and .isRetired(chunk.retirement, false)
        {
            chunk.used = 0
        }
    }

    mtd destroyGarbage(garbage: *VulkanGarbage)
    {
        .destroyGarbageObjects(garbage)
        .reclaimGarbage(garbage)
    }

    mtd destroyGarbageObjects(garbage: *const VulkanGarbage)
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

        if garbage.structure != cast(VkAccelerationStructureKHR, 0)
        {
            .vkd.vkDestroyAccelerationStructureKHR!(.device, garbage.structure, null)
        }

        for buffer in garbage.buffers
        {
            .vkd.vkDestroyBuffer(.device, buffer, null)
        }

        .vkd.vkDestroyBuffer(.device, garbage.buffer, null)
        .vkd.vkDestroySampler(.device, garbage.sampler, null)
        .vkd.vkDestroyQueryPool(.device, garbage.queryPool, null)
    }

    mtd reclaimGarbage(garbage: *const VulkanGarbage)
    {
        for allocation in garbage.allocations where not allocation.placed
        {
            .counters.retiringBytes -= allocation.size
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

        let preferred = Math.min(VulkanChunkSize, .memory.available())
        var chunk     = try .createChunk(Math.max(preferred, size))
        chunk.used   = size
        chunk.active = true
        .chunks.add(chunk)
        return {chunk.buffer, 0, unwrap chunk.allocation.mapped}
    }

    // Creates a host-visible buffer for transfers, uniforms and indirect arguments.
    mtd createChunk(size: u64)->VulkanChunk fail
    {
        let usage = VkBufferUsageFlagBits.VK_BUFFER_USAGE_TRANSFER_SRC_BIT |
                    .VK_BUFFER_USAGE_TRANSFER_DST_BIT |
                    .VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT
        let raw = try .createRawBuffer(size, usage, .Upload)
        return {buffer: raw.buffer, allocation: raw.allocation, size: size}
    }

    // Reclaims completed resources before admitting new streamed uploads. An idle staging
    // buffer may be released after a denial, so a large earlier transfer cannot pin the pool.
    mtd beginStreamingUploads()
    {
        .collectImagePreparations(false)
        if .memory.budget
        {
            .collect(false)
            if .lastStreamingDenials != .memory.budgetDenials
            {
                .lastStreamingDenials = .memory.budgetDenials
                .trimStreamStaging()
                var index = 0_u64
                while index < .chunks.count
                {
                    let chunk = ref .chunks[index]
                    if chunk.active or chunk.used
                    {
                        index += 1
                        continue
                    }

                    .vkd.vkDestroyBuffer(.device, chunk.buffer, null)
                    .memory.free(chunk.allocation)
                    .chunks.removeAt(index)
                }
            }
        }
        else
        {
            .collectStreamTransfers()
            .collectRetiredProxyRecordings(false)
        }

        .memory.streaming = true
    }

    mtd endStreamingUploads()
    {
        .memory.streaming = false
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

    // Creates the command pools of the lanes of `queue` below `count` that do not exist yet. Lane
    // zero is the queue's own pool.
    mtd createLanes(queue: *VulkanQueue, count: u32) fail
        where ends queue.lanes
    {
        while count > queue.lanes.count + 1
        {
            var poolInfo = VkCommandPoolCreateInfo{flags: .VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT, queueFamilyIndex: queue.family}
            var pool: VkCommandPool
            try check(.vkd.vkCreateCommandPool(.device, ref poolInfo, null, ref pool), "vkCreateCommandPool")
            queue.lanes.add(VulkanLane{pool: pool})
        }
    }

    // Returns a command buffer of `queue` from the pool of `lane`, begun for one submission. The
    // pool of a lane is created on first use; jobs that begin buffers of distinct lanes at the
    // same time find their pools created by [[VulkanDevice.createLanes]].
    mtd beginCommands(queue: *VulkanQueue, lane: u32 = 0)->VkCommandBuffer fail
    {
        try .createLanes(queue, lane + 1)
        let idle = lane ? ref queue.lanes[lane - 1].idle : ref queue.idle
        let pool = lane ? queue.lanes[lane - 1].pool : queue.pool
        var result: VkCommandBuffer
        if idle.count
        {
            result = idle.popBack()
            try check(.vkd.vkResetCommandBuffer(result, cast(VkCommandBufferResetFlags, 0)), "vkResetCommandBuffer")
        }
        else
        {
            var info = VkCommandBufferAllocateInfo{commandPool: pool, level: .VK_COMMAND_BUFFER_LEVEL_PRIMARY, commandBufferCount: 1}
            try check(.vkd.vkAllocateCommandBuffers(.device, ref info, ref result), "vkAllocateCommandBuffers")
        }

        var begin = VkCommandBufferBeginInfo{flags: .VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT}
        try check(.vkd.vkBeginCommandBuffer(result, ref begin), "vkBeginCommandBuffer")
        return result
    }

    // Returns a command buffer of `queue` to the buffers of `lane` ready for recording.
    mtd recycle(queue: *VulkanQueue, commands: VkCommandBuffer, lane: u32)
        where ends queue.idle
    {
        if lane
        {
            queue.lanes[lane - 1].idle.add(commands)
        }
        else
        {
            queue.idle.add(commands)
        }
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
        .uploadsSubmitted = try .submitCommands(0, [commands], [])

        // What was released while the uploads were recorded retires with them.
        let retirement = .retirement()
        for ref item in .garbage where item.afterUploads
        {
            item.retirement   = retirement
            item.afterUploads = false
        }
    }

    // Submits command buffers to a queue after its waits, and signals its next timeline value.
    mtd submitCommands(queueIndex: u32, commands: [..] const VkCommandBuffer, waits: [..] const SubmitTicket, lanes: [..] const u32 = [], waitBinary: VkSemaphore = cast(VkSemaphore, 0), signalBinary: VkSemaphore = cast(VkSemaphore, 0), lists: [..] const (*const CommandList) = [], operation: string = "transfer")->u64 fail
    {
        let queue = ref .queues[queueIndex]
        var buffers: Array!{VkCommandBufferSubmitInfo}
        buffers.reserve(commands.count)
        for buffer, index in commands
        {
            // Every submission ends with its writes visible to the host, for readbacks. The barrier
            // waits for every earlier command of the queue, so the last buffer alone records it,
            // and nothing comes between the parts of a pass split over several buffers.
            if index + 1 == commands.count
            {
                with var toHost: VkMemoryBarrier2
                {
                    .srcStageMask  = .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT
                    .srcAccessMask = .VK_ACCESS_2_MEMORY_WRITE_BIT
                    .dstStageMask  = .VK_PIPELINE_STAGE_2_HOST_BIT
                    .dstAccessMask = .VK_ACCESS_2_HOST_READ_BIT
                }

                var dependency = VkDependencyInfo{memoryBarrierCount: 1, pMemoryBarriers: ref toHost}
                .vkd.vkCmdPipelineBarrier2(buffer, ref dependency)
            }

            try check(.vkd.vkEndCommandBuffer(buffer), "vkEndCommandBuffer")
            buffers.add(VkCommandBufferSubmitInfo{commandBuffer: buffer})
        }

        var required: [3] u64
        for wait in waits where wait.value
        {
            let index = .kindQueue[cast(u32, wait.queue)]
            if index != queueIndex
            {
                required[index] = Math.max(required[index], wait.value)
            }
        }

        // The barriers of the uploads order them on the graphics queue alone.
        if queueIndex
        {
            required[0] = Math.max(required[0], .uploadsSubmitted)
        }

        var waitInfos: Array!{VkSemaphoreSubmitInfo}
        waitInfos.reserve(4)
        for value, waited in required where value
        {
            waitInfos.add(VkSemaphoreSubmitInfo{semaphore: .queues[waited].timeline, value: value, stageMask: .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT})
        }

        if waitBinary != cast(VkSemaphore, 0)
        {
            waitInfos.add(VkSemaphoreSubmitInfo{semaphore: waitBinary, stageMask: .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT})
        }

        let submitted = queue.submitted + 1
        scope
        {
            Sync.scopedLock(ref .submitLock)
            if not .streamFailure.isEmpty()
            {
                fail Swag.SystemError{Errors.mkString(.streamFailure)}
            }

            // The transfer batch ends with a memory barrier on the graphics queue.
            if queueIndex and .streamSubmitted
            {
                waitInfos.add(VkSemaphoreSubmitInfo{semaphore: .streamTimeline, value: .streamSubmitted,
                                                    stageMask: .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT})
            }

            let signals: [2] VkSemaphoreSubmitInfo = [
                {semaphore: queue.timeline, value: submitted, stageMask: .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT},
                {semaphore: signalBinary, stageMask: .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT}]
            with var info: VkSubmitInfo2
            {
                .waitSemaphoreInfoCount   = cast(u32, waitInfos.count)
                .pWaitSemaphoreInfos      = waitInfos.buffer
                .commandBufferInfoCount   = cast(u32, buffers.count)
                .pCommandBufferInfos      = buffers.buffer
                .signalSemaphoreInfoCount = signalBinary == cast(VkSemaphore, 0) ? 1 : 2
                .pSignalSemaphoreInfos    = ref signals[0]
            }

            let status = .vkd.vkQueueSubmit2(queue.queue, 1, ref info, cast(VkFence, 0))
            if status == .VK_ERROR_DEVICE_LOST
            {
                .flightLog.record(queueIndex, submitted, lists, operation)
                .reportLoss("vkQueueSubmit2 (attempted submission)", queueIndex, submitted)
            }

            try check(status, "vkQueueSubmit2")
            .flightLog.record(queueIndex, submitted, lists, operation)
            queue.submitted = submitted
        }

        for buffer, index in commands
        {
            queue.busy.add(VulkanBusyCommands{buffer, submitted, index < lanes.count ? lanes[index] : 0})
        }

        // What this submission used is retired with it.
        let retirement = .retirement()
        for ref chunk in .chunks where chunk.active
        {
            chunk.active     = false
            chunk.retirement = retirement
        }

        return submitted
    }

    // Waits until `queue` reaches `value`.
    mtd waitQueue(queueIndex: u32, value: u64) fail
    {
        discard try .waitQueueFor(queueIndex, value, Swag.U64.Max)
    }

    mtd waitQueueFor(queueIndex: u32, value, timeoutNs: u64)->bool fail
    {
        let queue = ref .queues[queueIndex]
        if value <= queue.completed
        {
            return true
        }

        with var info: VkSemaphoreWaitInfo
        {
            .semaphoreCount = 1
            .pSemaphores    = ref queue.timeline
            .pValues        = ref value
        }

        let status = .vkd.vkWaitSemaphores(.device, ref info, timeoutNs)
        if status == .VK_TIMEOUT
        {
            return false
        }

        .observeStatus(status, "vkWaitSemaphores", queueIndex, value)
        try check(status, "vkWaitSemaphores")
        Swag.atomicStore(ref queue.completed, Math.max(queue.completed, value))
        return true
    }

    // Waits on the graphics timeline from a frame notifier. The device owner checks
    // completion and handles errors, so this call never reads or changes queue bookkeeping.
    mtd waitFrameSignal(value: u64)->VkResult
    {
        let timeline = ref .queues[0].timeline
        with var info: VkSemaphoreWaitInfo
        {
            .semaphoreCount = 1
            .pSemaphores    = timeline
            .pValues        = ref value
        }

        return .vkd.vkWaitSemaphores(.device, ref info, 50_000_000)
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
        var region   = VkBufferCopy{srcOffset: staging.offset, dstOffset: offset, size: data.count}
        .vkd.vkCmdCopyBuffer(commands, staging.buffer, buffer, 1, ref region)
    }

    // Copies `pixels` into one level and face of `image` through staging memory, in the upload
    // commands, from slice `z` of a 3D image over `slices` slices; the subresource must be in
    // `CopyDest`.
    mtd stageImage(image: *VulkanImage, level, face: u32, pixels: [..] const u8, z: u32 = 0, slices: u32 = 1) fail
    {
        let staging = try .transient(pixels.count, 16)
        Memory.copy(staging.mapped, pixels.buffer, pixels.count)
        .copyStagedImage(try .uploadCommands(), image, level, face, staging, z, slices)
    }

    mtd copyStagedImage(commands: VkCommandBuffer, image: *VulkanImage, level, face: u32, staging: VulkanStaging, z: u32 = 0, slices: u32 = 1)
    {
        with var region: VkBufferImageCopy
        {
            .bufferOffset     = staging.offset
            .imageSubresource = {aspectMask: image.aspect, mipLevel: level, baseArrayLayer: face, layerCount: 1}
            .imageOffset      = {0, 0, cast(s32, z)}
            .imageExtent      = {Math.max(image.width >> level, 1), Math.max(image.height >> level, 1), slices}
        }

        .vkd.vkCmdCopyBufferToImage(commands, staging.buffer, image.image, .VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, ref region)
    }

    // Clear the whole color atlas in the upload stream before its first sampled read.
    mtd createClearedColorTexture(desc: TextureDesc)->TextureHandle fail
        where ends .textures
    {
        let texture = try .textureInfo(desc)
        var image   = try .createImage(texture.info, texture.viewType, texture.aspect)
        defer #fail .retireImage(ref image)

        try .settleImage(ref image, .CopyDest)
        let commands = try .uploadCommands()
        let clear    = VkClearColorValue{}
        let range    = VkImageSubresourceRange{aspectMask: image.aspect, levelCount: image.levels, layerCount: image.faces}
        .vkd.vkCmdClearColorImage(commands, image.image, .VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, ref clear, 1, ref range)
        try .settleImage(ref image, .ShaderRead)
        return .addTexture(image, desc)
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

// Returns the array layer of an image that `view` names: its face for a cube, its layer for an
// array, zero otherwise.
func arrayLayer(dimension: TextureDimension, view: TextureView)->u32 => dimension == .Array2D ? view.layer : view.face

// Returns the slice of a 3D image that `view` names, zero for any other dimension.
func sliceOf(dimension: TextureDimension, view: TextureView)->u32 => dimension == .Texture3D ? view.layer : 0
