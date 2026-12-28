#global private

using Core, Core.Errors

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyEtc1sPlacementDevice(device)
}

#test
{
    let file = expect clippedEtc1sPlacementFixture()
    let bytes = file.toSlice()
    let probe = expect Image.decode("basis.ktx2", bytes, {blockPlacement: .Gpu, decodePixels: false})
    Swag.require(probe.width == 7 and probe.height == 5 and not probe.pixels.count)

    var reader = expect ImageReader.decode("basis.ktx2", bytes, {blockPlacement: .Gpu, transcodeTarget: .ETC2})
    let blocks = expect reader.readCompressedTexture(0)
    Swag.require(blocks.format == .ETC2RGBA and blocks.hasAlpha and not blocks.isTopDown())

    let native = expect Image.decode("basis.ktx2", bytes, {blockPlacement: .Cpu})
    let automatic = expect Image.decode("basis.ktx2", bytes, {blockPlacement: .Auto})
    assertExpandedStorage(ref automatic, ref native)
}

#test
{
    var file = expect clippedEtc1sPlacementFixture()
    let bytes = file.toSlice()
    let globalAt = Math.readLittleEndian!{u64}(bytes, 64)
    // The first image descriptor follows the 20-byte global header. Its RGB offset must fit in the level.
    Math.writeLittleEndian(bytes, globalAt + 24, Swag.U32.Max)
    var error: Swag.Error
    discard catch Image.decode("basis.ktx2", bytes, {blockPlacement: .Gpu}) into error
    Swag.require(error.value() is InvalidFormatError)
}
