#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

#test
{
    const Source = """
                   /* XBM using LSB-first pixels with arbitrary row padding */
                   #define dots_width 9
                   #define dots_height 2
                   #define dots_x_hot -1
                   static const unsigned char dots_bits[] = {0x02, 0xFF, /* row */ 0x01, 0xFE,};
                   """
    const Expected: [18] u8 = [0, 255, 255, 255, 255, 255, 255, 255, 255,
                               255, 0, 255, 255, 255, 255, 255, 255, 0]
    let bytes = cast([..] const u8, Source)
    let image = expect Image.decode("dots.XBM", bytes)
    Swag.require(image.width == 9 and image.height == 2 and image.pixelFormat == .Gray8)
    Swag.require(Slice.equals(image.pixels.toSlice(), Expected))
    let probe = expect Image.decode("dots.xbm", bytes, {decodePixels: false})
    Swag.require(probe.width == 9 and probe.height == 2 and probe.pixels.isEmpty())
}

#test
{
    const Source = "#define old_width 9\n#define old_height 2\nstatic short old_bits[2] = {0x0102, 0x0001};"
    let bytes = cast([..] const u8, Source)
    let image = expect Image.decode("old.xbm", bytes)
    const Expected: [18] u8 = [0, 255, 255, 255, 255, 255, 255, 255, 255,
                               255, 0, 255, 255, 255, 255, 255, 255, 0]
    Swag.require(Slice.equals(image.pixels.toSlice(), Expected))
    var rejected: Swag.Error
    discard catch Image.decode("old.xbm", bytes, {maxPixels: 17}) into rejected
    Swag.require(rejected.value() is UnsupportedFormatError)
    discard catch Image.decode("old.xbm", bytes[0 until bytes.count - 3]) into rejected
    Swag.require(rejected.value() is InvalidFormatError)
}

#test
{
    const Source = "#define first_width 8\n#define other_height 1\nstatic char first_bits[] = {0};"
    var rejected: Swag.Error
    discard catch Image.decode("conflict.xbm", cast([..] const u8, Source)) into rejected
    Swag.require(rejected.value() is InvalidFormatError)
}

// XBM bit one is black; bytes are LSB-first and each row starts on a byte boundary.
#test
{
    var image = Image.create(9, 2, .Gray8)
    for i in image.pixels.count
    {
        image.pixels[i] = 255
    }

    // Image storage is bottom-up; the serialized XBM rows are top-down.
    image.pixels[0]  = 0
    image.pixels[8]  = 0
    image.pixels[10] = 127
    image.pixels[11] = 128
    image.pixels[17] = 0

    const Expected = "#define swag_width 9\n#define swag_height 2\nstatic unsigned char swag_bits[] = {\n    2, 1,\n    1, 1,\n};\n"
    Swag.require(Image.canSave("bitmap.xbm"))
    let bytes = expect image.encodeToBytes("bitmap.xbm")
    Swag.require(Slice.equals(bytes.toSlice(), cast([..] const u8, Expected)))
    let decoded = expect Image.decode("bitmap.xbm", bytes.toSlice())
    Swag.require(decoded.width == image.width and decoded.height == image.height)
    Swag.require(decoded.pixelFormat == .Gray8)
    for index in image.pixels.count
    {
        let expected = image.pixels[index] < 128 ? 0_u8 : 255_u8
        Swag.require(decoded.pixels[index] == expected)
    }
}

// Widths around byte boundaries keep unused high bits clear and roundtrip all pixels.
#test
{
    const Widths:   [3] s32    = [1, 8, 9]
    const Expected: [3] string = [
        "#define swag_width 1\n#define swag_height 1\nstatic unsigned char swag_bits[] = {\n    1,\n};\n",
        "#define swag_width 8\n#define swag_height 1\nstatic unsigned char swag_bits[] = {\n    255,\n};\n",
        "#define swag_width 9\n#define swag_height 1\nstatic unsigned char swag_bits[] = {\n    255, 1,\n};\n"]
    for index in Widths.count
    {
        let width = Widths[index]
        var image = Image.create(width, 1, .Gray8)
        for pixel in image.pixels.count
        {
            image.pixels[pixel] = 0
        }

        let encoded = expect image.encodeToBytes("padding.xbm")
        Swag.require(Slice.equals(encoded.toSlice(), cast([..] const u8, Expected[index])))
        let decoded = expect Image.decode("padding.xbm", encoded.toSlice())
        Swag.require(decoded.width == width and decoded.height == 1)
        Swag.require(Slice.equals(decoded.pixels.toSlice(), image.pixels.toSlice()))
    }
}
