#global private
#global namespace Vulkan

using Core

func streamStagingSize(device: *const VulkanDevice)->u64
{
    var result = 0_u64
    for block in device.streamChunks
    {
        result += block.data.allocation.size
    }

    return result
}

func streamStagingTotals(device: *const VulkanDevice)->struct {queued, submitted, reusable: u64}
{
    let stats = device.allocationStats()
    var result: #returntype
    for heap in stats.heaps[until stats.heapCount]
    {
        let staging = heap.streamStagingQueuedBytes + heap.streamStagingSubmittedBytes + heap.streamStagingReusableBytes
        Swag.require(staging <= heap.usedBytes)
        result.queued    += heap.streamStagingQueuedBytes
        result.submitted += heap.streamStagingSubmittedBytes
        result.reusable  += heap.streamStagingReusableBytes
    }

    Swag.require(result.queued + result.submitted + result.reusable == streamStagingSize(device))
    return result
}

// Retiring a burst releases excess staging, leaving a reusable block for small steady uploads.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const MiB = 1024 * 1024_u64
    const Burst = 9 * MiB
    const Cache = 16 * MiB
    for memoryBudget in [0_u64, 128 * MiB]
    {
        let device = expect VulkanDevice.open({validation: Env.variable("SWAG_GPU_VALIDATION") == "1", memoryBudget: memoryBudget})
        defer VulkanDevice.close(device)
        let gpu: IDevice = device
        var payload: Array!{u8}
        payload.resize(Burst)
        payload[0] = 0x7B

        var gate = Sync.Event.create()
        var worker: Swag.Work
        Diagnostics.submitTransferWork(device, ref worker, func|ref gate|() { gate.wait() })
        defer
        {
            gate.signal()
            worker.wait()
            device.drainStreamTransfers()
        }

        var destinations: [VulkanDevice.StreamBatchesInFlight] BufferHandle
        for ref buffer in destinations
        {
            deref buffer = expect device.createStreamDestination({size: Burst, usage: .CopySource})
        }

        defer
        {
            for buffer in destinations
            {
                gpu.destroyBuffer(buffer)
            }
        }

        device.setTransferCapture(true)
        for buffer in destinations
        {
            expect gpu.writeBuffer(buffer, 0, payload.toSlice())
            device.sealStreamBatch()
        }
        device.setTransferCapture(false)
        let last = device.latestTransferSequence()
        let fenced = streamStagingSize(device)
        Swag.require(not device.canQueueStreamTransfer() and fenced >= Burst * destinations.count)
        let queued = streamStagingTotals(device)
        Swag.require(queued.queued == fenced and not queued.submitted and not queued.reusable)
        Threading.Thread.sleep(300_ms)
        device.collectStreamTransfers()
        Swag.require(not device.streamDone(last) and streamStagingSize(device) == fenced)

        gate.signal()
        worker.wait()
        Threading.waitUntil("the staging burst reaches its last fence", func|device, last|()->bool
        {
            device.collectStreamTransfers()
            return device.streamDone(last) and device.streamReleased.isEmpty()
        })
        Swag.require(device.hasPendingStagingTrim(), "the staging cache still needs service")

        let before = device.stats()
        var timer: Time.Stopwatch
        timer.start()
        while streamStagingSize(device) > Cache and timer.elapsedMilliseconds() < 800
        {
            expect device.beginStreamingUploads()
            device.endStreamingUploads()
            Threading.Thread.sleep(2_ms)
        }
        let trimmed = streamStagingSize(device)
        let after = device.stats()
        let idle = streamStagingTotals(device)
        Swag.require(idle.reusable == trimmed and not idle.queued and not idle.submitted)
        Console.printf("stream staging: cap %, fenced %, retained %, used % to %, allocated % to %, elapsed % ms\n",
                       memoryBudget, fenced, trimmed, before.usedBytes, after.usedBytes,
                       before.allocatedBytes, after.allocatedBytes, timer.elapsedMilliseconds())
        Swag.require(trimmed > 0 and trimmed <= Cache and after.usedBytes < before.usedBytes)
        Swag.require(not memoryBudget or after.allocatedBytes < before.allocatedBytes)
        Swag.require(not device.hasPendingStagingTrim())

        let allocations = Diagnostics.allocationCount(device)
        for _ in 12
        {
            device.setTransferCapture(true)
            expect gpu.writeBuffer(destinations[0], 0, payload.toSlice()[until MiB])
            device.setTransferCapture(false)
            let sequence = device.latestTransferSequence()
            device.sealStreamBatch()
            Threading.waitUntil("the small upload finishes", func|device, sequence|()->bool
            {
                device.collectStreamTransfers()
                return device.streamDone(sequence)
            })
        }
        Swag.require(streamStagingSize(device) == trimmed and Diagnostics.allocationCount(device) == allocations)

        let readback = expect gpu.createBuffer({size: 4, usage: .CopyDest, memory: .Readback}, [])
        defer gpu.destroyBuffer(readback)
        var commands: CommandList
        commands.barrier(Barrier.ofBuffer(destinations[0], .AnyRead, .CopySource))
        commands.copyBuffer(destinations[0], 0, readback, 0, 4)
        expect gpu.wait(expect gpu.submit({lists: [ref commands]}))
        expect gpu.invalidateBuffer(readback, 0, 4)
        Swag.require((expect gpu.mapBuffer(readback))[0] == payload[0])
        Swag.require(not device.stats().validationMessages)
    }
}


// Implicit uploads use their staging only on graphics. An unrelated queue that
// has not completed must not keep this chunk from serving the following upload.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Bytes = 2 * VulkanChunkSize
    let device = expect VulkanDevice.open({validation: true, shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device
    let destination = expect gpu.createBuffer({size: Bytes, usage: .CopySource}, [])
    defer gpu.destroyBuffer(destination)
    var payload: Array!{u8}
    payload.resize(Bytes)
    expect device.finishUploads()

    let timeline = VkSemaphoreTypeCreateInfo{semaphoreType: .VK_SEMAPHORE_TYPE_TIMELINE}
    let create = VkSemaphoreCreateInfo{pNext: ref timeline}
    var graphicsGate: VkSemaphore
    expect check(device.vkd.vkCreateSemaphore(device.device, ref create, null, ref graphicsGate))
    defer device.vkd.vkDestroySemaphore(device.device, graphicsGate, null)

    var extraTimeline: VkSemaphore
    let singleQueue = device.queues.count == 1
    if singleQueue
    {
        // Model the unrelated queue's completion on drivers that expose only one queue.
        expect check(device.vkd.vkCreateSemaphore(device.device, ref create, null, ref extraTimeline))
        device.queues.add({timeline: extraTimeline})
    }
    defer
    {
        if singleQueue
        {
            device.queues.resize(1)
            device.vkd.vkDestroySemaphore(device.device, extraTimeline, null)
        }
    }

    var first, second, pendingBytes: u64
    scope
    {
        let submitted = device.queues[1].submitted
        device.queues[1].submitted = submitted + 1
        defer device.queues[1].submitted = submitted

        payload[0] = 17
        expect gpu.writeBuffer(destination, 0, payload.toSlice())
        let wait = VkSemaphoreSubmitInfo{semaphore: graphicsGate, value: 1, stageMask: .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT}
        let gate = VkSubmitInfo2{waitSemaphoreInfoCount: 1, pWaitSemaphoreInfos: ref wait}
        let queue = device.queues[0].queue
        let signal = VkSemaphoreSignalInfo{semaphore: graphicsGate, value: 1}
        expect check(device.vkd.vkQueueSubmit2(queue, 1, ref gate, cast(VkFence, 0)))
        var opened = false
        defer
        {
            if not opened
            {
                discard device.vkd.vkSignalSemaphore(device.device, ref signal)
                discard device.vkd.vkQueueWaitIdle(queue)
            }
        }

        expect device.flushUploads()
        device.collect(false)
        pendingBytes = device.chunks.back().used
        expect check(device.vkd.vkSignalSemaphore(device.device, ref signal))
        opened = true
        expect device.finishUploads()
        first = device.chunks.count

        payload[0] = 31
        expect gpu.writeBuffer(destination, 0, payload.toSlice())
        expect device.finishUploads()
        second = device.chunks.count
        Swag.require(device.queues[1].completed < device.queues[1].submitted)
    }

    Swag.require(pendingBytes == Bytes, "an incomplete graphics upload lost its staging")
    Swag.require(second == first, "the second upload needed another chunk after graphics completed")
    let readback = expect gpu.createBuffer({size: 4, usage: .CopyDest, memory: .Readback}, [])
    defer gpu.destroyBuffer(readback)
    var commands: CommandList
    commands.barrier(Barrier.ofBuffer(destination, .AnyRead, .CopySource))
    commands.copyBuffer(destination, 0, readback, 0, 4)
    expect gpu.wait(expect gpu.submit({lists: [ref commands]}))
    expect gpu.invalidateBuffer(readback, 0, 4)
    Swag.require((expect gpu.mapBuffer(readback))[0] == 31)
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

// A private target readback can be discarded in flight. Its memory is held
// until the copies finish, independent of work on another queue.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Width  = 2048_u32
    const Height = 1024_u32
    const Bytes  = cast(u64, Width) * Height * 4
    let device = expect VulkanDevice.open({validation: true, shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device
    let target = expect gpu.createTarget({width: Width, height: Height})
    defer gpu.destroyTarget(target)
    let owned = expect gpu.createBuffer({size: Bytes, memory: .Readback}, [])
    let generic = expect gpu.createBuffer({size: Bytes, memory: .Readback}, [])
    defer gpu.destroyBuffer(owned)
    defer gpu.destroyBuffer(generic)
    let ownedBytes = (expect device.buffer(owned)).allocation.size
    let genericBytes = (expect device.buffer(generic)).allocation.size
    var commands: CommandList
    commands.beginPass(target, {1, 0, 0, 1})
    commands.endPass()
    expect gpu.wait(expect gpu.submit({lists: [ref commands]}))

    let timeline = VkSemaphoreTypeCreateInfo{semaphoreType: .VK_SEMAPHORE_TYPE_TIMELINE}
    let create = VkSemaphoreCreateInfo{pNext: ref timeline}
    var graphicsGate: VkSemaphore
    expect check(device.vkd.vkCreateSemaphore(device.device, ref create, null, ref graphicsGate))
    defer device.vkd.vkDestroySemaphore(device.device, graphicsGate, null)
    var extraTimeline: VkSemaphore
    let singleQueue = device.queues.count == 1
    if singleQueue
    {
        expect check(device.vkd.vkCreateSemaphore(device.device, ref create, null, ref extraTimeline))
        device.queues.add({timeline: extraTimeline})
    }
    defer
    {
        if singleQueue
        {
            device.queues.resize(1)
            device.vkd.vkDestroySemaphore(device.device, extraTimeline, null)
        }
    }

    let before = device.stats().retiringBytes
    scope
    {
        let unrelated = ref device.queues[1]
        unrelated.submitted += 1

        var wait = VkSemaphoreSubmitInfo{semaphore: graphicsGate, value: 1, stageMask: .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT}
        let gate = VkSubmitInfo2{waitSemaphoreInfoCount: 1, pWaitSemaphoreInfos: ref wait}
        let queue = device.queues[0].queue
        let first = VkSemaphoreSignalInfo{semaphore: graphicsGate, value: 1}
        let second = VkSemaphoreSignalInfo{semaphore: graphicsGate, value: 2}
        var opened = false
        defer
        {
            if not opened
            {
                discard device.vkd.vkSignalSemaphore(device.device, ref second)
                discard device.vkd.vkQueueWaitIdle(queue)
            }
        }

        expect check(device.vkd.vkQueueSubmit2(queue, 1, ref gate, cast(VkFence, 0)))
        let finalCopy = expect gpu.copyTargetToBuffer(target, owned, 0)
        wait.value = 2
        expect check(device.vkd.vkQueueSubmit2(queue, 1, ref gate, cast(VkFence, 0)))
        let comparison = expect gpu.copyTargetToBuffer(target, generic, 0)
        device.destroyTargetReadbackAfter(owned, finalCopy)
        device.collect(false)
        Swag.require(not gpu.isComplete(finalCopy) and device.stats().retiringBytes == before + ownedBytes)

        expect check(device.vkd.vkSignalSemaphore(device.device, ref first))
        expect gpu.wait(finalCopy)
        Swag.require(not gpu.isComplete(comparison) and device.stats().retiringBytes == before)

        expect check(device.vkd.vkSignalSemaphore(device.device, ref second))
        opened = true
        expect gpu.wait(comparison)
        expect gpu.invalidateBuffer(generic, 0, Bytes)
        let pixels = expect gpu.mapBuffer(generic)
        Swag.require(pixels[0 until 4] == [255_u8, 0, 0, 255] and pixels[Bytes - 4 until Bytes] == [255_u8, 0, 0, 255])
        gpu.destroyBuffer(generic)
        device.collect(false)
        Swag.require(device.queues[1].completed < device.queues[1].submitted)
        Swag.require(device.stats().retiringBytes == before + genericBytes)
        Console.printf("target copy retirement: % bytes released, % bytes held by the unrelated queue\n", ownedBytes, genericBytes)
        let complete = VkSemaphoreSignalInfo{semaphore: unrelated.timeline, value: unrelated.submitted}
        expect check(device.vkd.vkSignalSemaphore(device.device, ref complete))
    }

    device.collectCompletedResources()
    Swag.require(device.stats().retiringBytes == before)
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

var g_BlockedStreamTimeline: VkSemaphore
var g_SampleStreamCounter: maybe PFN_vkGetSemaphoreCounterValue

#[Swag.CallingConvention(.C)]
func impossibleStreamCounter(device: VkDevice, semaphore: VkSemaphore, value: maybe *u64)->VkResult
{
    if semaphore == g_BlockedStreamTimeline
    {
        deref unwrap value = Swag.U64.Max
        return .VK_SUCCESS
    }

    return (unwrap g_SampleStreamCounter)(device, semaphore, value)
}

impl DeviceTable
{
    mtd setStreamCounter(poll: PFN_vkGetSemaphoreCounterValue)
    {
        .vkGetSemaphoreCounterValue = poll
    }
}

// A Vulkan driver can report an impossible success value before it reports device loss.
// A pending upload must keep its recording, staging and publication ticket until real completion.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect VulkanDevice.open({validation: Env.variable("SWAG_GPU_VALIDATION") == "1", shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device
    let destination = expect device.createStreamDestination({size: 4, usage: .CopySource})
    defer gpu.destroyBuffer(destination)
    let payload: [4] u8 = [81, 19, 201, 7]

    let timeline = VkSemaphoreTypeCreateInfo{semaphoreType: .VK_SEMAPHORE_TYPE_TIMELINE}
    let create = VkSemaphoreCreateInfo{pNext: ref timeline}
    var gate: VkSemaphore
    expect check(device.vkd.vkCreateSemaphore(device.device, ref create, null, ref gate))
    defer device.vkd.vkDestroySemaphore(device.device, gate, null)
    let queue  = device.queues[0].queue
    let wait   = VkSemaphoreSubmitInfo{semaphore: gate, value: 1, stageMask: .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT}
    let hold   = VkSubmitInfo2{waitSemaphoreInfoCount: 1, pWaitSemaphoreInfos: ref wait}
    let signal = VkSemaphoreSignalInfo{semaphore: gate, value: 1}
    expect check(device.vkd.vkQueueSubmit2(queue, 1, ref hold, cast(VkFence, 0)))
    var opened = false
    defer
    {
        if not opened
        {
            discard device.vkd.vkSignalSemaphore(device.device, ref signal)
            discard device.vkd.vkQueueWaitIdle(queue)
        }
    }

    device.setTransferCapture(true)
    expect gpu.writeBuffer(destination, 0, payload)
    let pending = unwrap device.streamDraft
    device.setTransferCapture(false)
    device.sealStreamBatch()
    pending.work.wait()
    let sequence = device.latestTransferSequence()
    let recordings = device.streamRecordingsBusy
    var actual: u64
    expect check(device.vkd.vkGetSemaphoreCounterValue(device.device, device.streamTimeline, ref actual))
    Swag.require(pending.submitted and actual < sequence and not device.streamDone(sequence))
    let submitted = streamStagingTotals(device)
    Swag.require(submitted.submitted > 0 and not submitted.queued and not submitted.reusable)
    scope
    {
        g_BlockedStreamTimeline = device.streamTimeline
        g_SampleStreamCounter = device.vkd.vkGetSemaphoreCounterValue
        device.vkd.setStreamCounter(ref impossibleStreamCounter)
        defer device.vkd.setStreamCounter(unwrap g_SampleStreamCounter)
        device.collectStreamTransfers()
    }

    Swag.require(not device.streamDone(sequence), "an impossible counter published an unfinished asset upload")
    Swag.require(device.streamRetired < sequence and device.streamRecordingsBusy == recordings)
    expect check(device.vkd.vkSignalSemaphore(device.device, ref signal))
    opened = true
    Threading.waitUntil("the real transfer signal retires the upload", func|device, sequence|()->bool
    {
        device.collectStreamTransfers()
        return device.streamDone(sequence)
    })
    Swag.require(device.streamRetired == sequence and not device.streamRecordingsBusy)
    let reusable = streamStagingTotals(device)
    Swag.require(reusable.reusable == submitted.submitted and not reusable.queued and not reusable.submitted)

    let readback = expect gpu.createBuffer({size: 4, usage: .CopyDest, memory: .Readback}, [])
    defer gpu.destroyBuffer(readback)
    var commands: CommandList
    commands.barrier(Barrier.ofBuffer(destination, .AnyRead, .CopySource))
    commands.copyBuffer(destination, 0, readback, 0, 4)
    expect gpu.wait(expect gpu.submit({lists: [ref commands]}))
    expect gpu.invalidateBuffer(readback, 0, 4)
    Swag.require((expect gpu.mapBuffer(readback))[until 4] == payload[0 to])
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

// A single-queue adapter can still exercise an implicit write waiting on a second timeline.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect VulkanDevice.open({validation: Env.variable("SWAG_GPU_VALIDATION") == "1"})
    defer VulkanDevice.close(device)
    if device.queues.count != 1
    {
        return
    }

    let gpu: IDevice = device
    let target = expect gpu.createBuffer({size: 4, usage: .Storage}, [])
    defer gpu.destroyBuffer(target)
    let timeline = VkSemaphoreTypeCreateInfo{semaphoreType: .VK_SEMAPHORE_TYPE_TIMELINE}
    let create = VkSemaphoreCreateInfo{pNext: ref timeline}
    var reader: VkSemaphore
    expect check(device.vkd.vkCreateSemaphore(device.device, ref create, null, ref reader))
    defer device.vkd.vkDestroySemaphore(device.device, reader, null)
    let previous = device.kindQueue[1]
    device.kindQueue[1] = 1
    device.queues.add({timeline: reader, submitted: 1})
    defer
    {
        device.queues.resize(1)
        device.kindQueue[1] = previous
    }

    let readers: [1] SubmitTicket = [{.Compute, 1, device.ticketIssuer}]
    expect device.orderUploadsAfter(readers)
    let bytes: [4] u8 = [17, 18, 19, 20]
    expect gpu.writeBuffer(target, 0, bytes)
    expect device.flushUploads()
    let upload = device.graphicsTicket()
    let completedEarly = expect device.waitQueueFor(0, upload.value, 20_000_000)
    let signal = VkSemaphoreSignalInfo{semaphore: reader, value: 1}
    expect check(device.vkd.vkSignalSemaphore(device.device, ref signal))
    expect gpu.wait(upload)
    Swag.require(not completedEarly and not device.uploadWaits[1].isValid())
}
