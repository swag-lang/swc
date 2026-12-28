#global private

using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyResidentBatchGrayscale(device)
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        let input = imageBatchGrayscaleInput(format)
        var batch: ImageBatch
        batch.gamma(0.35)
        batch.crop(3, 2, 11, 7)
        batch.grayscale(0.37)
        batch.contrast(0.35)
        batch.resize(19, 11)
        batch.invert()

        var expected = input
        expected.gamma(0.35)
        expected.crop(3, 2, 11, 7)
        expected.grayscale(0.37)
        expected.contrast(0.35)
        expected.resize(19, 11)
        expected.invert()

        var trace: ImageBatchTrace
        let actual = expect batch.evaluateOnComputeDevice(ref input, device, trace: ref trace)
        assertRearrangedImage(ref actual.image, ref expected)
        Swag.require(trace.dispatches == 5 and trace.copies == 1 and trace.imageUploads == 1)
        Swag.require(trace.submissions == 1 and trace.waits == 1)
        Swag.require(trace.uploadBytes == input.byteCount + ByteGrayscaleTableBytes + 512)

        var gray: ImageBatch
        gray.grayscale(0.37)
        var identity: ImageBatch
        let branch = expect gray.evaluatePairOnComputeDevice(ref input, ref identity, device, ref trace)
        var grayscale = input
        grayscale.grayscale(0.37)
        assertRearrangedImage(ref branch.first, ref grayscale)
        assertRearrangedImage(ref branch.second, ref input)
        Swag.require(trace.dispatches == 1 and trace.copies == 2 and trace.imageUploads == 1)
        Swag.require(trace.submissions == 1 and trace.waits == 1)
    }
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    let batch = imageBatchGrayscalePlan(0.37)
    let input = imageBatchGrayscaleInput(.BGRA8)
    let before = input
    let expected = eagerImageBatchGrayscale(ref input, 0.37)
    let storage = input.pixels.storage()
    Gpu.Diagnostics.setStorageBufferLimit(device, 4096)
    let submitted = device.stats().submissions
    requireError(try batch.evaluateOnComputeDevice(ref input, device), Errors.BadParameterError)
    assertRearrangedImage(ref input, ref before)
    Swag.require(input.pixels.storage() == storage and device.stats().submissions == submitted)

    for unsupported in [rearrangeInput(.RGBA8, 17, 9), rearrangeInput(.RGB8, 17, 9), rearrangeInput(.RGBAF32, 17, 9)]
    {
        requireError(try batch.run(unsupported, .Gpu), ImageProcessingError)
        let result = expect batch.run(unsupported, .Auto)
        let native = eagerImageBatchGrayscale(unsupported, 0.37)
        Swag.require(result.placement == .Cpu)
        assertRearrangedImage(ref result.image, ref native)
    }

    requireError(try batch.runTiled(ref input, 128 * 1024, .Gpu), ImageProcessingError)
    let tiles = expect batch.runTiled(ref input, 128 * 1024, .Auto)
    Swag.require(tiles.placement == .Cpu)
    assertRearrangedImage(ref tiles.image, ref expected)
}
