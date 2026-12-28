#global private

using Core, Core.Errors

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyPngSamplesKernel(device)
}

#test
{
    for format in PngSampleFormats
    {
        let input = pngSampleFixtureImage(format)
        let encoded = expect pngSampleFixture(ref input, pngSampleHasKey(format), true)
        let cpu = expect Image.decode("samples.png", encoded.toSlice(), {samplePlacement: .Cpu})
        let automatic = expect Image.decode("samples.png", encoded.toSlice())
        assertExpandedStorage(ref automatic, ref cpu)
        let probe = expect Image.decode("samples.png", encoded.toSlice(), {samplePlacement: .Gpu, decodePixels: false})
        Swag.require(probe.width == cpu.width and probe.height == cpu.height and probe.pixelFormat == cpu.pixelFormat and not probe.pixels.count)
    }

    let input = pngSampleFixtureImage(.RGB8)
    let encoded = expect pngSampleFixture(ref input, false, false)
    let native = expect Image.decode("samples.png", encoded.toSlice(), {samplePlacement: .Gpu})
    assertExpandedStorage(ref native, ref input)
}

#test
{
    for depth in [1_u8, 2, 4]
    {
        let encoded = expect pngPackedKeyFixture(depth)
        let native = expect Image.decode("packed.png", encoded.toSlice(), {samplePlacement: .Cpu})
        let samples = native.pixels.toSlice()
        Swag.require(native.pixelFormat == .GrayAlpha8)
        Swag.require(samples[0] == 0 and samples[1] == 255 and samples[2] == 255 / ((1 << depth) - 1) and samples[3] == 0)
    }

    let corrupt = expect pngPackedKeyFixture(4, 5)
    var error: Swag.Error
    discard catch Image.decode("packed.png", corrupt.toSlice(), {samplePlacement: .Gpu}) into error
    Swag.require(error.value() is InvalidFormatError)
}
