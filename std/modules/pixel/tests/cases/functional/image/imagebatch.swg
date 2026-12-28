using Core

#test
{
    var batch: ImageBatch
    batch.gamma(0.35)
    batch.crop(-2, 1, 13, 7)
    batch.resize(19, 11)
    batch.gamma(2.2)
    batch.crop(2, 0, 15, 11)

    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    let options = ImageHistogramOptions{thresholds: {0.25, 0.75}}
    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        var input = colorTableInput(format)
        input.metadata.add({signature: 7_u32})
        let before = input
        let stats = device.stats()
        let actual = expect batch.evaluateOnComputeDevice(ref input, device, ref options)
        let after = device.stats()

        var reference = input
        reference.gamma(0.35)
        reference.crop(-2, 1, 13, 7)
        reference.resize(19, 11)
        reference.gamma(2.2)
        reference.crop(2, 0, 15, 11)
        let histogram = reference.histogram(options)
        Swag.require(actual.placement == .Gpu and actual.image.width == 15 and actual.image.height == 11)
        Swag.require(Slice.equals(actual.image.pixels.toSlice(), reference.pixels.toSlice()))
        assertHistogramsMatch(ref actual.histogram, ref histogram)
        Swag.require(actual.image.metadata.count == 1 and actual.image.metadata[0].signature == 7)
        Swag.require(Slice.equals(input.pixels.toSlice(), before.pixels.toSlice()))
        Swag.require(after.dispatches == stats.dispatches + 5)
        Swag.require(after.submissions == stats.submissions + 1 and after.copies == stats.copies + 2)
    }
}

#test
{
    var batch: ImageBatch
    batch.crop(2, -3, 11, 5)
    batch.resize(7, 0, .Area)
    batch.gamma(0.8)

    let input = weightedResizeInput(.RGBAF32)
    let result = expect batch.run(ref input)
    Swag.require(result.placement == .Cpu)
    var reference = input.cropped(2, -3, 11, 5)
    reference.resize(7, 0, .Area)
    reference.gamma(0.8)
    Swag.require(Slice.equals(result.image.pixels.toSlice(), reference.pixels.toSlice()))
    Swag.require(result.image.width == reference.width and result.image.height == reference.height)

    batch.clear()
    let identity = expect batch.run(ref input, .Cpu)
    Swag.require(identity.image.pixels.storage() != input.pixels.storage())
    Swag.require(Slice.equals(identity.image.pixels.toSlice(), input.pixels.toSlice()))
}

#test
{
    let input = colorTableInput(.RGBA8)
    var batch: ImageBatch
    batch.gamma(2)
    batch.resize(9, 7, .Area)
    var unsupported: Swag.Error
    discard catch batch.run(ref input, .Gpu) into unsupported
    Swag.require(unsupported.value() is ImageProcessingError)

    batch.clear()
    batch.crop(0, 0, 0, 1)
    var invalid: Swag.Error
    discard catch batch.runWithHistogram(ref input) into invalid
    Swag.require(invalid.value() is ImageProcessingError)
}

#test
{
    var batch: ImageBatch
    batch.crop(3, 5, 11, 6)
    batch.resize(19, 13)
    let input = rearrangeInput(.GrayF16, 17, 9)
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    let actual = expect batch.evaluateOnComputeDevice(ref input, device)
    let expected = expect batch.run(ref input, .Cpu)
    assertRearrangedImage(ref actual.image, ref expected.image)

    batch.gamma(2.2)
    var rejected: Swag.Error
    discard catch batch.run(ref input, .Gpu) into rejected
    Swag.require(rejected.value() is ImageProcessingError)
}
