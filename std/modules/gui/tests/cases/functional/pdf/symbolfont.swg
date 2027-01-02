using Core, Pixel, Pdf

private func symbolDocument(font, marks: string)->Document
{
    var objects: Array!{u8}
    addObject(ref objects, 5, font)
    let bytes = singlePagePdf("/Font << /F0 5 0 R >>", cast([..] const u8, marks), objects.toSlice())
    return expect Document.decode(bytes.toSlice())
}

// A ZapfDingbats font without a program spells its codes with its own encoding, with the
// advances of the standard face, and is written back with the same codes.
#test
{
    let font   = "<< /Type /Font /Subtype /Type1 /BaseFont /ZapfDingbats /Encoding /WinAnsiEncoding >>"
    let source = symbolDocument(font, "BT /F0 20 Tf 12 70 Td (n4) Tj ET")
    let item   = source.pages[0].items[0]
    Swag.require(item.textValue() == "\u25A0\u2714")
    Swag.require(item.textFont() == .ZapfDingbats)
    Swag.require(item.textAdvances.count == 2)
    Swag.require(Math.isEqualEpsilon(item.textAdvances[0], 15.22, 0.001))
    Swag.require(Math.isEqualEpsilon(item.textAdvances[1], 16.92, 0.001))

    let bytes    = expect source.encode()
    let restored = expect Document.decode(bytes.toSlice())
    Swag.require(pageText(restored.pages[0]) == "\u25A0\u2714")
    discard expect restored.editPage(0).render()
}

// Symbol selects Greek letters and signs. `/Differences` still names its own glyphs.
#test
{
    let font   = "<< /Type /Font /Subtype /Type1 /BaseFont /Symbol /Encoding << /Differences [65 /Omega] >> >>"
    let source = symbolDocument(font, "BT /F0 12 Tf 12 70 Td (abA\\345) Tj ET")
    Swag.require(source.pages[0].items[0].textValue() == "\u03B1\u03B2\u03A9\u2211")

    let plain = symbolDocument("<< /Type /Font /Subtype /Type1 /BaseFont /Symbol >>", "BT /F0 12 Tf 12 70 Td (abW\\345) Tj ET")
    let bytes = expect plain.encode()
    let again = expect Document.decode(bytes.toSlice())
    Swag.require(pageText(again.pages[0]) == "\u03B1\u03B2\u03A9\u2211")
}

// Only the exact names of the two faces select their encodings.
#test
{
    let other = StandardFont.fromBaseName("SegoeUISymbol")
    Swag.require(other.font != .Symbol)
    let subset = StandardFont.fromBaseName("ABCDEF+ZapfDingbats")
    Swag.require(subset.found and subset.font == .ZapfDingbats)
    Swag.require(StandardFont.Symbol.symbolRune('a') == '\u03B1' and StandardFont.Symbol.symbolCode('\u03B1') == 'a')
    Swag.require(StandardFont.Helvetica.symbolRune('a') == 0)
}
