#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

#test
{
    var source = Image.create(13, 3, .RGB16)
    let input  = cast([*] u16, source.pixels.storage())
    for i in source.pixels.count / 2
    {
        let code = cast(u32, (i * 13 + i * i * 7) & 1023)
        input[i] = cast(u16, (code * 65535 + 511) / 1023)
    }

    Swag.require(Image.canSave("negative.CIN"))
    let encoded = expect source.encodeToBytes("negative.CIN")
    Swag.require(encoded.count == 2048 + 13 * 3 * 4)
    Swag.require(encoded[0] == 0x80 and encoded[1] == 0x2A and encoded[2] == 0x5F and encoded[3] == 0xD7)
    Swag.require(encoded[193] == 3 and encoded[198] == 10 and encoded[681] == 5)
    Swag.require(encoded[197] == 1 and encoded[225] == 2 and encoded[253] == 3)

    let decoded = expect Image.decode("negative.cin", encoded.toSlice())
    Swag.require(decoded.width == 13 and decoded.height == 3 and decoded.pixelFormat == .RGB16)
    Swag.require(Slice.equals(decoded.pixels.toSlice(), source.pixels.toSlice()))
}

#test
{
    for format in [PixelFormat.Gray16, .RGB16]
    {
        var source = Image.create(17, 3, format)
        let count  = source.pixels.count / 2
        let input  = cast([*] u16, source.pixels.storage())
        for i in count
        {
            input[i] = cast(u16, ((i * i * 17 + i * 683 + 265) & 65535))
        }

        for depth in [8_u8, 10, 12, 16]
        {
            let maximum = (1_u32 << depth) - 1
            for packed in [false, true]
            {
                for big in [false, true]
                {
                    let bytes = expect source.encodeToBytes("plate.cin", Cineon.EncodeOptions{bitDepth: depth, bigEndian: big, packed})
                    Swag.require(bytes[0] == (big ? 0x80 : 0xD7) and bytes[198] == depth)
                    let decoded        = expect Image.decode("plate.cin", bytes.toSlice())
                    let expectedFormat = depth == 8 ? (format == .Gray16 ? PixelFormat.Gray8 : PixelFormat.RGB8) : format
                    Swag.require(decoded.width == 17 and
                                 decoded.height == 3 and
                                 decoded.pixelFormat == expectedFormat)
                    let words = cast([*] const u16, decoded.pixels.storage())
                    for i in count
                    {
                        let code = (cast(u32, input[i]) * maximum + 32767) / 65535
                        if depth == 8
                        {
                            Swag.require(decoded.pixels[i] == cast(u8, code))
                        }
                        else
                        {
                            Swag.require(words[i] == cast(u16, (code * 65535 + maximum / 2) / maximum))
                        }
                    }
                }
            }
        }
    }
}

#test
{
    var source = Image.create(7, 2, .RGB8)
    for i in source.pixels.count
    {
        source.pixels[i] = cast(u8, ((i * 17 + 97) & 255))
    }

    var blueFirst = source.convertedTo(.BGR8)
    for depth in [8_u8, 10, 12, 16]
    {
        let options = Cineon.EncodeOptions{bitDepth: depth}
        let rgb     = expect source.encodeToBytes("frame.cin", options)
        let bgr     = expect blueFirst.encodeToBytes("frame.cin", options)
        Swag.require(Slice.equals(rgb.toSlice(), bgr.toSlice()))

        let decoded = expect Image.decode("frame.cin", rgb.toSlice())
        if depth == 8
        {
            Swag.require(rgb.count == 2048 + 24 * 2 and rgb[687] == 3)
            Swag.require(Slice.equals(decoded.pixels.toSlice(), source.pixels.toSlice()))
            continue
        }

        let output  = cast([*] const u16, decoded.pixels.storage())
        let maximum = (1_u32 << depth) - 1
        for sample, i in source.pixels
        {
            let code = (cast(u32, sample) * maximum + 127) / 255
            Swag.require(output[i] == cast(u16, (code * 65535 + maximum / 2) / maximum))
        }
    }
}

#test
{
    let source = Image.create(2, 2, .Gray8)
    var error: Swag.Error
    discard catch source.encodeToBytes("frame.cin", Cineon.EncodeOptions{bitDepth: 11}) into error
    Swag.require(error.value() is BadParameterError)
    discard catch source.encodeToBytes("frame.cin", Dpx.EncodeOptions{}) into error
    Swag.require(error.value() is BadParameterError)

    let withAlpha = Image.create(2, 2, .RGBA16)
    discard catch withAlpha.encodeToBytes("frame.cin") into error
    Swag.require(error.value() is UnsupportedFormatError)
}
