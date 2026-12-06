#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

func appendMngChunk(out: *Array!{u8}, kind: string, data: [..] const u8)
{
    let length = Math.nativeToBigEndian(cast(u32, data.count))
    out.add(Swag.makeSlice(cast([*] const u8, ref length), 4))
    let start = out.count
    out.add(cast([..] const u8, kind))
    out.add(data)
    let crc = Math.nativeToBigEndian(Hash.Crc32.compute(out.toSlice()[start to]))
    out.add(Swag.makeSlice(cast([*] const u8, ref crc), 4))
}

#test
{
    var source = Image.create(9, 3, .RGB8)
    for index in source.pixels.count
    {
        source.pixels[index] = cast(u8, ((index * 37) & 255))
    }

    let png = expect source.encodeToBytes("frame.png")
    const Signature: [8] u8 = [0x8A, 'M', 'N', 'G', 13, 10, 26, 10]
    var header: [28] u8
    header[3]  = 9
    header[7]  = 3
    header[27] = 1
    var mng: Array!{u8}
    mng.add(Signature)
    appendMngChunk(ref mng, "MHDR", header)
    mng.add(png.toSlice()[8 to])
    appendMngChunk(ref mng, "MEND", "")

    let probe = expect Image.decode("image.MNG", mng.toSlice(), {decodePixels: false})
    Swag.require(probe.width == 9 and probe.height == 3 and probe.pixels.isEmpty())
    let image = expect Image.decode("image.mng", mng.toSlice())
    Swag.require(image.pixelFormat == .RGB8 and Slice.equals(image.pixels.toSlice(), source.pixels.toSlice()))

    var rejected: Swag.Error
    discard catch Image.decode("image.mng", mng.toSlice(), {maxPixels: 26}) into rejected
    Swag.require(rejected.value() is UnsupportedFormatError)
    discard catch Image.decode("truncated.mng", mng.toSlice()[0 until mng.count - 1]) into rejected
    Swag.require(rejected.value() is InvalidFormatError)
    mng[mng.count - 1] ^= 1
    discard catch Image.decode("checksum.mng", mng.toSlice()) into rejected
    Swag.require(rejected.value() is InvalidFormatError)
}

#test
{
    const Signature: [8] u8 = [0x8A, 'M', 'N', 'G', 13, 10, 26, 10]
    var mng: Array!{u8}
    mng.add(Signature)
    var header: [28] u8
    header[3]  = 2
    header[7]  = 1
    header[11] = 100
    header[27] = 11
    appendMngChunk(ref mng, "MHDR", header)
    appendMngChunk(ref mng, "TERM", [3_u8, 0, 0, 0, 0, 15, 0, 0, 0, 3])

    const First:    [8] u8 = [255, 0, 0, 255, 0, 0, 0, 0]
    const Second:   [8] u8 = [0, 0, 0, 0, 0, 0, 255, 255]
    const Third:    [8] u8 = [255, 255, 0, 255, 0, 0, 0, 0]
    const Combined: [8] u8 = [255, 0, 0, 255, 0, 0, 255, 255]
    let source1 = Image.create(2, 1, .RGBA8, First)
    let source2 = Image.create(2, 1, .RGBA8, Second)
    let source3 = Image.create(2, 1, .RGBA8, Third)
    let png1    = expect source1.encodeToBytes("first.png")
    let png2    = expect source2.encodeToBytes("second.png")
    let png3    = expect source3.encodeToBytes("third.png")
    appendMngChunk(ref mng, "FRAM", [1_u8, 0, 2, 0, 0, 0, 0, 0, 0, 5])
    mng.add(png1.toSlice()[8 to])
    appendMngChunk(ref mng, "FRAM", [1_u8, 0, 1, 0, 0, 0, 0, 0, 0, 12])
    mng.add(png2.toSlice()[8 to])
    appendMngChunk(ref mng, "FRAM", [3_u8])
    mng.add(png3.toSlice()[8 to])
    appendMngChunk(ref mng, "MEND", "")

    var reader = expect ImageReader.decode("sequence.mng", mng.toSlice())
    Swag.require(reader.info.canvasWidth == 2 and reader.info.canvasHeight == 1)
    Swag.require(reader.info.frames.count == 3 and reader.info.loopCount == 3)
    Swag.require(reader.info.frames[0].kind == .Animation and reader.info.frames[1].disposal == .Background)
    Swag.require(Math.abs(reader.info.frames[0].durationSeconds - 0.05) < 0.00001)
    Swag.require(Math.abs(reader.info.frames[1].durationSeconds - 0.12) < 0.00001)
    Swag.require(Math.abs(reader.info.frames[2].durationSeconds - 0.15) < 0.00001)
    let composed = expect reader.read(1)
    Swag.require(Slice.equals(composed.pixels.toSlice(), Combined))
    let reset = expect reader.read(2)
    Swag.require(Slice.equals(reset.pixels.toSlice(), Third))
    let first = expect reader.read(0)
    Swag.require(Slice.equals(first.pixels.toSlice(), First))
    let still = expect Image.decode("sequence.mng", mng.toSlice())
    Swag.require(Slice.equals(still.pixels.toSlice(), First))

    var error: Swag.Error
    catch { discard try ImageReader.decode("limited.mng", mng.toSlice(), {maxFrames: 2}) } into error
    Swag.require(error.value() is UnsupportedFormatError)
}

#test
{
    const Signature: [8] u8 = [0x8A, 'M', 'N', 'G', 13, 10, 26, 10]
    var mng: Array!{u8}
    mng.add(Signature)
    var header: [28] u8
    header[3]  = 2
    header[7]  = 1
    header[27] = 11
    appendMngChunk(ref mng, "MHDR", header)
    appendMngChunk(ref mng, "PLTE", [16_u8, 48, 96, 128, 64, 32])
    appendMngChunk(ref mng, "tRNS", [255_u8, 0])
    appendMngChunk(ref mng, "IHDR", [0_u8, 0, 0, 2, 0, 0, 0, 1, 8, 3, 0, 0, 0])
    appendMngChunk(ref mng, "PLTE", "")

    // One unfiltered row of palette indices 0 and 1.
    appendMngChunk(ref mng, "IDAT", [0x78_u8, 0x9C, 0x63, 0x60, 0x60, 0x04, 0x00, 0x00, 0x04, 0x00, 0x02])
    appendMngChunk(ref mng, "IEND", "")
    appendMngChunk(ref mng, "MEND", "")
    const Expected: [8] u8 = [16, 48, 96, 255, 128, 64, 32, 0]
    let image = expect Image.decode("palette.mng", mng.toSlice())
    Swag.require(image.pixelFormat == .RGBA8 and Slice.equals(image.pixels.toSlice(), Expected))
}
