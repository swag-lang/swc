using Core

const FloatInspectionRenditions = [ImageRendition.Composite, .Opaque, .Red, .Green, .Blue, .Alpha]
const FloatInspectionFormats = [PixelFormat.GrayF16, .GrayAlphaF16, .RGBF16, .RGBAF16,
                                .GrayF32, .GrayAlphaF32, .RGBF32, .RGBAF32]

func floatInspectionFixture(format: PixelFormat, encoding: ColorEncoding)->Image
{
    var image = Image.create(17, 7, format)
    image.setColorEncoding(encoding)
    const Samples = [0x0000_0000_u32, 0x8000_0000, 0x0000_0001, 0x8000_0001,
                     0x3380_0000, 0xB380_0000, 0x3B4D_2E1C, 0x3E7F_FFFF,
                     0x3E80_0000, 0x3E80_0001, 0x3EFF_FFFF, 0x3F00_0000,
                     0x3F00_0001, 0x3F40_0000, 0x3F7F_FFFF, 0x3F80_0000,
                     0x3F80_0001, 0x3FC0_0000, 0xBF80_0000, 0x7F80_0000,
                     0xFF80_0000, 0x7F80_0001, 0x7FC0_0000, 0xFFC0_0000]
    let sampleBytes = format.bitDepth() / 8
    for i in image.pixels.count / sampleBytes
    {
        let bits = Samples[(17 * i + i / Samples.count) % Samples.count]
        let index = i * sampleBytes
        if sampleBytes == 2
        {
            Slice.storeAt(image.pixels.toSlice(), index, floatToHalf(cast #bit(f32, bits)))
        }
        else
        {
            Slice.storeAt(image.pixels.toSlice(), index, bits)
        }
    }

    return image
}

func associatedInspectionFixture(format: PixelFormat, exhaustive: bool)->Image
{
    var image = Image.create(exhaustive ? 256 : 17, exhaustive ? 256 : 17, format, alphaMode: .Premultiplied)
    for i in image.pixels.count / 4
    {
        let color = cast #wrap(u8, 151 * i + 37)
        let at = i * 4
        image.pixels[at]     = color
        image.pixels[at + 1] = cast #wrap(u8, 229 * i + 79)
        image.pixels[at + 2] = cast #wrap(u8, 103 * i + 71)
        image.pixels[at + 3] = cast #wrap(u8, exhaustive ? i / 256 : 17 * i + 19)
    }
    return image
}
