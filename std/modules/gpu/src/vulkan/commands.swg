#global internal

using Core, Core.Math, Vulkan

private struct VulkanStateChange
{
    state:    *ResourceState
    previous: ResourceState
}

// Records the state to restore if the device refuses the submission. The resource slots and
// their subresources stay in place from recording through submission on the device owner.
struct VulkanSubmissionState
{
    private states: Array!{VulkanStateChange}
    private builds: Array!{*bool}
    mismatches:     u32
}

impl VulkanSubmissionState
{
    mtd transition(state: *ResourceState, before, after: ResourceState, transfer: bool)
    {
        let previous = deref state
        if previous != before and not transfer
        {
            .mismatches += 1
        }

        if previous != after
        {
            .states.add({state, previous})
            deref state = after
        }
    }

    mtd markBuilt(built: *bool)
    {
        if not deref built
        {
            .builds.add(built)
            deref built = true
        }
    }

    mtd rollback()
    {
        // A submission may transition one resource through several states.
        for change in .states.reversed()
        {
            deref change.state = change.previous
        }

        for built in .builds
        {
            deref built = false
        }
    }

    mtd clear()
    {
        .states.clear()
        .builds.clear()
        .mismatches = 0
    }
}

// Shader stages of every stage mask that names shaders.
const VulkanShaderStages = VkPipelineStageFlagBits2.VK_PIPELINE_STAGE_2_VERTEX_SHADER_BIT |
                           .VK_PIPELINE_STAGE_2_FRAGMENT_SHADER_BIT |
                           .VK_PIPELINE_STAGE_2_COMPUTE_SHADER_BIT

// What a resource state means to Vulkan: the stages and accesses of its use, and the layout of
// an image in it.
struct VulkanStateInfo
{
    stages: VkPipelineStageFlags2
    access: VkAccessFlags2
    layout: VkImageLayout
}

// Shader stages of a mesh pipeline, which a stage mask names on a device with mesh shaders only.
const VulkanMeshShaderStages = VkPipelineStageFlagBits2.VK_PIPELINE_STAGE_2_TASK_SHADER_BIT_EXT | .VK_PIPELINE_STAGE_2_MESH_SHADER_BIT_EXT

// Returns the stages, accesses and image layout of `state`, narrowing shader stages to `stages`.
// Every shader stage includes the task and mesh stages on a device with `meshShaders`.
func stateInfo(state: ResourceState, stages: ShaderStages, meshShaders: bool)->VulkanStateInfo
{
    var shaders = VulkanShaderStages
    if meshShaders
    {
        shaders |= VulkanMeshShaderStages
    }

    if stages != .All
    {
        shaders = .VK_PIPELINE_STAGE_2_NONE
        if stages.has(.Vertex)
        {
            shaders |= .VK_PIPELINE_STAGE_2_VERTEX_SHADER_BIT
        }

        if stages.has(.Fragment)
        {
            shaders |= .VK_PIPELINE_STAGE_2_FRAGMENT_SHADER_BIT
        }

        if stages.has(.Compute)
        {
            shaders |= .VK_PIPELINE_STAGE_2_COMPUTE_SHADER_BIT
        }
    }

    let tests = VkPipelineStageFlagBits2.VK_PIPELINE_STAGE_2_EARLY_FRAGMENT_TESTS_BIT | .VK_PIPELINE_STAGE_2_LATE_FRAGMENT_TESTS_BIT
    var result: VulkanStateInfo
    switch state
    {
    case .Undefined: result = {.VK_PIPELINE_STAGE_2_NONE, .VK_ACCESS_2_NONE, .VK_IMAGE_LAYOUT_UNDEFINED}
    case .Present:   result = {.VK_PIPELINE_STAGE_2_NONE, .VK_ACCESS_2_NONE, .VK_IMAGE_LAYOUT_PRESENT_SRC_KHR}
    case .HostRead:  result = {.VK_PIPELINE_STAGE_2_HOST_BIT, .VK_ACCESS_2_HOST_READ_BIT, .VK_IMAGE_LAYOUT_GENERAL}

    case .VertexInput: result = {.VK_PIPELINE_STAGE_2_VERTEX_ATTRIBUTE_INPUT_BIT | .VK_PIPELINE_STAGE_2_INDEX_INPUT_BIT,
                                 .VK_ACCESS_2_VERTEX_ATTRIBUTE_READ_BIT | .VK_ACCESS_2_INDEX_READ_BIT,
                                 .VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL}

    case .UniformRead:      result = {shaders, .VK_ACCESS_2_UNIFORM_READ_BIT, .VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL}
    case .IndirectArgument: result = {.VK_PIPELINE_STAGE_2_DRAW_INDIRECT_BIT, .VK_ACCESS_2_INDIRECT_COMMAND_READ_BIT, .VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL}

    // Intel Arc keeps stale texels in its texture caches when the barrier uses SHADER_SAMPLED_READ and
    // SHADER_STORAGE_READ. The SHADER_READ scope, which contains both, drops them.
    case .ShaderRead: result = {shaders, .VK_ACCESS_2_SHADER_READ_BIT, .VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL}

    // Intel Arc can leave a storage write invisible to a following copy when the barrier uses
    // SHADER_STORAGE_WRITE. The equivalent SHADER_WRITE scope publishes it in the same submission.
    case .ShaderWrite: result = {shaders, .VK_ACCESS_2_SHADER_STORAGE_READ_BIT | .VK_ACCESS_2_SHADER_WRITE_BIT, .VK_IMAGE_LAYOUT_GENERAL}

    case .ColorTarget: result = {.VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT,
                                 .VK_ACCESS_2_COLOR_ATTACHMENT_READ_BIT | .VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT,
                                 .VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL}

    case .DepthWrite:        result = {tests, .VK_ACCESS_2_DEPTH_STENCIL_ATTACHMENT_READ_BIT | .VK_ACCESS_2_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT, .VK_IMAGE_LAYOUT_DEPTH_ATTACHMENT_OPTIMAL}
    case .DepthRead:         result = {tests | shaders, .VK_ACCESS_2_DEPTH_STENCIL_ATTACHMENT_READ_BIT | .VK_ACCESS_2_SHADER_READ_BIT, .VK_IMAGE_LAYOUT_DEPTH_READ_ONLY_OPTIMAL}
    case .CopySource:        result = {.VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT, .VK_ACCESS_2_TRANSFER_READ_BIT, .VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL}
    case .CopyDest:          result = {.VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT, .VK_ACCESS_2_TRANSFER_WRITE_BIT, .VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL}
    case .AnyRead:           result = {.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, .VK_ACCESS_2_MEMORY_READ_BIT, .VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL}
    case .AccelerationInput: result = {.VK_PIPELINE_STAGE_2_ACCELERATION_STRUCTURE_BUILD_BIT_KHR, .VK_ACCESS_2_SHADER_READ_BIT, .VK_IMAGE_LAYOUT_GENERAL}

    case .AccelerationWrite: result = {.VK_PIPELINE_STAGE_2_ACCELERATION_STRUCTURE_BUILD_BIT_KHR,
                                       .VK_ACCESS_2_ACCELERATION_STRUCTURE_READ_BIT_KHR | .VK_ACCESS_2_ACCELERATION_STRUCTURE_WRITE_BIT_KHR,
                                       .VK_IMAGE_LAYOUT_GENERAL}

    case .AccelerationRead: result = {.VK_PIPELINE_STAGE_2_ACCELERATION_STRUCTURE_BUILD_BIT_KHR | shaders, .VK_ACCESS_2_ACCELERATION_STRUCTURE_READ_BIT_KHR, .VK_IMAGE_LAYOUT_GENERAL}
    }

    return result
}

// Returns the layout of `image` in `state`: a storage image stays in `GENERAL` while shaders read
// or write it, so that a storage load and a sample need no layout change.
func imageLayout(image: *const VulkanImage, state: ResourceState, info: VulkanStateInfo)->VkImageLayout
{
    if (image.storage or image.sharedRead) and (state == .ShaderRead or state == .ShaderWrite)
    {
        return .VK_IMAGE_LAYOUT_GENERAL
    }

    if image.presentExternal and state == .Present
    {
        return .VK_IMAGE_LAYOUT_GENERAL
    }

    return info.layout
}

// A vertex buffer binding of the next draws.
struct VulkanVertexBinding
{
    buffer: VkBuffer
    offset: u64
    stride: u32
}

// Translates one command list into one command buffer.
//
// The encoder records a Vulkan command only for a state that changes: the pipeline variant, each
// vertex buffer binding, the index buffer and the push constants are compared with what the
// command buffer already has.
struct VulkanEncoder
{
    device:     *VulkanDevice
    list:       *const CommandList
    commands:   VkCommandBuffer
    queueIndex: u32
    graphics:   bool

    pipeline:      maybe *VulkanPipeline
    variantOf:     maybe *VulkanPipeline     // Pipeline whose variant `bound` is, in this pass.
    bound:         VkPipeline
    inPass:        bool
    passFormats:   VulkanPassFormats
    passArea:      PassRegion     // The render area inside which a scissor can write.
    passSamples:   u32
    passDepth:     bool
    readOnlyDepth: bool
    resolveAtEnd:  TargetHandle     // Target whose custom resolve runs when the current pass ends, or none.
    vertex:        [MaxEncoderSlots] VulkanVertexBinding
    boundVertex:   [MaxEncoderSlots] VulkanVertexBinding     // Vertex buffers the command buffer has bound.
    indexBuffer:   VkBuffer
    indexOffset:   u64
    indexType:     VkIndexType
    pushOffset:    u64
    pushSize:      u64
    pushDirty:     bool
    pushCleared:   bool
    mirrored:      bool
    boundMirrored: bool
    frontFaceSet:  bool
    counts:        VulkanDeviceStats     // What this list recorded, added to the device's counters at the end.

    // A pass split over several lists of one submission (see [[Gpu.CommandList.declareSuspended]]).
    resumedBegin:     u64      // Index of the begin command that resumes the previous list's pass, or none.
    suspendedBegin:   u64      // Index of the begin command whose pass the next list resumes, or none.
    betweenParts:     bool     // Whether the commands run between a suspended part and its resumption.
    statisticsPool:   VkQueryPool
    statisticsIndex:  u32
    statisticsActive: bool
    statisticsEnd:    u64     // Index of the last end of a pass, when no draw or dispatch follows it, or none.
}

const MaxEncoderSlots = 8_u32

impl VulkanDevice
{
    // Returns an encoder of `list` into `commands`, a command buffer of `queueIndex`.
    mtd encoder(list: *const CommandList, queueIndex: u32, commands: VkCommandBuffer)->VulkanEncoder
        where result from me or list
    {
        var result = VulkanEncoder{device: me, list: list, commands: commands, queueIndex: queueIndex, graphics: .queues[queueIndex].graphics}
        result.indexType      = .VK_INDEX_TYPE_UINT16
        result.resumedBegin   = Swag.U64.Max
        result.suspendedBegin = Swag.U64.Max
        result.statisticsEnd  = Swag.U64.Max
        return result
    }

    // Moves the record of resource states through the barriers of `list`, as its translation will
    // order the GPU, counting the barriers whose `before` state differs from the record; checks and
    // marks the acceleration structures it builds. Translating the list then reads and writes no
    // record, so lists can be translated in parallel.
    mtd recordList(list: *const CommandList) fail
    {
        // Without builds, the barriers of the list are its barrier data, in order: a list of many
        // draws is not scanned on the submitting thread.
        if not list.builds
        {
            for barrier in list.barrierData
            {
                try .recordBarrier(barrier)
            }

            return
        }

        for command in list.commands
        {
            switch command.kind
            {
            case .Barrier:
                for barrier in list.barriersOf(command)
                {
                    try .recordBarrier(barrier)
                }

            case .BuildAccelerationStructure:
                let structure = try .structure(command.structure)
                if command.keep and (not structure.allowUpdate or not structure.built)
                {
                    fail Errors.BadParameterError{"an update names an acceleration structure that was not created with allowUpdate, or never built"}
                }

                try .ensureBuildScratch(structure)
                .submissionState.markBuilt(ref structure.built)

            default:
                break
            }
        }
    }

    // Moves the record through one barrier of a list. A queue transfer is not counted
    // as a mismatch: its acquisition only checks the state the release left.
    mtd recordBarrier(barrier: Barrier) fail
    {
        let fromFamily = .queues[.kindQueue[cast(u32, barrier.fromQueue)]].family
        let toFamily   = .queues[.kindQueue[cast(u32, barrier.toQueue)]].family
        let transfer   = fromFamily != toFamily
        switch barrier.resource
        {
        case .Buffer:
            let buffer = try .buffer(barrier.buffer)
            .submissionState.transition(ref buffer.state, barrier.before, barrier.after, transfer)

        case .Texture:
            let texture = try .texture(barrier.texture)
            let image   = ref texture.image
            let level   = barrier.level
            let face    = barrier.face
            if level >= image.levels or face >= image.faces
            {
                fail Errors.BadParameterError{"a barrier names a level or a face the texture does not have"}
            }

            let levels = barrier.levelCount ? Math.min(barrier.levelCount, image.levels - level) : image.levels - level
            let faces  = barrier.faceCount ? Math.min(barrier.faceCount, image.faces - face) : image.faces - face
            for levelIndex in level until level + levels
            {
                for faceIndex in face until face + faces
                {
                    let slot = levelIndex * image.faces + faceIndex
                    .submissionState.transition(ref image.states[slot], barrier.before, barrier.after, transfer)
                }
            }

        case .Target:
            let target = try .target(barrier.target)
            let count  = barrier.aspect == .Color ? target.desc.colorCount : 1
            for index in count
            {
                let image = barrier.aspect == .Color ? ref target.colors[index] : ref target.depth
                .submissionState.transition(ref image.states[0], barrier.before, barrier.after, transfer)
            }

        case .AccelerationStructure:
            let structure = try .structure(barrier.structure)
            .submissionState.transition(ref structure.state, barrier.before, barrier.after, transfer)
        }
    }

    // Adds what an encoder or a group of encoders recorded.
    func addCounts(counters: *VulkanDeviceStats, counts: VulkanDeviceStats)
    {
        counters.draws              += counts.draws
        counters.drawnInstances     += counts.drawnInstances
        counters.pipelineBinds      += counts.pipelineBinds
        counters.vertexBufferBinds  += counts.vertexBufferBinds
        counters.indexBufferBinds   += counts.indexBufferBinds
        counters.pushConstantWrites += counts.pushConstantWrites
    }

    // Appends to `barriers` what moves levels and faces of `image` to `after`, from the states the
    // device recorded or from `before` when it is given; updates the record unless `record` is
    // false. With `aliased`, the barriers also wait for every earlier access to the image's memory.
    mtd transitionImage(barriers: *Array!{VkImageMemoryBarrier2}, image: *VulkanImage, level, levels, face, faces: u32, after: ResourceState, afterStages: ShaderStages, discardContent: bool, before: ResourceState, useBefore: bool = false, record: bool = true, transfer: bool = false, aliased: bool = false)
        where ends barriers
    {
        let first = barriers.count
        let next  = stateInfo(after, afterStages, .meshShaders)
        for levelIndex in level until level + levels
        {
            for faceIndex in face until face + faces
            {
                let slot  = levelIndex * image.faces + faceIndex
                let state = useBefore ? before : image.states[slot]
                if record
                {
                    image.states[slot] = after
                }

                if state == after and
                   not after.isWrite() and
                   not discardContent and
                   not transfer and
                   not aliased
                {
                    continue
                }

                let previous = stateInfo(state, .All, .meshShaders)
                with var barrier: VkImageMemoryBarrier2
                {
                    .srcStageMask        = previous.stages
                    .srcAccessMask       = state.isWrite() ? previous.access : .VK_ACCESS_2_NONE
                    .dstStageMask        = next.stages
                    .dstAccessMask       = next.access
                    .oldLayout           = discardContent ? .VK_IMAGE_LAYOUT_UNDEFINED : imageLayout(image, state, previous)
                    .newLayout           = imageLayout(image, after, next)
                    .srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED
                    .dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED
                    .image               = image.image
                    .subresourceRange    = {aspectMask: image.aspect, baseMipLevel: levelIndex, levelCount: 1, baseArrayLayer: faceIndex, layerCount: 1}
                }

                if aliased
                {
                    barrier.srcStageMask  |= .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT
                    barrier.srcAccessMask |= .VK_ACCESS_2_MEMORY_WRITE_BIT
                }

                if image.presentExternal and after == .Present
                {
                    barrier.srcQueueFamilyIndex = .queues[0].family
                    barrier.dstQueueFamilyIndex = VK_QUEUE_FAMILY_EXTERNAL
                }
                else if image.presentExternal and (state == .Present or state == .Undefined)
                {
                    barrier.srcQueueFamilyIndex = VK_QUEUE_FAMILY_EXTERNAL
                    barrier.dstQueueFamilyIndex = .queues[0].family
                }

                // Neighbors that move from the same state merge into one barrier.
                if barriers.count > first
                {
                    let last = barriers.backPtr()
                    if last.image == image.image and
                       last.oldLayout == barrier.oldLayout and
                       last.srcStageMask == barrier.srcStageMask and
                       last.subresourceRange.baseMipLevel == levelIndex and
                       last.subresourceRange.levelCount == 1 and
                       last.subresourceRange.baseArrayLayer + last.subresourceRange.layerCount == faceIndex
                    {
                        last.subresourceRange.layerCount += 1
                        continue
                    }
                }

                barriers.add(barrier)
            }
        }
    }

    // Appends to `barriers` what moves `buffer` to `after`, from `before` or from the record;
    // updates the record unless `record` is false. With `aliased`, the barrier also waits for every
    // earlier access to the buffer's memory.
    mtd transitionBuffer(barriers: *Array!{VkBufferMemoryBarrier2}, buffer: *VulkanBuffer, after: ResourceState, afterStages: ShaderStages, before: ResourceState, useBefore: bool = false, record: bool = true, transfer: bool = false, aliased: bool = false)
        where ends barriers
    {
        let state = useBefore ? before : buffer.state
        if record
        {
            buffer.state = after
        }

        if state == after and not after.isWrite() and not transfer and not aliased
        {
            return
        }

        let previous = stateInfo(state, .All, .meshShaders)
        let next     = stateInfo(after, afterStages, .meshShaders)
        with var barrier: VkBufferMemoryBarrier2
        {
            .srcStageMask        = previous.stages
            .srcAccessMask       = state.isWrite() ? previous.access : .VK_ACCESS_2_NONE
            .dstStageMask        = next.stages
            .dstAccessMask       = next.access
            .srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED
            .dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED
            .buffer              = buffer.buffer
            .size                = VK_WHOLE_SIZE
        }

        if aliased
        {
            barrier.srcStageMask  |= .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT
            barrier.srcAccessMask |= .VK_ACCESS_2_MEMORY_WRITE_BIT
        }

        barriers.add(barrier)
    }

    // Appends to `barriers` what moves acceleration structure `structure` to `after`, from `before`
    // or from the record: a barrier on the buffer that holds it. Updates the record unless
    // `record` is false.
    mtd transitionStructure(barriers: *Array!{VkBufferMemoryBarrier2}, structure: *VulkanStructure, after: ResourceState, afterStages: ShaderStages, before: ResourceState, useBefore: bool = false, record: bool = true, transfer: bool = false)
        where ends barriers
    {
        let state = useBefore ? before : structure.state
        if record
        {
            structure.state = after
        }

        if state == after and not after.isWrite() and not transfer
        {
            return
        }

        let previous = stateInfo(state, .All, .meshShaders)
        let next     = stateInfo(after, afterStages, .meshShaders)
        with var barrier: VkBufferMemoryBarrier2
        {
            .srcStageMask        = previous.stages
            .srcAccessMask       = state.isWrite() ? previous.access : .VK_ACCESS_2_NONE
            .dstStageMask        = next.stages
            .dstAccessMask       = next.access
            .srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED
            .dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED
            .buffer              = structure.buffer
            .size                = VK_WHOLE_SIZE
        }

        barriers.add(barrier)
    }

    // Records the barriers in one `vkCmdPipelineBarrier2`, with stages a queue without graphics
    // supports.
    mtd emitBarriers(commands: VkCommandBuffer, images: [..] VkImageMemoryBarrier2, buffers: [..] VkBufferMemoryBarrier2, graphics: bool = true)
    {
        if not images.count and not buffers.count
        {
            return
        }

        if not graphics
        {
            for ref barrier in images
            {
                // Retain the empty half of a release or acquire on a compute-only queue.
                let ownership = barrier.srcQueueFamilyIndex != VK_QUEUE_FAMILY_IGNORED
                if not ownership or barrier.srcStageMask != .VK_PIPELINE_STAGE_2_NONE
                {
                    barrier.srcStageMask = .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT
                }

                if not ownership or barrier.dstStageMask != .VK_PIPELINE_STAGE_2_NONE
                {
                    barrier.dstStageMask  = .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT
                    barrier.dstAccessMask = .VK_ACCESS_2_MEMORY_READ_BIT | .VK_ACCESS_2_MEMORY_WRITE_BIT
                }

                barrier.srcAccessMask = barrier.srcAccessMask ? .VK_ACCESS_2_MEMORY_WRITE_BIT : .VK_ACCESS_2_NONE
            }

            for ref barrier in buffers
            {
                let ownership = barrier.srcQueueFamilyIndex != VK_QUEUE_FAMILY_IGNORED
                if not ownership or barrier.srcStageMask != .VK_PIPELINE_STAGE_2_NONE
                {
                    barrier.srcStageMask = .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT
                }

                if not ownership or barrier.dstStageMask != .VK_PIPELINE_STAGE_2_NONE
                {
                    barrier.dstStageMask  = .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT
                    barrier.dstAccessMask = .VK_ACCESS_2_MEMORY_READ_BIT | .VK_ACCESS_2_MEMORY_WRITE_BIT
                }

                barrier.srcAccessMask = barrier.srcAccessMask ? .VK_ACCESS_2_MEMORY_WRITE_BIT : .VK_ACCESS_2_NONE
            }
        }

        with var dependency: VkDependencyInfo
        {
            .imageMemoryBarrierCount  = cast(u32, images.count)
            .pImageMemoryBarriers     = images.buffer
            .bufferMemoryBarrierCount = cast(u32, buffers.count)
            .pBufferMemoryBarriers    = buffers.buffer
        }

        .vkd.vkCmdPipelineBarrier2(commands, ref dependency)
    }

    // Returns the resting state of a buffer.
    mtd restingState(buffer: *const VulkanBuffer)->ResourceState => buffer.kind == .Readback ? .CopyDest : .AnyRead
}

impl VulkanEncoder
{
    // Records every command of the list.
    mtd run() fail
    {
        let device = .device
        let list   = .list

        let labelled = device.debugNames and
                       list.passName.count != 0 and
                       device.vkd.vkCmdBeginDebugUtilsLabelEXT != null and
                       device.vkd.vkCmdEndDebugUtilsLabelEXT != null
        if labelled
        {
            let name: String = list.passName
            let label        = VkDebugUtilsLabelEXT{pLabelName: name.buffer}
            device.vkd.vkCmdBeginDebugUtilsLabelEXT!(.commands, ref label)
        }

        defer
        {
            if labelled
            {
                device.vkd.vkCmdEndDebugUtilsLabelEXT!(.commands)
            }
        }

        // The bindless tables stay bound for the whole buffer.
        let sets: [1] VkDescriptorSet = [device.bindlessSet]
        if .graphics
        {
            device.vkd.vkCmdBindDescriptorSets(.commands, .VK_PIPELINE_BIND_POINT_GRAPHICS, device.bindless.layout, 0, 1, sets.buffer, 0, null)
        }

        if .graphics or .queueIndex == device.kindQueue[cast(u32, QueueKind.Compute)]
        {
            device.vkd.vkCmdBindDescriptorSets(.commands, .VK_PIPELINE_BIND_POINT_COMPUTE, device.bindless.layout, 0, 1, sets.buffer, 0, null)
        }

        try .findParts()
        let query = list.pipelineStatisticsQuery()
        if query.pool.isValid()
        {
            let pool = try device.queryPool(query.pool)
            if not pool.statistics or pool.queue != .queueIndex or query.index >= pool.count
            {
                fail Errors.BadParameterError{"pipeline statistics need a query from the list's queue"}
            }

            .statisticsPool  = pool.pool
            .statisticsIndex = query.index
            if not list.isResumed() and not list.isSuspended()
            {
                .beginStatistics()
                .findStatisticsEnd()
            }
        }

        for command, index in list.commands
        {
            try .runCommand(command, index)
        }

        if .inPass
        {
            fail Errors.BadParameterError{"a command list ends inside a pass"}
        }

        if .statisticsActive
        {
            .endStatistics()
        }
    }

    // Records one command.
    mtd runCommand(command: Command, index: u64) fail
    {
        let device = .device
        let vkd    = ref device.vkd
        switch command.kind
        {
        case .BeginPass:
            try .beginOutsidePass("a pass begins inside another pass", index)
            try .beginPass(command, index)

        case .BeginTexturePass:
            try .beginOutsidePass("a texture pass begins inside another pass", index)
            try .beginTexturePass(command, index)

        case .BeginDepthPass:
            try .beginOutsidePass("a depth pass begins inside another pass", index)
            try .beginDepthPass(command, index)

        case .EndPass:
            if not .inPass
            {
                fail Errors.BadParameterError{"a pass ends outside a pass"}
            }

            if .statisticsActive and (.list.isResumed() or .list.isSuspended())
            {
                .endStatistics()
            }

            vkd.vkCmdEndRendering(.commands)
            .inPass       = false
            .betweenParts = .suspendedBegin != Swag.U64.Max and index > .suspendedBegin
            if .resolveAtEnd.isValid()
            {
                // Statistics count the work of the list, as in a split pass, not the resolve.
                if .statisticsActive and index == .statisticsEnd
                {
                    .endStatistics()
                }

                try .resolveSamples(.resolveAtEnd)
                .resolveAtEnd = {}
            }

        case .SetPipeline:
            .pipeline  = try device.pipeline(command.pipeline)
            .mirrored  = command.slot != 0
            .pushDirty = true

        case .SetVertexBuffer:
            if command.slot >= MaxEncoderSlots
            {
                fail Errors.BadParameterError{"vertex buffer slots must be below 8"}
            }

            let buffer = try device.buffer(command.buffer)
            .vertex[command.slot] = {buffer.buffer, command.offset, command.stride}

        case .SetIndexBuffer:
            let buffer    = try device.buffer(command.buffer)
            let indexType = command.indexFormat == .U16 ? VkIndexType.VK_INDEX_TYPE_UINT16 : .VK_INDEX_TYPE_UINT32
            if buffer.buffer != .indexBuffer or
               command.offset != .indexOffset or
               indexType != .indexType
            {
                .indexBuffer = buffer.buffer
                .indexOffset = command.offset
                .indexType   = indexType
                vkd.vkCmdBindIndexBuffer(.commands, .indexBuffer, .indexOffset, .indexType)
                .counts.indexBufferBinds += 1
            }

        case .Draw:
            try .prepareDraw()
            .counts.draws += 1
            .counts.drawnInstances += 1
            vkd.vkCmdDraw(.commands, command.count, 1, command.first, 0)

        case .DrawIndexed:
            try .prepareDraw()
            let instances = command.instances ? command.instances : 1
            .counts.draws += 1
            .counts.drawnInstances += instances
            vkd.vkCmdDrawIndexed(.commands, command.count, instances, command.first, command.baseVertex, 0)

        case .DrawIndirect, .DrawIndexedIndirect:
            if not command.count
            {
                return
            }

            let buffer = try .indirectDrawArguments(ref command)
            try .prepareDraw()
            .counts.draws += 1
            if command.kind == .DrawIndirect
            {
                vkd.vkCmdDrawIndirect(.commands, buffer.buffer, command.offset, command.count, command.stride)
            }
            else
            {
                vkd.vkCmdDrawIndexedIndirect(.commands, buffer.buffer, command.offset, command.count, command.stride)
            }

        case .DrawMeshTasks, .DrawMeshTasksIndirect, .DrawMeshTasksIndirectCount:
            if not .pipeline or .pipeline.mesh == cast(VkShaderModule, 0)
            {
                fail Errors.BadParameterError{"a mesh draw has no mesh pipeline"}
            }

            try .prepareDraw()
            .counts.draws += 1
            switch command.kind
            {
            case .DrawMeshTasks:
                vkd.vkCmdDrawMeshTasksEXT!(.commands, command.groups[0], command.groups[1], command.groups[2])

            case .DrawMeshTasksIndirect:
                let buffer = try device.buffer(command.buffer)
                vkd.vkCmdDrawMeshTasksIndirectEXT!(.commands, buffer.buffer, command.offset, command.count, command.stride)

            default:
                let buffer = try device.buffer(command.buffer)
                let counts = try device.buffer(command.destination)
                vkd.vkCmdDrawMeshTasksIndirectCountEXT!(.commands, buffer.buffer, command.offset, counts.buffer, command.countOffset, command.count, command.stride)
            }

        case .DrawIndexedIndirectCount:
            if not command.count
            {
                return
            }

            let buffer = try .indirectDrawArguments(ref command)
            let counts = try .indirectBuffer(command.destination, command.countOffset, #sizeof(u32))
            try .prepareDraw()
            .counts.draws += 1
            vkd.vkCmdDrawIndexedIndirectCount(.commands, buffer.buffer, command.offset, counts.buffer, command.countOffset, command.count, command.stride)

        case .Dispatch, .DispatchIndirect:
            try .requireOutsidePass("a dispatch runs inside a pass")
            if not .pipeline or not .pipeline.compute
            {
                fail Errors.BadParameterError{"a dispatch has no compute pipeline"}
            }

            vkd.vkCmdBindPipeline(.commands, .VK_PIPELINE_BIND_POINT_COMPUTE, .pipeline.pipeline)
            .pushConstants()
            if command.kind == .Dispatch
            {
                try checkDispatchGroupCounts(command.groups, device.limits.maxComputeWorkGroupCount)
                vkd.vkCmdDispatch(.commands, command.groups[0], command.groups[1], command.groups[2])
            }
            else
            {
                let buffer = try device.buffer(command.buffer)
                vkd.vkCmdDispatchIndirect(.commands, buffer.buffer, command.offset)
            }

        case .SetPushConstants:
            if command.dataSize > MaxPushConstantBytesEncoder
            {
                fail Errors.BadParameterError{"push constants are larger than 128 bytes"}
            }

            .pushOffset = command.dataOffset
            .pushSize   = command.dataSize
            .pushDirty  = true

        case .Barrier:
            try .requireOutsidePass("a barrier is recorded inside a pass")
            try .barriers(.list.barriersOf(command))

        case .CopyBuffer:
            try .requireOutsidePass("a copy runs inside a pass")
            let source      = try device.buffer(command.buffer)
            let destination = try device.buffer(command.destination)
            if command.offset + command.size > source.size or command.dataOffset + command.size > destination.size
            {
                fail Errors.BadParameterError{"a buffer copy reaches past its buffers"}
            }

            var region = VkBufferCopy{srcOffset: command.offset, dstOffset: command.dataOffset, size: command.size}
            vkd.vkCmdCopyBuffer(.commands, source.buffer, destination.buffer, 1, ref region)

        case .CopyBufferToTexture:
            try .requireOutsidePass("a copy runs inside a pass")
            let source = try device.buffer(command.buffer)
            let view   = TextureView{command.texture, command.level, command.face, command.layer}
            let (texture, width, height) = try device.textureView(view)
            let copy   = try textureCopyArea(texture.format, width, height, command.region, command.offset, source.size)
            let layer  = arrayLayer(texture.dimension, view)

            with var region: VkBufferImageCopy
            {
                .bufferOffset     = command.offset
                .imageSubresource = {aspectMask: .VK_IMAGE_ASPECT_COLOR_BIT, mipLevel: command.level, baseArrayLayer: layer, layerCount: 1}
                .imageOffset      = {cast(s32, copy.area.x), cast(s32, copy.area.y), cast(s32, sliceOf(texture.dimension, view))}
                .imageExtent      = {copy.area.width, copy.area.height, 1}
            }

            vkd.vkCmdCopyBufferToImage(.commands, source.buffer, texture.image.image, .VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, ref region)

        case .SetRegion:
            if not .inPass
            {
                fail Errors.BadParameterError{"a region is set outside a pass"}
            }

            let region   = command.region
            var area     = VkRect2D{{cast(s32, region.x), cast(s32, region.y)}, {region.width, region.height}}
            var viewport = VkViewport{cast(f32, region.x), cast(f32, region.y), cast(f32, region.width), cast(f32, region.height), 0, 1}
            vkd.vkCmdSetViewport(.commands, 0, 1, ref viewport)
            vkd.vkCmdSetScissor(.commands, 0, 1, ref area)

        case .SetScissor:
            if not .inPass
            {
                fail Errors.BadParameterError{"a scissor is set outside a pass"}
            }

            let region = command.region.clippedTo(.passArea)
            var rect   = VkRect2D{{cast(s32, region.x), cast(s32, region.y)}, {region.width, region.height}}
            vkd.vkCmdSetScissor(.commands, 0, 1, ref rect)

        case .WriteTimestamp:
            try .requireBetweenPasses("a timestamp is written between the parts of a split pass")
            if not device.queues[.queueIndex].timestampMask
            {
                fail Errors.BadParameterError{"a timestamp is written on a queue without timestamps"}
            }

            let pool = try device.queryPool(command.pool)
            if pool.statistics
            {
                fail Errors.BadParameterError{"a timestamp write needs a timestamp query pool"}
            }

            if command.first >= pool.count
            {
                fail Errors.BadParameterError{"a timestamp is written past its query pool"}
            }

            vkd.vkCmdWriteTimestamp2(.commands, .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, pool.pool, command.first)

        case .ResetQueries:
            try .requireOutsidePass("queries are reset inside a pass")
            if .queueIndex and .queueIndex == device.kindQueue[cast(u32, QueueKind.Transfer)]
            {
                fail Errors.BadParameterError{"queries are reset on a copy queue"}
            }

            let pool = try device.queryPool(command.pool)
            if command.first + command.count > pool.count
            {
                fail Errors.BadParameterError{"the queries reset leave the query pool"}
            }

            vkd.vkCmdResetQueryPool(.commands, pool.pool, command.first, command.count)

        case .GenerateMipmaps:
            try .requireOutsidePass("mipmaps are built inside a pass")
            try .generateMipmaps(command.texture)

        case .BuildAccelerationStructure:
            try .requireOutsidePass("an acceleration structure is built inside a pass")
            try .buildStructure(command)
        }
    }

    mtd requireOutsidePass(message: string) fail
    {
        if .inPass
        {
            fail Errors.BadParameterError{message}
        }

        try .requireBetweenPasses("a command runs between the parts of a split pass")
    }

    // Checks that the pass beginning at command `index` begins outside a pass, and where it may:
    // between the parts of a split pass, only the part that resumes it begins.
    mtd beginOutsidePass(message: string, index: u64) fail
    {
        if .inPass
        {
            fail Errors.BadParameterError{message}
        }

        if index == .resumedBegin
        {
            .betweenParts = false
        }

        try .requireBetweenPasses("a pass begins between the parts of a split pass")
    }

    // Fails when a GPU command would run between a suspended part of a pass and its resumption,
    // where only state changes may come.
    mtd requireBetweenPasses(message: string) fail
    {
        if .betweenParts
        {
            fail Errors.BadParameterError{message}
        }
    }

    mtd beginRendering(info: *const VkRenderingInfo, index: u64)
    {
        .device.vkd.vkCmdBeginRendering(.commands, info)

        // A query in a split pass begins and ends in its own rendering instance.
        let splitBegin = .list.isResumed() ? .resumedBegin : .suspendedBegin
        if index == splitBegin and .statisticsPool != cast(VkQueryPool, 0)
        {
            .beginStatistics()
        }
    }

    // Finds the end of the last pass of the list when no draw or dispatch follows it: the pipeline
    // statistics of the list stop there, before a custom resolve.
    mtd findStatisticsEnd()
    {
        for command, index in .list.commands
        {
            switch command.kind
            {
            case .EndPass: .statisticsEnd = index

            case .Draw, .DrawIndexed, .DrawIndirect, .DrawIndexedIndirect,
                 .DrawIndexedIndirectCount, .Dispatch, .DispatchIndirect,
                 .DrawMeshTasks, .DrawMeshTasksIndirect, .DrawMeshTasksIndirectCount:
                .statisticsEnd = Swag.U64.Max

            default: break
            }
        }
    }

    mtd beginStatistics()
    {
        .device.vkd.vkCmdBeginQuery(.commands, .statisticsPool, .statisticsIndex, cast(VkQueryControlFlags, 0))
        .statisticsActive = true
    }

    mtd endStatistics()
    {
        .device.vkd.vkCmdEndQuery(.commands, .statisticsPool, .statisticsIndex)
        .statisticsActive = false
    }

    // Finds the begin commands of the parts of split passes: the first one of a resumed list
    // resumes the pass of the previous list, the last one of a suspended list is suspended.
    mtd findParts() fail
    {
        let list = .list
        if not list.isResumed() and not list.isSuspended()
        {
            return
        }

        for command, index in list.commands
        {
            switch command.kind
            {
            case .BeginPass, .BeginTexturePass, .BeginDepthPass:
                if list.isResumed() and .resumedBegin == Swag.U64.Max
                {
                    .resumedBegin = index
                }

                if list.isSuspended()
                {
                    .suspendedBegin = index
                }

            default:
                break
            }
        }

        if (list.isResumed() and .resumedBegin == Swag.U64.Max) or (list.isSuspended() and .suspendedBegin == Swag.U64.Max)
        {
            fail Errors.BadParameterError{"a command list that suspends or resumes a pass begins no pass"}
        }

        .betweenParts = list.isResumed()
    }

    // Returns the flags of the pass that begins at command `index`: resumed, suspended or both.
    mtd passFlags(index: u64)->VkRenderingFlags
    {
        var result: VkRenderingFlags = cast(VkRenderingFlags, 0)
        if index == .resumedBegin
        {
            result |= .VK_RENDERING_RESUMING_BIT
        }

        if index == .suspendedBegin
        {
            result |= .VK_RENDERING_SUSPENDING_BIT
        }

        return result
    }

    // Begins a pass over a target.
    mtd beginPass(command: Command, index: u64) fail
    {
        let device = .device
        let target = try device.target(command.target)

        // The multisampled images keep their layout between passes; passes only order their
        // writes. A resumed part continues the pass whose writes the barrier ordered.
        let multisampled = target.msaa[0].image != cast(VkImage, 0)
        if multisampled and index != .resumedBegin
        {
            let info = stateInfo(.ColorTarget, .All, .device.meshShaders)
            var images: Array!{VkImageMemoryBarrier2}
            for color in target.desc.colorCount
            {
                with var barrier: VkImageMemoryBarrier2
                {
                    .srcStageMask        = info.stages
                    .srcAccessMask       = .VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT
                    .dstStageMask        = info.stages
                    .dstAccessMask       = info.access
                    .oldLayout           = info.layout
                    .newLayout           = info.layout
                    .srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED
                    .dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED
                    .image               = target.msaa[color].image
                    .subresourceRange    = {aspectMask: .VK_IMAGE_ASPECT_COLOR_BIT, levelCount: 1, layerCount: 1}
                }

                images.add(barrier)
            }

            device.emitBarriers(.commands, images.toSlice(), [], .graphics)
        }

        let load = command.keep ? VkAttachmentLoadOp.VK_ATTACHMENT_LOAD_OP_LOAD : .VK_ATTACHMENT_LOAD_OP_CLEAR
        var colors:  [MaxColorImages] VkRenderingAttachmentInfo
        var formats: VulkanPassFormats
        for color in target.desc.colorCount
        {
            with let attachment = ref colors[color]
            {
                .sType       = .VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO
                .imageView   = multisampled ? target.msaa[color].view : target.colors[color].view
                .imageLayout = .VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL
                .loadOp      = load
                .storeOp     = .VK_ATTACHMENT_STORE_OP_STORE
                .clearValue.color.float32 = [command.clearColor.x, command.clearColor.y, command.clearColor.z, command.clearColor.w]
            }

            // A custom resolve of color image zero runs once the last part of the pass ends.
            if multisampled and (color != 0 or not target.desc.resolve.isValid())
            {
                let integer = target.desc.colorFormat(color).isInteger()
                colors[color].resolveMode        = integer ? .VK_RESOLVE_MODE_SAMPLE_ZERO_BIT : .VK_RESOLVE_MODE_AVERAGE_BIT
                colors[color].resolveImageView   = target.colors[color].view
                colors[color].resolveImageLayout = .VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL
            }

            formats.formats[color] = target.colors[color].format
        }

        formats.count = target.desc.colorCount
        with var depth: VkRenderingAttachmentInfo
        {
            .imageView   = target.depth.view
            .imageLayout = .VK_IMAGE_LAYOUT_DEPTH_ATTACHMENT_OPTIMAL
            .loadOp      = command.clearKeptDepth ? .VK_ATTACHMENT_LOAD_OP_CLEAR : load
            .storeOp     = .VK_ATTACHMENT_STORE_OP_STORE
        }

        // A region pass clears and draws the region alone: the render area bounds the clear, the
        // viewport and the scissor bound the draws.
        let region = command.region
        var area   = VkRect2D{{0, 0}, {target.desc.width, target.desc.height}}
        if region.width
        {
            if multisampled or
               region.x + region.width > target.desc.width or
               region.y + region.height > target.desc.height
            {
                fail Errors.BadParameterError{"a region pass draws into a region of a single-sample target"}
            }

            area = {{cast(s32, region.x), cast(s32, region.y)}, {region.width, region.height}}
        }

        depth.clearValue.depthStencil.depth = command.clearDepth
        with var info: VkRenderingInfo
        {
            .flags                = me.passFlags(index)
            .renderArea           = area
            .layerCount           = 1
            .colorAttachmentCount = target.desc.colorCount
            .pColorAttachments    = colors.buffer
            .pDepthAttachment     = ref depth
        }

        .beginRendering(ref info, index)
        .enterPass(target.desc.width, target.desc.height, formats, target.desc.samples, true)
        if region.width
        {
            .passArea = region
            var viewport = VkViewport{cast(f32, area.offset.x), cast(f32, area.offset.y), cast(f32, area.extent.width), cast(f32, area.extent.height), 0, 1}
            device.vkd.vkCmdSetViewport(.commands, 0, 1, ref viewport)
            device.vkd.vkCmdSetScissor(.commands, 0, 1, ref area)
        }

        .resolveAtEnd = multisampled and target.desc.resolve.isValid() and index != .suspendedBegin ? command.target : TargetHandle{}
    }

    // Resolves color image zero of `handle` with the pipeline of its description: one full-screen
    // triangle in a pass of its own, which reads the multisampled image through the texture table
    // entry the push constants name ([[Gpu.ResolveConstants]]).
    // The multisampled image leaves its attachment layout only while the resolve reads it. The
    // resolved image stays in `ColorTarget`, written by a color attachment as an average resolve
    // writes it, so the barriers that follow the pass order its readers.
    mtd resolveSamples(handle: TargetHandle) fail
    {
        let device   = .device
        let target   = try device.target(handle)
        let samples  = ref target.msaa[0]
        let resolved = ref target.colors[0]
        with var barrier: VkImageMemoryBarrier2
        {
            .srcStageMask  = .VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT
            .srcAccessMask = .VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT
            .dstStageMask  = .VK_PIPELINE_STAGE_2_FRAGMENT_SHADER_BIT

            // Use the shader-read mask so Intel Arc sees color writes from the latest pass.
            .dstAccessMask       = .VK_ACCESS_2_SHADER_READ_BIT
            .oldLayout           = .VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL
            .newLayout           = .VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL
            .srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED
            .dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED
            .image               = samples.image
            .subresourceRange    = {aspectMask: .VK_IMAGE_ASPECT_COLOR_BIT, levelCount: 1, layerCount: 1}
        }

        var barriers: Array!{VkImageMemoryBarrier2}
        barriers.add(barrier)
        device.emitBarriers(.commands, barriers.toSlice(), [], .graphics)

        with var color: VkRenderingAttachmentInfo
        {
            .sType       = .VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO
            .imageView   = resolved.view
            .imageLayout = .VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL
            .loadOp      = .VK_ATTACHMENT_LOAD_OP_DONT_CARE
            .storeOp     = .VK_ATTACHMENT_STORE_OP_STORE
        }

        with var info: VkRenderingInfo
        {
            .renderArea           = {{0, 0}, {target.desc.width, target.desc.height}}
            .layerCount           = 1
            .colorAttachmentCount = 1
            .pColorAttachments    = ref color
        }

        var formats: VulkanPassFormats
        formats.formats[0] = resolved.format
        formats.count      = 1
        device.vkd.vkCmdBeginRendering(.commands, ref info)
        .enterPass(target.desc.width, target.desc.height, formats, 1, false)

        // The draw borrows the pipeline and the push constants of the list, and gives them back.
        let pipeline = .pipeline
        .pipeline = try device.pipeline(target.desc.resolve)
        try .prepareDraw()
        var constants = ResolveConstants{samples: target.samples}
        device.vkd.vkCmdPushConstants(.commands, device.bindless.layout, device.pushStages, 0, #sizeof(ResolveConstants), ref constants)
        .counts.pushConstantWrites += 1
        device.vkd.vkCmdDraw(.commands, 3, 1, 0, 0)
        .counts.draws += 1
        .counts.drawnInstances += 1
        device.vkd.vkCmdEndRendering(.commands)
        .inPass    = false
        .pipeline  = pipeline
        .pushDirty = true

        barriers[0].srcStageMask  = .VK_PIPELINE_STAGE_2_FRAGMENT_SHADER_BIT
        barriers[0].srcAccessMask = .VK_ACCESS_2_NONE
        barriers[0].dstStageMask  = .VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT
        barriers[0].dstAccessMask = .VK_ACCESS_2_COLOR_ATTACHMENT_READ_BIT | .VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT
        barriers[0].oldLayout     = .VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL
        barriers[0].newLayout     = .VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL
        device.emitBarriers(.commands, barriers.toSlice(), [], .graphics)
    }

    // Begins a pass over one level and face of a texture, or over one view of each of several
    // textures of the same size.
    mtd beginTexturePass(command: Command, index: u64) fail
    {
        let device = .device
        var views: Array!{TextureView}
        let listed = .list.viewsOf(command)
        if listed.count
        {
            views.add(listed)
        }
        else
        {
            views.add(TextureView{command.texture, command.level, command.face, command.layer})
        }

        if views.count > MaxColorImages
        {
            fail Errors.BadParameterError{"a texture pass draws into more than four textures"}
        }

        var colors:        [MaxColorImages] VkRenderingAttachmentInfo
        var formats:       VulkanPassFormats
        var width, height: u32
        for view, slot in views
        {
            let (texture, viewWidth, viewHeight) = try device.textureView(view)
            if not texture.renderable or
               texture.format == .Depth32Float or
               texture.dimension == .Texture3D
            {
                fail Errors.BadParameterError{"a texture pass draws into a texture that is not a renderable color texture of one or several 2D images"}
            }

            if slot and (viewWidth != width or viewHeight != height)
            {
                fail Errors.BadParameterError{"the textures of a texture pass differ in size"}
            }

            width  = viewWidth
            height = viewHeight
            let layer    = arrayLayer(texture.dimension, view)
            let viewSlot = view.level * texture.image.faces + layer
            let passView = try device.passView(texture, viewSlot, view.level, layer)

            with let attachment = ref colors[slot]
            {
                .sType       = .VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO
                .imageView   = passView
                .imageLayout = .VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL
                .loadOp      = command.keep ? .VK_ATTACHMENT_LOAD_OP_LOAD : .VK_ATTACHMENT_LOAD_OP_CLEAR
                .storeOp     = .VK_ATTACHMENT_STORE_OP_STORE
                .clearValue.color.float32 = [command.clearColor.x, command.clearColor.y, command.clearColor.z, command.clearColor.w]
            }

            formats.formats[slot] = texture.image.format
        }

        var depth: VkRenderingAttachmentInfo
        if command.target.isValid()
        {
            let target = try device.target(command.target)
            if target.desc.samples != 1 or target.desc.width != width or target.desc.height != height
            {
                fail Errors.BadParameterError{"a texture pass needs a single-sample depth target of the same size"}
            }

            depth = {imageView: target.depth.view, imageLayout: .VK_IMAGE_LAYOUT_DEPTH_READ_ONLY_OPTIMAL,
                     loadOp: .VK_ATTACHMENT_LOAD_OP_LOAD, storeOp: .VK_ATTACHMENT_STORE_OP_NONE}
        }

        formats.count = cast(u32, views.count)
        with var info: VkRenderingInfo
        {
            .flags                = me.passFlags(index)
            .renderArea           = {{0, 0}, {width, height}}
            .layerCount           = 1
            .colorAttachmentCount = formats.count
            .pColorAttachments    = colors.buffer
        }

        if command.target.isValid()
        {
            info.pDepthAttachment = ref depth
        }

        .beginRendering(ref info, index)
        let hasDepth = command.target.isValid()
        .enterPass(width, height, formats, 1, hasDepth, readOnlyDepth: hasDepth)
    }

    // Begins a pass that draws depth only into a region of a depth texture, after clearing it
    // unless the command keeps its depths.
    mtd beginDepthPass(command: Command, index: u64) fail
    {
        let device = .device
        let view   = TextureView{command.texture, command.level, command.face, command.layer}
        let (texture, width, height) = try device.textureView(view)
        let layer  = arrayLayer(texture.dimension, view)
        if not texture.renderable or texture.format != .Depth32Float
        {
            fail Errors.BadParameterError{"a depth pass draws into a texture that is not a renderable depth texture"}
        }

        let region = command.region
        let right  = region.width ? region.x + region.width : width
        let bottom = region.height ? region.y + region.height : height
        if region.x >= right or region.y >= bottom or right > width or bottom > height
        {
            fail Errors.BadParameterError{"a depth pass region passes the edge of its level"}
        }

        let passView = try device.passView(texture, command.level * texture.image.faces + layer, command.level, layer)

        // The render area bounds the clear; the viewport and the scissor bound the draws. Rows of
        // a level go down from the first one, as clip space maps them, so the region maps directly.
        let area = VkRect2D{{cast(s32, region.x), cast(s32, region.y)}, {right - region.x, bottom - region.y}}
        with var depth: VkRenderingAttachmentInfo
        {
            .imageView   = passView
            .imageLayout = .VK_IMAGE_LAYOUT_DEPTH_ATTACHMENT_OPTIMAL
            .loadOp      = command.keep ? .VK_ATTACHMENT_LOAD_OP_LOAD : .VK_ATTACHMENT_LOAD_OP_CLEAR
            .storeOp     = .VK_ATTACHMENT_STORE_OP_STORE
        }

        depth.clearValue.depthStencil.depth = command.clearDepth
        with var info: VkRenderingInfo
        {
            .flags            = me.passFlags(index)
            .renderArea       = area
            .layerCount       = 1
            .pDepthAttachment = ref depth
        }

        .beginRendering(ref info, index)
        .enterPass(width, height, {}, 1, true)
        .passArea = {cast(u32, area.offset.x), cast(u32, area.offset.y), area.extent.width, area.extent.height}
        var viewport = VkViewport{cast(f32, area.offset.x), cast(f32, area.offset.y), cast(f32, area.extent.width), cast(f32, area.extent.height), 0, 1}
        device.vkd.vkCmdSetViewport(.commands, 0, 1, ref viewport)
        device.vkd.vkCmdSetScissor(.commands, 0, 1, ref area)
        if command.dataSize == #sizeof(Vector2)
        {
            var bias: Vector2
            Memory.copy(ref bias, unwrap .list.data.buffer + command.dataOffset, #sizeof(Vector2))
            device.vkd.vkCmdSetDepthBias(.commands, bias.x, 0, bias.y)
        }
    }

    // Records the state of a pass that began, and its viewport.
    mtd enterPass(width, height: u32, formats: VulkanPassFormats, samples: u32, depth: bool, readOnlyDepth: bool = false)
    {
        .inPass        = true
        .passFormats   = formats
        .passArea      = {0, 0, width, height}
        .passSamples   = samples
        .passDepth     = depth
        .readOnlyDepth = readOnlyDepth
        .bound         = cast(VkPipeline, 0)
        .variantOf     = null
        .frontFaceSet  = false
        var viewport = VkViewport{width: cast(f32, width), height: cast(f32, height), maxDepth: 1}
        var scissor  = VkRect2D{{0, 0}, {width, height}}
        .device.vkd.vkCmdSetViewport(.commands, 0, 1, ref viewport)
        .device.vkd.vkCmdSetScissor(.commands, 0, 1, ref scissor)
    }

    // Binds what a draw reads: the pipeline variant of the pass, vertex buffers and the push
    // constants.
    mtd prepareDraw() fail
    {
        let device = .device
        if not .inPass
        {
            fail Errors.BadParameterError{"a draw runs outside a pass"}
        }

        if not .pipeline or .pipeline.compute
        {
            fail Errors.BadParameterError{"a draw has no graphics pipeline"}
        }

        let pipeline = .pipeline
        if .variantOf != pipeline
        {
            if .readOnlyDepth and pipeline.depthTest and pipeline.depthWrite
            {
                fail Errors.BadParameterError{"a texture pass with borrowed depth requires a pipeline with depth writes disabled"}
            }

            let variant = try device.drawVariant(pipeline, .passFormats, .passSamples, .passDepth)
            if variant != .bound
            {
                device.vkd.vkCmdBindPipeline(.commands, .VK_PIPELINE_BIND_POINT_GRAPHICS, variant)

                // Dynamic vertex bindings must be replayed when the pipeline's input layout changes.
                if not .variantOf or not Slice.equals(.variantOf.attributes.toSlice(), pipeline.attributes.toSlice())
                {
                    for ref binding in .boundVertex
                    {
                        binding.buffer = cast(VkBuffer, 0)
                    }
                }

                .bound = variant
                if not pipeline.dynamicFrontFace
                {
                    .frontFaceSet = false
                }

                .counts.pipelineBinds += 1
            }

            .variantOf = pipeline
        }

        if pipeline.dynamicFrontFace and (not .frontFaceSet or .boundMirrored != .mirrored)
        {
            // Vulkan uses the opposite winding to Prism's viewport convention.
            let front = .mirrored ? VkFrontFace.VK_FRONT_FACE_COUNTER_CLOCKWISE : VkFrontFace.VK_FRONT_FACE_CLOCKWISE
            device.vkd.vkCmdSetFrontFace(.commands, front)
            .boundMirrored = .mirrored
            .frontFaceSet  = true
        }

        for attribute in pipeline.attributes
        {
            let slot    = attribute.slot
            let binding = .vertex[slot]
            if binding.buffer == cast(VkBuffer, 0)
            {
                fail Errors.BadParameterError{"a draw reads a vertex buffer slot that has no buffer"}
            }

            let bound = .boundVertex[slot]
            if bound.buffer == binding.buffer and
               bound.offset == binding.offset and
               bound.stride == binding.stride
            {
                continue
            }

            var offset = binding.offset
            var stride = cast(u64, binding.stride)
            device.vkd.vkCmdBindVertexBuffers2(.commands, slot, 1, ref binding.buffer, ref offset, null, ref stride)
            .boundVertex[slot]        = binding
            .counts.vertexBufferBinds += 1
        }

        .pushConstants()
    }

    // Initializes the constants at first use, then records changes.
    mtd pushConstants()
    {
        let device = .device
        if not .pushCleared
        {
            // Writing all stages before a statistics query can make lavapipe update an unbound compute shader.
            var zeros: [MaxPushConstantBytesEncoder] u8
            device.vkd.vkCmdPushConstants(.commands, device.bindless.layout, device.pushStages, 0, MaxPushConstantBytesEncoder, ref zeros)
            .pushCleared = true
        }

        if not .pushDirty or not .pushSize
        {
            return
        }

        device.vkd.vkCmdPushConstants(.commands, device.bindless.layout, device.pushStages, 0, cast(u32, .pushSize), unwrap .list.data.buffer + .pushOffset)
        .pushDirty = false
        .counts.pushConstantWrites += 1
    }

    // Records the barriers of one `Barrier` command, from the states they name. The record is left
    // alone: [[Gpu.VulkanDevice.recordList]] moved it before the translation.
    mtd barriers(barriers: [..] const Barrier) fail
    {
        let device = .device
        var images:  Array!{VkImageMemoryBarrier2}
        var buffers: Array!{VkBufferMemoryBarrier2}
        for barrier in barriers
        {
            // With one queue family, a queue transfer is an ordinary barrier: its release does the
            // work and its acquisition only checks the state.
            let fromFamily  = device.queues[device.kindQueue[cast(u32, barrier.fromQueue)]].family
            let toFamily    = device.queues[device.kindQueue[cast(u32, barrier.toQueue)]].family
            let family      = device.queues[.queueIndex].family
            let transfer    = fromFamily != toFamily
            var ownership   = transfer
            let imageCount  = images.count
            let bufferCount = buffers.count

            switch barrier.resource
            {
            case .Buffer:
                let buffer = try device.buffer(barrier.buffer)
                device.transitionBuffer(ref buffers, buffer, barrier.after, barrier.afterStages, barrier.before, useBefore: true, record: false, transfer: transfer, aliased: barrier.aliased)

            case .Texture:
                let texture = try device.texture(barrier.texture)
                let image   = ref texture.image
                ownership = transfer and not image.concurrent

                // For a shared image the semaphore orders the queues. The release handles the
                // layout transition once, leaving the acquire with the layout already in place.
                if transfer and not ownership and family == toFamily
                {
                    continue
                }

                let level = barrier.level
                let face  = barrier.face
                if level >= image.levels or face >= image.faces
                {
                    fail Errors.BadParameterError{"a barrier names a level or a face the texture does not have"}
                }

                let levels = barrier.levelCount ? Math.min(barrier.levelCount, image.levels - level) : image.levels - level
                let faces  = barrier.faceCount ? Math.min(barrier.faceCount, image.faces - face) : image.faces - face
                device.transitionImage(ref images, image, level, levels, face, faces, barrier.after, barrier.afterStages, barrier.discardContent, barrier.before, useBefore: true, record: false, transfer: ownership, aliased: barrier.aliased)

            case .Target:

                // The color images of a target change state together.
                let target = try device.target(barrier.target)
                let count  = barrier.aspect == .Color ? target.desc.colorCount : 1

                // A placed multisample image starts undefined too. Its layout stays in
                // ColorTarget after the first drawing pass, even when the resolve is sampled.
                let discardMsaa = target.desc.samples > 1 and
                                  barrier.aspect == .Color and
                                  barrier.after == .ColorTarget and
                                  barrier.discardContent and
                                  not transfer
                for index in count
                {
                    let image = barrier.aspect == .Color ? ref target.colors[index] : ref target.depth
                    device.transitionImage(ref images, image, 0, 1, 0, 1, barrier.after, barrier.afterStages, barrier.discardContent, barrier.before, useBefore: true, record: false, transfer: transfer, aliased: barrier.aliased)
                    if discardMsaa
                    {
                        device.transitionImage(ref images, ref target.msaa[index], 0, 1, 0, 1, .ColorTarget, .All, true, .ColorTarget, useBefore: true, record: false, aliased: barrier.aliased)
                    }
                }

            case .AccelerationStructure:
                let structure = try device.structure(barrier.structure)
                ownership = transfer and not structure.concurrent
                if transfer and not ownership and family == toFamily
                {
                    continue
                }

                device.transitionStructure(ref buffers, structure, barrier.after, barrier.afterStages, barrier.before, useBefore: true, record: false, transfer: ownership)
            }

            // A queue-family transfer needs a release and an acquire even in the same state.
            if ownership
            {
                for index in imageCount until images.count
                {
                    images[index].srcQueueFamilyIndex = fromFamily
                    images[index].dstQueueFamilyIndex = toFamily
                    if family == toFamily
                    {
                        images[index].srcStageMask  = .VK_PIPELINE_STAGE_2_NONE
                        images[index].srcAccessMask = .VK_ACCESS_2_NONE
                    }
                    else
                    {
                        images[index].dstStageMask  = .VK_PIPELINE_STAGE_2_NONE
                        images[index].dstAccessMask = .VK_ACCESS_2_NONE
                    }
                }

                for index in bufferCount until buffers.count
                {
                    buffers[index].srcQueueFamilyIndex = fromFamily
                    buffers[index].dstQueueFamilyIndex = toFamily
                    if family == toFamily
                    {
                        buffers[index].srcStageMask  = .VK_PIPELINE_STAGE_2_NONE
                        buffers[index].srcAccessMask = .VK_ACCESS_2_NONE
                    }
                    else
                    {
                        buffers[index].dstStageMask  = .VK_PIPELINE_STAGE_2_NONE
                        buffers[index].dstAccessMask = .VK_ACCESS_2_NONE
                    }
                }
            }
        }

        device.emitBarriers(.commands, images.toSlice(), buffers.toSlice(), .graphics)
    }

    mtd const indirectDrawArguments(command: *const Command)->*const VulkanBuffer fail
        where result from me
    {
        let device = .device
        let counted = command.kind == .DrawIndexedIndirectCount
        if counted and not device.indirectCount
        {
            fail Errors.BadParameterError{"the Vulkan device has no counted indexed indirect draws"}
        }

        if command.count > 1 and not device.multiDrawIndirect
        {
            fail Errors.BadParameterError{"the Vulkan device accepts one draw record per indirect command"}
        }

        if command.count > device.limits.maxDrawIndirectCount
        {
            fail Errors.BadParameterError{Errors.mkString(Format.toString("the indirect draw requests % records, exceeding the device limit of %",
                                                                          command.count, device.limits.maxDrawIndirectCount))}
        }

        let recordBytes = command.kind == .DrawIndirect ? #sizeof(VkDrawIndirectCommand) : #sizeof(VkDrawIndexedIndirectCommand)
        if (counted or command.count > 1) and (command.stride < recordBytes or command.stride % #sizeof(u32))
        {
            fail Errors.BadParameterError{Errors.mkString(Format.toString("the indirect draw stride of % bytes needs at least % bytes and alignment to four bytes",
                                                                          command.stride, recordBytes))}
        }

        let bytes = cast(u64, command.count - 1) * command.stride + recordBytes
        return try .indirectBuffer(command.buffer, command.offset, bytes)
    }

    mtd const indirectBuffer(handle: BufferHandle, offset, bytes: u64)->*const VulkanBuffer fail
        where result from me
    {
        let buffer = try .device.buffer(handle)
        if not buffer.usage.has(.Indirect)
        {
            fail Errors.BadParameterError{"the indirect argument buffer was created without indirect usage"}
        }

        if offset % #sizeof(u32)
        {
            fail Errors.BadParameterError{"the indirect argument offset needs four-byte alignment"}
        }

        if offset > buffer.size or bytes > buffer.size - offset
        {
            fail Errors.BadParameterError{"the indirect arguments reach past their buffer"}
        }

        return buffer
    }

    // Builds every level of a texture from its first one by blits; every level is in `CopyDest`
    // before and after.
    mtd generateMipmaps(handle: TextureHandle) fail
    {
        let device  = .device
        let texture = try device.texture(handle)
        device.recordMipmaps(.commands, ref texture.image, .graphics, record: false)
    }
}

const MaxPushConstantBytesEncoder = 128_u32

impl VulkanDevice
{
    // Records the blits that build every level of `image` from its first; every level is in
    // `CopyDest` before and after. Without `record`, the states come from that contract and the
    // record is left alone.
    mtd recordMipmaps(commands: VkCommandBuffer, image: *VulkanImage, graphics: bool = true, record: bool = true)
    {
        for level in 1 until image.levels
        {
            var toSource: Array!{VkImageMemoryBarrier2}
            .transitionImage(ref toSource, image, level - 1, 1, 0, image.faces, .CopySource, .All, false, .CopyDest, not record, record)
            .emitBarriers(commands, toSource.toSlice(), [], graphics)

            let width  = cast(s32, Math.max(image.width >> (level - 1), 1))
            let height = cast(s32, Math.max(image.height >> (level - 1), 1))
            with var blit: VkImageBlit
            {
                .srcSubresource = {aspectMask: .VK_IMAGE_ASPECT_COLOR_BIT, mipLevel: level - 1, layerCount: image.faces}
                .dstSubresource = {aspectMask: .VK_IMAGE_ASPECT_COLOR_BIT, mipLevel: level, layerCount: image.faces}
            }

            let depth = cast(s32, Math.max(image.depth >> (level - 1), 1))
            blit.srcOffsets[1] = {width, height, depth}
            blit.dstOffsets[1] = {Math.max(width / 2, 1), Math.max(height / 2, 1), Math.max(depth / 2, 1)}
            .vkd.vkCmdBlitImage(commands, image.image, .VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, image.image, .VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, ref blit, .VK_FILTER_LINEAR)
        }

        if image.levels > 1
        {
            var toDest: Array!{VkImageMemoryBarrier2}
            .transitionImage(ref toDest, image, 0, image.levels - 1, 0, image.faces, .CopyDest, .All, false, .CopySource, not record, record)
            .emitBarriers(commands, toDest.toSlice(), [], graphics)
        }
    }

    // Returns the variant of `pipeline` for a pass of these formats, for a translation that may run
    // beside others.
    mtd drawVariant(pipeline: *VulkanPipeline, colors: VulkanPassFormats, samples: u32, depth: bool)->VkPipeline fail
    {
        // The prebuilt entry remains valid while the submitted lists record. Other formats
        // can grow the variant array, so their lookup and creation still share the lock.
        let ready = ref pipeline.prebuiltVariant
        if ready.pipeline != cast(VkPipeline, 0) and ready.samples == samples and ready.depth == depth and ready.colors == colors
        {
            return ready.pipeline
        }

        Sync.scopedLock(ref .encodeLock)
        return try .variant(pipeline, colors, samples, depth)
    }

    // Returns the view a pass draws into: level `level` and layer `layer` of `texture`, at `slot`
    // of its pass views, created on first use.
    mtd passView(texture: *VulkanTexture, slot, level, layer: u32)->VkImageView fail
    {
        Sync.scopedLock(ref .encodeLock)
        if texture.passViews[slot] == cast(VkImageView, 0)
        {
            texture.passViews[slot] = try .createView(texture.image, .VK_IMAGE_VIEW_TYPE_2D, level, 1, layer, 1)
        }

        return texture.passViews[slot]
    }
}
