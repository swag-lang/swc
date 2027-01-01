#global internal

using Core, Core.Math

// Color images stored as floating point cook to BC6H blocks: 8-bit channels would clip their
// radiance above one. The levels stay in RGBAF16 while they are filtered.

// Returns whether `format` stores floating point samples.
func holdsFloats(format: Pixel.PixelFormat)->bool
{
    switch format
    {
    case .GrayF16, .GrayAlphaF16, .GrayF32, .GrayAlphaF32, .RGBF16, .RGBAF16, .RGBF32, .RGBAF32: return true
    default: return false
    }
}

// Returns whether every texel of `image`, in RGBAF16, has an alpha of one, which BC6H assumes.
func opaqueHalves(image: *const Pixel.Image)->bool
{
    let bytes = cast([..] const u8, image.pixels.toSlice())
    for pixel in cast(u64, image.width) * cast(u64, image.height)
    {
        if Slice.loadAt!{u16}(bytes, pixel * 8 + 6) != 0x3C00
        {
            return false
        }
    }

    return true
}

// Returns the BC6H format that holds `image`, in RGBAF16: signed as soon as a color is negative.
func hdrBlockFormatOf(image: *const Pixel.Image)->TextureFormat
{
    let bytes = cast([..] const u8, image.pixels.toSlice())
    for pixel in cast(u64, image.width) * cast(u64, image.height)
    {
        for channel in 3_u64
        {
            let bits = Slice.loadAt!{u16}(bytes, pixel * 8 + channel * 2)

            // Negative zeros and NaNs hold no negative color.
            if bits > 0x8000 and bits <= 0xFC00
            {
                return .Bc6hSfloat
            }
        }
    }

    return .Bc6hUfloat
}

// Returns half the size of an RGBAF16 image, at least one texel, each box covering its full
// normalized area. NaNs read as zero and infinities as the largest half, as the encoder reads them.
func halveHdr(image: *const Pixel.Image)->Pixel.Image
{
    let width   = cast(u64, image.width)
    let height  = cast(u64, image.height)
    let targetW = Math.max(width >> 1, 1)
    let targetH = Math.max(height >> 1, 1)
    var result  = Pixel.Image.create(cast(s32, targetW), cast(s32, targetH), .RGBAF16)
    let rows    = Swag.partsOf(result.pixels.toSlice(), targetW * 8)
    let source  = cast([..] const u8, image.pixels.toSlice())
    parallel for |const rows, source, width, height, targetW, targetH| y in rows.count()
    {
        // Overlaps are counted in integer units: a box has `width * height` units of area.
        let line   = rows[y]
        let top    = y * height
        let bottom = top + height
        for x in targetW
        {
            let left  = x * width
            let right = left + width
            var sum: [4] f64
            for row in top / targetH until (bottom + targetH - 1) / targetH
            {
                let dy = Math.min(bottom, (row + 1) * targetH) - Math.max(top, row * targetH)
                for column in left / targetW until (right + targetW - 1) / targetW
                {
                    let weight = cast(f64, dy * (Math.min(right, (column + 1) * targetW) - Math.max(left, column * targetW)))
                    let at     = (row * width + column) * 8
                    for channel in 4_u64
                    {
                        var value = Gpu.halfToFloat(Slice.loadAt!{u16}(source, at + channel * 2))
                        if Math.isNaN(value)
                        {
                            value = 0
                        }

                        sum[channel] += cast(f64, Math.clamp(value, -65504, 65504)) * weight
                    }
                }
            }

            for channel in 4_u64
            {
                Slice.storeAt(line, cast(u64, x) * 8 + channel * 2, Gpu.CpuTexel.floatToHalf(cast(f32, sum[channel] / cast(f64, width * height))))
            }
        }
    }

    return result
}
