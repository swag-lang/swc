#global if #command == Swag.CompilerCommand.Test

using Swag, Core, Core.Errors

private func makeWpg(version: u8)->Array!{u8}
{
    const Header: [16] u8 = [255, 0x57, 0x50, 0x43, 16, 0, 0, 0, 1, 0x16, 0, 0, 0, 0, 0, 0]
    var result: Array!{u8}
    result.add(Header)
    result[10] = version
    return result
}

private func addRecord(data: *Array!{u8}, kind: u8, record: [..] const u8)
{
    let v2 = data[10] == 2
    if v2
    {
        data.add(4)
    }

    data.add(kind)
    if v2
    {
        data.add(0)
    }

    data.add(cast(u8, record.count))
    data.add(record)
}

// WPG1 canonical monochrome with an odd width and whole-scanline repeats.
#test
{
    var data = makeWpg(1)
    const Bitmap: [15] u8 = [9, 0, 3, 0, 1, 0, 75, 0, 75, 0, 2, 128, 128, 0, 2]
    addRecord(ref data, 0x0B, Bitmap)

    Swag.require(Image.canLoad("PHOTO.WPG"))
    let image = expect Image.decode("repeated.wpg", data.toSlice())
    Swag.require(image.width == 9 and image.height == 3 and image.pixelFormat == .RGB8)
    for y in 3_u64
    {
        let row = image.pixels.storage() + y * 27
        for x in 27_u64
        {
            Swag.require(row[x] == (x < 3 or x >= 24 ? 255 : 0))
        }
    }

    let probe = expect Image.decode("repeated.wpg", data.toSlice(), {decodePixels: false})
    Swag.require(probe.width == 9 and probe.height == 3 and not probe.isValid())
    var outcome: Swag.Error
    catch { discard try Image.decode("repeated.wpg", data.toSlice(), {maxPixels: 26}) } into outcome
    Swag.require(outcome.value() is UnsupportedFormatError)
    catch { discard try Image.decode("repeated.wpg", data.toSlice()[0 until data.count - 1]) } into outcome
    Swag.require(outcome.value() is InvalidFormatError)
    data[data.count - 1] = 3
    catch { discard try Image.decode("repeated.wpg", data.toSlice()) } into outcome
    Swag.require(outcome.value() is InvalidFormatError)
}

// WPG2 packed RGB rows are copied bottom-up. A later drawing record is irrelevant.
#test
{
    var data = makeWpg(2)
    const Bitmap: [18] u8 = [2, 0, 2, 0, 8, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]
    addRecord(ref data, 0x0E, Bitmap)
    addRecord(ref data, 0x0E, Bitmap)
    let image = expect Image.decode("unpacked.wpg", data.toSlice())
    const Expected: [12] u8 = [7, 8, 9, 10, 11, 12, 1, 2, 3, 4, 5, 6]
    Swag.require(image.width == 2 and image.height == 2 and image.pixelFormat == .RGB8)
    Swag.require(Memory.compare(image.pixels.storage(), Expected.buffer, Expected.count) == 0)

    data[12] = 1
    var outcome: Swag.Error
    catch { discard try Image.decode("encrypted.wpg", data.toSlice()) } into outcome
    Swag.require(outcome.value() is UnsupportedFormatError)
}

// Nonzero palette start, MSB-first 2-bit indices, and WPG2 inverse opacity.
#test
{
    var data = makeWpg(2)
    const Colors: [12] u8 = [2, 0, 2, 0, 10, 20, 30, 55, 40, 50, 60, 0]
    const Bitmap: [8] u8  = [2, 0, 1, 0, 2, 1, 0, 0xB0]
    addRecord(ref data, 0x0C, Colors)
    addRecord(ref data, 0x0E, Bitmap)
    let image = expect Image.decode("palette.wpg", data.toSlice())
    const Expected: [8] u8 = [10, 20, 30, 200, 40, 50, 60, 255]
    Swag.require(image.pixelFormat == .RGBA8)
    Swag.require(Memory.compare(image.pixels.storage(), Expected.buffer, Expected.count) == 0)
}

// WPG2 multibyte samples, extended runs, and the final scanline repeat convention.
#test
{
    var data = makeWpg(2)
    const Bitmap: [20] u8 = [3, 0, 3, 0, 8, 1, 0x7D, 3, 0, 10, 20, 30, 0x80, 40, 50, 60, 0xFD, 0, 0xFE, 2]
    addRecord(ref data, 0x0E, Bitmap)
    let image = expect Image.decode("packets.wpg", data.toSlice())
    const Expected: [9] u8 = [10, 20, 30, 40, 50, 60, 40, 50, 60]
    for row in 3_u64
    {
        Swag.require(Memory.compare(image.pixels.storage() + row * 9, Expected.buffer, Expected.count) == 0)
    }
}
