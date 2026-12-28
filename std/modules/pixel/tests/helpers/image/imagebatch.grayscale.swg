using Core

func imageBatchGrayscaleInput(format: PixelFormat)->Image
{
    var image = colorTableInput(format)
    image.metadata.add({tag: "resident grayscale", value: "kept", signature: 97})
    return #move image
}

func imageBatchGrayscalePlan(factor: f32)->ImageBatch
{
    var batch: ImageBatch
    batch.crop(3, 2, 11, 7)
    batch.grayscale(factor)
    return #move batch
}

func eagerImageBatchGrayscale(input: *const Image, factor: f32)->Image
{
    var result = input.cropped(3, 2, 11, 7)
    result.grayscale(factor)
    return #move result
}

func imageBatchGrayscaleProfile()->Swag.ComputeProfile
{
    return {nativeUnitsPerMs: 1, gpuUnitsPerMs: 100_000, uploadBytesPerMs: 100_000, downloadBytesPerMs: 100_000}
}

func verifyResidentBatchGrayscale(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
    where waits
{
    let options = ImageHistogramOptions{thresholds: {0.25, 0.75}}
    let profile = imageBatchGrayscaleProfile()
    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        let input = imageBatchGrayscaleInput(format)
        let before = input
        let storage = input.pixels.storage()
        for factor in [-0.5_f32, 0, 0.37, 1, 1.5]
        {
            let batch = imageBatchGrayscalePlan(factor)
            let expected = eagerImageBatchGrayscale(ref input, factor)
            let counts = expected.histogram(options)
            var trace: ImageBatchTrace
            let actual = hardware ? try batch.runWithHistogram(ref input, options, .Auto, hardware, ref profile, ref trace) :
                                    try batch.evaluateOnComputeDevice(ref input, device, ref options, ref trace)
            Swag.require(actual.placement == .Gpu and trace.decision.placement == .Gpu)
            if hardware
            {
                Swag.require(trace.requested == .Auto and trace.decision.reason == .GpuCost)
            }
            assertRearrangedImage(ref actual.image, ref expected)
            Swag.require(actual.image.metadata[0].signature == 97 and actual.image.metadata[0].tag == input.metadata[0].tag)
            assertHistogramsMatch(ref actual.histogram, ref counts)
            assertRearrangedImage(ref input, ref before)
            Swag.require(input.pixels.storage() == storage and trace.imageUploads == 1)
            Swag.require(trace.submissions == 1 and trace.waits == 1 and trace.copies == 2)
            Swag.require(trace.dispatches == (factor <= 0 ? 2 : 3))
            let tableBytes = factor > 0 and factor < 1 ? ByteGrayscaleTableBytes : 0_u64
            let counters = #sizeof([ByteHistogramCounterCount] u32)
            Swag.require(trace.uploadBytes == input.byteCount + tableBytes + counters + #sizeof(#decltype(byteLumaTies())))
            Swag.require(trace.readbackBytes == actual.image.byteCount + counters)
        }
    }
}
