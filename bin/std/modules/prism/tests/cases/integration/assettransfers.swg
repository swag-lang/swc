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
