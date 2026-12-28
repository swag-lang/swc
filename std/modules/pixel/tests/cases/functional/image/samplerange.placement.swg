#global private

using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    for format in SampleRangeFormats
    {
        let image = sampleRangeTestImage(format)
        for region in SampleRangeRegions
        {
            let expected = image.sampleRange(region)
            let actual = expect image.sampleRangeGpu(region, device)
            Swag.require(actual.minimum == expected.minimum and actual.maximum == expected.maximum)
        }
    }

    var halves = Image.create(257, 256, .GrayF16)
    let bytes = halves.pixels.toSlice()
    for i in bytes.count / 2
    {
        Slice.storeAt(bytes, i * 2, cast #wrap(u16, i))
    }
    let actual = expect halves.sampleRangeGpu({}, device)
    Swag.require(actual.minimum == -65504.0 and actual.maximum == 65504.0)

    var tiny = Image.create(9, 7, .GrayF32)
    tiny.clear()
    Slice.storeAt(tiny.pixels.toSlice(), 4, 0x80000001_u32)
    let reduced = expect tiny.sampleRangeGpu({}, device)
    Swag.require(cast #bit(u32, reduced.minimum) == 0x80000001_u32 and reduced.maximum == 1)
}

#test
{
    let input = sampleRangeTestImage(.RGBAF32)
    let result = expect input.sampleRange({}, .Auto)
    let reference = input.sampleRange()
    Swag.require(result.placement == .Cpu and result.minimum == reference.minimum and result.maximum == reference.maximum)
    let empty = expect input.sampleRange({100, 100, 3, 3}, .Gpu)
    Swag.require(empty.placement == .Cpu and empty.minimum == 0 and empty.maximum == 1)
    let integer = Image.create(1, 1, .RGBA8)
    let nominal = expect integer.sampleRange({}, .Gpu)
    Swag.require(nominal.placement == .Cpu and nominal.minimum == 0 and nominal.maximum == 1)

    var unsupported = Image.create(1, 1, .RGBAF32, alphaMode: .Premultiplied)
    unsupported.clear()
    var failure: Swag.Error
    discard catch unsupported.sampleRange({}, .Gpu) into failure
    Swag.require(failure.value() is ImageProcessingError)
}
