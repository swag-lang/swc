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
    let bytes = cast(const [..] u8, Source)
    let image = expect Image.decode("dots.XBM", bytes)
    Swag.require(image.width == 9 and image.height == 2 and image.pixelFormat == .Gray8)
    Swag.require(Slice.equals(image.pixels.toSlice(), Expected))
    let probe = expect Image.decode("dots.xbm", bytes, {decodePixels: false})
    Swag.require(probe.width == 9 and probe.height == 2 and probe.pixels.isEmpty())
}

#test
{
    const Source = "#define old_width 9\n#define old_height 2\nstatic short old_bits[2] = {0x0102, 0x0001};"
    let bytes = cast(const [..] u8, Source)
    let image = expect Image.decode("old.xbm", bytes)
    const Expected: [18] u8 = [0, 255, 255, 255, 255, 255, 255, 255, 255,
                               255, 0, 255, 255, 255, 255, 255, 255, 0]
    Swag.require(Slice.equals(image.pixels.toSlice(), Expected))
    var rejected: Swag.Error
    discard catch Image.decode("old.xbm", bytes, {maxPixels: 17}) as rejected
    Swag.require(rejected.value() is UnsupportedFormatError)
    discard catch Image.decode("old.xbm", bytes[0 until bytes.count - 3]) as rejected
    Swag.require(rejected.value() is InvalidFormatError)
}

#test
{
    const Source = "#define first_width 8\n#define other_height 1\nstatic char first_bits[] = {0};"
    var rejected: Swag.Error
    discard catch Image.decode("conflict.xbm", cast(const [..] u8, Source)) as rejected
    Swag.require(rejected.value() is InvalidFormatError)
}
