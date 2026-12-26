//! Format: Kodak Photo CD decoder.
//! Supported: Image Pac levels through 16Base, Overview Pac albums, all rotations, and PhotoYCC color.
//! Role: Reconstructs interleaved luma and chroma directly into a packed RGB image.
//
#global #[Swag.StrictSafety]
#global namespace Pcd

using Swag, Core, Core.Errors

internal const SectorBytes = 2048_u64
private const HeaderBytes  = 3 * SectorBytes
private const AlbumOffset  = 5 * SectorBytes
private const Attributes   = 0x0E02
private const Interleave   = 0x0E09

private struct Catalog
{
    rotation: u32
    count:    u32
    overview: bool
}

private struct Level
{
    sector, width, height: u64
}

private const Levels: [5] Level = [{4, 192, 128}, {23, 384, 256}, {96, 768, 512},
                                   {0, 1536, 1024}, {0, 3072, 2048}]
private const BaseLevel = 2

internal struct Decoder
{
    bytes:   maybe [..] const u8
    catalog: Catalog
}

private struct TargetRow
{
    first: s64     // Offset of the first pixel in the image storage.
    step:  s64
}

private const TransferBits    = 19
private const TransferBias    = 1400
private const TransferScale   = 1 << TransferBits
private const TransferEntries = 4096
private const TransferMaximum = 1388

private func contribution(coefficient: f64, zero: s32, luma: bool)->[256] s32
{
    // PhotoYCC stores a wider signal range than nominal 709 white, with chroma offsets of 156 and 137.
    let scale = coefficient * (1024.0_f64 / 255.0) * TransferScale
    let bias  = luma ? TransferBias * TransferScale + TransferScale / 2 : 0
    var result: #returntype
    for i in 256
    {
        result[i] = cast(s32, Math.round(scale * (cast(s32, i) - zero))) + bias
    }

    return result
}

private func createTransfer()->[TransferEntries] u8
{
    var result: #returntype
    for i in TransferEntries
    {
        let signal = Math.clamp(cast(s32, i) - TransferBias, 0, TransferMaximum)
        result[i] = cast(u8, (signal * 255 + TransferMaximum / 2) / TransferMaximum)
    }

    return result
}

private const Luma     = #run contribution(1.3584000, 0, true)
private const RedCr    = #run contribution(1.8215000, 137, false)
private const GreenCb  = #run contribution(-0.4302726, 156, false)
private const GreenCr  = #run contribution(-0.9271435, 137, false)
private const BlueCb   = #run contribution(2.2179000, 156, false)
private const Transfer = #run createTransfer()

#[Swag.Inline]
private func writePixel(output: [..] u8, at: s64, y, cb, cr: u32)
{
    let out  = output[cast(u64, at) until cast(u64, at) + 3]
    let luma = Luma[y]
    out[0] = Transfer[(luma + RedCr[cr]) >> TransferBits]
    out[1] = Transfer[(luma + GreenCb[cb] + GreenCr[cr]) >> TransferBits]
    out[2] = Transfer[(luma + BlueCb[cb]) >> TransferBits]
}

private func targetRow(y, width, height: u64, rotation: u32)->TargetRow
{
    // Image storage starts at the bottom, so rotation writing can begin in any corner.
    switch rotation
    {
    case 1:  return {cast(s64, y * 3), cast(s64, height * 3)}
    case 2:  return {cast(s64, (y * width + width - 1) * 3), -3}
    case 3:  return {cast(s64, ((width - 1) * height + height - 1 - y) * 3), -cast(s64, height * 3)}
    default: return {cast(s64, (height - 1 - y) * width * 3), 3}
    }
}

private func decodeBase(source: [..] const u8, width, height: u64, output: [..] u8, rotation: u32)
{
    let chromaWidth  = width / 2
    let chromaHeight = height / 2
    let groupStride  = width * 3
    for group in chromaHeight
    {
        let current   = source[group * groupStride until (group + 1) * groupStride]
        let below     = Math.min(group + 1, chromaHeight - 1)
        let next      = source[below * groupStride until (below + 1) * groupStride]
        let y0        = current[until width]
        let y1        = current[width until width * 2]
        let cb0       = current[width * 2 until width * 2 + chromaWidth]
        let cr0       = current[width * 2 + chromaWidth to]
        let cb1       = next[width * 2 until width * 2 + chromaWidth]
        let cr1       = next[width * 2 + chromaWidth to]
        let top       = targetRow(group * 2, width, height, rotation)
        let bottom    = targetRow(group * 2 + 1, width, height, rotation)
        var dstTop    = top.first
        var dstBottom = bottom.first
        for x in chromaWidth
        {
            let right = Math.min(x + 1, chromaWidth - 1)
            let cb    = cast(u32, cb0[x])
            let cr    = cast(u32, cr0[x])
            let cbR   = cast(u32, cb0[right])
            let crR   = cast(u32, cr0[right])
            let cbD   = cast(u32, cb1[x])
            let crD   = cast(u32, cr1[x])
            let cbDR  = cast(u32, cb1[right])
            let crDR  = cast(u32, cr1[right])
            let px    = x * 2

            // Chroma samples coincide with even column/row pixels. The odd rows and columns
            // interpolate the available neighbors with one rounding, clamping at the far edges.
            writePixel(output, dstTop, y0[px], cb, cr)
            writePixel(output, dstTop + top.step, y0[px + 1], (cb + cbR + 1) >> 1, (cr + crR + 1) >> 1)
            writePixel(output, dstBottom, y1[px], (cb + cbD + 1) >> 1, (cr + crD + 1) >> 1)
            writePixel(output, dstBottom + bottom.step, y1[px + 1], (cb + cbR + cbD + cbDR + 2) >> 2, (cr + crR + crD + crDR + 2) >> 2)
            if right != x
            {
                dstTop    += top.step * 2
                dstBottom += bottom.step * 2
            }
        }
    }
}

private func readCatalog(buffer: [..] const u8)->Catalog fail
{
    if buffer.count < HeaderBytes
    {
        fail InvalidFormatError{"Photo CD header is truncated"}
    }

    if cast(string, buffer[until 7]) == "PCD_OPA"
    {
        let count = (cast(u32, buffer[10]) << 8) | buffer[11]
        if not count
        {
            fail InvalidFormatError{"Photo CD overview album has no thumbnail images"}
        }

        return {count: count, overview: true}
    }

    if cast(string, buffer[SectorBytes until SectorBytes + 7]) != "PCD_IPI"
    {
        fail InvalidFormatError{"Photo CD Image Pac signature is invalid"}
    }

    if buffer[Interleave] > 1
    {
        fail UnsupportedFormatError{"Photo CD contains interleaved audio"}
    }

    let attributes = cast(u32, buffer[Attributes])
    let additional = Math.min((attributes >> 2) & 3, 2_u32)
    return {rotation: attributes & 3, count: 3 + additional}
}

private impl Catalog
{
    mtd const readFrame(buffer: [..] const u8, index: u32, options: DecodeOptions)->Image fail
    {
        let level    = Levels[.overview ? 0_u32 : index]
        let rotation = .rotation
        let width    = cast(s32, (rotation & 1 ? level.height : level.width))
        let height   = cast(s32, (rotation & 1 ? level.width : level.height))
        try options.checkImage(width, height, .RGB8)
        if not options.decodePixels
        {
            return Image.describe(width, height, .RGB8)
        }

        if not .overview and index > BaseLevel
        {
            try .checkExtent(buffer.count)
            let packed = try readEnhanced(buffer, index)
            var image  = Image.create(width, height, .RGB8)
            decodeBase(packed.toSlice(), level.width, level.height, image.pixels.toSlice(), rotation)
            return #move image
        }

        let frameBytes = level.width * level.height * 3 / 2
        let start      = .overview ? AlbumOffset + index * frameBytes : level.sector * SectorBytes
        if buffer.count < start + frameBytes
        {
            fail InvalidFormatError{"Photo CD pixel data is truncated"}
        }

        var image = Image.create(width, height, .RGB8)
        decodeBase(buffer[start until start + frameBytes], level.width, level.height, image.pixels.toSlice(), rotation)
        return #move image
    }

    mtd const representative()->u32 => .overview ? 0_u32 : BaseLevel

    mtd const checkExtent(bufferCount: u64) fail
    {
        let level      = Levels[.overview ? 0 : BaseLevel]
        let frameBytes = level.width * level.height * 3 / 2
        let required   = .overview ? AlbumOffset + .count * frameBytes : level.sector * SectorBytes + frameBytes
        if bufferCount < required
        {
            fail InvalidFormatError{"Photo CD pixel data is truncated"}
        }
    }
}

internal impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"Kodak Photo CD", ".pcd"}

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
    {
        let catalog = try readCatalog(buffer)
        return try catalog.readFrame(buffer, catalog.representative(), options)
    }
}

internal impl IImageSetDecoder for Decoder
{
    mtd impl open(buffer: [..] const u8, options: DecodeOptions)->ImageSetInfo fail
        where .bytes keeps buffer
    {
        let catalog = try readCatalog(buffer)
        try options.checkFrameCount(catalog.count)
        try catalog.checkExtent(buffer.count)

        var result: ImageSetInfo
        result.representativeIndex = catalog.representative()
        result.frames.reserve(catalog.count)
        let kind         = catalog.overview ? ImageFrameKind.Page : ImageFrameKind.Variant
        var probeOptions = options
        probeOptions.decodePixels = false
        for index in catalog.count
        {
            let frame = try catalog.readFrame(buffer, index, probeOptions)
            result.frames.add(ImageFrameInfo{kind: kind, width: frame.width, height: frame.height, pixelFormat: .RGB8})
        }

        .bytes   = buffer
        .catalog = catalog
        return #move result
    }

    mtd impl readFrame(index: u32, options: DecodeOptions)->Image fail
    {
        if index >= .catalog.count or not .bytes
        {
            fail InvalidFormatError{"Photo CD image index is out of range"}
        }

        return try .catalog.readFrame(.bytes, index, options)
    }
}
