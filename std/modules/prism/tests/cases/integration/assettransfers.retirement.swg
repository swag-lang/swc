#global private

using Core

func finishService(renderer: *Renderer)
{
    Threading.waitUntil("retirement releases its last resource without a frame", func|renderer|()->bool
    {
        let pending = expect renderer.serviceStreaming()
        return not pending
    })
    Swag.require(renderer.isStreamingSettled())
}

// Uncapped service submits pending uploads that hold resources and recycles the resources afterwards.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    let desc = TextureDesc{width: 4, height: 4, format: .Rgba8, mipmaps: false}
    let drawOnly = expect gpu.createTexture(desc, [])
    gpu.destroyTexture(drawOnly)
    Swag.require(renderer.isStreamingSettled(), "draw-only garbage keeps streaming busy")

    var entry: Descriptor
    scope
    {
        expect device.beginStreamingUploads()
        defer device.endStreamingUploads()
        let texture = expect gpu.createTexture(desc, [])
        entry = expect gpu.createTextureDescriptor(texture)
        var pixels: [4 * 4 * 4] u8
        expect gpu.writeTexture({texture: texture}, pixels)
        gpu.destroyDescriptor(entry)
        gpu.destroyTexture(texture)
    }

    Swag.require(device.stats().retiringBytes > 0)
    finishService(ref renderer)
    Swag.require(device.stats().retiringBytes == 0, "uncapped service left the texture in the retirement queue")

    let replacement = expect gpu.createTexture(desc, [])
    defer gpu.destroyTexture(replacement)
    let reused = expect gpu.createTextureDescriptor(replacement)
    defer gpu.destroyDescriptor(reused)
    Swag.require(reused.index == entry.index)
}

// Cache maintenance keeps service available after all submitted uploads have completed.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Burst = 24 * 1024 * 1024_u64
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    let buffer = expect device.createStreamDestination({size: Burst, usage: .Storage})
    defer gpu.destroyBuffer(buffer)
    var data: Array!{u8}
    data.resize(Burst)
    device.setTransferCapture(true)
    expect gpu.writeBuffer(buffer, 0, data.toSlice())
    device.setTransferCapture(false)
    let sequence = device.latestTransferSequence()
    device.sealStreamBatch()
    Threading.waitUntil("the burst retires outside a rendered frame", func|device, sequence|()->bool
    {
        device.collectStreamTransfers()
        return device.streamDone(sequence) and not device.completedTransferRecordings()
    })

    let before = device.stats().usedBytes
    Swag.require(renderer.isStreamingSettled() and device.hasPendingStagingTrim())
    finishService(ref renderer)
    Swag.require(not device.hasPendingStagingTrim() and device.stats().usedBytes + Burst <= before)
}

// The last completed transfer remains pending service until its callback and host storage retire.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    for budget in [0_u64, 512_u64 * 1024 * 1024]
    {
        let device = openTestDevice({validation: true, shaderFallbacks: false, memoryBudget: budget})
        defer closeTestDevice(device)
        var renderer = expect Renderer.create(device, {quality: .Reference})
        var gate = Sync.Event.create()
        var entered = 0_u32
        defer
        {
            gate.signal()
            device.drainStreamTransfers()
        }

        discard expect device.prepareTransferBatch()
        discard expect device.keepStreamPayload("payload that must retire with the recording")
        expect device.onStreamRetired(func|ref gate, ref entered|()
        {
            Swag.atomicStore(ref entered, 1)
            gate.wait()
        })
        let sequence = device.latestTransferSequence()
        device.sealStreamBatch()

        Threading.waitUntil("the last transfer starts its cleanup callback", func|ref renderer, ref entered|()->bool
        {
            discard expect renderer.serviceStreaming()
            return Swag.atomicLoad(ref entered) != 0
        })

        Swag.require(device.streamDone(sequence) and device.completedTransferRecordings() == 1)
        let pending = expect renderer.serviceStreaming()
        Swag.check(pending and not renderer.isStreamingSettled(), "service went idle while a transfer cleanup was held")
        gate.signal()
        finishService(ref renderer)
        Swag.require(device.completedTransferRecordings() == 0, "the finished transfer still owns its payload")
    }
}

// A prepared image still owns its allocation while the native destruction job waits on the worker.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    for budget in [0_u64, 512_u64 * 1024 * 1024]
    {
        let device = openTestDevice({validation: true, shaderFallbacks: false, memoryBudget: budget})
        defer closeTestDevice(device)
        let gpu: IDevice = device
        var renderer = expect Renderer.create(gpu, {quality: .Reference})
        // This image owns a dedicated allocation under either budget, so commitment can fall.
        let desc = TextureDesc{width: 4096, height: 2048, format: .Rgba8, mipmaps: false}
        let prep = unwrap device.prepareStreamedImage([desc, {}, {}])
        prep.waitForPreparation()
        discard expect device.advanceStreamedImage(prep)
        prep.waitForPreparation()
        let prepared = expect device.advanceStreamedImage(prep)
        Swag.require(prepared)
        let texture = expect device.takeStreamedTexture(prep, 0)
        prep.cancel()
        let entry = expect gpu.createTextureDescriptor(texture)
        finishService(ref renderer)

        var gate = Sync.Event.create()
        var worker: Swag.Work
        Gpu.Diagnostics.submitImageWork(device, ref worker, func|ref gate|() { gate.wait() })
        defer
        {
            gate.signal()
            worker.wait()
        }

        let before = device.stats()
        gpu.destroyDescriptor(entry)
        gpu.destroyTexture(texture)
        let pending = expect renderer.serviceStreaming()
        Swag.check(pending and not renderer.isStreamingSettled(), "service went idle while an image destruction was held")
        let held = device.stats()
        Swag.require(held.retiringBytes > 0 and held.usedBytes == before.usedBytes and held.allocatedBytes == before.allocatedBytes)

        gate.signal()
        finishService(ref renderer)
        let after = device.stats()
        Swag.require(after.retiringBytes == 0 and after.usedBytes < before.usedBytes and after.allocatedBytes < before.allocatedBytes)

        let replacement = expect gpu.createTexture(desc, [])
        defer gpu.destroyTexture(replacement)
        let reused = expect gpu.createTextureDescriptor(replacement)
        defer gpu.destroyDescriptor(reused)
        Swag.require(reused.index == entry.index)
    }
}

// A failed allocation may leave only leases in a transfer draft. Its cleanup can run while
// older copies are still blocked, without making those older transfers publishable.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var gate = Sync.Event.create()
    var worker: Swag.Work
    var released: AtomicValue!{u32}
    Gpu.Diagnostics.submitTransferWork(device, ref worker, func|ref gate|() { gate.wait() })
    defer
    {
        device.setTransferCapture(false)
        gate.signal()
        worker.wait()
        device.drainStreamTransfers()
    }

    device.setTransferCapture(true)
    let buffer = expect gpu.createBuffer({size: 4, usage: .Storage}, "data")
    defer gpu.destroyBuffer(buffer)
    let first = device.latestTransferSequence()
    device.sealStreamBatch()
    const Drafts = VulkanDevice.StreamBatchesInFlight * 2
    var last = 0_u64
    for _ in Drafts
    {
        last = expect device.prepareTransferBatch()
        discard expect device.keepStreamPayload("retained until the draft is discarded")
        expect device.onStreamRetired(func|ref released|() { discard released.add(1) })
        device.sealStreamBatch()
        Swag.require(device.canQueueStreamTransfer(), "empty drafts occupied the slots for real copies")
    }

    Threading.waitUntil("the empty drafts release their leases before the copy moves", func|device, ref released|()->bool
    {
        device.collectStreamTransfers()
        return released.load() == Drafts
    })
    Swag.require(not device.streamDone(first) and not device.streamDone(last))

    expect gpu.writeBuffer(buffer, 0, "next")
    let next = device.latestTransferSequence()
    device.sealStreamBatch()
    let tail = expect device.prepareTransferBatch()
    device.sealStreamBatch()
    gate.signal()
    worker.wait()
    device.drainStreamTransfers()
    Swag.require(device.streamDone(first) and device.streamDone(last) and device.streamDone(next) and device.streamDone(tail))
    Swag.require(device.completedTransferRecordings() == 0)
}
