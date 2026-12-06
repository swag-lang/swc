#global if #command == Swag.CompilerCommand.Test

using Swag, Core, Core.Errors

private func netpbmFixture(header: string, raster: maybe [..] const u8 = null)->Array!{u8}
{
    var bytes: #returntype
    bytes.add(cast([..] const u8, header))
    if raster
    {
        bytes.add(raster)
    }

    return bytes
}

// The portable anymap family is available through the normal image registry.
#test
{
    for name in ["sample.PNM", "sample.pbm", "sample.pgm", "sample.ppm", "sample.pam", "sample.pfm"]
    {
        Swag.require(Image.canLoad(name))
    }
}

// Plain PBM admits adjacent samples, PGM scales the maximum, and PPM keeps RGB order.
#test
{
    let pbmBytes = netpbmFixture("P1\n# comment\r\n3 2\n010\n1 # between samples\n01")
    let pbm      = expect Image.decode("plain.pbm", pbmBytes.toSlice())
    const Bitmap: [6] u8 = [0, 255, 0, 255, 0, 255]
    Swag.require(pbm.width == 3 and pbm.height == 2 and pbm.pixelFormat == .Gray8)
    Swag.require(pbm.byteCount == Bitmap.count and Memory.compare(pbm.pixels.storage(), Bitmap.buffer, Bitmap.count) == 0)

    let pgmBytes = netpbmFixture("P2\n3 2\n15\n0 4 15\n2 5 9")
    let pgm      = expect Image.decode("plain.pgm", pgmBytes.toSlice())
    const Gray: [6] u8 = [34, 85, 153, 0, 68, 255]
    Swag.require(pgm.pixelFormat == .Gray8 and pgm.byteCount == Gray.count)
    Swag.require(Memory.compare(pgm.pixels.storage(), Gray.buffer, Gray.count) == 0)

    let ppmBytes = netpbmFixture("P3\n2 2\n100\n100 50 0   5 10 20\n0 1 2   # last pixel\n50 75 100")
    let ppm      = expect Image.decode("plain.ppm", ppmBytes.toSlice())
    const Color: [12] u8 = [0, 3, 5, 128, 191, 255, 255, 128, 0, 13, 26, 51]
    Swag.require(ppm.width == 2 and ppm.height == 2 and ppm.pixelFormat == .RGB8)
    Swag.require(ppm.byteCount == Color.count and Memory.compare(ppm.pixels.storage(), Color.buffer, Color.count) == 0)
}

// Raw PBM restarts on a byte boundary for each row and ignores unused padding bits.
#test
{
    let bytes = netpbmFixture("P4\n9 2# end of header\n", [0xAA_u8, 0xFF, 0x55, 0x05])
    let image = expect Image.decode("raw.pbm", bytes.toSlice())
    const Expected: [18] u8 = [255, 0, 255, 0, 255, 0, 255, 0, 255,
                               0, 255, 0, 255, 0, 255, 0, 255, 0]
    Swag.require(image.width == 9 and image.height == 2 and image.pixelFormat == .Gray8)
    Swag.require(image.byteCount == Expected.count and Memory.compare(image.pixels.storage(), Expected.buffer, Expected.count) == 0)
}

// An initial binary newline, space, or comment marker belongs to the raster.
#test
{
    const Samples: [3] u8 = [10, ' ', '#']
    for header in ["P5\n3 1\n255\n", "P5\n3 1\n255\r", "P5\r\n3 1\r\n255\r\n"]
    {
        let bytes = netpbmFixture(header, Samples)
        let image = expect Image.decode("raw.pgm", bytes.toSlice())
        Swag.require(image.pixelFormat == .Gray8 and image.byteCount == Samples.count)
        Swag.require(Memory.compare(image.pixels.storage(), Samples.buffer, Samples.count) == 0)
    }
}

// Sixteen-bit samples stay full precision in native byte order.
#test
{
    let bytes = netpbmFixture("P6\n1 2\n65535\n", [0xFF_u8, 0xFF, 0x12, 0x34, 0, 0, 0x12, 0, 0x01, 0x23, 0xFE, 0xDC])
    let image = expect Image.decode("raw.ppm", bytes.toSlice())
    const Expected: [6] u16 = [0x1200, 0x0123, 0xFEDC, 0xFFFF, 0x1234, 0x0000]
    Swag.require(image.width == 1 and image.height == 2 and image.pixelFormat == .RGB16)
    Swag.require(image.byteCount == #sizeof(Expected) and Memory.compare(image.pixels.storage(), Expected.buffer, #sizeof(Expected)) == 0)

    // Five samples exercise one scaled vector and one tail in both byte orders.
    let little = netpbmFixture("Pf\n5 1\n-2.0\n", [
        0x00_u8, 0x00, 0x80, 0x40, 0x00, 0x00, 0x80, 0xBF, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xE0, 0x40, 0x00, 0x00, 0xC0, 0xC0])
    let big = netpbmFixture("Pf\n5 1\n2.0\n", [
        0x40_u8, 0x80, 0x00, 0x00, 0xBF, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40, 0xE0, 0x00, 0x00, 0xC0, 0xC0, 0x00, 0x00])
    const Gray: [5] f32 = [2, -0.5, 0, 3.5, -3]
    for bytes in [little.toSlice(), big.toSlice()]
    {
        let gray = expect Image.decode("float.pfm", bytes)
        Swag.require(gray.pixelFormat == .GrayF32)
        Swag.require(Memory.compare(gray.pixels.storage(), Gray.buffer, #sizeof(Gray)) == 0)
    }
}

// Geometry probing skips pixels and the same sized raster obeys the decode byte limit.
#test
{
    let bytes = netpbmFixture("P6\n2 2\n255\n")
    let image = expect Image.decode("header.ppm", bytes.toSlice(), {decodePixels: false})
    Swag.require(image.width == 2 and image.height == 2 and image.pixelFormat == .RGB8 and image.pixels.isEmpty())

    var error: Swag.Error
    catch { discard try Image.decode("header.ppm", bytes.toSlice(), {maxDecodedBytes: 11}) } into error
    Swag.require(error.value() is UnsupportedFormatError)
}

// Invalid tokens, samples, and truncated rasters fail through the public decoder.
#test
{
    for source in ["P5\n1 1\n255", "P6\n1 1\n255\nAB", "P2\n1 1\n15\n16",
                   "P5\n1 1\n15\nA", "P2\n42949672960 1\n255\n0", "P1\n2 1\n02",
                   "P6\n0 1\n255\n", "P4\n9 1\n!"]
    {
        let bytes = netpbmFixture(source)
        var error: Swag.Error
        catch { discard try Image.decode("invalid.pnm", bytes.toSlice()) } into error
        Swag.require(error.value() is InvalidFormatError)
    }
}

// Visual PAM keeps grayscale and RGBA alpha samples straight in file order within each row.
#test
{
    let header = "P7\n# PAM\nDEPTH 4\nWIDTH 2\nHEIGHT 1\nMAXVAL 15\nTUPLTYPE RGB_ALPHA\nENDHDR\n"
    let bytes  = netpbmFixture(header, [15_u8, 0, 3, 5, 0, 6, 12, 15])
    let image  = expect Image.decode("alpha.pam", bytes.toSlice())
    const Expected: [8] u8 = [255, 0, 51, 85, 0, 102, 204, 255]
    Swag.require(image.width == 2 and image.height == 1 and image.pixelFormat == .RGBA8)
    Swag.require(image.alphaMode == .Straight and Memory.compare(image.pixels.storage(), Expected.buffer, Expected.count) == 0)

    let grayBytes = netpbmFixture("P7\r\nWIDTH 1\r\nHEIGHT 1\r\nDEPTH 2\r\nMAXVAL 65535\r\nENDHDR\r\n", [0x12_u8, 0x34, 0xFE, 0xDC])
    let gray      = expect Image.decode("alpha.pam", grayBytes.toSlice())
    const Gray: [2] u16 = [0x1234, 0xFEDC]
    Swag.require(gray.pixelFormat == .GrayAlpha16 and Memory.compare(gray.pixels.storage(), Gray.buffer, #sizeof(Gray)) == 0)

    let bitmapBytes = netpbmFixture("P7\nWIDTH 2\nHEIGHT 1\nDEPTH 1\nMAXVAL 1\nTUPLTYPE BLACKANDWHITE\nENDHDR\n", [0_u8, 1])
    let bitmap      = expect Image.decode("bits.pam", bitmapBytes.toSlice())
    Swag.require(bitmap.pixelFormat == .Gray8 and bitmap.pixels[0] == 0 and bitmap.pixels[1] == 255)
}

// Malformed PAM headers and a tuple requiring unknown color semantics fail cleanly.
#test
{
    for source in ["P7\nWIDTH 1\nWIDTH 2\nHEIGHT 1\nDEPTH 1\nMAXVAL 255\nENDHDR\nA",
                   "P7\nWIDTH 1\nHEIGHT 1\nDEPTH 1\nMAXVAL 255\nTUPLTYPE RGB\nENDHDR\nA",
                   "P7\nWIDTH 2\nHEIGHT 1\nDEPTH 1\nMAXVAL 255\nENDHDR\nA"]
    {
        let bytes = netpbmFixture(source)
        var error: Swag.Error
        catch { discard try Image.decode("invalid.pam", bytes.toSlice()) } into error
        Swag.require(error.value() is InvalidFormatError)
    }

    let cmyk = netpbmFixture("P7\nWIDTH 1\nHEIGHT 1\nDEPTH 4\nMAXVAL 255\nTUPLTYPE CMYK\nENDHDR\nABCD")
    var error: Swag.Error
    catch { discard try Image.decode("cmyk.pam", cmyk.toSlice()) } into error
    Swag.require(error.value() is UnsupportedFormatError)
}

// PFM keeps bottom-first ordering, switches endian order, and preserves signed HDR samples.
#test
{
    let rgbBytes = netpbmFixture("PF\n1 2\n1.0\n", [
        0x40_u8, 0, 0, 0, 0xBF, 0x80, 0, 0, 0x3F, 0, 0, 0,
        0x3F, 0x80, 0, 0, 0x40, 0x80, 0, 0, 0, 0, 0, 0])
    let rgb = expect Image.decode("float.pfm", rgbBytes.toSlice())
    const Rgb: [6] f32 = [2, -1, 0.5, 1, 4, 0]
    Swag.require(rgb.width == 1 and rgb.height == 2 and rgb.pixelFormat == .RGBF32)
    Swag.require(Memory.compare(rgb.pixels.storage(), Rgb.buffer, #sizeof(Rgb)) == 0)

    let grayBytes = netpbmFixture("Pf\n2 1\n-2.0\n", [0_u8, 0, 0x80, 0x40, 0, 0, 0x80, 0xBF])
    let gray      = expect Image.decode("float.pfm", grayBytes.toSlice())
    const Gray: [2] f32 = [2, -0.5]
    Swag.require(gray.pixelFormat == .GrayF32 and Memory.compare(gray.pixels.storage(), Gray.buffer, #sizeof(Gray)) == 0)
}
