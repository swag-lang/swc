#global #[Swag.StrictSafety]
#global private

using Core, Viewers

// A field that begins and reaches neither a separator nor an end hides none of the text after it, while its
// instruction stays inert and a field that closes keeps working.
#test
{
    var entries: [1] ZipFixtureEntry
    entries[0].name = "word/document.xml"
    entries[0].plain.add("<w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:body>")
    entries[0].plain.add("<w:p><w:r><w:t>BEFORE</w:t><w:fldChar w:fldCharType=\"begin\"/></w:r><w:r><w:instrText>SECRETCODE</w:instrText></w:r><w:r><w:t>SAMEPARAGRAPH</w:t></w:r></w:p>")
    entries[0].plain.add("<w:p><w:r><w:fldChar w:fldCharType=\"begin\"/></w:r><w:r><w:instrText>DATE</w:instrText></w:r><w:r><w:fldChar w:fldCharType=\"separate\"/></w:r>")
    entries[0].plain.add("<w:r><w:t>CACHEDDATE</w:t></w:r><w:r><w:fldChar w:fldCharType=\"end\"/></w:r></w:p>")
    entries[0].plain.add("<w:p><w:r><w:t>LATERTEXT</w:t></w:r></w:p></w:body></w:document>")
    entries[0].packed = entries[0].plain

    let path = Gui.Testing.tempFilePath("scope-word-unended-field-", ".docx")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries[0 until entries.count]).toSlice())
    let document = expect Docx.Document.load(path)
    let html     = document.html.toString()
    for text in ["BEFORE", "SAMEPARAGRAPH", "CACHEDDATE", "LATERTEXT", "[Field result not saved]"]
    {
        Swag.require(Utf8.contains(html, text), html)
    }

    Swag.require(not Utf8.contains(html, "SECRETCODE") and not Utf8.contains(html, ">DATE<"), html)
    Swag.require(Utf8.contains(document.details(), "some fields have no saved result"), document.details())
}
