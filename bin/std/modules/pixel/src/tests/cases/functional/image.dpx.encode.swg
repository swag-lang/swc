#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

#test
{
    const Bgr: [12] u8 = [35, 75, 120, 21, 22, 23, 140, 25, 16, 51, 52, 53]
    const Rgb: [12] u8 = [120, 75, 35, 23, 22, 21, 16, 25, 140, 53, 52, 51]
    let source = Image.create(2, 2, .BGR8, Bgr)
    let bytes  = expect source.encodeToBytes("image.DPX")
    Swag.require(bytes.count == 1664 + 2 * 8)
    Swag.require(Slice.equals(bytes.toSlice()[until 4], "SDPX"))
    Swag.require(bytes[800] == 50 and bytes[803] == 8 and bytes[815] == 2)
    let decoded = expect Image.decode("image.dpx", bytes.toSlice())
    Swag.require(decoded.pixelFormat == .RGB8 and Slice.equals(decoded.pixels.toSlice(), Rgb))
}

#test
{
    var source  = Image.create(5, 2, .RGBA16)
    let samples = cast([*] u16, source.pixels.storage())
    for i in 40
    {
        samples[i] = cast(u16, ((i * 1703 + i * i * 31 + 4221) & 65535))
    }

    for big in [false, true]
    {
        let options = Dpx.EncodeOptions{bigEndian: big}
        let encoded = expect source.encodeToBytes("image.dpx", options)
        Swag.require(encoded[800] == 51 and encoded[803] == 16)
        Swag.require(Slice.equals(encoded.toSlice()[until 4], big ? "SDPX" : "XPDS"))
        let decoded = expect Image.decode("image.dpx", encoded.toSlice())
        Swag.require(decoded.width == 5 and decoded.height == 2 and decoded.pixelFormat == .RGBA16)
        Swag.require(Slice.equals(decoded.pixels.toSlice(), source.pixels.toSlice()))
    }
}

#test
{
    for format in [PixelFormat.Gray16, .RGB16, .RGBA16]
    {
        var source      = Image.create(7, 3, format)
        let sampleCount = source.pixels.count / 2
        let input       = cast([*] u16, source.pixels.storage())
        for i in sampleCount
        {
            input[i] = cast(u16, ((i * i * 17 + i * 683 + 265) & 65535))
        }

        for depth in [10_u8, 12]
        {
            let maximum = (1_u32 << depth) - 1
            for packing in [Dpx.Packing.Packed, .FilledA, .FilledB]
            {
                for big in [false, true]
                {
                    let options = Dpx.EncodeOptions{bitDepth: depth, packing: packing, bigEndian: big}
                    let bytes   = expect source.encodeToBytes("image.dpx", options)
                    Swag.require(bytes[803] == depth and bytes[big ? 805 : 804] == cast(u8, packing))
                    let image = expect Image.decode("image.dpx", bytes.toSlice())
                    Swag.require(image.width == 7 and image.height == 3 and image.pixelFormat == format)
                    let decoded = cast([*] const u16, image.pixels.storage())
                    for i in sampleCount
                    {
                        let reduced = (cast(u32, input[i]) * maximum + 32767) / 65535
                        Swag.require(decoded[i] == cast(u16, (reduced * 65535 + maximum / 2) / maximum))
                    }
                }
            }
        }
    }
}

#test
{
    let source = Image.create(2, 2, .RGB8)
    var error: Swag.Error
    discard catch source.encodeToBytes("image.dpx", Dpx.EncodeOptions{bitDepth: 7}) into error
    Swag.require(error.value() is BadParameterError)
    discard catch source.encodeToBytes("image.dpx", Jpg.EncodeOptions{}) into error
    Swag.require(error.value() is BadParameterError)
}
