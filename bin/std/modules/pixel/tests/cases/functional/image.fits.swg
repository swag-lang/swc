#global private

using Core, Core.Errors

func fitsBytes(cards: [..] const string, samples: [..] const u8)->Array!{u8}
{
    const HeaderBytes = 2880_u64
    const CardBytes   = 80_u64
    var bytes: #returntype
    bytes.resize(HeaderBytes)
    Memory.set(bytes.storage(), ' ', HeaderBytes)
    for card in cards.count
    {
        let text = cards[card]
        Swag.require(text.count <= CardBytes)
        Memory.copy(bytes.storage() + card * CardBytes, text.buffer, text.count)
    }

    bytes.add(samples)
    return bytes
}

// FITS uses several common filename suffixes; each must reach the native decoder.
#test
{
    for name in ["sample.FITS", "sample.fit", "sample.fts", "sample.fz"]
    {
        Swag.require(Image.canLoad(name))
    }
}

// The common RGB image convention stores one whole plane per channel.
#test
{
    const Cards: [9] string = [
        "SIMPLE  = T", "BITPIX  = 8", "NAXIS   = 3", "NAXIS1  = 19", "NAXIS2  = 2",
        "NAXIS3  = 3", "CTYPE3  = 'RGB     '", "OBJECT  = 'Target/A' / object name", "END"]
    let probeBytes = fitsBytes(Cards, "")
    let probe      = expect Image.decode("probe.fts", probeBytes.toSlice(), {decodePixels: false})
    Swag.require(probe.width == 19 and probe.height == 2 and probe.pixelFormat == .RGB8)
    Swag.require(probe.pixels.isEmpty() and probe.metadata.count == 8)
    Swag.require(probe.metadata[7].isTag("OBJECT") and cast(string, probe.metadata[7].toSlice()) == "'Target/A'")

    const Pixels = 38_u64
    var planar: [3 * Pixels] u8
    for channel in 3
    {
        for pixel in Pixels
        {
            planar[channel * Pixels + pixel] = cast(u8, 41 * channel + pixel)
        }
    }

    let bytes = fitsBytes(Cards, planar)
    let image = expect Image.decode("planes.FITS", bytes.toSlice(), {decodeMetadata: false})
    Swag.require(image.pixelFormat == .RGB8 and image.metadata.isEmpty())
    for pixel in Pixels
    {
        Swag.require(image.pixels[pixel * 3] == pixel)
        Swag.require(image.pixels[pixel * 3 + 1] == 41 + pixel)
        Swag.require(image.pixels[pixel * 3 + 2] == 82 + pixel)
    }
}

// The published unsigned 16-bit convention retains the original sample precision.
#test
{
    const Cards: [6] string = [
        "SIMPLE  = T", "BITPIX  = 16", "NAXIS   = 1", "NAXIS1  = 3", "BZERO   = 32768", "END"]
    let bytes = fitsBytes(Cards, [0x80_u8, 0, 0, 0, 0x7F, 0xFF])
    let image = expect Image.decode("words.fit", bytes.toSlice())
    Swag.require(image.width == 3 and image.height == 1 and image.pixelFormat == .Gray16)
    let values = cast([*] const u16, image.pixels.storage())
    Swag.require(values[0] == 0 and values[1] == 32768 and values[2] == 65535)
}

// FITS physical values use BSCALE and BZERO, with undefined integer samples as NaN.
#test
{
    const Cards: [9] string = [
        "SIMPLE  = T", "BITPIX  = 16", "NAXIS   = 2", "NAXIS1  = 3", "NAXIS2  = 1",
        "BSCALE  = 2.5D-01", "BZERO   = 1.0", "BLANK   = 2", "END"]
    let bytes = fitsBytes(Cards, [0xFF_u8, 0xF8, 0, 8, 0, 2])
    let image = expect Image.decode("physical.fits", bytes.toSlice())
    Swag.require(image.pixelFormat == .GrayF32 and image.pixels.count == 12)
    let values = cast([*] const f32, image.pixels.storage())
    let blank  = cast([*] const u32, image.pixels.storage())[2]
    Swag.require(values[0] == -1 and values[1] == 3)
    Swag.require((blank & 0x7F80_0000) == 0x7F80_0000 and (blank & 0x007F_FFFF) != 0)
}

// Preview samples use the finite physical range and leave the ordinary scientific reading unchanged.
#test
{
    const Cards:   [5] string = ["SIMPLE  = T", "BITPIX  = -32", "NAXIS   = 1", "NAXIS1  = 5", "END"]
    const Samples: [20] u8    = [0xFF, 0x7F, 0xFF, 0xFF, 0, 0, 0, 0, 0x7F, 0x7F, 0xFF, 0xFF,
                                 0x7F, 0xC0, 0, 0, 0x7F, 0x80, 0, 0]
    let bytes = fitsBytes(Cards, Samples)
    let raw   = expect Image.decode("physical.fits", bytes.toSlice())
    let view  = expect Image.decode("display.fits", bytes.toSlice(), {useDisplayRange: true})
    let words = cast([*] const u32, raw.pixels.storage())
    Swag.require(words[0] == 0xFF7F_FFFF and
                 words[2] == 0x7F7F_FFFF and
                 words[3] == 0x7FC0_0000 and
                 words[4] == 0x7F80_0000)
    assertImage(view, 5, 1, .GrayF32)
    let pixels = cast([*] const f32, view.pixels.storage())
    Swag.require(pixels[0] == 0 and pixels[1] == 0.5 and pixels[2] == 1 and pixels[3] == 0 and pixels[4] == 0)
    var low, high: f32
    Swag.require(not readDisplayRange(raw.metadata.toSlice(), ref low, ref high))
    Swag.require(readDisplayRange(view.metadata.toSlice(), ref low, ref high))
    Swag.require(low == -Swag.F32.Max and high == Swag.F32.Max)

    let untagged = expect Image.decode("display.fits", bytes.toSlice(), {useDisplayRange: true, decodeMetadata: false})
    Swag.require(untagged.metadata.isEmpty() and Slice.equals(untagged.pixels.toSlice(), view.pixels.toSlice()))
}

// Floating-point data uses IEEE big-endian words.
#test
{
    const Cards: [5] string = [
        "SIMPLE  = T", "BITPIX  = -32", "NAXIS   = 1", "NAXIS1  = 2", "END"]
    let bytes  = fitsBytes(Cards, [0x3F_u8, 0x80, 0, 0, 0xC0, 0x20, 0, 0])
    let image  = expect Image.decode("float.fits", bytes.toSlice())
    let values = cast([*] const f32, image.pixels.storage())
    Swag.require(image.pixelFormat == .GrayF32 and values[0] == 1.0_f32 and values[1] == -2.5_f32)
}

// Identity scaling preserves the IEEE words in primary images and lossless tiles.
#test
{
    const Bits: [11] u32 = [0, 0x80000000, 0x7F800000, 0xFF800000, 0x7F801234, 0x7FC04321,
                            0x3F800000, 0xC0500000, 1, 0x80000001, 0x6C200000]
    const Cards: [5] string = ["SIMPLE  = T", "BITPIX  = -32", "NAXIS   = 1", "NAXIS1  = 11", "END"]
    let source = Swag.makeSlice(cast([*] const u8, Bits.buffer), Bits.count * 4)
    var raster: [Bits.count] u32
    for index in Bits.count
    {
        raster[index] = Math.nativeToBigEndian(Bits[index])
    }

    let file    = fitsBytes(Cards, Swag.makeSlice(cast([*] const u8, raster.buffer), source.count))
    let primary = expect Image.decode("float.fits", file.toSlice())
    Swag.require(primary.pixelFormat == .GrayF32 and Slice.equals(primary.pixels.toSlice(), source))

    let image = Image.create(1, 11, .GrayF32, source)
    for compression in [Fits.Compression.Gzip, .GzipShuffle]
    {
        let settings = Fits.EncodeOptions{compression, tileRows: 3}
        let encoded  = expect image.encodeToBytes("float.fz", settings)
        let decoded  = expect Image.decode("float.fz", encoded.toSlice())
        Swag.require(decoded.width == 1 and decoded.height == 11 and decoded.pixelFormat == .GrayF32)
        Swag.require(Slice.equals(decoded.pixels.toSlice(), source))
    }

    var color      = Image.create(5, 1, .RGBF32)
    let colorWords = cast([*] u32, color.pixels.storage())
    for index in color.byteCount / 4
    {
        colorWords[index] = Bits[index % Bits.count]
    }

    for name in ["color.fits", "color.fz"]
    {
        let encoded = expect color.encodeToBytes(name)
        let decoded = expect Image.decode(name, encoded.toSlice())
        Swag.require(decoded.width == 5 and decoded.height == 1 and decoded.pixelFormat == .RGBF32)
        Swag.require(Slice.equals(decoded.pixels.toSlice(), color.pixels.toSlice()))
    }
}

// Reject bad shapes and truncated data before allocating, even during normal loading.
#test
{
    const Cards: [6] string = [
        "SIMPLE  = T", "BITPIX  = 8", "NAXIS   = 2", "NAXIS1  = 10", "NAXIS2  = 10", "END"]
    let bytes = fitsBytes(Cards, [1_u8, 2])
    var image:     Image
    var truncated: Swag.Error
    catch { image = try Image.decode("truncated.fits", bytes.toSlice()) } into truncated
    Swag.require(truncated.value() is InvalidFormatError)

    var limited: Swag.Error
    catch { image = try Image.decode("limit.fits", bytes.toSlice(), {decodePixels: false, maxPixels: 99}) } into limited
    Swag.require(limited.value() is UnsupportedFormatError)

    const Cube: [8] string = [
        "SIMPLE  = T", "BITPIX  = -32", "NAXIS   = 3", "NAXIS1  = 2", "NAXIS2  = 2",
        "NAXIS3  = 3", "CTYPE3  = 'FREQ'", "END"]
    let cube = fitsBytes(Cube, "")
    var unsupported: Swag.Error
    catch { image = try Image.decode("cube.fits", cube.toSlice(), {decodePixels: false}) } into unsupported
    Swag.require(unsupported.value() is UnsupportedFormatError)
}

func addFitsHdu(file: *Array!{u8}, cards: [..] const string, samples: [..] const u8, fill = 0_u8)
{
    let hdu = fitsBytes(cards, samples)
    file.add(hdu.toSlice())
    let remainder = file.count % 2880
    if remainder
    {
        let start = file.count
        file.resize(start + 2880 - remainder)
        Memory.set(file.storage() + start, fill, 2880 - remainder)
    }
}

#test
{
    const Primary: [5] string  = ["SIMPLE  = T", "BITPIX  = 8", "NAXIS   = 0", "EXTEND  = T", "END"]
    const Text:    [10] string = [
        "XTENSION= 'TABLE   '", "BITPIX  = 8", "NAXIS   = 2", "NAXIS1  = 4", "NAXIS2  = 2",
        "PCOUNT  = 0", "GCOUNT  = 1", "TFIELDS = 1", "TFORM1  = 'A4'", "END"]
    const Binary: [10] string = [
        "XTENSION= 'BINTABLE'", "BITPIX  = 8", "NAXIS   = 2", "NAXIS1  = 8", "NAXIS2  = 1",
        "PCOUNT  = 2881", "GCOUNT  = 1", "TFIELDS = 1", "TFORM1  = '1PB'", "END"]
    const Empty: [8] string = [
        "XTENSION= 'IMAGE   '", "BITPIX  = 8", "NAXIS   = 2", "NAXIS1  = 0", "NAXIS2  = 9",
        "PCOUNT  = 0", "GCOUNT  = 1", "END"]
    const Science: [12] string = [
        "XTENSION= 'IMAGE   '", "BITPIX  = 16", "NAXIS   = 2", "NAXIS1  = 2", "NAXIS2  = 1",
        "PCOUNT  = 0", "GCOUNT  = 1", "BZERO   = 32768", "EXTNAME = 'SCI     '", "EXTVER  = 2",
        "OBJECT  = 'A / B' / source", "END"]
    const Cube: [10] string = [
        "XTENSION= 'IMAGE   '", "BITPIX  = 8", "NAXIS   = 3", "NAXIS1  = 1", "NAXIS2  = 1", "NAXIS3  = 3",
        "PCOUNT  = 0", "GCOUNT  = 1", "CTYPE3  = 'FREQ'", "END"]
    const Final: [8] string = [
        "XTENSION= 'IMAGE   '", "BITPIX  = 8", "NAXIS   = 2", "NAXIS1  = 1", "NAXIS2  = 2",
        "PCOUNT  = 0", "GCOUNT  = 1", "END"]

    var table: [8 + 2881] u8
    var file:  Array!{u8}
    addFitsHdu(ref file, Primary, "")
    addFitsHdu(ref file, Text, "one two ", ' ')
    addFitsHdu(ref file, Binary, table)
    addFitsHdu(ref file, Empty, "")
    addFitsHdu(ref file, Science, [0x80_u8, 0, 0, 0])
    addFitsHdu(ref file, Cube, [1_u8, 2, 3])
    addFitsHdu(ref file, Final, [4_u8, 7])

    let first = expect Image.decode("telescope.fit", file.toSlice())
    Swag.require(first.width == 2 and first.height == 1 and first.pixelFormat == .Gray16)
    Swag.require(first.metadata[0].isTag("XTENSION") and first.metadata[10].isTag("OBJECT"))
    Swag.require(cast(string, first.metadata[10].toSlice()) == "'A / B'")
    let words = cast([*] const u16, first.pixels.storage())
    Swag.require(words[0] == 0 and words[1] == 32768)

    let probe = expect Image.decode("telescope.fts", file.toSlice(), {decodePixels: false, decodeMetadata: false})
    Swag.require(probe.width == first.width and probe.height == first.height and probe.pixels.isEmpty())
    Swag.require(probe.metadata.isEmpty())

    var reader = expect ImageReader.decode("telescope.fits", file.toSlice())
    Swag.require(reader.info.frames.count == 2 and reader.info.representativeIndex == 0)
    Swag.require(reader.info.frames[0].kind == .Page and reader.info.frames[0].name == "SCI (2)")
    Swag.require(reader.info.frames[1].kind == .Page and reader.info.frames[1].name == "HDU 7")

    let last  = expect reader.read(1)
    let again = expect reader.read(0)
    Swag.require(last.width == 1 and last.height == 2 and last.pixelFormat == .Gray8)
    Swag.require(last.pixels[0] == 4 and last.pixels[1] == 7)
    Swag.require(again.pixels.toSlice() == first.pixels.toSlice())

    requireError(try ImageReader.decode("limited.fits", file.toSlice(), {maxFrames: 1}), UnsupportedFormatError)

    let truncated = file.toSlice()[until 4 * 2880]
    requireError(try Image.decode("truncated-table.fits", truncated), InvalidFormatError)
}

#test
{
    const First: [7] string = [
        "SIMPLE  = T", "BITPIX  = 8", "NAXIS   = 2", "NAXIS1  = 1", "NAXIS2  = 1", "EXTEND  = T", "END"]
    const Extra: [8] string = [
        "XTENSION= 'IMAGE   '", "BITPIX  = 8", "NAXIS   = 2", "NAXIS1  = 4", "NAXIS2  = 1",
        "PCOUNT  = 0", "GCOUNT  = 1", "END"]
    var file: Array!{u8}
    addFitsHdu(ref file, First, [11_u8])
    addFitsHdu(ref file, Extra, [12_u8, 13, 14, 15])

    let image = expect Image.decode("primary.fits", file.toSlice(), {maxPixels: 1})
    Swag.require(image.width == 1 and image.pixels[0] == 11)
    var reader = expect ImageReader.decode("primary.fits", file.toSlice())
    Swag.require(reader.info.frames.count == 2 and reader.info.frames[0].name == "Primary")
    let extension = expect reader.read(1)
    Swag.require(extension.width == 4 and extension.pixels[3] == 15)

    requireError(try ImageReader.decode("oversized.fits", file.toSlice(), {maxPixels: 1}), UnsupportedFormatError)
}

#test
{
    const Empty:    [4] string = ["SIMPLE  = T", "BITPIX  = 8", "NAXIS   = 0", "END"]
    const Overflow: [8] string = [
        "XTENSION= 'BINTABLE'", "BITPIX  = 8", "NAXIS   = 2", "NAXIS1  = 9223372036854775807", "NAXIS2  = 4",
        "PCOUNT  = 2", "GCOUNT  = 1", "END"]
    var file: Array!{u8}
    addFitsHdu(ref file, Empty, "")
    addFitsHdu(ref file, Overflow, "")

    requireError(try Image.decode("overflow.fts", file.toSlice()), InvalidFormatError)
}

#test
{
    const Primary:    [5] string  = ["SIMPLE  = T", "BITPIX  = 8", "NAXIS   = 0", "EXTEND  = T", "END"]
    const Compressed: [23] string = [
        "XTENSION= 'BINTABLE'", "BITPIX  = 8", "NAXIS   = 2", "NAXIS1  = 8", "NAXIS2  = 4",
        "PCOUNT  = 17", "GCOUNT  = 1", "TFIELDS = 1", "TTYPE1  = 'COMPRESSED_DATA'", "TFORM1  = '1PB(6)'",
        "ZIMAGE  = T", "ZTILE1  = 3", "ZTILE2  = 2", "ZCMPTYPE= 'RICE_1'", "ZVAL1   = 32", "ZVAL2   = 1",
        "EXTNAME = 'Science'", "ZSIMPLE = T", "ZBITPIX = 8", "ZNAXIS  = 2", "ZNAXIS1 = 5", "ZNAXIS2 = 4", "END"]

    // CFITSIO encoded a 5 × 4 raster into four tiles, including two short edge tiles.
    const Table: [49] u8 = [
        0x00, 0x00, 0x00, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x03,
        0x00, 0x00, 0x00, 0x06, 0x00, 0x00, 0x00, 0x07, 0x00, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x0D,
        0x0A, 0x32, 0x4E, 0x16, 0x71, 0xC4, 0x40, 0x04, 0xB0, 0x9C, 0xC0, 0xF3, 0x96, 0x55, 0x90, 0x91,
        0xAF]
    const Pixels: [20] u8 = [10, 11, 12, 22, 18, 13, 13, 13, 24, 26, 4, 2, 0, 85, 80, 55, 69, 72, 65, 57]
    var file: Array!{u8}
    addFitsHdu(ref file, Primary, "")
    addFitsHdu(ref file, Compressed, Table)

    let probe = expect Image.decode("tiled.fts", file.toSlice(), {decodePixels: false})
    Swag.require(probe.width == 5 and probe.height == 4 and probe.pixelFormat == .Gray8 and probe.pixels.isEmpty())
    let image = expect Image.decode("tiled.fit", file.toSlice())
    Swag.require(cast([..] const u8, image.pixels.toSlice()) == cast([..] const u8, Pixels))

    var reader = expect ImageReader.decode("tiled.fits.fz", file.toSlice())
    Swag.require(reader.info.frames.count == 1 and reader.info.frames[0].name == "Science")
    Swag.require(cast([..] const u8, (expect reader.read(0)).pixels.toSlice()) == cast([..] const u8, Pixels))

    let tableOffset = 2 * 2880
    file[tableOffset + 4] = 128
    requireError(try Image.decode("negative.fits", file.toSlice()), InvalidFormatError)

    file[tableOffset + 4] = 0
    file[tableOffset + 3] = 1     // Only the Rice predictor remains in this packet.
    requireError(try Image.decode("truncated-tile.fits", file.toSlice()), InvalidFormatError)
}

#test
{
    const Primary:    [5] string  = ["SIMPLE  = T", "BITPIX  = 8", "NAXIS   = 0", "EXTEND  = T", "END"]
    const Compressed: [24] string = [
        "XTENSION= 'BINTABLE'", "BITPIX  = 8", "NAXIS   = 2", "NAXIS1  = 17", "NAXIS2  = 4",
        "PCOUNT  = 125", "GCOUNT  = 1", "TFIELDS = 2", "TTYPE1  = 'QUALITY'", "TFORM1  = '1B'",
        "TTYPE2  = 'COMPRESSED_DATA'", "TFORM2  = '1QB(32)'", "THEAP   = 73", "ZIMAGE  = T",
        "ZTILE1  = 3", "ZTILE2  = 2", "ZCMPTYPE= 'GZIP_2'", "ZBITPIX = 16", "ZNAXIS  = 2",
        "ZNAXIS1 = 5", "ZNAXIS2 = 4", "BZERO   = 32768", "EXTNAME = 'Science'", "END"]

    // CFITSIO gzip streams with byte shuffling, a preceding column, and five bytes of heap padding.
    const Table: [193] u8 = [
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x1C, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x20, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x3C, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x1C, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x5C, 0xDD, 0xDD, 0xDD, 0xDD, 0xDD, 0x1F, 0x8B, 0x08, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x04, 0x03, 0xE3, 0xE2, 0xE6, 0xE1, 0xE5, 0xE5, 0x65, 0x60, 0x64, 0x62, 0x65, 0x63, 0x07,
        0x00, 0x77, 0xCB, 0xFE, 0xFA, 0x0C, 0x00, 0x00, 0x00, 0x1F, 0x8B, 0x08, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x04, 0x03, 0x13, 0x13, 0x92, 0x90, 0x62, 0x66, 0xE1, 0xE0, 0x04, 0x00, 0x69, 0x50, 0xDB,
        0x4E, 0x08, 0x00, 0x00, 0x00, 0x1F, 0x8B, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x04, 0x03, 0x63,
        0x61, 0x62, 0x30, 0x77, 0xF5, 0xE0, 0xE2, 0xE6, 0xE1, 0x17, 0x10, 0x04, 0x00, 0x0C, 0xC6, 0xC5,
        0xCB, 0x0C, 0x00, 0x00, 0x00, 0x1F, 0x8B, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x04, 0x03, 0x0B,
        0x0D, 0x70, 0xB4, 0xE4, 0xE5, 0x13, 0x12, 0x06, 0x00, 0x98, 0x0C, 0xBA, 0x37, 0x08, 0x00, 0x00,
        0x00]
    const Samples: [20] u16 = [10, 11, 12, 22, 18, 13, 13, 13, 24, 26, 4, 2, 0, 85, 80, 55, 69, 72, 65, 57]
    var file: Array!{u8}
    addFitsHdu(ref file, Primary, "")
    addFitsHdu(ref file, Compressed, Table)
    let image = expect Image.decode("shuffled.FITS", file.toSlice())
    Swag.require(image.width == 5 and image.height == 4 and image.pixelFormat == .Gray16)
    let words = cast([*] const u16, image.pixels.storage())
    for i in Samples.count
    {
        Swag.require(words[i] == 32768 + Samples[i] * 256 + cast(u16, i))
    }

    let heapOffset = 2 * 2880 + 73
    file[heapOffset + 26] ^= 1     // CRC bytes in the first member.
    requireError(try Image.decode("crc.fits", file.toSlice()), InvalidFormatError)
}

#test
{
    const Primary:    [5] string  = ["SIMPLE  = T", "BITPIX  = 8", "NAXIS   = 0", "EXTEND  = T", "END"]
    const Compressed: [22] string = [
        "XTENSION= 'BINTABLE'", "BITPIX  = 8", "NAXIS   = 2", "NAXIS1  = 8", "NAXIS2  = 4",
        "PCOUNT  = 43", "GCOUNT  = 1", "TFIELDS = 1", "TTYPE1  = 'COMPRESSED_DATA'", "TFORM1  = '1PB(14)'",
        "ZIMAGE  = T", "ZTILE1  = 3", "ZTILE2  = 2", "ZCMPTYPE= 'RICE_1'", "ZVAL1   = 32", "ZVAL2   = 2",
        "ZBITPIX = 16", "ZNAXIS  = 2", "ZNAXIS1 = 5", "ZNAXIS2 = 4", "BZERO   = 32768", "END"]
    const Table: [75] u8 = [
        0x00, 0x00, 0x00, 0x0A, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x09, 0x00, 0x00, 0x00, 0x0A,
        0x00, 0x00, 0x00, 0x0E, 0x00, 0x00, 0x00, 0x13, 0x00, 0x00, 0x00, 0x0A, 0x00, 0x00, 0x00, 0x21,
        0x0A, 0x00, 0x98, 0x01, 0x02, 0x20, 0x44, 0x1A, 0x05, 0x02, 0x16, 0x03, 0xB8, 0x00, 0xFF, 0xA2,
        0x04, 0x20, 0x10, 0x04, 0x0A, 0xD8, 0x00, 0x4F, 0xF6, 0x7F, 0xA0, 0x78, 0x19, 0xC0, 0x2B, 0x01,
        0x00, 0x55, 0x0D, 0xC8, 0x00, 0x4F, 0xE8, 0xDF, 0x77, 0xFE, 0x80]
    const Samples: [20] u16 = [10, 11, 12, 22, 18, 13, 13, 13, 24, 26, 4, 2, 0, 85, 80, 55, 69, 72, 65, 57]

    var file: Array!{u8}
    addFitsHdu(ref file, Primary, "")
    addFitsHdu(ref file, Compressed, Table)
    let image = expect Image.decode("native-words.fz", file.toSlice())
    Swag.require(image.width == 5 and image.height == 4 and image.pixelFormat == .Gray16)
    let words = cast([*] const u16, image.pixels.storage())
    for i in Samples.count
    {
        Swag.require(words[i] == 32768 + Samples[i] * 256 + cast(u16, i))
    }
}

#test
{
    const Primary:   [5] string  = ["SIMPLE  = T", "BITPIX  = 8", "NAXIS   = 0", "EXTEND  = T", "END"]
    const Quantized: [32] string = [
        "XTENSION= 'BINTABLE'", "BITPIX  = 8", "NAXIS   = 2", "NAXIS1  = 32",
        "NAXIS2  = 2", "PCOUNT  = 61", "GCOUNT  = 1", "TFIELDS = 4",
        "TTYPE1  = 'COMPRESSED_DATA'", "TFORM1  = '1PB'", "TTYPE2  = 'ZSCALE'", "TFORM2  = '1D'",
        "TTYPE3  = 'ZZERO'", "TFORM3  = '1D'", "TTYPE4  = 'GZIP_COMPRESSED_DATA'", "TFORM4  = '1PB'",
        "ZIMAGE  = T", "ZTILE1  = 5", "ZTILE2  = 1", "ZCMPTYPE= 'RICE_1'",
        "ZVAL1   = 32", "ZVAL2   = 4", "ZBITPIX = -32", "ZNAXIS  = 2",
        "ZNAXIS1 = 5", "ZNAXIS2 = 2", "ZBLANK  = -2147483647", "ZQUANTIZ= 'SUBTRACTIVE_DITHER_2'",
        "ZDITHER0= 53", "BSCALE  = 0.5", "BZERO   = 2", "END"]

    // CFITSIO Rice codes in the first tile and stored IEEE samples in the gzip fallback.
    const Table: [125] u8 = [
        0x00, 0x00, 0x00, 0x19, 0x00, 0x00, 0x00, 0x00, 0x3F, 0xD0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x40, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x24, 0x00, 0x00, 0x00, 0x19,
        0x00, 0x00, 0x00, 0x0A, 0xD0, 0x00, 0x00, 0x00, 0x07, 0xFF, 0xFF, 0xFF, 0x80, 0x00, 0x00, 0x00,
        0x0F, 0xFF, 0xFF, 0xFF, 0x40, 0x00, 0x00, 0x04, 0x00, 0x1F, 0x8B, 0x08, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x02, 0x03, 0x73, 0x60, 0x60, 0x60, 0xD8, 0x0F, 0xC4, 0xF5, 0x07, 0x18, 0x18, 0x1C, 0x1A,
        0x80, 0x18, 0x48, 0x03, 0x00, 0x21, 0x20, 0x65, 0x45, 0x14, 0x00, 0x00, 0x00]
    const Expected: [10] u32 = [0x40E72423, 0x00000000, 0x7FC00000, 0x4094E6D2, 0x414AFE77, 0x40000000, 0xBF000000, 0x7FC00000, 0x40800000, 0x40C00000]

    var file: Array!{u8}
    addFitsHdu(ref file, Primary, "")
    addFitsHdu(ref file, Quantized, Table)
    let image = expect Image.decode("physical.fits.fz", file.toSlice())
    Swag.require(image.width == 5 and image.height == 2 and image.pixelFormat == .GrayF32)
    let words = cast([*] const u32, image.pixels.storage())
    for index in Expected.count
    {
        if index == 2 or index == 7
        {
            Swag.require((words[index] & 0x7F80_0000) == 0x7F80_0000 and (words[index] & 0x007F_FFFF) != 0)
        }
        else
        {
            Swag.require(words[index] == Expected[index])
        }
    }
}

#test
{
    const Primary:    [5] string  = ["SIMPLE  = T", "BITPIX  = 8", "NAXIS   = 0", "EXTEND  = T", "END"]
    const Compressed: [22] string = [
        "XTENSION= 'BINTABLE'", "BITPIX  = 8", "NAXIS   = 2", "NAXIS1  = 8", "NAXIS2  = 2",
        "PCOUNT  = 56", "GCOUNT  = 1", "TFIELDS = 1", "ZIMAGE  = T", "ZBITPIX = -32",
        "ZNAXIS  = 2", "ZNAXIS1 = 2", "ZNAXIS2 = 2", "ZTILE1  = 2", "ZTILE2  = 1",
        "ZCMPTYPE= 'GZIP_1'", "ZNAME1  = 'NOISEBIT'", "ZVAL1   = 0", "ZQUANTIZ= 'NO_DITHER'",
        "TTYPE1  = 'COMPRESSED_DATA'", "TFORM1  = '1PB(28)'", "END"]

    // Astropy 7.2 wrote these two binary32 tiles using quantize_level=0.
    const Table: [72] u8 = [
        0x00, 0x00, 0x00, 0x1C, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x1C, 0x00, 0x00, 0x00, 0x1C,
        0x1F, 0x8B, 0x08, 0x00, 0x16, 0x1F, 0x10, 0x6B, 0x02, 0xFF, 0xB3, 0x5F, 0xC0, 0xC0, 0x70, 0x40,
        0x81, 0x81, 0x01, 0x00, 0x30, 0xE5, 0x64, 0x30, 0x08, 0x00, 0x00, 0x00,
        0x1F, 0x8B, 0x08, 0x00, 0x16, 0x1F, 0x10, 0x6B, 0x02, 0xFF, 0x73, 0x28, 0x60, 0x60, 0x70, 0x68,
        0x60, 0x60, 0x00, 0x00, 0x12, 0x8E, 0xF6, 0xDA, 0x08, 0x00, 0x00, 0x00]
    const Pixels: [4] f32 = [1.25, -2.5, 3.75, 4.0]
    var file: Array!{u8}
    addFitsHdu(ref file, Primary, "")
    addFitsHdu(ref file, Compressed, Table)

    let image = expect Image.decode("lossless.fz", file.toSlice())
    Swag.require(image.width == 2 and image.height == 2 and image.pixelFormat == .GrayF32)
    let oracle = Swag.makeSlice(cast([*] const u8, Pixels.buffer), Pixels.count * 4)
    Swag.require(Slice.equals(image.pixels.toSlice(), oracle))

    // A nonzero quantization level requires both row scalars.
    file[2880 + 17 * 80 + 10] = '1'
    requireError(try Image.decode("missing-scales.fz", file.toSlice()), InvalidFormatError)
}

#test
{
    const Primary: [5] string = ["SIMPLE  = T", "BITPIX  = 8", "NAXIS   = 0", "EXTEND  = T", "END"]
    const TileRows  = 256_u64
    const Width     = 1024_u64
    const TileCount = 4_u64
    var tile: Array!{u8}
    tile.resize(TileRows * Width * 4)
    var gzip:       Compress.Gzip
    let packet    = expect gzip.compress(tile.toSlice(), .NoCompression)
    let byteCount = Format.toString("PCOUNT  = %", packet.count)
    let compressed: [20] string = [
        "XTENSION= 'BINTABLE'", "BITPIX  = 8", "NAXIS   = 2", "NAXIS1  = 8", "NAXIS2  = 4",
        byteCount.toString(), "GCOUNT  = 1", "TFIELDS = 1", "ZIMAGE  = T", "ZBITPIX = -32",
        "ZNAXIS  = 2", "ZNAXIS1 = 1024", "ZNAXIS2 = 1024", "ZTILE1  = 1024", "ZTILE2  = 256",
        "ZCMPTYPE= 'GZIP_1'", "ZQUANTIZ= 'NONE'", "TTYPE1  = 'COMPRESSED_DATA'", "TFORM1  = '1PB'", "END"]
    var table: Array!{u8}
    table.resize(TileCount * 8)
    let descriptors = cast([*] u32, table.storage())
    for index in TileCount
    {
        descriptors[index * 2] = Math.nativeToBigEndian(cast(u32, packet.count))
    }

    table.add(packet.toSlice())

    var file: Array!{u8}
    addFitsHdu(ref file, Primary, "")
    addFitsHdu(ref file, compressed, table.toSlice())
    let image = expect Image.decode("reused-tile.fz", file.toSlice())
    Swag.require(image.pixelFormat == .GrayF32 and image.pixels.count == TileCount * tile.count)
    for index in TileCount
    {
        let offset = index * tile.count
        Swag.require(Slice.equals(image.pixels.toSlice()[offset until offset + tile.count], tile.toSlice()))
    }

    file[2 * 2880 + table.count - 8] ^= 1
    requireError(try Image.decode("bad-tile-crc.fz", file.toSlice()), InvalidFormatError)
}

#test
{
    const Primary:  [5] string = ["SIMPLE  = T", "BITPIX  = 8", "NAXIS   = 0", "EXTEND  = T", "END"]
    const Columns:  [2][2] f64 = [[2.0, -6.0], [7.0, 3.0]]
    const Expected: [4] f32    = [10.5, 11.75, 8.5, 10.75]
    var gzip:        Compress.Gzip
    var heap:        Array!{u8}
    var descriptors: [4] u32
    for column in 2
    {
        var wire: [2] u64
        for row in 2
        {
            wire[row] = Math.nativeToBigEndian(cast #bit(u64, Columns[column][row]))
        }

        let source = Swag.makeSlice(cast([*] const u8, wire.buffer), 16_u64)
        let packet = expect gzip.compress(source, .BestSpeed)
        descriptors[column * 2]     = Math.nativeToBigEndian(cast(u32, packet.count))
        descriptors[column * 2 + 1] = Math.nativeToBigEndian(cast(u32, heap.count))
        heap.add(packet.toSlice())
    }

    let byteCount = Format.toString("PCOUNT  = %", heap.count)
    let extension: [22] string = [
        "XTENSION= 'BINTABLE'", "BITPIX  = 8", "NAXIS   = 2", "NAXIS1  = 8", "NAXIS2  = 2",
        byteCount.toString(), "GCOUNT  = 1", "TFIELDS = 1", "ZIMAGE  = T", "ZBITPIX = -64",
        "ZNAXIS  = 2", "ZNAXIS1 = 2", "ZNAXIS2 = 2", "ZTILE1  = 1", "ZTILE2  = 2", "BSCALE  = 0.25",
        "BZERO   = 10", "ZCMPTYPE= 'GZIP_1'", "ZQUANTIZ= 'NONE'", "TTYPE1  = 'COMPRESSED_DATA'", "TFORM1  = '1PB'", "END"]
    var table: Array!{u8}
    table.add(Swag.makeSlice(cast([*] const u8, descriptors.buffer), 16_u64))
    table.add(heap.toSlice())
    var file: Array!{u8}
    addFitsHdu(ref file, Primary, "")
    addFitsHdu(ref file, extension, table.toSlice())
    let image = expect Image.decode("scaled-columns.fz", file.toSlice())
    Swag.require(image.width == 2 and image.height == 2 and image.pixelFormat == .GrayF32)
    let pixels = Swag.makeSlice(cast([*] const u8, Expected.buffer), 16_u64)
    Swag.require(Slice.equals(image.pixels.toSlice(), pixels))
}

#test
{
    const Primary: [5] string = ["SIMPLE  = T", "BITPIX  = 8", "NAXIS   = 0", "EXTEND  = T", "END"]
    const Width  = 529_u64
    const Height = 3_u64
    var gzip:        Compress.Gzip
    var heap:        Array!{u8}
    var descriptors: [4] u32
    for tile in 2
    {
        let count = tile == 0 ? 2 * Width : Width
        var shuffled: [2 * Width * 8] u8
        for index in count
        {
            let imageIndex = cast(s64, index + tile * 2 * Width)
            let sample     = cast(f64, imageIndex - 509) * 0.125
            let word       = Math.nativeToBigEndian(cast #bit(u64, sample))
            let bytes      = cast([*] const u8, ref word)
            for byte in 8
            {
                shuffled[byte * count + index] = bytes[byte]
            }
        }

        let packet = expect gzip.compress(shuffled[until count * 8], .BestSpeed)
        descriptors[tile * 2]     = Math.nativeToBigEndian(cast(u32, packet.count))
        descriptors[tile * 2 + 1] = Math.nativeToBigEndian(cast(u32, heap.count))
        heap.add(packet.toSlice())
    }

    let byteCount = Format.toString("PCOUNT  = %", heap.count)
    let extension: [22] string = [
        "XTENSION= 'BINTABLE'", "BITPIX  = 8", "NAXIS   = 2", "NAXIS1  = 8", "NAXIS2  = 2",
        byteCount.toString(), "GCOUNT  = 1", "TFIELDS = 1", "ZIMAGE  = T", "ZBITPIX = -64",
        "ZNAXIS  = 2", "ZNAXIS1 = 529", "ZNAXIS2 = 3", "ZTILE1  = 529", "ZTILE2  = 2", "BSCALE  = 0.5",
        "BZERO   = 3", "ZCMPTYPE= 'GZIP_2'", "ZQUANTIZ= 'NONE'", "TTYPE1  = 'COMPRESSED_DATA'", "TFORM1  = '1PB'", "END"]
    var table: Array!{u8}
    table.add(Swag.makeSlice(cast([*] const u8, descriptors.buffer), 16_u64))
    table.add(heap.toSlice())
    var file: Array!{u8}
    addFitsHdu(ref file, Primary, "")
    addFitsHdu(ref file, extension, table.toSlice())
    let image = expect Image.decode("shuffled-doubles.fz", file.toSlice())
    Swag.require(image.width == Width and image.height == Height and image.pixelFormat == .GrayF32)
    let samples = cast([*] const f32, image.pixels.storage())
    for index in Width * Height
    {
        Swag.require(samples[index] == cast(f32, cast(s64, index) - 509) * 0.0625 + 3)
    }
}

#test
{
    const Primary: [5] string = ["SIMPLE  = T", "BITPIX  = 8", "NAXIS   = 0", "EXTEND  = T", "END"]
    var gzip:        Compress.Gzip
    var heap:        Array!{u8}
    var descriptors: [8] u32
    for tile in 4
    {
        let x      = (tile % 2) * 2
        let z      = (tile / 2) * 2
        let width  = 3 - x > 2 ? 2 : 1
        let planes = 3 - z > 2 ? 2 : 1
        let count  = width * 2 * planes
        var shuffled: [64] u8
        for index in count
        {
            let plane  = z + index / (width * 2)
            let row    = (index / width) % 2
            let column = x + index % width
            let sample = cast(f64, plane * 256 + row * 32 + column)
            let word   = Math.nativeToBigEndian(cast #bit(u64, sample))
            let bytes  = cast([*] const u8, ref word)
            for byte in 8
            {
                shuffled[byte * count + index] = bytes[byte]
            }
        }

        let packet = expect gzip.compress(shuffled[until count * 8], .BestSpeed)
        descriptors[tile * 2]     = Math.nativeToBigEndian(cast(u32, packet.count))
        descriptors[tile * 2 + 1] = Math.nativeToBigEndian(cast(u32, heap.count))
        heap.add(packet.toSlice())
    }

    let byteCount = Format.toString("PCOUNT  = %", heap.count)
    let extension: [25] string = [
        "XTENSION= 'BINTABLE'", "BITPIX  = 8", "NAXIS   = 2", "NAXIS1  = 8", "NAXIS2  = 4",
        byteCount.toString(), "GCOUNT  = 1", "TFIELDS = 1", "ZIMAGE  = T", "ZBITPIX = -64",
        "ZNAXIS  = 3", "ZNAXIS1 = 3", "ZNAXIS2 = 2", "ZNAXIS3 = 3", "ZTILE1  = 2", "ZTILE2  = 2", "ZTILE3  = 2",
        "CTYPE3  = 'RGB'", "BSCALE  = 0.25", "BZERO   = 5", "ZCMPTYPE= 'GZIP_2'", "ZQUANTIZ= 'NONE'",
        "TTYPE1  = 'COMPRESSED_DATA'", "TFORM1  = '1PB'", "END"]
    var table: Array!{u8}
    table.add(Swag.makeSlice(cast([*] const u8, descriptors.buffer), 32_u64))
    table.add(heap.toSlice())
    var file: Array!{u8}
    addFitsHdu(ref file, Primary, "")
    addFitsHdu(ref file, extension, table.toSlice())
    let image = expect Image.decode("shuffled-color-doubles.fz", file.toSlice())
    Swag.require(image.width == 3 and image.height == 2 and image.pixelFormat == .RGBF32)
    let samples = cast([*] const f32, image.pixels.storage())
    for index in 18
    {
        let plane  = index % 3
        let row    = index / 9
        let column = (index / 3) % 3
        Swag.require(samples[index] == cast(f32, plane * 256 + row * 32 + column) * 0.25 + 5)
    }
}

#test
{
    const Input: [6] u64 = [0x8000_0000_0000_0000, 0x7FF8_1234_5600_0000, 0x3FF0_0000_1000_0000,
                            0x3FF0_0000_1000_0001, 0xFFF0_0000_0000_0000, 0x8000_0000_0000_0001]
    const Expected: [6] u32    = [0x8000_0000, 0x7FC0_91A2, 0x3F80_0000, 0x3F80_0001, 0xFF80_0000, 0x8000_0000]
    const Primary:  [6] string = ["SIMPLE  = T", "BITPIX  = -64", "NAXIS   = 2", "NAXIS1  = 6", "NAXIS2  = 1", "END"]
    const Empty:    [5] string = ["SIMPLE  = T", "BITPIX  = 8", "NAXIS   = 0", "EXTEND  = T", "END"]
    var packed:   [Input.count] u64
    var shuffled: [Input.count * 8] u8
    for index in Input.count
    {
        let word  = Math.nativeToBigEndian(Input[index])
        let bytes = cast([*] const u8, ref word)
        packed[index] = word
        for byte in 8
        {
            shuffled[byte * Input.count + index] = bytes[byte]
        }
    }

    var file: Array!{u8}
    addFitsHdu(ref file, Primary, Swag.makeSlice(cast([*] const u8, packed.buffer), packed.count * 8))
    let primary = expect Image.decode("ieee.fits", file.toSlice())
    let oracle  = Swag.makeSlice(cast([*] const u8, Expected.buffer), Expected.count * 4)
    Swag.require(primary.pixelFormat == .GrayF32 and Slice.equals(primary.pixels.toSlice(), oracle))

    var gzip:      Compress.Gzip
    let packet = expect gzip.compress(shuffled, .BestSpeed)
    let length = Format.toString("PCOUNT  = %", packet.count)
    let extension: [20] string = [
        "XTENSION= 'BINTABLE'", "BITPIX  = 8", "NAXIS   = 2", "NAXIS1  = 8", "NAXIS2  = 1",
        length.toString(), "GCOUNT  = 1", "TFIELDS = 1", "ZIMAGE  = T", "ZBITPIX = -64",
        "ZNAXIS  = 2", "ZNAXIS1 = 6", "ZNAXIS2 = 1", "ZTILE1  = 6", "ZTILE2  = 1",
        "ZCMPTYPE= 'GZIP_2'", "ZQUANTIZ= 'NONE'", "TTYPE1  = 'COMPRESSED_DATA'", "TFORM1  = '1PB'", "END"]
    let descriptor: [2] u32 = [Math.nativeToBigEndian(cast(u32, packet.count)), 0]
    var table:      Array!{u8}
    table.add(Swag.makeSlice(cast([*] const u8, descriptor.buffer), 8_u64))
    table.add(packet.toSlice())
    file.clear()
    addFitsHdu(ref file, Empty, "")
    addFitsHdu(ref file, extension, table.toSlice())
    let tiled = expect Image.decode("ieee.fz", file.toSlice())
    Swag.require(tiled.pixelFormat == .GrayF32 and Slice.equals(tiled.pixels.toSlice(), oracle))
}

#test
{
    const Primary:    [5] string  = ["SIMPLE  = T", "BITPIX  = 8", "NAXIS   = 0", "EXTEND  = T", "END"]
    const Compressed: [22] string = [
        "XTENSION= 'BINTABLE'", "BITPIX  = 8", "NAXIS   = 2", "NAXIS1  = 8", "NAXIS2  = 1",
        "PCOUNT  = 97", "GCOUNT  = 1", "TFIELDS = 1", "ZIMAGE  = T", "ZBITPIX = 16",
        "ZNAXIS  = 2", "ZNAXIS1 = 5", "ZNAXIS2 = 7", "ZTILE1  = 5", "ZTILE2  = 7",
        "ZCMPTYPE= 'HCOMPRESS_1'", "ZNAME2  = 'SMOOTH'", "ZVAL2   = F",
        "ZSIMPLE = T", "TTYPE1  = 'COMPRESSED_DATA'", "TFORM1  = '1PB'", "END"]

    // Astropy encoded these signed samples as one odd-sized HCOMPRESS tile.
    const Table: [105] u8 = [
        0x00, 0x00, 0x00, 0x61, 0x00, 0x00, 0x00, 0x00, 0xDD, 0x99, 0x00, 0x00, 0x00, 0x07, 0x00, 0x00,
        0x00, 0x05, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x08, 0xC0, 0x0B, 0x0A,
        0x0A, 0xF6, 0x7D, 0xE8, 0x06, 0x0E, 0x00, 0xA1, 0x20, 0x16, 0x8C, 0x3E, 0xDC, 0x00, 0xD4, 0x40,
        0x35, 0x5C, 0x7C, 0x3F, 0xFC, 0x3F, 0xFB, 0xD9, 0xF6, 0x7F, 0xEF, 0xFB, 0xD9, 0x0D, 0xFF, 0xF8,
        0x3F, 0xC3, 0xFF, 0xFE, 0xF6, 0x7F, 0xEF, 0xB6, 0x43, 0xEB, 0x20, 0x34, 0xB2, 0x3F, 0xE0, 0xF2,
        0xC8, 0x0F, 0xAC, 0x80, 0xFA, 0xC8, 0xFF, 0xBD, 0x9F, 0x67, 0xFE, 0xFF, 0xBD, 0x9F, 0x67, 0xD9,
        0xFF, 0xBD, 0x9F, 0x64, 0x00, 0x05, 0x00, 0x0C, 0x80]
    const Expected: [35] f32 = [
        -73, -62, -51, -40, 125, -18, -7,
        4, 15, 26, 37, 48, 59, 70,
        81, 92, -724, 114, 125, 136, 147,
        158, 169, 180, 191, 202, 213, 224,
        235, 246, 257, 268, 279, 290, 301]

    var file: Array!{u8}
    addFitsHdu(ref file, Primary, "")
    addFitsHdu(ref file, Compressed, Table)
    let decoded = expect Image.decode("hcompress.fz", file.toSlice())
    Swag.require(decoded.width == 5 and decoded.height == 7 and decoded.pixelFormat == .GrayF32)
    let oracle = Swag.makeSlice(cast([*] const u8, Expected.buffer), Expected.count * 4)
    Swag.require(Slice.equals(decoded.pixels.toSlice(), oracle))

    file[2 * 2880 + 8 + 5] = 8
    requireError(try Image.decode("hcompress-wrong-height.fz", file.toSlice()), InvalidFormatError)
    file[2 * 2880 + 8 + 5] = 7
    file[2 * 2880 + 3]     -= 2
    requireError(try Image.decode("hcompress-truncated.fz", file.toSlice()), InvalidFormatError)
}

#test
{
    const Primary:    [5] string  = ["SIMPLE  = T", "BITPIX  = 8", "NAXIS   = 0", "EXTEND  = T", "END"]
    const Compressed: [22] string = [
        "XTENSION= 'BINTABLE'", "BITPIX  = 8", "NAXIS   = 2", "NAXIS1  = 8", "NAXIS2  = 1",
        "PCOUNT  = 63", "GCOUNT  = 1", "TFIELDS = 1", "ZIMAGE  = T", "ZBITPIX = 16",
        "ZNAXIS  = 2", "ZNAXIS1 = 5", "ZNAXIS2 = 7", "ZTILE1  = 5", "ZTILE2  = 7",
        "ZCMPTYPE= 'HCOMPRESS_1'", "ZNAME2  = 'SMOOTH'", "ZVAL2   = T",
        "ZSIMPLE = T", "TTYPE1  = 'COMPRESSED_DATA'", "TFORM1  = '1PB'", "END"]

    // Astropy encoded the test image with quantizer step 7 and smoothing enabled.
    const Table: [71] u8 = [
        0x00, 0x00, 0x00, 0x3F, 0x00, 0x00, 0x00, 0x00, 0xDD, 0x99, 0x00, 0x00, 0x00, 0x07, 0x00, 0x00,
        0x00, 0x05, 0x00, 0x00, 0x00, 0x07, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xA2, 0x08, 0x04,
        0x03, 0xF6, 0x7F, 0xEF, 0x37, 0xE6, 0x01, 0xE1, 0xC3, 0xCD, 0x81, 0xD3, 0xD0, 0x0C, 0x45, 0x7F,
        0xC1, 0x83, 0xE4, 0x81, 0xC8, 0x2D, 0x64, 0x7F, 0x9B, 0xAF, 0xB2, 0x40, 0xE3, 0x03, 0xCA, 0x04,
        0x8F, 0x74, 0x00, 0xF1, 0x80, 0x80, 0x22]
    const Expected: [35] f32 = [
        -111, -128, -141, -161, -172, -101, -111,
        -120, -126, -126, -67, -67, -82, -85,
        -86, -38, -45, -50, -51, -49, -24,
        -13, -14, -27, -22, 13, 10, 3,
        15, 19, 39, 32, 36, 54, 44]

    var file: Array!{u8}
    addFitsHdu(ref file, Primary, "")
    addFitsHdu(ref file, Compressed, Table)
    let decoded = expect Image.decode("smooth.fz", file.toSlice())
    let oracle  = Swag.makeSlice(cast([*] const u8, Expected.buffer), Expected.count * 4)
    Swag.require(decoded.pixelFormat == .GrayF32 and Slice.equals(decoded.pixels.toSlice(), oracle))

    // Without smoothing the same packet reconstructs different samples.
    file[2880 + 17 * 80 + 10] = 'F'
    let plain = expect Image.decode("plain.fz", file.toSlice())
    Swag.require(not Slice.equals(plain.pixels.toSlice(), oracle))
}

#test
{
    const Primary:    [5] string  = ["SIMPLE  = T", "BITPIX  = 8", "NAXIS   = 0", "EXTEND  = T", "END"]
    const Compressed: [21] string = [
        "XTENSION= 'BINTABLE'", "BITPIX  = 8", "NAXIS   = 2", "NAXIS1  = 16", "NAXIS2  = 2",
        "PCOUNT  = 52", "GCOUNT  = 1", "TFIELDS = 1", "ZIMAGE  = T", "ZBITPIX = 16",
        "ZNAXIS  = 2", "ZNAXIS1 = 11", "ZNAXIS2 = 2", "ZTILE1  = 11", "ZTILE2  = 1",
        "ZCMPTYPE= 'PLIO_1'", "BZERO   = 32768", "ZSIMPLE = T", "TTYPE1  = 'COMPRESSED_DATA'", "TFORM1  = '1QI'", "END"]
    const Instructions: [8] u16  = [0x6002, 0x5003, 0x7001, 0x1FFF, 0x000F, 0x4002, 0x0002, 0x4001]
    const Pixels:       [11] u16 = [3, 0, 0, 3, 2, 65535, 65535, 0, 0, 65535, 0]

    // Both variable-length descriptors count 16-bit cells. Heap offsets count bytes.
    let descriptors: [4] u64 = [Math.nativeToBigEndian(11_u64), 0,
                                Math.nativeToBigEndian(15_u64), Math.nativeToBigEndian(22_u64)]
    let legacy:   [3] u16 = [0, 0, Math.nativeToBigEndian(11_u16)]
    let expanded: [7] u16 = [0, Math.nativeToBigEndian(7_u16), Math.nativeToBigEndian(0xFF9C_u16),
                             Math.nativeToBigEndian(15_u16), 0, 0, 0]
    var words: [8] u16
    for index in Instructions.count
    {
        words[index] = Math.nativeToBigEndian(Instructions[index])
    }

    let opcodes = Swag.makeSlice(cast([*] const u8, words.buffer), words.count * 2)
    var table: Array!{u8}
    table.add(Swag.makeSlice(cast([*] const u8, descriptors.buffer), descriptors.count * 8))
    table.add(Swag.makeSlice(cast([*] const u8, legacy.buffer), legacy.count * 2))
    table.add(opcodes)
    table.add(Swag.makeSlice(cast([*] const u8, expanded.buffer), expanded.count * 2))
    table.add(opcodes)

    var file: Array!{u8}
    addFitsHdu(ref file, Primary, "")
    addFitsHdu(ref file, Compressed, table.toSlice())
    let decoded = expect Image.decode("plio.fz", file.toSlice())
    Swag.require(decoded.width == 11 and decoded.height == 2 and decoded.pixelFormat == .Gray16)
    let expected = Swag.makeSlice(cast([*] const u8, Pixels.buffer), Pixels.count * 2)
    let output   = decoded.pixels.toSlice()
    Swag.require(Slice.equals(output[until expected.count], expected))
    Swag.require(Slice.equals(output[expected.count until output.count], expected))

    file[2 * 2880 + 7] = 10
    requireError(try Image.decode("plio-truncated.fz", file.toSlice()), InvalidFormatError)
}

#test
{
    const Primary:      [5] string = ["SIMPLE  = T", "BITPIX  = 8", "NAXIS   = 0", "EXTEND  = T", "END"]
    const Instructions: [14] u16   = [0, 7, 0xFF9C, 14, 0, 0, 0,
                                      0x1FFF, 0x0FFF, 0x4002, 0x0002, 0x1001, 0, 0x4001]
    const Expected: [7] f32 = [16777215, 16777215, 0, 0, 1, 0, 0]
    var compressed: [21] string = [
        "XTENSION= 'BINTABLE'", "BITPIX  = 8", "NAXIS   = 2", "NAXIS1  = 8", "NAXIS2  = 1",
        "PCOUNT  = 28", "GCOUNT  = 1", "TFIELDS = 1", "ZIMAGE  = T", "ZBITPIX = 32",
        "ZNAXIS  = 2", "ZNAXIS1 = 7", "ZNAXIS2 = 1", "ZTILE1  = 7", "ZTILE2  = 1",
        "ZCMPTYPE= 'PLIO_1'", "BSCALE  = 1", "ZSIMPLE = T", "TTYPE1  = 'COMPRESSED_DATA'", "TFORM1  = '1PI'", "END"]
    let descriptor: [2] u32 = [Math.nativeToBigEndian(14_u32), 0]
    var words:      [Instructions.count] u16
    for index in Instructions.count
    {
        words[index] = Math.nativeToBigEndian(Instructions[index])
    }

    var table: Array!{u8}
    table.add(Swag.makeSlice(cast([*] const u8, descriptor.buffer), 8_u64))
    table.add(Swag.makeSlice(cast([*] const u8, words.buffer), words.count * 2))
    var file: Array!{u8}
    for scale in [1.0_f32, 0.25]
    {
        file.clear()
        addFitsHdu(ref file, Primary, "")
        addFitsHdu(ref file, compressed, table.toSlice())
        let decoded = expect Image.decode("plio-labels.fz", file.toSlice())
        Swag.require(decoded.width == 7 and decoded.height == 1 and decoded.pixelFormat == .GrayF32)
        let labels = cast([*] const f32, decoded.pixels.storage())
        for index in Expected.count
        {
            Swag.require(labels[index] == Expected[index] * scale)
        }

        compressed[16] = "BSCALE  = 0.25"
    }
}

#test
{
    const Primary:   [5] string  = ["SIMPLE  = T", "BITPIX  = 8", "NAXIS   = 0", "EXTEND  = T", "END"]
    const Quantized: [28] string = [
        "XTENSION= 'BINTABLE'", "BITPIX  = 8", "NAXIS   = 2", "NAXIS1  = 32",
        "NAXIS2  = 2", "PCOUNT  = 37", "GCOUNT  = 1", "TFIELDS = 4",
        "TTYPE1  = 'COMPRESSED_DATA'", "TFORM1  = '1PB'", "TTYPE2  = 'ZSCALE'", "TFORM2  = '1D'",
        "TTYPE3  = 'ZZERO'", "TFORM3  = '1D'", "TTYPE4  = 'GZIP_COMPRESSED_DATA'", "TFORM4  = '1PB'",
        "ZIMAGE  = T", "ZTILE1  = 2", "ZTILE2  = 2", "ZCMPTYPE= 'RICE_1'",
        "ZVAL1   = 32", "ZVAL2   = 4", "ZBITPIX = -64", "ZNAXIS  = 2",
        "ZNAXIS1 = 3", "ZNAXIS2 = 2", "ZQUANTIZ= 'NO_DITHER'", "END"]

    // The full tile contains Rice codes. The odd edge stores two binary64 fallback samples.
    const Table: [101] u8 = [
        0x00, 0x00, 0x00, 0x09, 0x00, 0x00, 0x00, 0x00, 0x3F, 0xD0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x40, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x1C, 0x00, 0x00, 0x00, 0x09,
        0x00, 0x00, 0x00, 0x04, 0x34, 0x12, 0x62, 0x0A, 0x00, 0x1F, 0x8B, 0x08, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x02, 0x03, 0xB3, 0xFF, 0xC2, 0x00, 0x06, 0x0D, 0x10, 0x8A, 0x01, 0x00, 0x22, 0xA3, 0xD5,
        0x02, 0x10, 0x00, 0x00, 0x00]
    const Expected: [6] u32 = [0x40800000, 0x40900000, 0x3FA00000, 0x40100000, 0x41BA0000, 0x80000000]
    var file: Array!{u8}
    addFitsHdu(ref file, Primary, "")
    addFitsHdu(ref file, Quantized, Table)
    let decoded = expect Image.decode("mixed-f64.fz", file.toSlice())
    Swag.require(decoded.width == 3 and decoded.height == 2 and decoded.pixelFormat == .GrayF32)
    let oracle = Swag.makeSlice(cast([*] const u8, Expected.buffer), Expected.count * 4)
    Swag.require(Slice.equals(decoded.pixels.toSlice(), oracle))
}

// Early compressors stored the integers of a gzip tile as 32-bit words for every depth.
#test
{
    for bitpix in ["8", "16"]
    {
        const Words: [12] u8 = [0, 0, 0, 5, 0, 0, 0, 200, 0, 0, 0, 100]
        var gzip:  Compress.Gzip
        let packet = expect gzip.compress(Words, .BestSpeed)
        let heap   = Format.toString("PCOUNT  = %", packet.count)
        let depth  = Format.toString("ZBITPIX = %", bitpix)
        let cards: [19] string = [
            "XTENSION= 'BINTABLE'", "BITPIX  = 8", "NAXIS   = 2", "NAXIS1  = 8", "NAXIS2  = 1", "GCOUNT  = 1",
            "TFIELDS = 1", "ZIMAGE  = T", "ZNAXIS  = 2", "ZNAXIS1 = 3", "ZNAXIS2 = 1", "ZTILE1  = 3", "ZTILE2  = 1",
            "ZCMPTYPE= 'GZIP_1'", "TTYPE1  = 'COMPRESSED_DATA'", "TFORM1  = '1PB'",
            heap.toString(), depth.toString(), "END"]

        var data: ConcatBuffer
        data.addBigEndian(cast(u32, packet.count))
        data.addBigEndian(0_u32)
        data.addBytes(packet.toSlice())
        var file: Array!{u8}
        addFitsHdu(ref file, ["SIMPLE  = T", "BITPIX  = 8", "NAXIS   = 0", "EXTEND  = T", "END"], "")
        addFitsHdu(ref file, cards, nnBytes(data.toSlice()))
        let image = expect Image.decode("wide.fits", file.toSlice())
        Swag.require(image.width == 3 and image.height == 1)
        for expected, x in [5_u8, 200, 100]
        {
            let pixel = image.pixels.storage() + x * image.bytesPerPixel
            let value = image.pixelFormat == .GrayF32 ? (deref cast(*const f32, pixel)) : cast(f32, pixel[0])
            Swag.require(value == cast(f32, expected))
        }
    }
}
