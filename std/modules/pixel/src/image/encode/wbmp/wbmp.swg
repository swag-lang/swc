//! Format: WAP Wireless Bitmap encoder.
//! Supported: Type 0 monochrome output from Gray8 images.
//! Role: Writes the WBMP header and row-aligned packed pixels.
//
#global #[Swag.StrictSafety]
#global namespace Wbmp

using Core, Core.Errors

internal struct Encoder {}

private func integerSize(value: u32)->u64
{
    var remaining = value
    var result    = 1_u64
    while remaining >= 0x80
    {
        remaining >>= 7
        result    += 1
    }

    return result
}

private func writeInteger(result: *ConcatBuffer, value: u32)
{
    var groups: [5] u8
    var count     = 0_u32
    var remaining = value
    while true
    {
        groups[count] = cast(u8, remaining & 0x7F)
        count         += 1
        remaining     >>= 7
        if not remaining
        {
            break
        }
    }

    for index in count
    {
        var groupValue = groups[count - index - 1]
        if index + 1 < count
        {
            groupValue |= 0x80
        }

        result.addStruct(groupValue)
    }
}

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat => {"WBMP - Wireless Bitmap", ".wbmp;.wbm"}

    mtd impl encode(result: *ConcatBuffer, image: Image, options: maybe any) fail
        where ends result.firstBucket
    {
        if options
        {
            fail BadParameterError{"WBMP encoder does not take options"}
        }

        if image.width <= 0 or
           image.height <= 0 or
           not image.pixels.buffer or
           image.rowStride < image.width or
           image.pixels.count < image.byteCount
        {
            fail InvalidFormatError{"WBMP encoding requires a valid Gray8 image"}
        }

        if image.pixelFormat != .Gray8
        {
            fail UnsupportedFormatError{"WBMP encoding accepts only Gray8 images"}
        }

        let width       = cast(u32, image.width)
        let height      = cast(u32, image.height)
        let rowBytes    = (cast(u64, width) + 7) / 8
        let rasterBytes = rowBytes * height
        let headerBytes = 2 + integerSize(width) + integerSize(height)
        result.grow(headerBytes + rasterBytes)

        result.addStruct(0_u8)     // Type 0.
        result.addStruct(0_u8)     // No fixed header extensions.
        writeInteger(result, width)
        writeInteger(result, height)

        let output = result.reserveInPlace(rasterBytes)
        Slice.clear(output)
        let source = image.pixels.toSlice()
        for y in height
        {
            let src = source[cast(u64, height - y - 1) * cast(u64, image.rowStride) to]
            let dst = output[cast(u64, y) * rowBytes until cast(u64, y + 1) * rowBytes]
            for x in width
            {
                // In type 0, a set bit represents white and a clear bit represents black.
                if src[x] >= 128
                {
                    dst[x / 8] |= 0x80_u8 >> (x & 7)
                }
            }
        }
    }
}
