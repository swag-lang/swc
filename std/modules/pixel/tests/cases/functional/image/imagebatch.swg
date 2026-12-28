using Core

#test
{
    var batch: ImageBatch
    batch.gamma(0.35)
    batch.crop(-2, 1, 13, 7)
    batch.resize(19, 11)
    batch.invert()
    batch.gamma(2.2)
    batch.contrast(0.35)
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
        var trace: ImageBatchTrace
        let actual = expect batch.evaluateOnComputeDevice(ref input, device, ref options, ref trace)
        let after = device.stats()

        var reference = input
        reference.gamma(0.35)
        reference.crop(-2, 1, 13, 7)
        reference.resize(19, 11)
        reference.invert()
        reference.gamma(2.2)
        reference.contrast(0.35)
        reference.crop(2, 0, 15, 11)
        let histogram = reference.histogram(options)
        Swag.require(actual.placement == .Gpu and actual.image.width == 15 and actual.image.height == 11)
        Swag.require(Slice.equals(actual.image.pixels.toSlice(), reference.pixels.toSlice()))
        assertHistogramsMatch(ref actual.histogram, ref histogram)
        Swag.require(actual.image.metadata.count == 1 and actual.image.metadata[0].signature == 7)
        Swag.require(Slice.equals(input.pixels.toSlice(), before.pixels.toSlice()))
        Swag.require(after.dispatches == stats.dispatches + 5)
        Swag.require(after.submissions == stats.submissions + 1 and after.copies == stats.copies + 2)
        Swag.require(trace.requested == .Gpu and trace.decision.placement == .Gpu and trace.decision.reason == .RequestedGpu)
        Swag.require(trace.dispatches == 5 and trace.submissions == 1 and trace.waits == 1 and trace.barriers > 0)
        Swag.require(trace.pipelinesCreated == 3 and trace.pipelineReuses == 2)
        Swag.require(trace.uploadBytes > input.byteCount and trace.readbackBytes > actual.image.byteCount)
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
    let input = rearrangeInput(.GrayF16, 17, 9)
    var batch: ImageBatch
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

#test
{
    var batch: ImageBatch
    batch.crop(2, 1, 12, 7)
    batch.resize(19, 11)
    batch.gamma(2.2)
    let input = colorTableInput(.BGRA8)
    let profile = Swag.ComputeProfile{nativeUnitsPerMs: 1, gpuUnitsPerMs: 100_000,
                                      uploadBytesPerMs: 100_000, downloadBytesPerMs: 100_000,
                                      smallHostUnits: 1_000}
    var trace: ImageBatchTrace
    let result = expect batch.run(ref input, profile: ref profile, trace: ref trace)
    Swag.require(result.placement == .Cpu and trace.decision.reason == .SmallHostWork and trace.uploadBytes == 0)
    batch.resize(7, 5, .Area)
    let unsupported = weightedResizeInput(.RGBAF32)
    discard expect batch.run(ref unsupported, profile: ref profile, trace: ref trace)
    Swag.require(trace.decision.reason == .Unsupported)
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    let input = colorTableInput(.BGRA8)
    var batch: ImageBatch
    batch.gamma(2.2)
    batch.crop(2, 1, 13, 9)
    batch.applyKernel(.Sharpen3x3Strong)
    batch.applyKernel(.SobelHorizontal3x3)
    batch.contrast(0.35)
    batch.resize(19, 11)
    batch.invert()

    var reference = input
    reference.gamma(2.2)
    reference.crop(2, 1, 13, 9)
    reference.applyKernel(.Sharpen3x3Strong)
    reference.applyKernel(.SobelHorizontal3x3)
    reference.contrast(0.35)
    reference.resize(19, 11)
    reference.invert()
    let histogram = reference.histogram()
    let native = expect batch.runWithHistogram(ref input, placement: .Cpu)
    Swag.require(Slice.equals(native.image.pixels.toSlice(), reference.pixels.toSlice()))
    assertHistogramsMatch(ref native.histogram, ref histogram)

    var trace: ImageBatchTrace
    let settings = ImageHistogramOptions{}
    let actual = expect batch.evaluateOnComputeDevice(ref input, device, ref settings, ref trace)
    Swag.require(Slice.equals(actual.image.pixels.toSlice(), reference.pixels.toSlice()))
    assertHistogramsMatch(ref actual.histogram, ref histogram)
    Swag.require(trace.dispatches == 7 and trace.submissions == 1 and trace.waits == 1)
    Swag.require(trace.pipelinesCreated == 4 and trace.pipelineReuses == 3)
    Swag.require(trace.readbackBytes == actual.image.byteCount + #sizeof([ByteHistogramCounterCount] u32))
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    for input in [weightedResizeInput(.RGBA8), weightedResizeInput(.BGRA8)]
    {
        var batch: ImageBatch
        batch.crop(1, 0, 9, 7)
        batch.gamma(2.2)
        batch.resize(17, 13, .Bicubic)
        batch.invert()
        let native = expect batch.run(input, .Cpu)
        var trace: ImageBatchTrace
        let actual = expect batch.evaluateOnComputeDevice(input, device, trace: ref trace)
        assertWeightedResize(ref actual.image, ref native.image)
        Swag.require(trace.dispatches == 5 and trace.submissions == 1 and trace.waits == 1)
        Swag.require(trace.pipelinesCreated == 4 and trace.pipelineReuses == 1)
        Swag.require(trace.uploadBytes > input.byteCount and trace.readbackBytes == actual.image.byteCount)
    }
}
