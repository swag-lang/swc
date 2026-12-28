#global private

using Core

#test
{
    // The checksums come from the native decoder before sharing its core.
    const OriginalCrc = [306069710_u32, 525209602]
    let payload = bc6hPlacementPayload(133, 129)
    for format, index in Bc6hPlacementFormats
    {
        var reference = Image.create(133, 129, .RGBF16)
        expect TextureBlocks.decode(ref reference, payload.toSlice(), format, true)
        Swag.require(Hash.Crc32.compute(reference.pixels.toSlice()) == OriginalCrc[index])
    }
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyBc6hPlacementDevice(device)

    const Reserved = [31_u8, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]
    for format in Bc6hPlacementFormats
    {
        var image = Image.create(3, 4, .RGBF16)
        expect TextureBlocks.decodeBlocksGpu(ref image, Reserved, format, device)
        for value in image.pixels.toSlice()
        {
            Swag.require(value == 0)
        }
    }
}

#test
{
    // One pixel plus its padding takes 12 bytes per row.
    var geometry: Image
    geometry.init(1, cast(s32, ImageMapStorageBytes / 12 + 1), .RGBF16)
    var error: Swag.Error
    discard catch TextureBlocks.checkBlockDecodeGpu(ref geometry, 0, .BC6HUnsigned) into error
    Swag.require(error.value() is ImageProcessingError and not geometry.pixels.count)
}

#test
{
    let payload = bc6hPlacementPayload(17, 19)
    for index in 2_u32
    {
        for transfer in [0_u8, 1, 2]
        {
            let packet = ktx2BcFixture(143 + index, payload.toSlice(), width: 17, height: 19,
                                       topDown: false, transfer: transfer).toArray()
            let native = expect Image.decode("blocks.ktx2", packet.toSlice(), {blockPlacement: .Cpu})
            Swag.require(native.colorEncoding == (transfer == 1 ? ColorEncoding.Linear : .Unspecified))
            var reader = expect ImageReader.decode("blocks.ktx2", packet.toSlice())
            let blocks = expect reader.readCompressedTexture(0)
            let owned = expect blocks.decode(.Cpu)
            assertExpandedStorage(ref owned, ref native)
        }
    }
}
