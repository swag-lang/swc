#global if #command == Swag.CompilerCommand.Test

using Swag, Core, Core.Errors

private func storeXwdWord(data: [..] u8, offset: u64, value: u32)
{
    data[offset]     = cast(u8, value >> 24)
    data[offset + 1] = cast(u8, (value >> 16) & 255)
    data[offset + 2] = cast(u8, (value >> 8) & 255)
    data[offset + 3] = cast(u8, value & 255)
}

private func makeXwdHeader(width, height, depth, bits, stride, visual: u32, bigEndian = true, colors = 0_u32)->Array!{u8}
{
    var data: Array!{u8}
    data.resize(104)
    data[100] = 'x'
    data[101] = 'w'
    data[102] = 'd'
    let header = data.toSlice()
    storeXwdWord(header, 0, 104)
    storeXwdWord(header, 4, 7)
    storeXwdWord(header, 8, 2)
    storeXwdWord(header, 12, depth)
    storeXwdWord(header, 16, width)
    storeXwdWord(header, 20, height)
    storeXwdWord(header, 28, bigEndian ? 1 : 0)
    storeXwdWord(header, 32, 32)
    storeXwdWord(header, 36, 1)
    storeXwdWord(header, 40, 32)
    storeXwdWord(header, 44, bits)
    storeXwdWord(header, 48, stride)
    storeXwdWord(header, 52, visual)
    storeXwdWord(header, 76, colors)
    return data
}

private func requireXwdFailure(bytes: [..] const u8, options: DecodeOptions = {})
{
    var errorOutcome: Swag.Error
    catch { discard try Image.decode("invalid.xwd", bytes, options) } into errorOutcome
    Swag.require(errorOutcome.value() != null)
}

// Packed big-endian RGB skips the window name and scanline padding.
#test
{
    var data = makeXwdHeader(2, 2, 24, 24, 8, 5)
    storeXwdWord(data.toSlice(), 56, 0xFF0000)
    storeXwdWord(data.toSlice(), 60, 0xFF00)
    storeXwdWord(data.toSlice(), 64, 0xFF)
    const Rows: [16] u8 = [1, 2, 3, 4, 5, 6, 223, 224, 7, 8, 9, 10, 11, 12, 225, 226]
    data.add(Rows)

    Swag.require(Image.canLoad("UPPER.XWD"))
    let image = expect Image.decode("packed.xwd", data.toSlice())
    Swag.require(image.width == 2 and image.height == 2 and image.pixelFormat == .RGB8)
    const Expected: [12] u8 = [7, 8, 9, 10, 11, 12, 1, 2, 3, 4, 5, 6]
    Swag.require(Memory.compare(image.pixels.storage(), Expected.buffer, Expected.count) == 0)

    let probe = expect Image.decode("packed.xwd", data.toSlice(), {decodePixels: false})
    Swag.require(probe.width == 2 and probe.height == 2 and probe.pixelFormat == .RGB8)
    Swag.require(not probe.isValid())
    requireXwdFailure(data.toSlice(), {maxPixels: 3})
    requireXwdFailure(data.toSlice(), {maxDecodedBytes: 11})
    requireXwdFailure(data.toSlice()[0 until data.count - 1])

    data[31] = 0
    let little = expect Image.decode("packed-bgr.xwd", data.toSlice())
    Swag.require(little.pixelFormat == .BGR8)
    Swag.require(Memory.compare(little.pixels.storage(), Expected.buffer, Expected.count) == 0)
}

// Pixel byte order governs the payload independently of the big-endian header.
#test
{
    var data = makeXwdHeader(3, 1, 16, 16, 8, 4, bigEndian: false)
    storeXwdWord(data.toSlice(), 56, 0xF800)
    storeXwdWord(data.toSlice(), 60, 0x07E0)
    storeXwdWord(data.toSlice(), 64, 0x001F)
    const Row: [8] u8 = [0x00, 0xF8, 0xE0, 0x07, 0x1F, 0x00, 133, 134]
    data.add(Row)

    let image = expect Image.decode("rgb565.xwd", data.toSlice())
    const Expected: [9] u8 = [255, 0, 0, 0, 255, 0, 0, 0, 255]
    Swag.require(Memory.compare(image.pixels.storage(), Expected.buffer, Expected.count) == 0)
}

// Indexed pixels refer to stored color numbers, independent of their order in the file.
#test
{
    var data = makeXwdHeader(2, 1, 8, 8, 4, 3, colors: 2)
    const Colors: [24] u8 = [
        0, 0, 0, 5, 10, 10, 20, 20, 30, 30, 7, 0,
        0, 0, 0, 2, 40, 40, 50, 50, 60, 60, 7, 0]
    const Row: [4] u8 = [5, 2, 201, 202]
    data.add(Colors)
    data.add(Row)
    let image = expect Image.decode("indexed.xwd", data.toSlice())
    const Expected: [6] u8 = [10, 20, 30, 40, 50, 60]
    Swag.require(Memory.compare(image.pixels.storage(), Expected.buffer, Expected.count) == 0)

    data[128] = 7
    requireXwdFailure(data.toSlice())
    data[128] = 5
    data[119] = 5
    requireXwdFailure(data.toSlice())
}

// Invalid header arithmetic, overlapping masks, and unsupported pixmap kinds fail.
#test
{
    var data = makeXwdHeader(5, 1, 24, 32, 24, 4, bigEndian: false)
    storeXwdWord(data.toSlice(), 56, 0xFF0000)
    storeXwdWord(data.toSlice(), 60, 0xFF00)
    storeXwdWord(data.toSlice(), 64, 0xFF)

    // Width five exercises one SIMD block and a scalar tail. The unused byte is ignored.
    const Row: [24] u8 = [
        40, 100, 210, 11, 64, 32, 17, 81, 5, 11, 19, 111,
        12, 14, 16, 201, 88, 85, 82, 255, 7, 8, 9, 10]
    data.add(Row)
    let image = expect Image.decode("bgrx.xwd", data.toSlice())
    const Expected: [15] u8 = [210, 100, 40, 17, 32, 64, 19, 11, 5, 16, 14, 12, 82, 85, 88]
    Swag.require(Memory.compare(image.pixels.storage(), Expected.buffer, Expected.count) == 0)

    data[66] = 0xFF
    requireXwdFailure(data.toSlice())
    data[66] = 0
    data[51] = 3
    requireXwdFailure(data.toSlice())
    data[51] = 24
    data[11] = 1
    requireXwdFailure(data.toSlice())
    data[11] = 2
    data[3]  = 99
    requireXwdFailure(data.toSlice())
}

// XWD output uses a fixed big-endian header and little-endian 32-bit BGR pixels.
#test
{
    var image  = Image.create(1, 2, .RGB8)
    let pixels = image.pixels.storage()

    // Image storage is bottom-up; serialized XWD rows are top-down.
    pixels[0] = 10
    pixels[1] = 20
    pixels[2] = 30
    pixels[3] = 40
    pixels[4] = 50
    pixels[5] = 60

    const ExpectedWords: [25] u32 = [
        101, 7, 2, 24, 1, 2, 0, 0,
        32, 0, 32, 32, 4, 4, 0x00FF0000, 0x0000FF00, 0x000000FF,
        8, 256, 0, 1, 2, 0, 0, 0]
    var expected: Array!{u8}
    expected.resize(109)
    for index in ExpectedWords.count
    {
        storeXwdWord(expected.toSlice(), cast(u64, index) * 4, ExpectedWords[index])
    }

    expected[100] = 0
    const Raster: [8] u8 = [60, 50, 40, 0, 30, 20, 10, 0]
    for index in Raster.count
    {
        expected[101 + index] = Raster[index]
    }

    Swag.require(Image.canSave("out.XWD"))
    let encoded = expect image.encodeToBytes("out.xwd")
    Swag.require(Slice.equals(encoded.toSlice(), expected.toSlice()))
    let decoded = expect Image.decode("out.xwd", encoded.toSlice())
    Swag.require(decoded.width == 1 and decoded.height == 2 and decoded.pixelFormat == .RGB8)
    Swag.require(Memory.compare(decoded.pixels.storage(), pixels, 6) == 0)
}

// Gray and BGR inputs are normalized into the same masked TrueColor layout.
#test
{
    let gray = Image.create(2, 1, .Gray8)
    gray.pixels[0] = 17
    gray.pixels[1] = 201
    let grayBytes   = expect gray.encodeToBytes("gray.xwd")
    let decodedGray = expect Image.decode("gray.xwd", grayBytes.toSlice())
    Swag.require(decodedGray.pixelFormat == .RGB8)
    Swag.require(decodedGray.pixels[0] == 17 and decodedGray.pixels[1] == 17 and decodedGray.pixels[2] == 17)
    Swag.require(decodedGray.pixels[3] == 201 and decodedGray.pixels[4] == 201 and decodedGray.pixels[5] == 201)

    let bgr = Image.create(2, 1, .BGR8)
    bgr.pixels[0] = 30
    bgr.pixels[1] = 20
    bgr.pixels[2] = 10
    bgr.pixels[3] = 60
    bgr.pixels[4] = 50
    bgr.pixels[5] = 40
    let bgrBytes   = expect bgr.encodeToBytes("bgr.xwd")
    let decodedBgr = expect Image.decode("bgr.xwd", bgrBytes.toSlice())
    const BgrExpected: [6] u8 = [10, 20, 30, 40, 50, 60]
    Swag.require(Memory.compare(decodedBgr.pixels.storage(), BgrExpected.buffer, BgrExpected.count) == 0)

    let alpha = Image.create(1, 1, .RGBA8)
    var issue: Swag.Error
    discard catch alpha.encodeToBytes("alpha.xwd") into issue
    Swag.require(issue.value() is UnsupportedFormatError)

    discard catch gray.encodeToBytes("options.xwd", Jpg.EncodeOptions{}) into issue
    Swag.require(issue.value() is BadParameterError)
}

// A real Filesamples XWD opens and survives a lossless decode-encode-decode cycle.
#test
{
    let bytes = expect File.readAllBytes(getTestFixturePath("filesamples-sample.xwd"))
    Swag.require(Image.canLoad("fixture.xwd"))
    let original = expect Image.decode("fixture.xwd", bytes.toSlice())
    Swag.require(original.width == 640 and original.height == 426 and original.pixelFormat == .RGB8)
    let encoded = expect original.encodeToBytes("roundtrip.xwd")
    let decoded = expect Image.decode("roundtrip.xwd", encoded.toSlice())
    Swag.require(decoded.width == original.width and decoded.height == original.height)
    Swag.require(decoded.pixelFormat == .RGB8)
    Swag.require(Memory.compare(decoded.pixels.storage(), original.pixels.storage(), original.byteCount) == 0)
}
