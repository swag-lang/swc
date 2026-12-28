#global #[Swag.StrictSafety]
#global namespace Png

using Core, Core.Errors

private struct PaletteExpansionPush
{
    indices: Gpu.Canvas.ConstElements!{u32}
    colors:  Gpu.Canvas.ConstElements!{u32}
    target:  Gpu.Canvas.Elements!{u32}
    bytes, channels, gridWidth: u32
    packedRows: PackedPngRows
}

private func indexedColor(push: PaletteExpansionPush, pixel: u32)->u32
{
    if push.packedRows.pixelBits
    {
        return push.colors[readPngStoredSample(push.indices, push.packedRows, pixel, 0, push.packedRows.pixelBits)]
    }

    let packed = push.indices[pixel / 4]
    let index = (packed >> ((pixel % 4) * 8)) & 255
    return push.colors[index]
}

#[Swag.Shader.Compute(8, 8)]
private func expandIndexedColors(push: PaletteExpansionPush)
{
    let id = Swag.Shader.globalInvocationId()
    if id.x >= push.gridWidth
    {
        return
    }

    let word = id.y * push.gridWidth + id.x
    let offset = word * 4
    if offset >= push.bytes
    {
        return
    }

    if push.channels == 4
    {
        push.target[word] = indexedColor(push, word)
        return
    }

    // One writer per word even when two RGB pixels share the word.
    var result: u32
    for lane in 4_u32
    {
        let address = offset + lane
        if address < push.bytes
        {
            let rgba = indexedColor(push, address / 3)
            let sample = (rgba >> ((address % 3) * 8)) & 255
            result |= sample << (lane * 8)
        }
    }
    push.target[word] = result
}

// The PNG decoder validates all indices and packs the palette before uploading them.
internal func expandPaletteOnDevice(result: *Image, indices: [..] const u8, colors: *const ([256] u32), device: Gpu.IDevice, packedDepth: u32 = 0, adam7 = false) fail
    where lends result
    where waits
{
    try result.checkPixelMapCompute()
    if packedDepth and packedDepth != 8 and not supportedPngPackedDepth(packedDepth)
    {
        fail InvalidFormatError{"invalid PNG packed palette bit depth"}
    }

    let width = cast(u32, result.width)
    let height = cast(u32, result.height)
    let layout = packedDepth ? packedPngLayout(width, height, packedDepth, adam7) : {}
    let count = packedDepth ? layout.count : cast(u64, width) * height
    if (result.pixelFormat != .RGB8 and result.pixelFormat != .RGBA8) or indices.count != count
    {
        fail InvalidFormatError{"invalid PNG palette output extent"}
    }

    let input = try uploadPngSamples(device, indices)
    defer releaseImageComputeBuffer(device, input)

    let table = try createImageComputeBuffer(device, #sizeof([256] u32), Slice.asBytes(deref colors))
    defer releaseImageComputeBuffer(device, table)
    let words = cast(u32, (result.byteCount + 3) / 4)
    let gridWidth = Math.min(words, 4096_u32)
    let rows = (words + gridWidth - 1) / gridWidth
    var push = PaletteExpansionPush{indices: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(input.descriptor),
                                    colors: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(table.descriptor),
                                    bytes: cast(u32, result.byteCount), channels: cast(u32, result.bytesPerPixel), gridWidth: gridWidth,
                                    packedRows: layout.rows}
    let bind = func|ref push|(target: Gpu.Canvas.Elements!{u32})->PaletteExpansionPush
    {
        var record = push
        record.target = target
        return record
    }

    try result.writePackedCompute(Swag.Shader.of!{PaletteExpansionPush, .Compute}(expandIndexedColors), bind, gridWidth, rows, device)
}

impl Decoder
{
    mtd expandPaletteOnHardware(result: *Image, source: [..] const u8, packedDepth: u32 = 0, adam7 = false) fail
        where lends result
        where ends result.pixels
        where waits
    {
        if result.byteCount > ImageMapStorageBytes
        {
            fail ImageProcessingError{"PNG palette expansion exceeds the GPU storage limit"}
        }

        let alpha = .safeTRNSData()
        var colors: [256] u32
        for index in cast(u64, .paletteCount)
        {
            let rgb = .palette[index]
            let a = index < alpha.count ? cast(u32, alpha[index]) : 255_u32
            colors[index] = ((rgb >> 16) & 255) | (rgb & 0xFF00) | ((rgb & 255) << 16) | (a << 24)
        }

        let device = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
        defer Gpu.VulkanDevice.close(device)
        if not result.pixels.count
        {
            result.allocPixels()
        }

        try expandPaletteOnDevice(result, source, ref colors, device, packedDepth, adam7)
    }
}
