#global if #command == Swag.CompilerCommand.Test

using Swag, Core, Core.Errors

private func pictWord(bytes: [..] u8, at: u64, value: u16)
{
    bytes[at]     = cast(u8, value >> 8)
    bytes[at + 1] = cast(u8, value & 255)
}

private func pictRect(bytes: [..] u8, at: u64, width, height: u16)
{
    pictWord(bytes, at + 4, height)
    pictWord(bytes, at + 6, width)
}

private func makePict(width, height, count: u16, headerOffset = 0_u64)->Array!{u8}
{
    var result: Array!{u8}
    result.resize(headerOffset + 122)
    let bytes = result.toSlice()[headerOffset until result.count]
    pictRect(bytes, 2, width, height)
    pictWord(bytes, 10, 0x0011)
    pictWord(bytes, 12, 0x02FF)
    pictWord(bytes, 14, 0x0C00)
    pictWord(bytes, 16, 0xFFFE)
    pictWord(bytes, 40, 0x0001)
    pictWord(bytes, 42, 10)
    pictRect(bytes, 44, width, height)
    pictWord(bytes, 52, 0x009A)
    pictWord(bytes, 58, 0x8000 | width * 4)
    pictRect(bytes, 60, width, height)
    pictWord(bytes, 70, 4)
    pictWord(bytes, 84, 16)
    pictWord(bytes, 86, 32)
    pictWord(bytes, 88, count)
    pictWord(bytes, 90, 8)
    pictRect(bytes, 104, width, height)
    pictRect(bytes, 112, width, height)
    pictWord(bytes, 120, 64)
    return result
}

private func endPict(data: *Array!{u8})
{
    if data.count & 1
    {
        data.add(0)
    }

    const End: [2] u8 = [0, 0xFF]
    data.add(End)
}

// Headerless raster, a SIMD block and a tail, with literals, runs and a PackBits no-op.
#test
{
    var data = makePict(17, 2, 3)
    const Top: [8] u8 = [7, 240, 10, 240, 20, 240, 30, 0x80]
    data.add(Top)
    data.add(52)
    data.add(50)
    for value in 51
    {
        data.add(cast(u8, 80 + value))
    }

    endPict(ref data)

    Swag.require(Image.canLoad("PHOTO.PICT") and Image.canLoad("photo.pct"))
    let image = expect Image.decode("direct.pct", data.toSlice())
    Swag.require(image.width == 17 and image.height == 2 and image.pixelFormat == .RGB8)
    for x in 17_u64
    {
        let values = image.pixels.storage() + x * 3
        Swag.require(values[0] == 80 + x and values[1] == 97 + x and values[2] == 114 + x)
        Swag.require(values[51] == 10 and values[52] == 20 and values[53] == 30)
    }

    let probe = expect Image.decode("direct.pict", data.toSlice(), {decodePixels: false})
    Swag.require(probe.width == 17 and probe.height == 2 and probe.pixelFormat == .RGB8 and not probe.isValid())

    var outcome: Swag.Error
    catch { discard try Image.decode("direct.pict", data.toSlice(), {maxPixels: 33}) } into outcome
    Swag.require(outcome.value() is UnsupportedFormatError)
    catch { discard try Image.decode("direct.pict", data.toSlice()[0 until data.count - 1]) } into outcome
    Swag.require(outcome.value() is InvalidFormatError)
    data[123] = 0x81
    catch { discard try Image.decode("direct.pict", data.toSlice()) } into outcome
    Swag.require(outcome.value() is InvalidFormatError)
}

// With the file header, a two-byte row length and four stored A/R/G/B planes.
#test
{
    var data = makePict(67, 1, 4, 512)
    const Row: [10] u8 = [0, 8, 190, 160, 190, 4, 190, 5, 190, 6]
    data.add(Row)
    endPict(ref data)
    let image = expect Image.decode("alpha.pict", data.toSlice())
    Swag.require(image.width == 67 and image.height == 1 and image.pixelFormat == .RGBA8)
    for x in 67_u64
    {
        let value = image.pixels.storage() + x * 4
        Swag.require(value[0] == 4 and value[1] == 5 and value[2] == 6 and value[3] == 160)
    }
}

// Some RGB writers choose a one-byte prefix when width * 3 fits, regardless of rowBytes.
#test
{
    var data = makePict(67, 1, 3)
    const Row: [7] u8 = [6, 190, 40, 190, 50, 190, 60]
    data.add(Row)
    endPict(ref data)
    let image = expect Image.decode("short-prefix.pict", data.toSlice())
    let value = image.pixels.storage() + 66 * 3
    Swag.require(value[0] == 40 and value[1] == 50 and value[2] == 60)
}
