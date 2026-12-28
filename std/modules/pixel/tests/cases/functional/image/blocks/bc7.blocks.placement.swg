#global private

using Core

#test
{
    // This checksum was captured from the native decoder before sharing its core.
    var reference = Image.create(133, 129, .RGBA8)
    let payload = bc7PlacementPayload(133, 129)
    expect TextureBlocks.decode(ref reference, payload.toSlice(), .BC7, true)
    Swag.require(Hash.Crc32.compute(reference.pixels.toSlice()) == 3883534757)
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyBc7PlacementDevice(device)

    // A reserved prefix stays transparent even when other bits are set.
    const Reserved = [0_u8, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]
    var image = Image.create(3, 4, .RGBA8)
    expect TextureBlocks.decodeBlocksGpu(ref image, Reserved, .BC7, device)
    for value in image.pixels.toSlice()
    {
        Swag.require(value == 0)
    }
}
