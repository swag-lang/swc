#global internal
#global namespace Viewers.Model

using Core, Pixel

private const OvercastSky  = #include("../../../datas/overcast-sky.hdr")
private const RowsPerBlock = 16

private const ExponentScale = #run
{
    var scales: [256] f32
    for exponent in 1 until 256
    {
        if exponent < 10
        {
            scales[exponent] = cast #bit(f32, 1_u32 << (exponent + 13))
        }
        else
        {
            scales[exponent] = cast #bit(f32, cast(u32, exponent - 9) << 23)
        }
    }

    return scales
}

private struct PackedSkyPanorama
{
    width, height: s32
    header:        [..] const u8
    rows:          [..] const u8
}

private func radianceExponent(red: f32)->u8
{
    if red == 0
    {
        return 0
    }

    // Radiance samples are an odd integer times a power of two:
    // (2 * channel + 1) * 2^(E - 137). Recover E from that factor.
    let bits        = cast #bit(u32, red)
    let binaryExp   = cast(s32, (bits >> 23) & 255)
    let significand = (bits & 0x7FFFFF) | (binaryExp ? 0x800000_u32 : 0_u32)
    let exponent    = (binaryExp ? binaryExp - 13 : -12) + cast(s32, Math.trailingZeros(significand))
    Swag.require(exponent >= 1 and exponent <= 255)
    return cast(u8, exponent)
}

// Pack RGBE planes in Pixel storage order, with an independent block for each group of rows.
private const PackedSky = #run
{
    let image = expect Image.decode(OvercastSky)
    Swag.require(image.pixelFormat == .RGBF32 and image.rowStride == image.width * 12)
    let width  = cast(u64, image.width)
    let height = cast(u64, image.height)
    var rows   = Array!{u8}.createBuffer(width * height * 4)
    var pixel  = cast([*] const f32, image.pixels.storage())
    for y in height
    {
        let row = rows.storage() + y * width * 4
        for x in width
        {
            let exponent = radianceExponent(pixel[0])
            if exponent
            {
                let scale = cast(f64, ExponentScale[exponent])
                for channel in 3
                {
                    let sample = cast(u8, cast(f64, pixel[channel]) / scale)
                    Swag.require((cast(f32, sample) + 0.5_f32) * ExponentScale[exponent] == pixel[channel])
                    row[channel * width + x] = sample
                }

                row[width * 3 + x] = exponent
            }
            else
            {
                Swag.require(pixel[1] == 0 and pixel[2] == 0)
            }

            pixel += 3
        }
    }

    // Keep the header for metadata without embedding the original scanlines.
    let source      = cast(string, OvercastSky)
    let headerBreak = Utf8.indexOf(source, "\n\n")
    Swag.require(headerBreak < OvercastSky.count)
    let headerEnd = Utf8.indexOf(source, "\n", startByteIndex: headerBreak + 2)
    Swag.require(headerEnd < OvercastSky.count)

    var frozen: [OvercastSky.count] u8
    var offset, firstRow: u64
    while firstRow < height
    {
        let end       = Math.min(firstRow + RowsPerBlock, height)
        let packed    = expect Compress.Lz4.compressCompact(rows.toSlice()[firstRow * width * 4 until end * width * 4])
        let byteCount = Math.nativeToLittleEndian(cast(u32, packed.count))
        Swag.require(offset + 4 + packed.count <= frozen.count)
        Memory.copy(frozen.buffer + offset, ref byteCount, 4)
        Memory.copy(frozen.buffer + offset + 4, packed.storage(), packed.count)
        offset   += 4 + packed.count
        firstRow = end
    }

    return PackedSkyPanorama{width: image.width, height: image.height, header: OvercastSky[until headerEnd + 1], rows: frozen[until offset]}
}

func builtInSky()->Image fail
{
    let width  = cast(u64, PackedSky.width)
    let height = cast(u64, PackedSky.height)
    var image  = Image.create(PackedSky.width, PackedSky.height, .RGBF32)
    var pixel  = cast([*] f32, image.pixels.storage())
    var block: [cast(u64, PackedSky.width) * RowsPerBlock * 4] u8
    var offset, firstRow: u64
    while firstRow < height
    {
        let count = cast(u64, Math.littleEndianToNative(cast([*] const u32, PackedSky.rows.buffer + offset)[0]))
        let rows  = Math.min(height - firstRow, RowsPerBlock)
        try Compress.Lz4.decompressInto(block[until rows * width * 4], PackedSky.rows[offset + 4 until offset + 4 + count])
        offset   += 4 + count
        firstRow += rows

        for y in rows
        {
            let red       = block.buffer + y * width * 4
            let green     = red + width
            let blue      = green + width
            let exponents = blue + width
            for x in width
            {
                let scale = ExponentScale[exponents[x]]
                pixel[0] = (cast(f32, red[x]) + 0.5_f32) * scale
                pixel[1] = (cast(f32, green[x]) + 0.5_f32) * scale
                pixel[2] = (cast(f32, blue[x]) + 0.5_f32) * scale
                pixel    += 3
            }
        }
    }

    var description = try Image.decode(PackedSky.header, DecodeOptions{decodePixels: false})
    image.metadata = #move description.metadata
    return image
}
