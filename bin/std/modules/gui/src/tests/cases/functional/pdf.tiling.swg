#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

// A colored cell keeps its phase under a later CTM, and the paint and clip both limit it.
#test
{
    const Pattern   = "/Type /Pattern /PatternType 1 /PaintType 1 /TilingType 1 /Resources << >>"
    const Content   = """
        q /Pattern cs /A scn 10 5 38 18 re f Q
        q /Cs cs /B scn 60 4 25 20 re f Q
        q /Cs cs /A scn 1 0 0 1 33 35 cm 5 0 13 15 re W n 0 0 30 30 re f Q
        q /Pattern cs /A scn 1 0 1 rg 0 70 3 3 re f Q
        """
    const Resources = "/ColorSpace << /Cs [/Pattern] >> /Pattern << /A 5 0 R /B 6 0 R >>"
    var extra: Array!{u8}
    addStreamObject(ref extra,
                    5,
                    Format.toString("% %", Pattern, "/BBox [0 0 20 20] /XStep 20 /YStep 20").toString(),
                    cast([..] const u8, "0.2 0.4 0.8 rg 5 5 10 10 re f"))

    var zlib: Compress.ZLib
    let smallCell = #move expect zlib.compress(cast([..] const u8, "0.8 0.2 0.2 rg 0 0 8 8 re f"))
    addStreamObject(ref extra, 6, Format.toString("% %", Pattern, "/BBox [0 0 8 8] /XStep 16 /YStep 16 /Filter /FlateDecode").toString(), smallCell.toSlice())

    let input    = singlePagePdf(Resources, cast([..] const u8, Content), extra.toSlice(), "[0 0 100 80]")
    let document = #move expect Document.decode(input.toSlice())
    let page     = document.editPage(0)
    Swag.require(page.items.count == 4)
    let image = expect page.render()
    let blue  = Color.fromRgb(51, 102, 204).argb
    let red   = Color.fromRgb(204, 51, 51).argb
    Swag.require(image.pixelColor(11, 69).argb == blue and image.pixelColor(26, 69).argb == blue)
    Swag.require(image.pixelColor(16, 69).argb == Argb.White and image.pixelColor(49, 69).argb == Argb.White)
    Swag.require(image.pixelColor(66, 74).argb == red and image.pixelColor(82, 74).argb == red)
    Swag.require(image.pixelColor(74, 74).argb == Argb.White)
    Swag.require(image.pixelColor(46, 32).argb == blue)
    Swag.require(image.pixelColor(52, 32).argb == Argb.White and image.pixelColor(46, 29).argb == Argb.White)
    Swag.require(image.pixelColor(1, 8).argb == Argb.Magenta)

    let saved = #move expect Document.decode((expect document.encode()).toSlice())
    let again = expect saved.editPage(0).render()
    Swag.require(Slice.equals(image.pixels.toSlice(), again.pixels.toSlice()))
}

// The expansion refuses overlapping, rotated, uncolored, complex, and excessive tiles.
#test
{
    const Base      = "/Type /Pattern /PatternType 1 /TilingType 1 /Resources << >>"
    const Cell      = cast([..] const u8, "0 g 0 0 10 10 re f")
    const Content   = """
        /Pattern cs /Overlap scn 0 0 100 80 re f
        /Pattern cs /Rotated scn 0 0 100 80 re f
        /Tinted cs 0.5 /Stencil scn 0 0 100 80 re f
        /Tinted cs 0.5 /TooMany scn 0 0 100 80 re f
        /Pattern cs /Many scn 0 0 100 80 re f
        /Pattern cs /Complex scn 0 0 100 80 re f
        /Pattern cs /Empty scn 0 0 100 80 re f
        """
    const Resources = """
        /ColorSpace << /Tinted [/Pattern /DeviceGray] >>
        /Pattern << /Overlap 5 0 R /Rotated 6 0 R /Stencil 7 0 R /Many 8 0 R /Complex 9 0 R /Empty 10 0 R /TooMany 11 0 R >>
        """
    var extra: Array!{u8}
    addStreamObject(ref extra, 5, Format.toString("% %", Base, "/PaintType 1 /BBox [0 0 10 10] /XStep 5 /YStep 5").toString(), Cell)
    addStreamObject(ref extra, 6, Format.toString("% %", Base, "/PaintType 1 /BBox [0 0 10 10] /XStep 10 /YStep 10 /Matrix [0 1 -1 0 0 0]").toString(), Cell)
    addStreamObject(ref extra, 7, Format.toString("% %", Base, "/PaintType 2 /BBox [0 0 10 10] /XStep 10 /YStep 10").toString(), cast([..] const u8, "0 0 10 10 re f"))
    addStreamObject(ref extra, 8, Format.toString("% %", Base, "/PaintType 1 /BBox [0 0 1 1] /XStep 1 /YStep 1").toString(), cast([..] const u8, "0 g 0 0 1 1 re f"))
    addStreamObject(ref extra, 9, Format.toString("% %", Base, "/PaintType 1 /BBox [0 0 10 10] /XStep 10 /YStep 10").toString(), cast([..] const u8, "0 g 0 0 10 10 re f 1 1 m 5 5 l S"))
    addStreamObject(ref extra, 10, Format.toString("% %", Base, "/PaintType 1 /BBox [0 0 10 10] /XStep 10 /YStep 10").toString(), cast([..] const u8, ""))
    addStreamObject(ref extra,
                    11,
                    Format.toString("% %", Base, "/PaintType 2 /BBox [0 0 10 10] /XStep 10 /YStep 10").toString(),
                    cast([..] const u8, "0 0 2 10 re f 4 0 2 10 re f 8 0 2 10 re f"))
    let input    = singlePagePdf(Resources, cast([..] const u8, Content), extra.toSlice(), "[0 0 100 80]")
    let document = #move expect Document.decode(input.toSlice())
    Swag.require(document.pages[0].items.count == 1)
    Swag.require(document.pages[0].items[0].fillColor.r == 128)
}

// An uncolored RGB cell inherits its tint and keeps separate bands in each tile.
#test
{
    const Resources = "/ColorSpace << /Cs [/Pattern /DeviceRGB] >> /Pattern << /Bands 5 0 R >>"
    const Content   = "/Cs cs 0.8 0.2 0.2 /Bands scn 0 0 60 30 re f"
    var extra: Array!{u8}
    addStreamObject(ref extra,
                    5,
                    "/Type /Pattern /PatternType 1 /PaintType 2 /TilingType 1 /BBox [0 0 30 30] /XStep 30 /YStep 30 /Resources << >>",
                    cast([..] const u8, "0 0 10 30 re f 20 0 10 30 re f"))
    let input    = singlePagePdf(Resources, cast([..] const u8, Content), extra.toSlice(), "[0 0 60 30]")
    let document = #move expect Document.decode(input.toSlice())
    let page     = document.editPage(0)
    Swag.require(page.items.count == 1)
    let fill = page.items[0].fillColor
    Swag.require(fill.r == 204 and fill.g == 51,
                 Format.toString("Unexpected RGB tint %, %, %", fill.r, fill.g, fill.b).toString())
    let image = expect page.render()
    let red   = Color.fromRgb(204, 51, 51).argb
    Swag.require(image.pixelColor(5, 15).argb == red and image.pixelColor(25, 15).argb == red)
    Swag.require(image.pixelColor(15, 15).argb == Argb.White and image.pixelColor(45, 15).argb == Argb.White)
    Swag.require(image.pixelColor(35, 15).argb == red and image.pixelColor(55, 15).argb == red)

    let saved = #move expect Document.decode((expect document.encode()).toSlice())
    let again = expect saved.editPage(0).render()
    Swag.require(Slice.equals(image.pixels.toSlice(), again.pixels.toSlice()))
}

// Overflowing transformed steps cannot paint or consume any of the valid tiles' budget.
#test
{
    const Pattern   = "/Type /Pattern /PatternType 1 /PaintType 1 /TilingType 1 /Resources << >> /BBox [0 0 1 1]"
    const Matrix    = "/Matrix [10000000000 0 0 10000000000 0 0]"
    const Resources = "/Pattern << /HugeX 5 0 R /HugeY 6 0 R /Regular 7 0 R >>"
    const Content   = """
        /Pattern cs /HugeX scn 0 0 512 8 re f
        /HugeY scn 0 0 512 8 re f
        /Regular scn
        0 0 512 1 re f
        0 1 512 1 re f
        0 2 512 1 re f
        0 3 512 1 re f
        0 4 512 1 re f
        0 5 512 1 re f
        0 6 512 1 re f
        0 7 512 1 re f
        """
    var step: String
    step += "1"
    for 300
    {
        step += "0"
    }

    step += ".0"
    let finiteStep = expect StrConv.toF64(step.toString())
    Swag.require(Core.Math.isFinite(finiteStep) and finiteStep > 1e299)
    let hugeX   = Format.toString("% % /XStep % /YStep 1", Pattern, Matrix, step.toString())
    let hugeY   = Format.toString("% % /XStep 1 /YStep %", Pattern, Matrix, step.toString())
    let regular = Format.toString("% /XStep 1 /YStep 1", Pattern)
    var extra: Array!{u8}
    addStreamObject(ref extra, 5, hugeX.toString(), cast([..] const u8, "1 0 0 rg 0 0 1 1 re f"))
    addStreamObject(ref extra, 6, hugeY.toString(), cast([..] const u8, "1 0 0 rg 0 0 1 1 re f"))
    addStreamObject(ref extra, 7, regular.toString(), cast([..] const u8, "0 g 0 0 1 1 re f"))
    let input    = singlePagePdf(Resources, cast([..] const u8, Content), extra.toSlice(), "[0 0 512 8]")
    let document = #move expect Document.decode(input.toSlice())
    let items    = document.pages[0].items
    Swag.require(items.count == 8)
    for item in items
    {
        Swag.require(item.fillColor.argb == Argb.Black)
        Swag.require((unwrap item.pathValue()).count() == 512)
    }
}
