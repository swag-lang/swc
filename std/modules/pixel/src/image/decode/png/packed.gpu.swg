#global namespace Png
#global #[Swag.StrictSafety]

using Core, Core.Errors

internal struct PackedPngRows
{
    width, stride, depth: u32
}

internal func pngPackedRowBytes(width, depth: u32)->u64 => (cast(u64, width) * depth + 7) / 8

internal func supportedPngPackedDepth(depth: u32)->bool => depth == 1 or depth == 2 or depth == 4

// PNG puts the first sample in the most significant bits of each byte.
private func pngPackedLane(byte, column, depth: u32)->u32
{
    let shift = 8 - ((column % (8 / depth)) + 1) * depth
    return (byte >> shift) & ((1_u32 << depth) - 1)
}

internal func readPngPackedSample(source: Gpu.Canvas.ConstElements!{u32}, layout: PackedPngRows, pixel: u32)->u32
{
    let x = pixel % layout.width
    let row = pixel / layout.width
    let address = row * layout.stride + x / (8 / layout.depth)
    let word = source[address / 4] >> ((address % 4) * 8)
    return pngPackedLane(word, x, layout.depth)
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
    mtd readPackedScanlines(output: [..] u8) fail
    {
        let rowBytes = .getStrideIn(.header.width)
        let first = rowBytes * (.header.height - 1)
        if not .defilterRows(.dcmpBuf.toSlice(), output, {first, -cast(s64, rowBytes)}, .header.height, rowBytes)
        {
            fail InvalidFormatError{"invalid PNG row filter"}
        }
    }

    // Complete palettes need no scan. Incomplete palettes validate exactly the
    // image's samples, including the last partial byte of each row.
    private mtd checkPackedPalette(source: [..] const u8) fail
    {
        let depth = cast(u32, .header.bitDepth)
        if .paletteCount == (1 << depth)
        {
            return
        }

        let stride = .getStrideIn(.header.width)
        for y in .header.height
        {
            let at = cast(u64, y) * stride
            for x in .header.width
            {
                let byte = cast(u32, source[at + x / (8 / depth)])
                if pngPackedLane(byte, x, depth) >= .paletteCount
                {
                    fail InvalidFormatError{"PNG pixel index exceeds the palette"}
                }
            }
        }
    }

    mtd renderPackedPaletteOnHardware(result: *Image, sourceSize: u64) fail
        where lends result
        where ends result.pixels
        where waits
    {
        if result.byteCount > ImageMapStorageBytes
        {
            fail ImageProcessingError{"PNG palette expansion exceeds the GPU storage limit"}
        }

        var source: Array!{u8}
        source.resize(sourceSize)
        try .readPackedScanlines(source.toSlice())
        try .checkPackedPalette(source.toSlice())
        try .expandPaletteOnHardware(result, source.toSlice(), .header.bitDepth)
    }
}
