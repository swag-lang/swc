#global internal

using Core, Vulkan

// Size of the host-visible chunks that stage uploads and readbacks.
const VulkanChunkSize = 4_u64 * 1024 * 1024

// Quiet time after which a larger chunk, made for one transfer, is released. A transfer of the
// same size within it takes the chunk again.
const VulkanChunkIdleMs = 1000_u64

// Commands of a list too short for the memory of its command buffer to matter.
const LightCommands = 256_u64

// Submissions of a queue without a command buffer after which it gives its memory back.
const IdleCommandSubmissions = 128_u64
const BufferUploadAlignment = 16_u64

// A waiter on one queue checks for loss reported by work on any queue.
const DeviceLossPollNs = 50_000_000_u64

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
    idle:          Array!{VulkanIdleCommands}     // Command buffers of `pool` ready for recording.
    busy:          Array!{VulkanBusyCommands}     // Command buffers of submissions not known complete.
    lanes:         Array!{VulkanLane}             // Pools of the lists after the first of a parallel submission.
    trimmed:       u64                            // Last submission after which `trimCommands` ran.
}

// A command pool that one encoding job uses at a time, and its command buffers ready for
// recording. Lane zero is the pool of the queue itself.
struct VulkanLane
{
    pool: VkCommandPool
    idle: Array!{VulkanIdleCommands}
}

// A command buffer ready for recording. A driver keeps the memory of the longest list a buffer
// held through its resets, so `weight` tells what the buffer holds.
struct VulkanIdleCommands
{
    commands: VkCommandBuffer
    weight:   u64     // Commands of the longest list recorded since the buffer last released its memory.
    value:    u64     // Timeline value of the last submission that ran it.
}

// Returns the buffer of `idle` to record a list of `count` commands into: the lightest that held
// as many, or else the heaviest, so that short lists do not all grow buffers to the longest one.
// `idle` holds at least one buffer.
func idleCommandsFor(idle: [..] const VulkanIdleCommands, count: u64)->u64
{
    var result = 0_u64
    for candidate, index in idle
    {
        let best = idle[result].weight
        if best >= count ? candidate.weight >= count and candidate.weight < best : candidate.weight > best
        {
            result = index
        }
    }

    return result
}

// Reports whether a buffer that held `weight` commands gives its memory back before it records
// `count` of them: keeping it saves an allocation, but not at several times what the list needs.
func outgrowsCommands(weight, count: u64)->bool => weight > Math.max(LightCommands, count * 4)

// A command buffer, the lane whose pool allocated it, and the timeline value of the submission
// that runs it.
struct VulkanBusyCommands
{
    commands: VkCommandBuffer
    value:    u64
    lane:     u32
    weight:   u64     // Commands of the longest list it holds the memory of.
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
    handleId:   u64
    buffer:     VkBuffer
    allocation: VulkanAllocation
    size:       u64
    usage:      BufferUsage
    kind:       MemoryKind
    address:    u64
    state:      ResourceState
    live:       bool
    lastStream: u64
    streamFirst: u64
    streamEnd:   u64
}

impl VulkanBuffer
{
    // Covers accesses since this buffer's most recent barrier in the batch. Adjacent
    // page writes extend the span without a barrier. Gaps within it stay conservative.
    mtd streamAccess(sequence, offset, size: u64)->bool
    {
        let sameBatch = .lastStream == sequence
        let end = offset + size
        let overlaps = sameBatch and offset < .streamEnd and .streamFirst < end
        if not sameBatch or overlaps
        {
            .streamFirst = offset
            .streamEnd   = end
        }
        else
        {
            .streamFirst = Math.min(.streamFirst, offset)
            .streamEnd   = Math.max(.streamEnd, end)
        }

        .lastStream = sequence
        return overlaps
    }
}

// An image, its memory, the view over every subresource, and the state of each subresource.
//
// `faces` counts the array layers: the six faces of a cube, the layers of an array, one for a 2D
// or a 3D image. A storage image rests in `GENERAL` for both `ShaderRead` and `ShaderWrite`.
struct VulkanImage
{
    image:           VkImage
    allocation:      VulkanAllocation
    view:            VkImageView
    format:          VkFormat
    aspect:          VkImageAspectFlags
    width:           u32
    height:          u32
    depth:           u32     // Slices of a 3D image, else one.
    levels:          u32
    faces:           u32
    samples:         u32
    storage:         bool
    sharedRead:      bool
    presentExternal: bool     // A Win32 composition image returns to external ownership in GENERAL.
    concurrent:      bool
    states:          Array!{ResourceState}     // By level, then face.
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
    handleId:     u64
    image:        VulkanImage
    format:       TextureFormat
    dimension:    TextureDimension
    renderable:   bool
    windowOwned:  bool     // The swapchain owns the image and the window owns its render view.
    passViews:    Array!{VkImageView}
    storageViews: Array!{VkImageView}
    layerViews:   u32        // Live descriptor-owned layer ranges of this texture.
    prepared:     bool
    lastStream:   u64
    live:         bool
}

// An exact storage image view, owned by a descriptor or retired with the texture.
struct VulkanStorageDescriptorView
{
    texture: TextureHandle
    view:    VkImageView
}

// A heap: one dedicated allocation that placed buffers or images share.
struct VulkanHeap
{
    handleId:   u64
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

// Image format limits for the usage combinations created by a color target.
struct VulkanTargetFormatLimits
{
    attachment:        VkImageFormatProperties
    sampledAttachment: VkImageFormatProperties
    resolved:          VkImageFormatProperties
    sampledResolved:   VkImageFormatProperties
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
    handleId:u64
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
    handleId:          u64
    structure:         VkAccelerationStructureKHR
    buffer:            VkBuffer
    allocation:        VulkanAllocation
    scratch:           VulkanBuildScratch
    scratchBytes:      u64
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

// Most pipelines never fail to cook. Allocate the retained error owner only on failure, while
// preserving independent ownership on a copy and moving it with a pipeline or cook result.
struct VulkanCookError
{
    owner: maybe *Swag.Error = null
}

impl VulkanCookError
{
    mtd opDrop()
    {
        let previous = .owner
        .owner = null
        Memory.delete(previous)
    }

    mtd opPostCopy()
    {
        if let source = .owner
        {
            let copy = Memory.new!{Swag.Error}()
            deref copy = deref source
            .owner = copy
        }
    }

    mtd capture(error: maybe any)
    {
        var next: maybe *Swag.Error
        if error
        {
            next = Memory.new!{Swag.Error}()
            next.capture(error)
        }
        let previous = .owner
        .owner = next
        Memory.delete(previous)
    }

    mtd const isEmpty()->bool => not .owner or .owner.isEmpty()

    // The returned view borrows the owner and expires when it is replaced or dropped.
    mtd const value()->maybe any
    {
        if let owner = .owner
        {
            return owner.value()
        }
        return null
    }

    mtd const raise() fail
    {
        if let owner = .owner
        {
            try owner.raise()
        }
    }
}

// A pipeline: its shader modules, its layout, and the variants compiled from them.
struct VulkanPipeline
{
    handleId:         u64
    name:             String     // Debug name shared by the attachment variants.
    live:             bool
    cookError:        VulkanCookError     // Failure of a pipeline requested asynchronously.
    stageError:       bool           // Only shader preparation failed, before any device call.
    compute:          bool
    vertex:           VkShaderModule
    fragment:         VkShaderModule
    task:             VkShaderModule        // Task stage of a mesh pipeline, or none.
    mesh:             VkShaderModule        // Mesh stage of a mesh pipeline, which then has no vertex stage.
    stages:           u64                   // Hash of the code of its stages.
    entries:          VulkanEntryPoints     // Names of the functions that the stages start with.
    layout:           VkPipelineLayout      // The layout every pipeline shares; none until the pipeline is built.
    pipeline:         VkPipeline            // The compute pipeline.
    variants:         Array!{VulkanVariant}
    prepared:         maybe *VulkanPreparedPipeline     // The request it was prepared for, owned here, which takes it back once released.
    prebuiltVariant:  VulkanVariant         // First ready variant, fixed before this pipeline is published.
    attributes:       Array!{VertexAttribute}
    cullMode:         CullMode
    frontFace:        FrontFace
    depthTest:        bool
    depthWrite:       bool
    depthCompare:     CompareOp
    colorWriteMasks:  [MaxColorImages] ColorWriteMask
    alphaToCoverage:  bool
    blend:            BlendMode
    depthBias:        f32
    slopeBias:        f32
    dynamicDepthBias: bool
    dynamicFrontFace: bool
    topology:         PrimitiveTopology
}

impl VulkanPipeline
{
    // Returns the key in the store of its variant for a pass of these formats: a hash of all that its creation depends on.
    mtd const variantKey(colors: VulkanPassFormats, samples: u32, depth: bool)->u64
    {
        var words: Array!{u32}
        words.add(samples)
        words.add(depth ? 1 : 0)
        words.add(cast(u32, .cullMode))
        words.add(cast(u32, .frontFace))
        words.add(.depthTest ? 1 : 0)
        words.add(.depthWrite ? 1 : 0)
        words.add(cast(u32, .depthCompare))
        words.add(.alphaToCoverage ? 1 : 0)
        words.add(cast(u32, .blend))
        words.add(cast #bit (u32, .depthBias))
        words.add(cast #bit (u32, .slopeBias))
        words.add(.dynamicDepthBias ? 1 : 0)
        words.add(.dynamicFrontFace ? 1 : 0)
        words.add(cast(u32, .topology))
        for index in colors.count
        {
            words.add(cast(u32, colors.formats[index]))
            words.add(cast(u32, .colorWriteMasks[index]))
        }

        for attribute in .attributes
        {
            words.add(attribute.location)
            words.add(cast(u32, attribute.format))
            words.add(attribute.slot)
            words.add(attribute.offset)
        }

        return Hash.xxHash64(Slice.asBytes(words.toSlice()), .stages)
    }
}

// The driver cache of one pipeline while it is built.
struct VulkanPipelineCache
{
    cache:  VkPipelineCache
    key:    PipelineCacheKey
    stored: u64      // Hash of what the store gave.
    built:  bool     // Whether the driver made the pipeline.
}

// A sampler whose native value can outlive its handle while submitted work completes.
struct VulkanSampler
{
    handleId: u64
    sampler:  VkSampler
}

// A query pool and its size.
struct VulkanQueryPool
{
    handleId:   u64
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
    releaseAt:  u64      // Millisecond from which an unused chunk larger than `VulkanChunkSize` goes.
}

// Objects destroyed by the program, released once the GPU stops using them.
struct VulkanGarbage
{
    retirement:    VulkanRetirement
    afterStream:   u64
    trackedBuffer: u64     // Optional buffer handle tracked by its owner until reclamation.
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
    streaming:     bool     // Its reclamation contributes to streaming service and to the idle decision.
}

// Returns the Vulkan format of a texture format.
func vulkanFormat(format: TextureFormat)->VkFormat
{
    switch format
    {
    case .Bgra8:        return .VK_FORMAT_B8G8R8A8_UNORM
    case .Rgba8:        return .VK_FORMAT_R8G8B8A8_UNORM
    case .Rgba8Srgb:    return .VK_FORMAT_R8G8B8A8_SRGB
    case .Rgba16Float:  return .VK_FORMAT_R16G16B16A16_SFLOAT
    case .Rgba32Float:  return .VK_FORMAT_R32G32B32A32_SFLOAT
    case .Rg16Float:    return .VK_FORMAT_R16G16_SFLOAT
    case .Depth32Float: return .VK_FORMAT_D32_SFLOAT
    case .R8:           return .VK_FORMAT_R8_UNORM
    case .R16Float:     return .VK_FORMAT_R16_SFLOAT
    case .R16Unorm:     return .VK_FORMAT_R16_UNORM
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

impl VulkanDevice
{
    // Chooses a table slot and a new identity before mutating either array. The caller sets
    // the record's handleId when it publishes the native resource.
    func allocate!{T}(table: *Array!{T}, free: *Array!{u32})->u64 fail
        where ends table
        where ends free
    {
        let reused = free.count != 0
        let slot   = reused ? free[free.count - 1] : table.count + 1
        let id     = try issueResourceId(slot)
        if reused
        {
            discard free.popBack()
        }
        else
        {
            var fresh: T
            table.add(fresh)
        }

        return id
    }

    func findResource!{T}(table: *Array!{T}, id: u64)->maybe *T
    {
        let slot = resourceSlot(id)
        if not slot or slot > table.count
        {
            return null
        }

        let record = ref table[slot - 1]
        return record.handleId == id ? record : null
    }

    mtd buffer(handle: BufferHandle)->*VulkanBuffer fail
    {
        if let record = findResource(ref .buffers, handle.id)
        {
            return record
        }

        fail Errors.BadParameterError{"the buffer handle names no buffer of this device"}
    }

    mtd heap(handle: HeapHandle, kind: HeapKind)->*VulkanHeap fail
        where result from .heaps
    {
        if let record = findResource(ref .heaps, handle.id) where record.kind == kind
        {
            return record
        }

        fail Errors.BadParameterError{"the heap handle names no heap of this kind on this device"}
    }

    mtd texture(handle: TextureHandle)->*VulkanTexture fail
    {
        if let record = findResource(ref .textures, handle.id)
        {
            return record
        }

        fail Errors.BadParameterError{"the texture handle names no texture of this device"}
    }

    mtd target(handle: TargetHandle)->*VulkanTarget fail
    {
        if let record = findResource(ref .targets, handle.id)
        {
            return record
        }

        fail Errors.BadParameterError{"the target handle names no target of this device"}
    }

    // Reports whether the text stage of a known pipeline refused to cook.
    public mtd hasPipelineStageFailure(handle: PipelineHandle)->bool fail
    {
        let pipeline = try .pipeline(handle)
        return not pipeline.cookError.isEmpty() and pipeline.stageError
    }

    mtd pipeline(handle: PipelineHandle)->*VulkanPipeline fail
    {
        if let record = findResource(ref .pipelines, handle.id)
        {
            return record
        }

        fail Errors.BadParameterError{"the pipeline handle names no pipeline of this device"}
    }

    // Returns the sampler of `handle`.
    mtd sampler(handle: SamplerHandle)->VkSampler fail
    {
        if let record = findResource(ref .samplers, handle.id)
        {
            return record.sampler
        }

        fail Errors.BadParameterError{"the sampler handle names no sampler of this device"}
    }

    mtd queryPool(handle: QueryPoolHandle)->*VulkanQueryPool fail
    {
        if let record = findResource(ref .queryPools, handle.id)
        {
            return record
        }

        fail Errors.BadParameterError{"the query pool handle names no query pool of this device"}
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
    mtd createImage(info: VkImageCreateInfo, viewType: VkImageViewType, aspect: VkImageAspectFlags, placement: VulkanPlacement = {}, concurrentRead: bool = false)->VulkanImage fail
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

        try check(.vkd.vkCreateImage(.device, ref createInfo, null, ref result.image), "vkCreateImage")
        var requirements: VkMemoryRequirements
        .vkd.vkGetImageMemoryRequirements(.device, result.image, ref requirements)
        if placement.heap
        {
            result.allocation = try .placedRange(placement, requirements)
        }
        else
        {
            result.allocation = try .memory.allocate(requirements, .Device, false)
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

    // Keeps the cached completion monotonic when the owner and a poller sample the same queue.
    mtd noteTimeline(index: u32, value: u64)->u64
    {
        let completed = ref .queues[index].completed
        var known = Swag.atomicLoad(completed)
        while value > known
        {
            let previous = Swag.atomicCompareExchange(completed, known, value)
            if previous == known
            {
                return value
            }

            known = previous
        }

        return known
    }

    // A failed timeline query leaves its output undefined. Never recycle storage from it.
    mtd sampleTimeline(index: u32)->u64
    {
        let queue = ref .queues[index]
        if .flightLog.lost.isRaised()
        {
            return Swag.atomicLoad(ref queue.completed)
        }

        var value: u64
        let status = .vkd.vkGetSemaphoreCounterValue(.device, queue.timeline, ref value)
        if status != .VK_SUCCESS
        {
            .observeStatus(status, "vkGetSemaphoreCounterValue", index, Swag.atomicLoad(ref queue.submitted))
            return Swag.atomicLoad(ref queue.completed)
        }

        // A queue timeline can only advance to a value signaled by one of our submissions.
        // A device about to report loss can return a larger value even with VK_SUCCESS.
        if .flightLog.lost.isRaised() or value > Swag.atomicLoad(ref queue.submitted)
        {
            return Swag.atomicLoad(ref queue.completed)
        }

        return .noteTimeline(index, value)
    }

    // Returns whether every queue has completed the values of `retirement`.
    mtd isRetired(retirement: VulkanRetirement, refresh: bool = true)->bool
    {
        for ref queue, index in .queues where retirement.values[index] > Swag.atomicLoad(ref queue.completed)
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

    // Queues objects for destruction. With an exclusive last graphics use, no
    // other queue or unsubmitted upload can refer to these objects.
    mtd discardLater(garbage: #move VulkanGarbage, lastGraphics = 0_u64)
    {
        var item = garbage
        if lastGraphics
        {
            item.retirement.values[0] = lastGraphics
        }
        else
        {
            item.retirement   = .retirement()
            item.afterUploads = .uploads != cast(VkCommandBuffer, 0)
        }

        item.streaming    = .memory.streaming or .captureTransfers or item.afterStream != 0 or item.preparedImage
        if item.streaming
        {
            .streamGarbage += 1
        }

        for allocation in item.allocations where not allocation.placed
        {
            .counters.retiringBytes                      += allocation.size
            .memory.retiringByHeap[allocation.heapIndex] += allocation.size
        }

        if item.tableKind
        {
            .tableRetiring[item.tableKind - 1] += 1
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

                .recycle(queue, queue.busy[busy].commands, queue.busy[busy].lane, queue.busy[busy].weight, queue.busy[busy].value)
                queue.busy.removeAt(busy)
            }

            .trimCommands(queue)
        }

        .collectImageRetirements(all)
        .collectStreamTransfers()
        .collectRetiredProxyRecordings(all)
        var index = 0_u64
        while index < .garbage.count
        {
            if not all and
               (.garbage[index].afterUploads or
                .garbage[index].afterStream > .streamRetired or
                not .isRetired(.garbage[index].retirement, false))
            {
                index += 1
                continue
            }

            let streaming = .garbage[index].streaming
            if not all and .garbage[index].preparedImage
            {
                if .imageRetirements.count >= pendingImageLimit()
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

            if streaming
            {
                .streamGarbage -= 1
            }

            .garbage.removeAt(index)
        }

        .retireChunks()
    }

    // Makes the staging chunks whose submission completed ready for new transfers.
    mtd retireChunks()
    {
        for ref chunk in .chunks where not chunk.active and chunk.used and .isRetired(chunk.retirement, false)
        {
            chunk.used = 0
            if chunk.size > VulkanChunkSize
            {
                chunk.releaseAt = Time.monotonicMilliseconds() + VulkanChunkIdleMs
            }
        }

        .releaseIdleChunks()
    }

    // Releases the unused chunks that one large transfer needed and nothing took since.
    private mtd releaseIdleChunks()
    {
        var index = 0_u64
        while index < .chunks.count
        {
            let chunk = ref .chunks[index]
            if chunk.size <= VulkanChunkSize or chunk.active or chunk.used or Time.monotonicMilliseconds() < chunk.releaseAt
            {
                index += 1
                continue
            }

            .releaseChunk(index)
        }
    }

    // Destroys chunk `index`, which no submission uses.
    private mtd releaseChunk(index: u64)
    {
        let chunk = ref .chunks[index]
        .vkd.vkDestroyBuffer(.device, chunk.buffer, null)
        .memory.free(chunk.allocation)
        .chunks.removeAt(index)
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
            .counters.retiringBytes                      -= allocation.size
            .memory.retiringByHeap[allocation.heapIndex] -= allocation.size
            .memory.free(allocation)
        }

        if garbage.trackedBuffer
        {
            .trackedRetirements.remove(garbage.trackedBuffer)
        }

        if garbage.tableKind
        {
            let table = garbage.tableKind - 1
            .tableRetiring[table] -= 1
            .tableFree[table].add(garbage.tableIndex)
        }
    }

    // Returns `size` bytes of host-visible memory aligned to `alignment`, from a chunk the next
    // submission retires.
    mtd transient(size, alignment: u64)->VulkanStaging fail
    {
        // Finish a previously refused batch before assigning staging to a new one.
        if .uploadsClosed
        {
            try .flushUploads()
        }

        // Take the smallest chunk with room, so that small transfers leave the large ones idle.
        var chosen: maybe *VulkanChunk
        for ref chunk in .chunks where chunk.active or not chunk.used
        {
            let offset = (chunk.used + alignment - 1) & ~(alignment - 1)
            if offset + size <= chunk.size and (not chosen or chunk.size < chosen.size)
            {
                chosen = chunk
            }
        }

        if let chunk = chosen
        {
            let offset = (chunk.used + alignment - 1) & ~(alignment - 1)
            chunk.used   = offset + size
            chunk.active = true
            return {chunk.buffer, offset, unwrap chunk.allocation.mapped + offset}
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

    // Reclaims completed resources before admitting new streamed uploads.
    //
    // Submits recorded uploads if their completion is needed to reclaim resources. An idle
    // staging buffer may be released after a budget denial to make space for the next transfer.
    // A transfer failure is reported before streaming allocations are enabled and remains
    // available until [[Gpu.VulkanDevice.drainStreamTransfers]] clears it.
    public mtd beginStreamingUploads() fail
    {
        try .checkStreamDevice()
        if .uploads != cast(VkCommandBuffer, 0)
        {
            for item in .garbage where item.afterUploads
            {
                try .flushUploads()
                break
            }
        }

        .collectImagePreparations(false)
        if .memory.budget or not .garbage.isEmpty() or not .imageRetirements.isEmpty()
        {
            .collect(false)
        }
        else
        {
            .collectStreamTransfers()
            .collectRetiredProxyRecordings(false)
        }

        // A transfer can fail while collection retires its batch. Check after collection too,
        // before the caller decides whether another streaming service step is needed.
        try .checkStreamTransfers()
        if .memory.budget and .lastStreamingDenials != .memory.budgetDenials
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

                .releaseChunk(index)
            }
        }

        .memory.streaming = true
    }

    public mtd endStreamingUploads()
    {
        .memory.streaming = false
    }

    // Returns the command buffer that collects work recorded outside lists, beginning it.
    mtd uploadCommands()->VkCommandBuffer fail
    {
        if .uploadsClosed
        {
            try .flushUploads()
        }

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
    //
    // `count` is the length of the list to record, or zero when it is not known. The optional
    // output receives the weight of the buffer, for its submission.
    mtd beginCommands(queue: *VulkanQueue, lane: u32 = 0, count: u64 = 0, weight: maybe *u64 = null)->VkCommandBuffer fail
    {
        try .createLanes(queue, lane + 1)
        let idle = lane ? ref queue.lanes[lane - 1].idle : ref queue.idle
        let pool = lane ? queue.lanes[lane - 1].pool : queue.pool
        var result: VkCommandBuffer
        var held = count
        if idle.count
        {
            let index   = idleCommandsFor(idle.toSlice(), count)
            let taken   = idle[index]
            let release = count != 0 and outgrowsCommands(taken.weight, count)
            idle.removeAt(index)
            result = taken.commands
            if not release
            {
                held = Math.max(held, taken.weight)
            }

            let flags = release ? VkCommandBufferResetFlagBits.VK_COMMAND_BUFFER_RESET_RELEASE_RESOURCES_BIT : cast(VkCommandBufferResetFlags, 0)
            try check(.vkd.vkResetCommandBuffer(result, flags), "vkResetCommandBuffer")
        }
        else
        {
            var info = VkCommandBufferAllocateInfo{commandPool: pool, level: .VK_COMMAND_BUFFER_LEVEL_PRIMARY, commandBufferCount: 1}
            try check(.vkd.vkAllocateCommandBuffers(.device, ref info, ref result), "vkAllocateCommandBuffers")
        }

        var begin = VkCommandBufferBeginInfo{flags: .VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT}
        try check(.vkd.vkBeginCommandBuffer(result, ref begin), "vkBeginCommandBuffer")
        if weight
        {
            deref weight = held
        }

        return result
    }

    // Returns a command buffer of `queue` to the buffers of `lane` ready for recording.
    mtd recycle(queue: *VulkanQueue, commands: VkCommandBuffer, lane: u32, weight, value: u64)
        where ends queue.idle
    {
        let idle = VulkanIdleCommands{commands, weight, value}
        if lane
        {
            queue.lanes[lane - 1].idle.add(idle)
        }
        else
        {
            queue.idle.add(idle)
        }
    }

    // Releases the memory of the buffers of `queue` that no recent submission needed, as those of
    // the long lists of a scene that is gone, or that the GPU came to cull. No job records.
    mtd trimCommands(queue: *VulkanQueue)
    {
        if queue.submitted - queue.trimmed < IdleCommandSubmissions
        {
            return
        }

        queue.trimmed = queue.submitted
        .trimIdleCommands(queue, ref queue.idle)
        for ref lane in queue.lanes
        {
            .trimIdleCommands(queue, ref lane.idle)
        }
    }

    private mtd trimIdleCommands(queue: *const VulkanQueue, idle: *Array!{VulkanIdleCommands})
    {
        for ref entry in idle where entry.weight > LightCommands and queue.submitted - entry.value >= IdleCommandSubmissions
        {
            // A refused reset leaves the buffer as it was, and its next use reports the failure.
            if .vkd.vkResetCommandBuffer(entry.commands, .VK_COMMAND_BUFFER_RESET_RELEASE_RESOURCES_BIT) == .VK_SUCCESS
            {
                entry.weight = 0
            }
        }
    }

    // Submits the work recorded outside lists, if any.
    mtd flushUploads() fail
    {
        if .uploads == cast(VkCommandBuffer, 0)
        {
            return
        }

        if not .uploadsClosed
        {
            .uploadsCloseResult = .endCommands(.uploads, true)
            .uploadsClosed = true
        }

        // If closing failed, the batch may no longer be executable. Later work must fail too:
        // it relies on copies and transitions that only this batch records.
        try check(.uploadsCloseResult, "vkEndCommandBuffer (implicit uploads, device unusable)")
        .uploadsSubmitted = try .submitCommands(0, [.uploads], .uploadWaits, commandsEnded: true)
        for ref ticket in .uploadWaits
        {
            deref ticket = {}
        }

        .uploads = cast(VkCommandBuffer, 0)
        .uploadsClosed = false

        // The implicit upload batch is the only GPU reader of these staging chunks.
        var stagingRetirement: VulkanRetirement
        stagingRetirement.values[0] = .uploadsSubmitted
        for ref chunk in .chunks where chunk.active
        {
            chunk.active     = false
            chunk.retirement = stagingRetirement
        }

        // What was released while the uploads were recorded retires with them.
        let retirement = .retirement()
        for ref item in .garbage where item.afterUploads
        {
            item.retirement   = retirement
            item.afterUploads = false
        }
    }

    // Ends a recording. The last buffer in each submission makes writes visible to host
    // readbacks without coming between the parts of a pass split over several buffers.
    mtd endCommands(buffer: VkCommandBuffer, last: bool)->VkResult
    {
        if last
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

        return .vkd.vkEndCommandBuffer(buffer)
    }

    // Submits command buffers to a queue after its waits, and signals its next timeline value.
    // A window frame can wait for its swapchain image and signal its presentation semaphore.
    mtd submitCommands(queueIndex: u32, commands: [..] const VkCommandBuffer, waits: [..] const SubmitTicket,
                       lanes: [..] const u32 = [], weights: [..] const u64 = [], acquire: VkSemaphore = cast(VkSemaphore, 0), present: VkSemaphore = cast(VkSemaphore, 0),
                       lists: [..] const (*const CommandList) = [], runs: [..] const VulkanListRun = [], operation: string = "transfer", presentTimeline: bool = false,
                       commandsEnded: bool = false, trace: SubmitTraceContext = {})->u64 fail
    {
        let queue = ref .queues[queueIndex]
        var buffers: Array!{VkCommandBufferSubmitInfo}
        buffers.reserve(commands.count)
        for buffer, index in commands
        {
            if not commandsEnded
            {
                try check(.endCommands(buffer, index + 1 == commands.count), "vkEndCommandBuffer")
            }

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

        if acquire != cast(VkSemaphore, 0)
        {
            waitInfos.add(VkSemaphoreSubmitInfo{semaphore: acquire, stageMask: .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT})
        }

        var submitted: u64
        scope
        {
            Sync.scopedLock(ref .submitLock)
            // Reserve the timeline value in the same critical section as the native submit.
            submitted = queue.submitted + 1
            if let failure = .streamFailure.value()
            {
                fail Swag.SystemError{Errors.mkString(Errors.message(failure))}
            }

            // The transfer batch ends with a memory barrier on the graphics queue.
            let streamSubmitted = Swag.atomicLoad(ref .streamSubmitted)
            if queueIndex and streamSubmitted
            {
                waitInfos.add(VkSemaphoreSubmitInfo{semaphore: .streamTimeline, value: streamSubmitted,
                                                    stageMask: .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT})
            }

            let signals: [2] VkSemaphoreSubmitInfo = [
                {semaphore: queue.timeline, value: submitted,                       stageMask: .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT},
                {semaphore: present,        value: presentTimeline ? submitted : 0, stageMask: .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT}]
            with var info: VkSubmitInfo2
            {
                .waitSemaphoreInfoCount   = cast(u32, waitInfos.count)
                .pWaitSemaphoreInfos      = waitInfos.buffer
                .commandBufferInfoCount   = cast(u32, buffers.count)
                .pCommandBufferInfos      = buffers.buffer
                .signalSemaphoreInfoCount = present == cast(VkSemaphore, 0) ? 1 : 2
                .pSignalSemaphoreInfos    = ref signals[0]
            }

            let status = .submitWithValidationContext(queue.queue, ref info, lists, runs)
            if status == .VK_ERROR_DEVICE_LOST
            {
                .flightLog.record(queueIndex, submitted, lists, operation, trace, result: status)
                .reportLoss("vkQueueSubmit2 (attempted submission)", queueIndex, submitted)
            }

            try check(status, "vkQueueSubmit2")
            .flightLog.record(queueIndex, submitted, lists, operation, trace)
            Swag.atomicStore(ref queue.submitted, submitted)
        }

        for buffer, index in commands
        {
            queue.busy.add(VulkanBusyCommands{buffer, submitted, index < lanes.count ? lanes[index] : 0, index < weights.count ? weights[index] : 0})
        }

        return submitted
    }

    // Waits until `queue` reaches `value`.
    mtd waitQueue(queueIndex: u32, value: u64) fail
    {
        discard try .waitQueueFor(queueIndex, value, Swag.U64.Max)
    }

    public mtd waitQueueFor(queueIndex: u32, value, timeoutNs: u64)->bool fail
    {
        let queue = ref .queues[queueIndex]
        if value <= Swag.atomicLoad(ref queue.completed)
        {
            return true
        }

        with var info: VkSemaphoreWaitInfo
        {
            .semaphoreCount = 1
            .pSemaphores    = ref queue.timeline
            .pValues        = ref value
        }

        // Unbounded waits still check for loss observed by the owner of another queue.
        let unbounded = timeoutNs == Swag.U64.Max
        let interval  = unbounded ? DeviceLossPollNs : timeoutNs
        var status = VkResult.VK_TIMEOUT
        while not .flightLog.lost.isRaised()
        {
            status = .vkd.vkWaitSemaphores(.device, ref info, interval)
            if status != .VK_TIMEOUT or not unbounded
            {
                break
            }
        }

        .observeStatus(status, "vkWaitSemaphores", queueIndex, value)
        if .flightLog.lost.isRaised() and status != .VK_ERROR_DEVICE_LOST
        {
            fail ResultError{"the Vulkan device was lost before the submission completed", result: .VK_ERROR_DEVICE_LOST}
        }

        try check(status, "vkWaitSemaphores")
        if status == .VK_TIMEOUT
        {
            return false
        }

        discard .noteTimeline(queueIndex, value)
        return true
    }

    // Waits on the graphics timeline from a frame notifier. The device owner checks
    // completion and handles errors, so this call never reads or changes queue bookkeeping.
    mtd waitFrameSignal(value: u64)->VkResult
    {
        if .flightLog.lost.isRaised()
        {
            return .VK_ERROR_DEVICE_LOST
        }

        let timeline = ref .queues[0].timeline
        with var info: VkSemaphoreWaitInfo
        {
            .semaphoreCount = 1
            .pSemaphores    = timeline
            .pValues        = ref value
        }

        let status = .vkd.vkWaitSemaphores(.device, ref info, DeviceLossPollNs)
        return .flightLog.lost.isRaised() ? .VK_ERROR_DEVICE_LOST : status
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
        let staging = try .transient(data.count, BufferUploadAlignment)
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
    public mtd createClearedColorTexture(desc: TextureDesc)->TextureHandle fail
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
        return try .addTexture(ref image, desc)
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
