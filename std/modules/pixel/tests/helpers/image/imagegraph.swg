using Core

internal func imageGraphFixture(format: PixelFormat)->Image
{
    var input = Image.create(9, 7, format)
    for i in input.pixels.count
    {
        input.pixels[i] = cast(u8, (i * 47 + (i / 9) * 3) & 255)
    }
    input.metadata.add({tag: "shared graph input", value: "graph payload", signature: 23})
    return input
}

internal func imageGraphPlan(mode = Image.MixMode.Copy)->ImageGraph
{
    var base, overlay: ImageBatch
    base.crop(1, 0, 7, 5)
    base.resize(5, 5)
    overlay.resize(7, 4)
    overlay.crop(0, 1, 4, 3)
    return ImageGraph.mix(base, overlay, x: -1, y: 1, mode: mode)
}

internal func eagerImageGraph(input: *const Image, mode = Image.MixMode.Copy)->Image
{
    var base = input.cropped(1, 0, 7, 5)
    base.resize(5, 5, mode: .Nearest)
    var overlay = input.resized(7, 4, mode: .Nearest)
    overlay.crop(0, 1, 4, 3)
    return base.mixed(overlay, -1, 1, mode)
}

internal func verifyImageGraph(device: Gpu.IDevice) fail
{
    let graph = imageGraphPlan()
    for format in [PixelFormat.RGB8, .RGBA8, .Gray16]
    {
        let input = imageGraphFixture(format)
        let before = input
        let expected = eagerImageGraph(ref input)
        var trace: ImageBatchTrace
        let actual = try graph.runOnComputeDevice(ref input, device, ref trace)
        assertExpandedStorage(ref actual, ref expected)
        assertExpandedStorage(ref input, ref before)
        // Each branch needs both slots, so the join must keep the first
        // branch's last slot. Only the terminal packed image is read.
        Swag.require(trace.imageUploads == 1 and trace.uploadBytes == (input.byteCount + 3) & ~3_u64)
        Swag.require(trace.dispatches == 5 and trace.copies == 1)
        Swag.require(trace.readbackBytes == (actual.byteCount + 3) & ~3_u64)
        Swag.require(trace.submissions == 1 and trace.waits == 1)
    }

    let composite = imageGraphPlan(.SourceOver)
    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        let input = imageGraphFixture(format)
        let expected = eagerImageGraph(ref input, .SourceOver)
        var trace: ImageBatchTrace
        let actual = try composite.runOnComputeDevice(ref input, device, ref trace)
        Swag.require(actual.width == expected.width and actual.height == expected.height and actual.byteCount == expected.byteCount)
        Swag.require(actual.pixelFormat == expected.pixelFormat and actual.alphaMode == expected.alphaMode)
        Swag.require(actual.metadata[0].value == input.metadata[0].value)
        for y in actual.height
        {
            for x in actual.width
            {
                let inside = x < 3 and y >= 1 and y < 4
                for c in 4
                {
                    let i = (y * actual.width + x) * 4 + c
                    let difference = Math.abs(cast(s32, actual.pixels[i]) - cast(s32, expected.pixels[i]))
                    Swag.require(difference <= (inside and c != 3 ? 1 : 0))
                }
            }
        }
        Swag.require(trace.imageUploads == 1 and trace.uploadBytes == input.byteCount)
        Swag.require(trace.dispatches == 5 and trace.copies == 1 and trace.readbackBytes == actual.byteCount)
        Swag.require(trace.submissions == 1 and trace.waits == 1)
    }

    // The right branch's first operation copies the shared input to its
    // writable slot. A previous branch may have left that slot in ShaderWrite.
    var base, overlay: ImageBatch
    base.crop(1, 0, 6, 6)
    base.resize(7, 6)
    overlay.invert()
    let source = imageGraphFixture(.BGRA8)
    let colorGraph = ImageGraph.mix(base, overlay, 3, -2)
    let expected = try colorGraph.run(ref source, .Cpu)
    var trace: ImageBatchTrace
    let actual = try colorGraph.runOnComputeDevice(ref source, device, ref trace)
    assertExpandedStorage(ref actual, ref expected.image)
    Swag.require(trace.imageUploads == 1 and trace.uploadBytes == source.byteCount + 256)
    Swag.require(trace.dispatches == 4 and trace.copies == 2 and trace.readbackBytes == actual.byteCount)

    const Empty = ImageBatch{}
    // Both empty branches read the same input buffer. Their offset copy must
    // still use a separate output so changing one word cannot affect another.
    let shifted = ImageGraph.mix(Empty, Empty, -1, 2)
    let shiftedImage = try shifted.runOnComputeDevice(ref source, device, ref trace)
    let shiftedReference = source.mixed(source, -1, 2)
    assertExpandedStorage(ref shiftedImage, ref shiftedReference)
    Swag.require(trace.dispatches == 1 and trace.copies == 1 and trace.readbackBytes == source.byteCount)

    let offscreen = ImageGraph.mix(base, overlay, Swag.S32.Min, Swag.S32.Max)
    let offscreenImage = try offscreen.runOnComputeDevice(ref source, device, ref trace)
    let offscreenReference = try base.run(ref source, .Cpu)
    assertExpandedStorage(ref offscreenImage, ref offscreenReference.image)
    Swag.require(trace.dispatches == 3 and trace.copies == 2 and trace.readbackBytes == offscreenImage.byteCount)
}
