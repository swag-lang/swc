#global internal

using Core, Vulkan

impl VulkanDevice
{
    // Queues a copy from mapped upload memory into a device buffer during transfer capture.
    //
    // Both ranges are four-byte aligned. Keep the uploaded bytes and both buffers alive
    // through retirement of the current transfer batch. Noncoherent memory is flushed
    // when the batch records.
    public mtd writeBufferFromUpload(target, source: BufferHandle, targetOffset, sourceOffset, size: u64) fail
        where ends any VulkanStreamBatch.copies
    {
        let from = try .buffer(source)
        let into = try .buffer(target)
        if not .captureTransfers or from.kind != .Upload or into.kind != .Device or
           not (from.usage & .CopySource) or not size or (targetOffset | sourceOffset | size) % 4 or
           sourceOffset > from.size or size > from.size - sourceOffset or
           targetOffset > into.size or size > into.size - targetOffset
        {
            fail Errors.BadParameterError{"a streamed buffer copy requires captured, aligned upload and device ranges"}
        }

        let batch = try .streamBatch()
        let readHazard = from.streamAccess(batch.sequence, sourceOffset, size)
        let writeHazard = into.streamAccess(batch.sequence, targetOffset, size)
        batch.copies.add(VulkanStreamCopy{kind: .Buffer, buffer: into.buffer, offset: targetOffset, size: size,
                                          staging: {from.buffer, sourceOffset},
                                          flush: .memory.streamFlushRange(from.allocation, sourceOffset, size),
                                          ordered: readHazard or writeHazard})
    }

    // Copies the preserved prefix of a growing device buffer in the upload command stream.
    // Both buffers must stay alive until the upload stream releases its references.
    public mtd copyUploadBufferPrefix(source, target: BufferHandle, size: u64) fail
        where ends any VulkanStreamBatch.copies
    {
        let from = try .buffer(source)
        let into = try .buffer(target)
        Swag.assert(source != target and size <= from.size and size <= into.size)
        if .captureTransfers
        {
            try .captureStreamBufferPrefix(from, into, size)
            return
        }

        let commands = try .uploadCommands()
        let state    = into.state
        var barriers: Array!{VkBufferMemoryBarrier2}
        .transitionBuffer(ref barriers, from, .CopySource, .All, .Undefined, record: false, aliased: true)
        .transitionBuffer(ref barriers, into, .CopyDest, .All, .Undefined)
        .emitBarriers(commands, [], barriers.toSlice())
        var region = VkBufferCopy{size: size}
        .vkd.vkCmdCopyBuffer(commands, from.buffer, into.buffer, 1, ref region)
        barriers.clear()
        .transitionBuffer(ref barriers, into, state, .All, .Undefined)
        .emitBarriers(commands, [], barriers.toSlice())
    }
}
