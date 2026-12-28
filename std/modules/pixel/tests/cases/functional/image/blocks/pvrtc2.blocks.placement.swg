#global private

using Core, Core.Errors

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyPvrtc2PlacementDevice(device)
}

#test
{
    let payload = pvrtc2PlacementPayload(16, 8)
    let ktx = ktxBcPlacementFixture(0x8C03, 16, 8, payload.toSlice(), topDown: false, bigEndian: true)
    let probe = expect Image.decode("samples.ktx", ktx.toSlice(), {blockPlacement: .Gpu, decodePixels: false})
    Swag.require(probe.width == 16 and probe.height == 8 and not probe.pixels.count)

    var error: Swag.Error
    let invalid = pvrBcPlacementFixture(1, 12, 8, payload.toSlice())
    discard catch Image.decode("samples.pvr", invalid.toSlice(), {blockPlacement: .Gpu}) into error
    Swag.require(error.value() is UnsupportedFormatError)

    error = {}
    discard catch Image.decode("samples.ktx", ktx.toSlice()[until ktx.count - 1], {blockPlacement: .Gpu}) into error
    Swag.require(error.value() is InvalidFormatError)
}
