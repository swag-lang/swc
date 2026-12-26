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
        let name    = makeTempImagePath(".dng", prefix: "swag-dng-linear-")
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
        discard catch Raw.loadPreview(name, {maxDecodedBytes: 3}, rasterSide: 1) as e
        {
            Swag.require(e is UnsupportedFormatError)
            rejected = true
        }

        Swag.require(rejected)
    }
}

const WideTile = 256_u32

struct LinearBits
{
    bytes: *Array!{u8}
    value: u64
    count: u32
}

impl LinearBits
{
    mtd add(value: u32, count: u32)
    {
        .value = (.value << count) | value
        .count += count
        while .count >= 8
        {
            .count -= 8
            let byte = cast(u8, (.value >> .count) & 255)
            .bytes.add(byte)
            if byte == 0xFF
            {
                .bytes.add(0)
            }
        }

        .value &= (1_u64 << .count) - 1
    }
}

// Returns the sample of a picture of four by four tiles, whose colors tell the tile and the place inside.
func wideSampleAt(column, row, plane: u32)->s32
{
    let index = row / WideTile * 4 + column / WideTile
    return cast(s32, (index * 150 + column % WideTile * (plane + 1) + row % WideTile * (3 - plane)) & 4095)
}

// Encodes the square of the picture that starts at `left` and `top`, with the tables of `LinearTile`.
func addWideTile(bytes: *Array!{u8}, left, top, side: u32)
{
    let start = bytes.count
    bytes.add(LinearTile[until 73])
    writeLinearValue(bytes.toSlice(), start + 45, 2, side, false)
    writeLinearValue(bytes.toSlice(), start + 47, 2, side, false)
    var bits = LinearBits{bytes: bytes}
    for y in side
    {
        for x in side
        {
            for plane in 3_u32
            {
                let before    = x ? wideSampleAt(left + x - 1, top + y, plane) : 0
                let above     = y ? wideSampleAt(left + x, top + y - 1, plane) : 0
                let predicted = x and y ? (before + above) >> 1 : (x ? before : (y ? above : 2048_s32))
                let change    = wideSampleAt(left + x, top + y, plane) - predicted
                var size      = 0_u32
                while Math.abs(change) >> size
                {
                    size += 1
                }

                bits.add(size, 5)
                bits.add(cast(u32, change < 0 ? change + (1_s32 << size) - 1 : change), size)
            }
        }
    }

    bits.add(127, 7)
    bytes.add([0xFF, 0xD9])
}

// Writes the picture in square tiles of `side`, and returns the name of its file.
func writeWideDng(side: u32)->String
{
    let across  = 4 * WideTile / side
    let tiles   = across * across
    var fixture = makeLinearDng(true)
    let tables  = cast(u32, fixture.count)
    fixture.resize(tables + tiles * 8)
    var first = 0_u32
    var size  = 0_u32
    for index in tiles
    {
        let start = cast(u32, fixture.count)
        addWideTile(ref fixture, index % across * side, index / across * side, side)
        first = start
        size  = cast(u32, fixture.count) - start
        writeLinearValue(fixture.toSlice(), tables + index * 4, 4, first, true)
        writeLinearValue(fixture.toSlice(), tables + (tiles + index) * 4, 4, size, true)
    }

    // The fields are in the order of 'makeLinearDng'. The place and the size of a lone tile are in their fields.
    let places: [2] u32     = tiles == 1 ? [first, size] : [tables, tables + tiles * 4]
    let values: [8] [3] u32 = [[1, 1, 1000], [2, 1, 1002], [8, 1, side], [9, 1, side], [10, tiles, places[0]], [11, tiles, places[1]], [6, 1, 1], [0, 1, 0]]
    for value in values
    {
        let at = 8 + 2 + cast(u64, value[0]) * 12
        writeLinearValue(fixture.toSlice(), at + 4, 4, value[1], true)
        writeLinearValue(fixture.toSlice(), at + 8, value[0] == 6 ? 2 : 4, value[2], true)
    }

    let name = makeTempImagePath(".dng", prefix: "swag-dng-linear-wide-")
    expect File.writeAllBytes(name, fixture.toSlice())
    return #move name
}

#test
{
    // Sixteen tiles, that several tasks decode, give the bytes of the same picture in one tile. The last ones leave the picture, and the
    // reduced sizes cut the tiles in uneven parts. The full size has samples that round one way or the other with the configuration, so it
    // has no fixed sum.
    let name = writeWideDng(WideTile)
    defer discard catch File.delete(name)
    let whole = writeWideDng(WideTile * 4)
    defer discard catch File.delete(whole)
    const Sizes: [3] [4] u32 = [[0, 500, 501, 0], [200, 250, 251, 1887508552], [3, 3, 3, 2341581416]]
    for size in Sizes
    {
        let made     = expect Raw.loadPreview(name, rasterSide: size[0])
        let expected = expect Raw.loadPreview(whole, rasterSide: size[0])
        Swag.require(made.image.width == size[1] and made.image.height == size[2])
        Swag.require(made.image.pixels.toSlice() == expected.image.pixels.toSlice())
        Swag.require(not size[3] or Hash.Crc32.compute(made.image.pixels.toSlice()) == size[3])
    }
}
