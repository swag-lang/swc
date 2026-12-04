#global if #command == Swag.CompilerCommand.Test

using Swag, Core, Core.Errors

// Both extensions use the same decoder registered by Pixel.
#test
{
    Swag.require(Image.canLoad("icon.XPM") and Image.canLoad("portrait.picon"))
}

// C comments, escaped pixel keys, color selection and optional extensions.
#test
{
    var source = String.from("/* XPM */\nstatic const char *pix[] = {\n")
    source += "\"4 2 4 1 0 0 XPMEXT\", // dimensions\n"
    source += "\"  c None\",\". c #123456\",\"a s accent g #102030 c Dark Slate Gray\",\"\\\" c #F0A\",\n"
    source += "\" .a\\042\", /* bottom row follows */ \"\\042a. \",\n"
    source += "\"XPMEXT author\",\"A comment\",\"XPMENDEXT\"\n};"
    let image = expect Image.decode("icon.xpm", source.toSlice())
    const Expected: [32] u8 = [240, 0, 160, 255, 47, 79, 79, 255, 18, 52, 86, 255, 0, 0, 0, 0,
                               0, 0, 0, 0, 18, 52, 86, 255, 47, 79, 79, 255, 240, 0, 160, 255]
    Swag.require(image.width == 4 and image.height == 2 and image.pixelFormat == .RGBA8)
    Swag.require(image.alphaMode == .Straight and image.byteCount == Expected.count)
    Swag.require(Memory.compare(image.pixels.storage(), Expected.buffer, Expected.count) == 0)
}

// XPM2 preserves space pixel codes and resolves X11 names with their X11 values.
#test
{
    let source = "! XPM2\r\n! comment\n\n6 1 6 1\n  c None\ng c green\na c Gray\np c purple\nh g4 grEy50\nr m rgb:a/0/ff\n gaphr\n"
    let image  = expect Image.decode("icon.picon", cast(const [..] u8, source))
    const Expected: [24] u8 = [0, 0, 0, 0, 0, 255, 0, 255, 190, 190, 190, 255,
                               160, 32, 240, 255, 127, 127, 127, 255, 170, 0, 255, 255]
    Swag.require(image.width == 6 and image.height == 1 and image.pixelFormat == .RGBA8)
    Swag.require(image.byteCount == Expected.count and Memory.compare(image.pixels.storage(), Expected.buffer, Expected.count) == 0)
}

// Probe only reads the geometry. Pixel decoding remains subject to byte limits.
#test
{
    let source = cast(const [..] u8, "/* XPM */\nstatic char * pix[] = {\"8 4 3 2\"")
    let image  = expect Image.decode("probe.xpm", source, {decodePixels: false})
    Swag.require(image.width == 8 and image.height == 4 and image.pixelFormat == .RGBA8 and image.pixels.isEmpty())

    var error: Swag.Error
    catch { discard try Image.decode("probe.xpm", source, {maxDecodedBytes: 127}) } as error
    Swag.require(error.value() is UnsupportedFormatError)
}

// Invalid palettes, raster rows, and C arrays report invalid data through Image.decode.
#test
{
    for source in ["! XPM2\n1 1 2 1\na c red\na c blue\na", "! XPM2\n1 1 1 1\na c red\nb",
                   "! XPM2\n2 1 1 1\na c red\na", "! XPM2\n1 1 1 1\na c #XYZ\na",
                   "! XPM2\n42949672960 1 1 1\na c red\na", "! XPM2\n1 1 900 1\na c red\na",
                   "/* XPM */\nchar *pix[]={\"1 1 1 1\",\"a c red\"\"a\"};",
                   "/* XPM */\nchar *pix[]={\"1 1 1 1\",\"a c red\",\"a\";"]
    {
        var error: Swag.Error
        catch { discard try Image.decode("bad.xpm", cast(const [..] u8, source)) } as error
        Swag.require(error.value() is InvalidFormatError)
    }
}

// Longer pixel codes retain their full value, including spaces and bytes after the first word.
#test
{
    let source = "! XPM2\n3 1 3 8\nabcdefg1 c #070809\nabcdefg2 c #0a0b0c\n         c None\nabcdefghabcdefg2        \n"
    let bytes  = cast(const [..] u8, source)
    var error: Swag.Error
    catch { discard try Image.decode("wide.xpm", bytes) } as error
    Swag.require(error.value() is InvalidFormatError)

    let valid = "! XPM2\n3 1 3 8\nabcdefg1 c #070809\nabcdefg2 c #0a0b0c\n         c None\nabcdefg1abcdefg2        \n"
    let image = expect Image.decode("wide.xpm", cast(const [..] u8, valid))
    const Expected: [12] u8 = [7, 8, 9, 255, 10, 11, 12, 255, 0, 0, 0, 0]
    Swag.require(Memory.compare(image.pixels.storage(), Expected.buffer, Expected.count) == 0)
}

// The C row scanner crosses SIMD chunks before it decodes an escaped two-byte key.
#test
{
    var source = String.from("/* XPM */\nstatic char * pix[] = {\"2048 1 2 2\",\"aa c #102030\",\"a\\\" c None\",\"")
    for 2047
    {
        source += "aa"
    }

    source += "a\\\"\"};"

    let image  = expect Image.decode("dense.xpm", source.toSlice())
    let pixels = cast(const [*] u32, image.pixels.storage())
    for i in 2047
    {
        Swag.require(pixels[i] == Math.littleEndianToNative(0xFF30_2010_u32))
    }

    Swag.require(pixels[2047] == 0)
}
