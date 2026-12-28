#global #[Swag.StrictSafety]

using Core

private struct PackedMixPush
{
    base, overlay:   Gpu.Canvas.ConstElements!{u32}
    target:          Gpu.Canvas.Elements!{u32}
    width, overlayWidth: u32
    region:          ImageMixRegion
    pixelBytes, byteCount, gridWidth: u32
}

private func readPackedMixWord(push: PackedMixPush, address: u32)->u32
{
    let pixel = address / push.pixelBytes
    let x = cast(s32, pixel % push.width) - push.region.dstX
    let y = cast(s32, pixel / push.width) - push.region.dstY
    if x < 0 or y < 0 or x >= push.region.width or y >= push.region.height
    {
        return push.base[address / 4] >> ((address % 4) * 8)
    }

    let source = cast(u32, push.region.srcY + y) * push.overlayWidth + cast(u32, push.region.srcX + x)
    let offset = source * push.pixelBytes + address % push.pixelBytes
    return push.overlay[offset / 4] >> ((offset % 4) * 8)
}

#[Swag.Shader.Compute(8, 8)]
private func copyPackedMixRectangle(push: PackedMixPush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.gridWidth
    {
        return
    }

    let word = cell.y * push.gridWidth + cell.x
    let offset = word * 4
    if offset >= push.byteCount
    {
        return
    }

    if push.pixelBytes % 4 == 0
    {
        push.target[word] = readPackedMixWord(push, offset)
        return
    }

    // One writer per storage word, even across a pixel or overlay boundary.
    var result: u32
    for lane in 4_u32
    {
        let address = offset + lane
        if address < push.byteCount
        {
            result |= (readPackedMixWord(push, address) & 255) << (lane * 8)
        }
    }
    push.target[word] = result
}

internal impl Image
{
    mtd const mixedPackedCopyGpu(source: *const Image, region: ImageMixRegion, device: Gpu.IDevice)->Image fail
        where waits
    {
        let base = try uploadPackedComputeSource(device, .pixels.toSlice())
        defer releaseImageComputeBuffer(device, base)
        let overlay = try uploadPackedComputeSource(device, source.pixels.toSlice())
        defer releaseImageComputeBuffer(device, overlay)

        let words = cast(u32, (.byteCount + 3) / 4)
        let gridWidth = Math.min(words, 4096_u32)
        let rows = (words + gridWidth - 1) / gridWidth
        let push = PackedMixPush{base: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(base.descriptor),
                                 overlay: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(overlay.descriptor),
                                 width: cast(u32, .width), overlayWidth: cast(u32, source.width), region: region,
                                 pixelBytes: .bytesPerPixel, byteCount: cast(u32, .byteCount), gridWidth: gridWidth}
        let bind = func|push|(target: Gpu.Canvas.Elements!{u32})->PackedMixPush
        {
            var args = push
            args.target = target
            return args
        }

        var result = .createSimilar(.width, .height)
        try result.writePackedCompute(Swag.Shader.of!{PackedMixPush, .Compute}(copyPackedMixRectangle), bind, gridWidth, rows, device)
        return #move result
    }
}
