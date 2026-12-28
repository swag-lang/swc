#global private

using Core

internal func verifyImageBatchPair(device: Gpu.IDevice)->u64 fail
{
    var first, second: ImageBatch
    first.crop(2, 1, 13, 7)
    first.resize(19, 11)
    first.crop(1, 2, 11, 7)
    first.resize(5, 9)
    second.resize(23, 5)
    second.crop(5, 1, 9, 3)
    second.resize(11, 7)

    let input = rearrangeInput(.RGB8, 17, 9)
    let before = input
    var trace: ImageBatchTrace
    let compared = try first.evaluatePairOnComputeDevice(ref input, ref second, device, ref trace)
    let reference = try first.runPair(ref input, ref second, .Cpu)
    assertRearrangedImage(ref compared.first, ref reference.first)
    assertRearrangedImage(ref compared.second, ref reference.second)
    assertRearrangedImage(ref input, ref before)
    Swag.require(compared.first.width == 5 and compared.first.height == 9)
    Swag.require(compared.second.width == 11 and compared.second.height == 7)
    Swag.require(compared.first.pixels.storage() != compared.second.pixels.storage())
    Swag.require(compared.placement == .Gpu and reference.placement == .Cpu)
    Swag.require(trace.imageUploads == 1 and trace.uploadBytes == 460 and trace.readbackBytes == 136 + 232)
    Swag.require(trace.dispatches == 7 and trace.copies == 2 and trace.submissions == 1 and trace.waits == 1)
    Swag.require(trace.pipelinesCreated == 1 and trace.pipelineReuses == 6 and trace.barriers > 0)
    return trace.deviceMemoryBytes
}

internal func verifyColorImageBatchPair(device: Gpu.IDevice) fail
{
    var first, second: ImageBatch
    first.gamma(0.35)
    first.applyKernel(.Sharpen3x3Strong)
    first.resize(11, 7)
    first.invert()
    second.contrast(0.35)

    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        var input = colorTableInput(format)
        input.metadata.add({signature: 11_u32})
        let before = input
        var trace: ImageBatchTrace
        let actual = try first.evaluatePairOnComputeDevice(ref input, ref second, device, ref trace)
        let reference = try first.runPair(ref input, ref second, .Cpu)
        assertRearrangedImage(ref actual.first, ref reference.first)
        assertRearrangedImage(ref actual.second, ref reference.second)
        assertRearrangedImage(ref input, ref before)
        Swag.require(trace.imageUploads == 1 and trace.uploadBytes == input.byteCount + 3 * 256)
        Swag.require(trace.readbackBytes == actual.first.byteCount + actual.second.byteCount)
        Swag.require(trace.dispatches == 5 and trace.copies == 4 and trace.submissions == 1 and trace.waits == 1)
    }
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    let gpu: Gpu.IDevice = device
    let before = gpu.memoryStatus().heaps[0].usage
    let live = expect verifyImageBatchPair(device)
    // The aligned input, two writable slots shared across branches, and one combined readback.
    Swag.require(live == before + 460 + 628 + 348 + 136 + 232)
    expect verifyColorImageBatchPair(device)
    Swag.require(gpu.memoryStatus().heaps[0].usage == before)
    let stats = device.stats()
    Swag.require(stats.submissions == 3 and stats.dispatches == 17 and stats.copies == 10)
}

#test
{
    var first, second: ImageBatch
    let input = rearrangeInput(.RGB8, 17, 9)
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    var trace: ImageBatchTrace
    var result = expect first.evaluatePairOnComputeDevice(ref input, ref second, device, ref trace)
    assertRearrangedImage(ref result.first, ref input)
    assertRearrangedImage(ref result.second, ref input)
    result.first.pixels[0] ^= 0xFF
    Swag.require(result.first.pixels[0] != input.pixels[0] and result.second.pixels[0] == input.pixels[0])
    Swag.require(trace.imageUploads == 1 and trace.uploadBytes == 460 and trace.readbackBytes == 920)
    Swag.require(trace.dispatches == 0 and trace.copies == 2 and trace.submissions == 1 and trace.waits == 1)

    first.crop(2, 1, 13, 7)
    second.resize(11, 7)
    let automatic = expect first.runPair(ref input, ref second, trace: ref trace)
    Swag.require(automatic.placement == .Cpu and trace.decision.reason == .NoProfile and trace.submissions == 0)
    let left = expect first.run(ref input, .Cpu)
    let right = expect second.run(ref input, .Cpu)
    assertRearrangedImage(ref automatic.first, ref left.image)
    assertRearrangedImage(ref automatic.second, ref right.image)
}

#test
{
    var first, second: ImageBatch
    first.crop(1, 0, 3, 2)
    second.invert()
    var input = Image.create(5, 3, .RGBA8)
    input.fill(Color.fromRgb(35, 75, 120))
    let before = input

    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    let gpu: Gpu.IDevice = device
    let memory = gpu.memoryStatus().heaps[0].usage
    let limit = gpu.features().maxStorageBufferBytes
    Gpu.Diagnostics.setStorageBufferLimit(device, 64)
    defer Gpu.Diagnostics.setStorageBufferLimit(device, limit)
    var failure: Swag.Error
    var trace: ImageBatchTrace
    discard catch first.evaluatePairOnComputeDevice(ref input, ref second, device, ref trace) into failure
    // The source and writable slots fit. The second branch's color table descriptor fails.
    Swag.require(failure.value() is Errors.BadParameterError and trace.submissions == 0 and trace.imageUploads == 0)
    Swag.require(device.stats().submissions == 0 and gpu.memoryStatus().heaps[0].usage == memory)
    Swag.require(Slice.equals(input.pixels.toSlice(), before.pixels.toSlice()))

    second.crop(0, 0, 0, 1)
    discard catch first.runPair(ref input, ref second, .Cpu) into failure
    Swag.require(failure.value() is ImageProcessingError)
    discard catch first.runPair(ref input, ref second, .Gpu) into failure
    Swag.require(failure.value() is ImageProcessingError)
}

#test
{
    var first, second: ImageBatch
    first.crop(1, 0, 9, 7)
    first.resize(17, 13, .Bicubic)
    second.crop(2, 1, 11, 6)
    second.resize(8, 7, .Bilinear)
    second.gamma(2.2)
    let input = weightedResizeInput(.RGBA8)
    let expected = expect first.runPair(ref input, ref second, .Cpu)
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    var trace: ImageBatchTrace
    let actual = expect first.evaluatePairOnComputeDevice(ref input, ref second, device, ref trace)
    assertWeightedResize(ref actual.first, ref expected.first)
    assertWeightedResize(ref actual.second, ref expected.second)
    Swag.require(trace.imageUploads == 1 and trace.dispatches == 7 and trace.copies == 2 and trace.submissions == 1 and trace.waits == 1)

    let floatInput = weightedResizeInput(.RGBAF32)
    let profile = Swag.ComputeProfile{nativeUnitsPerMs: 1, gpuUnitsPerMs: 100_000,
                                      uploadBytesPerMs: 100_000, downloadBytesPerMs: 100_000}
    let eager = expect first.runPair(ref floatInput, ref second, .Cpu)
    let automatic = expect first.runPair(ref floatInput, ref second, profile: ref profile, trace: ref trace)
    Swag.require(automatic.placement == .Cpu and trace.decision.reason == .Unsupported and trace.submissions == 0)
    assertWeightedResize(ref automatic.first, ref eager.first)
    assertWeightedResize(ref automatic.second, ref eager.second)
}
