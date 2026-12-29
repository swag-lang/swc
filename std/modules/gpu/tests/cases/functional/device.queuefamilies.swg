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

struct TimelineWait
{
    entered:  Sync.Event
    resume:   Sync.Event
    interval: u64
    calls:    u32
}

var g_TimelineWait: maybe *TimelineWait

#[Swag.CallingConvention(.C)]
func pendingTimeline(_: VkDevice, _: maybe *const VkSemaphoreWaitInfo, timeout: u64)->VkResult
{
    if let held = g_TimelineWait
    {
        held.calls += 1
        if held.calls != 1
        {
            return .VK_ERROR_DEVICE_LOST
        }

        held.interval = timeout
        held.entered.signal()
        held.resume.wait()
    }

    return .VK_TIMEOUT
}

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
        if device == cast(VkDevice, 2)
        {
            return cast(*const void, ref lateCounter)
        }

        if device != cast(VkDevice, 0)
        {
            return cast(*const void, ref overflowCounter)
        }

        return cast(*const void, ref lostCounter)
    }

    if command == "vkWaitSemaphores"
    {
        return cast(*const void, ref pendingTimeline)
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
func lateCounter(_: VkDevice, _: VkSemaphore, value: maybe *u64)->VkResult
{
    deref unwrap value = 8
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
    device.queues.add(VulkanQueue{family: 5, submitted: 4, completed: 2})
    device.kindQueue[cast(u32, QueueKind.Compute)] = 1
    device.ticketIssuer = expect issueResourceId(0)
    let gpu: IDevice = device
    let timeline = cast(ISubmissionTicketPolling, device)
    let computePending = SubmitTicket{.Compute, 4, device.ticketIssuer}
    let graphicsFinished = SubmitTicket{.Graphics, 5, device.ticketIssuer}
    Swag.require(not (expect timeline.pollSubmissionTicket(computePending)))
    device.flightLog.record(0, 8, [], "image readback")

    // An invalid counter can be observed before the next Vulkan call reports device loss.
    device.vkd = expect DeviceTable.load(ref resolveQueueCommand, cast(VkDevice, 1))
    Swag.require(not device.isRetired(device.retirement()))
    Swag.require(device.queues[0].completed == 5)
    device.vkd = expect DeviceTable.load(ref resolveQueueCommand, device.device)
    scope
    {
        let held = Memory.new!{TimelineWait}()
        defer Memory.delete(held)
        held.entered.init()
        defer held.entered.release()
        held.resume.init()
        defer held.resume.release()
        g_TimelineWait = held
        defer g_TimelineWait = null

        var waiter: Threading.Thread
        expect waiter.init(func|gpu, computePending|(_: *const Threading.Thread)
        {
            var error: Swag.Error
            catch gpu.wait(computePending) into error
            if error.value() is ResultError as native
            {
                Swag.require(native.result == .VK_ERROR_DEVICE_LOST)
            }
            else
            {
                Swag.require(false, "the running compute wait did not report device loss")
            }
        })

        expect waiter.start()
        Swag.require(expect held.entered.waitFor(Time.Duration.fromSeconds(5)))
        Swag.require(not device.isRetired(device.retirement()))
        held.resume.signal()
        waiter.wait()
        Swag.require(held.interval > 0 and held.interval < Swag.U64.Max and held.calls == 1)
    }

    Swag.require(not device.isRetired(device.retirement()))
    Swag.require(device.queues[0].completed == 5)
    // Pending compute and graphics waits now see the observed device loss. Work already known
    // complete can still be retired, and a ticket for another device stays invalid.
    Swag.require(expect timeline.pollSubmissionTicket(graphicsFinished))
    expect gpu.wait(graphicsFinished)
    for ticket in [computePending, device.graphicsTicket()]
    {
        var poll: Swag.Error
        discard catch timeline.pollSubmissionTicket(ticket) into poll
        if poll.value() is ResultError as native
        {
            Swag.require(native.result == .VK_ERROR_DEVICE_LOST)
        }
        else
        {
            Swag.require(false, "a pending poll omitted the device loss reported by the counter")
        }

        var wait: Swag.Error
        catch gpu.wait(ticket) into wait
        if wait.value() is ResultError as native
        {
            Swag.require(native.result == .VK_ERROR_DEVICE_LOST)
        }
        else
        {
            Swag.require(false, "a pending wait omitted the device loss reported by the counter")
        }
    }

    requireError(try timeline.pollSubmissionTicket({.Compute, 4, expect issueResourceId(0)}), Errors.BadParameterError)
    device.vkd = expect DeviceTable.load(ref resolveQueueCommand, cast(VkDevice, 2))
    Swag.require(not gpu.isComplete(device.graphicsTicket()))
    Swag.require(device.queues[0].completed == 5)

    var wake: Sync.Event
    wake.init()
    defer wake.release()
    var notifier: VulkanFrameNotifier
    expect notifier.start(ref wake, device)
    defer notifier.close()
    notifier.watch(0, device.graphicsTicket())
    Swag.require(expect wake.waitFor(Time.Duration.fromSeconds(5)))
    requireError(try notifier.check("wait for a readback", 8), ResultError)
    Swag.require(not (expect wake.waitFor(Time.Duration.fromMilliseconds(20))))
    device.observeStatus(.VK_ERROR_DEVICE_LOST, "secondary error")
    let report = expect File.readAllText(Path.combine(directory, "vulkan-device-lost.txt"))
    Swag.require(Utf8.contains(report, "vkGetSemaphoreCounterValue returned VK_ERROR_DEVICE_LOST"))
    Swag.require(Utf8.contains(report, "submitted 8 last known complete 5"))
    Swag.require(Utf8.contains(report, "image readback"))
}

// Standalone asset servicing sees the terminal error even when no graphics frame is submitted.
#test
{
    let directory = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("prism-stream-loss-%{X016}", Guid64.random().value))
    expect Directory.create(directory, true)
    defer catch Directory.delete(directory, true)
    let device = cast(*VulkanDevice, Memory.alloc(#sizeof(VulkanDevice), alignment: #alignof(VulkanDevice)))
    Memory.clear(device, #sizeof(VulkanDevice))
    defer VulkanDevice.close(device)
    device.vkd = expect DeviceTable.load(ref resolveQueueCommand, device.device)
    device.cacheDirectory = directory
    device.streamSequence = 6
    device.streamSubmitted = 6
    device.streamCompleted = 5
    device.streamRetired = 5
    device.streamRecordingsBusy = 1
    var batch = VulkanStreamBatch{sequence: 6, submitted: true}
    device.streamBatches.add(ref batch)
    defer device.streamBatches.clear()

    for started in [false, true]
    {
        var error: Swag.Error
        if started
        {
            catch device.checkStreamTransfers() into error
        }
        else
        {
            catch device.beginStreamingUploads() into error
        }

        if error.value() is ResultError as native
        {
            Swag.require(native.result == .VK_ERROR_DEVICE_LOST)
        }
        else
        {
            Swag.require(false, "asset streaming did not report the lost device")
        }
    }

    Swag.require(device.streamDone(5) and not device.streamDone(6))
    Swag.require(device.streamRetired == 5 and device.streamRecordingsBusy == 1 and not device.memory.streaming)
    Swag.require(device.streamBatches.count == 1)
    let report = expect File.readAllText(Path.combine(directory, "vulkan-device-lost.txt"))
    Swag.require(Utf8.contains(report, "vkGetSemaphoreCounterValue (stream) returned VK_ERROR_DEVICE_LOST"))
    Swag.require(Utf8.contains(report, "stream submitted 6 last known complete 5"))
}
