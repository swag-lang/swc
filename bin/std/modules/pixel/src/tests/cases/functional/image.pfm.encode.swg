#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

#test
{
    const Samples: [10] u32 = [0x3F80_000A, 0x8000_0000, 0x7F80_0000, 0xFF80_0000, 0x7FC1_2345,
                               0x4040_0000, 0xBF00_0000, 0x0000_0001, 0x7F81_2345, 0x0A3F_8000]
    let source = Image.create(5, 2, .GrayF32, Swag.makeSlice(cast([*] const u8, Samples.buffer), #sizeof(Samples)))
    Swag.require(Image.canSave("negative.PFM"))

    for big in [false, true]
    {
        let options = Pfm.EncodeOptions{bigEndian: big}
        let encoded = expect source.encodeToBytes("negative.PFM", options)
        let header  = big ? "Pf\n5 2\n1.0\n" : "Pf\n5 2\n-1.0\n"
        Swag.require(encoded.count == header.count + #sizeof(Samples))
        Swag.require(Slice.equals(encoded.toSlice()[until header.count], header))

        for sample, i in Samples
        {
            let at = header.count + i * 4
            for b in 4
            {
                let shift = cast(u32, (big ? 3 - b : b) * 8)
                Swag.require(encoded[at + b] == cast(u8, (sample >> shift) & 255))
            }
        }

        let decoded = expect Image.decode("negative.pfm", encoded.toSlice())
        Swag.require(decoded.width == 5 and decoded.height == 2 and decoded.pixelFormat == .GrayF32)
        Swag.require(Slice.equals(source.pixels.toSlice(), decoded.pixels.toSlice()))
    }
}

#test
{
    var source = Image.create(17, 3, .RGBF32)
    let values = cast([*] f32, source.pixels.storage())
    for i in source.byteCount / 4
    {
        values[i] = cast(f32, i) * 0.125 - 2
    }

    let encoded = expect source.encodeToBytes("color.pfm")
    const Header = "PF\n17 3\n-1.0\n"
    Swag.require(Slice.equals(encoded.toSlice()[until Header.count], Header))
    let image = expect Image.decode("color.pfm", encoded.toSlice())
    Swag.require(image.width == 17 and image.height == 3 and image.pixelFormat == .RGBF32)
    Swag.require(Slice.equals(source.pixels.toSlice(), image.pixels.toSlice()))
}

#test
{
    let alpha = Image.create(1, 1, .RGBAF32)
    var error: Swag.Error
    discard catch alpha.encodeToBytes("alpha.pfm") into error
    Swag.require(error.value() is UnsupportedFormatError)

    let gray = Image.create(1, 1, .GrayF32)
    discard catch gray.encodeToBytes("gray.pfm", Cineon.EncodeOptions{}) into error
    Swag.require(error.value() is BadParameterError)
}
