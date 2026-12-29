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

// Initial uploads can share an independent batch. Preserving or updating a live image still
// depends on earlier queue work, and an overwrite must leave the preserved copy intact.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect VulkanDevice.open({validation: Env.variable("SWAG_GPU_VALIDATION") == "1", shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device
    let desc = TextureDesc{width: 4, height: 4, format: .Rgba8, mipmaps: false}
    let prep = unwrap device.prepareStreamedImage([desc, desc, desc])
    prep.waitForPreparation()
    discard expect device.advanceStreamedImage(prep)
    prep.waitForPreparation()
    Swag.require(expect device.advanceStreamedImage(prep))
    let original = expect device.takeStreamedTexture(prep, 0)
    defer gpu.destroyTexture(original)
    let saved = expect device.takeStreamedTexture(prep, 1)
    defer gpu.destroyTexture(saved)
    let shared = expect device.takeStreamedTexture(prep, 2)
    defer gpu.destroyTexture(shared)
    prep.cancel()

    var pixels: [64] u8
    for ref value, index in pixels
    {
        deref value = cast(u8, 40 + index)
    }

    let staging = expect gpu.createBuffer({size: pixels.count, memory: .Upload, usage: .CopySource}, pixels)
    defer gpu.destroyBuffer(staging)
    defer
    {
        device.setTransferCapture(false)
        device.drainStreamTransfers()
    }

    device.setTransferCapture(true)
    let initialized = expect gpu.createBuffer({size: pixels.count, usage: .CopySource}, pixels)
    defer gpu.destroyBuffer(initialized)
    expect device.writeTextureFromBuffer({original}, staging, 0, hostWrittenSource: true)
    let fresh = unwrap device.streamDraft
    Swag.require(fresh.copies.count == 2 and not fresh.usesLiveResources())
    device.setTransferCapture(false)
    device.sealStreamBatch()
    device.drainStreamTransfers()

    device.setTransferCapture(true)
    expect gpu.copyTextureLevels(original, 0, saved, 0, 1)
    var newer: [64] u8
    expect gpu.writeTexture({original}, newer)
    expect device.writeTextureFromBuffer({shared}, staging, 0)
    let mixed = device.streamDraft
    Swag.require(mixed.copies.count == 3 and mixed.usesLiveResources())
    for ref copy in mixed.copies
    {
        Swag.require(not copy.independent)
    }

    device.setTransferCapture(false)
    device.sealStreamBatch()
    device.drainStreamTransfers()
    var bytes: Array!{u8}
    expect gpu.readTextureBytes({saved}, ref bytes)
    Swag.require(bytes.toSlice() == pixels[0 to])
    bytes.clear()
    expect gpu.readTextureBytes({original}, ref bytes)
    Swag.require(bytes.toSlice() == newer[0 to])
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}
