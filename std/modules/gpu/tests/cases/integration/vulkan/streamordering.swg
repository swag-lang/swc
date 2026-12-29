#global private
#global namespace Vulkan

using Core

// A packed page burst only orders overlapping accesses and preserves the copied prefix.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Pages = 1024_u64
    const PageBytes = 4096_u64
    const Bytes = Pages * PageBytes
    let device = expect VulkanDevice.open({validation: Env.variable("SWAG_GPU_VALIDATION") == "1"})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device
    let original = expect device.createStreamDestination({size: Bytes, usage: .Storage})
    defer gpu.destroyBuffer(original)
    let grown = expect device.createStreamDestination({size: Bytes + PageBytes, usage: .CopySource})
    defer gpu.destroyBuffer(grown)
    var payload: Array!{u8}
    payload.resize(Bytes)
    for page in Pages
    {
        payload[page * PageBytes] = cast(u8, 1 + page % 251)
    }

    let first: [4] u8 = [2, 4, 6, 8]
    let later: [4] u8 = [9, 8, 7, 6]
    let patch: [4] u8 = [21, 22, 23, 24]
    device.setTransferCapture(true)
    defer
    {
        device.setTransferCapture(false)
        device.drainStreamTransfers()
    }

    for page in Pages
    {
        let at = page * PageBytes
        expect gpu.writeBuffer(original, at, payload.toSlice()[at until at + PageBytes])
    }

    expect gpu.writeBuffer(original, 0, first)
    expect device.copyUploadBufferPrefix(original, grown, Bytes)
    expect gpu.writeBuffer(original, 0, later)
    expect gpu.writeBuffer(grown, Bytes, payload.toSlice()[until PageBytes])
    expect gpu.writeBuffer(grown, 4, patch)
    let batch = unwrap device.streamDraft
    var orderedPages = 0_u64
    for copy in batch.copies.toSlice()[until Pages] where copy.ordered
    {
        orderedPages += 1
    }
    let overlap     = batch.copies[Pages].ordered
    let prefix      = batch.copies[Pages + 1].ordered
    let afterPrefix = batch.copies[Pages + 2].ordered
    let tail        = batch.copies[Pages + 3].ordered
    let patched     = batch.copies[Pages + 4].ordered

    var timer: Time.Stopwatch
    timer.start()
    device.setTransferCapture(false)
    device.sealStreamBatch()
    batch.work.wait()
    let recordMicros = timer.elapsedMicroseconds()
    let sequence = device.latestTransferSequence()
    Threading.waitUntil("the packed page writes and prefix copy retire", func|device, sequence|()->bool
    {
        device.collectStreamTransfers()
        return device.streamDone(sequence)
    })
    Console.printf("packed transfers: % disjoint writes, % ordered; batch record and submit % us\n",
                   Pages, orderedPages, recordMicros)
    Swag.require(not orderedPages and overlap and prefix and afterPrefix and not tail and patched)

    let readback = expect gpu.createBuffer({size: Bytes + PageBytes, usage: .CopyDest, memory: .Readback}, [])
    defer gpu.destroyBuffer(readback)
    var commands: CommandList
    commands.barrier(Barrier.ofBuffer(grown, .AnyRead, .CopySource))
    commands.copyBuffer(grown, 0, readback, 0, Bytes + PageBytes)
    expect gpu.wait(expect gpu.submit({lists: [ref commands]}))
    expect gpu.invalidateBuffer(readback, 0, Bytes + PageBytes)
    let copied = expect gpu.mapBuffer(readback)
    Swag.require(copied[until 4] == first[0 to] and copied[4 until 8] == patch[0 to])
    Swag.require(copied[8 until Bytes] == payload.toSlice()[8 to])
    Swag.require(copied[Bytes to] == payload.toSlice()[until PageBytes])
    Swag.require(not device.stats().validationMessages)
}
