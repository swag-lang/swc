#global private

using Core, Core.Math

// An admitted asset upload must reach the GPU even if the application stops submitting frames.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu:  IDevice = device
    let data: [4] u8  = [2, 4, 6, 8]
    device.captureTransfers = true
    let buffer = expect gpu.createBuffer({size: data.count, usage: .Storage}, data)
    defer gpu.destroyBuffer(buffer)
    device.captureTransfers = false
    let sequence = device.streamSequence
    Swag.require(sequence > 0 and not device.streamDone(sequence))
    device.sealStreamBatch()

    var clock: Time.Stopwatch
    clock.start()
    while not device.streamDone(sequence) and clock.elapsedMilliseconds() < 60_000
    {
        device.collectStreamTransfers()
        Threading.Thread.sleep(1_ms)
    }

    Swag.require(device.streamDone(sequence), "an asset transfer waited for a draw submission")
}

// A full Vulkan transfer queue must not discard a prepared texture for a finer or coarser chain.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let streaming    = ImageStreaming.create(gpu.features(), null, false, device: device)
    defer ImageStreaming.close(streaming)
    let desc = TextureDesc{width: 8, height: 8, format: .Rgba8, levels: 2}

    for dropping in [false, true]
    {
        let first = dropping ? 1_u32 : 0_u32
        var image = StreamedImage{dataUse: true, resident: dropping ? 0_u32 : 1_u32}
        var replacements: [2] ImageReplacement
        defer gpu.destroyTexture(replacements[1].texture)

        Swag.require(not expect streaming.prepareReplacement(ref image, first, dropping, desc, false, ref replacements))
        let prepared = unwrap image.preparation
        prepared.work.wait()
        Swag.require(not expect streaming.prepareReplacement(ref image, first, dropping, desc, false, ref replacements))
        prepared.work.wait()
        Swag.require(prepared.stage == .Views)

        device.captureTransfers = true
        defer device.captureTransfers = false
        var uploads: Array!{BufferHandle}
        defer
        {
            device.drainStreamTransfers()
            for buffer in uploads
            {
                gpu.destroyBuffer(buffer)
            }
        }

        for VulkanDevice.StreamBatchesInFlight
        {
            uploads.add(expect gpu.createBuffer({size: 4, usage: .Storage}, "data"))
            device.sealStreamBatch()
        }

        Swag.require(not device.canQueueStreamTransfer())
        for 2
        {
            Swag.require(not expect streaming.prepareReplacement(ref image, first, dropping, desc, false, ref replacements),
                         "a full transfer queue detached a prepared texture")
            Swag.require(image.preparation == prepared and not replacements[1].texture.isValid())
        }

        device.drainStreamTransfers()
        Swag.require(expect streaming.prepareReplacement(ref image, first, dropping, desc, false, ref replacements))
        Swag.require(not image.preparation and replacements[1].texture.isValid())
    }
}

// Appends keep the published buffer and its prefix. A compaction can rewrite that prefix
// only in a replacement, so a preceding frame can still read the old table.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)

    func transfer(device: *VulkanDevice, published, pending: *ElementArray, values: [..] const Vector4, kept: u64, appendOnly: bool)
    {
        scope
        {
            device.captureTransfers = true
            defer device.captureTransfers = false
            expect pending.writeSnapshot(device, published, values, kept, appendOnly)
        }

        device.drainStreamTransfers()
    }

    func requireValues(gpu: IDevice, buffer: BufferHandle, values: [..] const Vector4)
    {
        let size     = values.count * #sizeof(Vector4)
        let readback = expect gpu.createBuffer({size: size, usage: .CopyDest, memory: .Readback}, [])
        defer gpu.destroyBuffer(readback)

        var commands: CommandList
        commands.barrier(Barrier.ofBuffer(buffer, .AnyRead, .CopySource))
        commands.copyBuffer(buffer, 0, readback, 0, size)
        commands.barrier(Barrier.ofBuffer(buffer, .CopySource, .AnyRead))
        let ticket = expect submitList(gpu, ref commands)
        expect gpu.wait(ticket)
        expect gpu.invalidateBuffer(readback, 0, size)
        let mapped = expect gpu.mapBuffer(readback)
        let result = Swag.makeSlice(cast([*] const Vector4, mapped.buffer), values.count)
        for value, i in values
        {
            Swag.require(result[i] == deref value)
        }
    }

    var published, pending: ElementArray
    defer published.release(device)
    defer pending.release(device)
    let values: [3] Vector4 = [{1, 2, 3, 4}, {5, 6, 7, 8}, {9, 10, 11, 12}]
    transfer(device, ref published, ref pending, values[0 until 1], 0, false)
    published.publishSnapshot(device, ref pending)
    let initial = published.buffer

    transfer(device, ref published, ref pending, values[0 until 2], 1, true)
    Swag.require(published.buffer == initial and pending.buffer.isValid())
    published.publishSnapshot(device, ref pending)
    let grown = published.buffer

    transfer(device, ref published, ref pending, values, 2, true)
    Swag.require(not pending.buffer.isValid() and published.buffer == grown)
    requireValues(device, grown, values)

    transfer(device, ref published, ref pending, values[1 until 3], 0, false)
    requireValues(device, grown, values)
    published.publishSnapshot(device, ref pending)
    Swag.require(published.buffer != grown)
    requireValues(device, published.buffer, values[1 until 3])
}

// Scattered ranges written at once reach the GPU at their own offsets and leave the rest alone.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    var initial: [64] u8
    for index in initial.count
    {
        initial[index] = cast(u8, 100 + index)
    }

    let buffer = expect gpu.createBuffer({size: 64, usage: .Storage}, initial)
    defer gpu.destroyBuffer(buffer)
    let first:  [8] u8 = [1, 2, 3, 4, 5, 6, 7, 8]
    let second: [4] u8 = [9, 10, 11, 12]
    let writes: [3] BufferWrite = [{40, first}, {20, []}, {4, second}]
    expect gpu.writeBufferRanges(buffer, writes)

    let readback = expect gpu.createBuffer({size: 64, usage: .CopyDest, memory: .Readback}, [])
    defer gpu.destroyBuffer(readback)
    var commands: CommandList
    commands.barrier(Barrier.ofBuffer(buffer, .AnyRead, .CopySource))
    commands.copyBuffer(buffer, 0, readback, 0, 64)
    commands.barrier(Barrier.ofBuffer(buffer, .CopySource, .AnyRead))
    let ticket = expect submitList(gpu, ref commands)
    expect gpu.wait(ticket)
    expect gpu.invalidateBuffer(readback, 0, 64)

    var expected = initial
    Memory.copy(ref expected[40], ref first[0], first.count)
    Memory.copy(ref expected[4], ref second[0], second.count)
    Swag.require((expect gpu.mapBuffer(readback))[0 until 64] == expected)
    Swag.require(device.stats().validationMessages == 0)
}
