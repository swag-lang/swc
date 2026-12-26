//! Format: X11 X Window Dump decoder.
//! Supported: ZPixmap with 16-, 24-, or 32-bit masked color, or an 8-bit colormap.
//! Not supported: XY pixmaps, nonzero scanline offsets, and DirectColor lookup ramps.
//! Role: Validates the big-endian header and converts padded rows to packed pixels.
//
#global #[Swag.StrictSafety]
#global namespace Xwd

using Core, Core.Errors

private const HeaderSize   = 100_u64
private const ColorSize    = 12_u64
private const ZPixmap      = 2_u32
private const TrueColor    = 4_u32
private const DirectColor  = 5_u32
private const KeepRgb32    = cast(Math.Simd.U8x16, [0_u8, 1, 2, 4, 5, 6, 8, 9, 10, 12, 13, 14, 128, 128, 128, 128])
private const ReverseRgb32 = cast(Math.Simd.U8x16, [2_u8, 1, 0, 6, 5, 4, 10, 9, 8, 14, 13, 12, 128, 128, 128, 128])

internal struct Decoder {}

private struct Channel
{
    mask, shift, maximum: u32
}

private struct Header
{
    width, height:    s32
    stride:           u64
    pixelsOffset:     u64
    colorsOffset:     u64
    colors:           u32
    pixelBytes:       u32
    bigEndian:        bool
    indexed:          bool
    red, green, blue: Channel
}

private impl Channel
{
    func fromMask(mask: u32)->Channel fail
    {
        if mask == 0
        {
            fail InvalidFormatError{"XWD color mask is empty"}
        }

        let shift   = Math.trailingZeros(mask)
        let maximum = mask >> shift
        if cast(u64, maximum) & (cast(u64, maximum) + 1)
        {
            fail UnsupportedFormatError{"XWD color mask is not contiguous"}
        }

        return {mask, shift, maximum}
    }

    #[Swag.Inline]
    mtd const sample(pixel: u32)->u8
    {
        let value = (pixel & .mask) >> .shift
        return cast(u8, (cast(u64, value) * 255 + .maximum / 2) / .maximum)
    }
}

private impl Header
{
    func read(buffer: [..] const u8)->Header fail
    {
        if buffer.count < HeaderSize
        {
            fail InvalidFormatError{"XWD data is shorter than its header"}
        }

        let source      = buffer.buffer
        let headerBytes = cast(u64, Math.readBigEndian!{u32}(source))
        if headerBytes < HeaderSize or headerBytes > buffer.count
        {
            fail InvalidFormatError{"XWD header size is outside the input"}
        }

        if Math.readBigEndian!{u32}(source + 4) != 7 or
           Math.readBigEndian!{u32}(source + 8) != ZPixmap or
           Math.readBigEndian!{u32}(source + 24) != 0
        {
            fail UnsupportedFormatError{"unsupported XWD version, pixmap format, or scanline offset"}
        }

        let width  = Math.readBigEndian!{u32}(source + 16)
        let height = Math.readBigEndian!{u32}(source + 20)
        if width == 0 or height == 0
        {
            fail InvalidFormatError{"XWD image dimensions must be positive"}
        }

        if width > cast(u32, Swag.S32.Max) / 3 or height > cast(u32, Swag.S32.Max)
        {
            fail UnsupportedFormatError{"XWD image dimensions exceed the image limits"}
        }

        let depth     = Math.readBigEndian!{u32}(source + 12)
        let byteOrder = Math.readBigEndian!{u32}(source + 28)
        let bits      = Math.readBigEndian!{u32}(source + 44)
        let stride    = cast(u64, Math.readBigEndian!{u32}(source + 48))
        let visual    = Math.readBigEndian!{u32}(source + 52)
        let colors    = Math.readBigEndian!{u32}(source + 76)
        if byteOrder > 1 or depth == 0 or depth > bits or visual > DirectColor
        {
            fail InvalidFormatError{"invalid XWD byte order, depth, or visual class"}
        }

        if colors > (buffer.count - headerBytes) / ColorSize
        {
            fail InvalidFormatError{"XWD data ends inside the color table"}
        }

        var result: Header
        result.width        = cast(s32, width)
        result.height       = cast(s32, height)
        result.stride       = stride
        result.colorsOffset = headerBytes
        result.colors       = colors
        result.pixelsOffset = headerBytes + cast(u64, colors) * ColorSize
        result.bigEndian    = byteOrder == 1
        result.indexed      = visual < TrueColor
        if result.indexed
        {
            if bits != 8 or colors == 0 or colors > 256
            {
                fail UnsupportedFormatError{"XWD indexed images require an 8-bit raster and a color table"}
            }
        }
        else
        {
            // Some DirectColor writers omit the ramps and store linear masked samples instead.
            if (bits != 16 and bits != 24 and bits != 32) or (visual == DirectColor and colors != 0)
            {
                fail UnsupportedFormatError{"unsupported XWD masked-color layout"}
            }

            let red   = Math.readBigEndian!{u32}(source + 56)
            let green = Math.readBigEndian!{u32}(source + 60)
            let blue  = Math.readBigEndian!{u32}(source + 64)
            if (red & green) or
               (red & blue) or
               (green & blue) or
               cast(u64, (red | green | blue)) >= (1_u64 << bits)
            {
                fail InvalidFormatError{"XWD color masks overlap or exceed the pixel word"}
            }

            result.red   = try Channel.fromMask(red)
            result.green = try Channel.fromMask(green)
            result.blue  = try Channel.fromMask(blue)
        }

        result.pixelBytes = bits / 8
        if stride < cast(u64, width) * result.pixelBytes
        {
            fail InvalidFormatError{"XWD stride is shorter than the image width"}
        }

        if stride > (buffer.count - result.pixelsOffset) / height
        {
            fail InvalidFormatError{"XWD data ends inside the raster"}
        }

        return result
    }

    mtd const hasByteRgbMasks()->bool
    {
        return .green.mask == 0xFF00 and
               ((.red.mask == 0xFF0000 and .blue.mask == 255) or
                (.red.mask == 255 and .blue.mask == 0xFF0000))
    }

    mtd const writeRgbWordRow(source: [..] const u8, target: [..] u8)
    {
        using Math.Simd

        // The unused high byte precedes RGB in big-endian words and follows it in little-endian words.
        let first     = .bigEndian ? 1_u8 : 0_u8
        let forward   = .bigEndian == (.red.mask == 0xFF0000)
        let positions = (forward ? KeepRgb32 : ReverseRgb32) + splat(first)
        let red       = forward ? first : first + 2
        let blue      = forward ? first + 2 : first
        let width     = cast(u64, .width)
        var x         = 0_u64
        while width - x >= 4
        {
            Image.storeLow12(target[x * 3 until x * 3 + 12], shuffle(Slice.loadAt!{U8x16}(source, x * 4), positions))
            x += 4
        }

        while x < width
        {
            let output = target[x * 3 until x * 3 + 3]
            output[0] = source[x * 4 + red]
            output[1] = source[x * 4 + first + 1]
            output[2] = source[x * 4 + blue]
            x         += 1
        }
    }

    mtd const writeMaskedRow(source: [..] const u8, target: [..] u8)
    {
        for x in cast(u64, .width)
        {
            let input  = source[x * .pixelBytes until (x + 1) * .pixelBytes]
            let output = target[x * 3 until x * 3 + 3]
            var word   = 0_u32
            if .bigEndian
            {
                for byte in .pixelBytes
                {
                    word = (word << 8) | input[byte]
                }
            }
            else
            {
                for byte in .pixelBytes
                {
                    word |= cast(u32, input[byte]) << (8 * byte)
                }
            }

            output[0] = .red.sample(word)
            output[1] = .green.sample(word)
            output[2] = .blue.sample(word)
        }
    }
}

private struct Palette
{
    colors:  [256] [3] u8
    present: [256] bool
}

private impl Palette
{
    func read(source: [..] const u8, count: u32)->Palette fail
    {
        var result: Palette
        for entry in count
        {
            let item  = source[cast(u64, entry) * ColorSize to]
            let index = Math.readBigEndian!{u32}(item, 0)
            if index >= 256 or result.present[index]
            {
                fail InvalidFormatError{"XWD color table contains an invalid or repeated index"}
            }

            for channel in 3
            {
                let value = (cast(u32, item[4 + channel * 2]) << 8) | item[5 + channel * 2]
                result.colors[index][channel] = cast(u8, (value + 128) / 257)
            }

            result.present[index] = true
        }

        return result
    }

    mtd const writeRow(source: [..] const u8, target: [..] u8, width: s32) fail
    {
        for x in width
        {
            let index = source[x]
            if not .present[index]
            {
                fail InvalidFormatError{"XWD raster uses an absent color table index"}
            }

            target[3 * x]     = .colors[index][0]
            target[3 * x + 1] = .colors[index][1]
            target[3 * x + 2] = .colors[index][2]
        }
    }
}

internal impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"XWD - X Window Dump", ".xwd"}

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
    {
        let header              = try Header.read(buffer)
        let byteRgbMasks        = header.hasByteRgbMasks()
        let copyTriplet         = byteRgbMasks and header.pixelBytes == 3
        let unpackWord          = byteRgbMasks and header.pixelBytes == 4
        let copyBgr             = copyTriplet and (header.bigEndian != (header.red.mask == 0xFF0000))
        let format: PixelFormat = copyBgr ? .BGR8 : .RGB8
        try options.checkImage(header.width, header.height, format)

        var image = Image.describe(header.width, header.height, format)
        if not options.decodePixels
        {
            return image
        }

        var palette: Palette
        if header.indexed
        {
            palette = try Palette.read(buffer[header.colorsOffset to], header.colors)
        }

        image.allocPixels()
        let raster = buffer[header.pixelsOffset to]

        // XWD scanlines are top-down, while Image stores the bottom row first.
        for y in header.height
        {
            let source = raster[cast(u64, y) * header.stride to]
            let first  = cast(u64, header.height - 1 - y) * cast(u64, image.rowStride)
            let target = image.pixels[first until first + cast(u64, image.rowStride)]
            if copyTriplet
            {
                Slice.copy(target, source[0 until target.count])
            }
            else if unpackWord
            {
                header.writeRgbWordRow(source, target)
            }
            else if header.indexed
            {
                try palette.writeRow(source, target, header.width)
            }
            else
            {
                header.writeMaskedRow(source, target)
            }
        }

        return image
    }
}
