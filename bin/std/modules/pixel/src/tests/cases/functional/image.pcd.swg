#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

const FixtureOffset = 96 * 2048
const FixtureWidth  = 768
const FixtureHeight = 512

func photoCdFixture(rotation: u8, withPixels = true)->Array!{u8}
{
    var result: #returntype
    result.resize(withPixels ? FixtureOffset + FixtureWidth * FixtureHeight * 3 / 2 : 3 * 2048)
    let target = result.storage()
    Memory.copy(target + 2048, "PCD_IPI".buffer, 7)
    target[0x0E02] = rotation
    target[0x0E09] = 1
    if not withPixels
    {
        return result
    }

    let source = target + FixtureOffset
    for y in FixtureHeight / 2
    {
        let group = source + y * FixtureWidth * 3
        Memory.set(group, 128, FixtureWidth * 2)
        Memory.set(group + FixtureWidth * 2, 156, FixtureWidth / 2)
        Memory.set(group + FixtureWidth * 5 / 2, 137, FixtureWidth / 2)
    }

    source[0]                         = 64
    source[1]                         = 65
    source[FixtureWidth]              = 70
    source[FixtureWidth + 1]          = 71
    source[FixtureWidth * 2]          = 120
    source[FixtureWidth * 2 + 1]      = 200
    source[FixtureWidth * 5 / 2]      = 115
    source[FixtureWidth * 5 / 2 + 1]  = 155
    source[FixtureWidth * 5]          = 160
    source[FixtureWidth * 5 + 1]      = 140
    source[FixtureWidth * 11 / 2]     = 145
    source[FixtureWidth * 11 / 2 + 1] = 185
    return result
}

func matchesPixel(image: *const Image, x, y: u64, rgb: [..] const u8)->bool
{
    let w      = cast(u64, image.width)
    let h      = cast(u64, image.height)
    let offset = 3 * ((h - 1 - y) * w + x)
    return Memory.compare(image.pixels.storage() + offset, rgb.buffer, 3) == 0
}

#test
{
    let header = photoCdFixture(1, withPixels: false)
    Swag.require(Image.canLoad("scan.PCD"))
    let image = expect Image.decode("scan.pcd", header.toSlice(), {decodePixels: false})
    Swag.require(image.width == 512 and image.height == 768 and image.pixelFormat == .RGB8)
    Swag.require(image.pixels.isEmpty())

    var error: Swag.Error
    catch { discard try Image.decode("scan.pcd", header.toSlice(), {maxPixels: 100}) } into error
    Swag.require(error.value() is UnsupportedFormatError)
    catch { discard try Image.decode("scan.pcd", header.toSlice()) } into error
    Swag.require(error.value() is InvalidFormatError)
}

// Bilinear chroma uses one rounding on diagonal neighbors, including after a quarter turn.
#test
{
    for rotation in 4
    {
        let bytes = photoCdFixture(cast(u8, rotation))
        let image = expect Image.decode("scan.pcd", bytes.toSlice())
        let w     = cast(u64, image.width)
        let h     = cast(u64, image.height)
        Swag.require(w == (rotation & 1 ? 512 : 768) and h == (rotation & 1 ? 768 : 512))
        switch rotation
        {
        case 0:
            Swag.require(matchesPixel(ref image, 0, 0, [35_u8, 91, 5]))
            Swag.require(matchesPixel(ref image, 1, 0, [62_u8, 65, 72]))
            Swag.require(matchesPixel(ref image, 0, 1, [61_u8, 80, 44]))
            Swag.require(matchesPixel(ref image, 1, 1, [89_u8, 63, 69]))

        case 1:
            Swag.require(matchesPixel(ref image, 0, h - 1, [35_u8, 91, 5]))
            Swag.require(matchesPixel(ref image, 1, h - 2, [89_u8, 63, 69]))

        case 2:
            Swag.require(matchesPixel(ref image, w - 1, h - 1, [35_u8, 91, 5]))
            Swag.require(matchesPixel(ref image, w - 2, h - 2, [89_u8, 63, 69]))

        case 3:
            Swag.require(matchesPixel(ref image, w - 1, 0, [35_u8, 91, 5]))
            Swag.require(matchesPixel(ref image, w - 2, 1, [89_u8, 63, 69]))
        }

        Swag.require(matchesPixel(ref image, 10, 10, [128_u8, 128, 128]))
    }
}

#test
{
    var header = photoCdFixture(0, withPixels: false)
    header[2048] = 0
    var error: Swag.Error
    catch { discard try Image.decode("bad.pcd", header.toSlice(), {decodePixels: false}) } into error
    Swag.require(error.value() is InvalidFormatError)

    header[2048]   = 'P'
    header[0x0E09] = 2
    catch { discard try Image.decode("audio.pcd", header.toSlice(), {decodePixels: false}) } into error
    Swag.require(error.value() is UnsupportedFormatError)
}

#test
{
    let input  = photoCdFixture(1)
    var reader = expect ImageReader.decode("variants.pcd", input.toSlice())
    Swag.require(reader.info.representativeIndex == 2 and reader.info.frames.count == 3)
    for i in 3
    {
        let frame = reader.info.frames[i]
        Swag.require(frame.kind == .Variant and frame.width == 128 << i and frame.height == 192 << i)
        let image = expect reader.read(cast(u32, i))
        Swag.require(image.width == frame.width and image.height == frame.height and image.pixelFormat == .RGB8)
    }
}

#test
{
    const AlbumStart  = 5 * 2048
    const ThumbWidth  = 192
    const ThumbHeight = 128
    const ThumbBytes  = ThumbWidth * ThumbHeight * 3 / 2
    var bytes: Array!{u8}
    bytes.resize(AlbumStart + 2 * ThumbBytes)
    let target = bytes.storage()
    Memory.copy(target, "PCD_OPA".buffer, 7)
    target[11] = 2
    for index in 2
    {
        let start = target + AlbumStart + index * ThumbBytes
        for group in ThumbHeight / 2
        {
            let row = start + group * ThumbWidth * 3
            Memory.set(row, index == 0 ? 50_u8 : 180_u8, ThumbWidth * 2)
            Memory.set(row + ThumbWidth * 2, 156, ThumbWidth / 2)
            Memory.set(row + ThumbWidth * 5 / 2, 137, ThumbWidth / 2)
        }
    }

    var reader = expect ImageReader.decode("album.pcd", bytes.toSlice())
    Swag.require(reader.info.frames.count == 2 and reader.info.representativeIndex == 0)
    let first  = expect reader.read(0)
    let second = expect reader.read(1)
    Swag.require(reader.info.frames[0].kind == .Page and matchesPixel(ref first, 0, 0, [50_u8, 50, 50]))
    Swag.require(reader.info.frames[1].kind == .Page and matchesPixel(ref second, 0, 0, [180_u8, 180, 180]))

    var error: Swag.Error
    catch { discard try ImageReader.decode("album.pcd", bytes.toSlice(), {maxFrames: 1}) } into error
    Swag.require(error.value() is UnsupportedFormatError)
    let cut = bytes[until bytes.count - 1]
    catch { discard try ImageReader.decode("truncated.pcd", cut) } into error
    Swag.require(error.value() is InvalidFormatError)
}

func deltaFixtureRows(target: [*] u8, width, height, plane: u64)
{
    let rowBytes = 5 + width / 8
    for y in height
    {
        let packet = target + y * rowBytes
        let row    = plane == 0 ? y : y * 2
        let header = (plane << 14) | (row << 1)
        packet[0] = 0xFF
        packet[1] = 0xFF
        packet[2] = 0xFE
        packet[3] = cast(u8, header >> 8)
        packet[4] = cast(u8, header & 0xFF)
    }
}

// A one-bit code gives independent signed corrections to the expanded component planes.
#test
{
    const Sector   = 2048
    const Table4   = 388 * Sector
    const Data4    = 389 * Sector
    const Rows4    = 1024
    const End4     = Data4 + Rows4 * (5 + 1536 / 8)
    const Stop4    = (End4 + 5 + Sector - 1) / Sector
    const Table16  = (Stop4 + 12) * Sector
    const Data16   = (Stop4 + 14) * Sector
    const Chroma16 = Data16 + 2048 * (5 + 3072 / 8)
    const End16    = Chroma16 + 2 * 1024 * (5 + 1536 / 8)
    var bytes = photoCdFixture(0)
    bytes.resize(End16 + 5)
    let target = bytes.storage()
    target[0x0E02]       = 8
    target[0x0E03]       = cast(u8, Stop4 >> 8)
    target[0x0E04]       = cast(u8, Stop4 & 0xFF)
    target[Table4 + 4]   = 10
    target[Table16 + 4]  = 5
    target[Table16 + 9]  = 10
    target[Table16 + 14] = 248     // signed -8 Cr.
    deltaFixtureRows(target + Data4, 1536, Rows4, 0)
    deltaFixtureRows(target + Data16, 3072, 2048, 0)
    deltaFixtureRows(target + Chroma16, 1536, 1024, 2)
    deltaFixtureRows(target + Chroma16 + 1024 * (5 + 1536 / 8), 1536, 1024, 3)
    target[End4]      = 0xFF
    target[End4 + 1]  = 0xFF
    target[End4 + 2]  = 0xFE
    target[End4 + 3]  = 8
    target[End16]     = 0xFF
    target[End16 + 1] = 0xFF
    target[End16 + 2] = 0xFE
    target[End16 + 3] = 16

    var reader = expect ImageReader.decode("enhanced.pcd", bytes.toSlice())
    Swag.require(reader.info.representativeIndex == 2 and reader.info.frames.count == 5)
    let base4  = expect reader.read(3)
    let base16 = expect reader.read(4)
    Swag.require(base4.width == 1536 and
                 base4.height == 1024 and
                 matchesPixel(ref base4, 16, 16, [138_u8, 138, 138]))
    Swag.require(base16.width == 3072 and
                 base16.height == 2048 and
                 matchesPixel(ref base16, 16, 16, [133_u8, 146, 160]))

    target[Data4] = 0     // Break the first synchronization marker.
    var invalid = expect ImageReader.decode("broken-delta.pcd", bytes.toSlice())
    var error: Swag.Error
    catch { discard try invalid.read(3) } into error
    Swag.require(error.value() is InvalidFormatError)
}
