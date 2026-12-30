#global #[Swag.StrictSafety]
#global private

using Swag, Core, Pixel, Pdf

// A document of two pages without a cross-reference table, so that the repair scan reads all of it.
//
// `lengthOf` states the length of a content stream, and `catalog` and `tree` are objects 1 and 2.
private func scannedPdf(catalog = "<< /Type /Catalog /Pages 2 0 R >>", tree = "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>", length = "20", between = "", pageType = "/Type /Page")->Array!{u8}
{
    func add(bytes: *Array!{u8}, text: string)
    {
        bytes.add(cast([..] const u8, text))
    }

    func addContent(bytes: *Array!{u8}, number: u32, length, text: string)
    {
        add(bytes, Format.toString("% 0 obj\n<< /Length % >>\nstream\nBT /F1 12 Tf 20 40 Td (%) Tj ET\nendstream\nendobj\n", number, length, text))
    }

    const Page = "<< % /MediaBox [0 0 200 100] /Resources << /Font << /F1 7 0 R >> >> /Contents % 0 R >>"
    var result: #returntype
    add(ref result, "%PDF-1.4\n")
    addObject(ref result, 1, catalog)
    addObject(ref result, 2, tree)
    addContent(ref result, 5, length, "first")
    add(ref result, between)
    addContent(ref result, 6, length, "second")
    addObject(ref result, 3, Format.toString(Page, pageType, 5))
    addObject(ref result, 4, Format.toString(Page, pageType, 6))
    addObject(ref result, 7, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
    return result
}

private func requireBothPages(bytes: *const Array!{u8})
{
    let document = expect Document.decode(bytes.toSlice())
    Swag.require(document.pages.count == 2)
    Swag.require(pageText(document.pages[0]) == "first" and pageText(document.pages[1]) == "second")
}

// A stream ends at its marker when its length is wrong, too long for the file, or in an object that is not there.
#test
{
    for length in ["20", "0", "34", "4000", "99999999999", "-1", "12 0 R", "(x)"]
    {
        requireBothPages(scannedPdf(length: length))
    }
}

// Damage between two objects, or inside one that nothing names, costs neither of them.
#test
{
    const Damage = [
        "8 0 obj\n<< /Broken ( >>\nendobj\n",
        "8 0 obj\n<< /A [1 2 /B << /C <41 4 >> /D @@ >>\nendobj\n",
        "8 0 obj\n<< /Length 5 >>\nstream\nhello\nendobj\n",
        "8 0 obj\nwhat is this\nendobj\n",
        "99999999999 0 obj\n<< >>\nendobj\n",
        "8 0 obj\n<< 12 /A 99999999999999999999 /B 5 0 R\n",
        "8 0 obj\n",
        "trailer\n<< /Root\n"]
    for damage in Damage
    {
        requireBothPages(scannedPdf(between: damage))
    }
}

// A damaged entry leaves the rest of its dictionary, so the page keeps what it still names.
#test
{
    for tree in ["<< /Type /Pages /Bad @ /Kids [3 0 R ? 4 0 R] /Count 2 >>",
                 "<< /Type /Pages /Bad <12zz> 7 /Kids [3 0 R 4 0 R >>",
                 "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count"]
    {
        requireBothPages(scannedPdf(tree: tree))
    }
}

// Without a catalog or a page tree, the pages are those of the file, in its order.
#test
{
    requireBothPages(scannedPdf(catalog: "<< /Type /Catalog >>"))
    requireBothPages(scannedPdf(catalog: "null"))
    requireBothPages(scannedPdf(catalog: "<< /Pages 2 0 R >>"))
    requireBothPages(scannedPdf(tree: "<< /Type /Pages /Count 2 >>"))
}

// A leaf of the tree is a page by its content when its type is lost.
#test
{
    requireBothPages(scannedPdf(pageType: ""))
    requireBothPages(scannedPdf(pageType: "/Type /Pag"))
}

// A page tree that names itself is read once.
#test
{
    requireBothPages(scannedPdf(tree: "<< /Type /Pages /Kids [2 0 R 2 0 R 3 0 R 2 0 R 4 0 R 2 0 R] /Count 2 >>"))
}

// Values nested without end are refused before they exhaust the stack.
#test
{
    var nested: String
    nested += "8 0 obj\n"
    for _ in 100_000
    {
        nested += "[<</A"
    }

    nested += "\n"
    requireBothPages(scannedPdf(between: nested.toString()))
}

// Containers that never end are read once, whatever their number.
#test
{
    var bytes = scannedPdf()
    for _ in 200
    {
        bytes.add(cast([..] const u8, "8 0 obj\n[[<</A[["))
    }

    let document = expect Document.decode(bytes.toSlice())
    Swag.require(document.pages.count == 2)
}
