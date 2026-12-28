#global private

using Core, Core.Errors

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyAstcLdrPlacementDevice(device)
}

#test
{
    let corpus = expect astcLdrPlacementCorpus()
    let fixture = ktx2BcFixture(157, corpus.toSlice(), width: 63, height: 75)
    let bytes = fixture.toArray()
    let image = expect Image.decode("colors.ktx2", bytes.toSlice(), {blockPlacement: .Auto})
    var reader = expect ImageReader.decode("colors.ktx2", bytes.toSlice(), {blockPlacement: .Gpu})
    let blocks = expect reader.readCompressedTexture(0)
    Swag.require(blocks.format == .ASTC4x4 and Slice.equals(blocks.data(), corpus.toSlice()))
    let owned = expect blocks.decode(.Cpu)
    assertExpandedStorage(ref owned, ref image)

    let probe = expect Image.decode("colors.ktx2", bytes.toSlice(), {decodePixels: false, blockPlacement: .Gpu})
    Swag.require(probe.width == 63 and probe.height == 75 and not probe.pixels.count)

    var error: Swag.Error
    discard catch Image.decode("colors.ktx2", bytes.toSlice()[until bytes.count - 1], {blockPlacement: .Gpu}) into error
    Swag.require(error.value() is InvalidFormatError)

    error = {}
    discard catch TextureBlocks.checkBlockDecodeGpu(ref image, corpus.count, .ASTC, {13, 4}) into error
    Swag.require(error.value() is ImageProcessingError)
}
