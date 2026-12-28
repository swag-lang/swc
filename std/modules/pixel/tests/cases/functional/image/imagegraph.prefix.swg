#global private

using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    let gpu: Gpu.IDevice = device
    let memory = gpu.memoryStatus().heaps[0].usage
    let trace = expect verifyImageGraphPrefix(device)
    // Source and shared scratch, both branch results, their reusable
    // intermediate, and one target and one readback for the final image.
    Swag.require(trace.deviceMemoryBytes == memory + 468 + 140 + 160 + 36 + 192 + 160 + 160)
    expect verifySharedImageGraphSnapshot(device)
    Swag.require(gpu.memoryStatus().heaps[0].usage == memory)
}

#test
{
    let input = imageGraphPrefixInput()
    let graph = imageGraphPrefixPlan()
    let expected = eagerImageGraphPrefix(ref input)
    for placement in [Swag.ComputePlacement.Cpu, .Auto]
    {
        let result = expect graph.run(ref input, placement)
        Swag.require(result.placement == .Cpu)
        assertExpandedStorage(ref result.image, ref expected)
    }
}

#test
{
    var shared, base, overlay: ImageBatch
    shared.crop(1, 1, 7, 5)
    shared.applyKernel(.GaussianBlur3x3Light)
    base.resize(0, 6)
    overlay.crop(0, 0, 0, 1)
    let graph = ImageGraph.mix(shared, base, overlay)
    let input = imageGraphPrefixInput()
    let before = input

    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    let gpu: Gpu.IDevice = device
    let memory = gpu.memoryStatus().heaps[0].usage
    var trace: ImageBatchTrace
    requireError(try graph.runOnComputeDevice(ref input, device, ref trace), ImageProcessingError)
    requireError(try graph.run(ref input, .Cpu), ImageProcessingError)
    requireError(try graph.run(ref input, .Gpu), ImageProcessingError)
    Swag.require(device.stats().submissions == 0 and gpu.memoryStatus().heaps[0].usage == memory)
    assertExpandedStorage(ref input, ref before)
}
