//! Format: WordPerfect Graphics raster decoder.
//! Supported: The first embedded WPG1 or WPG2 bitmap, with byte RLE and packed indexed or RGB pixels.
//! Role: Extracts the bitmap without evaluating the metafile's drawing commands.
//
#global #[Swag.StrictSafety]
#global namespace Wpg

using Core, Core.Errors

private const HeaderSize = 16_u64
private const Signature  = 0x435057FF_u32

internal struct Decoder {}

private struct Cursor
{
    #[Swag.View]
    bytes: [..] const u8
    at:    u64
}

private struct Palette
{
    colors:  [256] [4] u8
    present: [256] bool
}

private struct Bitmap
{
    width, height: s32
    bits:          u16
    version:       u8
    compressed:    bool
    #[Swag.View]
    bytes:   [..] const u8
    palette: Palette
}

private struct Output
{
    #[Swag.View]
    bytes:    [..] u8
    rowBytes: u64
    position: u64
}

private impl Cursor
{
    #[Swag.Inline]
    mtd take(count: u64)->[..] const u8 fail
        where result from .bytes
    {
        if count > .bytes.count - .at
        {
            fail InvalidFormatError{"WPG data ends inside a record"}
        }

        let result = .bytes[.at to][until count]
        .at += count
        return result
    }

    #[Swag.Inline]
    mtd byte()->u8 fail => (try .take(1))[0]

    mtd length()->u64 fail
    {
        let prefix = try .byte()
        if prefix != 255
        {
            return prefix
        }

        let word = try Math.readLittleEndian!{u16}(.take(2), 0)
        if word < 0x8000
        {
            return word
        }

        return (cast(u64, word & 0x7FFF) << 16) | try Math.readLittleEndian!{u16}(.take(2), 0)
    }
}

private impl Palette
{
    mtd read(bytes: [..] const u8, channels: u64) fail
    {
        if bytes.count < 4
        {
            fail InvalidFormatError{"WPG palette header is truncated"}
        }

        let start = cast(u64, Math.readLittleEndian!{u16}(bytes, 0))
        let count = cast(u64, Math.readLittleEndian!{u16}(bytes, 2))
        if start >= 256 or count > 256 - start or count > (bytes.count - 4) / channels
        {
            fail InvalidFormatError{"WPG palette range exceeds the record"}
        }

        for i in count
        {
            let color = bytes[4 + i * channels to][until channels]
            let index = start + i
            .colors[index][0] = color[0]
            .colors[index][1] = color[1]
            .colors[index][2] = color[2]
            .colors[index][3] = channels == 4 ? 255 - color[3] : 255
            .present[index]   = true
        }
    }

    mtd const hasAlpha(bits: u16)->bool
    {
        for i in 1_u32 << bits
        {
            if .present[i] and .colors[i][3] != 255
            {
                return true
            }
        }

        return false
    }
}

private impl Bitmap
{
    func read(buffer: [..] const u8)->Bitmap fail
        where result from buffer
    {
        if buffer.count < HeaderSize or
           Math.readLittleEndian!{u32}(buffer, 0) != Signature or
           buffer[9] != 0x16
        {
            fail InvalidFormatError{"WPG header is invalid or truncated"}
        }

        let offset = cast(u64, Math.readLittleEndian!{u32}(buffer, 4))
        if offset < HeaderSize or offset >= buffer.count
        {
            fail InvalidFormatError{"WPG record offset is outside the file"}
        }

        let version = buffer[10]
        if (version != 1 and version != 2) or Math.readLittleEndian!{u16}(buffer, 12) != 0
        {
            fail UnsupportedFormatError{"unsupported WPG version or encrypted file"}
        }

        let v2              = version == 2
        let paletteType     = v2 ? 0x0C_u8 : 0x0E_u8
        let bitmapType      = v2 ? 0x0E_u8 : 0x0B_u8
        let endType         = v2 ? 0x02_u8 : 0x10_u8
        var cursor:  Cursor = {buffer, offset}
        var palette: Palette
        while cursor.at < buffer.count
        {
            if v2
            {
                discard try cursor.byte()     // Object class.
            }

            let kind = try cursor.byte()
            if v2
            {
                discard try cursor.length()     // Record extension.
            }

            let size  = try cursor.length()
            let start = try cursor.take(size)
            if kind == endType
            {
                break
            }

            if kind == paletteType
            {
                try palette.read(start, v2 ? 4 : 3)
                continue
            }

            if kind != bitmapType and (v2 or kind != 0x14)
            {
                continue
            }

            let dimensionsOffset = not v2 and kind == 0x14 ? 10_u64 : 0_u64
            let pixelsOffset     = dimensionsOffset + (v2 ? 6_u64 : 10_u64)
            if size < pixelsOffset
            {
                fail InvalidFormatError{"WPG bitmap header is truncated"}
            }

            let dimensions = start[dimensionsOffset to]
            let width      = cast(s32, Math.readLittleEndian!{u16}(dimensions, 0))
            let height     = cast(s32, Math.readLittleEndian!{u16}(dimensions, 2))
            var bits       = Math.readLittleEndian!{u16}(dimensions, 4)
            var compressed = true
            if v2
            {
                const Depths: [9] u16 = [0, 1, 2, 4, 8, 0, 0, 0, 24]
                let format = dimensions[4]
                let method = dimensions[5]
                if format >= Depths.count or not Depths[format] or method > 1
                {
                    fail UnsupportedFormatError{"unsupported WPG2 raster depth or compression"}
                }

                bits       = Depths[format]
                compressed = method == 1
            }
            else if kind == 0x14 and Math.readLittleEndian!{u16}(start, 0)
            {
                fail UnsupportedFormatError{"WPG1 bitmap transformations are unsupported"}
            }

            if bits != 1 and bits != 2 and bits != 4 and bits != 8 and bits != 24
            {
                fail UnsupportedFormatError{"unsupported WPG raster depth"}
            }

            if bits == 1 and (not v2 or (not palette.present[0] and not palette.present[1]))
            {
                palette.colors[0]  = [0_u8, 0, 0, 255]
                palette.colors[1]  = [255_u8, 255, 255, 255]
                palette.present[0] = true
                palette.present[1] = true
            }

            return {width, height, bits, version, compressed, start[pixelsOffset to], palette}
        }

        fail UnsupportedFormatError{"WPG does not contain a supported raster bitmap"}
    }
}

private impl Output
{
    #[Swag.Inline]
    mtd advance(count: u64)->[..] u8 fail
        where result from .bytes
    {
        if count > .bytes.count - .position
        {
            fail InvalidFormatError{"WPG packet exceeds the raster"}
        }

        let result = .bytes[.position to][until count]
        .position += count
        return result
    }

    mtd repeatRows(count: u64) fail
    {
        if .position < .rowBytes or .position % .rowBytes
        {
            fail InvalidFormatError{"WPG row repeat is outside a scanline boundary"}
        }

        let row    = .bytes[.position - .rowBytes to][until .rowBytes]
        let target = try .advance(count * .rowBytes)
        for i in count
        {
            Slice.copy(target[i * .rowBytes to][until .rowBytes], row)
        }
    }
}

private func unpackV1(source: [..] const u8, raster: *Output) fail
{
    var input: Cursor = {bytes: source}
    while raster.position < raster.bytes.count
    {
        let header = try input.byte()
        let count  = cast(u64, header & 127)
        if header & 128
        {
            let value = try input.byte()
            if count
            {
                Slice.fill(try raster.advance(count), value)
            }
            else
            {
                Slice.fill(try raster.advance(value), 255)
            }
        }
        else if count
        {
            let bytes = try input.take(count)
            Slice.copy(try raster.advance(count), bytes)
        }
        else
        {
            try raster.repeatRows(try input.byte())
        }
    }
}

private func repeatSample(raster: *Output, sample: [..] const u8, count: u64) fail
{
    let size   = sample.count
    let target = try raster.advance(size * count)
    if size == 1
    {
        Slice.fill(target, sample[0])
        return
    }

    for item in count
    {
        Slice.copy(target[item * size to][until size], sample)
    }
}

private func unpackV2(source: [..] const u8, raster: *Output) fail
{
    var input:   Cursor = {bytes: source}
    var pattern: [8] u8
    var sampleSize      = 1_u64
    while raster.position < raster.bytes.count
    {
        let header = try input.byte()
        switch header
        {
        case 0x7D:
            sampleSize = try input.byte()
            if not sampleSize or sampleSize > pattern.count
            {
                fail InvalidFormatError{"WPG2 sample size is outside its supported range"}
            }

            Slice.clear(pattern[0 to])

        case 0x7E:
            fail UnsupportedFormatError{"WPG2 XOR raster prediction is unsupported"}

        case 0x7F, 0xFF:
            let count = (cast(u64, try input.byte()) + 1) * sampleSize
            Slice.fill(try raster.advance(count), header & 128 ? 255_u8 : 0)

        case 0xFD:
            try repeatSample(raster, pattern[until sampleSize], cast(u64, try input.byte()) + 1)

        case 0xFE:
            var repetitions = cast(u64, try input.byte()) + 1

            // Some WPG2 writers count the previous row in the final repeat.
            let remainingRows = (raster.bytes.count - raster.position) / raster.rowBytes
            if input.at == source.count and repetitions == remainingRows + 1
            {
                repetitions -= 1
            }

            try raster.repeatRows(repetitions)

        default:
            let count = cast(u64, header & 127) + 1
            if header & 128
            {
                Slice.copy(pattern[until sampleSize], try input.take(sampleSize))
                try repeatSample(raster, pattern[until sampleSize], count)
            }
            else
            {
                let length = count * sampleSize
                let bytes  = try input.take(length)
                Slice.copy(try raster.advance(length), bytes)
            }
        }
    }
}

private func expandIndices!{BITS: u64, CHANNELS: u64}(source: [..] const u8, target: [..] u8, width: u64, palette: *const Palette) fail
{
    const Mask = (1_u32 << BITS) - 1
    for x in width
    {
        var index: u8
        #static if BITS == 8
        {
            index = source[x]
        }
        else
        {
            let offset = x * BITS
            let shift  = 8 - BITS - (offset & 7)
            index = cast(u8, (source[offset >> 3] >> shift) & Mask)
        }

        if not palette.present[index]
        {
            fail UnsupportedFormatError{"WPG raster requires a missing palette entry"}
        }

        let rgb    = palette.colors[index][to]
        let output = target[x * CHANNELS to][until CHANNELS]
        #static if CHANNELS == 4
        {
            Slice.storeAt(output, 0, Slice.loadAt!{u32}(rgb, 0))
        }
        else
        {
            Slice.storeAt(output, 0, Slice.loadAt!{u16}(rgb, 0))
            output[2] = rgb[2]
        }
    }
}

private func writeIndexedRow!{CHANNELS: u64}(source: [..] const u8, target: [..] u8, width: u64, bits: u16, palette: *const Palette) fail
{
    switch bits
    {
    case 1:  try expandIndices!{1, CHANNELS}(source, target, width, palette)
    case 2:  try expandIndices!{2, CHANNELS}(source, target, width, palette)
    case 4:  try expandIndices!{4, CHANNELS}(source, target, width, palette)
    case 8:  try expandIndices!{8, CHANNELS}(source, target, width, palette)
    default: unreachable
    }
}

// Converts the rows of `source`, from the top to the bottom, to the format of `image`.
private func writeRows(image: *Image, bitmap: *const Bitmap, source: [..] const u8, rowBytes: u64) fail
{
    let width        = cast(u64, image.width)
    let height       = cast(u64, image.height)
    let pixels       = image.pixels.toSlice()
    let targetStride = cast(u64, image.rowStride)
    for y in height
    {
        let row    = source[y * rowBytes to][until rowBytes]
        let target = pixels[(height - y - 1) * targetStride to][until targetStride]
        if bitmap.bits == 24
        {
            Slice.copy(target, row)
        }
        else if image.pixelFormat == .RGBA8
        {
            try writeIndexedRow!{4}(row, target, width, bitmap.bits, ref bitmap.palette)
        }
        else
        {
            try writeIndexedRow!{3}(row, target, width, bitmap.bits, ref bitmap.palette)
        }
    }
}

internal impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"WPG - WordPerfect Graphics", ".wpg"}

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
    {
        let bitmap   = try Bitmap.read(buffer)
        let hasAlpha = bitmap.bits != 24 and bitmap.palette.hasAlpha(bitmap.bits)
        let format: PixelFormat = hasAlpha ? .RGBA8 : .RGB8
        try options.checkImage(bitmap.width, bitmap.height, format)

        let width       = cast(u64, bitmap.width)
        let height      = cast(u64, bitmap.height)
        let rowBytes    = (width * bitmap.bits + 7) / 8
        let rasterBytes = rowBytes * height
        if not bitmap.bytes.count or (not bitmap.compressed and rasterBytes > bitmap.bytes.count)
        {
            fail InvalidFormatError{"WPG raster is truncated"}
        }

        var image = Image.describe(bitmap.width, bitmap.height, format)
        if not options.decodePixels
        {
            return image
        }

        var unpacked: Array!{u8}
        if bitmap.compressed
        {
            unpacked.resize(rasterBytes)
            var raster: Output = {unpacked.toSlice(), rowBytes, 0}
            if bitmap.version == 1
            {
                try unpackV1(bitmap.bytes, ref raster)
            }
            else
            {
                try unpackV2(bitmap.bytes, ref raster)
            }
        }

        image.allocPixels()
        if bitmap.compressed
        {
            try writeRows(ref image, ref bitmap, unpacked.toSlice(), rowBytes)
        }
        else
        {
            try writeRows(ref image, ref bitmap, bitmap.bytes, rowBytes)
        }

        return image
    }
}
