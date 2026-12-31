#global #[Swag.StrictSafety]
#global private

using Core, Viewers

// Footnote prose preserves paragraph order, tabs, line breaks and escaped source text.
#test
{
    let notes = expect Docx.FootnoteCatalog.parse("""
        <w:footnotes>
        <w:footnote w:id="1"><w:p><w:r><w:t>First &amp; foremost</w:t><w:tab/><w:t>note</w:t></w:r></w:p>
        <w:p><w:r><w:t>Second paragraph</w:t><w:br/><w:t>continued</w:t></w:r></w:p></w:footnote>
        <w:footnote w:id="2"><w:p><w:r><w:t>Later note</w:t></w:r></w:p></w:footnote>
        </w:footnotes>
        """)
    let first = notes.lookup("1")
    let later = notes.lookup("2")
    Swag.require(first.found and not first.limited)
    Swag.require(first.html == "<p style=\"margin:0 0 2pt;tab-size:35.45pt;-swc-tab-origin:0.00pt;\">First &amp; foremost\tnote</p><p style=\"margin:0 0 2pt;\">Second paragraph<br>continued</p>")
    Swag.require(later.found and later.html == "<p style=\"margin:0 0 2pt;\">Later note</p>")
    Swag.require(not notes.lookup("3").found)
}

// Common Word footnote paragraph styles, alignment and inherited run formatting are preserved.
#test
{
    let notes = expect Docx.FootnoteCatalog.parse("""<footnotes><footnote id="12"><p><pPr><pStyle val="FootnoteText"/><jc val="both"/><rPr><b/><sz val="20"/><color val="C0504D"/></rPr></pPr><r><t>Styled note</t></r></p></footnote></footnotes>""")
    let note  = notes.lookup("12")
    Swag.require(note.found and not note.limited, note.html)
    Swag.require(note.html == "<p style=\"text-align:justify;font-size:10.0pt;color:#C0504D;margin:0 0 2pt;\"><b>Styled note</b></p>", note.html)
}

// Referenced paragraph styles from styles.xml carry their alignment and run styling into notes.
#test
{
    var theme  = Package.OfficeTheme.defaults()
    let styles = expect Docx.StyleCatalog.parse("""<styles><style type="paragraph" styleId="Title"><pPr><jc val="center"/></pPr><rPr><b/><sz val="28"/></rPr></style></styles>""", ref theme)
    let notes  = expect Docx.FootnoteCatalog.parseWithStyles("""<footnotes><footnote id="13"><p><pPr><pStyle val="Title"/></pPr><r><t>Styled paragraph</t></r></p></footnote></footnotes>""", styles)
    let note   = notes.lookup("13")
    Swag.require(note.found and not note.limited, note.html)
    Swag.require(note.html == "<p style=\"text-align:center;font-size:14.0pt;margin:0 0 2pt;\"><b>Styled paragraph</b></p>", note.html)
}

// Separator and continuation records are metadata, including their reserved negative IDs.
#test
{
    let notes = expect Docx.FootnoteCatalog.parse("""
        <footnotes>
        <footnote type="separator" id="0"><p><r><t>ignore separator</t></r></p></footnote>
        <footnote type="continuationSeparator" id="1"><p><r><t>ignore continuation</t></r></p></footnote>
        <footnote type="continuationNotice" id="-2"><p><r><t>ignore notice</t></r></p></footnote>
        <footnote id="1"><p><r><t>Readable note</t></r></p></footnote>
        </footnotes>
        """)
    Swag.require(not notes.lookup("0").found)
    Swag.require(not notes.lookup("-1").found)
    Swag.require(not notes.lookup("-2").found)
    Swag.require(notes.lookup("1").found)
}

// Unsupported shapes keep note prose readable and disclose the simplified formatting.
#test
{
    let notes = expect Docx.FootnoteCatalog.parse("""
        <footnotes>
        <footnote id="8"><p><r><t>Plain</t><rPr><b/></rPr></r></p><tbl/></footnote>
        </footnotes>
        """)
    let note  = notes.lookup("8")
    Swag.require(note.found and note.limited and Utf8.contains(note.html, "Plain"))
}

// Common direct emphasis in note runs is retained without a simplification notice.
#test
{
    let notes = expect Docx.FootnoteCatalog.parse("""
        <footnotes>
        <footnote id="9"><p><r><rPr><b/><i/><u/></rPr><t>Bold &amp; styled</t></r>
        <r><rPr><strike/></rPr><t> crossed</t></r>
        <r><rPr><b val="0"/><u val="none"/></rPr><t> plain</t></r></p></footnote>
        </footnotes>
        """)
    let note  = notes.lookup("9")
    Swag.require(note.found and not note.limited, note.html)
    Swag.require(note.html == "<p style=\"margin:0 0 2pt;\"><b><i><u>Bold &amp; styled</u></i></b><s> crossed</s> plain</p>")
}

// Invalid roots, duplicate IDs and unknown negative IDs are rejected.
#test
{
    var rootError: Swag.Error
    discard catch Docx.FootnoteCatalog.parse("<document/>") into rootError
    Swag.require(rootError.value() is Errors.InvalidFormatError)

    var duplicateError: Swag.Error
    discard catch Docx.FootnoteCatalog.parse("""
        <footnotes>
        <footnote id="1"><p>first</p></footnote><footnote id="1"><p>duplicate</p></footnote>
        </footnotes>
        """) into duplicateError
    Swag.require(duplicateError.value() is Errors.InvalidFormatError)

    var negativeError: Swag.Error
    discard catch Docx.FootnoteCatalog.parse("<footnotes><footnote id=\"-4\"><p>unknown</p></footnote></footnotes>") into negativeError
    Swag.require(negativeError.value() is Errors.InvalidFormatError)

    var specialError: Swag.Error
    discard catch Docx.FootnoteCatalog.parse("<footnotes><footnote type=\"separator\" id=\"-4\"/></footnotes>") into specialError
    Swag.require(specialError.value() is Errors.InvalidFormatError)
}

// Referenced notes render at the end of their page and return to each inline reference.
#test
{
    let fileName  = scopeTestFixturePath("docx/footnotes.docx")
    let archive   = expect Archive.Zip.load(fileName)
    let parts     = Package.PartReader{fileName, ref archive, Docx.texts().err_Invalid, Docx.texts().err_TooLarge}
    let docSource = expect parts.text("word/document.xml")
    Swag.require(docSource.count > 0)
    let relations = expect parts.relationships("word/document.xml")
    let styles    = expect parts.text("word/styles.xml", required: false, limit: 4 * 1024 * 1024)
    let numbering = expect parts.text("word/numbering.xml", required: false, limit: 4 * 1024 * 1024)
    Swag.require(styles.isEmpty() and numbering.isEmpty())
    var theme            = Package.OfficeTheme.defaults()
    let styleCatalog     = expect Docx.StyleCatalog.parse(styles, ref theme)
    let numberingCatalog = expect Docx.NumberingCatalog.parse(numbering)
    Swag.require(not styleCatalog.loaded and not numberingCatalog.limited)
    let path = Package.relationshipPath(relations.toSlice(), "/footnotes")
    Swag.require(path == "word/footnotes.xml", path)
    let source  = expect parts.text(path, required: false, limit: 4 * 1024 * 1024)
    let catalog = expect Docx.FootnoteCatalog.parse(source)
    Swag.require(catalog.lookup("1").found and catalog.lookup("2").found)

    let document = expect Docx.Document.load(scopeTestFixturePath("docx/footnotes.docx"))
    Swag.require(Utf8.contains(document.html, "display:flex;flex-direction:column;"), document.html)
    Swag.require(Utf8.contains(document.html, "Opening <sup id=\"docx-footnote-ref-1\"><a href=\"#docx-footnote-2\">1</a></sup> middle <sup id=\"docx-footnote-ref-2\"><a href=\"#docx-footnote-1\">2</a></sup> ending <sup id=\"docx-footnote-ref-3\"><a href=\"#docx-footnote-2\">1</a></sup>again."))
    Swag.require(Utf8.contains(document.html, "<div class=\"docx-page-body\" style=\"width:100%;box-sizing:border-box;flex:1 0 auto;\"><p>Opening"), document.html)
    Swag.require(Utf8.contains(document.html, "<aside class=\"docx-footnotes\"><hr><div id=\"docx-footnote-2\"><p style=\"margin:0 0 2pt;\"><sup>1</sup>&nbsp;Second note appears first.<sup style=\"font-size:8pt;margin-left:4px;\"><a href=\"#docx-footnote-ref-1\" title=\"Return to reference 1\" aria-label=\"Return to reference 1\">&#8617;</a></sup><sup style=\"font-size:8pt;margin-left:4px;\"><a href=\"#docx-footnote-ref-3\" title=\"Return to reference 2\" aria-label=\"Return to reference 2\">&#8617;</a></sup></p></div>"), document.html)
    Swag.require(Utf8.contains(document.html, "<div id=\"docx-footnote-1\"><p style=\"margin:0 0 2pt;tab-size:35.45pt;-swc-tab-origin:0.00pt;\"><sup>2</sup>&nbsp;First &amp; safely &lt;escaped&gt;\ttext.</p><p style=\"margin:0 0 2pt;\">A second note paragraph.<sup style=\"font-size:8pt;margin-left:4px;\"><a href=\"#docx-footnote-ref-2\" title=\"Return to reference 1\" aria-label=\"Return to reference 1\">&#8617;</a></sup></p></div></aside></div>"), document.html)
    Swag.require(not document.footnotesSimplified)
    Swag.require(not Utf8.contains(document.details(), "footnote placement or formatting simplified"))
}

// Each cached break inside a paragraph assigns following footnotes to the next page.
#test
{
    var entries: [3] ZipFixtureEntry
    entries[0].name = "word/document.xml"
    entries[0].plain.add("""<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:r><w:t>Opening </w:t><w:footnoteReference w:id="1"/></w:r></w:p><w:p><w:r><w:t>Before break </w:t><w:footnoteReference w:id="2"/><w:br w:type="page"/><w:lastRenderedPageBreak/></w:r><w:r><w:t>After break </w:t><w:footnoteReference w:id="3"/></w:r></w:p><w:p><w:r><w:t>Before second break</w:t><w:lastRenderedPageBreak/><w:t>After second break</w:t><w:footnoteReference w:id="4"/></w:r></w:p><w:sectPr><w:pgSz w:w="11906" w:h="16838"/></w:sectPr></w:body></w:document>""")
    entries[0].packed = entries[0].plain
    entries[1].name   = "word/_rels/document.xml.rels"
    entries[1].plain.add("""<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/footnotes" Target="footnotes.xml"/></Relationships>""")
    entries[1].packed = entries[1].plain
    entries[2].name   = "word/footnotes.xml"
    entries[2].plain.add("""<w:footnotes xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:footnote w:id="1"><w:p><w:r><w:t>Note one</w:t></w:r></w:p></w:footnote><w:footnote w:id="2"><w:p><w:r><w:t>Note two</w:t></w:r></w:p></w:footnote><w:footnote w:id="3"><w:p><w:r><w:t>Note three</w:t></w:r></w:p></w:footnote><w:footnote w:id="4"><w:p><w:r><w:t>Note four</w:t></w:r></w:p></w:footnote></w:footnotes>""")
    entries[2].packed = entries[2].plain
    let path = Gui.Testing.tempFilePath("scope-word-page-footnotes-", ".docx")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries[0 until entries.count]).toSlice())
    let document   = expect Docx.Document.load(path)
    let html       = document.html
    let split      = Utf8.indexOf(html, "After break")
    let first      = Utf8.indexOf(html, "Note one")
    let second     = Utf8.indexOf(html, "Note two")
    let third      = Utf8.indexOf(html, "Note three")
    let splitAgain = Utf8.indexOf(html, "After second break")
    let fourth     = Utf8.indexOf(html, "Note four")
    Swag.require(first < split and
                 second < split and
                 split < third and
                 third < splitAgain and
                 splitAgain < fourth and
                 fourth < html.count,
                 html)
    Swag.require(not document.footnotesSimplified)
}

// Notes in a table follow the row-boundary page split with their reference rows.
#test
{
    var entries: [3] ZipFixtureEntry
    entries[0].name = "word/document.xml"
    entries[0].plain.add("""<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:tbl><w:tr><w:tc><w:p><w:r><w:t>First row </w:t><w:footnoteReference w:id="1"/><w:br w:type="page"/><w:footnoteReference w:id="3"/></w:r></w:p></w:tc></w:tr><w:tr><w:tc><w:p><w:r><w:t>Second row </w:t><w:footnoteReference w:id="2"/></w:r></w:p></w:tc></w:tr></w:tbl><w:sectPr/></w:body></w:document>""")
    entries[0].packed = entries[0].plain
    entries[1].name   = "word/_rels/document.xml.rels"
    entries[1].plain.add("""<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/footnotes" Target="footnotes.xml"/></Relationships>""")
    entries[1].packed = entries[1].plain
    entries[2].name   = "word/footnotes.xml"
    entries[2].plain.add("""<w:footnotes xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:footnote w:id="1"><w:p><w:r><w:t>First row note</w:t></w:r></w:p></w:footnote><w:footnote w:id="2"><w:p><w:r><w:t>Second row note</w:t></w:r></w:p></w:footnote><w:footnote w:id="3"><w:p><w:r><w:t>Another note in first row</w:t></w:r></w:p></w:footnote></w:footnotes>""")
    entries[2].packed = entries[2].plain
    let path = Gui.Testing.tempFilePath("scope-word-table-footnotes-", ".docx")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries[0 until entries.count]).toSlice())
    let document = expect Docx.Document.load(path)
    let html     = document.html
    let first    = Utf8.indexOf(html, "First row note")
    let another  = Utf8.indexOf(html, "Another note in first row")
    let split    = Utf8.indexOf(html, "</aside></div><hr>")
    let second   = Utf8.indexOf(html, "Second row note")
    Swag.require(second < html.count and first < another and another < split and split < second, html)
    Swag.require(not document.footnotesSimplified)
}

// A long footnote continues in order while body paragraphs and a nearby short note reflow.
#test
{
    var entries: [3] ZipFixtureEntry
    entries[0].name = "word/document.xml"
    entries[0].plain.add("""<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>""")
    for line in 1 until 36
    {
        entries[0].plain.add(Format.toString("<w:p><w:r><w:t>Body paragraph %</w:t></w:r>", line))
        if line == 24 or line == 25
        {
            entries[0].plain.add(Format.toString("<w:r><w:footnoteReference w:id=\"%\"/></w:r>", line - 23))
        }

        entries[0].plain.add("</w:p>")
    }

    entries[0].plain.add("""<w:sectPr><w:pgSz w:w="12240" w:h="15840"/><w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440"/></w:sectPr></w:body></w:document>""")
    entries[0].packed = entries[0].plain
    entries[1].name   = "word/_rels/document.xml.rels"
    entries[1].plain.add("""<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/footnotes" Target="footnotes.xml"/></Relationships>""")
    entries[1].packed = entries[1].plain
    entries[2].name   = "word/footnotes.xml"
    entries[2].plain.add("""<w:footnotes xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:footnote w:type="separator" w:id="-1"><w:p><w:r><w:separator/></w:r></w:p></w:footnote><w:footnote w:type="continuationSeparator" w:id="0"><w:p><w:r><w:continuationSeparator/></w:r></w:p></w:footnote><w:footnote w:id="1">""")
    for line in 1 until 47
    {
        entries[2].plain.add(Format.toString("<w:p><w:r><w:t>Long note paragraph %.</w:t></w:r></w:p>", line))
    }

    entries[2].plain.add("""</w:footnote><w:footnote w:id="2"><w:p><w:r><w:t>Adjacent short note.</w:t></w:r></w:p></w:footnote></w:footnotes>""")
    entries[2].packed = entries[2].plain
    let path = Gui.Testing.tempFilePath("scope-word-footnote-continuation-", ".docx")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries[0 until entries.count]).toSlice())
    let document     = expect Docx.Document.load(path)
    let html         = document.html
    let firstBreak   = Utf8.indexOf(html, "</aside></div><hr>")
    let firstNote    = Utf8.indexOf(html, "Long note paragraph 1.")
    let continuation = Utf8.indexOf(html, "class=\"docx-footnote-continuation\"")
    let lastNote     = Utf8.indexOf(html, "Long note paragraph 46.")
    let shortNote    = Utf8.indexOf(html, "Adjacent short note.")
    let lastBody     = Utf8.indexOf(html, "Body paragraph 35")
    Swag.require(firstNote < firstBreak and firstBreak < continuation and continuation < lastNote, html)
    Swag.require(lastNote < shortNote and
                 shortNote < html.count and
                 firstBreak < lastBody and
                 lastBody < html.count,
                 html)
    Swag.require(Utf8.contains(html, "href=\"#docx-footnote-1\">1") and
                 Utf8.contains(html, "href=\"#docx-footnote-ref-1\"") and
                 Utf8.contains(html, "href=\"#docx-footnote-ref-2\""),
                 html)
    let firstId = Utf8.indexOf(html, "id=\"docx-footnote-1\"")
    Swag.require(firstId < firstNote and Utf8.indexOf(html, "id=\"docx-footnote-1\"", firstId + 1) >= html.count, html)
    Swag.require(not document.footnotesSimplified, document.details())
}

// The following body shares its authored pages with pending note lines and a later short note.
#test
{
    var entries: [3] ZipFixtureEntry
    entries[0].name = "word/document.xml"
    entries[0].plain.add("""<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:r><w:t>Long note reference</w:t><w:footnoteReference w:id="1"/></w:r></w:p><w:p><w:r><w:br w:type="page"/><w:t>After the run break</w:t><w:footnoteReference w:id="2"/></w:r></w:p><w:p><w:pPr><w:pageBreakBefore/></w:pPr><w:r><w:t>After the paragraph break</w:t></w:r></w:p><w:sectPr><w:pgSz w:w="7200" w:h="9000"/><w:pgMar w:top="720" w:right="720" w:bottom="720" w:left="720"/></w:sectPr></w:body></w:document>""")
    entries[0].packed = entries[0].plain
    entries[1].name   = "word/_rels/document.xml.rels"
    entries[1].plain.add("""<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/footnotes" Target="footnotes.xml"/></Relationships>""")
    entries[1].packed = entries[1].plain
    entries[2].name   = "word/footnotes.xml"
    entries[2].plain.add("""<w:footnotes xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:footnote w:type="continuationSeparator" w:id="0"><w:p><w:r><w:continuationSeparator/><w:t>Continued from previous page</w:t></w:r></w:p></w:footnote><w:footnote w:id="1"><w:p><w:pPr><w:ind w:firstLine="180"/></w:pPr><w:r><w:rPr><w:b/><w:sz w:val="24"/></w:rPr><w:t xml:space="preserve">""")
    for token in 1 until 221
    {
        entries[2].plain.add(Format.toString("Token%&amp;visible ", token))
    }

    entries[2].plain.add("""</w:t></w:r></w:p></w:footnote><w:footnote w:id="2"><w:p><w:r><w:t>Following short note</w:t></w:r></w:p></w:footnote></w:footnotes>""")
    entries[2].packed = entries[2].plain
    let path = Gui.Testing.tempFilePath("scope-word-footnote-line-continuation-", ".docx")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries[0 until entries.count]).toSlice())
    let document      = expect Docx.Document.load(path)
    let html          = document.html
    let first         = Utf8.indexOf(html, "Token1&amp;visible")
    let separator     = Utf8.indexOf(html, "Continued from previous page")
    let continuation  = Utf8.indexOf(html, "class=\"docx-footnote-continuation\"")
    let last          = Utf8.indexOf(html, "Token220&amp;visible")
    let short         = Utf8.indexOf(html, "Following short note")
    let authored      = Utf8.indexOf(html, "After the run break")
    let nextAuthored  = Utf8.indexOf(html, "After the paragraph break")
    let pageEnd       = Utf8.indexOf(html, "<hr><div class=\"docx-section\"", authored)
    let nextPageEnd   = Utf8.indexOf(html, "<hr><div class=\"docx-section\"", nextAuthored)
    let nextSeparator = Utf8.indexOf(html, "Continued from previous page", nextAuthored)
    Swag.require(first < authored and
                 authored < separator and
                 separator < continuation and
                 continuation < pageEnd and
                 pageEnd < nextAuthored and
                 nextAuthored < nextSeparator and
                 nextSeparator < nextPageEnd and
                 nextSeparator < last and
                 last < short and
                 short < html.count,
                 html)
    Swag.require(Utf8.contains(html[authored until separator], "href=\"#docx-footnote-2\"") and
                 Utf8.contains(html[short to], "href=\"#docx-footnote-ref-2\""),
                 html)
    Swag.require(Utf8.contains(html[0 until first], "text-indent:9.00pt;") and
                 Utf8.contains(html[continuation to], "text-indent:0;") and
                 Utf8.contains(html[continuation to], "<span style=\"font-size:12.0pt;\"><b>Token") and
                 Utf8.contains(html[last to], "href=\"#docx-footnote-ref-1\""),
                 html)
    let firstId = Utf8.indexOf(html, "id=\"docx-footnote-1\"")
    Swag.require(firstId < first and Utf8.indexOf(html, "id=\"docx-footnote-1\"", firstId + 1) >= html.count)
    for token in 1 until 221
    {
        let word = Format.toString("Token%&amp;visible", token)
        let at   = Utf8.indexOf(html, word)
        Swag.require(at < html.count and Utf8.indexOf(html, word, at + 1) >= html.count, word)
    }

    Swag.require(not document.footnotesSimplified, document.details())
}

// Notes in a list item follow an authored page break without crossing onto the wrong page.
#test
{
    var entries: [4] ZipFixtureEntry
    entries[0].name = "word/document.xml"
    entries[0].plain.add("""<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="1"/></w:numPr></w:pPr><w:r><w:t>Before break </w:t><w:footnoteReference w:id="1"/><w:br w:type="page"/><w:t>After break </w:t><w:footnoteReference w:id="2"/></w:r></w:p><w:sectPr/></w:body></w:document>""")
    entries[0].packed = entries[0].plain
    entries[1].name   = "word/_rels/document.xml.rels"
    entries[1].plain.add("""<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/footnotes" Target="footnotes.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/numbering" Target="numbering.xml"/></Relationships>""")
    entries[1].packed = entries[1].plain
    entries[2].name   = "word/footnotes.xml"
    entries[2].plain.add("""<w:footnotes xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:footnote w:id="1"><w:p><w:r><w:t>First page note</w:t></w:r></w:p></w:footnote><w:footnote w:id="2"><w:p><w:r><w:t>Second page note</w:t></w:r></w:p></w:footnote></w:footnotes>""")
    entries[2].packed = entries[2].plain
    entries[3].name   = "word/numbering.xml"
    entries[3].plain.add("""<w:numbering xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:abstractNum w:abstractNumId="0"><w:lvl w:ilvl="0"><w:start w:val="1"/><w:numFmt w:val="decimal"/><w:lvlText w:val="%1."/></w:lvl></w:abstractNum><w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num></w:numbering>""")
    entries[3].packed = entries[3].plain
    let path = Gui.Testing.tempFilePath("scope-word-list-footnotes-", ".docx")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries[0 until entries.count]).toSlice())
    let document = expect Docx.Document.load(path)
    let first    = Utf8.indexOf(document.html, "First page note")
    let split    = Utf8.indexOf(document.html, "</aside></div><hr>")
    let second   = Utf8.indexOf(document.html, "Second page note")
    Swag.require(first != Swag.U64.Max and
                 split != Swag.U64.Max and
                 second != Swag.U64.Max and
                 first < split and
                 second > split,
                 document.html)
    Swag.require(not document.footnotesSimplified)
}

// A damaged optional footnotes part leaves the text available and marks the missing reference.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/bad-footnotes.docx"))
    Swag.require(Utf8.contains(document.html, "Opening <sup>2</sup>"), document.html)
    Swag.require(Utf8.contains(document.html, "[Footnote not shown]"))
    Swag.require(not Utf8.contains(document.html, "truncated"))
    Swag.require(document.footnotesSimplified)
    Swag.require(Utf8.contains(document.details(), "footnote placement or formatting simplified"))
}

// External links and common Word proofing and hyphen markers survive footnote conversion.
#test
{
    var relationships: [1] Package.ExternalRelationship
    relationships[0] = Package.ExternalRelationship{"rId1", "https://example.org/reference", "http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink"}
    var theme   = Package.OfficeTheme.defaults()
    let styles  = expect Docx.StyleCatalog.parse("", ref theme)
    let catalog = expect Docx.FootnoteCatalog.parseWithStyles("""<w:footnotes xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><w:footnote w:id="1"><w:p><w:r><w:proofErr w:type="spellStart"/><w:rPr><w:rStyle w:val="Hyperlink"/><w:iCs/><w:rFonts w:eastAsia="宋体"/></w:rPr><w:t>Linked text</w:t></w:r><w:hyperlink r:id="rId1"><w:r><w:t>https://example.org/reference</w:t></w:r></w:hyperlink><w:r><w:noBreakHyphen/></w:r></w:p></w:footnote></w:footnotes>""", styles, relationships[0 until 1])
    let note    = catalog.lookup("1")
    Swag.require(note.found and not note.limited, note.html)
    Swag.require(Utf8.contains(note.html, "<a href=\"https://example.org/reference\">"))
    Swag.require(Utf8.contains(note.html, "&#8209;"))
}

// Word-generated footnote styles may carry a special footnote number run and East Asian metadata.
#test
{
    var theme   = Package.OfficeTheme.defaults()
    let styles  = expect Docx.StyleCatalog.parse("", ref theme)
    let catalog = expect Docx.FootnoteCatalog.parseWithStyles("""<w:footnotes xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:footnote w:id="55"><w:p><w:pPr><w:autoSpaceDE w:val="0"/><w:jc w:val="both"/><w:rPr><w:color w:val="000000"/><w:sz w:val="20"/><w:lang w:val="en-US"/></w:rPr></w:pPr><w:r><w:rPr><w:rStyle w:val="Smbolodenotaalpie"/></w:rPr><w:footnoteRef/></w:r><w:r><w:rPr><w:sz w:val="13"/><w:lang w:val="en-US"/></w:rPr><w:t xml:space="preserve"> </w:t></w:r><w:r><w:rPr><w:sz w:val="20"/><w:lang w:val="en-US"/></w:rPr><w:t>Note content</w:t></w:r></w:p></w:footnote></w:footnotes>""", styles)
    let note    = catalog.lookup("55")
    Swag.require(note.found and not note.limited, note.html)
}

// A multi-paragraph Word footnote with linked text formatting remains fully readable.
#test
{
    var theme   = Package.OfficeTheme.defaults()
    let styles  = expect Docx.StyleCatalog.parse("", ref theme)
    let catalog = expect Docx.FootnoteCatalog.parseWithStyles("""<w:footnotes xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:footnote w:id="55"><w:p><w:pPr><w:autoSpaceDE w:val="0"/><w:jc w:val="both"/><w:rPr><w:color w:val="000000"/><w:sz w:val="20"/><w:lang w:val="en-US"/></w:rPr></w:pPr><w:r><w:rPr><w:rStyle w:val="Smbolodenotaalpie"/></w:rPr><w:footnoteRef/></w:r><w:r><w:t xml:space="preserve"> </w:t></w:r><w:r><w:rPr><w:color w:val="000000"/><w:sz w:val="13"/><w:lang w:val="en-US"/></w:rPr><w:t xml:space="preserve"> </w:t></w:r><w:r><w:rPr><w:color w:val="000000"/><w:sz w:val="20"/><w:lang w:val="en-US"/></w:rPr><w:t>Note content</w:t></w:r></w:p><w:p><w:pPr><w:autoSpaceDE w:val="0"/><w:jc w:val="both"/><w:rPr><w:color w:val="000000"/><w:sz w:val="20"/><w:lang w:val="en-US"/></w:rPr></w:pPr><w:r><w:rPr><w:color w:val="0000FF"/><w:sz w:val="20"/><w:lang w:val="en-US"/></w:rPr><w:t>https://example.org/ref</w:t></w:r></w:p><w:p><w:pPr><w:pStyle w:val="FootnoteText"/><w:rPr><w:lang w:val="en-US"/></w:rPr></w:pPr></w:p></w:footnote></w:footnotes>""", styles)
    let note    = catalog.lookup("55")
    Swag.require(note.found and not note.limited, note.html)
}

// Complex-script formatting is irrelevant to Latin text and is reported for non-ASCII text.
#test
{
    let latin    = expect Docx.FootnoteCatalog.parse("""<w:footnotes xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:footnote w:id="1"><w:p><w:pPr><w:rPr><w:iCs/></w:rPr></w:pPr><w:r><w:t>Latin title</w:t></w:r></w:p></w:footnote></w:footnotes>""")
    let nonLatin = expect Docx.FootnoteCatalog.parse("""<w:footnotes xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:footnote w:id="1"><w:p><w:r><w:rPr><w:iCs/></w:rPr><w:t>العربية</w:t></w:r></w:p></w:footnote></w:footnotes>""")
    Swag.require(not latin.lookup("1").limited)
    Swag.require(nonLatin.lookup("1").limited)
}

// Reusing one note ID on separate pages keeps one note entry and links back to both references.
#test
{
    var entries: [3] ZipFixtureEntry
    entries[0].name = "word/document.xml"
    entries[0].plain.add("""<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:r><w:t>First reference </w:t><w:footnoteReference w:id="7"/><w:br w:type="page"/></w:r></w:p><w:p><w:r><w:t>Later reference </w:t><w:footnoteReference w:id="7"/></w:r></w:p><w:sectPr/></w:body></w:document>""")
    entries[0].packed = entries[0].plain
    entries[1].name   = "word/_rels/document.xml.rels"
    entries[1].plain.add("""<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/footnotes" Target="footnotes.xml"/></Relationships>""")
    entries[1].packed = entries[1].plain
    entries[2].name   = "word/footnotes.xml"
    entries[2].plain.add("""<w:footnotes xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:footnote w:id="7"><w:p><w:r><w:t>One shared note</w:t></w:r></w:p></w:footnote></w:footnotes>""")
    entries[2].packed = entries[2].plain
    let path = Gui.Testing.tempFilePath("scope-word-repeated-footnote-page-", ".docx")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries[0 until entries.count]).toSlice())
    let document        = expect Docx.Document.load(path)
    let note            = Utf8.indexOf(document.html, "One shared note")
    let duplicateNote   = note == Swag.U64.Max ? Swag.U64.Max : Utf8.indexOf(document.html[note + 1 to], "One shared note")
    let reference       = "<a href=\"#docx-footnote-7\">1</a>"
    let firstReference  = Utf8.indexOf(document.html, reference)
    let secondReference = firstReference == Swag.U64.Max ? Swag.U64.Max : Utf8.indexOf(document.html[firstReference + reference.count to], reference)
    Swag.require(note != Swag.U64.Max and duplicateNote == Swag.U64.Max, document.html)
    Swag.require(firstReference != Swag.U64.Max and secondReference != Swag.U64.Max, document.html)
    Swag.require(Utf8.contains(document.html, "<a href=\"#docx-footnote-ref-1\" title=\"Return to reference 1\"") and
                 Utf8.contains(document.html, "<a href=\"#docx-footnote-ref-2\" title=\"Return to reference 2\""),
                 document.html)
}

// Section transitions flush notes with the section that contains their references.
#test
{
    var entries: [3] ZipFixtureEntry
    entries[0].name = "word/document.xml"
    entries[0].plain.add("""<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:r><w:t>First section </w:t><w:footnoteReference w:id="7"/></w:r></w:p><w:p><w:pPr><w:sectPr><w:pgNumType w:start="1"/></w:sectPr></w:pPr><w:r><w:t>Section end</w:t></w:r></w:p><w:p><w:r><w:t>Second section </w:t><w:footnoteReference w:id="9"/></w:r></w:p><w:sectPr><w:pgNumType w:start="5"/></w:sectPr></w:body></w:document>""")
    entries[0].packed = entries[0].plain
    entries[1].name   = "word/_rels/document.xml.rels"
    entries[1].plain.add("""<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/footnotes" Target="footnotes.xml"/></Relationships>""")
    entries[1].packed = entries[1].plain
    entries[2].name   = "word/footnotes.xml"
    entries[2].plain.add("""<w:footnotes xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:footnote w:id="7"><w:p><w:r><w:t>First section note</w:t></w:r></w:p></w:footnote><w:footnote w:id="9"><w:p><w:r><w:t>Second section note</w:t></w:r></w:p></w:footnote></w:footnotes>""")
    entries[2].packed = entries[2].plain
    let path = Gui.Testing.tempFilePath("scope-word-section-footnotes-", ".docx")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries[0 until entries.count]).toSlice())
    let document = expect Docx.Document.load(path)
    let first    = Utf8.indexOf(document.html, "First section note")
    let split    = Utf8.indexOf(document.html, "</aside></div><hr><div class=\"docx-section\"")
    let second   = Utf8.indexOf(document.html, "Second section note")
    Swag.require(first != Swag.U64.Max and
                 split != Swag.U64.Max and
                 second != Swag.U64.Max and
                 first < split and
                 second > split,
                 document.html)
}
