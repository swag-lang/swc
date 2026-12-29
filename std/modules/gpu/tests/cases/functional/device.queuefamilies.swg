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

    if command == "vkQueueSubmit2"
    {
        return cast(*const void, ref captureStreamSubmit)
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

// Long pass labels cannot grow the recorded list or stop the command count before its last list.
#test
{
    var firstLabel, secondLabel: String
    for _ in 500
    {
        firstLabel.append("αβ")
    }
    for _ in 100
    {
        secondLabel.append("z")
    }

    var commands: [4] CommandList
    commands[0].passName = firstLabel.toString()
    commands[1].passName = secondLabel.toString()
    commands[2].passName = "later work"
    commands[3].passName = "last work"
    for ref list, index in commands
    {
        for _ in index + 1
        {
            list.draw(3)
        }
    }

    let lists: [4] *const CommandList = [ref commands[0], ref commands[1], ref commands[2], ref commands[3]]
    var log: VulkanFlightLog
    log.record(1, 7, lists, "submit", {requestSerial: 71, renderSerial: 19})
    let entry = ref log.entries[0]
    Swag.check(entry.passes.count <= 2048, "the pass name budget was exceeded")
    Swag.check(entry.commands == 10, "truncating labels undercounted submitted commands")
    Swag.check(entry.passes.toString() == firstLabel.toString())
    var report: String
    log.appendTo(ref report)
    Swag.check(report.contains("queue 1 value 7 lists 4 commands 10 frame request 71 render submission 19 passes "))
    Swag.check(report.contains(" ...\n"), "the report must mark the omitted labels")

    log.record(1, 8, [], "submit", result: .VK_ERROR_DEVICE_LOST)
    report.clear()
    log.appendTo(ref report)
    Swag.check(report.contains("queue 1 value 8 failed attempt VkResult.VK_ERROR_DEVICE_LOST lists 0 commands 0 passes submit\n"))

    for _ in VulkanFlightLog.Capacity
    {
        log.record(1, 8, [], "readback")
    }

    report.clear()
    log.appendTo(ref report)
    Swag.check(report.contains("queue 1 value 8 lists 0 commands 0 passes readback\n"))
    Swag.check(not report.contains(" ...\n"), "reusing a record must clear its truncation marker")
    Swag.check(not report.contains("frame request 71"), "reusing a record must clear its request serial")
    Swag.check(not report.contains("failed attempt"), "reusing a record must clear its failed attempt status")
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
    device.selectedAdapterId = expect Guid128.parse("00112233-4455-6677-8899-aabbccddeeff")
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
    let identity = Format.toString("process % device issuer % Vulkan adapter %", Env.Process.currentProcessId(),
                                   device.ticketIssuer, device.selectedAdapterId)
    let frequency = Format.toString(" at % ticks/second\n", Time.monotonicFrequency())
    Swag.require(Utf8.contains(report, identity.toString()))
    Swag.require(Utf8.contains(report, "host monotonic tick ") and Utf8.contains(report, frequency.toString()))
    Swag.require(Utf8.contains(report, "submitted 8 last known complete 5"))
    Swag.require(Utf8.contains(report, "image readback"))
}

// Separate devices using the same cache keep separate reports after their first loss.
#test
{
    let directory = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("prism-loss-history-%{X016}", Guid64.random().value))
    expect Directory.create(directory, true)
    defer catch Directory.delete(directory, true)

    let first = cast(*VulkanDevice, Memory.alloc(#sizeof(VulkanDevice), alignment: #alignof(VulkanDevice)))
    Memory.clear(first, #sizeof(VulkanDevice))
    defer VulkanDevice.close(first)
    let second = cast(*VulkanDevice, Memory.alloc(#sizeof(VulkanDevice), alignment: #alignof(VulkanDevice)))
    Memory.clear(second, #sizeof(VulkanDevice))
    defer VulkanDevice.close(second)
    first.cacheDirectory  = directory
    second.cacheDirectory = directory
    first.ticketIssuer    = expect issueResourceId(0)
    second.ticketIssuer   = expect issueResourceId(0)

    first.validationLog.layerVersion        = makeApiVersion(0, 1, 4, 363)
    first.validationLog.layerImplementation = 7
    var warning = VulkanValidationMessage{id: String.from("LOSS-WARNING"), number: 42, truncated: true,
                                          severity: .VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT,
                                          types: .VK_DEBUG_UTILS_MESSAGE_TYPE_VALIDATION_BIT_EXT,
                                          text: String.from("raw Vulkan warning")}
    warning.objects.add({type: .VK_OBJECT_TYPE_QUEUE, handle: 17, name: String.from("game graphics")})
    warning.queueLabels.add({name: String.from("host graphics"), color: [1, 0, 0, 1]})
    warning.commandBufferLabels.add({name: String.from("prepare draw list"), color: [0, 1, 0, 1]})
    first.validationLog.record(ref warning)
    var waived = VulkanValidationMessage{id: String.from("LOSS-WAIVED"), waived: true,
                                         severity: .VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT,
                                         text: String.from("waived Vulkan diagnostic")}
    first.validationLog.record(ref waived)

    Swag.require(first.deviceLossReportPath().isEmpty() and second.deviceLossReportPath().isEmpty())
    first.observeStatus(.VK_ERROR_DEVICE_LOST, "first loss")
    let firstPath = first.deviceLossReportPath()
    first.observeStatus(.VK_ERROR_DEVICE_LOST, "repeated loss")
    second.observeStatus(.VK_ERROR_DEVICE_LOST, "second loss")

    let latest = Path.combine(directory, "vulkan-device-lost.txt")
    let report = expect File.readAllText(latest)
    Swag.require(Utf8.contains(report, "second loss returned VK_ERROR_DEVICE_LOST"))
    Swag.require(not Utf8.contains(report, "LOSS-WARNING"))

    let secondPath = second.deviceLossReportPath()
    Swag.require(first.deviceLossReportPath() == firstPath and firstPath != secondPath)
    Swag.require(firstPath != latest and secondPath != latest)
    let firstReport  = expect File.readAllText(firstPath)
    let secondReport = expect File.readAllText(secondPath)
    Swag.require(Utf8.contains(firstReport, "first loss returned VK_ERROR_DEVICE_LOST"))
    Swag.require(secondReport == report)
    Swag.require(Utf8.contains(firstReport, "Vulkan validation layer 1.4.363 implementation 7 received 2 waived 1 retained 2"))
    Swag.require(Utf8.contains(firstReport, "diagnostic LOSS-WARNING number 42"))
    Swag.require(Utf8.contains(firstReport, "waived false truncated true"))
    Swag.require(Utf8.contains(firstReport, "handle 17 name game graphics"))
    Swag.require(Utf8.contains(firstReport, "queue label host graphics"))
    Swag.require(Utf8.contains(firstReport, "command buffer label prepare draw list"))
    Swag.require(Utf8.contains(firstReport, "raw Vulkan warning") and Utf8.contains(firstReport, "waived Vulkan diagnostic"))

    let files = expect Directory.enumerateFiles(directory, ".txt")
    Swag.require(files.count == 3)
}

// An unwritable cache must not be reported as a successfully saved archive.
#test
{
    let file = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("prism-loss-file-%{X016}", Guid64.random().value))
    expect File.writeAllText(file, "regular file")
    defer catch File.delete(file)

    let device = cast(*VulkanDevice, Memory.alloc(#sizeof(VulkanDevice), alignment: #alignof(VulkanDevice)))
    Memory.clear(device, #sizeof(VulkanDevice))
    defer VulkanDevice.close(device)
    device.cacheDirectory = file
    device.observeStatus(.VK_ERROR_DEVICE_LOST, "unsaved loss")
    Swag.require(device.deviceLossReportPath().isEmpty())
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

struct StreamSubmitCapture
{
    calls: u32
    waits: u32
    counters: [2] u64
    sequence: u64
}

#[Swag.CallingConvention(.C)]
func captureStreamSubmit(queue: VkQueue, count: u32, submits: maybe *const VkSubmitInfo2, _: VkFence)->VkResult
{
    let captured = cast(*StreamSubmitCapture, queue)
    let info = unwrap submits
    Swag.require(count == 1 and info.signalSemaphoreInfoCount == 1 and info.waitSemaphoreInfoCount <= 2)
    captured.calls += 1
    captured.waits = info.waitSemaphoreInfoCount
    captured.counters = [0, 0]
    if captured.waits != 0
    {
        let waits = unwrap info.pWaitSemaphoreInfos
        for i in captured.waits
        {
            captured.counters[i] = waits[i].value
            Swag.require(waits[i].stageMask == .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT)
        }
    }

    captured.sequence = (unwrap info.pSignalSemaphoreInfos)[0].value
    return .VK_SUCCESS
}

// A fresh batch enters the graphics queue without waiting for unrelated queue work. A mixed
// batch still orders both of the queues that may be using the published range.
#test
{
    let device = cast(*VulkanDevice, Memory.alloc(#sizeof(VulkanDevice), alignment: #alignof(VulkanDevice)))
    Memory.clear(device, #sizeof(VulkanDevice))
    defer VulkanDevice.close(device)
    device.vkd = expect DeviceTable.load(ref resolveQueueCommand, device.device)
    var captured: StreamSubmitCapture
    device.queues.add({queue: cast(VkQueue, ref captured), family: 2, graphics: true})
    device.queues.add({timeline: cast(VkSemaphore, 5), family: 5, submitted: 17})
    device.queues.add({timeline: cast(VkSemaphore, 8), family: 8, submitted: 23})

    var batch: VulkanStreamBatch
    batch.copies.add({kind: .Image, independent: true})
    batch.copies.add({kind: .Buffer, independent: true})
    batch.sequence = 4
    expect device.submitStream(ref batch)
    Swag.require(batch.submitted and captured.calls == 1 and captured.waits == 0 and captured.sequence == 4)

    batch.copies.add({kind: .Preserve})
    batch.sequence = 5
    expect device.submitStream(ref batch)
    Swag.require(captured.calls == 2 and captured.waits == 2 and captured.counters == [17_u64, 23] and captured.sequence == 5)
    Swag.require(Swag.atomicLoad(ref device.streamSubmitted) == 5)
}
