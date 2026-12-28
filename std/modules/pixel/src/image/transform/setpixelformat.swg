#global #[Swag.StrictSafety]

using Core

private const DropKeep   = [0_u8, 1, 2, 4, 5, 6, 8, 9, 10, 12, 13, 14, 128, 128, 128, 128]
private const DropSwap   = [2_u8, 1, 0, 6, 5, 4, 10, 9, 8, 14, 13, 12, 128, 128, 128, 128]
private const ExpandKeep = [0_u8, 1, 2, 128, 3, 4, 5, 128, 6, 7, 8, 128, 9, 10, 11, 128]
private const ExpandSwap = [2_u8, 1, 0, 128, 5, 4, 3, 128, 8, 7, 6, 128, 11, 10, 9, 128]

internal func expandRgb8Alpha(source: [..] const u8, target: [..] u8, count: u64, swapColors: bool)
{
    using Math.Simd
    let channels = swapColors ? cast(U8x16, ExpandSwap) : cast(U8x16, ExpandKeep)
    const Opaque = splat(0xFF000000_u32)
    var x: u64
    while count - x >= 6
    {
        let words = cast #bit(U32x4, shuffle(Slice.loadAt!{U8x16}(source, x * 3), channels))
        Slice.storeAt(target, x * 4, words | Opaque)
        x += 4
    }

    let first = swapColors ? 2 : 0
    let last  = 2 - first
    for i in x until count
    {
        let pixel = source[i * 3 to][until 3]
        Slice.storeAt(target,
                      i * 4,
                      0xFF000000_u32 | cast(u32, pixel[first]) |
                      (cast(u32, pixel[1]) << 8) | (cast(u32, pixel[last]) << 16))
    }
}

internal func expandRgb16Alpha!{HALF: bool}(source: [..] const u8, target: [..] u8, count: u64)
{
    using Math.Simd
    const Alpha  = HALF ? 0x3C00_u16 : 0xFFFF_u16
    const Expand = cast(U8x16, [0_u8, 1, 2, 3, 4, 5, 128, 128, 6, 7, 8, 9, 10, 11, 128, 128])
    const Opaque = cast(U16x8, [0_u16, 0, 0, Alpha, 0, 0, 0, Alpha])
    var x = 0_u64
    while count - x >= 3
    {
        var block = cast #bit(U16x8, shuffle(Slice.loadAt!{U8x16}(source, x * 6), Expand))
        #static if HALF
        {
            // The generic HALF round-trip canonicalizes NaNs and preserves their sign.
            let nan = (block & 0x7FFF_u16) > splat(0x7C00_u16)
            block = select(nan, (block & 0x8000_u16) | 0x7E00_u16, block)
        }

        Slice.storeAt(target, x * 8, block | Opaque)
        x += 2
    }

    for i in x until count
    {
        let output = target[i * 8 to][until 8]
        for channel in 3_u64
        {
            var value = Slice.loadAt!{u16}(source, i * 6 + channel * 2)
            #static if HALF
            {
                value = (value & 0x7FFF) > 0x7C00 ? ((value & 0x8000) | 0x7E00) : value
            }

            Slice.storeAt(output, channel * 2, value)
        }

        Slice.storeAt(output, 6, Alpha)
    }
}

internal func expandRgb32Alpha(source: [..] const u8, target: [..] u8, count: u64)
{
    using Math.Simd
    const Color  = cast(U32x4, [0xFFFF_FFFF_u32, 0xFFFF_FFFF, 0xFFFF_FFFF, 0])
    const Opaque = cast(U32x4, [0_u32, 0, 0, 0x3F80_0000])
    var x = 0_u64
    while count - x >= 2
    {
        Slice.storeAt(target, x * 16, (Slice.loadAt!{U32x4}(source, x * 12) & Color) | Opaque)
        x += 1
    }

    for i in x until count
    {
        let output = target[i * 16 to][until 16]
        Slice.copy(output[until 12], source[i * 12 to][until 12])
        Slice.storeAt(output, 12, 0x3F80_0000_u32)
    }
}

impl Image
{
    internal mtd const convertedAlphaAssociation(format: PixelFormat)->AlphaMode
    {
        return format.hasAlpha() and .pixelFormat.hasAlpha() ? .alphaMode : AlphaMode.Straight
    }

    // Without `keepSamples`, integer samples made from linear light are encoded as sRGB.
    mtd const doChangePf(dstImage: *Image, keepSamples = false)
        where lends dstImage
    {
        let encodes = .colorEncoding == .Linear and not dstImage.pixelFormat.isFloat()
        dstImage.colorEncoding = not encodes ? .colorEncoding : keepSamples ? .Unspecified : .Srgb
        let format = .pixelFormat
        if (format == .RGB16 and dstImage.pixelFormat == .RGBA16) or
           (format == .RGBF16 and dstImage.pixelFormat == .RGBAF16) or
           (format == .RGBF32 and dstImage.pixelFormat == .RGBAF32)
        {
            let src: *const Image = me
            let rows = dstImage.storedRows()
            parallel for |src, rows, format| row in rows.count()
            {
                let input  = src.pixels.toSlice()[row * cast(u64, src.rowStride) to][until src.rowStride]
                let output = rows[row]
                let width  = cast(u64, src.width)
                switch format
                {
                case .RGB16:  expandRgb16Alpha!{false}(input, output, width)
                case .RGBF16: expandRgb16Alpha!{true}(input, output, width)
                case .RGBF32: expandRgb32Alpha(input, output, width)
                default:      unreachable
                }
            }

            return
        }

        let srcLegacy = .pixelFormat == .BGR8 or
                        .pixelFormat == .BGRA8 or
                        .pixelFormat == .RGB8 or
                        .pixelFormat == .RGBA8
        let dstLegacy = dstImage.pixelFormat == .BGR8 or
                        dstImage.pixelFormat == .BGRA8 or
                        dstImage.pixelFormat == .RGB8 or
                        dstImage.pixelFormat == .RGBA8
        if not srcLegacy or not dstLegacy or .alphaMode != dstImage.alphaMode
        {
            let src: *const Image = me
            let dst               = dstImage.geometry()
            let rows              = dstImage.storedRows()
            let encodesLight      = encodes and not keepSamples
            parallel for |src, const dst, rows, encodesLight| row in rows.count()
            {
                let from    = src.pixelFormat
                let into    = dst.pixelFormat
                let isLight = encodesLight
                let size    = cast(u64, src.bytesPerPixel)
                let source  = src.pixels.toSlice()[row * cast(u64, src.rowStride) to]
                let start   = rows[row]
                for column in cast(u64, src.width)
                {
                    var value = readLogicalPixelValue(source[column * size to][until size], from, src.alphaMode)
                    if isLight
                    {
                        value = encodeLight(value, into)
                    }

                    writeLogicalPixelValue(start[column * dst.bytesPerPixel to][until dst.bytesPerPixel], into, dst.alphaMode, value)
                }
            }

            return
        }

        let src: *const Image = me
        let dst  = dstImage.geometry()
        let rows = dstImage.storedRows()
        parallel for |src, const dst, rows| row in rows.count()
        {
            let width        = cast(u64, src.width)
            let srcRow       = src.pixels.toSlice()[row * cast(u64, src.rowStride) to][until src.rowStride]
            let dstRow       = rows[row]
            let srcBlueFirst = src.pixelFormat == .BGR8 or src.pixelFormat == .BGRA8
            let dstBlueFirst = dst.pixelFormat == .BGR8 or dst.pixelFormat == .BGRA8
            let swapColors   = srcBlueFirst != dstBlueFirst
            var x: u64

            if src.bytesPerPixel == 4 and dst.bytesPerPixel == 4
            {
                PackedPixel.swapRedBlue32(srcRow, dstRow)
                x = width
            }
            else if src.bytesPerPixel == 4
            {
                let shuffle = swapColors ? cast(Math.Simd.U8x16, DropSwap) : cast(Math.Simd.U8x16, DropKeep)
                while width - x >= 4
                {
                    Image.storeLow12(dstRow[x * 3 to], Math.Simd.shuffle(Slice.loadAt!{Math.Simd.U8x16}(srcRow, x * 4), shuffle))
                    x += 4
                }
            }
            else if dst.bytesPerPixel == 4
            {
                expandRgb8Alpha(srcRow, dstRow, width, swapColors)
                x = width
            }
            else
            {
                PackedPixel.swapRedBlue24(srcRow, dstRow)
                x = width
            }

            while x < width
            {
                let source = srcRow[x * src.bytesPerPixel to][until src.bytesPerPixel]
                let target = dstRow[x * dst.bytesPerPixel to][until dst.bytesPerPixel]
                let red    = srcBlueFirst ? source[2] : source[0]
                let green  = source[1]
                let blue   = srcBlueFirst ? source[0] : source[2]
                if dstBlueFirst
                {
                    target[0] = blue
                    target[1] = green
                    target[2] = red
                }
                else
                {
                    target[0] = red
                    target[1] = green
                    target[2] = blue
                }

                if dst.bytesPerPixel == 4
                {
                    target[3] = src.bytesPerPixel == 4 ? source[3] : 255
                }

                x += 1
            }
        }
    }

    // Writes converted pixels into another allocated image of the same dimensions.
    internal mtd const writeConvertedPixels(target: *Image)
        where lends target
    {
        if .pixelFormat == target.pixelFormat and .alphaMode == target.alphaMode
        {
            Slice.copy(target.pixels.toSlice()[until .byteCount], .pixels.toSlice()[until .byteCount])
            target.colorEncoding = .colorEncoding
        }
        else
        {
            .doChangePf(target)
        }
    }

    // Converts the image in place to another packed pixel representation.
    //
    // Integer destinations clamp and quantize, grayscale destinations use luminance,
    // adding alpha creates opaque samples, and removing alpha discards it. Alpha
    // association is retained whenever both formats store alpha.
    //
    // An image of [[Pixel.ColorEncoding.Linear]] samples keeps them in a floating-point destination.
    // An integer destination holds display values: light is clipped at one, without tone mapping, and
    // encoded as [[Pixel.ColorEncoding.Srgb]].
    public mtd convertTo(newPf: PixelFormat)
        where ends .pixels
        where ends .workingBuffer
    {
        Swag.assert(.pixels.buffer != null)

        if newPf == .pixelFormat
        {
            return
        }

        let targetAlphaMode = .convertedAlphaAssociation(newPf)
        var result = .takeWorkingImage(.width, .height, newPf, targetAlphaMode)
        .doChangePf(ref result)
        .applyWorkingImage(ref result)
    }

    // Returns a copy converted to another packed pixel representation.
    //
    // Conversion semantics match [[Pixel.Image.convertTo]], and opaque image metadata is copied.
    public mtd const convertedTo(newPf: PixelFormat)->Image
    {
        Swag.assert(.pixels.buffer != null)

        if newPf == .pixelFormat
        {
            return me
        }

        let targetAlphaMode     = .convertedAlphaAssociation(newPf)
        var result: #returntype = create(.width, .height, newPf, alphaMode: targetAlphaMode)
        .doChangePf(ref result)
        result.metadata = .metadata
        return result
    }

    // Returns a copy in another packed pixel representation that holds the same sample values.
    //
    // Unlike [[Pixel.Image.convertedTo]], linear light stays linear in an integer destination, whose
    // encoding is then unspecified. Use it for textures that a shader reads as numbers.
    public mtd const convertedSamplesTo(newPf: PixelFormat)->Image
    {
        Swag.assert(.pixels.buffer != null)
        if newPf == .pixelFormat
        {
            return me
        }

        let targetAlphaMode     = .convertedAlphaAssociation(newPf)
        var result: #returntype = create(.width, .height, newPf, alphaMode: targetAlphaMode)
        .doChangePf(ref result, keepSamples: true)
        result.metadata = .metadata
        return result
    }
}
