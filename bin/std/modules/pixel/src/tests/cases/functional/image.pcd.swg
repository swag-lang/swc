#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

const FixtureOffset = 96 * 2048
const FixtureWidth = 768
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

    source[0] = 64
    source[1] = 65
    source[FixtureWidth] = 70
    source[FixtureWidth + 1] = 71
    source[FixtureWidth * 2] = 120
    source[FixtureWidth * 2 + 1] = 200
    source[FixtureWidth * 5 / 2] = 115
    source[FixtureWidth * 5 / 2 + 1] = 155
    source[FixtureWidth * 5] = 160
    source[FixtureWidth * 5 + 1] = 140
    source[FixtureWidth * 11 / 2] = 145
    source[FixtureWidth * 11 / 2 + 1] = 185
    return result
}

func matchesPixel(image: const *Image, x, y: u64, rgb: const [..] u8)->bool
{
    let w = cast(u64, image.width)
    let h = cast(u64, image.height)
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
    catch { discard try Image.decode("scan.pcd", header.toSlice(), {maxPixels: 100}) } as error
    Swag.require(error.value() is UnsupportedFormatError)
    catch { discard try Image.decode("scan.pcd", header.toSlice()) } as error
    Swag.require(error.value() is InvalidFormatError)
}

// Bilinear chroma uses one rounding on diagonal neighbors, including after a quarter turn.
#test
{
    for rotation in 4
    {
        let bytes = photoCdFixture(cast(u8, rotation))
        let image = expect Image.decode("scan.pcd", bytes.toSlice())
        let w = cast(u64, image.width)
        let h = cast(u64, image.height)
        Swag.require(w == (rotation & 1 ? 512 : 768) and h == (rotation & 1 ? 768 : 512))
        switch rotation
        {
        case 0:
            Swag.require(matchesPixel(&image, 0, 0, [35_u8, 91, 5]))
            Swag.require(matchesPixel(&image, 1, 0, [62_u8, 65, 72]))
            Swag.require(matchesPixel(&image, 0, 1, [61_u8, 80, 44]))
            Swag.require(matchesPixel(&image, 1, 1, [89_u8, 63, 69]))
        case 1:
            Swag.require(matchesPixel(&image, 0, h - 1, [35_u8, 91, 5]))
            Swag.require(matchesPixel(&image, 1, h - 2, [89_u8, 63, 69]))
        case 2:
            Swag.require(matchesPixel(&image, w - 1, h - 1, [35_u8, 91, 5]))
            Swag.require(matchesPixel(&image, w - 2, h - 2, [89_u8, 63, 69]))
        case 3:
            Swag.require(matchesPixel(&image, w - 1, 0, [35_u8, 91, 5]))
            Swag.require(matchesPixel(&image, w - 2, 1, [89_u8, 63, 69]))
        }
        Swag.require(matchesPixel(&image, 10, 10, [128_u8, 128, 128]))
    }
}

#test
{
    var header = photoCdFixture(0, withPixels: false)
    header[2048] = 0
    var error: Swag.Error
    catch { discard try Image.decode("bad.pcd", header.toSlice(), {decodePixels: false}) } as error
    Swag.require(error.value() is InvalidFormatError)

    header[2048] = 'P'
    header[0x0E09] = 2
    catch { discard try Image.decode("audio.pcd", header.toSlice(), {decodePixels: false}) } as error
    Swag.require(error.value() is UnsupportedFormatError)
}
