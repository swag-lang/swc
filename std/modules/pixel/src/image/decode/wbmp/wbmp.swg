#global #[Swag.StrictSafety]

//! Format: WAP Wireless Bitmap.
//! Supported: Type 0 uncompressed monochrome images with byte-aligned rows.
//! Role: Validates the header and expands packed pixels into Gray8 storage.
//

#global namespace Wbmp
#global private

using Core, Core.Errors, Swag

internal struct Decoder {}

func readInteger(stream: *ByteStream)->u32 fail
{
    var value: u64
    for index in 5
    {
        let next = try stream.readNative!{u8}()
        if not index and next == 0x80
        {
            fail InvalidFormatError{"WBMP integer has a redundant leading byte"}
        }

        value = (value << 7) | (next & 0x7F)
        if not (next & 0x80)
        {
            if value > U32.Max
            {
                fail InvalidFormatError{"WBMP integer exceeds 32 bits"}
            }

            return cast(u32, value)
        }
    }

    fail InvalidFormatError{"WBMP integer is too long"}
}

func expandBitGroups()->[256] [8] u8
{
    var result: #returntype
    for byte in 256
    {
        for column in 8
        {
            result[byte][column] = (byte & (0x80 >> column)) != 0 ? 255 : 0
        }
    }

    return result
}

const GrayPixels = #run expandBitGroups()

impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"WBMP - Wireless Bitmap", ".wbmp;.wbm"}

    mtd impl decode(bytes: [..] const u8, options: DecodeOptions)->Image fail
    {
        var stream     = ByteStream.openRead(bytes)
        let bitmapType = try readInteger(ref stream)
        let flags      = try stream.readNative!{u8}()
        if bitmapType or flags
        {
            fail UnsupportedFormatError{"WBMP requires a type 0 bitmap without header extensions"}
        }

        let width  = try readInteger(ref stream)
        let height = try readInteger(ref stream)
        if width > S32.Max or height > S32.Max
        {
            fail UnsupportedFormatError{"WBMP dimensions exceed the image limits"}
        }

        try options.checkImage(cast(s32, width), cast(s32, height), .Gray8)
        let fullBytes = width / 8
        let tail      = width % 8
        let rowBytes  = fullBytes + (tail != 0 ? 1 : 0)
        let raster    = stream.remainingBytes()
        if cast(u64, rowBytes) * height > raster.count
        {
            fail InvalidFormatError{"WBMP pixel data is truncated"}
        }

        var result: #returntype
        result.init(cast(s32, width), cast(s32, height), .Gray8)
        if not options.decodePixels
        {
            return result
        }

        result.allocPixels()
        for row in height
        {
            let source = raster[cast(u64, row) * rowBytes until cast(u64, row + 1) * rowBytes]
            let start  = cast(u64, (height - row - 1)) * width
            let target = result.pixels.toSlice()[start until start + width]
            for index in fullBytes
            {
                Slice.copy(target[index * 8 until index * 8 + 8], GrayPixels[source[index]])
            }

            if tail
            {
                Slice.copy(target[fullBytes * 8 to], GrayPixels[source[fullBytes]][until tail])
            }
        }

        return result
    }
}
