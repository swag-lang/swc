#global #[Swag.StrictSafety]

using Core

internal const GrayRedWeight   = 54_u32
internal const GrayGreenWeight = 183_u32
internal const GrayBlueWeight  = 19_u32

private const GrayChannel0_32 = [0_u8, 4, 8, 12, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128]
private const GrayChannel1_32 = [1_u8, 5, 9, 13, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128]
private const GrayChannel2_32 = [2_u8, 6, 10, 14, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128]
private const GrayOutput32    = [0_u8, 0, 0, 128, 1, 1, 1, 128, 2, 2, 2, 128, 3, 3, 3, 128]
private const GrayChannel0_24 = [0_u8, 3, 6, 9, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128]
private const GrayChannel1_24 = [1_u8, 4, 7, 10, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128]
private const GrayChannel2_24 = [2_u8, 5, 8, 11, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128]
private const GrayOutput24    = [0_u8, 0, 0, 1, 1, 1, 2, 2, 2, 3, 3, 3, 128, 128, 128, 128]

public impl Image
{
    // Blends the color channels toward their luminance.
    //
    // `factor` is clamped to [0, 1], from the original image at zero to full grayscale at one.
    mtd grayscale(factor: f32 = 1)
        where lends me
    {
        if not .pixelFormat.isPacked()
        {
            return
        }

        let blendFactor = Math.saturate(factor)
        if blendFactor == 0
        {
            return
        }

        if .pixelFormat.isGrayscale() or .pixelFormat.bitDepth() != 8 or .alphaMode == .Premultiplied
        {
            var context = blendFactor
            .transformLogicalPixels(ref context)
            {
                let blend = deref cast(*const f32, unwrap userData)
                deref value = blendLogicalGrayscale(deref value, blend)
            }

            return
        }

        if blendFactor == 1
        {
            let image = .geometry()
            let rows  = .storedRows()
            parallel for |const image, rows| row in rows.count()
            {
                let rowPixels = rows[row]
                let blueFirst = image.pixelFormat == .BGR8 or image.pixelFormat == .BGRA8
                let weight0   = blueFirst ? cast(u16, GrayBlueWeight) : cast(u16, GrayRedWeight)
                let weight2   = blueFirst ? cast(u16, GrayRedWeight) : cast(u16, GrayBlueWeight)
                let weights0  = Math.Simd.splat(weight0)
                let weights1  = Math.Simd.splat(cast(u16, GrayGreenWeight))
                let weights2  = Math.Simd.splat(weight2)
                let zeros     = Math.Simd.splat(0_s16)
                var x         = 0

                if image.bytesPerPixel == 4
                {
                    let shuffle0  = cast(Math.Simd.U8x16, GrayChannel0_32)
                    let shuffle1  = cast(Math.Simd.U8x16, GrayChannel1_32)
                    let shuffle2  = cast(Math.Simd.U8x16, GrayChannel2_32)
                    let output    = cast(Math.Simd.U8x16, GrayOutput32)
                    let alphaMask = cast(Math.Simd.U8x16, [0_u8, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0, 255])
                    while image.width - x >= 4
                    {
                        let block    = rowPixels[cast(u64, x) * 4 to][until 16]
                        let pixels   = Slice.loadAt!{Math.Simd.U8x16}(block, 0)
                        let channel0 = Math.Simd.widenLow(Math.Simd.shuffle(pixels, shuffle0))
                        let channel1 = Math.Simd.widenLow(Math.Simd.shuffle(pixels, shuffle1))
                        let channel2 = Math.Simd.widenLow(Math.Simd.shuffle(pixels, shuffle2))
                        let weighted = channel0 * weights0 + channel1 * weights1 + channel2 * weights2
                        let gray16   = weighted >> 8
                        let gray8    = Math.Simd.packUnsigned(cast #bit(Math.Simd.S16x8, gray16), zeros)
                        let result   = Math.Simd.shuffle(gray8, output)
                        Slice.storeAt(block, 0, result | (pixels & alphaMask))
                        x += 4
                    }
                }
                else
                {
                    let shuffle0 = cast(Math.Simd.U8x16, GrayChannel0_24)
                    let shuffle1 = cast(Math.Simd.U8x16, GrayChannel1_24)
                    let shuffle2 = cast(Math.Simd.U8x16, GrayChannel2_24)
                    let output   = cast(Math.Simd.U8x16, GrayOutput24)
                    while image.width - x >= 6
                    {
                        let block    = rowPixels[cast(u64, x) * 3 to][until 16]
                        let pixels   = Slice.loadAt!{Math.Simd.U8x16}(block, 0)
                        let channel0 = Math.Simd.widenLow(Math.Simd.shuffle(pixels, shuffle0))
                        let channel1 = Math.Simd.widenLow(Math.Simd.shuffle(pixels, shuffle1))
                        let channel2 = Math.Simd.widenLow(Math.Simd.shuffle(pixels, shuffle2))
                        let weighted = channel0 * weights0 + channel1 * weights1 + channel2 * weights2
                        let gray16   = weighted >> 8
                        let gray8    = Math.Simd.packUnsigned(cast #bit(Math.Simd.S16x8, gray16), zeros)
                        let result   = Math.Simd.shuffle(gray8, output)
                        Image.storeLow12(block[until 12], result)
                        x += 4
                    }
                }

                while x < image.width
                {
                    let pixel    = rowPixels[cast(u64, x) * image.bytesPerPixel to][until image.bytesPerPixel]
                    let weighted = cast(s32, pixel[0]) * cast(s32, weight0) + cast(s32, pixel[1]) * cast(s32, GrayGreenWeight) +
                                   cast(s32, pixel[2]) * cast(s32, weight2)
                    let gray = cast(u8, ((weighted >> 8) & 0xFF))
                    pixel[0] = gray
                    pixel[1] = gray
                    pixel[2] = gray
                    x        += 1
                }
            }

            return
        }

        var context = blendFactor
        .transformPixels(ref context)
        {
            let blueFirst = layout.pixelFormat == .BGR8 or layout.pixelFormat == .BGRA8
            let blend     = deref cast(*const f32, unwrap userData)
            let weight0   = blueFirst ? cast(s32, GrayBlueWeight) : cast(s32, GrayRedWeight)
            let weight2   = blueFirst ? cast(s32, GrayRedWeight) : cast(s32, GrayBlueWeight)
            let weighted  = cast(s32, pix[0]) * weight0 + cast(s32, pix[1]) * cast(s32, GrayGreenWeight) +
                            cast(s32, pix[2]) * weight2
            let gray      = cast(u8, weighted >> 8)
            pix[0] = blendPackedGray(pix[0], gray, blend)
            pix[1] = blendPackedGray(pix[1], gray, blend)
            pix[2] = blendPackedGray(pix[2], gray, blend)
        }
    }
}


#[Swag.Inline]
internal func logicalGrayscaleLuminance(red, green, blue: f32)->f32
    => red * 0.2126 + green * 0.7152 + blue * 0.0722

#[Swag.Inline]
private func grayscaleLerp!{Signed: bool}(sample, gray, amount: f32)->f32
{
    #static if Signed and #arch == Swag.TargetArch.SpirV
    {
        // For finite inputs of opposite sign the native lerp uses two weighted products.
        if (sample < 0 and gray > 0) or (sample > 0 and gray < 0)
        {
            return (1.0_f32 - amount) * sample + amount * gray
        }
    }

    return Math.lerp(sample, gray, amount)
}

#[Swag.Inline]
internal func blendLogicalGrayscale!{Signed: bool = false}(value: PixelValue, amount: f32)->PixelValue
{
    let gray = logicalGrayscaleLuminance(value.r, value.g, value.b)
    // The full blend keeps the endpoint exact even when shader lerp lowers
    // to the interior formula.
    if amount == 1
    {
        return {gray, gray, gray, value.a}
    }

    return {grayscaleLerp!{Signed}(value.r, gray, amount), grayscaleLerp!{Signed}(value.g, gray, amount),
            grayscaleLerp!{Signed}(value.b, gray, amount), value.a}
}

internal func blendPackedGray(sample, gray: u8, amount: f32)->u8
{
    return cast(u8, Math.lerp(cast(f32, sample), cast(f32, gray), amount))
}
