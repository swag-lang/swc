#global private

using Core, Gpu.Vulkan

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
func resolveQueueCommand(device: VkDevice, name: [*] const u8)->maybe *const void
{
    let command = cast(string, cast(const cstring, name))
    if command == "vkCmdPipelineBarrier2"
    {
        return cast(*const void, ref captureTransfer)
    }

    if command == "vkGetSemaphoreCounterValue"
    {
        if device != cast(VkDevice, 0)
        {
            return cast(*const void, ref overflowCounter)
        }

        return cast(*const void, ref lostCounter)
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
    let id = expect issueResourceId(1)
    device.buffers.add(VulkanBuffer{handleId: id, buffer: buffer, state: .AnyRead, live: true})

    with var transfer = Barrier.ofBuffer({id}, .AnyRead, .AnyRead)
    {
        .fromQueue = .Graphics
        .toQueue   = .Compute
    }

    var list:     CommandList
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

// The crash history owns borrowed pass names, collapses split passes and drops its oldest entry.
#test
{
    var history: VulkanFlightLog
    history.record(0, 1, [], "old upload")
    var name = String.from("shadow depth")
    var list: CommandList
    list.passName = name
    var lists: [2] *const CommandList = [ref list, ref list]
    history.record(1, 2, lists, "")
    name.clear()
    for i in (VulkanFlightLog.Capacity - 1)
    {
        history.record(0, i + 3, [], "new upload")
    }

    var report: String
    history.appendTo(ref report)
    Swag.require(not Utf8.contains(report, "old upload"))
    Swag.require(Utf8.contains(report, "queue 1 value 2 lists 2 commands 0 passes shadow depth\n"))
    Swag.require(Utf8.contains(report, "new upload"))
}

#[Swag.CallingConvention(.C)]
func overflowCounter(_: VkDevice, _: VkSemaphore, value: maybe *u64)->VkResult
{
    let invalid = Swag.U64.Max
    Memory.copy(unwrap value, ref invalid, #sizeof(u64))
    return .VK_SUCCESS
}

#[Swag.CallingConvention(.C)]
func lostCounter(device: VkDevice, semaphore: VkSemaphore, value: maybe *u64)->VkResult
{
    // An error leaves the output undefined. Even a high value must not release live storage.
    discard overflowCounter(device, semaphore, value)
    return .VK_ERROR_DEVICE_LOST
}

#test
{
    let directory = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("prism-loss-%{X016}", Guid64.random().value))
    expect Directory.create(directory, true)
    defer catch Directory.delete(directory, true)
    let device = cast(*VulkanDevice, Memory.alloc(#sizeof(VulkanDevice), alignment: #alignof(VulkanDevice)))
    Memory.clear(device, #sizeof(VulkanDevice))
    defer VulkanDevice.close(device)
    device.vkd = expect DeviceTable.load(ref resolveQueueCommand, device.device)
    device.cacheDirectory = directory
    device.queues.add(VulkanQueue{family: 2, graphics: true, submitted: 8, completed: 5})
    device.flightLog.record(0, 8, [], "image readback")

    // An invalid counter can be observed before the next Vulkan call reports device loss.
    device.vkd = expect DeviceTable.load(ref resolveQueueCommand, cast(VkDevice, 1))
    Swag.require(not device.isRetired(device.retirement()))
    Swag.require(device.queues[0].completed == 5)
    device.vkd = expect DeviceTable.load(ref resolveQueueCommand, device.device)
    Swag.require(not device.isRetired(device.retirement()))
    Swag.require(device.queues[0].completed == 5)
    device.observeStatus(.VK_ERROR_DEVICE_LOST, "secondary error")
    let report = expect File.readAllText(Path.combine(directory, "vulkan-device-lost.txt"))
    Swag.require(Utf8.contains(report, "vkGetSemaphoreCounterValue returned VK_ERROR_DEVICE_LOST"))
    Swag.require(Utf8.contains(report, "submitted 8 last known complete 5"))
    Swag.require(Utf8.contains(report, "image readback"))
}
