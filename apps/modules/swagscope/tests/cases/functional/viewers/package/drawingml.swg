#global #[Swag.StrictSafety]
#global private

using Core, Viewers

// Every office reader asks the same table what a glyph of the Symbol or Wingdings fonts stands for.
#test
{
    for code in 0xF000_u32 to 0xF0FF
    {
        for wingdings in 2
        {
            let glyph  = Package.symbolFontGlyph(code, wingdings != 0)
            let shared = Rtf.symbolRune(code - 0xF000, wingdings != 0)
            let bullet = Pptx.bulletGlyph(wingdings ? "Wingdings" : "Symbol", Format.toString("%", cast(rune, code)))
            Swag.require(shared == glyph)
            if glyph
            {
                var expected: String
                expected.append(glyph)
                Swag.require(bullet == expected.toString())
            }

            // DOCX draws the boxes of a form itself and names everything else by its number.
            let markup = Docx.symbolText(wingdings ? "Wingdings" : "Symbol", code)
            if glyph and not Utf8.startsWith(markup, "<span") and not markup.isEmpty()
            {
                Swag.require(markup == Format.toString("&#%;", cast(u32, glyph)))
            }
        }
    }

    Swag.require(Rtf.symbolRune(0x6D, true) == 0x274D and Rtf.symbolRune(0x22, true) == 0x2702)
    Swag.require(Rtf.symbolRune(0x21, true) == 0x2022 and Rtf.symbolRune(0x2A, false) == 0x2217)
}

// Every DrawingML color form and its tint resolve for a worksheet or chart fill as they do for a slide shape.
#test
{
    var theme = Pptx.SlideTheme.defaults()
    for source in ["<a:prstClr val='dkBlue'/>",
                   "<a:scrgbClr r='100000' g='50000' b='0'/>",
                   "<a:hslClr hue='7200000' sat='100000' lum='50000'/>",
                   "<a:srgbClr val='00FF00'><a:shade val='50000'/></a:srgbClr>",
                   "<a:srgbClr val='A02020'><a:tint val='75000'/></a:srgbClr>"]
    {
        let fill = Format.toString("<a:solidFill>%</a:solidFill>", source)
        var scan = Package.Scanner.create(fill)
        let ink  = Xlsx.readDrawingSolidFill(ref scan, ref theme.office)
        let slide = theme.transformedColor(source, linearTintShade: true)
        Swag.require(ink == Xlsx.shapeHexColor(slide))
    }

    // The shade of the specification's example.
    Swag.require(theme.transformedColor("<a:srgbClr val='00FF00'><a:shade val='50000'/></a:srgbClr>", linearTintShade: true) == "00BC00")
}

// `dot` is the long-gapped pattern and `sysDot` the even one.
#test
{
    let dot = Package.presetDashRatios("dot")
    let sys = Package.presetDashRatios("sysDot")
    Swag.require(dot.count == 2 and dot[0] == 1 and dot[1] == 3)
    Swag.require(sys.count == 2 and sys[0] == 1 and sys[1] == 1)
}
