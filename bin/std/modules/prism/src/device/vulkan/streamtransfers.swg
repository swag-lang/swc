#global internal

using Core, Vulkan, Assets

// A streaming transfer uses the graphics queue's ordering and a separate recording pool.
// A frame takes commands that are ready to submit and never joins their recording work.
enum VulkanStreamCopyKind
{
    Buffer
    BufferPrefix
    Image
    Preserve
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
    image:         VkImage
    source:        VkImage
    sourceBuffer:  VkBuffer
    imageRegion:   VkBufferImageCopy
    preserved:     VkImageCopy
    layout:        VkImageLayout
    sampledLayout: VkImageLayout
    sourceLayout:  VkImageLayout
    scratch:       VulkanStreamStaging
}

struct VulkanStreamRead
{
    loader:  maybe *Streaming.Loader
    request: Streaming.Request
}

struct VulkanStreamChunk
{
    data:     VulkanChunk
    sequence: u64
}

#[Swag.NoCopy]
struct VulkanStreamBatch
{
    device:    maybe *VulkanDevice
    work:      Swag.Work
    sequence:  u64
    submitted: u64
    pool:      VkCommandPool
    commands:  VkCommandBuffer
    copies:    Array!{VulkanStreamCopy}
    reads:     Array!{VulkanStreamRead}
    payloads:  Array!{Array!{u8}}
    error:     String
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
        let vk       = unwrap .device
        let poolInfo = VkCommandPoolCreateInfo{flags: .VK_COMMAND_POOL_CREATE_TRANSIENT_BIT, queueFamilyIndex: vk.queues[0].family}
        try check(vk.vkd.vkCreateCommandPool(vk.device, ref poolInfo, null, ref .pool), "vkCreateCommandPool")
        let allocation = VkCommandBufferAllocateInfo{commandPool: .pool, level: .VK_COMMAND_BUFFER_LEVEL_PRIMARY, commandBufferCount: 1}
        try check(vk.vkd.vkAllocateCommandBuffers(vk.device, ref allocation, ref .commands), "vkAllocateCommandBuffers")
        let begin = VkCommandBufferBeginInfo{flags: .VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT}
        try check(vk.vkd.vkBeginCommandBuffer(.commands, ref begin), "vkBeginCommandBuffer")
        .barrier()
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
            }
        }

        try check(vk.vkd.vkEndCommandBuffer(.commands), "vkEndCommandBuffer")
    }

    mtd release()
    {
        for claim in .reads
        {
            claim.loader!.release(claim.request)
        }

        if .pool != cast(VkCommandPool, 0)
        {
            .device!.vkd.vkDestroyCommandPool(.device.device, .pool, null)
        }
    }
}

impl VulkanDevice
{
    const StreamBatchesInFlight = 4

    mtd const canQueueStreamTransfer()->bool => .streamDraft != null or .streamBatches.count < StreamBatchesInFlight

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
        return batch
    }

    mtd keepStreamRead(loader: *Streaming.Loader, request: Streaming.Request) fail
    {
        let batch = try .streamBatch()
        let claim = loader.retainReady(request)
        Swag.assert(claim.isValid(), "a transfer must keep a ready delivery alive")
        batch.reads.add({loader, claim})
    }

    // Retains short generated tables whose source array would otherwise leave scope.
    mtd keepStreamPayload(bytes: [..] const u8)->[..] const u8 fail
    {
        let batch = try .streamBatch()
        var payload: Array!{u8}
        payload.add(bytes)
        batch.payloads.add(#move payload)
        return batch.payloads[batch.payloads.count - 1].toSlice()
    }

    mtd sealStreamBatch()
    {
        if .streamDraft
        {
            let batch: *VulkanStreamBatch = .streamDraft
            .streamDraft = null
            .streamBatches.add(batch)
            if not .streamExecutor.isStarted()
            {
                .streamExecutor.start()
            }

            batch.work.submit(func|batch|()
            {
                catch batch.record() as error
                {
                    batch.error = Errors.message(error)
                }
            },
                              executor: ref .streamExecutor)
        }
    }

    mtd reserveStreamTransfer(size, alignment: u64, sequence: u64)->{stage: VulkanStreamStaging, allocation: VulkanAllocation} fail
    {
        for ref block in .streamChunks where block.sequence == sequence or block.sequence <= .streamCompleted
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

        var chunk = try .createChunk(Math.max(Math.min(.memory.available(), VulkanChunkSize), size))
        chunk.used = size
        .streamChunks.add({chunk, sequence})
        return {{chunk.buffer, 0, unwrap chunk.allocation.mapped}, chunk.allocation}
    }

    // After a budget denial, release completed staging one allocation at a time.
    mtd trimStreamStaging()
    {
        for block, index in .streamChunks where block.sequence <= .streamCompleted
        {
            .vkd.vkDestroyBuffer(.device, block.data.buffer, null)
            .memory.free(block.data.allocation)
            .streamChunks.removeAt(index)
            return
        }
    }

    mtd captureStreamBuffer(buffer: *VulkanBuffer, offset: u64, data: [..] const u8) fail
    {
        let batch   = try .streamBatch()
        let staging = try .reserveStreamTransfer(data.count, 16, batch.sequence)
        batch.copies.add(VulkanStreamCopy{kind: .Buffer, buffer: buffer.buffer, offset: offset, size: data.count,
                                          ordered: buffer.lastStream == batch.sequence,
                                          bytes: data, staging: staging.stage, flush: .memory.streamFlushRange(staging.allocation, staging.stage.offset, data.count)})
        buffer.lastStream = batch.sequence
    }

    mtd captureStreamBufferPrefix(source, target: *VulkanBuffer, size: u64) fail
    {
        let batch = try .streamBatch()
        batch.copies.add(VulkanStreamCopy{kind: .BufferPrefix, sourceBuffer: source.buffer, buffer: target.buffer, size: size})
        source.lastStream = batch.sequence
        target.lastStream = batch.sequence
    }

    mtd captureStreamImage(texture: *VulkanTexture, level, face, width, height: u32, bytes: [..] const u8, buffer: maybe *VulkanBuffer = null, offset: u64 = 0, size: u64 = 0, alignment: u64 = 1) fail
    {
        let batch = try .streamBatch()
        let image = ref texture.image
        let state = image.states[level * image.faces + face]
        var copy  = VulkanStreamCopy{kind: .Image, image: image.image, bytes: bytes, size: bytes.count,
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

            buffer.lastStream = batch.sequence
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

    mtd streamDone(sequence: u64)->bool => sequence <= .streamCompleted

    // Completion is sampled with the graphics queue's normal retirement poll. Release CPU
    // leases and command pools on the worker, where loader locks cannot hold up a frame.
    mtd collectStreamTransfers()
    {
        while not .streamBatches.isEmpty()
        {
            let batch = unwrap .streamBatches[0]
            if not batch.submitted or batch.submitted > .queues[0].completed
            {
                break
            }

            .streamCompleted       = batch.sequence
            .streamCompletedSubmit = batch.submitted
            .streamBatches.removeAtOrdered(0)
            batch.work.submit(func|batch|() { batch.release() }, executor: ref .streamExecutor)
            .streamReleased.add(batch)
        }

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
    }

    // Scene replacement and device shutdown are the only paths that join streaming work.
    mtd drainStreamTransfers()
    {
        .sealStreamBatch()
        for batch in .streamBatches where batch
        {
            batch.work.wait()
        }

        catch
        {
            if not .streamBatches.isEmpty()
            {
                discard try .submitCommands(0, [], [])
            }
        }

        catch .waitQueue(0, .queues[0].submitted)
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

        .streamCompleted = .streamSequence
        .streamBatches.clear()
        .streamReleased.clear()
    }
}
