#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Errors

func fitsBytes(cards: const [..] string, samples: const [..] u8)->Array!{u8}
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
    let values = cast(const [*] u16, image.pixels.storage())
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
    let values = cast(const [*] f32, image.pixels.storage())
    let blank  = cast(const [*] u32, image.pixels.storage())[2]
    Swag.require(values[0] == -1 and values[1] == 3)
    Swag.require((blank & 0x7F80_0000) == 0x7F80_0000 and (blank & 0x007F_FFFF) != 0)
}

// Floating-point data uses IEEE big-endian words.
#test
{
    const Cards: [5] string = [
        "SIMPLE  = T", "BITPIX  = -32", "NAXIS   = 1", "NAXIS1  = 2", "END"]
    let bytes  = fitsBytes(Cards, [0x3F_u8, 0x80, 0, 0, 0xC0, 0x20, 0, 0])
    let image  = expect Image.decode("float.fits", bytes.toSlice())
    let values = cast(const [*] f32, image.pixels.storage())
    Swag.require(image.pixelFormat == .GrayF32 and values[0] == 1.0_f32 and values[1] == -2.5_f32)
}

// Reject bad shapes and truncated data before allocating, even during normal loading.
#test
{
    const Cards: [6] string = [
        "SIMPLE  = T", "BITPIX  = 8", "NAXIS   = 2", "NAXIS1  = 10", "NAXIS2  = 10", "END"]
    let bytes = fitsBytes(Cards, [1_u8, 2])
    var image:     Image
    var truncated: Swag.Error
    catch { image = try Image.decode("truncated.fits", bytes.toSlice()) } as truncated
    Swag.require(truncated.value() is InvalidFormatError)

    var limited: Swag.Error
    catch { image = try Image.decode("limit.fits", bytes.toSlice(), {decodePixels: false, maxPixels: 99}) } as limited
    Swag.require(limited.value() is UnsupportedFormatError)

    const Cube: [8] string = [
        "SIMPLE  = T", "BITPIX  = -32", "NAXIS   = 3", "NAXIS1  = 2", "NAXIS2  = 2",
        "NAXIS3  = 3", "CTYPE3  = 'FREQ'", "END"]
    let cube = fitsBytes(Cube, "")
    var unsupported: Swag.Error
    catch { image = try Image.decode("cube.fits", cube.toSlice(), {decodePixels: false}) } as unsupported
    Swag.require(unsupported.value() is UnsupportedFormatError)
}

func addFitsHdu(file: *Array!{u8}, cards: const [..] string, samples: const [..] u8, fill = 0_u8)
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
    addFitsHdu(&file, Primary, "")
    addFitsHdu(&file, Text, "one two ", ' ')
    addFitsHdu(&file, Binary, table)
    addFitsHdu(&file, Empty, "")
    addFitsHdu(&file, Science, [0x80_u8, 0, 0, 0])
    addFitsHdu(&file, Cube, [1_u8, 2, 3])
    addFitsHdu(&file, Final, [4_u8, 7])

    let first = expect Image.decode("telescope.fit", file.toSlice())
    Swag.require(first.width == 2 and first.height == 1 and first.pixelFormat == .Gray16)
    Swag.require(first.metadata[0].isTag("XTENSION") and first.metadata[10].isTag("OBJECT"))
    Swag.require(cast(string, first.metadata[10].toSlice()) == "'A / B'")
    let words = cast(const [*] u16, first.pixels.storage())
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

    var outcome: Swag.Error
    discard catch ImageReader.decode("limited.fits", file.toSlice(), {maxFrames: 1}) as outcome
    Swag.require(outcome.value() is UnsupportedFormatError)

    let truncated = file.toSlice()[until 4 * 2880]
    discard catch Image.decode("truncated-table.fits", truncated) as outcome
    Swag.require(outcome.value() is InvalidFormatError)
}

#test
{
    const First: [7] string = [
        "SIMPLE  = T", "BITPIX  = 8", "NAXIS   = 2", "NAXIS1  = 1", "NAXIS2  = 1", "EXTEND  = T", "END"]
    const Extra: [8] string = [
        "XTENSION= 'IMAGE   '", "BITPIX  = 8", "NAXIS   = 2", "NAXIS1  = 4", "NAXIS2  = 1",
        "PCOUNT  = 0", "GCOUNT  = 1", "END"]
    var file: Array!{u8}
    addFitsHdu(&file, First, [11_u8])
    addFitsHdu(&file, Extra, [12_u8, 13, 14, 15])

    let image = expect Image.decode("primary.fits", file.toSlice(), {maxPixels: 1})
    Swag.require(image.width == 1 and image.pixels[0] == 11)
    var reader = expect ImageReader.decode("primary.fits", file.toSlice())
    Swag.require(reader.info.frames.count == 2 and reader.info.frames[0].name == "Primary")
    let extension = expect reader.read(1)
    Swag.require(extension.width == 4 and extension.pixels[3] == 15)

    var outcome: Swag.Error
    discard catch ImageReader.decode("oversized.fits", file.toSlice(), {maxPixels: 1}) as outcome
    Swag.require(outcome.value() is UnsupportedFormatError)
}

#test
{
    const Empty:    [4] string = ["SIMPLE  = T", "BITPIX  = 8", "NAXIS   = 0", "END"]
    const Overflow: [8] string = [
        "XTENSION= 'BINTABLE'", "BITPIX  = 8", "NAXIS   = 2", "NAXIS1  = 9223372036854775807", "NAXIS2  = 4",
        "PCOUNT  = 2", "GCOUNT  = 1", "END"]
    var file: Array!{u8}
    addFitsHdu(&file, Empty, "")
    addFitsHdu(&file, Overflow, "")

    var outcome: Swag.Error
    discard catch Image.decode("overflow.fts", file.toSlice()) as outcome
    Swag.require(outcome.value() is InvalidFormatError)
}
