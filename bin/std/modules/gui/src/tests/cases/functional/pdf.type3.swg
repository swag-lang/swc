#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

private func type3Page(content, secondGlyph: string)->Array!{u8}
{
    var objects: Array!{u8}
    addObject(&objects, 5, "<< /Type /Font /Subtype /Type3 /FontBBox [0 0 300 500] /FontMatrix [0.002 0 0 0.001 0.1 0.2] /CharProcs << /a 6 0 R /b 7 0 R >> /Encoding << /Differences [65 /a /b] >> /FirstChar 65 /LastChar 66 /Widths [500 500] /Resources << >> >>")
    addStreamObject(&objects, 6, "", cast(const [..] u8, "500 0 d0 % Separate the metrics from the mark\n1 0 0 rg 0 0 300 500 re f"))
    addStreamObject(&objects, 7, "", cast(const [..] u8, secondGlyph))
    addObject(&objects, 8, "<< /Type /ExtGState /ca 0.5 >>")
    return singlePagePdf("/Font << /F0 5 0 R >> /ExtGState << /G 8 0 R >>", cast(const [..] u8, content), objects.toSlice())
}

// A colored glyph has its own color and matrix, inherits opacity, and keeps searchable text.
#test
{
    let content = "q /G gs BT /F0 20 Tf 50 Tz 2 Ts 4 Tc 20 30 Td (AA) Tj 3 Tr 120 30 Td (A) Tj 7 Tr 0 1 -1 0 90 40 Tm (A) Tj ET 0 0 1 rg 0 0 10 10 re f Q"
    let bytes = type3Page(content, "500 0 d0")
    let document = expect Document.decode(bytes.toSlice())
    var page = document.pages[0]
    Swag.require(pageText(&page) == "aaaa")
    var paths: u32
    for item in page.items
    {
        if item.kind == .Path
        {
            paths += 1
        }
        else if item.kind == .Text
        {
            Swag.require(item.invisibleText)
            Swag.require(item.textAdvances[0] == 24)
        }
    }

    Swag.require(paths == 4)
    let image = expect page.render()
    for point in [{x: 22_s32, y: 58_s32}, {x: 35_s32, y: 58_s32}, {x: 79_s32, y: 56_s32}]
    {
        let color = image.pixelColor(point.x, point.y)
        Swag.require(color.r == 255 and color.g >= 127 and color.g <= 128 and color.g == color.b)
    }

    Swag.require(image.pixelColor(31, 58).argb == Argb.White)
    Swag.require(image.pixelColor(142, 30).argb == Argb.White)
    let blue = image.pixelColor(5, 95)
    Swag.require(blue.b == 255 and blue.r >= 127 and blue.r <= 128 and blue.r == blue.g)
}

// Falling back from an unsupported program cannot append any of a partly supported run.
#test
{
    let content = "BT /F0 20 Tf 20 30 Td (AB) Tj 0 30 Td (A) Tj ET"
    let bytes = type3Page(content, "500 0 d0 0 0 300 500 re f 0 0 m 100 100 l S")
    let document = expect Document.decode(bytes.toSlice())
    let page = &document.pages[0]
    Swag.require(pageText(page) == "aba")
    Swag.require(page.items.count == 3)
    Swag.require(page.items[0].kind == .Text and not page.items[0].invisibleText)
    Swag.require(page.items[1].kind == .Path)
    Swag.require(page.items[2].kind == .Text and page.items[2].invisibleText)
}
