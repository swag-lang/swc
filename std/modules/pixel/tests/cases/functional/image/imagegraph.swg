#global private

using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyImageGraph(device)
}

#test
{
    // Creation captures an independent snapshot of both branches.
    var base, overlay: ImageBatch
    base.crop(1, 0, 7, 5)
    base.resize(5, 5)
    overlay.resize(7, 4)
    overlay.crop(0, 1, 4, 3)
    let graph = ImageGraph.mix(base, overlay, x: -1, y: 1)
    base.clear()
    overlay.invert()

    var input = imageGraphFixture(.RGB8)
    for placement in [Swag.ComputePlacement.Cpu, .Auto]
    {
        let expected = eagerImageGraph(ref input)
        var result = expect graph.run(ref input, placement)
        Swag.require(result.placement == .Cpu)
        assertExpandedStorage(ref result.image, ref expected)
        result.image.pixels[0] = 0
        result.image.metadata.clear()

        // Each evaluation observes the current host input. No output aliases it.
        input.pixels[0] ^= 0x7F
        input.metadata[0].value[0] ^= 0x7F
    }
}

#test
{
    let input = imageGraphFixture(.RGB8)
    var base, overlay: ImageBatch
    overlay.invert()
    let graph = ImageGraph.mix(base, overlay, 2, 1)
    var trace: ImageBatchTrace
    let profile = Swag.ComputeProfile{nativeUnitsPerMs: 1, gpuUnitsPerMs: 100_000,
                                      uploadBytesPerMs: 100_000, downloadBytesPerMs: 100_000}
    let native = expect graph.run(ref input, .Cpu)
    let automatic = expect graph.run(ref input, profile: ref profile, trace: ref trace)
    Swag.require(automatic.placement == .Cpu and trace.decision.reason == .Unsupported and trace.submissions == 0)
    assertExpandedStorage(ref automatic.image, ref native.image)
    requireError(try graph.run(ref input, .Gpu), ImageProcessingError)

    let composite = imageGraphPlan(.SourceOver)
    requireError(try composite.run(ref input, .Cpu), ImageProcessingError)
    requireError(try composite.run(ref input, .Gpu), ImageProcessingError)
    let wide = imageGraphFixture(.RGBA16)
    let expectedWide = eagerImageGraph(ref wide, .SourceOver)
    let nativeWide = expect composite.run(ref wide, profile: ref profile, trace: ref trace)
    Swag.require(nativeWide.placement == .Cpu and trace.decision.reason == .Unsupported and trace.submissions == 0)
    assertExpandedStorage(ref nativeWide.image, ref expectedWide)
    requireError(try composite.run(ref wide, .Gpu), ImageProcessingError)

    overlay.crop(0, 0, 0, 1)
    let invalid = ImageGraph.mix(base, overlay)
    requireError(try invalid.run(ref input, .Cpu), ImageProcessingError)
    requireError(try invalid.run(ref input, .Gpu), ImageProcessingError)
}
