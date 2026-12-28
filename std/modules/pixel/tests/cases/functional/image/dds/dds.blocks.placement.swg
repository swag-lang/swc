#global private

using Core, Core.Errors

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyBcPlacementDevice(device)
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    var actual = expandTestImage(.RGBA8, .Straight, 7, 5)
    let original = actual
    let payload = bcPlacementPayload(.BC3, 7, 5)
    var error: Swag.Error
    catch TextureBlocks.decodeBlocksGpu(ref actual, payload.toSlice()[until payload.count - 1], .BC3, device) into error
    Swag.require(error.value() is InvalidFormatError)
    assertRearrangedImage(ref actual, ref original)
    error = {}
    catch TextureBlocks.decodeBlocksGpu(ref actual, payload.toSlice(), .BC6HUnsigned, device) into error
    Swag.require(error.value() is ImageProcessingError)
    assertRearrangedImage(ref actual, ref original)
    error = {}
    catch TextureBlocks.decodeBlocksGpu(ref actual, payload.toSlice(), .BC3, device, footprint: {5, 5}) into error
    Swag.require(error.value() is ImageProcessingError)
    assertRearrangedImage(ref actual, ref original)
}

#test
{
    let payload = bcPlacementPayload(.BC3, 7, 5)
    let bytes = syntheticBcPlacementDds(77, 7, 5, payload.toSlice())
    let automatic = expect Image.decode("blocks.dds", bytes.toSlice(), {blockPlacement: .Auto})
    let cpu = expect Image.decode("blocks.dds", bytes.toSlice(), {blockPlacement: .Cpu})
    assertExpandedStorage(ref automatic, ref cpu)

    let probe = expect Image.decode("blocks.dds", bytes.toSlice(), {blockPlacement: .Gpu, decodePixels: false})
    Swag.require(probe.width == 7 and probe.height == 5 and probe.pixelFormat == .RGBA8 and probe.pixels.count == 0)

    var reader = expect ImageReader.decode("blocks.dds", bytes.toSlice(), {blockPlacement: .Gpu})
    let compressed = expect reader.readCompressedTexture(0)
    Swag.require(compressed.format == .BC3 and Slice.equals(compressed.data(), payload.toSlice()))
}

#test
{
    let payload = bcPlacementPayload(.BC3, 7, 5)
    let unsupported = syntheticBcPlacementDds(95, 7, 5, payload.toSlice())     // Unsigned BC6H.
    var error: Swag.Error
    discard catch Image.decode("blocks.dds", unsupported.toSlice(), {blockPlacement: .Gpu}) into error
    Swag.require(error.value() is ImageProcessingError)

    let bytes = syntheticBcPlacementDds(77, 7, 5, payload.toSlice())
    error = {}
    discard catch Image.decode("blocks.dds", bytes.toSlice()[until bytes.count - 1], {blockPlacement: .Gpu}) into error
    Swag.require(error.value() is InvalidFormatError)
}

#test
{
    var tooLarge: Image
    tooLarge.init(8192, 4097, .RGBA8)
    var error: Swag.Error
    discard catch TextureBlocks.checkBlockDecodeGpu(ref tooLarge, 0, .BC3) into error
    Swag.require(error.value() is ImageProcessingError and not tooLarge.pixels.count)

    let payload = bcPlacementPayload(.BC3, 7, 5)
    let bytes = syntheticBcPlacementDds(77, 7, 5, payload.toSlice())
    error = {}
    discard catch Image.decode("blocks.dds", bytes.toSlice(), {blockPlacement: .Gpu, maxDecodedBytes: 139}) into error
    Swag.require(error.value() is UnsupportedFormatError)
}
