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
