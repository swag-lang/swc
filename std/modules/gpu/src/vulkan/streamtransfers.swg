#global internal

using Core, Vulkan

// Asset transfers use the graphics queue's ordering with their own recording pools and timeline.
enum VulkanStreamCopyKind
{
    Buffer
    ClearBuffer
    BufferPrefix
    Image
    Preserve
    Mipmaps
}

struct VulkanStreamStaging
{
    buffer: VkBuffer
    offset: u64
    mapped: maybe [*] u8
}

struct VulkanStreamCopy
{
    kind:          VulkanStreamCopyKind
    staging:       VulkanStreamStaging
    flush:         VkMappedMemoryRange
    bytes:         [..] const u8 = []
    buffer:        VkBuffer
    offset:        u64
    size:          u64
    ordered:       bool
    independent:   bool     // No earlier submission to another queue can access the copied data.
    image:         VkImage
    source:        VkImage
    sourceBuffer:  VkBuffer
    imageRegion:   VkBufferImageCopy
    preserved:     VkImageCopy
    layout:        VkImageLayout
    sampledLayout: VkImageLayout
    sourceLayout:  VkImageLayout
    scratch:       VulkanStreamStaging
    levels:        u32
}

struct VulkanStreamChunk
{
    data:     VulkanChunk
    sequence: u64
}

struct VulkanStreamRecording
{
    pool:     VkCommandPool
    commands: VkCommandBuffer
    stamps:   VkQueryPool     // Times of the start and the end of the copies, null on a queue without a clock.
}

#[Swag.NoCopy]
public struct VulkanStreamBatch
{
    device:    maybe *VulkanDevice
    work:      Swag.Work
    sequence:  u64
    submitted: bool     // Read by the owner after the recording work returns.
    recording: u32
    commands:  VkCommandBuffer
    copies:    Array!{VulkanStreamCopy}
    releases:  Array!{func||()}
    payloads:  Array!{Array!{u8}}
}

impl VulkanStreamBatch
{
    mtd transition(image: VkImage, range: VkImageSubresourceLayers, before, after: VkImageLayout)
    {
        let vk              = unwrap .device
        let beforeUndefined = before == .VK_IMAGE_LAYOUT_UNDEFINED
        let barrier         = VkImageMemoryBarrier2{srcStageMask: beforeUndefined ? .VK_PIPELINE_STAGE_2_NONE : .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
                                                    srcAccessMask: beforeUndefined ? .VK_ACCESS_2_NONE : .VK_ACCESS_2_MEMORY_READ_BIT | .VK_ACCESS_2_MEMORY_WRITE_BIT,
                                                    dstStageMask: .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
                                                    dstAccessMask: .VK_ACCESS_2_MEMORY_READ_BIT | .VK_ACCESS_2_MEMORY_WRITE_BIT,
                                                    oldLayout: before, newLayout: after, image: image,
                                                    srcQueueFamilyIndex: VK_QUEUE_FAMILY_IGNORED, dstQueueFamilyIndex: VK_QUEUE_FAMILY_IGNORED,
                                                    subresourceRange: {aspectMask: range.aspectMask, baseMipLevel: range.mipLevel, levelCount: 1,
                                                                       baseArrayLayer: range.baseArrayLayer, layerCount: range.layerCount}}
        let dependency = VkDependencyInfo{imageMemoryBarrierCount: 1, pImageMemoryBarriers: ref barrier}
        vk.vkd.vkCmdPipelineBarrier2(.commands, ref dependency)
    }

    mtd barrier()
    {
        let barrier = VkMemoryBarrier2{srcStageMask: .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, dstStageMask: .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
                                       srcAccessMask: .VK_ACCESS_2_MEMORY_READ_BIT | .VK_ACCESS_2_MEMORY_WRITE_BIT,
                                       dstAccessMask: .VK_ACCESS_2_MEMORY_READ_BIT | .VK_ACCESS_2_MEMORY_WRITE_BIT}
        let dependency = VkDependencyInfo{memoryBarrierCount: 1, pMemoryBarriers: ref barrier}
        .device!.vkd.vkCmdPipelineBarrier2(.commands, ref dependency)
    }

    mtd record() fail
    {
        let vk    = unwrap .device
        .commands = try vk.prepareStreamRecording(.recording)
        let begin = VkCommandBufferBeginInfo{flags: .VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT}
        try check(vk.vkd.vkBeginCommandBuffer(.commands, ref begin), "vkBeginCommandBuffer")
        .barrier()
        let stamps = vk.streamRecordings[.recording].stamps
        let timed  = stamps != cast(VkQueryPool, 0)
        if timed
        {
            vk.vkd.vkCmdResetQueryPool(.commands, stamps, 0, 2)
            vk.vkd.vkCmdWriteTimestamp2(.commands, .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, stamps, 0)
        }

        for ref copy in .copies
        {
            if copy.bytes.count
            {
                Memory.copy(unwrap copy.staging.mapped, copy.bytes.buffer, copy.bytes.count)
            }

            if copy.flush.memory != cast(VkDeviceMemory, 0)
            {
                try check(vk.vkd.vkFlushMappedMemoryRanges(vk.device, 1, ref copy.flush), "vkFlushMappedMemoryRanges")
            }

            if copy.ordered
            {
                .barrier()
            }

            switch copy.kind
            {
            case .Buffer:
                let region = VkBufferCopy{srcOffset: copy.staging.offset, dstOffset: copy.offset, size: copy.size}
                vk.vkd.vkCmdCopyBuffer(.commands, copy.staging.buffer, copy.buffer, 1, ref region)

            case .ClearBuffer:
                vk.vkd.vkCmdFillBuffer(.commands, copy.buffer, copy.offset, copy.size, 0)

            case .BufferPrefix:
                let region = VkBufferCopy{size: copy.size}
                vk.vkd.vkCmdCopyBuffer(.commands, copy.sourceBuffer, copy.buffer, 1, ref region)

            case .Image:
                var staging = copy.staging
                if copy.scratch.buffer != cast(VkBuffer, 0)
                {
                    let region = VkBufferCopy{srcOffset: staging.offset, dstOffset: copy.scratch.offset, size: copy.size}
                    vk.vkd.vkCmdCopyBuffer(.commands, staging.buffer, copy.scratch.buffer, 1, ref region)
                    .barrier()
                    staging = copy.scratch
                }

                copy.imageRegion.bufferOffset = staging.offset
                let range = copy.imageRegion.imageSubresource
                .transition(copy.image, range, copy.layout, .VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL)
                vk.vkd.vkCmdCopyBufferToImage(.commands, staging.buffer, copy.image, .VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, ref copy.imageRegion)
                .transition(copy.image, range, .VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, copy.sampledLayout)

            case .Preserve:
                let source       = copy.preserved.srcSubresource
                let target       = copy.preserved.dstSubresource
                var sourceLayout = copy.sourceLayout
                if sourceLayout != .VK_IMAGE_LAYOUT_GENERAL
                {
                    .transition(copy.source, source, sourceLayout, .VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL)
                    sourceLayout = .VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL
                }

                .transition(copy.image, target, copy.layout, .VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL)
                vk.vkd.vkCmdCopyImage(.commands, copy.source, sourceLayout, copy.image, .VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, ref copy.preserved)
                if sourceLayout != copy.sourceLayout
                {
                    .transition(copy.source, source, sourceLayout, copy.sourceLayout)
                }

                .transition(copy.image, target, .VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, copy.sampledLayout)

            case .Mipmaps:
                .recordMipmaps(copy)
            }
        }

        .barrier()
        if timed
        {
            vk.vkd.vkCmdWriteTimestamp2(.commands, .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, stamps, 1)
        }

        try check(vk.vkd.vkEndCommandBuffer(.commands), "vkEndCommandBuffer")
    }

    // Builds the levels of an image after its first, which an earlier copy of the batch wrote.
    mtd recordMipmaps(copy: *const VulkanStreamCopy)
    {
        let vk    = unwrap .device
        var level = copy.imageRegion.imageSubresource
        var size  = [cast(s32, copy.imageRegion.imageExtent.width), cast(s32, copy.imageRegion.imageExtent.height)]
        .transition(copy.image, level, copy.sampledLayout, .VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL)
        for index in 1 until copy.levels
        {
            let source = level
            let next   = [Math.max(size[0] / 2, 1), Math.max(size[1] / 2, 1)]
            level.mipLevel = index
            .transition(copy.image, level, .VK_IMAGE_LAYOUT_UNDEFINED, .VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL)
            var blit = VkImageBlit{srcSubresource: source, dstSubresource: level}
            blit.srcOffsets[1] = {size[0], size[1], 1}
            blit.dstOffsets[1] = {next[0], next[1], 1}
            vk.vkd.vkCmdBlitImage(.commands, copy.image, .VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, copy.image, .VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, ref blit, .VK_FILTER_LINEAR)
            .transition(copy.image, source, .VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, copy.sampledLayout)
            .transition(copy.image, level, .VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, .VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL)
            size = next
        }

        .transition(copy.image, level, .VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, copy.sampledLayout)
    }

    mtd const usesLiveResources()->bool
    {
        for ref copy in .copies where not copy.independent
        {
            return true
        }

        return false
    }

    mtd release()
    {
        for release in .releases
        {
            release()
        }
    }
}

impl VulkanDevice
{
    public const StreamBatchesInFlight = 4
    const StreamStagingCacheBytes = StreamBatchesInFlight * VulkanChunkSize
    const StreamStagingIdleMs = 250_u64

    public mtd const canQueueStreamTransfer()->bool => .streamDraft != null or .streamBatches.count < StreamBatchesInFlight

    // Starts a draft if needed and returns the sequence that will retire its transfers.
    public mtd prepareTransferBatch()->u64 fail => (try .streamBatch()).sequence

    mtd streamBatch()->*VulkanStreamBatch fail
    {
        if let batch = .streamDraft
        {
            return batch
        }

        if .streamBatches.count >= StreamBatchesInFlight
        {
            fail GpuMemoryBudgetError{}
        }

        let batch = Memory.new!{VulkanStreamBatch}()
        .streamSequence += 1
        batch.device    = me
        batch.sequence  = .streamSequence
        .streamDraft    = batch
        .streamStagingTrimAt = 0
        return batch
    }

    // Runs release when this transfer retires or the device drains its transfers.
    // The callback's captures must live until then.
    public mtd onStreamRetired(release: func||()) fail
        where me keeps release
        where ends any VulkanStreamBatch.releases
    {
        let batch = try .streamBatch()
        batch.releases.add(release)
    }

    // Retains short generated tables whose source array would otherwise leave scope.
    public mtd keepStreamPayload(bytes: [..] const u8)->[..] const u8 fail
        where ends any VulkanStreamBatch.payloads
        where ends me
    {
        let batch = try .streamBatch()
        var payload: Array!{u8}
        payload.add(bytes)
        batch.payloads.add(#move payload)
        return batch.payloads[batch.payloads.count - 1].toSlice()
    }

    public mtd sealStreamBatch()
    {
        if .streamDraft
        {
            let batch: *VulkanStreamBatch = .streamDraft
            .streamDraft = null
            if batch.copies.isEmpty()
            {
                .retireStreamBatch(batch)
                .advanceEmptyStreamSequences()
                return
            }

            let slot = Swag.trailingZeros(~.streamRecordingsBusy)
            Swag.assert(slot < StreamBatchesInFlight)
            .streamRecordingsBusy |= 1_u32 << slot
            batch.recording = slot
            .streamBatches.add(batch)
            if not .streamExecutor.isStarted()
            {
                .streamExecutor.start()
            }

            batch.work.submit(func|batch|()
            {
                let device = unwrap batch.device
                catch batch.record() as error
                {
                    device.failStream(error)
                    return
                }

                catch device.submitStream(batch) as error
                {
                    device.failStream(error)
                }
            },
                              executor: ref .streamExecutor)
        }
    }

    // The recording worker prepares the slot reserved by the owner after its previous use retired.
    private mtd prepareStreamRecording(slot: u32)->VkCommandBuffer fail
    {
        let recording = ref .streamRecordings[slot]
        if recording.pool != cast(VkCommandPool, 0)
        {
            try check(.vkd.vkResetCommandPool(.device, recording.pool, cast(VkCommandPoolResetFlags, 0)), "vkResetCommandPool")
            return recording.commands
        }

        var created: VulkanStreamRecording
        let poolInfo = VkCommandPoolCreateInfo{flags: .VK_COMMAND_POOL_CREATE_TRANSIENT_BIT, queueFamilyIndex: .queues[0].family}
        try check(.vkd.vkCreateCommandPool(.device, ref poolInfo, null, ref created.pool), "vkCreateCommandPool")
        defer #fail .vkd.vkDestroyCommandPool(.device, created.pool, null)
        let allocation = VkCommandBufferAllocateInfo{commandPool: created.pool, level: .VK_COMMAND_BUFFER_LEVEL_PRIMARY, commandBufferCount: 1}
        try check(.vkd.vkAllocateCommandBuffers(.device, ref allocation, ref created.commands), "vkAllocateCommandBuffers")
        if .queues[0].timestampMask
        {
            let query = VkQueryPoolCreateInfo{queryType: .VK_QUERY_TYPE_TIMESTAMP, queryCount: 2}
            try check(.vkd.vkCreateQueryPool(.device, ref query, null, ref created.stamps), "vkCreateQueryPool")
        }

        deref recording = created
        return created.commands
    }

    // Submits the recorded batch as soon as the worker finishes it.
    mtd submitStream(batch: *VulkanStreamBatch) fail
    {
        let needsWaits = batch.usesLiveResources()
        Sync.scopedLock(ref .submitLock)
        try .checkStreamDevice()
        if not .streamFailure.isEmpty()
        {
            return
        }

        // A live allocation may still be in use on another queue. Initial copies into
        // private allocations can run beside already submitted work on those queues.
        var waits: Array!{VkSemaphoreSubmitInfo}
        if needsWaits
        {
            for queue, index in .queues where index != 0 and queue.submitted
            {
                waits.add(VkSemaphoreSubmitInfo{semaphore: queue.timeline, value: queue.submitted,
                                                stageMask: .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT})
            }
        }

        let command = VkCommandBufferSubmitInfo{commandBuffer: batch.commands}
        let signal  = VkSemaphoreSubmitInfo{semaphore: .streamTimeline, value: batch.sequence,
                                            stageMask: .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT}
        let submit = VkSubmitInfo2{waitSemaphoreInfoCount: cast(u32, waits.count), pWaitSemaphoreInfos: waits.buffer,
                                   commandBufferInfoCount: 1, pCommandBufferInfos: ref command,
                                   signalSemaphoreInfoCount: 1, pSignalSemaphoreInfos: ref signal}
        let status = .vkd.vkQueueSubmit2(.queues[0].queue, 1, ref submit, cast(VkFence, 0))
        if status == .VK_ERROR_DEVICE_LOST
        {
            .reportLoss("vkQueueSubmit2 (stream)", 0, batch.sequence)
        }

        try check(status, "vkQueueSubmit2")
        Swag.atomicStore(ref .streamSubmitted, batch.sequence)
        batch.submitted = true
    }

    mtd failStream(error: any)
    {
        Sync.scopedLock(ref .submitLock)
        if .streamFailure.isEmpty()
        {
            .streamFailure.capture(error)
            Swag.atomicStore(ref .streamFailed, 1)
        }
    }

    // Returns the bytes that the last batches copied per nanosecond of GPU time, or zero while none was timed.
    public mtd const streamCopyRate()->f64 => .streamCopiedNs > 0 ? .streamCopiedBytes / .streamCopiedNs : 0

    // Adds the copies of a completed batch to the measured rate.
    private mtd timeStreamCopies(batch: *const VulkanStreamBatch)
    {
        let pool = .streamRecordings[batch.recording].stamps
        if pool == cast(VkQueryPool, 0)
        {
            return
        }

        var stamps: [2] u64
        if .vkd.vkGetQueryPoolResults(.device, pool, 0, 2, #sizeof(stamps), ref stamps[0], #sizeof(u64), .VK_QUERY_RESULT_64_BIT) != .VK_SUCCESS
        {
            return
        }

        var bytes = 0_u64
        for ref copy in batch.copies where copy.kind == .Buffer or copy.kind == .Image
        {
            bytes += copy.size
        }

        let ticks = (stamps[1] - #wrap stamps[0]) & .queues[0].timestampMask
        if bytes and ticks
        {
            .streamCopiedBytes = .streamCopiedBytes / 2 + cast(f64, bytes)
            .streamCopiedNs    = .streamCopiedNs / 2 + cast(f64, ticks) * .timestampPeriod
        }
    }

    // Estimates the largest buffer write that can obtain staging in the current upload.
    // Includes reusable chunks even when the device cannot commit more memory.
    public mtd const bufferUploadRoom()->u64
    {
        var room = .memory.available()
        if room == Swag.U64.Max
        {
            return room
        }

        const Mask = BufferUploadAlignment - 1
        if .captureTransfers
        {
            let sequence = .streamDraft?.sequence orelse .streamSequence + 1
            for ref block in .streamChunks where block.sequence == sequence or block.sequence <= .streamRetired
            {
                let used   = block.sequence == sequence ? block.data.used : 0
                let offset = (used + Mask) & ~Mask
                room = Math.max(room, block.data.size - Math.min(block.data.size, offset))
            }
        }
        else
        {
            for ref chunk in .chunks where chunk.active or not chunk.used
            {
                let offset = (chunk.used + Mask) & ~Mask
                room = Math.max(room, chunk.size - Math.min(chunk.size, offset))
            }
        }

        return room
    }

    mtd reserveStreamTransfer(size, alignment: u64, sequence: u64)->struct {stage: VulkanStreamStaging, allocation: VulkanAllocation} fail
    {
        for ref block in .streamChunks where block.sequence == sequence or block.sequence <= .streamRetired
        {
            let start  = block.sequence == sequence ? block.data.used : 0
            let offset = (start + alignment - 1) & ~(alignment - 1)
            if offset + size <= block.data.size
            {
                block.sequence  = sequence
                block.data.used = offset + size
                return {{block.data.buffer, offset, unwrap block.data.allocation.mapped + offset}, block.data.allocation}
            }
        }

        var chunk = try .createChunk(Math.clamp(.memory.available(), size, VulkanChunkSize))
        chunk.used = size
        .streamChunks.add({chunk, sequence})
        .streamStagingBytes += chunk.allocation.size
        return {{chunk.buffer, 0, unwrap chunk.allocation.mapped}, chunk.allocation}
    }

    private mtd releaseStreamChunk(index: u64)
    {
        let block = ref .streamChunks[index]
        .vkd.vkDestroyBuffer(.device, block.data.buffer, null)
        .memory.free(block.data.allocation)
        .streamStagingBytes -= block.data.allocation.size
        .streamChunks.removeAt(index)
    }

    // After a budget denial, release completed staging one allocation at a time.
    mtd trimStreamStaging()
    {
        for block, index in .streamChunks where block.sequence <= .streamRetired
        {
            .releaseStreamChunk(index)
            return
        }
    }

    // Leave enough warm storage for an ordinary chunk per transfer batch. A quiet period
    // keeps consecutive uploads of a larger asset from repeatedly allocating the same block.
    private mtd trimIdleStreamStaging()
    {
        if .streamStagingBytes <= StreamStagingCacheBytes or .streamDraft or not .streamBatches.isEmpty()
        {
            return
        }

        let now = Time.monotonicMilliseconds()
        if not .streamStagingTrimAt
        {
            .streamStagingTrimAt = now + StreamStagingIdleMs
            return
        }

        if now < .streamStagingTrimAt
        {
            return
        }

        var largest = 0_u64
        var release = .streamChunks.count
        // Prefer releasing newer equal-sized blocks to leave earlier reusable ranges intact.
        for block, index in .streamChunks where block.sequence <= .streamRetired and block.data.allocation.size >= largest
        {
            largest = block.data.allocation.size
            release = index
        }

        if largest
        {
            .releaseStreamChunk(release)
        }
    }

    mtd captureStreamBuffer(buffer: *VulkanBuffer, offset: u64, data: [..] const u8, initializing = false) fail
    {
        let batch   = try .streamBatch()
        let staging = try .reserveStreamTransfer(data.count, BufferUploadAlignment, batch.sequence)
        batch.copies.add(VulkanStreamCopy{kind: .Buffer, buffer: buffer.buffer, offset: offset, size: data.count,
                                          ordered: buffer.streamAccess(batch.sequence, offset, data.count), independent: initializing,
                                          bytes: data, staging: staging.stage, flush: .memory.streamFlushRange(staging.allocation, staging.stage.offset, data.count)})
    }

    mtd captureInitialBufferClear(buffer: *VulkanBuffer, offset, size: u64) fail
    {
        let batch = try .streamBatch()
        batch.copies.add(VulkanStreamCopy{kind: .ClearBuffer, buffer: buffer.buffer, offset: offset, size: size,
                                          ordered: buffer.streamAccess(batch.sequence, offset, size), independent: true})
    }

    mtd captureStreamBufferPrefix(source, target: *VulkanBuffer, size: u64) fail
        where ends any VulkanStreamBatch.copies
    {
        let batch = try .streamBatch()
        let sourceHazard = source.streamAccess(batch.sequence, 0, size)
        let targetHazard = target.streamAccess(batch.sequence, 0, size)
        batch.copies.add(VulkanStreamCopy{kind: .BufferPrefix, sourceBuffer: source.buffer, buffer: target.buffer,
                                          size: size, ordered: sourceHazard or targetHazard})
    }

    mtd captureStreamImage(texture: *VulkanTexture, level, face, width, height: u32, bytes: [..] const u8, buffer: maybe *VulkanBuffer = null, offset: u64 = 0, size: u64 = 0, alignment: u64 = 1, hostWrittenSource = false) fail
    {
        let batch = try .streamBatch()
        let image = ref texture.image
        let state = image.states[level * image.faces + face]
        // An undefined subresource of a non-aliased image has no valid earlier readers or writers.
        let independent = state == .Undefined and not image.allocation.placed and (not buffer or hostWrittenSource)
        var copy  = VulkanStreamCopy{kind: .Image, image: image.image, bytes: bytes, size: bytes.count, independent: independent,
                                     layout: imageLayout(image, state, stateInfo(state, .All, .meshShaders)),
                                     sampledLayout: imageLayout(image, .ShaderRead, stateInfo(.ShaderRead, .All, .meshShaders)),
                                     imageRegion: {imageSubresource: {aspectMask: image.aspect, mipLevel: level,
                                                                      baseArrayLayer: face, layerCount: 1},
                                                   imageExtent: {width, height, 1}}}
        if buffer
        {
            copy.staging = {buffer.buffer, offset}
            copy.size    = size
            copy.flush   = .memory.streamFlushRange(buffer.allocation, offset, size)
            if offset % alignment
            {
                copy.scratch = (try .reserveStreamTransfer(size, alignment, batch.sequence)).stage
            }

            copy.ordered = buffer.streamAccess(batch.sequence, offset, size)
        }
        else
        {
            let reserved = try .reserveStreamTransfer(bytes.count, 16, batch.sequence)
            copy.staging = reserved.stage
            copy.flush   = .memory.streamFlushRange(reserved.allocation, reserved.stage.offset, bytes.count)
        }

        batch.copies.add(copy)
        texture.lastStream = batch.sequence
        image.states[level * image.faces + face] = .ShaderRead
    }

    // Builds the levels of the 2D texture `handle` after its first, which was just written, with
    // the transfers being captured or the uploads of the frame.
    public mtd generateStreamedMipmaps(handle: TextureHandle) fail
        where ends any VulkanStreamBatch.copies
    {
        let texture = try .texture(handle)
        let image   = ref texture.image
        if image.levels < 2
        {
            return
        }

        if not .captureTransfers
        {
            try .settleImage(image, .CopyDest)
            .recordMipmaps(try .uploadCommands(), image)
            try .settleImage(image, .ShaderRead)
            return
        }

        let batch = try .streamBatch()
        batch.copies.add(VulkanStreamCopy{kind: .Mipmaps, image: image.image, levels: image.levels,
                                          sampledLayout: imageLayout(image, .ShaderRead, stateInfo(.ShaderRead, .All, .meshShaders)),
                                          imageRegion: {imageSubresource: {aspectMask: image.aspect, layerCount: 1},
                                                        imageExtent: {image.width, image.height, 1}}})
        texture.lastStream = batch.sequence
        for level in image.levels
        {
            image.states[level] = .ShaderRead
        }
    }

    mtd capturePreservedLevels(source, target: *VulkanTexture, regions: [..] const VkImageCopy) fail
    {
        let batch = try .streamBatch()
        for region in regions
        {
            let level  = region.dstSubresource.mipLevel
            let index  = level * target.image.faces
            let state  = target.image.states[index]
            let layout = imageLayout(ref target.image, state, stateInfo(state, .All, .meshShaders))
            batch.copies.add(VulkanStreamCopy{kind: .Preserve, image: target.image.image, source: source.image.image,
                                              layout: layout, preserved: region,
                                              sourceLayout: imageLayout(ref source.image, .ShaderRead, stateInfo(.ShaderRead, .All, .meshShaders)),
                                              sampledLayout: imageLayout(ref target.image, .ShaderRead, stateInfo(.ShaderRead, .All, .meshShaders))})
            for i in target.image.faces
            {
                target.image.states[index + i] = .ShaderRead
            }
        }

        source.lastStream = batch.sequence
        target.lastStream = batch.sequence
    }

    // Returns the last transfer ticket recorded by this device.
    public mtd const latestTransferSequence()->u64 => .streamSequence

    // Returns the retired batches awaiting release of their CPU payloads.
    public mtd const completedTransferRecordings()->u64 => .streamReleased.count

    // Reports a successfully completed transfer in the current scene's transfer sequence.
    public mtd streamDone(sequence: u64)->bool => sequence <= Swag.atomicLoad(ref .streamCompleted)

    mtd checkStreamDevice() fail
    {
        if .flightLog.lost.isRaised()
        {
            fail ResultError{"the Vulkan device was lost while servicing asset transfers", result: .VK_ERROR_DEVICE_LOST}
        }
    }

    // Reports device loss or the first asynchronous transfer failure, and collects safely retired resources.
    //
    // Call on the device owner when serving transfers without a graphics submission. An error
    // remains visible until [[Gpu.VulkanDevice.drainStreamTransfers]] clears the failed sequence.
    // A check without a retained failure does not wait for an in-progress queue submission.
    public mtd checkStreamTransfers() fail
    {
        // A queue submission may hold submitLock inside the driver. A healthy poll has no
        // retained failure to copy and need not wait for that unrelated submission.
        if not Swag.atomicLoad(ref .streamFailed)
        {
            try .checkStreamDevice()
            return
        }

        var failure: Swag.Error
        scope
        {
            Sync.scopedLock(ref .submitLock)
            failure = .streamFailure
        }

        try .checkStreamDevice()
        if failure.isEmpty()
        {
            return
        }

        .collect(false)
        try .checkStreamDevice()
        try failure.raise()
    }

    // Retires asset batches independently of the graphics frame timeline.
    // Recycles recording slots after the fence and releases CPU leases on a worker.
    public mtd collectStreamTransfers()
    {
        var complete = Swag.atomicLoad(ref .streamCompleted)
        if not .streamBatches.isEmpty() and not .flightLog.lost.isRaised()
        {
            var value: u64
            let status    = .vkd.vkGetSemaphoreCounterValue(.device, .streamTimeline, ref value)
            let submitted = Swag.atomicLoad(ref .streamSubmitted)
            if status != .VK_SUCCESS
            {
                .observeStatus(status, "vkGetSemaphoreCounterValue (stream)", 0, submitted)
            }
            // Some drivers return an impossible counter just before reporting device loss.
            else if value > complete and value <= submitted and not .flightLog.lost.isRaised()
            {
                complete = value
            }
        }

        .retireCompletedTransfers(complete)

        var kept = 0_u64
        for batch in .streamReleased where batch
        {
            if batch.work.isPending()
            {
                .streamReleased[kept] = batch
                kept += 1
            }
            else
            {
                Memory.delete(batch)
            }
        }

        .streamReleased.resize(kept)
        .trimIdleStreamStaging()
    }

    private mtd retireCompletedTransfers(complete: u64, draining = false)
    {
        while not .streamBatches.isEmpty()
        {
            let batch = unwrap .streamBatches[0]
            if batch.work.isPending() or (batch.submitted and batch.sequence > complete)
            {
                break
            }

            // Unsubmitted batches release their leases without making copies publishable.
            if batch.submitted
            {
                Swag.atomicStore(ref .streamCompleted, batch.sequence)
                .timeStreamCopies(batch)
            }

            .streamRetired = batch.sequence
            .streamRecordingsBusy &= ~(1_u32 << batch.recording)
            .streamBatches.removeAtOrdered(0)

            if draining
            {
                batch.release()
                Memory.delete(batch)
            }
            else
            {
                .retireStreamBatch(batch)
            }
        }

        .advanceEmptyStreamSequences()
    }

    private mtd retireStreamBatch(batch: *VulkanStreamBatch)
    {
        // A retirement callback can take a lock. Keep it off the recording and submission worker.
        if not .streamRetireExecutor.isStarted()
        {
            .streamRetireExecutor.start("Prism Stream Retirement", .Background)
        }

        batch.work.submit(func|batch|() { batch.release() }, executor: ref .streamRetireExecutor)
        .streamReleased.add(batch)
    }

    // Empty drafts leave gaps in the queue. Skipping a gap can reclaim staging,
    // but can only publish a sequence if every earlier batch also succeeded.
    private mtd advanceEmptyStreamSequences()
    {
        let pending = .streamBatches.isEmpty() ? .streamDraft : .streamBatches[0]
        let retired = pending ? pending.sequence - 1 : .streamSequence
        if retired <= .streamRetired
        {
            return
        }

        if Swag.atomicLoad(ref .streamCompleted) == .streamRetired
        {
            Swag.atomicStore(ref .streamCompleted, retired)
        }

        .streamRetired = retired
    }

    // Scene replacement and device shutdown are the only paths that join streaming work.
    public mtd drainStreamTransfers()
    {
        .sealStreamBatch()
        for batch in .streamBatches where batch
        {
            batch.work.wait()
        }

        let submitted = Swag.atomicLoad(ref .streamSubmitted)
        if submitted
        {
            let wait = VkSemaphoreWaitInfo{semaphoreCount: 1, pSemaphores: ref .streamTimeline,
                                           pValues: ref submitted}
            var status = .vkd.vkWaitSemaphores(.device, ref wait, Swag.U64.Max)
            while status != .VK_SUCCESS and status != .VK_ERROR_DEVICE_LOST
            {
                // A failed wait does not release the command pools or the leases the GPU still uses.
                Threading.Thread.sleep(1_ms)
                status = .vkd.vkWaitSemaphores(.device, ref wait, Swag.U64.Max)
            }

            .observeStatus(status, "vkWaitSemaphores (stream)", 0, submitted)
            if status == .VK_SUCCESS
            {
                .retireCompletedTransfers(submitted, draining: true)
            }
        }

        for batch in .streamBatches where batch
        {
            batch.release()
            Memory.delete(batch)
        }

        for batch in .streamReleased where batch
        {
            batch.work.wait()
            Memory.delete(batch)
        }

        .streamRetired = .streamSequence
        scope
        {
            Sync.scopedLock(ref .submitLock)
            .streamFailure.reset()
            Swag.atomicStore(ref .streamFailed, 0)
        }

        .streamBatches.clear()
        .streamReleased.clear()
        .streamRecordingsBusy = 0
    }

    mtd destroyStreamRecordings()
    {
        for recording in .streamRecordings where recording.pool != cast(VkCommandPool, 0)
        {
            .vkd.vkDestroyCommandPool(.device, recording.pool, null)
            .vkd.vkDestroyQueryPool(.device, recording.stamps, null)
        }
    }
}
