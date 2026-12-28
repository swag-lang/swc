using Core

internal func imageGraphPrefixInput(format = PixelFormat.RGBA8, width = 13, height = 9)->Image
{
    var image = Image.create(width, height, format)
    image.setColorEncoding(.Srgb)
    image.metadata.add({tag: "shared blur", value: "kept", signature: 23})
    for i in image.byteCount / 4
    {
        let start = i * 4
        // Every color numerator is divisible by eight with the light
        // Gaussian kernel, even at a clamped edge.
        image.pixels[start]     = cast(u8, ((i * 3 + i / 7) & 31) * 8)
        image.pixels[start + 1] = cast(u8, ((i * 9 + i / 5) & 31) * 8)
        image.pixels[start + 2] = cast(u8, ((i * 17 + i / 2) & 31) * 8)
        image.pixels[start + 3] = 255
    }
    return image
}

internal func imageGraphPrefixPlan()->ImageGraph
{
    var shared, base, overlay: ImageBatch
    shared.crop(1, 1, 7, 5)
    shared.applyKernel(.GaussianBlur3x3Light)
    base.resize(0, 6)
    base.crop(0, 0, 9, 5)
    overlay.crop(2, 0, 5, 4)
    overlay.resize(3, 3)

    let graph = ImageGraph.mix(shared: shared, base: base, overlay: overlay, x: 2, y: 1)
    // The returned graph owns the snapshot of each batch.
    shared.clear()
    base.clear()
    overlay.clear()
    return graph
}

internal func eagerImageGraphPrefix(input: *const Image)->Image
{
    var shared = input.cropped(1, 1, 7, 5)
    shared.applyKernel(.GaussianBlur3x3Light)
    var base = shared.resized(0, 6, .Nearest)
    base.crop(0, 0, 9, 5)
    var overlay = shared.cropped(2, 0, 5, 4)
    overlay.resize(3, 3, .Nearest)
    return base.mixed(overlay, 2, 1)
}

internal func verifyImageGraphPrefix(device: Gpu.IDevice)->ImageBatchTrace fail
{
    let graph = imageGraphPrefixPlan()
    var trace: ImageBatchTrace
    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        let input = imageGraphPrefixInput(format)
        let before = input
        let expected = eagerImageGraphPrefix(ref input)
        let actual = try graph.runOnComputeDevice(ref input, device, ref trace)
        Swag.require(actual.width == 8 and actual.height == 5)
        assertExpandedStorage(ref actual, ref expected)
        assertExpandedStorage(ref input, ref before)

        // Two shared passes run once. Each branch has two maps and the join
        // has one dispatch. Only the terminal image is copied to host.
        Swag.require(trace.dispatches == 7 and trace.copies == 1)
        Swag.require(trace.imageUploads == 1 and trace.uploadBytes == input.byteCount)
        Swag.require(trace.readbackBytes == actual.byteCount and trace.submissions == 1 and trace.waits == 1)
    }
    return trace
}

internal func verifySharedImageGraphSnapshot(device: Gpu.IDevice) fail
{
    var shared, base, overlay: ImageBatch
    shared.applyKernel(.GaussianBlur3x3Light)
    base.invert()
    overlay.gamma(2.2)
    let input = imageGraphPrefixInput()
    var blurred = input
    blurred.applyKernel(.GaussianBlur3x3Light)
    var expectedBase = blurred
    expectedBase.invert()
    var expectedOverlay = blurred
    expectedOverlay.gamma(2.2)
    let expected = expectedBase.mixed(expectedOverlay, 3, -1)

    var trace: ImageBatchTrace
    let graph = ImageGraph.mix(shared, base, overlay, 3, -1)
    let actual = try graph.runOnComputeDevice(ref input, device, ref trace)
    assertExpandedStorage(ref actual, ref expected)
    Swag.require(trace.dispatches == 4 and trace.copies == 3)
    Swag.require(trace.imageUploads == 1 and trace.uploadBytes == input.byteCount + 512)
    Swag.require(trace.readbackBytes == actual.byteCount and trace.submissions == 1 and trace.waits == 1)

    // Both branches return the identical device prefix buffer. The shifted
    // join must still leave it unchanged while gathering the output.
    const Empty = ImageBatch{}
    let shifted = ImageGraph.mix(shared, Empty, Empty, -1, 2)
    let shiftedImage = try shifted.runOnComputeDevice(ref input, device, ref trace)
    let shiftedReference = blurred.mixed(blurred, -1, 2)
    assertExpandedStorage(ref shiftedImage, ref shiftedReference)
    Swag.require(trace.dispatches == 2 and trace.copies == 1 and trace.readbackBytes == blurred.byteCount)
}
