#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

private func standardAdvanceCase(font, marks: string)->Document
{
    var objects: Array!{u8}
    addObject(ref objects, 5, font)
    let bytes = singlePagePdf("/Font << /F0 5 0 R >>", cast([..] const u8, marks), objects.toSlice())
    return expect Document.decode(bytes.toSlice())
}

// Uniform spacing keeps one editable run and is cleared before a subsequent ordinary run.
#test
{
    let font     = "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>"
    let marks    = "BT /F0 18 Tf 0.7 Tc 1.2 Tw 12 70 Td (AB CA) Tj 0 Tc 0 Tw 0 -35 Td (AB CA) Tj ET"
    let source   = standardAdvanceCase(font, marks)
    let bytes    = expect source.encode()
    let restored = expect Document.decode(bytes.toSlice())
    Swag.require(restored.pages[0].items.count == 2)
    for i in 2
    {
        let before = ref source.pages[0].items[i]
        let after  = ref restored.pages[0].items[i]
        Swag.require(before.textValue() == after.textValue())
        Swag.require(before.textAdvances.count == after.textAdvances.count)
        for width, k in before.textAdvances
        {
            Swag.require(Math.isEqualEpsilon(width, after.textAdvances[k], 0.0001))
        }
    }
}

// Individual widths on a simple font survive as positioning between the written glyphs.
#test
{
    let font     = "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding /FirstChar 65 /LastChar 67 /Widths [621 695 756] >>"
    let source   = standardAdvanceCase(font, "BT /F0 18 Tf 12 79 Td (ABC) Tj ET")
    let bytes    = expect source.encode()
    let restored = expect Document.decode(bytes.toSlice())
    let original = ref source.pages[0].items[0]
    let page     = ref restored.pages[0]
    Swag.require(page.items.count == 3 and pageText(page) == "ABC")
    var position = original.itemTransform().tx
    for item, i in page.items
    {
        Swag.require(Math.isEqualEpsilon(item.itemTransform().tx, position, 0.0001))
        position += original.textAdvances[i]
    }
}
