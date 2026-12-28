#global private

using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyPremultipliedGraph(device)
}

#test
{
    let input = premultipliedGraphInput()
    let before = input
    var shared, base, overlay: ImageBatch
    shared.crop(1, 1, 7, 5)
    base.resize(0, 3)
    overlay.gamma()
    let graph = ImageGraph.mix(shared, base, overlay, 1, 2, .SourceOver)
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)

    // The join is legal. The overlay's premultiplied color adjustment is
    // still excluded from the resident batch path.
    requireError(try graph.runOnComputeDevice(ref input, device), ImageProcessingError)
    requireError(try graph.run(ref input, .Gpu), ImageProcessingError)
    Swag.require(device.stats().submissions == 0)
    assertExpandedStorage(ref input, ref before)

    var common = input.cropped(1, 1, 7, 5)
    let left = common.resized(0, 3, .Nearest)
    common.gamma()
    let expected = left.mixed(common, 1, 2, .SourceOver)
    let profile = Swag.ComputeProfile{nativeUnitsPerMs: 1, gpuUnitsPerMs: 100_000,
                                      uploadBytesPerMs: 100_000, downloadBytesPerMs: 100_000}
    var trace: ImageBatchTrace
    let automatic = expect graph.run(ref input, profile: ref profile, trace: ref trace)
    Swag.require(automatic.placement == .Cpu and trace.decision.reason == .Unsupported and trace.submissions == 0)
    assertExpandedStorage(ref automatic.image, ref expected)
}
