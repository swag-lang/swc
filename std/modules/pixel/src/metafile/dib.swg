#global internal
#global namespace Metafile
#global #[Swag.StrictSafety]

using Core, Swag

private const LongestDibSide = 32768_s32
private const DibPixels      = 48 * 1024 * 1024_u64

// How the bytes of a bitmap give its colors. A compressed bitmap is decoded once, and has no other bytes.
struct DibShape
{
    width:        s32
    height:       s32
    bitsPerPixel: u32
    stride:       u64
    topDown:      bool
    palette:      [256] u32
    masks:        [3] u32
    decoded:      Image
}

// A device-independent bitmap saved in a record, whose pixels are read in place.
struct Dib
{
    using shape: DibShape
    #[Swag.View]
    pixels: [..] const u8 = []

    // The file of a compressed bitmap that a page can hold as it is.
    #[Swag.View]
    encoded: [..] const u8 = []
    #[Swag.View]
    mediaType: string = ""
}

// A bitmap that a brush repeats, which keeps its pixels after its record.
struct Tile
{
    using shape: DibShape
    pixels:      Array!{u8}
}

impl Dib
{
    mtd const isValid()->bool => .width > 0

    // Reads a bitmap from its header and its pixels. An empty `data` means that the pixels follow the header.
    // `logicalPalette` gives the colors of a bitmap whose color table holds palette indices.
    func read(header, data: [..] const u8, usesPalette: bool, logicalPalette: [..] const u32)->Dib
        where result from header or data
        where waits
    {
        var result: #returntype
        var reader      = RecordReader{header}
        let headerBytes = reader.readU32()
        var width       = 0_s32
        var height      = 0_s32
        var bits        = 0_u32
        var compression = 0_u32
        var colors      = 0_u32
        let core        = headerBytes == 12
        if core
        {
            width  = reader.readU16()
            height = reader.readU16()
            reader.skip(2)
            bits = reader.readU16()
        }
        else
        {
            if headerBytes < 40 or headerBytes > 1024
            {
                return {}
            }

            width  = reader.readS32()
            height = reader.readS32()
            reader.skip(2)
            bits        = reader.readU16()
            compression = reader.readU32()
            reader.skip(12)
            colors = reader.readU32()
        }

        if reader.short or
           width <= 0 or
           width > LongestDibSide or
           height == 0 or
           height < -LongestDibSide or
           height > LongestDibSide
        {
            return {}
        }

        let rows = height < 0 ? -height : height
        if cast(u64, width) * cast(u64, rows) > DibPixels
        {
            return {}
        }

        // The channel masks of a 40-byte header stand between it and the color table.
        reader.at    = headerBytes
        result.masks = bits == 16 ? [0x7C00_u32, 0x03E0, 0x001F] : [0x00FF0000_u32, 0x0000FF00, 0x000000FF]
        if compression == 3
        {
            reader.at    = 40
            result.masks = [reader.readU32(), reader.readU32(), reader.readU32()]
            reader.at    = Math.max(cast(u64, headerBytes), reader.at)
        }

        if bits <= 8 and (not colors or colors > 256)
        {
            colors = 1_u32 << bits
        }

        for index in bits <= 8 ? colors : 0_u32
        {
            if usesPalette
            {
                let entry = cast(u64, reader.readU16())
                result.palette[index] = entry < logicalPalette.count ? logicalPalette[entry] : 0_u32
                continue
            }

            let blue  = reader.readU8()
            let green = reader.readU8()
            let red   = reader.readU8()
            if not core
            {
                reader.skip(1)
            }

            result.palette[index] = Math.make32(0, red, green, blue)
        }

        if bits > 8 and colors <= 256
        {
            reader.skip(cast(u64, colors) * 4)
        }

        if reader.short
        {
            return {}
        }

        let pixels = data.count ? data : reader.slice(reader.at, reader.remaining())
        if compression == 1 or compression == 2 or compression == 4 or compression == 5
        {
            result.decoded = decodeCompressed(header, reader.at, pixels, compression)
            if result.decoded.isValid() and
               result.decoded.width == width and
               result.decoded.height == rows
            {
                result.width  = width
                result.height = rows
                if compression > 2
                {
                    result.encoded   = pixels
                    result.mediaType = compression == 4 ? "image/jpeg" : "image/png"
                }
            }

            return result
        }

        switch bits
        {
        case 1, 4, 8, 16, 24, 32: break
        default: return {}
        }

        result.stride = (cast(u64, width) * bits + 31) / 32 * 4
        if (compression != 0 and compression != 3) or pixels.count < result.stride * cast(u64, rows)
        {
            return {}
        }

        result.width        = width
        result.height       = rows
        result.bitsPerPixel = bits
        result.topDown      = height < 0
        result.pixels       = pixels
        return result
    }
}

impl Dib
{
    mtd const color(x, y: s32)->u32 => .shape.color(.pixels, x, y)
}

impl Tile
{
    mtd const color(x, y: s32)->u32       => .shape.color(.pixels.toSlice(), x, y)
    mtd const colorCount(limit: u64)->u64 => .shape.colorCount(.pixels.toSlice(), limit)
}

impl DibShape
{
    // The number of different colors, up to one more than `limit`.
    mtd const colorCount(pixels: [..] const u8, limit: u64)->u64
    {
        var seen: Array!{u32}
        for y in .height
        {
            for x in .width
            {
                let color = .color(pixels, x, y)
                if not seen.contains(color)
                {
                    seen.add(color)
                    if seen.count > limit
                    {
                        return seen.count
                    }
                }
            }
        }

        return seen.count
    }

    // The color at a column and a row counted from the top, as `AARRGGBB`, from the bytes of the bitmap. Only 32-bit pixels carry their own alpha.
    mtd const color(pixels: [..] const u8, x, y: s32)->u32
    {
        if x < 0 or y < 0 or x >= .width or y >= .height
        {
            return 0
        }

        if .decoded.isValid()
        {
            let at = cast(u64, .height - 1 - y) * cast(u64, .decoded.rowStride) + cast(u64, x) * 4
            return Math.make32(255, .decoded.pixels[at], .decoded.pixels[at + 1], .decoded.pixels[at + 2])
        }

        let row    = pixels[cast(u64, .topDown ? y : .height - 1 - y) * .stride to]
        let column = cast(u64, x)
        switch .bitsPerPixel
        {
        case 1:
            return 0xFF000000 | .palette[(row[column / 8] >> cast(u32, 7 - column % 8)) & 1]

        case 4:
            return 0xFF000000 | .palette[(row[column / 2] >> (column & 1 ? 0_u32 : 4)) & 15]

        case 8:
            return 0xFF000000 | .palette[row[column]]

        case 16:
            let value = cast(u32, Math.make16(row[column * 2 + 1], row[column * 2]))
            return 0xFF000000 |
                   (channel(value, .masks[0]) << 16) |
                   (channel(value, .masks[1]) << 8) |
                   channel(value, .masks[2])

        case 24:
            return Math.make32(255, row[column * 3 + 2], row[column * 3 + 1], row[column * 3])

        default:
            let value = Math.make32(row[column * 4 + 3], row[column * 4 + 2], row[column * 4 + 1], row[column * 4])
            if .masks[0] == 0x00FF0000 and .masks[1] == 0x0000FF00 and .masks[2] == 0x000000FF
            {
                return value
            }

            return 0xFF000000 |
                   (channel(value, .masks[0]) << 16) |
                   (channel(value, .masks[1]) << 8) |
                   channel(value, .masks[2])
        }
    }
}

// The bits of `value` below `mask`, stretched to eight bits.
private func channel(value, mask: u32)->u32
{
    if not mask
    {
        return 0
    }

    let shift = Swag.trailingZeros(mask)
    let full  = cast(u64, mask >> shift)
    return cast(u32, cast(u64, (value & mask) >> shift) * 255 / full)
}

// Decodes a run-length bitmap through the BMP reader, and an embedded JPEG or PNG through its own.
private func decodeCompressed(header: [..] const u8, headerEnd: u64, pixels: [..] const u8, compression: u32)->Image
{
    var file:    Array!{u8}
    var decoder: ImageFileDecoder
    switch compression
    {
    case 4:
        decoder = ImageCodecs.jpgDecoder()

    case 5:
        decoder = ImageCodecs.pngDecoder()

    default:
        const FileHeaderBytes = 14
        decoder = ImageCodecs.bmpDecoder()
        file.reserve(FileHeaderBytes + headerEnd + pixels.count)
        file.add(cast([..] const u8, "BM"))
        file.addLittleEndian(cast(u32, FileHeaderBytes + headerEnd + pixels.count))
        file.addLittleEndian(0_u32)
        file.addLittleEndian(cast(u32, FileHeaderBytes + headerEnd))
        file.add(header[0 until headerEnd])
        file.add(pixels)
    }

    var options = DecodeOptions{decodeMetadata: false}
    options.maxInputBytes   = 64 * 1024 * 1024
    options.maxPixels       = 16 * 1024 * 1024
    options.maxDecodedBytes = 64 * 1024 * 1024
    var image: Image
    if file.count
    {
        image = catch decoder.decode(file.toSlice(), options) orelse Image{}
    }
    else
    {
        image = catch decoder.decode(pixels, options) orelse Image{}
    }

    if image.isValid()
    {
        image.convertTo(.RGBA8)
    }

    return image
}
