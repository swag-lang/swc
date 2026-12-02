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
