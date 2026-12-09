#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

func writeSmallRawField(writer: *ByteStream, tag, kind: u16, count, value: u32)
{
    writer.writeBigEndian(tag)
    writer.writeBigEndian(kind)
    writer.writeBigEndian(count)
    writer.writeBigEndian(kind == 3 and count == 1 ? value << 16 : value)
}

func smallRawFixture()->Array!{u8}
{
    const Make      = "NIKON\0"
    const Model     = "NIKON D4S\0"
    const MakeAt    = 8_u32 + 2 + 13 * 12 + 4
    const ModelAt   = MakeAt + Make.count
    const ExifAt    = ModelAt + Model.count
    const NoteAt    = ExifAt + 2 + 12 + 4
    const NoteBytes = 10_u32 + 8 + 2 + 2 * 12 + 4
    const StripAt   = NoteAt + NoteBytes
    var result: #returntype
    var writer = ByteStream.openWrite(ref result)
    writer.writeBigEndian(0x4D4D_u16)
    writer.writeBigEndian(42_u16)
    writer.writeBigEndian(8_u32)
    writer.writeBigEndian(13_u16)
    writeSmallRawField(ref writer, 256, 4, 1, 4)
    writeSmallRawField(ref writer, 257, 4, 1, 1)
    writeSmallRawField(ref writer, 258, 3, 1, 12)
    writeSmallRawField(ref writer, 259, 3, 1, 34713)
    writeSmallRawField(ref writer, 262, 3, 1, 32803)
    writeSmallRawField(ref writer, 271, 2, Make.count, MakeAt)
    writeSmallRawField(ref writer, 272, 2, Model.count, ModelAt)
    writeSmallRawField(ref writer, 273, 4, 1, StripAt)
    writeSmallRawField(ref writer, 274, 3, 1, 6)
    writeSmallRawField(ref writer, 277, 3, 1, 1)
    writeSmallRawField(ref writer, 278, 4, 1, 1)
    writeSmallRawField(ref writer, 279, 4, 1, 12)
    writeSmallRawField(ref writer, 34665, 4, 1, ExifAt)
    writer.writeBigEndian(0_u32)
    writer.writeBytes(cast([..] const u8, Make))
    writer.writeBytes(cast([..] const u8, Model))

    writer.writeBigEndian(1_u16)
    writeSmallRawField(ref writer, 37500, 7, NoteBytes, NoteAt)
    writer.writeBigEndian(0_u32)
    const Signature: [10] u8 = ['N', 'i', 'k', 'o', 'n', 0, 2, 0, 0, 0]
    writer.writeBytes(Signature)
    writer.writeBigEndian(0x4D4D_u16)
    writer.writeBigEndian(42_u16)
    writer.writeBigEndian(8_u32)
    writer.writeBigEndian(2_u16)
    writeSmallRawField(ref writer, 0x001E, 3, 1, 1)
    writeSmallRawField(ref writer, 0x0093, 3, 1, 8)
    writer.writeBigEndian(0_u32)

    for pair in [[800_u32, 900], [2000_u32, 2100], [1000_u32, 2400], [1800_u32, 2200]]
    {
        let word = pair[0] | (pair[1] << 12)
        for byte in 3
        {
            writer.writeLittleEndian(cast(u8, (word >> (byte * 8)) & 255))
        }
    }

    return #move result
}

func checkSmallRawPixels(image: *const Image, expected: [..] const u8)
{
    Swag.require(image.pixels.count == expected.count)
    Swag.require(Memory.compare(image.pixels.storage(), expected.buffer, expected.count) == 0)
}

#test
{
    const Expected: [12] u8 = [114, 99, 89, 137, 109, 68, 163, 118, 41, 253, 253, 253]
    const Reduced:  [6] u8  = [137, 109, 68, 253, 253, 253]
    let nef  = smallRawFixture()
    let path = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-nikon-small-%.NEF", Guid128.random()))
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, nef.toSlice())
    let geometry = expect Raw.loadPreview(path, {decodePixels: false})
    Swag.require(geometry.orientation == 6 and geometry.format == .Developed and not geometry.image.pixels.count)
    Swag.require(geometry.image.width == 4 and geometry.image.height == 1)
    let full = expect Raw.loadPreview(path)
    checkSmallRawPixels(ref full.image, Expected)
    let reduced = expect Raw.loadPreview(path, {maxPixels: 2}, rasterSide: 2)
    checkSmallRawPixels(ref reduced.image, Reduced)

    var published: bool
    let flag        = ref published
    let progressive = expect Raw.loadPreviewWithProgress(path, {side: 2, onReady: func|flag|(image: *Image, orientation: u32)
        {
            Swag.require(not deref flag and orientation == 6 and image.width == 2 and image.height == 1)
            checkSmallRawPixels(image, Reduced)
            deref flag = true
        }})
    Swag.require(published)
    checkSmallRawPixels(ref progressive.image, Expected)

    var failure: Swag.Error
    expect File.writeAllBytes(path, nef.toSlice()[until nef.count - 1])
    discard catch Raw.loadPreview(path) into failure
    Swag.require(failure.value() is InvalidFormatError)
}
