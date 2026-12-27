#global internal

using Core, Vulkan

impl VulkanDevice
{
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
