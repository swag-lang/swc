//! Format: Ten-bit packed uncompressed HEIF color profiles.
//
#global namespace Heif
#global internal

using Swag, Core, Core.Errors, Pixel

func decodeUncompressedCompactYuv10(encoded: [..] const u8, origin: u64, raster: *const Layout, budget: u64)->Image fail
{
    let profile    = raster.uncompressed.compactYuv10
    let width      = cast(u64, raster.width)
    let height     = cast(u64, raster.height)
    let subsampled = profile != .V410
    if (subsampled and (width & 1)) or
       raster.uncompressed.compression.unit == 3 or
       raster.identityMatrix
    {
        fail UnsupportedFormatError{"HEIF packed ten-bit YCbCr requires complete sample pairs and whole-tile compression"}
    }

    let rowBytes = profile == .V210 ? (2 * width + 2) / 3 * 4 : width * 4
    if rowBytes > budget / height
    {
        fail InvalidFormatError{"HEIF packed ten-bit rows exceed their storage"}
    }

    let byteCount = rowBytes * height
    var expanded: Array!{u8}
    var input     = encoded
    if raster.uncompressed.compression.method
    {
        try expandUncompressedPayload(ref expanded, encoded, origin, ref raster.uncompressed.compression, 1, byteCount)
        input = expanded.toSlice()
    }

    if input.count != byteCount
    {
        fail InvalidFormatError{"HEIF packed ten-bit payload does not match its image geometry"}
    }

    let area        = width * height
    let chromaWidth = subsampled ? width / 2 : width
    let chromaArea  = chromaWidth * height
    var planes: Array!{u16}
    planes.reserve(area + 2 * chromaArea)
    planes.count = area + 2 * chromaArea
    let y  = planes.storage()
    let cb = y + area
    let cr = cb + chromaArea
    if not raster.hasColor or raster.fullRange
    {
        try unpackCompactYuv10Rows!{true}(profile, y, cb, cr, input.buffer, width, chromaWidth, height, rowBytes)
    }
    else
    {
        try unpackCompactYuv10Rows!{false}(profile, y, cb, cr, input.buffer, width, chromaWidth, height, rowBytes)
    }

    // Place 10-bit code values on the same normalized scale as the explicit 16-bit layout.
    var layout = deref raster
    layout.uncompressed.littleEndian = not Core.BIG_ENDIAN
    let bytes = Swag.makeSlice(cast([*] const u8, y), 2 * planes.count)
    if subsampled
    {
        return try convertUncompressedYuv16(bytes.buffer, ref layout, 2 * width, 2 * chromaWidth, 2 * area, 2 * chromaArea, false)
    }

    let tiling = UncompressedYuvTiles{width, height, bytes.count, 2 * width, 2 * area, true}
    return try decodeUncompressedYuv444Words(bytes, ref layout, ref tiling)
}

private func unpackCompactYuv10Rows!{Full: bool}(profile: UncompressedYuv10, y, cb, cr: [*] u16, input: [*] const u8, width, chromaWidth, height, rowBytes: u64) fail
{
    for row in height
    {
        try checkDecodeCancellation()
        let source = input + row * rowBytes
        let yRow   = y + row * width
        let cbRow  = cb + row * chromaWidth
        let crRow  = cr + row * chromaWidth
        switch #complete profile
        {
        case .Y210: unpackUncompressedY210!{Full}(yRow, cbRow, crRow, source, chromaWidth)
        case .V210: unpackUncompressedV210!{Full}(yRow, cbRow, crRow, source, chromaWidth)
        case .V410: unpackUncompressedV410!{Full}(yRow, cbRow, crRow, source, width)
        case .None: Swag.panic("missing compact YCbCr profile", #curlocation)
        }
    }
}

private func compactYuv10Lookup()->[2][1024] u16
{
    var result: #returntype
    for sample in 1024
    {
        result[0, sample] = cast(u16, (sample * 65535 + 511) / 1023)
        let value  = cast(s32, sample) - 512
        let offset = (value * 65535 + (value < 0 ? -511 : 511)) / 1023
        result[1, sample] = cast(u16, Math.clamp(offset + 32768, 0, 65535))
    }

    return result
}

private const CompactYuv10Lookup = #run compactYuv10Lookup()

#[Swag.Inline]
private func extendCompactYuv10!{Full: bool}(sample: u32)->u16
{
    return Full ? CompactYuv10Lookup[0, sample] : cast(u16, sample << 6)
}

#[Swag.Inline]
private func extendCompactChroma10!{Full: bool}(sample: u32)->u16
{
    return Full ? CompactYuv10Lookup[1, sample] : cast(u16, sample << 6)
}

private func unpackUncompressedY210!{Full: bool}(y, cb, cr: [*] u16, bytes: [*] const u8, pairs: u64)
{
    let words = cast([*] const u16, bytes)
    for i in pairs
    {
        let source = words + 4 * i
        y[2 * i]     = extendCompactYuv10!{Full}(Math.littleEndianToNative(source[0]) >> 6)
        cb[i]        = extendCompactChroma10!{Full}(Math.littleEndianToNative(source[1]) >> 6)
        y[2 * i + 1] = extendCompactYuv10!{Full}(Math.littleEndianToNative(source[2]) >> 6)
        cr[i]        = extendCompactChroma10!{Full}(Math.littleEndianToNative(source[3]) >> 6)
    }
}

private func unpackUncompressedV410!{Full: bool}(y, cb, cr: [*] u16, bytes: [*] const u8, width: u64)
{
    let words = cast([*] const u32, bytes)
    for i in width
    {
        let word = Math.littleEndianToNative(words[i])
        cb[i] = extendCompactChroma10!{Full}((word >> 2) & 1023)
        y[i]  = extendCompactYuv10!{Full}((word >> 12) & 1023)
        cr[i] = extendCompactChroma10!{Full}(word >> 22)
    }
}

private func unpackUncompressedV210!{Full: bool}(y, cb, cr: [*] u16, bytes: [*] const u8, pairs: u64)
{
    let words = cast([*] const u32, bytes)

    // The stream stores three 10-bit fields per word. Six pixels occupy four words,
    // and the row's final pair or two pairs use only their required fields.
    var pair: u64
    while pair < pairs
    {
        let source = words + pair / 3 * 4
        let a      = Math.littleEndianToNative(source[0])
        let b      = Math.littleEndianToNative(source[1])
        cb[pair]        = extendCompactChroma10!{Full}(a & 1023)
        y[2 * pair]     = extendCompactYuv10!{Full}((a >> 10) & 1023)
        cr[pair]        = extendCompactChroma10!{Full}((a >> 20) & 1023)
        y[2 * pair + 1] = extendCompactYuv10!{Full}(b & 1023)
        pair            += 1
        if pair == pairs
        {
            break
        }

        let c = Math.littleEndianToNative(source[2])
        cb[pair]        = extendCompactChroma10!{Full}((b >> 10) & 1023)
        y[2 * pair]     = extendCompactYuv10!{Full}((b >> 20) & 1023)
        cr[pair]        = extendCompactChroma10!{Full}(c & 1023)
        y[2 * pair + 1] = extendCompactYuv10!{Full}((c >> 10) & 1023)
        pair            += 1
        if pair == pairs
        {
            break
        }

        let d = Math.littleEndianToNative(source[3])
        cb[pair]        = extendCompactChroma10!{Full}((c >> 20) & 1023)
        y[2 * pair]     = extendCompactYuv10!{Full}(d & 1023)
        cr[pair]        = extendCompactChroma10!{Full}((d >> 10) & 1023)
        y[2 * pair + 1] = extendCompactYuv10!{Full}((d >> 20) & 1023)
        pair            += 1
    }
}
