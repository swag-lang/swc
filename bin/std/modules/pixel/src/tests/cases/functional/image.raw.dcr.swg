#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

const KodakRoot        = 8_u32
const KodakThumbnail   = 192_u32
const KodakMake        = 336_u32
const KodakChromaBits  = 344_u32
const KodakWordBits    = 352_u32
const KodakChromaStrip = 360_u32
const KodakWordStrip   = 368_u32

func putKodakInteger(bytes: [..] u8, offset, size: u64, value: u32, littleEndian: bool)
{
    for index in size
    {
        let shift = (littleEndian ? index : size - index - 1) * 8
        bytes[offset + index] = cast(u8, (value >> shift) & 255)
    }
}

func writeKodakDirectory(bytes: [..] u8, offset, next: u32, fields: [..] const ([4] u32), littleEndian: bool)
{
    putKodakInteger(bytes, offset, 2, cast(u32, fields.count), littleEndian)
    for field, index in fields
    {
        let tag = offset + 2 + index * 12
        putKodakInteger(bytes, tag, 2, field[0], littleEndian)
        putKodakInteger(bytes, tag + 2, 2, field[1], littleEndian)
        putKodakInteger(bytes, tag + 4, 4, field[2], littleEndian)
        putKodakInteger(bytes, tag + 8, field[1] == 3 and field[2] == 1 ? 2 : 4, field[3], littleEndian)
    }

    putKodakInteger(bytes, offset + 2 + fields.count * 12, 4, next, littleEndian)
}

func makeKodakFixture(littleEndian: bool)->Array!{u8}
{
    var result: #returntype
    result.resize(KodakWordStrip + 6)
    let bytes = result.toSlice()
    putKodakInteger(bytes, 0, 2, littleEndian ? 0x4949_u32 : 0x4D4D_u32, littleEndian)
    putKodakInteger(bytes, 2, 2, 42, littleEndian)
    putKodakInteger(bytes, 4, 4, KodakRoot, littleEndian)
    const Chroma: [14][4] u32 = [[254, 4, 1, 1], [256, 4, 1, 3], [257, 4, 1, 1], [258, 3, 3, KodakChromaBits],
                                 [259, 3, 1, 65000], [262, 3, 1, 6], [271, 2, 6, KodakMake], [273, 4, 1, KodakChromaStrip],
                                 [274, 3, 1, 8], [277, 3, 1, 3], [278, 4, 1, 1], [279, 4, 1, 8], [284, 3, 1, 1], [65001, 4, 1, 8]]
    const Rgb: [10][4] u32 = [[254, 4, 1, 1], [256, 4, 1, 1], [257, 4, 1, 1], [258, 3, 3, KodakWordBits],
                              [259, 3, 1, 1], [262, 3, 1, 2], [273, 4, 1, KodakWordStrip], [277, 3, 1, 3],
                              [278, 4, 1, 1], [279, 4, 1, 6]]
    writeKodakDirectory(bytes, KodakRoot, KodakThumbnail, Chroma, littleEndian)
    writeKodakDirectory(bytes, KodakThumbnail, 0, Rgb, littleEndian)

    const Make: [6] u8 = ['K', 'o', 'd', 'a', 'k', 0]
    Memory.copy(result.storage() + KodakMake, Make.buffer, Make.count)
    for sample in 3
    {
        putKodakInteger(bytes, KodakChromaBits + sample * 2, 2, 12, littleEndian)
        putKodakInteger(bytes, KodakWordBits + sample * 2, 2, 16, littleEndian)
        putKodakInteger(bytes, KodakWordStrip + sample * 2, 2, 256, littleEndian)
    }

    return #move result
}

#test
{
    // The width codes give three significant differences and one padded zero.
    const Predictive: [4] u8 = [0x23, 0x04, 0x01, 0x6D]
    var values: [8] s16
    let block = expect Raw.unpackKodakBlock(Predictive, 3, values.buffer, false, true, false)
    Swag.require(block.bytes == 4 and not block.absolute)
    Swag.require(values[0] == 5 and values[1] == -2 and values[2] == 11 and values[3] == 0)

    // Both endian orders carry the same 12-bit samples, including the first split pair.
    const Words = [0x1003_u32, 0x4004, 0x2005, 0x5006, 0x3007, 0x6008]
    for littleEndian in [true, false]
    {
        var payload: [12] u8
        for word, index in Words
        {
            putKodakInteger(payload, index * 2, 2, word, littleEndian)
        }

        let absolute = expect Raw.unpackKodakBlock(payload, 8, values.buffer, littleEndian, true, true)
        Swag.require(absolute.bytes == 12 and absolute.absolute)
        Swag.require(values[0] == 0x123 and values[1] == 0x456)
        for index in 2 until 8
        {
            Swag.require(values[index] == index + 1)
        }
    }

    var outcome: Swag.Error
    discard catch Raw.unpackKodakBlock(Predictive[until 3], 3, values.buffer, false, true, false) into outcome
    Swag.require(outcome.value() is InvalidFormatError)
}

#test
{
    let fileName = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-kodak-%.DCR", Guid128.random()))
    defer discard catch File.delete(fileName)
    for littleEndian in [true, false]
    {
        var file  = makeKodakFixture(littleEndian)
        let bytes = file.toSlice()
        expect File.writeAllBytes(fileName, bytes)
        let preview = expect Raw.loadPreview(fileName)
        Swag.require(preview.format == .Kodak and preview.orientation == 8 and preview.encodedBytes == 8)
        Swag.require(preview.image.width == 4 and
                     preview.image.height == 2 and
                     preview.image.pixelFormat == .RGB8)
        for value in preview.image.pixels
        {
            Swag.require(value == 0)
        }

        let geometry = expect Raw.loadPreview(fileName, {decodePixels: false})
        Swag.require(geometry.image.width == 4 and geometry.image.height == 2 and geometry.image.pixels.isEmpty())
        let thumb = expect Raw.loadPreview(fileName, preferredSide: 1)
        Swag.require(thumb.format == .Kodak and thumb.image.width == 1 and thumb.image.height == 1)
        Swag.require(thumb.orientation == 8 and thumb.encodedBytes == 6)

        var outcome: Swag.Error
        discard catch Image.decode("preview.dcr", bytes, {maxPixels: 7}) into outcome
        Swag.require(outcome.value() is UnsupportedFormatError)

        // The declared strip still fits, but its final block ends beyond the encoded bytes.
        putKodakInteger(bytes, KodakRoot + 2 + 13 * 12 + 8, 4, 9, littleEndian)
        expect File.writeAllBytes(fileName, bytes)
        discard catch Raw.loadPreview(fileName) into outcome
        Swag.require(outcome.value() is InvalidFormatError)
    }
}

#[Swag.TestTag("stress")]
#test
{
    const Width      = 512_u32
    const Height     = 513_u32
    const HeaderSize = 384_u32
    const BlockSize  = HeaderSize + 4
    const Blocks     = Height * 2
    const Index      = Blocks * BlockSize
    var fixture: Array!{u8}
    fixture.resize(Index + Blocks * 4)
    let bytes = fixture.toSlice()
    for block in Blocks
    {
        let at = block * BlockSize
        bytes[at]     = 0xAA
        bytes[at + 1] = 0x0A

        // The red and blue seeds distinguish adjacent block rows and neighboring blocks.
        let red  = 512 + (block / 2) % 512
        let blue = 512 + (block & 1) * 128
        let word = red | (700_u32 << 10) | (blue << 20)
        putKodakInteger(bytes, at + HeaderSize, 2, word & 65535, false)
        putKodakInteger(bytes, at + HeaderSize + 2, 2, word >> 16, false)
        putKodakInteger(bytes, Index + block * 4, 4, at + BlockSize, false)
    }

    let calibration: Raw.KodakCalibration
    var preview = Raw.KodakPreview{data: {0, Index}, width: Width, height: Height, layout: .RgbCompressed}
    let serial  = expect Raw.decodeKodakPreview(bytes, ref preview, ref calibration, {})
    preview.blockEnds = {Index, 4, Blocks}
    let indexed = expect Raw.decodeKodakPreview(bytes, ref preview, ref calibration, {})
    Swag.require(Memory.compare(serial.pixels.storage(), indexed.pixels.storage(), serial.byteCount) == 0)
}
