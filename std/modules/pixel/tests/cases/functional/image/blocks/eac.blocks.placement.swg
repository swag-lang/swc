#global private

using Core, Core.Errors

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyEacPlacementDevice(device)
}

#test
{
    for format, index in EacPlacementFormats
    {
        let payload = eacPlacementPayload(format, 7, 5)
        let pixels = TextureBlocks.decodedFormat(format)
        let fixture = ktx2BcFixture(153_u32 + cast(u32, index), payload.toSlice(), width: 7, height: 5, topDown: false)
        let bytes = fixture.toArray()
        var reference = Image.create(7, 5, pixels)
        expect TextureBlocks.decode(ref reference, payload.toSlice(), format, false)
        let actual = expect Image.decode("samples.ktx2", bytes.toSlice(), {blockPlacement: .Auto})
        assertExpandedStorage(ref actual, ref reference)

        let probe = expect Image.decode("samples.ktx2", bytes.toSlice(), {blockPlacement: .Gpu, decodePixels: false})
        Swag.require(probe.width == 7 and probe.height == 5 and probe.pixelFormat == pixels and not probe.pixels.count)
        var error: Swag.Error
        discard catch Image.decode("samples.ktx2", bytes.toSlice()[until bytes.count - 1], {blockPlacement: .Gpu}) into error
        Swag.require(error.value() is InvalidFormatError)
    }
}
