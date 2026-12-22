#global private

using Swag, Core, Core.Errors

const LosslessMethods: [6] Exr.Compression = [.Rle, .Zips, .Zip, .Piz, .Pxr24, .Zstd]

// Fills every sample with a smooth surface, constant areas, or unrelated bits.
func exrTestImage(width, height: s32, format: PixelFormat, pattern: u64)->Image
{
    var image    = Image.create(width, height, format)
    let words    = cast([*] u16, image.pixels.storage())
    let channels = cast(u64, image.bytesPerPixel) / 2
    var state    = 0x2545_F491_u32
    for index in image.byteCount / 2
    {
        state = cast #wrap(u32, cast(u64, state) * 1664525 + 1013904223)
        let x = index / channels % cast(u64, width)
        let y = index / channels / cast(u64, width)
        switch pattern
        {
        case 0:  words[index] = cast(u16, 0x3800 + x * 3 + y * 5 + index % channels * 16 + (state >> 30))
        case 1:  words[index] = index / 40 & 1 ? 0x3C00 : 0
        default: words[index] = cast(u16, (state >> 16) & 0xBBFF)
        }
    }

    return image
}

// Lossless methods give back every sample, whatever the size, the layout and the content.
#test
{
    const Sizes: [5] [2] s32 = [[1, 1], [2, 1], [3, 35], [17, 33], [131, 66]]
    for format in [PixelFormat.GrayF16, .GrayAlphaF16, .RGBF16, .RGBAF16, .GrayF32, .RGBF32, .RGBAF32]
    {
        for size in Sizes
        {
            for pattern in 3_u64
            {
                let image    = exrTestImage(size[0], size[1], format, pattern)
                let stored   = expect Exr.encode(image)
                let original = expect Image.decode("stored.exr", stored.toArray().toSlice())
                for method in LosslessMethods where method != .Pxr24 or format.bitDepth() == 16
                {
                    let encoded = expect Exr.encode(image, {compression: method})
                    let decoded = expect Image.decode("packed.exr", encoded.toArray().toSlice())
                    assertImage(decoded, size[0], size[1], format)
                    Swag.require(encoded.count() <= stored.count() + cast(u64, size[1]) * 8)
                    Swag.require(Memory.compare(decoded.pixels.storage(), original.pixels.storage(), original.byteCount) == 0)
                }
            }
        }
    }
}

// Large images go through worker threads and keep the file order of their blocks.
#test
{
    let image = exrTestImage(700, 401, .RGBF16, 0)
    let bytes = image.byteCount
    for method in LosslessMethods
    {
        let encoded = expect Exr.encode(image, {compression: method})
        let decoded = expect Image.decode("large.exr", encoded.toArray().toSlice())
        assertImage(decoded, 700, 401, .RGBF16)
        Swag.require(encoded.count() < bytes)
        Swag.require(Memory.compare(decoded.pixels.storage(), image.pixels.storage(), bytes) == 0)
    }
}

// PXR24 rounds floats to 15 bits of significand, without turning the largest values into infinities.
#test
{
    const Inputs:  [8] u32 = [0x3F80_0000, 0x3F80_0080, 0x3F80_007F, 0xC049_0FDB, 0x7F7F_FFFF, 0x7F80_0000, 0x7F80_0001, 0x8000_0000]
    const Outputs: [8] u32 = [0x3F80_0000, 0x3F80_0100, 0x3F80_0000, 0xC049_1000, 0x7F7F_FF00, 0x7F80_0000, 0x7F80_0100, 0x8000_0000]
    for input, index in Inputs
    {
        Swag.require(Exr.roundPxr24(input) << 8 == Outputs[index])
    }

    let image   = exrTestImage(90, 50, .RGBF32, 1)
    let encoded = expect Exr.encode(image, {compression: .Pxr24, level: .BestSpeed})
    let decoded = expect Image.decode("rounded.exr", encoded.toArray().toSlice())
    assertImage(decoded, 90, 50, .RGBF32)
}

// B44 keeps each value close to the largest one of its block. B44A shortens flat blocks to 3 bytes.
#test
{
    let smooth  = exrTestImage(62, 45, .RGBAF16, 0)
    let encoded = expect Exr.encode(smooth, {compression: .B44})
    let decoded = expect Image.decode("fixed.exr", encoded.toArray().toSlice())
    assertImage(decoded, 62, 45, .RGBAF16)
    Swag.require(encoded.count() < smooth.byteCount / 2 + 600)
    let source = cast([*] const u16, smooth.pixels.storage())
    let output = cast([*] const u16, decoded.pixels.storage())
    for index in smooth.byteCount / 2
    {
        Swag.require(Math.abs(halfToFloat(source[index]) - halfToFloat(output[index])) <= 0.004)
    }

    var flat: [16] u16
    for ref sample in flat
    {
        deref sample = 0xBC00
    }

    var packed: Array!{u8}
    Exr.packB44Block(flat, true, ref packed)
    Swag.require(packed.toSlice() == [0x43_u8, 0xFF, 0xFC])
    packed.clear()
    Exr.packB44Block(flat, false, ref packed)
    Swag.require(packed.count == 14 and packed[2] == 0x02)

    // Infinities have no place in the fixed-rate form.
    flat[3] = 0x7C00
    packed.clear()
    Exr.packB44Block(flat, true, ref packed)
    Swag.require(packed.count == 14)

    // Full floats are stored without loss.
    let precise = exrTestImage(20, 9, .RGBF32, 2)
    let stored  = expect Exr.encode(precise, {compression: .B44A})
    let same    = expect Image.decode("stored.exr", stored.toArray().toSlice())
    Swag.require(Memory.compare(same.pixels.storage(), precise.pixels.storage(), precise.byteCount) == 0)
}

// Options of another codec are refused.
#test
{
    let image   = Image.create(2, 2, .RGBF16)
    let options = Png.EncodeOptions{}
    var outcome: Swag.Error
    discard catch image.encode("image.exr", options) into outcome
    Swag.require(outcome.value() is BadParameterError)
}

// DWA methods keep color close, keep alpha and named data channels exact, and follow the level.
#test
{
    for size in [[1_s32, 1_s32], [9, 7], [131, 66], [64, 300]]
    {
        for formats in [[PixelFormat.RGBAF32, .RGBAF16], [PixelFormat.RGBF32, .RGBF32], [PixelFormat.GrayAlphaF32, .GrayAlphaF16], [PixelFormat.GrayF32, .GrayF32]]
        {
            // Smooth values with a sharp edge. The error grows with the value above one.
            let format   = formats[1]
            var source   = Image.create(size[0], size[1], formats[0])
            let channels = cast(u64, format.channels())
            for index in source.byteCount / 4
            {
                let x     = cast(f32, index / channels % cast(u64, size[0]))
                let y     = cast(f32, index / channels / cast(u64, size[0]))
                let value = 0.2 + x / 90 + y / 200 + cast(f32, index % channels) * 0.1 + (x > 40 ? 1.5_f32 : 0.0_f32)
                cast([*] f32, source.pixels.storage())[index] = value
            }

            let image    = source.convertedTo(format)
            let original = image.convertedTo(formats[0])

            for method in [Exr.Compression.Dwaa, .Dwab]
            {
                var sizes: [2] u64
                for level, pass in [45.0_f32, 2000]
                {
                    let encoded = expect Exr.encode(image, {compression: method, dwaLevel: level})
                    let decoded = expect Image.decode("dwa.exr", encoded.toArray().toSlice())
                    assertImage(decoded, size[0], size[1], format)
                    sizes[pass] = encoded.count()

                    // Alpha is the last channel.
                    let result = decoded.convertedTo(formats[0])
                    let actual = cast([*] const f32, result.pixels.storage())
                    let wanted = cast([*] const f32, original.pixels.storage())
                    for index in result.byteCount / 4
                    {
                        let alpha = format.hasAlpha() and index % channels == channels - 1
                        Swag.require(Math.abs(actual[index] - wanted[index]) <= (alpha ? 0.0_f32 : 0.05 * level / 45))
                    }
                }

                Swag.require(sizes[1] <= sizes[0])
            }
        }
    }

    // Integer and depth channels are exact, and invalid levels are refused.
    let depth:    [6] f32               = [1.5, 2.25, 1000000, 3, -7, 0.001]
    let ids:      [6] u32               = [1, 0xFFFF_FFFF, 3, 70000, 5, 6]
    let channels: [2] Exr.ChannelSource = [{"Z", .Float, Swag.makeSlice(cast([*] const u8, depth.buffer), 24)}, {"id", .Uint, Swag.makeSlice(cast([*] const u8, ids.buffer), 24)}]
    let part:     [1] Exr.PartSource    = [{"", {{0, 0, 2, 1}, {0, 0, 2, 1}}, channels, {compression: .Dwaa}}]
    let reader                          = expect Exr.ChannelReader.decode((expect Exr.encodeChannels(part)).toArray().toSlice())
    let read                            = expect reader.read(0, ["Z", "id"])
    Swag.require(Slice.equals(read[0].bytes.toSlice(), channels[0].bytes) and Slice.equals(read[1].bytes.toSlice(), channels[1].bytes))
    var outcome: Swag.Error
    discard catch Exr.encode(exrTestImage(4, 4, .RGBF16, 0), {compression: .Dwaa, dwaLevel: -1}) into outcome
    Swag.require(outcome.value() is BadParameterError)
}
