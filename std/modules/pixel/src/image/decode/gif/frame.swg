//! Format: Graphics Interchange Format (GIF87a/GIF89a) decoder component.
//! Supported: Global/local palettes, transparency, interlacing, disposal, timing, loops, and sequential animation frames.
//! Not supported: Unknown extension labels and malformed or truncated sub-block streams.
//! Role: This file reads image descriptors, palettes, and bounded frame payloads.
//
// @LICENCE: LicenseRef-Public-Domain
// @ORIGIN: gifdec, https://github.com/lecram/gifdec
// @MODIFIED: Ported and modified for Swag.
// @NOTICE: /THIRDPARTY.md#gifdec

#global #[Swag.StrictSafety]
#global namespace Gif

using Swag, Core, Core.Errors

private func buildGrayTable()->[768] u8
{
    var result: #returntype
    for index in 768
    {
        result[index] = cast(u8, index / 3)
    }

    return result
}

private const GrayTable = #run buildGrayTable()

impl IndexedFrame
{
    func interlacedLineIndex(height, encodedRow: s32)->s32
    {
        var row      = encodedRow
        var passRows = (height - 1) / 8 + 1
        if row < passRows
        {
            return row * 8
        }

        row -= passRows

        passRows = height > 4 ? (height - 5) / 8 + 1 : 0
        if row < passRows
        {
            return row * 8 + 4
        }

        row -= passRows

        passRows = height > 2 ? (height - 3) / 4 + 1 : 0
        if row < passRows
        {
            return row * 4 + 2
        }

        row -= passRows

        return row * 2 + 1
    }
}

impl Parser
{
    mtd readImage()->IndexedFrame fail
    {
        var result: #returntype
        result.x            = try .readU16()
        result.y            = try .readU16()
        result.storedWidth  = try .readU16()
        result.storedHeight = try .readU16()
        if not result.storedWidth or not result.storedHeight
        {
            fail InvalidFormatError{"GIF frame has an empty rectangle"}
        }

        // The canvas clips a frame that crosses its edges. One that lies entirely outside stays empty.
        if result.x < .width and result.y < .height
        {
            result.width  = Math.min(result.storedWidth, .width - result.x)
            result.height = Math.min(result.storedHeight, .height - result.y)
        }

        let flags = try .readU8()
        result.interlaced = (flags & 0x40) != 0
        result.palette    = .gct
        if flags & 0x80
        {
            let size = 1 << cast(s32, (flags & 0x07) + 1)
            result.palette = {size: size, colors: try .takeBytes(3_u64 * cast(u64, size))}
        }

        // The standard leaves the colors of a frame without a table to the decoder, and gray is the usual choice.
        if not result.palette.size
        {
            result.palette = {size: 256, colors: GrayTable}
        }

        result.minKeySize = try .readU8()
        if result.minKeySize < 2 or result.minKeySize > 11
        {
            fail InvalidFormatError{"GIF LZW code size is invalid"}
        }

        result.data = .stream
        let remaining = .stream.count
        try .discardSubBlocks()

        let framePixels  = cast(u64, result.storedWidth) * result.storedHeight
        let encodedBytes = remaining - .stream.count

        // Very small payloads favor reused prefixes. Near the worst LZW ratio, most codes are literals.
        // Codes wider than a color index only go through the reader that checks them.
        if result.minKeySize > 8 or encodedBytes <= framePixels * 3 / 16
        {
            result.lzwMode = .CopyPrefixes
        }
        else if encodedBytes >= framePixels + framePixels / 4
        {
            result.lzwMode = .DenseLiterals
        }

        result.control = .gce
        .hasImage      = true
        return result
    }

    // Reads the blocks up to the next frame, which is not valid after the last one.
    mtd getFrame()->struct { valid: bool, frame: IndexedFrame } fail
    {
        var result: #returntype
        .gce = {}
        var sep = try .readU8()
        while sep != ','
        {
            if sep == ';'
            {
                return result
            }

            if sep != '!'
            {
                // Bytes that are not a block end the animation, and the earlier frames remain usable.
                if .hasImage
                {
                    return result
                }

                fail InvalidFormatError{"invalid format"}
            }

            try .readExt()
            sep = try .readU8()
        }

        result.frame = try .readImage()
        result.valid = true
        return result
    }
}
