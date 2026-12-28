#global private

using Core, Core.Errors

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    for profile in ["icc-gray.tif", "icc-graylab.tif"]
    {
        for format in [PixelFormat.Gray8, .GrayAlpha8, .Gray16, .GrayAlpha16]
        {
            for size in [[17_s32, 7], [257, 257]]
            {
                let input = grayIccInput(profile, size[0], size[1], format)
                var native = input
                expect native.convertIccToSrgb()
                var gpu = input
                let bytes = expect Icc.profileBytes(gpu.metadata.toSlice())
                let transform = expect Icc.Transform.parse(bytes.toSlice())
                expect gpu.applyGrayProfileGpu(ref transform, device)
                Icc.removeProfile(ref gpu.metadata)
                assertGrayIccResult(ref gpu, ref native)
            }
        }
    }
}

#test
{
    let input = grayIccInput("icc-gray.tif", 11, 5, .GrayAlpha16)
    var native = input
    expect native.convertIccToSrgb()
    var automatic = input
    Swag.require(expect automatic.convertIccToSrgb(.Auto) == .Cpu)
    assertGrayIccResult(ref automatic, ref native)

    var shown = input
    shown.convertToDisplayColors()
    automatic = input
    Swag.require(expect automatic.convertToDisplayColors(.Auto) == .Cpu)
    assertGrayIccResult(ref automatic, ref shown)
    Swag.require(automatic.hasDisplayColors())

    var unsupported = expect Image.load(getTestFixturePath("icc-p3.tif"))
    let snapshot = unsupported
    var error: Swag.Error
    discard catch unsupported.convertIccToSrgb(.Gpu) into error
    Swag.require(error.value() is UnsupportedFormatError)
    assertGrayIccResult(ref unsupported, ref snapshot)
}
