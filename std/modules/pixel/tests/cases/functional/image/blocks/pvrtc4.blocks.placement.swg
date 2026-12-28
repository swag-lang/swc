#global private

using Core, Core.Errors

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyPvrtc4PlacementDevice(device)
}

#test
{
    let payload = pvrtc4PlacementPayload(8, 8)
    let valid = pvrBcPlacementFixture(3, 8, 8, payload.toSlice())
    let probe = expect Image.decode("blocks.pvr", valid.toSlice(), {blockPlacement: .Gpu, decodePixels: false})
    Swag.require(probe.width == 8 and probe.height == 8 and not probe.pixels.count)

    var error: Swag.Error
    let badShape = pvrBcPlacementFixture(3, 6, 8, payload.toSlice())
    discard catch Image.decode("blocks.pvr", badShape.toSlice(), {blockPlacement: .Gpu}) into error
    Swag.require(error.value() is UnsupportedFormatError)

    error = {}
    discard catch Image.decode("blocks.pvr", valid.toSlice()[until valid.count - 1], {blockPlacement: .Gpu}) into error
    Swag.require(error.value() is InvalidFormatError)

    let pvrtc2 = expect File.readAllBytes(getTestFixturePath("pvrtc-2bpp.pvr"))
    error = {}
    discard catch Image.decode("blocks.pvr", pvrtc2.toSlice(), {blockPlacement: .Gpu}) into error
    Swag.require(error.value() is ImageProcessingError)
}
