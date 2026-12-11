#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

private func type3Page(content: string, secondGlyph: [..] const u8, filter = "")->Array!{u8}
{
    var objects: Array!{u8}
    addObject(ref objects, 5, "<< /Type /Font /Subtype /Type3 /FontBBox [0 0 300 500] /FontMatrix [0.002 0 0 0.001 0.1 0.2] /CharProcs << /a 6 0 R /b 7 0 R >> /Encoding << /Differences [65 /a /b] >> /FirstChar 65 /LastChar 66 /Widths [500 500] /Resources << >> >>")
    addStreamObject(ref objects, 6, "", cast([..] const u8, "500 0 d0 % Separate the metrics from the mark\n1 0 0 rg 0 0 300 500 re f"))
    addStreamObject(ref objects, 7, filter, secondGlyph)
    addObject(ref objects, 8, "<< /Type /ExtGState /ca 0.5 >>")
    return singlePagePdf("/Font << /F0 5 0 R >> /ExtGState << /G 8 0 R >>", cast([..] const u8, content), objects.toSlice())
}

// A colored glyph has its own color and matrix, inherits opacity, and keeps searchable text.
#test
{
    let content  = "q /G gs BT /F0 20 Tf 50 Tz 2 Ts 4 Tc 20 30 Td (AA) Tj 3 Tr 120 30 Td (A) Tj 7 Tr 0 1 -1 0 90 40 Tm (A) Tj ET 0 0 1 rg 0 0 10 10 re f Q"
    let bytes    = type3Page(content, cast([..] const u8, "500 0 d0"))
    let document = expect Document.decode(bytes.toSlice())
    var page     = document.pages[0]
    Swag.require(pageText(ref page) == "aaaa")
    var paths: u32
    for item in page.items
    {
        if item.kind == .Path
        {
            paths += 1
        }
        else if item.kind == .Text
        {
            Swag.require(item.invisibleText and not item.textClips)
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
    let content  = "BT /F0 20 Tf 20 30 Td (AB) Tj 0 30 Td (A) Tj ET"
    let bytes    = type3Page(content, cast([..] const u8, "500 0 d0 0 0 300 500 re f 0 0 m 100 100 l S"))
    let document = expect Document.decode(bytes.toSlice())
    let page     = ref document.pages[0]
    Swag.require(pageText(page) == "aba")
    Swag.require(page.items.count == 3)
    Swag.require(page.items[0].kind == .Text and not page.items[0].invisibleText)
    Swag.require(page.items[1].kind == .Path)
    Swag.require(page.items[2].kind == .Text and page.items[2].invisibleText)
}

// A Flate stencil uses the current paint and keeps the hole of its even-odd outline.
#test
{
    const Glyph = "500 0 0 0 300 500 d1 0 0 300 500 re 100 100 100 300 re f*"
    let content  = "0 1 0 rg /G gs BT /F0 20 Tf 20 30 Td (B) Tj 120 0 Td (B) Tj ET q 88 30 8 20 re W n BT /F0 20 Tf 0 1 -1 0 100 30 Tm (B) Tj ET Q"
    var zlib: Compress.ZLib
    let packed   = expect zlib.compress(cast([..] const u8, Glyph))
    let bytes    = type3Page(content, packed.toSlice(), "/Filter /FlateDecode")
    let document = expect Document.decode(bytes.toSlice())
    var page     = document.pages[0]
    Swag.require(pageText(ref page) == "bbb")
    Swag.require(page.items.count == 6)
    let image = expect page.render()
    for offset in [0_s32, 120]
    {
        let ink = image.pixelColor(23 + offset, 60)
        Swag.require(ink.g == 255 and ink.r >= 127 and ink.r <= 128 and ink.r == ink.b)
        Swag.require(image.pixelColor(28 + offset, 60).argb == Argb.White)
    }

    let rotated = image.pixelColor(95, 62)
    Swag.require(rotated.g == 255 and rotated.r >= 127 and rotated.r <= 128 and rotated.r == rotated.b)
    Swag.require(image.pixelColor(91, 62).argb == Argb.White)
    Swag.require(image.pixelColor(87, 62).argb == Argb.White)
}

// A glyph stream beyond the inflate limit leaves the text on its existing fallback path.
#test
{
    let content = "BT /F0 20 Tf 20 30 Td (B) Tj ET"
    var program: Array!{u8}
    program.add(cast([..] const u8, "500 0 0 0 300 500 d1 0 0 300 500 re f"))
    for 16 * 1024
    {
        program.add(' ')
    }

    var zlib: Compress.ZLib
    let packed   = expect zlib.compress(program.toSlice())
    let bytes    = type3Page(content, packed.toSlice(), "/Filter /FlateDecode")
    let document = expect Document.decode(bytes.toSlice())
    let page     = ref document.pages[0]
    Swag.require(pageText(page) == "b")
    Swag.require(not onlyItem(page, .Text).invisibleText and page.items.count == 1)
}

// One-bit rows have byte padding. Inverse decode, the glyph's matrix and the current color
// determine which pixels of a Type3 inline mask are visible.
#test
{
    const Header  = "500 0 0 0 300 500 d1 q 300 0 0 500 0 0 cm BI /W 5 /H 4 /IM true /BPC 1 /D [1 0] ID\n"
    const Footer  = "\nEI Q"
    const Content = "0 1 0 rg BT /F0 20 Tf 20 30 Td (B) Tj 120 0 Td (B) Tj ET"
    var program: Array!{u8}
    program.add(cast([..] const u8, Header))
    program.add([0xC7_u8, 0xC7, 0x07, 0x1F])
    program.add(cast([..] const u8, Footer))

    var zlib: Compress.ZLib
    let packed   = expect zlib.compress(program.toSlice())
    let bytes    = type3Page(Content, packed.toSlice(), "/Filter /FlateDecode")
    let document = expect Document.decode(bytes.toSlice())
    var page     = document.pages[0]
    Swag.require(pageText(ref page) == "bb" and page.items.count == 4)
    let image = expect page.render()
    for offset in [0_s32, 120]
    {
        Swag.require(image.pixelColor(23 + offset, 57).argb == Argb.Lime)
        Swag.require(image.pixelColor(31 + offset, 57).argb == Argb.White)
        Swag.require(image.pixelColor(23 + offset, 65).argb == Argb.White)
        Swag.require(image.pixelColor(32 + offset, 65).argb == Argb.Lime)
    }

    // A second operation after the mask leaves this run on its existing fallback path.
    program.add(cast([..] const u8, " 0 0 10 10 re f"))
    let unsupported = type3Page(Content, program.toSlice())
    let fallback    = expect Document.decode(unsupported.toSlice())
    Swag.require(fallback.pages[0].items.count == 2)
    for item in fallback.pages[0].items
    {
        Swag.require(item.kind == .Text and not item.invisibleText)
    }
}

// Sharing the stencil through a page copy preserves the saved geometry and an independent edit.
#test
{
    const Glyph = "500 0 0 0 300 500 d1 0 0 300 500 re 100 100 m 100 400 l 200 400 l 200 100 l h f"
    let content  = "0 1 0 rg BT /F0 20 Tf 20 30 Td (B) Tj 120 0 Td (B) Tj ET"
    let bytes    = type3Page(content, cast([..] const u8, Glyph))
    let document = expect Document.decode(bytes.toSlice())
    var page     = document.pages[0]
    let original = expect page.render()

    var prepared = document.pages[0]
    prepared.prepare(1)
    let preflattened = expect prepared.render()
    Swag.require(Hash.Crc32.compute(original.pixels.toSlice()) == Hash.Crc32.compute(preflattened.pixels.toSlice()))

    var transparent = document.pages[0]
    let alpha       = expect transparent.render({background: Color.fromArgb(0_u32)})
    Swag.require(alpha.pixelColor(23, 60).argb == Argb.Lime and alpha.pixelColor(28, 60).a == 0)

    let saved    = expect document.encode()
    let decoded  = expect Document.decode(saved.toSlice())
    var loaded   = decoded.pages[0]
    let reopened = expect loaded.render()
    Swag.require(Hash.Crc32.compute(original.pixels.toSlice()) == Hash.Crc32.compute(reopened.pixels.toSlice()))
    Swag.require(pageText(ref loaded) == "bb")

    page.setItemTransform(0, Math.Transform2.createTranslation(9, 0))
    let shifted = expect page.render()
    Swag.require(original.pixelColor(23, 60).argb == Argb.Lime)
    Swag.require(shifted.pixelColor(23, 60).argb == Argb.White)
    Swag.require(shifted.pixelColor(32, 60).argb == Argb.Lime)
    Swag.require(shifted.pixelColor(143, 60).argb == Argb.Lime)
}
