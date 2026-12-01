#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

// Two rows of distinct RGB samples encoded with lossless JPEG predictor seven.
const LinearTile: [99] u8 = [
    0xFF, 0xD8, 0xFF, 0xC4, 0x00, 0x24, 0x00, 0x00, 0x00, 0x00, 0x00, 0x11,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0A, 0x0B, 0x0C,
    0x0D, 0x0E, 0x0F, 0x10, 0xFF, 0xC3, 0x00, 0x11, 0x0C, 0x00, 0x02, 0x00,
    0x02, 0x03, 0x00, 0x11, 0x00, 0x01, 0x11, 0x00, 0x02, 0x11, 0x00, 0xFF,
    0xDA, 0x00, 0x0C, 0x03, 0x00, 0x00, 0x01, 0x00, 0x02, 0x00, 0x07, 0x00,
    0x00, 0x58, 0x7F, 0x58, 0xFF, 0x00, 0x59, 0xFF, 0x00, 0x44, 0x02, 0x60,
    0x0A, 0x80, 0x11, 0x58, 0x9A, 0xC2, 0x70, 0x8A, 0xBA, 0x8C, 0x9A, 0x93,
    0xDF, 0xFF, 0xD9]

const FirstLinearTile = 8960_u32
const LinearGain      = 8864_u32

func writeLinearValue(bytes: [..] u8, at, size, value: u64, littleEndian: bool)
{
    for index in size
    {
        let shift = (littleEndian ? index : size - index - 1) * 8
        bytes[at + index] = cast(u8, (value >> shift) & 255)
    }
}

func makeLinearDng(littleEndian: bool)->Array!{u8}
{
    const Bits          = 512_u32
    const Black         = 518_u32
    const White         = 524_u32
    const TileOffsets   = 532_u32
    const TileLengths   = 540_u32
    const Neutral       = 548_u32
    const Forward       = 572_u32
    const Tone          = 644_u32
    const Linearization = 664_u32
    const Ifd           = 8_u32
    let version = littleEndian ? 0x00000401_u32 : 0x01040000_u32
    const ForwardCoefficients: [9] s32 = [4360747, 3850649, 1430804, 2225045, 7168786, 606169, 139322, 971045, 7141733]
    let fields: [20] [4] u32 = [
        [254, 4, 1, 0], [256, 4, 1, 4], [257, 4, 1, 2], [258, 3, 3, Bits],
        [259, 3, 1, 7], [262, 3, 1, 34892], [274, 3, 1, 6], [277, 3, 1, 3],
        [322, 4, 1, 2], [323, 4, 1, 2], [324, 4, 2, TileOffsets], [325, 4, 2, TileLengths],
        [50706, 1, 4, version], [50712, 3, 4096, Linearization], [50714, 3, 3, Black],
        [50717, 3, 3, White], [50728, 5, 3, Neutral], [50940, 11, 4, Tone],
        [50964, 10, 9, Forward], [51110, 4, 1, 1]]
    var result: #returntype
    result.resize(FirstLinearTile)
    let bytes = result.toSlice()
    bytes[0] = littleEndian ? 0x49_u8 : 0x4D_u8
    bytes[1] = bytes[0]
    writeLinearValue(bytes, 2, 2, 42, littleEndian)
    writeLinearValue(bytes, 4, 4, Ifd, littleEndian)
    writeLinearValue(bytes, Ifd, 2, fields.count + 1, littleEndian)
    for field, index in fields
    {
        let at = Ifd + 2 + index * 12
        writeLinearValue(bytes, at, 2, field[0], littleEndian)
        writeLinearValue(bytes, at + 2, 2, field[1], littleEndian)
        writeLinearValue(bytes, at + 4, 4, field[2], littleEndian)
        writeLinearValue(bytes, at + 8, field[1] == 3 and field[2] == 1 ? 2 : 4, field[3], littleEndian)
    }

    let gainField = Ifd + 2 + fields.count * 12
    writeLinearValue(bytes, gainField, 2, 52525, littleEndian)
    writeLinearValue(bytes, gainField + 2, 2, 7, littleEndian)
    writeLinearValue(bytes, gainField + 4, 4, 80, littleEndian)
    writeLinearValue(bytes, gainField + 8, 4, LinearGain, littleEndian)
    for index in 3
    {
        writeLinearValue(bytes, Bits + index * 2, 2, 12, littleEndian)
        writeLinearValue(bytes, White + index * 2, 2, 65535, littleEndian)
        writeLinearValue(bytes, Neutral + index * 8, 4, 1, littleEndian)
        writeLinearValue(bytes, Neutral + index * 8 + 4, 4, 1, littleEndian)
    }

    for index in 2
    {
        writeLinearValue(bytes, TileOffsets + 4 * index, 4, FirstLinearTile + LinearTile.count * index, littleEndian)
        writeLinearValue(bytes, TileLengths + 4 * index, 4, LinearTile.count, littleEndian)
        writeLinearValue(bytes, Tone + 8 + 4 * index, 4, cast #bit (u32, 1.0_f32), littleEndian)
    }

    for coefficient, index in ForwardCoefficients
    {
        writeLinearValue(bytes, Forward + index * 8, 4, cast(u32, coefficient), littleEndian)
        writeLinearValue(bytes, Forward + index * 8 + 4, 4, 10_000_000, littleEndian)
    }

    for index in 4096
    {
        writeLinearValue(bytes, Linearization + index * 2, 2, index * 16, littleEndian)
    }

    // At the two output sample centers, the spatial gains are 0.5 and 1.
    writeLinearValue(bytes, LinearGain, 4, 1, littleEndian)
    writeLinearValue(bytes, LinearGain + 4, 4, 2, littleEndian)
    writeLinearValue(bytes, LinearGain + 8, 8, cast #bit (u64, 1.0_f64), littleEndian)
    writeLinearValue(bytes, LinearGain + 16, 8, cast #bit (u64, 0.5_f64), littleEndian)
    writeLinearValue(bytes, LinearGain + 32, 8, cast #bit (u64, 0.375_f64), littleEndian)
    writeLinearValue(bytes, LinearGain + 40, 4, 2, littleEndian)
    for index in 4
    {
        writeLinearValue(bytes, LinearGain + 64 + 4 * index, 4, cast #bit (u32, index < 2 ? 0.5_f32 : 1.0_f32), littleEndian)
    }

    result.add(LinearTile)
    result.add(LinearTile)
    return #move result
}

#test
{
    const Samples: [12] u16 = [128, 256, 512, 256, 512, 1024, 300, 600, 900, 1024, 512, 256]
    var decoded: [12] u16
    expect Raw.decodeDngLosslessJpegRgbInto(decoded, LinearTile, 12, 2, 2)
    Swag.require(Memory.compare(decoded.buffer, Samples.buffer, #sizeof(Samples)) == 0)
}

#test
{
    for littleEndian in [true, false]
    {
        var fixture = makeLinearDng(littleEndian)
        let name    = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-dng-linear-%.dng", Guid128.random()))
        defer discard catch File.delete(name)
        expect File.writeAllBytes(name, fixture.toSlice())
        let full = expect Raw.loadPreview(name)
        Swag.require(full.format == .Developed and
                     full.orientation == 6 and
                     full.encodedBytes == LinearTile.count * 2)
        Swag.require(full.image.width == 2 and full.image.height == 1)
        const Expected: [6] u8 = [99, 71, 49, 137, 99, 71]
        Swag.require(Memory.compare(full.image.pixels.storage(), Expected.buffer, Expected.count) == 0)

        let header = expect Raw.loadPreview(name, {decodePixels: false}, rasterSide: 1)
        Swag.require(header.image.width == 1 and header.image.height == 1 and header.image.pixels.isEmpty())
        let reduced = expect Raw.loadPreview(name, rasterSide: 1)
        Swag.require(reduced.image.width == 1 and reduced.image.height == 1)
        Swag.require(Memory.compare(reduced.image.pixels.storage(), Expected.buffer + 3, 3) == 0)

        var rejected = false
        discard catch Raw.loadPreview(name, {maxDecodedBytes: 3}, rasterSide: 1)
        {
            Swag.require(Swag.err is UnsupportedFormatError)
            rejected = true
        }

        Swag.require(rejected)
    }
}
