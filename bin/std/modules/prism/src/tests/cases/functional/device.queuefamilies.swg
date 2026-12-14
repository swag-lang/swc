#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Vulkan

struct CapturedTransfer
{
    count:   u32
    barrier: VkBufferMemoryBarrier2
}

#[Swag.CallingConvention(.C)]
func captureTransfer(commands: VkCommandBuffer, dependency: maybe *const VkDependencyInfo)
{
    let captured = cast(*CapturedTransfer, commands)
    let info     = unwrap dependency
    captured.count   += info.bufferMemoryBarrierCount
    captured.barrier = (unwrap info.pBufferMemoryBarriers)[0]
}

#[Swag.CallingConvention(.C)]
func unexpectedQueueCommand() { Swag.require(false, "unexpected Vulkan command in the ownership encoder") }

#[Swag.CallingConvention(.C)]
func resolveQueueCommand(_: VkDevice, name: [*] const u8)->maybe *const void
{
    let command = cast(string, cast(const cstring, name))
    if command == "vkCmdPipelineBarrier2"
    {
        return cast(*const void, ref captureTransfer)
    }

    if command == "vkCmdInsertDebugUtilsLabelEXT"
    {
        return null
    }

    return cast(*const void, ref unexpectedQueueCommand)
}

// Exclusive ownership moves between queue families even when the buffer's read state stays the same.
#test
{
    let device = cast(*VulkanDevice, Memory.alloc(#sizeof(VulkanDevice), alignment: #alignof(VulkanDevice)))
    Memory.clear(device, #sizeof(VulkanDevice))
    defer VulkanDevice.close(device)
    device.vkd = expect DeviceTable.load(ref resolveQueueCommand, device.device)
    device.queues.add(VulkanQueue{family: 2, graphics: true})
    device.queues.add(VulkanQueue{family: 5})
    device.kindQueue[cast(u32, QueueKind.Compute)] = 1
    let buffer = cast(VkBuffer, 17)
    device.buffers.add(VulkanBuffer{buffer, state: .AnyRead, live: true})

    with var transfer = Barrier.ofBuffer({1}, .AnyRead, .AnyRead)
    {
        .fromQueue = .Graphics
        .toQueue   = .Compute
    }

    var list: CommandList
    list.declareExplicit()
    var released, acquired: CapturedTransfer
    var graphics = device.encoder(ref list, queueIndex: 0, commands: cast(VkCommandBuffer, ref released))
    var compute  = device.encoder(ref list, queueIndex: 1, commands: cast(VkCommandBuffer, ref acquired))
    let barriers: [1] Barrier = [transfer]
    expect graphics.barriers(barriers)
    expect compute.barriers(barriers)

    for captured in [released, acquired]
    {
        Swag.require(captured.count == 1)
        Swag.require(captured.barrier.buffer == buffer)
        Swag.require(captured.barrier.srcQueueFamilyIndex == 2)
        Swag.require(captured.barrier.dstQueueFamilyIndex == 5)
    }
}
