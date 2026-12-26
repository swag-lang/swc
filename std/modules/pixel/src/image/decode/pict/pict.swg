//! Format: Macintosh QuickDraw PICT version 2 raster decoder.
//! Supported: A full-frame RGB or RGBA DirectBitsRect with component PackBits.
//! Role: Reads the picture frame and combines its planar raster into packed pixels.
//
#global namespace Pict

using Core, Core.Errors, Core.Math

private const FileHeaderSize = 512_u64
private const PixMapSize     = 68_u64

internal struct Decoder {}

private struct Rect
{
    top, left, bottom, right: s32
}

private struct Cursor
{
    bytes: [..] const u8
    at:    u64
}

private struct Raster
{
    width, height: s32
    channels:      u64
    prefixBytes:   u64
    rowsOffset:    u64
}

private func readCoordinate(source: [*] const u8)->s32 => cast(s32, cast #bit(s16, Math.readBigEndian!{u16}(source)))

private impl Rect
{
    func read(source: [*] const u8)->Rect
    {
        return {readCoordinate(source), readCoordinate(source + 2), readCoordinate(source + 4), readCoordinate(source + 6)}
    }

    mtd const matches(other: Rect)->bool
    {
        return .top == other.top and
               .left == other.left and
               .bottom == other.bottom and
               .right == other.right
    }

    mtd const covers(other: Rect)->bool
    {
        return .top <= other.top and
               .left <= other.left and
               .bottom >= other.bottom and
               .right >= other.right
    }
}

private impl Cursor
{
    mtd take(count: u64)->[*] const u8 fail
    {
        if count > .bytes.count - .at
        {
            fail InvalidFormatError{"PICT data ends inside a picture record"}
        }

        let result = .bytes.buffer + .at
        .at += count
        return result
    }

    mtd readWord()->u16 fail => Math.readBigEndian!{u16}(try .take(2))

    mtd alignWord() fail
    {
        discard try .take(.at & 1)
    }

    mtd takeRow(prefixBytes: u64)->[..] const u8 fail
    {
        let prefix = try .take(prefixBytes)
        let size   = prefixBytes == 1 ? cast(u64, prefix[0]) : cast(u64, Math.readBigEndian!{u16}(prefix))
        if not size
        {
            fail InvalidFormatError{"PICT PackBits row is empty"}
        }

        return Swag.makeSlice(try .take(size), size)
    }
}

private func hasVersion2(bytes: [..] const u8, offset: u64)->bool
{
    return bytes.count >= offset + 14 and
           Math.readBigEndian!{u16}(bytes.buffer + offset + 10) == 0x0011 and
           Math.readBigEndian!{u16}(bytes.buffer + offset + 12) == 0x02FF
}

private func hasCompleteRaster(bytes: [..] const u8, offset: u64, height: s32, prefixBytes: u64)->bool
{
    var pos = offset
    for height
    {
        if prefixBytes > bytes.count - pos
        {
            return false
        }

        let prefix = bytes.buffer + pos
        let size   = prefixBytes == 1 ? cast(u64, prefix[0]) : cast(u64, Math.readBigEndian!{u16}(prefix))
        pos += prefixBytes
        if not size or size > bytes.count - pos
        {
            return false
        }

        pos += size
    }

    pos += pos & 1
    return pos <= bytes.count and
           bytes.count - pos >= 2 and
           Math.readBigEndian!{u16}(bytes.buffer + pos) == 0x00FF
}

private impl Raster
{
    func read(buffer: [..] const u8)->Raster fail
    {
        var cursor: Cursor = {bytes: buffer}
        if not hasVersion2(buffer, 0)
        {
            if not hasVersion2(buffer, FileHeaderSize)
            {
                fail UnsupportedFormatError{"PICT data does not contain a version 2 picture"}
            }

            cursor.at = FileHeaderSize
        }

        let picture = try cursor.take(14)
        let frame   = Rect.read(picture + 2)
        let width   = frame.right - frame.left
        let height  = frame.bottom - frame.top
        if width <= 0 or height <= 0
        {
            fail InvalidFormatError{"PICT picture frame is empty"}
        }

        while true
        {
            try cursor.alignWord()
            let opcode = try cursor.readWord()
            if opcode == 0x009A
            {
                break
            }

            switch opcode
            {
            case 0x0000:
                continue

            case 0x0001:
                if (try cursor.readWord()) != 10 or not Rect.read(try cursor.take(8)).covers(frame)
                {
                    fail UnsupportedFormatError{"PICT requires a rectangular clip that covers the frame"}
                }

            case 0x0C00:
                discard try cursor.take(24)

            case 0x00A0:
                discard try cursor.take(2)

            case 0x00A1:
                discard try cursor.take(2)
                let size = try cursor.readWord()
                discard try cursor.take(size)

            default:
                fail UnsupportedFormatError{"PICT picture uses an unsupported drawing command"}
            }
        }

        let pixmap   = try cursor.take(PixMapSize)
        let rowBytes = Math.readBigEndian!{u16}(pixmap + 4)
        let bounds   = Rect.read(pixmap + 6)
        let channels = cast(u64, Math.readBigEndian!{u16}(pixmap + 34))
        let mode     = Math.readBigEndian!{u16}(pixmap + 66)
        if (rowBytes & 0xC000) != 0x8000 or
           Math.readBigEndian!{u16}(pixmap + 16) != 4 or
           Math.readBigEndian!{u16}(pixmap + 30) != 16 or
           Math.readBigEndian!{u16}(pixmap + 32) != 32 or
           (channels != 3 and channels != 4) or
           Math.readBigEndian!{u16}(pixmap + 36) != 8
        {
            fail UnsupportedFormatError{"PICT raster requires an 8-bit RGB or RGBA component PackBits pixmap"}
        }

        if bounds.right - bounds.left != width or
           bounds.bottom - bounds.top != height or
           not Rect.read(pixmap + 50).matches(bounds) or
           not Rect.read(pixmap + 58).matches(frame) or
           (mode != 0 and mode != 64)
        {
            fail UnsupportedFormatError{"PICT raster must replace the entire picture frame without scaling"}
        }

        let stride      = cast(u64, rowBytes & 0x3FFF)
        let planarBytes = cast(u64, width) * channels
        if stride < cast(u64, width) * 4 or planarBytes < 8
        {
            fail UnsupportedFormatError{"PICT raster has an unsupported row stride"}
        }

        var prefixBytes = stride > 250 ? 2_u64 : 1_u64

        // Some writers size the prefix from the stored RGB component bytes instead of rowBytes.
        if prefixBytes == 2 and
           planarBytes <= 250 and
           not hasCompleteRaster(buffer, cursor.at, height, 2) and
           hasCompleteRaster(buffer, cursor.at, height, 1)
        {
            prefixBytes = 1
        }

        if cast(u64, height) > (buffer.count - cursor.at) / (prefixBytes + 1)
        {
            fail InvalidFormatError{"PICT data is too short for the raster rows"}
        }

        return {width, height, channels, prefixBytes, cursor.at}
    }
}

private func writeRow!{HAS_ALPHA: bool}(source: [*] const u8, target: [*] u8, width: u64)
{
    const Channels = HAS_ALPHA ? 4_u64 : 3_u64
    let red   = source + (HAS_ALPHA ? width : 0)
    let green = red + width
    let blue  = green + width
    var x: u64
    while width - x >= 16
    {
        let output = target + x * Channels
        let r      = Simd.load(red + x)
        let g      = Simd.load(green + x)
        let b      = Simd.load(blue + x)
        #static if HAS_ALPHA
        {
            PackedPixel.storeQuads16(Swag.makeSlice(output, 64), r, g, b, Simd.load(source + x))
        }
        else
        {
            PackedPixel.storeTriplets16(Swag.makeSlice(output, 48), r, g, b)
        }

        x += 16
    }

    for pixel in x until width
    {
        let output = target + pixel * Channels
        output[0] = red[pixel]
        output[1] = green[pixel]
        output[2] = blue[pixel]
        #static if HAS_ALPHA
        {
            output[3] = source[pixel]
        }
    }
}

internal impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"PICT - Macintosh QuickDraw", ".pict;.pct"}

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
    {
        let raster   = try Raster.read(buffer)
        let hasAlpha = raster.channels == 4
        let format: PixelFormat = hasAlpha ? .RGBA8 : .RGB8
        try options.checkImage(raster.width, raster.height, format)

        var image = Image.describe(raster.width, raster.height, format)
        if not options.decodePixels
        {
            return image
        }

        image.allocPixels()
        let width    = cast(u64, raster.width)
        let rowBytes = cast(u64, image.rowStride)
        var row: Array!{u8}
        row.grow(rowBytes)
        let planar         = row.storage()
        var cursor: Cursor = {buffer, raster.rowsOffset}
        for y in raster.height
        {
            let data = try cursor.takeRow(raster.prefixBytes)
            try PackedPixel.decodePackBits(Swag.makeSlice(planar, rowBytes), data)
            let target = image.pixels.storage() + cast(u64, raster.height - y - 1) * rowBytes
            if hasAlpha
            {
                writeRow!{true}(planar, target, width)
            }
            else
            {
                writeRow!{false}(planar, target, width)
            }
        }

        try cursor.alignWord()
        if (try cursor.readWord()) != 0x00FF
        {
            fail UnsupportedFormatError{"PICT picture contains drawing commands after its raster"}
        }

        return image
    }
}
