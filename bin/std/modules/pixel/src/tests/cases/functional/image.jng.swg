#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

func appendNetworkChunk(output: *Array!{u8}, kind: string, data: [..] const u8)
{
    let length = Math.nativeToBigEndian(cast(u32, data.count))
    output.add(Swag.makeSlice(cast([*] const u8, ref length), 4))
    let start = output.count
    output.add(cast([..] const u8, kind))
    output.add(data)
    let crc = Math.nativeToBigEndian(Hash.Crc32.compute(output.toSlice()[start to]))
    output.add(Swag.makeSlice(cast([*] const u8, ref crc), 4))
}

func buildJng(width, height: u8, jpeg: [..] const u8, alphaDepth: u8 = 0, rawAlpha: [..] const u8 = "")->Array!{u8}
{
    const Signature: [8] u8 = [0x8B, 'J', 'N', 'G', 13, 10, 26, 10]
    let colorType       = alphaDepth ? 14_u8 : 10_u8
    let header: [16] u8 = [0, 0, 0, width, 0, 0, 0, height, colorType, 8, 8, 0, alphaDepth, 0, 0, 0]
    var result: Array!{u8}
    result.add(Signature)
    appendNetworkChunk(ref result, "JHDR", header)
    appendNetworkChunk(ref result, "tEXt", [84_u8, 105, 116, 108, 101, 0, 74, 78, 71])
    let split = jpeg.count / 2
    appendNetworkChunk(ref result, "JDAT", jpeg[until split])
    if alphaDepth
    {
        var zlib: Compress.ZLib
        let alpha  = expect zlib.compress(rawAlpha, .Default)
        let middle = alpha.count / 2
        appendNetworkChunk(ref result, "IDAT", alpha.toSlice()[until middle])
        appendNetworkChunk(ref result, "JDAT", jpeg[split to])
        appendNetworkChunk(ref result, "IDAT", alpha.toSlice()[middle to])
    }
    else
    {
        appendNetworkChunk(ref result, "JDAT", jpeg[split to])
    }

    appendNetworkChunk(ref result, "IEND", "")
    return #move result
}

#test
{
    var source = Image.create(3, 2, .RGB8)
    for i in source.pixels.count
    {
        source.pixels[i] = cast(u8, ((i * 43) & 255))
    }

    let jpeg        = expect source.encodeToBytes("image.jpg")
    let color       = expect Image.decode("image.jpg", jpeg.toSlice())
    let raw: [4] u8 = [0, 0x18, 0, 0xC4]
    let jng         = buildJng(3, 2, jpeg.toSlice(), 2, raw)
    let image       = expect Image.decode("image.JNG", jng.toSlice())
    Swag.require(image.width == 3 and image.height == 2 and image.pixelFormat == .RGBA8)

    // The alpha PNG and JPEG scanlines share Pixel's bottom-up storage.
    const ExpectedAlpha: [6] u8 = [255, 0, 85, 0, 85, 170]
    for expected, i in ExpectedAlpha
    {
        Swag.require(image.pixels[4 * i + 3] == expected)
        for c in 3
        {
            Swag.require(image.pixels[4 * i + c] == color.pixels[3 * i + 2 - c])
        }
    }

    let description = expect Image.decode("image.jng", jng.toSlice(), {decodePixels: false})
    Swag.require(description.width == 3 and description.height == 2 and description.pixelFormat == .RGBA8)
    Swag.require(description.pixels.isEmpty())
    Swag.require(description.metadata.count == color.metadata.count + 1)
    let title = ref description.metadata[description.metadata.count - 1]
    Swag.require(title.isTag("Title") and Slice.equals(title.toSlice(), "JNG"))
    let disabled = expect Image.decode("image.jng", jng.toSlice(), {decodeMetadata: false})
    Swag.require(disabled.metadata.isEmpty())
}

#test
{
    let source = Image.create(2, 1, .RGB8, [16_u8, 96, 180, 236, 148, 13])
    let jpeg   = expect source.encodeToBytes("image.jpg")
    let color  = expect Image.decode("image.jpg", jpeg.toSlice())
    const Raw: [5] u8 = [0, 0xAB, 0xCD, 0x12, 0x34]
    let jng   = buildJng(2, 1, jpeg.toSlice(), 16, Raw)
    let image = expect Image.decode("image.jng", jng.toSlice())
    Swag.require(image.pixelFormat == .RGBA16)
    let words = cast([*] const u16, image.pixels.storage())
    Swag.require(words[3] == 0xABCD and words[7] == 0x1234)
    for i in 2
    {
        for c in 3
        {
            Swag.require(words[4 * i + c] == cast(u16, color.pixels[3 * i + 2 - c]) * 257)
        }
    }
}

#test
{
    let source = Image.create(4, 3, .RGB8)
    let jpeg   = expect source.encodeToBytes("image.jpg")
    let wrong  = buildJng(3, 4, jpeg.toSlice())
    var error: Swag.Error
    discard catch Image.decode("dimensions.jng", wrong.toSlice(), {decodePixels: false}) into error
    Swag.require(error.value() is InvalidFormatError)
    var jng = buildJng(4, 3, jpeg.toSlice())
    discard catch Image.decode("limited.jng", jng.toSlice(), {maxPixels: 11}) into error
    Swag.require(error.value() is UnsupportedFormatError)
    discard catch Image.decode("truncated.jng", jng.toSlice()[until jng.count - 1]) into error
    Swag.require(error.value() is InvalidFormatError)
    jng[jng.count - 1] ^= 0x80
    discard catch Image.decode("checksum.jng", jng.toSlice(), {decodePixels: false}) into error
    Swag.require(error.value() is InvalidFormatError)
}

#test
{
    let source = Image.create(2, 1, .RGB8, [16_u8, 32, 48, 96, 148, 212])
    let jpeg   = expect source.encodeToBytes("image.jpg")
    let png    = expect source.encodeToBytes("image.png")
    const RawAlpha: [3] u8 = [0, 0, 128]
    let jng      = buildJng(2, 1, jpeg.toSlice(), 8, RawAlpha)
    var expected = expect Image.decode("image.jng", jng.toSlice())
    expected.convertTo(.RGBA8)
    const Signature: [8] u8 = [0x8A, 'M', 'N', 'G', 13, 10, 26, 10]
    var header: [28] u8
    header[3]  = 2
    header[7]  = 1
    header[11] = 100
    header[27] = 27
    var mng: Array!{u8}
    mng.add(Signature)
    appendNetworkChunk(ref mng, "MHDR", header)
    mng.add(png.toSlice()[8 to])
    appendNetworkChunk(ref mng, "FRAM", [3_u8])
    mng.add(jng.toSlice()[8 to])
    appendNetworkChunk(ref mng, "MEND", "")
    var reader = expect ImageReader.decode("sequence.mng", mng.toSlice())
    Swag.require(reader.info.frames.count == 2)
    Swag.require(reader.info.frames[0].pixelFormat == .RGB8 and reader.info.frames[1].pixelFormat == .RGBA8)
    let rgba = expect reader.read(1)
    for i in 4 until 8
    {
        Swag.require(rgba.pixels[i] == expected.pixels[i])
    }

    Swag.require(rgba.pixels[3] == 0)
}
