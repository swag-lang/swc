#global namespace Png
#global #[Swag.StrictSafety]

using Core, Core.Errors

internal struct PackedPngRows
{
    width, stride, pixelBits, adam7Height: u32
    passOffsets: [7] u32
}

internal struct PackedPngLayout
{
    rows: PackedPngRows
    count: u64
}

internal func pngPackedRowBytes(width, pixelBits: u32)->u64 => (cast(u64, width) * pixelBits + 7) / 8

internal func supportedPngPackedDepth(depth: u32)->bool => depth == 1 or depth == 2 or depth == 4

private func adam7PackedExtent(size, origin, step: u32)->u32
{
    return size > origin ? (size - origin + step - 1) / step : 0_u32
}

internal func adam7PackedDimensions(width, height, pass: u32)->struct {width, height: u32}
{
    return {adam7PackedExtent(width, cast(u32, Adam7OrigX[pass]), cast(u32, Adam7SpacingX[pass])),
            adam7PackedExtent(height, cast(u32, Adam7OrigY[pass]), cast(u32, Adam7SpacingY[pass]))}
}

internal func packedPngLayout(width, height, pixelBits: u32, adam7: bool)->PackedPngLayout
{
    var result: #returntype
    result.rows.width = width
    result.rows.pixelBits = pixelBits
    if not adam7
    {
        let stride = pngPackedRowBytes(width, pixelBits)
        result.rows.stride = cast(u32, stride)
        result.count = stride * height
        return result
    }

    result.rows.adam7Height = height
    for pass in 7_u32
    {
        let dimensions = adam7PackedDimensions(width, height, pass)
        result.rows.passOffsets[pass] = cast(u32, result.count)
        result.count += pngPackedRowBytes(dimensions.width, pixelBits) * dimensions.height
    }
    return result
}

// Store the existing pass geometry in small words for the shader.
private func packAdam7Geometry()->[7] u32
{
    var packed: #returntype
    for pass in 7
    {
        packed[pass] = cast(u32, Adam7OrigX[pass]) |
                       (cast(u32, Adam7OrigY[pass]) << 4) |
                       (cast(u32, Adam7SpacingX[pass]) << 8) |
                       (cast(u32, Adam7SpacingY[pass]) << 12)
    }
    return packed
}

private const PackedAdam7Geometry = #run packAdam7Geometry()

// A final pixel belongs to the first pass that can reach its top-down coordinates.
private func packedAdam7Pass(x, y: u32)->u32
{
    if (y & 1) != 0
    {
        return 6
    }

    if (x & 1) != 0
    {
        return 5
    }

    if (y & 2) != 0
    {
        return 4
    }

    if (x & 2) != 0
    {
        return 3
    }

    if (y & 4) != 0
    {
        return 2
    }

    if (x & 4) != 0
    {
        return 1
    }

    return 0
}

// PNG puts the first sample in the most significant bits of each byte.
private func pngPackedLane(byte, column, depth: u32)->u32
{
    let shift = 8 - ((column % (8 / depth)) + 1) * depth
    return (byte >> shift) & ((1_u32 << depth) - 1)
}

private func pngStoredPixelBit(layout: PackedPngRows, pixel: u32)->u32
{
    var x = pixel % layout.width
    let row = pixel / layout.width
    var rowStart = row * layout.stride
    if layout.adam7Height
    {
        let top = layout.adam7Height - row - 1
        let pass = packedAdam7Pass(x, top)
        let geometry = PackedAdam7Geometry[pass]
        let originX = geometry & 15
        let originY = (geometry >> 4) & 15
        let spacingX = (geometry >> 8) & 15
        let spacingY = (geometry >> 12) & 15
        let passWidth = (layout.width - originX + spacingX - 1) / spacingX
        let stride = (passWidth * layout.pixelBits + 7) / 8
        rowStart = layout.passOffsets[pass] + ((top - originY) / spacingY) * stride
        x = (x - originX) / spacingX
    }

    return rowStart * 8 + x * layout.pixelBits
}

// Pass rows retain their encoded bit order and their big-endian 16-bit samples.
internal func readPngStoredSample(source: Gpu.Canvas.ConstElements!{u32}, layout: PackedPngRows, pixel, channel, bits: u32)->u32
{
    // Staging is bounded by the compute buffer limit. Sixteen-bit samples start on halfword boundaries.
    let at = pngStoredPixelBit(layout, pixel) + channel * bits
    let value = source[at / 32] >> (at & 24)
    if bits == 16
    {
        return ((value & 255) << 8) | ((value >> 8) & 255)
    }

    return (value >> (8 - at % 8 - bits)) & ((1_u32 << bits) - 1)
}

internal func uploadPngSamples(device: Gpu.IDevice, source: [..] const u8)->ImageComputeBuffer fail
{
    let aligned = source.count & ~3_u64
    let buffer = try createImageComputeBuffer(device, (source.count + 3) & ~3_u64, source[until aligned])
    defer #fail releaseImageComputeBuffer(device, buffer)
    if aligned < source.count
    {
        var tail: [4] u8
        Slice.copy(tail[until source.count - aligned], source[aligned to])
        try device.writeBuffer(buffer.handle, aligned, tail)
    }

    return buffer
}

impl Decoder
{
    // Complete palettes need no scan. Incomplete palettes validate exactly the
    // image's samples, including the last partial byte of each scanline.
    private mtd checkPackedPaletteRows(source: [..] const u8, width, height, depth: u32, stride: u64) fail
    {
        for y in height
        {
            let at = cast(u64, y) * stride
            for x in width
            {
                let byte = cast(u32, source[at + x / (8 / depth)])
                if pngPackedLane(byte, x, depth) >= .paletteCount
                {
                    fail InvalidFormatError{"PNG pixel index exceeds the palette"}
                }
            }
        }
    }

    private mtd checkPackedPalette(source: [..] const u8, layout: PackedPngRows) fail
    {
        if .paletteCount == (1 << layout.pixelBits)
        {
            return
        }

        if not layout.adam7Height
        {
            try .checkPackedPaletteRows(source, layout.width, .header.height, layout.pixelBits, layout.stride)
            return
        }

        for pass in 7_u32
        {
            let dimensions = adam7PackedDimensions(layout.width, layout.adam7Height, pass)
            if not dimensions.width or not dimensions.height
            {
                continue
            }

            let stride = pngPackedRowBytes(dimensions.width, layout.pixelBits)
            try .checkPackedPaletteRows(source[layout.passOffsets[pass] to], dimensions.width, dimensions.height, layout.pixelBits, stride)
        }
    }

    mtd renderPackedPaletteOnHardware(result: *Image) fail
        where lends result
        where ends result.pixels
        where waits
    {
        if result.byteCount > ImageMapStorageBytes
        {
            fail ImageProcessingError{"PNG palette expansion exceeds the GPU storage limit"}
        }

        let adam7 = .header.interlaceMethod == .Adam7
        let layout = packedPngLayout(.header.width, .header.height, .header.bitDepth, adam7)
        var source: Array!{u8}
        source.resize(layout.count)
        try defilterPackedPng(.dcmpBuf.toSlice(), source.toSlice(), layout.rows, .header.height)
        try .checkPackedPalette(source.toSlice(), layout.rows)
        try .expandPaletteOnHardware(result, source.toSlice(), .header.bitDepth, adam7)
    }
}
