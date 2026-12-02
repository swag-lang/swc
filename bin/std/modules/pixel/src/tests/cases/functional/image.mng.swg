#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

func appendMngChunk(out: *Array!{u8}, kind: string, data: const [..] u8)
{
    let length = Math.nativeToBigEndian(cast(u32, data.count))
    out.add(Swag.makeSlice(cast(const [*] u8, &length), 4))
    let start = out.count
    out.add(cast(const [..] u8, kind))
    out.add(data)
    let crc = Math.nativeToBigEndian(Hash.Crc32.compute(out.toSlice()[start to]))
    out.add(Swag.makeSlice(cast(const [*] u8, &crc), 4))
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
    header[3] = 9
    header[7] = 3
    header[27] = 1
    var mng: Array!{u8}
    mng.add(Signature)
    appendMngChunk(&mng, "MHDR", header)
    mng.add(png.toSlice()[8 to])
    appendMngChunk(&mng, "MEND", "")

    let probe = expect Image.decode("image.MNG", mng.toSlice(), {decodePixels: false})
    Swag.require(probe.width == 9 and probe.height == 3 and probe.pixels.isEmpty())
    let image = expect Image.decode("image.mng", mng.toSlice())
    Swag.require(image.pixelFormat == .RGB8 and Slice.equals(image.pixels.toSlice(), source.pixels.toSlice()))

    var rejected: Swag.Error
    discard catch Image.decode("image.mng", mng.toSlice(), {maxPixels: 26}) as rejected
    Swag.require(rejected.value() is UnsupportedFormatError)
    discard catch Image.decode("truncated.mng", mng.toSlice()[0 until mng.count - 1]) as rejected
    Swag.require(rejected.value() is InvalidFormatError)
    mng[mng.count - 1] ^= 1
    discard catch Image.decode("checksum.mng", mng.toSlice()) as rejected
    Swag.require(rejected.value() is InvalidFormatError)
}
