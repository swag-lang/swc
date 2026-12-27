//! Format: Sun Rasterfile decoder.
//! Supported: Monochrome, indexed, grayscale, and true-color images, uncompressed or byte encoded.
//! Role: Validates the raster layout and converts top-down rows to packed Pixel images.
//
#global #[Swag.StrictSafety]
#global namespace Ras

using Core, Core.Errors

private const HeaderSize = 32_u64
private const Magic      = 0x59A6_6A95_u32
private const Old        = 0_u32
private const Standard   = 1_u32
private const ByteRle    = 2_u32
private const Rgb        = 3_u32
private const NoMap      = 0_u32
private const PlanarRgb  = 1_u32
private const Escape     = 0x80_u8

// Decodes Sun Rasterfile images into packed Pixel storage.
internal struct Decoder {}

private struct Layout
{
    width, height: s32
    depth:         u32
    format:        PixelFormat
    sourceStride:  u64
    compressed:    bool
    palette:       [..] const u8
    encoded:       [..] const u8
}

private impl Layout
{
    func parse(bytes: [..] const u8)->Layout fail
    {
        if bytes.count < HeaderSize
        {
            fail InvalidFormatError{"Sun Rasterfile header is truncated"}
        }

        if Math.readBigEndian!{u32}(bytes, 0) != Magic
        {
            fail InvalidFormatError{"Sun Rasterfile signature is invalid"}
        }

        let width     = Math.readBigEndian!{u32}(bytes, 4)
        let height    = Math.readBigEndian!{u32}(bytes, 8)
        let depth     = Math.readBigEndian!{u32}(bytes, 12)
        let length    = cast(u64, Math.readBigEndian!{u32}(bytes, 16))
        let kind      = Math.readBigEndian!{u32}(bytes, 20)
        let mapKind   = Math.readBigEndian!{u32}(bytes, 24)
        let mapLength = cast(u64, Math.readBigEndian!{u32}(bytes, 28))
        if not width or not height
        {
            fail InvalidFormatError{"Sun Rasterfile dimensions must be positive"}
        }

        if kind != Old and kind != Standard and kind != ByteRle and kind != Rgb
        {
            fail UnsupportedFormatError{"unsupported Sun Rasterfile storage type"}
        }

        if depth != 1 and depth != 4 and depth != 8 and depth != 24 and depth != 32
        {
            fail UnsupportedFormatError{"unsupported Sun Rasterfile depth"}
        }

        switch mapKind
        {
        case NoMap:
            if mapLength
            {
                fail InvalidFormatError{"Sun Rasterfile declares bytes for an absent color map"}
            }

            if depth == 4
            {
                fail UnsupportedFormatError{"four-bit Sun Rasterfile requires a color map"}
            }

        case PlanarRgb:
            if depth > 8
            {
                fail UnsupportedFormatError{"Sun Rasterfile cannot apply this color map to true-color pixels"}
            }

            if not mapLength or mapLength % 3 != 0 or mapLength / 3 > (1_u32 << depth)
            {
                fail InvalidFormatError{"Sun Rasterfile color map length is invalid"}
            }

        default:
            fail UnsupportedFormatError{"unsupported Sun Rasterfile color map type"}
        }

        var format: PixelFormat = .Gray8
        if mapLength or depth > 8
        {
            format = depth <= 8 or kind == Rgb ? .RGB8 : .BGR8
        }

        let channels = format.bitsPerPixel() / 8
        if width > cast(u32, Swag.S32.Max) / channels or height > cast(u32, Swag.S32.Max)
        {
            fail UnsupportedFormatError{"Sun Rasterfile dimensions exceed the image limits"}
        }

        // Every source scanline is padded to the next 16-bit boundary.
        let stride     = ((cast(u64, width) * depth + 15) / 16) * 2
        let imageBytes = stride * height
        let dataOffset = HeaderSize + mapLength
        if dataOffset > bytes.count or (kind != ByteRle and length > bytes.count - dataOffset)
        {
            fail InvalidFormatError{"Sun Rasterfile color map or raster data is truncated"}
        }

        // Old-style headers leave the byte count at zero. Many encoded files store the size of the
        // decoded raster instead, so the runs are read up to the end of the file.
        let dataLength = length and kind != ByteRle ? length : bytes.count - dataOffset
        if kind == ByteRle
        {
            // A three-byte run can account for at most 256 bytes of raster data.
            let minimumLength = (imageBytes / 256) * 3 + Math.min(imageBytes % 256, 3)
            if dataLength < minimumLength
            {
                fail InvalidFormatError{"Sun Rasterfile encoded raster is too short"}
            }
        }
        else if dataLength < imageBytes
        {
            fail InvalidFormatError{"Sun Rasterfile raster data is truncated"}
        }

        return Layout{
            width: cast(s32, width),
            height: cast(s32, height),
            depth: depth,
            format: format,
            sourceStride: stride,
            compressed: kind == ByteRle,
            palette: bytes[HeaderSize until dataOffset],
            encoded: bytes[dataOffset until dataOffset + dataLength]}
    }

    mtd const writeIndexedRow!{D: u32}(source: [..] const u8, target: [..] u8) fail
    {
        let colorCount = .palette.count / 3
        const Mask = (1_u32 << D) - 1
        for x in cast(u64, .width)
        {
            const PerByte = 8 / D
            let shift = (PerByte - 1 - x % PerByte) * D
            let index = (cast(u32, source[x / PerByte]) >> shift) & Mask
            if index >= colorCount
            {
                fail InvalidFormatError{"Sun Rasterfile color map index is out of range"}
            }

            let pixel = target[x * 3 to][until 3]
            pixel[0] = .palette[index]
            pixel[1] = .palette[index + colorCount]
            pixel[2] = .palette[index + colorCount * 2]
        }
    }

    mtd const writeRow(source: [..] const u8, target: [..] u8) fail
    {
        if .palette.count
        {
            switch .depth
            {
            case 1:  try .writeIndexedRow!{1}(source, target)
            case 4:  try .writeIndexedRow!{4}(source, target)
            default: try .writeIndexedRow!{8}(source, target)
            }

            return
        }

        let width = cast(u64, .width)
        if .depth == 1
        {
            // Unmapped monochrome pixels use zero for white and one for black.
            for x in width
            {
                let mask = 0x80_u8 >> (x & 7)
                target[x] = source[x >> 3] & mask ? 0_u8 : 255_u8
            }
        }
        else if .depth == 32
        {
            // [X]RGB and [X]BGR store an unused leading byte per pixel.
            for x in width
            {
                let src = source[x * 4 + 1 to][until 3]
                let dst = target[x * 3 to][until 3]
                dst[0] = src[0]
                dst[1] = src[1]
                dst[2] = src[2]
            }
        }
        else
        {
            Slice.copy(target, source[until target.count])
        }
    }
}

private struct RleReader
{
    source:    [..] const u8
    cursor:    u64
    remaining: u64
    value:     u8
}

private impl RleReader
{
    mtd readRow(row: [..] u8) fail
    {
        using Math.Simd

        let escape = splat(Escape)
        var offset: u64
        while offset < row.count
        {
            if not .remaining
            {
                if .source.count - .cursor >= 16 and row.count - offset >= 16
                {
                    let source = .source[.cursor to]
                    let block  = Slice.loadAt!{U8x16}(source, 0)
                    let mask   = bitmask(block == escape)
                    if not mask
                    {
                        Slice.storeAt(row, offset, block)
                        .cursor += 16
                        offset  += 16
                        continue
                    }

                    let prefix = cast(u64, Math.trailingZeros(mask))
                    if prefix
                    {
                        Slice.copy(row[offset to][until prefix], source[until prefix])
                        .cursor += prefix
                        offset  += prefix
                    }
                }

                if .cursor == .source.count
                {
                    fail InvalidFormatError{"Sun Rasterfile byte run is truncated"}
                }

                let value = .source[.cursor]
                .cursor += 1
                if value != Escape
                {
                    row[offset] = value
                    offset      += 1
                    continue
                }

                if .cursor == .source.count
                {
                    fail InvalidFormatError{"Sun Rasterfile byte run is missing its count"}
                }

                let count = cast(u64, .source[.cursor])
                .cursor += 1
                if not count
                {
                    row[offset] = Escape
                    offset      += 1
                    continue
                }

                if .cursor == .source.count
                {
                    fail InvalidFormatError{"Sun Rasterfile byte run is missing its value"}
                }

                .value     = .source[.cursor]
                .remaining = count + 1
                .cursor    += 1
            }

            let count = Math.min(row.count - offset, .remaining)
            Slice.fill(row[offset to][until count], .value)
            offset     += count
            .remaining -= count
        }
    }
}

internal impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"RAS - Sun Rasterfile", ".ras;.sun;.sunras"}

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
    {
        let layout = try Layout.parse(buffer)
        try options.checkImage(layout.width, layout.height, layout.format)

        var image: Image
        image.init(layout.width, layout.height, layout.format)
        if not options.decodePixels
        {
            return #move image
        }

        image.allocPixels()
        let rowBytes = cast(u64, image.rowStride)
        let height   = cast(u64, layout.height)
        let pixels   = image.pixels.toSlice()

        if layout.compressed
        {
            var reader = RleReader{source: layout.encoded}
            if layout.sourceStride == rowBytes and (layout.depth == 24 or (layout.depth == 8 and not layout.palette.count))
            {
                for y in height
                {
                    try reader.readRow(pixels[(height - y - 1) * rowBytes to][until rowBytes])
                }
            }
            else
            {
                var row: Array!{u8}
                row.resizeUninitialized(layout.sourceStride)
                for y in height
                {
                    try reader.readRow(row.toSlice())
                    try layout.writeRow(row.toSlice(), pixels[(height - y - 1) * rowBytes to][until rowBytes])
                }
            }

            if reader.remaining
            {
                fail InvalidFormatError{"Sun Rasterfile byte run exceeds the raster size"}
            }
        }
        else
        {
            for y in height
            {
                let source = layout.encoded[y * layout.sourceStride to][until layout.sourceStride]
                try layout.writeRow(source, pixels[(height - y - 1) * rowBytes to][until rowBytes])
            }
        }

        return #move image
    }
}
