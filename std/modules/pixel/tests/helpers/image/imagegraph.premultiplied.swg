using Core

internal func premultipliedGraphInput(format = PixelFormat.RGBA8)->Image
{
    return premultipliedMixInput(format, 13, 9, 0x7AC12D01)
}

private func premultipliedGraphPrefix()->ImageBatch
{
    var shared: ImageBatch
    shared.crop(1, 1, 7, 5)
    shared.resize(0, 7)
    return shared
}

internal func premultipliedGraphPlan(x = -1, y = 1)->ImageGraph
{
    let shared = premultipliedGraphPrefix()
    var base, overlay: ImageBatch
    base.crop(1, 1, 8, 6)
    base.resize(7, 5)
    overlay.resize(6, 5)
    overlay.crop(1, 0, 4, 3)
    return ImageGraph.mix(shared, base, overlay, x, y, .SourceOver)
}

private func eagerPremultipliedPrefix(input: *const Image)->Image
{
    var shared = input.cropped(1, 1, 7, 5)
    shared.resize(0, 7, .Nearest)
    return shared
}

internal func eagerPremultipliedGraphBranches(input: *const Image)->struct { base, overlay: Image }
{
    let shared = eagerPremultipliedPrefix(input)
    var base = shared.cropped(1, 1, 8, 6)
    base.resize(7, 5, .Nearest)
    var overlay = shared.resized(6, 5, .Nearest)
    overlay.crop(1, 0, 4, 3)
    return {#move base, #move overlay}
}

private func assertPremultipliedGraphImage(actual, expected, base, overlay, input: *const Image, x, y: s32)
{
    assertByteMixImage(actual, expected, base, overlay, x, y, .SourceOver)
    Swag.require(Slice.equals(actual.metadata.toSlice(), input.metadata.toSlice()))
}

private func assertPremultipliedGraphTransfers(trace: *const ImageBatchTrace, input, result: *const Image, dispatches: u64)
{
    Swag.require(trace.imageUploads == 1 and trace.uploadBytes == input.byteCount)
    Swag.require(trace.dispatches == dispatches and trace.copies == 1 and trace.readbackBytes == result.byteCount)
    Swag.require(trace.submissions == 1 and trace.waits == 1)
}

internal func verifyPremultipliedGraph(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
    where waits
{
    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        let input = premultipliedGraphInput(format)
        let before = input
        let branches = eagerPremultipliedGraphBranches(ref input)
        let expected = branches.base.mixed(branches.overlay, -1, 1, .SourceOver)
        let graph = premultipliedGraphPlan()
        var trace: ImageBatchTrace
        var actual: Image
        if let adapter = hardware
        {
            var composed = try graph.run(ref input, .Gpu, adapter, trace: ref trace)
            Swag.require(composed.placement == .Gpu)
            actual = #move composed.image
        }
        else
        {
            actual = try graph.runOnComputeDevice(ref input, device, ref trace)
        }

        // Two shared maps and two distinct pairs of branch maps feed one join.
        assertPremultipliedGraphImage(ref actual, ref expected, ref branches.base, ref branches.overlay, ref input, -1, 1)
        assertPremultipliedGraphTransfers(ref trace, ref input, ref actual, 7)
        assertExpandedStorage(ref input, ref before)

        // With an empty clip the base result keeps every stored byte.
        let outside = premultipliedGraphPlan(Swag.S32.Max, -1)
        let untouched = try outside.runOnComputeDevice(ref input, device, ref trace)
        assertExpandedStorage(ref untouched, ref branches.base)
        assertPremultipliedGraphTransfers(ref trace, ref input, ref untouched, 6)
    }

    let input = premultipliedGraphInput(.BGRA8)
    let shared = premultipliedGraphPrefix()
    const Empty = ImageBatch{}
    let graph = ImageGraph.mix(shared, Empty, Empty, 1, -2, .SourceOver)
    let before = eagerPremultipliedPrefix(ref input)
    let expected = before.mixed(before, 1, -2, .SourceOver)
    var trace: ImageBatchTrace
    let aliased = try graph.runOnComputeDevice(ref input, device, ref trace)
    assertPremultipliedGraphImage(ref aliased, ref expected, ref before, ref before, ref input, 1, -2)
    assertPremultipliedGraphTransfers(ref trace, ref input, ref aliased, 3)
}
