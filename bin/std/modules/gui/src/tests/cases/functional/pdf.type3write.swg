#global if #command == Swag.CompilerCommand.Test

using Core, Pdf

private func type3WritePage()->Array!{u8}
{
    var objects: Array!{u8}
    addObject(ref objects, 5, "<< /Type /Font /Subtype /Type3 /FontBBox [0 0 300 500] /FontMatrix [0.002 0 0 0.001 0.1 0.2] /CharProcs << /a 6 0 R >> /Encoding << /Differences [65 /a] >> /FirstChar 65 /LastChar 65 /Widths [500] /Resources << >> >>")
    addStreamObject(ref objects, 6, "", cast([..] const u8, "500 0 d0 1 0 0 rg 0 0 300 500 re f"))
    return singlePagePdf("/Font << /F0 5 0 R >>", cast([..] const u8, "BT /F0 20 Tf 20 30 Td (A) Tj ET"), objects.toSlice())
}

// Text converted to Type3 paths stays invisible when the PDF is saved and reopened.
#test
{
    let document = expect Document.decode(type3WritePage().toSlice())
    var page     = document.pages[0]
    let original = expect page.render()
    let text     = onlyItem(ref page, .Text)
    Swag.require(text.invisibleText and text.textRenderMode == 0)
    Swag.require(pageText(ref page) == "a")

    let saved    = expect document.encode()
    let reopened = expect Document.decode(saved.toSlice())
    var loaded   = reopened.pages[0]
    let output   = expect loaded.render()
    Swag.require(pageText(ref loaded) == "a")
    Swag.require(onlyItem(ref loaded, .Text).invisibleText)
    Swag.require(Hash.Crc32.compute(original.pixels.toSlice()) == Hash.Crc32.compute(output.pixels.toSlice()))
}
