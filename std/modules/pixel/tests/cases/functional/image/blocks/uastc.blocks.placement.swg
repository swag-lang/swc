#global private

using Core, Core.Errors

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyUastcPlacementDevice(device)

    var reserved: [16] u8
    reserved[0] = 0x45
    var image = expandTestImage(.RGBA8, .Premultiplied, 3, 4)
    let original = image
    var error: Swag.Error
    catch TextureBlocks.decodeBlocksGpu(ref image, reserved, .UASTC, device) into error
    Swag.require(error.value() is InvalidFormatError)
    assertRearrangedImage(ref image, ref original)
}

#test
{
    let payload = uastcPlacementPayload()
    let packed = Compress.Zstd.compress(payload.toSlice())
    let fixture = uastcPlacementFixture(packed.toSlice(), 63, 75, 2, topDown: false, srgb: true,
                                         premultiplied: true, rawLength: payload.count, channels: 3)
    let bytes = fixture.toArray()
    let data = bytes.toSlice()

    let reference = expect Image.decode("samples.ktx2", data, {blockPlacement: .Cpu})
    let automatic = expect Image.decode("samples.ktx2", data, {blockPlacement: .Auto})
    assertExpandedStorage(ref automatic, ref reference)
    Swag.require(reference.alphaMode == .Premultiplied)

    let probe = expect Image.decode("samples.ktx2", data, {blockPlacement: .Gpu, decodePixels: false})
    Swag.require(probe.width == 63 and probe.height == 75 and probe.alphaMode == .Premultiplied and not probe.pixels.count)

    var reader = expect ImageReader.decode("samples.ktx2", data, {blockPlacement: .Gpu, transcodeTarget: .BC7})
    let storedBlocks = expect reader.readCompressedTexture(0)
    Swag.require(storedBlocks.format == .BC7 and storedBlocks.isSrgb and storedBlocks.hasAlpha)
    Swag.require(storedBlocks.alphaMode == .Premultiplied and not storedBlocks.isTopDown())

    let levels = expect Ktx2Levels.parse(data)
    let metadata = data[until levels.metadataSize]
    let range = levels.range(0)
    let stored = data[range.offset until range.offset + range.size]
    let source = expect levels.readCompressedLevel(metadata, 0, stored, {transcodeTarget: .ASTC4x4, blockPlacement: .Gpu})
    Swag.require(source.format == .ASTC4x4 and source.hasAlpha and source.isSrgb and not source.isTopDown())
    let owned = expect source.decode(.Cpu)
    assertExpandedStorage(ref owned, ref reference)
}
