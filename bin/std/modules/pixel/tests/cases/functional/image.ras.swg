using Swag, Core, Core.Errors

private func rasterFile(width, height, depth, kind: u32, raster: [..] const u8, map: maybe [..] const u8 = null)->Array!{u8}
{
    let length         = kind == 0 ? 0_u32 : cast(u32, raster.count)
    let mapCount       = map ? cast(u32, map.count) : 0_u32
    var words: [8] u32 = [0x59A6_6A95, width, height, depth, length, kind, mapCount ? 1_u32 : 0_u32, mapCount]
    for index in words.count
    {
        words[index] = Math.nativeToBigEndian(words[index])
    }

    var bytes: Array!{u8}
    bytes.resize(32)
    Memory.copy(bytes.storage(), words.buffer, 32)
    bytes.add(map)
    bytes.add(raster)
    return #move bytes
}

// The common RGB type has top-down rows and an even byte stride even for odd image widths.
#test
{
    const Samples:  [8] u8 = [201, 22, 33, 99, 14, 125, 246, 77]
    const Expected: [6] u8 = [14, 125, 246, 201, 22, 33]
    let bytes = rasterFile(1, 2, 24, 3, Samples)
    Swag.require(Image.canLoad("test.ras") and Image.canLoad("test.SUN") and Image.canLoad("test.sunras"))
    let image = expect Image.decode("odd.RAS", bytes.toSlice())
    Swag.require(image.width == 1 and image.height == 2 and image.pixelFormat == .RGB8)
    Swag.require(Memory.compare(image.pixels.storage(), Expected.buffer, Expected.count) == 0)

    let probe = expect Image.decode("odd.ras", bytes.toSlice(), DecodeOptions{decodePixels: false})
    Swag.require(probe.width == 1 and probe.height == 2 and probe.pixelFormat == .RGB8)
    Swag.require(probe.pixels.count == 0)
}

// Old-style rasters have no byte count. Both 32-bit component orders discard the leading pad.
#test
{
    const Samples:  [8] u8 = [10, 11, 12, 13, 30, 31, 32, 33]
    const Expected: [6] u8 = [11, 12, 13, 31, 32, 33]
    for kind in [0_u32, 1_u32, 3_u32]
    {
        let bytes = rasterFile(2, 1, 32, kind, Samples)
        let image = expect Image.decode("truecolor.ras", bytes.toSlice())
        let expectedFormat = kind == 3 ? PixelFormat.RGB8 : PixelFormat.BGR8
        Swag.require(image.width == 2 and image.height == 1 and image.pixelFormat == expectedFormat)
        Swag.require(Memory.compare(image.pixels.storage(), Expected.buffer, Expected.count) == 0)
    }
}

// One-bit samples use MSB order. Color maps consist of three planes, including for four-bit indices.
#test
{
    const Mono:         [2] u8 = [0xA0, 93]
    const ExpectedMono: [5] u8 = [0, 255, 0, 255, 255]
    let monoBytes = rasterFile(5, 1, 1, 1, Mono)
    let mono      = expect Image.decode("mono.sun", monoBytes.toSlice())
    Swag.require(mono.pixelFormat == .Gray8)
    Swag.require(Memory.compare(mono.pixels.storage(), ExpectedMono.buffer, ExpectedMono.count) == 0)

    const Map:      [9] u8 = [201, 22, 19, 39, 101, 193, 13, 33, 93]
    const Indices4: [2] u8 = [0x20, 0x1F]
    const Indices8: [4] u8 = [2, 0, 1, 255]
    const Expected: [9] u8 = [19, 193, 93, 201, 39, 13, 22, 101, 33]
    let bytes4 = rasterFile(3, 1, 4, 1, Indices4, Map)
    let bytes8 = rasterFile(3, 1, 8, 1, Indices8, Map)
    for bytes in [bytes4.toSlice(), bytes8.toSlice()]
    {
        let image = expect Image.decode("palette.sunras", bytes)
        Swag.require(image.pixelFormat == .RGB8 and image.width == 3 and image.height == 1)
        Swag.require(Memory.compare(image.pixels.storage(), Expected.buffer, Expected.count) == 0)
    }
}

// RLE covers the source padding and can cross scanlines. A zero run count escapes a literal 0x80.
#test
{
    const Samples:  [6] u8 = [1, 0x80, 0, 0x80, 5, 7]
    const Expected: [6] u8 = [7, 7, 7, 1, 128, 7]
    let bytes = rasterFile(3, 2, 8, 2, Samples)
    let image = expect Image.decode("rle.ras", bytes.toSlice())
    Swag.require(image.width == 3 and image.height == 2 and image.pixelFormat == .Gray8)
    Swag.require(Memory.compare(image.pixels.storage(), Expected.buffer, Expected.count) == 0)
}

// Encoded files often declare the size of the decoded raster, which can be above or below the encoded one.
#test
{
    const Long:  [3] u8 = [0x80, 5, 9]
    const Short: [9] u8 = [0x80, 0, 0x80, 0, 0x80, 0, 0x80, 0, 9]
    var bytes = rasterFile(6, 1, 8, 2, Long)
    deref cast(*u32, bytes.storage() + 16) = Math.nativeToBigEndian(6_u32)
    let image = expect Image.decode("long.ras", bytes.toSlice())
    Swag.require(image.pixels.count == 6 and image.pixels[0] == 9 and image.pixels[5] == 9)

    bytes = rasterFile(5, 1, 8, 2, Short)
    bytes.add(0_u8)
    deref cast(*u32, bytes.storage() + 16) = Math.nativeToBigEndian(6_u32)
    let escaped = expect Image.decode("short.ras", bytes.toSlice())
    Swag.require(escaped.pixels.count == 5 and escaped.pixels[3] == 0x80 and escaped.pixels[4] == 9)
}

// Literal blocks may end at an escape without consuming it or the next row.
#test
{
    const Samples: [42] u8 = [
        1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 0x80, 0, 17, 18, 19,
        21, 22, 23, 24, 0x80, 0, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39]
    const Expected: [40] u8 = [
        21, 22, 23, 24, 128, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39,
        1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 128, 17, 18, 19]
    let bytes = rasterFile(20, 2, 8, 2, Samples)
    let image = expect Image.decode("literal-blocks.ras", bytes.toSlice())
    Swag.require(Memory.compare(image.pixels.storage(), Expected.buffer, Expected.count) == 0)
}

// Geometry must fit configured limits, and incomplete or oversized runs must fail without an image.
#test
{
    const Raw: [4] u8 = [10, 20, 30, 0]
    let raw = rasterFile(1, 1, 24, 1, Raw)
    requireError(try Image.decode("limited.ras", raw.toSlice(), DecodeOptions{maxDecodedBytes: 2}), UnsupportedFormatError)
    requireError(try Image.decode("limited.ras", raw.toSlice(), DecodeOptions{maxInputBytes: 32}), UnsupportedFormatError)

    let truncated = raw.toSlice()[0 until raw.count - 1]
    requireError(try Image.decode("truncated.ras", truncated), InvalidFormatError)

    const Missing: [3] u8 = [1, 0x80, 4]
    const Excess:  [3] u8 = [0x80, 4, 7]
    for raster in [Missing, Excess]
    {
        let encoded = rasterFile(3, 1, 8, 2, raster)
        requireError(try Image.decode("bad-run.ras", encoded.toSlice()), InvalidFormatError)
    }

    const InvalidIndex: [2] u8 = [1, 0]
    const SingleColor:  [3] u8 = [11, 12, 13]
    let encoded = rasterFile(1, 1, 8, 1, InvalidIndex, SingleColor)
    requireError(try Image.decode("bad-index.ras", encoded.toSlice()), InvalidFormatError)
}

// RGB RAS output is byte-exact, uses big-endian headers, top-down rows, and even row strides.
#test
{
    const Stored: [6] u8 = [14, 125, 246, 201, 22, 33]
    const Raster: [8] u8 = [201, 22, 33, 0, 14, 125, 246, 0]
    let expected = rasterFile(1, 2, 24, 3, Raster)
    let image    = Image.create(1, 2, .RGB8, Stored)
    for name in ["image.ras", "image.sun", "image.sunras"]
    {
        Swag.require(Image.canSave(name))
        let encoded = expect image.encodeToBytes(name)
        Swag.require(Slice.equals(encoded.toSlice(), expected.toSlice()))
        let decoded = expect Image.decode(name, encoded.toSlice())
        Swag.require(decoded.pixelFormat == .RGB8 and decoded.width == 1 and decoded.height == 2)
        Swag.require(Slice.equals(decoded.pixels.toSlice(), image.pixels.toSlice()))
    }

    const BgrStored: [6] u8 = [246, 125, 14, 33, 22, 201]
    let bgrImage = Image.create(1, 2, .BGR8, BgrStored)
    let encoded  = expect bgrImage.encodeToBytes("bgr.ras")
    Swag.require(Slice.equals(encoded.toSlice(), expected.toSlice()))
    let decoded   = expect Image.decode("bgr.ras", encoded.toSlice())
    let converted = bgrImage.convertedTo(.RGB8)
    Swag.require(Slice.equals(decoded.pixels.toSlice(), converted.pixels.toSlice()))
}

// Gray8 uses the standard depth-eight, no-map form and even row padding.
#test
{
    const Stored: [6] u8 = [4, 5, 6, 1, 2, 3]
    const Raster: [8] u8 = [1, 2, 3, 0, 4, 5, 6, 0]
    let expected = rasterFile(3, 2, 8, 1, Raster)
    let image    = Image.create(3, 2, .Gray8, Stored)
    Swag.require(Image.canSave("gray.sunras"))
    let encoded = expect image.encodeToBytes("gray.sunras")
    Swag.require(Slice.equals(encoded.toSlice(), expected.toSlice()))
    let decoded = expect Image.decode("gray.sunras", encoded.toSlice())
    Swag.require(decoded.pixelFormat == .Gray8 and decoded.width == 3 and decoded.height == 2)
    Swag.require(Slice.equals(decoded.pixels.toSlice(), image.pixels.toSlice()))
}

// The encoder rejects alpha/indexed-like input and explicitly refuses RLE.
#test
{
    let rgba = Image.create(1, 1, .RGBA8, [1_u8, 2, 3, 255])
    requireError(try rgba.encodeToBytes("alpha.ras"), UnsupportedFormatError)

    let wide = Image.create(1, 1, .RGB16)
    requireError(try wide.encodeToBytes("wide.ras"), UnsupportedFormatError)

    let gray = Image.create(1, 1, .Gray8, [0_u8])
    requireError(try gray.encodeToBytes("rle.ras", Ras.EncodeOptions{rle: true}), UnsupportedFormatError)
}
