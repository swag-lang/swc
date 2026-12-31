#global #[Swag.StrictSafety]
#global internal

using Core, Gui, Viewers

// Writes a Word document whose body is `first`, many copies of `blocks`, then `last`. Its main part is long enough to
// be opened on its beginning. `%` stands for the number of the copy.
func longWordDocument(blocks: string, first = "", last = "", copies = 2500_u32)->String
{
    var source: String = """<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>"""
    source += first
    for index in copies
    {
        source += Format.toString(blocks, index)
    }

    source += last
    source += """<w:sectPr><w:pgSz w:w="12240" w:h="15840"/><w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440"/></w:sectPr></w:body></w:document>"""
    let entries: [1] StoredZipFile = [{name: "word/document.xml", bytes: source.toSlice()}]
    let path = Testing.tempFilePath("scope-word-long-", ".docx")
    expect File.writeAllBytes(path, storedZipBytes(entries).toSlice())
    return path
}
