#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

#test
{
    const Samples: [10] u16 = [0x00FF, 0x7FFF, 0x1234, 0xFEED, 0x9EFF,
                               0x0001, 0xFFFF, 0xAA55, 0x7EAD, 0x1200]
    let source = Image.create(5, 2, .Gray16, Swag.makeSlice(cast([*] const u8, Samples.buffer), #sizeof(Samples)))
    let pgm    = expect source.encodeToBytes("frame.PGM")
    let pnm    = expect source.encodeToBytes("frame.pnm")
    Swag.require(Slice.equals(pgm.toSlice(), pnm.toSlice()))
    const Header = "P5\n5 2\n65535\n"
    Swag.require(Slice.equals(pgm.toSlice()[until Header.count], Header))
    let begin = Header.count
    Swag.require(pgm[begin] == 0 and pgm[begin + 1] == 1 and pgm[begin + 2] == 255 and pgm[begin + 3] == 255)
    let decoded = expect Image.decode("frame.pgm", pgm.toSlice())
    Swag.require(decoded.pixelFormat == .Gray16 and Slice.equals(decoded.pixels.toSlice(), source.pixels.toSlice()))
}

#test
{
    const Bgr: [12] u8 = [35, 75, 120, 21, 22, 23, 140, 25, 16, 51, 52, 53]
    const Rgb: [12] u8 = [120, 75, 35, 23, 22, 21, 16, 25, 140, 53, 52, 51]
    let source   = Image.create(2, 2, .BGR8, Bgr)
    let expected = Image.create(2, 2, .RGB8, Rgb)
    let ppm      = expect source.encodeToBytes("frame.PPM")
    let pnm      = expect source.encodeToBytes("frame.pnm")
    Swag.require(Slice.equals(ppm.toSlice(), pnm.toSlice()))
    let decoded = expect Image.decode("frame.ppm", ppm.toSlice())
    Swag.require(decoded.pixelFormat == .RGB8 and Slice.equals(decoded.pixels.toSlice(), expected.pixels.toSlice()))
}

#test
{
    const PixelCount = 37
    var mono  = Image.create(PixelCount, 2, .Gray8)
    var wide  = Image.create(PixelCount, 2, .Gray16)
    let words = cast([*] u16, wide.pixels.storage())
    for y in 2
    {
        for x in PixelCount
        {
            let at    = y * PixelCount + x
            let black = x % 8 == 0 or x % 8 == 3 or (x % 8 == 6 and not y)
            mono.pixels[at] = black ? 127 : 128
            words[at]       = black ? 32767 : 32768
        }
    }

    let fromBytes = expect mono.encodeToBytes("frame.pbm")
    let fromWords = expect wide.encodeToBytes("frame.pbm")
    Swag.require(Slice.equals(fromBytes.toSlice(), fromWords.toSlice()))
    const Header = "P4\n37 2\n"
    Swag.require(Slice.equals(fromBytes.toSlice()[until Header.count], Header))
    const Raster: [10] u8 = [0x90, 0x90, 0x90, 0x90, 0x90, 0x92, 0x92, 0x92, 0x92, 0x90]
    Swag.require(Slice.equals(fromBytes.toSlice()[Header.count to], Raster))
    let decoded = expect Image.decode("frame.pbm", fromBytes.toSlice())
    for value, i in mono.pixels
    {
        Swag.require(decoded.pixels[i] == (value < 128 ? 0 : 255))
    }
}

#test
{
    for format in [PixelFormat.GrayAlpha8, .GrayAlpha16, .RGBA8, .RGBA16, .RGB16]
    {
        var image = Image.create(17, 3, format)
        for i in image.byteCount
        {
            image.pixels[i] = cast(u8, (i * 17 + 97) & 255)
        }

        let bytes   = expect image.encodeToBytes("alpha.pam")
        let decoded = expect Image.decode("alpha.pam", bytes.toSlice())
        Swag.require(decoded.pixelFormat == format and decoded.alphaMode == .Straight)
        Swag.require(Slice.equals(decoded.pixels.toSlice(), image.pixels.toSlice()))
    }
}

#test
{
    let gray = Image.create(1, 1, .Gray8)
    let rgb  = Image.create(1, 1, .RGB8)
    for name in ["image.pgm", "image.pbm", "image.ppm", "image.pnm", "image.pam"]
    {
        Swag.require(Image.canSave(name))
    }

    var error: Swag.Error
    discard catch gray.encodeToBytes("image.ppm") into error
    Swag.require(error.value() is UnsupportedFormatError)
    discard catch rgb.encodeToBytes("image.pbm") into error
    Swag.require(error.value() is UnsupportedFormatError)
    discard catch rgb.encodeToBytes("image.pnm", Dpx.EncodeOptions{}) into error
    Swag.require(error.value() is BadParameterError)
}
