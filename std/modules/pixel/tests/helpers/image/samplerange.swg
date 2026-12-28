using Core

const SampleRangeFormats = [PixelFormat.GrayF16, .GrayAlphaF16, .RGBF16, .RGBAF16,
                            .GrayF32, .GrayAlphaF32, .RGBF32, .RGBAF32]

func sampleRangeTestImage(format: PixelFormat)->Image
{
    const Samples = [0.0_f32, -0.0_f32, -13.1_f32, 99.3_f32, -0.0625_f32, 0.125_f32,
                     cast #bit(f32, 1_u32), cast #bit(f32, 0x80000001_u32), cast #bit(f32, 0x7FC00001_u32),
                     cast #bit(f32, 0x7F800000_u32), cast #bit(f32, 0xFF800000_u32), -1.1_f32]
    var result = Image.create(13, 9, format)
    let bytes = result.pixels.toSlice()
    let size = format.bitDepth() == 16 ? 2_u64 : 4_u64
    for i in bytes.count / size
    {
        let sample = Samples[(i * 13 + i / 5) % Samples.count]
        if size == 2
        {
            Slice.storeAt(bytes, i * size, cast(u16, floatToHalfBits(sample)))
        }
        else
        {
            Slice.storeAt(bytes, i * size, sample)
        }
    }
    return result
}

const SampleRangeRegions = [Math.Rectangle{}, {1, 2, 9, 5}, {-3, 5, 6, 12}, {9, 1, 1, 1}, {100, 100, 2, 3}]

const AssociatedRangeFormats = [PixelFormat.GrayAlphaF16, .RGBAF16, .GrayAlphaF32, .RGBAF32]

func associatedRangeTestImage(format: PixelFormat)->Image
{
    const Samples = [0.0_f32, -0.0_f32, -23.3_f32, 99.3_f32, -65504.0_f32, 65504.0_f32,
                     cast #bit(f32, 0x80000001_u32), cast #bit(f32, 0xFF7FFFFF_u32),
                     cast #bit(f32, 0x7F7FFFFF_u32), cast #bit(f32, 0x7FC00001_u32),
                     cast #bit(f32, 0x7F800000_u32), cast #bit(f32, 0xFF800000_u32)]
    const Alpha = [1.0_f32, 0.3_f32, 0.0_f32, -4.25_f32, 0.25_f32, 1.75_f32,
                   cast #bit(f32, 1_u32), cast #bit(f32, 0x33800000_u32),
                   cast #bit(f32, 0x7F800000_u32), cast #bit(f32, 0x7FC00001_u32)]
    var result = Image.create(13, 9, format, alphaMode: .Premultiplied)
    let bytes = result.pixels.toSlice()
    let size = format.bitDepth() == 16 ? 2_u64 : 4_u64
    let channels = cast(u64, format.channels())
    for i in bytes.count / size
    {
        let pixel = i / channels
        let sample = i % channels == channels - 1 ? Alpha[pixel % Alpha.count] : Samples[(i * 13 + pixel / 3) % Samples.count]
        if size == 2
        {
            Slice.storeAt(bytes, i * size, floatToHalf(sample))
        }
        else
        {
            Slice.storeAt(bytes, i * size, sample)
        }
    }
    return result
}
