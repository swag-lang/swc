#global if #command == Swag.CompilerCommand.Test

using Swag, Core, Core.Errors

private func sgiHeader(width, height, channels: u16, sampleBytes, storage: u8, tables = 0_u64)->Array!{u8}
{
    var bytes: Array!{u8}
    bytes.resize(512 + tables)
    let words = cast([*] u16, bytes.storage())
    words[0] = Math.nativeToBigEndian(474_u16)
    bytes[2] = storage
    bytes[3] = sampleBytes
    words[2] = Math.nativeToBigEndian(channels > 1 ? 3_u16 : 2_u16)
    words[3] = Math.nativeToBigEndian(width)
    words[4] = Math.nativeToBigEndian(height)
    words[5] = Math.nativeToBigEndian(channels)
    return #move bytes
}

private func addSgiRow(file: *Array!{u8}, row, rowCount: u64, data: [..] const u8)
{
    let cells = cast([*] u32, file.storage() + 512)
    cells[row] = Math.nativeToBigEndian(cast(u32, file.count))
    cells[row + rowCount] = Math.nativeToBigEndian(cast(u32, data.count))
    file.add(data)
}

// Verbatim planar RGB is bottom-up and can use each common extension.
#test
{
    var bytes = sgiHeader(2, 2, 3, 1, 0)
    const Data: [12] u8 = [11, 12, 13, 14, 21, 22, 23, 24, 31, 32, 33, 34]
    bytes.add(Data)

    for name in ["planes.sgi", "planes.RGB", "planes.rgba", "planes.bw"]
    {
        Swag.require(Image.canLoad(name))
        let image = expect Image.decode(name, bytes.toSlice())
        const Expected: [12] u8 = [11, 21, 31, 12, 22, 32, 13, 23, 33, 14, 24, 34]
        Swag.require(image.width == 2 and image.height == 2 and image.pixelFormat == .RGB8)
        Swag.require(Memory.compare(image.pixels.storage(), Expected.buffer, Expected.count) == 0)
    }

    let probe = expect Image.decode("planes.sgi", bytes.toSlice(), DecodeOptions{decodePixels: false})
    Swag.require(probe.width == 2 and
                 probe.height == 2 and
                 probe.pixelFormat == .RGB8 and
                 probe.pixels.count == 0)
}

// Indexed scanline addresses can be in a different order than their logical rows.
#test
{
    var bytes = sgiHeader(3, 2, 1, 1, 1, 16)
    const Top:    [3] u8 = [3, 200, 0]
    const Bottom: [5] u8 = [0x83, 11, 22, 33, 0]
    addSgiRow(ref bytes, 1, 2, Top)
    addSgiRow(ref bytes, 0, 2, Bottom)
    const Expected: [6] u8 = [11, 22, 33, 200, 200, 200]
    let image = expect Image.decode("reordered.bw", bytes.toSlice())
    Swag.require(image.width == 3 and image.height == 2 and image.pixelFormat == .Gray8)
    Swag.require(Memory.compare(image.pixels.storage(), Expected.buffer, Expected.count) == 0)
}

// Sixteen-bit RGBA RLE preserves full values and uses samples, not bytes, as run counts.
#test
{
    var bytes = sgiHeader(2, 1, 4, 2, 1, 32)
    const R: [8] u8 = [0, 0x82, 0x12, 0x34, 0x23, 0x45, 0, 0]
    const G: [6] u8 = [0, 2, 0x34, 0x56, 0, 0]
    const B: [6] u8 = [0, 2, 0x45, 0x67, 0, 0]
    const A: [8] u8 = [0, 0x82, 0x56, 0x78, 0xEF, 0xFE, 0, 0]
    addSgiRow(ref bytes, 0, 4, R)
    addSgiRow(ref bytes, 1, 4, G)
    addSgiRow(ref bytes, 2, 4, B)
    addSgiRow(ref bytes, 3, 4, A)
    let image = expect Image.decode("words.rgba", bytes.toSlice())
    const Expected: [8] u16 = [0x1234, 0x3456, 0x4567, 0x5678, 0x2345, 0x3456, 0x4567, 0xEFFE]
    Swag.require(image.width == 2 and image.height == 1 and image.pixelFormat == .RGBA16)
    Swag.require(Memory.compare(image.pixels.storage(), Expected.buffer, 16) == 0)
}

// Color interleaving agrees with scalar samples across a vector block and odd tail.
#test
{
    const Width = 17_u16
    var bytes = sgiHeader(Width, 1, 3, 2, 0)
    for channel in 3
    {
        for x in Width
        {
            let value = cast(u16, 0x1000 * (channel + 1) + x * 257)
            bytes.add(cast(u8, value >> 8))
            bytes.add(cast(u8, value & 255))
        }
    }

    let image = expect Image.decode("wide.rgb", bytes.toSlice())
    Swag.require(image.pixelFormat == .RGB16 and image.width == Width)
    let words = cast([*] const u16, image.pixels.storage())
    for x in Width
    {
        for channel in 3
        {
            Swag.require(words[x * 3 + channel] == 0x1000 * (channel + 1) + x * 257)
        }
    }
}

// Bounds on image storage, scanline ranges, run length and terminators are checked.
#test
{
    var file = sgiHeader(1, 1, 1, 1, 1, 8)
    const Row: [3] u8 = [1, 113, 0]
    addSgiRow(ref file, 0, 1, Row)
    var outcome: Swag.Error
    catch { discard try Image.decode("large.sgi", file.toSlice(), DecodeOptions{maxInputBytes: 512}) } into outcome
    Swag.require(outcome.value() is UnsupportedFormatError)
    catch { discard try Image.decode("short.sgi", file.toSlice()[0 until file.count - 1]) } into outcome
    Swag.require(outcome.value() is InvalidFormatError)

    file[520] = 2
    catch { discard try Image.decode("long-run.sgi", file.toSlice()) } into outcome
    Swag.require(outcome.value() is InvalidFormatError)

    file[520] = 1
    file[522] = 1
    catch { discard try Image.decode("no-terminator.sgi", file.toSlice()) } into outcome
    Swag.require(outcome.value() is InvalidFormatError)

    let cells = cast([*] u32, file.storage() + 512)
    cells[0] = Math.nativeToBigEndian(512_u32)
    catch { discard try Image.decode("header-row.sgi", file.toSlice()) } into outcome
    Swag.require(outcome.value() is InvalidFormatError)
}

#test
{
    const Counts: [15] u8 = [1, 2, 3, 4, 5, 7, 8, 15, 16, 17, 31, 32, 63, 64, 127]
    var row:   Array!{u8}
    var width: u16
    for count, index in Counts
    {
        width += count
        row.add(count)
        row.add(cast(u8, 7 + index * 17))
    }

    row.add(0)

    var bytes = sgiHeader(width, 1, 1, 1, 1, 8)
    addSgiRow(ref bytes, 0, 1, row.toSlice())
    let image = expect Image.decode("repeating.bw", bytes.toSlice())
    Swag.require(image.width == width and image.height == 1 and image.pixelFormat == .Gray8)
    var offset: u64
    for count, index in Counts
    {
        let expected = cast(u8, 7 + index * 17)
        for x in count
        {
            Swag.require(image.pixels[offset + x] == expected)
        }

        offset += count
    }
}

// A complete indexed row can end at its packet boundary, as in FFmpeg output.
#test
{
    var rgb = sgiHeader(3, 2, 1, 1, 1, 16)
    addSgiRow(ref rgb, 0, 2, [3_u8, 177])
    addSgiRow(ref rgb, 1, 2, [0x83_u8, 31, 59, 173])
    let gray = expect Image.decode("scanlines.bw", rgb.toSlice())
    const Expected: [6] u8 = [177, 177, 177, 31, 59, 173]
    Swag.require(Slice.equals(gray.pixels.toSlice(), Expected))

    var words = sgiHeader(2, 1, 1, 2, 1, 8)
    addSgiRow(ref words, 0, 1, [0_u8, 2, 0xA1, 0xB2])
    let decoded = expect Image.decode("words.sgi", words.toSlice())
    let samples = cast([*] const u16, decoded.pixels.storage())
    Swag.require(samples[0] == 0xA1B2 and samples[1] == 0xA1B2)

    var incomplete = sgiHeader(3, 1, 1, 1, 1, 8)
    addSgiRow(ref incomplete, 0, 1, [2_u8, 177])
    var error: Swag.Error
    discard catch Image.decode("short-row.sgi", incomplete.toSlice()) into error
    Swag.require(error.value() is InvalidFormatError)
}
