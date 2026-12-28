#global private

using Core, Core.Errors

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyEtcPlacementDevice(device)
}

#test
{
    let payload = etcPlacementPayload(.ETC2RGBA, 7, 5)
    let fixture = ktx2BcFixture(151, payload.toSlice(), width: 7, height: 5, topDown: false)
    let bytes = fixture.toArray()
    let reference = expect Image.decode("colors.ktx2", bytes.toSlice(), {blockPlacement: .Cpu})
    let automatic = expect Image.decode("colors.ktx2", bytes.toSlice(), {blockPlacement: .Auto})
    assertExpandedStorage(ref automatic, ref reference)

    var reader = expect ImageReader.decode("colors.ktx2", bytes.toSlice(), {blockPlacement: .Gpu})
    let blocks = expect reader.readCompressedTexture(0)
    Swag.require(blocks.format == .ETC2RGBA and blocks.data() == payload.toSlice() and not blocks.isTopDown())
    let owned = expect blocks.decode(.Cpu)
    assertExpandedStorage(ref owned, ref reference)

    var error: Swag.Error
    discard catch Image.decode("colors.ktx2", bytes.toSlice()[until bytes.count - 1], {blockPlacement: .Gpu}) into error
    Swag.require(error.value() is InvalidFormatError)
}
