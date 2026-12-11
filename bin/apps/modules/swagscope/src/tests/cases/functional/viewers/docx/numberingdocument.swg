#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Viewers

// Numbered, nested and bulleted Word paragraphs retain list semantics in reading order.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/numbering.docx"))
    Swag.require(document.paragraphs == 5)
    Swag.require(Utf8.contains(document.html, "First item"))
    Swag.require(Utf8.contains(document.html, "Nested item"))
    Swag.require(Utf8.contains(document.html, "Second item"))
    Swag.require(Utf8.contains(document.html, "Bullet item"))
    Swag.require(Utf8.contains(document.html, "<ol type=\"1\" start=\"3\"><li><p>First item</p><ol type=\"a\" style=\"list-style:none;padding-left:2em;\"><li><span style=\"display:inline-block;min-width:2em;margin-left:-2em;margin-right:.5em;text-align:right;\">a)</span><p>Nested item</p></li></ol></li><li><p>Second item</p></li></ol>"))
    Swag.require(Utf8.contains(document.html, "<ul type=\"square\"><li><p>Bullet item</p></li></ul>"))
}

// A tracked-change-only numPr wrapper does not invent a list or mark paragraph styles limited.
#test
{
    var entries: [2] ZipFixtureEntry
    entries[0].name = "word/document.xml"
    entries[0].plain.add("""<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:pPr><w:numPr><w:ins w:id="2"/></w:numPr></w:pPr><w:r><w:t>Ordinary paragraph</w:t></w:r></w:p><w:sectPr/></w:body></w:document>""")
    entries[0].packed = entries[0].plain
    entries[1].name   = "word/_rels/document.xml.rels"
    entries[1].plain.add("<Relationships/>")
    entries[1].packed = entries[1].plain
    let path = Gui.Testing.tempFilePath("scope-word-tracked-numpr-", ".docx")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries[0 until entries.count]).toSlice())
    let document = expect Docx.Document.load(path)
    Swag.require(Utf8.contains(document.html, "<p>Ordinary paragraph</p>"))
    Swag.require(not document.stylesSimplified)
}

// A paragraph that references a missing numbering ID stays readable and discloses simplification.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/numbering-missing.docx"))
    Swag.require(Utf8.contains(document.html, "Bullet item"))
    Swag.require(document.stylesSimplified)
    Swag.require(not Utf8.contains(document.html, "</>"))
    Swag.require(Utf8.contains(document.html, "<ol type=\"1\"><li><p>Bullet item</p></li></ol>"))
}

// Number overrides restart an abstract sequence and can replace an individual level.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/numbering-overrides.docx"))
    Swag.require(Utf8.contains(document.html, "<ol type=\"1\" start=\"4\"><li><p>Restarted first</p></li><li><p>Restarted second</p></li></ol>"))
    Swag.require(Utf8.contains(document.html, "<ol type=\"a\" style=\"list-style:none;padding-left:2em;\" start=\"2\"><li><span style=\"display:inline-block;min-width:2em;margin-left:-2em;margin-right:.5em;text-align:right;\">b)</span><p>Replacement first</p></li><li><span style=\"display:inline-block;min-width:2em;margin-left:-2em;margin-right:.5em;text-align:right;\">c)</span><p>Replacement second</p></li></ol>"))
    Swag.require(not document.stylesSimplified)
}
