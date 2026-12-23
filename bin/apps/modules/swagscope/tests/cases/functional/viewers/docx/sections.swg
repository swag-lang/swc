#global private

using Core, Viewers

// Every section keeps its authored page box when sizes and margins change mid-document.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/sections.docx"))
    let html     = document.html
    Swag.require(Utf8.contains(html, "<p>First section</p></div></div><hr>"), html)
    Swag.require(Utf8.contains(html, "<p>Continuous section</p></div></div>"), html)
    Swag.require(Utf8.contains(html, "<p>Final section</p></div></div>"), html)
    Swag.require(Utf8.contains(html, "max-width:816.00px;min-height:1056.00px;padding:96.00px 48.00px 96.00px 48.00px;"), html)
    Swag.require(Utf8.contains(html, "max-width:960.00px;min-height:1200.00px;padding:48.00px 96.00px 48.00px 96.00px;"), html)
    Swag.require(Utf8.contains(html, "max-width:624.00px;min-height:864.00px;padding:24.00px 36.00px 24.00px 36.00px;"), html)
    Swag.require(document.pageWidth == 9360 and document.pageHeight == 12960)
    Swag.require(document.marginTop == 360 and
                 document.marginRight == 540 and
                 document.marginBottom == 360 and
                 document.marginLeft == 540)
    Swag.require(not document.stylesSimplified and document.sectionLayoutSimplified)
    Swag.require(Utf8.contains(document.details(), Docx.texts().ui_SectionLayoutSimplified))
}

// Word's explicit and cached page-break markers split body pages without breaking run markup.
#test
{
    var entries: [2] ZipFixtureEntry
    entries[0].name = "word/document.xml"
    entries[0].plain.add("""<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:r><w:t>Cover</w:t></w:r></w:p><w:p><w:pPr><w:tabs><w:tab w:val="right" w:leader="dot" w:pos="8000"/></w:tabs></w:pPr><w:r><w:br w:type="page"/><w:lastRenderedPageBreak/></w:r><w:r><w:t>I.</w:t><w:tab/><w:t>Introduction</w:t><w:tab/><w:t>1</w:t></w:r></w:p><w:p><w:pPr><w:tabs><w:tab w:val="right" w:leader="dot" w:pos="8000"/></w:tabs></w:pPr><w:r><w:t>Only one tab</w:t><w:tab/><w:t>9</w:t></w:r></w:p><w:p><w:pPr><w:jc w:val="both"/><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>Tab heading</w:t><w:tab/><w:t>text</w:t></w:r></w:p><w:sectPr><w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440"/></w:sectPr></w:body></w:document>""")
    entries[0].packed = entries[0].plain
    entries[1].name   = "word/_rels/document.xml.rels"
    entries[1].plain.add("<Relationships/>")
    entries[1].packed = entries[1].plain
    let path = Gui.Testing.tempFilePath("scope-word-page-break-", ".docx")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries[0 until entries.count]).toSlice())
    let document = expect Docx.Document.load(path)
    let html     = document.html
    Swag.require(document.paragraphs == 4)
    Swag.require(Utf8.contains(html, "<p>Cover</p></div></div><hr><div class=\"docx-section\""), html)
    Swag.require(Utf8.contains(html, "-swc-tab-stops:400.00pt right dot;\">I.\tIntroduction\t1</p>"), html)
    Swag.require(Utf8.contains(html, "-swc-tab-stops:400.00pt right dot;\">Only one tab\t9</p>"), html)
    Swag.require(Utf8.contains(html, "Tab heading\ttext</h1>") and
                 not Utf8.contains(html, "Tab heading&emsp;text"),
                 html)
    Swag.require(Utf8.contains(html, "text-align:justify;font-size:inherit;text-align:left;tab-size:35.45pt;"), html)
    Swag.require(Utf8.contains(html, "max-width:793.73px;min-height:1122.53px;"), html)
    Swag.require(not Utf8.contains(html, "data-docx-page-break"), html)
}

// A page break inside one numbered list item continues its text on the next page without another marker.
#test
{
    var entries: [3] ZipFixtureEntry
    entries[0].name = "word/document.xml"
    entries[0].plain.add("""<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="1"/></w:numPr></w:pPr><w:r><w:t>Opening item</w:t><w:br w:type="page"/><w:t>continued item</w:t></w:r></w:p><w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="1"/></w:numPr></w:pPr><w:r><w:t>Next item</w:t></w:r></w:p><w:sectPr/></w:body></w:document>""")
    entries[0].packed = entries[0].plain
    entries[1].name   = "word/_rels/document.xml.rels"
    entries[1].plain.add("""<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rIdNumbering" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/numbering" Target="numbering.xml"/></Relationships>""")
    entries[1].packed = entries[1].plain
    entries[2].name   = "word/numbering.xml"
    entries[2].plain.add("""<w:numbering xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:abstractNum w:abstractNumId="0"><w:lvl w:ilvl="0"><w:start w:val="1"/><w:numFmt w:val="decimal"/><w:lvlText w:val="%1."/></w:lvl></w:abstractNum><w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num></w:numbering>""")
    entries[2].packed = entries[2].plain
    let path = Gui.Testing.tempFilePath("scope-word-list-page-break-", ".docx")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries[0 until entries.count]).toSlice())
    let document = expect Docx.Document.load(path)
    let html     = document.html
    Swag.require(Utf8.contains(html, "<ol type=\"1\"><li><p>Opening item</p></li></ol></div></div><hr><div class=\"docx-section\""), html)
    Swag.require(Utf8.contains(html, "<ol type=\"1\" start=\"1\"><li style=\"list-style:none;\"><p>continued item</p></li><li><p>Next item</p>"), html)
    Swag.require(not document.sectionLayoutSimplified)
}

// A standalone nested numbering level remains a continuous list across its page marker.
#test
{
    var entries: [3] ZipFixtureEntry
    entries[0].name = "word/document.xml"
    entries[0].plain.add("""<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:pPr><w:numPr><w:ilvl w:val="2"/><w:numId w:val="1"/></w:numPr></w:pPr><w:r><w:t>Nested numbered item</w:t><w:br w:type="page"/><w:t>continued number</w:t></w:r></w:p><w:sectPr/></w:body></w:document>""")
    entries[0].packed = entries[0].plain
    entries[1].name   = "word/_rels/document.xml.rels"
    entries[1].plain.add("""<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rIdNumbering" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/numbering" Target="numbering.xml"/></Relationships>""")
    entries[1].packed = entries[1].plain
    entries[2].name   = "word/numbering.xml"
    entries[2].plain.add("""<w:numbering xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:abstractNum w:abstractNumId="0"><w:lvl w:ilvl="2"><w:numFmt w:val="lowerRoman"/><w:lvlText w:val="(%3)"/></w:lvl></w:abstractNum><w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num></w:numbering>""")
    entries[2].packed = entries[2].plain
    let path = Gui.Testing.tempFilePath("scope-word-nested-list-isolated-break-", ".docx")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries[0 until entries.count]).toSlice())
    let document = expect Docx.Document.load(path)
    Swag.require(Utf8.contains(document.html, "(i)</span><p>Nested numbered item</p></li></ol></div></div><hr><div class=\"docx-section\""), document.html)
    Swag.require(Utf8.contains(document.html, "<ol type=\"i\" style=\"list-style:none;padding-left:2em;\" start=\"1\"><li style=\"list-style:none;\"><p>continued number</p>"), document.html)
    Swag.require(not document.sectionLayoutSimplified)
}

// Nested list ancestry and numbering survive a page break inside the child item.
#test
{
    var entries: [3] ZipFixtureEntry
    entries[0].name = "word/document.xml"
    entries[0].plain.add("""<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="1"/></w:numPr></w:pPr><w:r><w:t>Parent item</w:t></w:r></w:p><w:p><w:pPr><w:numPr><w:ilvl w:val="1"/><w:numId w:val="1"/></w:numPr></w:pPr><w:r><w:t>Nested start</w:t><w:br w:type="page"/><w:t>Nested continuation</w:t></w:r></w:p><w:p><w:pPr><w:numPr><w:ilvl w:val="1"/><w:numId w:val="1"/></w:numPr></w:pPr><w:r><w:t>Next child</w:t></w:r></w:p><w:sectPr/></w:body></w:document>""")
    entries[0].packed = entries[0].plain
    entries[1].name   = "word/_rels/document.xml.rels"
    entries[1].plain.add("""<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rIdNumbering" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/numbering" Target="numbering.xml"/></Relationships>""")
    entries[1].packed = entries[1].plain
    entries[2].name   = "word/numbering.xml"
    entries[2].plain.add("""<w:numbering xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:abstractNum w:abstractNumId="0"><w:lvl w:ilvl="0"><w:start w:val="1"/><w:numFmt w:val="decimal"/><w:lvlText w:val="%1."/></w:lvl><w:lvl w:ilvl="1"><w:start w:val="1"/><w:numFmt w:val="lowerLetter"/><w:lvlText w:val="%2)"/></w:lvl></w:abstractNum><w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num></w:numbering>""")
    entries[2].packed = entries[2].plain
    let path = Gui.Testing.tempFilePath("scope-word-nested-list-page-break-", ".docx")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries[0 until entries.count]).toSlice())
    let document = expect Docx.Document.load(path)
    let html     = document.html
    Swag.require(Utf8.contains(html, "Parent item</p><ol type=\"a\" style=\"list-style:none;padding-left:2em;\"><li><span style=\"display:inline-block;min-width:2em;margin-left:-2em;margin-right:.5em;text-align:right;\">a)</span><p>Nested start</p></li></ol></li></ol></div></div><hr><div class=\"docx-section\""), html)
    Swag.require(Utf8.contains(html, "<ol type=\"1\" start=\"1\"><li style=\"list-style:none;\"><ol type=\"a\" style=\"list-style:none;padding-left:2em;\" start=\"1\"><li style=\"list-style:none;\"><p>Nested continuation</p></li><li><span style=\"display:inline-block;min-width:2em;margin-left:-2em;margin-right:.5em;text-align:right;\">b)</span><p>Next child</p>"), html)
    Swag.require(not document.sectionLayoutSimplified)
}

// A page break in a simple table moves to the row boundary and resumes the table on the next page.
#test
{
    var entries: [2] ZipFixtureEntry
    entries[0].name = "word/document.xml"
    entries[0].plain.add("""<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:tbl><w:tr><w:tc><w:p><w:r><w:rPr><w:b/></w:rPr><w:t>First row</w:t><w:br w:type="page"/><w:t>continued in row</w:t></w:r></w:p></w:tc></w:tr><w:tr><w:tc><w:p><w:r><w:t>Second row</w:t></w:r></w:p></w:tc></w:tr></w:tbl><w:sectPr/></w:body></w:document>""")
    entries[0].packed = entries[0].plain
    entries[1].name   = "word/_rels/document.xml.rels"
    entries[1].plain.add("<Relationships/>")
    entries[1].packed = entries[1].plain
    let path = Gui.Testing.tempFilePath("scope-word-table-page-break-", ".docx")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries[0 until entries.count]).toSlice())
    let document = expect Docx.Document.load(path)
    let html     = document.html
    Swag.require(Utf8.contains(html, "<table><tr><td><p><b>First row</b><b>continued in row</b></p></td></tr></table></div></div><hr><div class=\"docx-section\""), html)
    Swag.require(Utf8.contains(html, "<table><tr><td><p>Second row</p></td></tr></table>"), html)
    Swag.require(not document.sectionLayoutSimplified)
}

// A leading table break carries the whole row to the next page and repeats only the initial headers.
#test
{
    var entries: [1] ZipFixtureEntry
    let entry = ref entries[0]
    entry.name = "word/document.xml"
    entry.plain.add("""
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>
          <w:tbl>
            <w:tr><w:trPr><w:tblHeader/></w:trPr>
              <w:tc><w:p><w:bookmarkStart w:id="1" w:name="TableHeading"/><w:r><w:t>Heading</w:t></w:r><w:bookmarkEnd w:id="1"/></w:p></w:tc>
            </w:tr>
            <w:tr><w:trPr><w:tblHeader w:val="false"/></w:trPr><w:tc><w:p><w:r><w:t>First body row</w:t></w:r></w:p></w:tc></w:tr>
            <w:tr><w:tc><w:p><w:r><w:rPr><w:b/></w:rPr><w:lastRenderedPageBreak/><w:t>Second body row</w:t></w:r></w:p></w:tc></w:tr>
          </w:tbl>
          <w:sectPr/>
        </w:body></w:document>
        """)
    entry.packed = entry.plain
    let path = Gui.Testing.tempFilePath("scope-word-leading-table-break-", ".docx")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries[0 until entries.count]).toSlice())
    let document = expect Docx.Document.load(path)
    let html     = document.html
    Swag.require(Utf8.contains(html, "<a id=\"docx-bookmark-TableHeading\"></a>Heading</p></td></tr><tr><td><p>First body row</p></td></tr></table></div></div><hr>"), html)
    Swag.require(Utf8.contains(html, "<table><tr><td><p><a data-docx-repeat-id=\"docx-bookmark-TableHeading\"></a>Heading</p></td></tr><tr><td><p><b>Second body row</b></p></td></tr></table>"), html)
    Swag.require(not document.sectionLayoutSimplified)
}

// A break in a nested table keeps both tables intact and resumes after the containing row.
#test
{
    var entries: [1] ZipFixtureEntry
    let entry = ref entries[0]
    entry.name = "word/document.xml"
    entry.plain.add("""
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>
          <w:p><w:r><w:t>Before table</w:t></w:r></w:p>
          <w:tbl>
            <w:tr><w:tc><w:p><w:pPr><w:pageBreakBefore/></w:pPr><w:r><w:t>Outer row</w:t></w:r></w:p>
              <w:tbl><w:tr><w:tc><w:p><w:r><w:t>Inner row</w:t><w:br w:type="page"/><w:t> still here</w:t></w:r></w:p></w:tc></w:tr></w:tbl>
            </w:tc></w:tr>
            <w:tr><w:tc><w:p><w:r><w:t>Following row</w:t></w:r></w:p></w:tc></w:tr>
          </w:tbl>
          <w:sectPr/>
        </w:body></w:document>
        """)
    entry.packed = entry.plain
    let path = Gui.Testing.tempFilePath("scope-word-nested-table-break-", ".docx")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries[0 until entries.count]).toSlice())
    let document = expect Docx.Document.load(path)
    let html     = document.html
    Swag.require(Utf8.contains(html, "<p>Before table</p></div></div><hr>"), html)
    Swag.require(Utf8.contains(html, "<table><tr><td><p>Outer row</p><table><tr><td><p>Inner row still here</p></td></tr></table></td></tr></table></div></div><hr>"), html)
    Swag.require(Utf8.contains(html, "<table><tr><td><p>Following row</p></td></tr></table>"), html)
    Swag.require(document.sectionLayoutSimplified)
}

// The pages a later section fills before its own properties are read already have its size, and the former properties of
// a tracked change are not a section.
#test
{
    const Source = """
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>
          <w:p><w:pPr><w:sectPr><w:pgSz w:w="12240" w:h="15840"/><w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440"/>
            <w:sectPrChange w:id="1" w:author="A"><w:sectPr><w:pgSz w:w="6000" w:h="6000"/></w:sectPr></w:sectPrChange></w:sectPr></w:pPr><w:r><w:t>Portrait</w:t></w:r></w:p>
          <w:p><w:r><w:t>Wide one</w:t><w:br w:type="page"/><w:t>Wide two</w:t></w:r></w:p>
          <w:sectPr><w:pgSz w:w="15840" w:h="12240"/></w:sectPr>
        </w:body></w:document>"""
    let entries: [1] StoredZipFile = [{name: "word/document.xml", bytes: cast([..] const u8, Source)}]
    let path = Gui.Testing.tempFilePath("scope-word-sections-", ".docx")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, storedZipBytes(entries).toSlice())
    let document = expect Docx.Document.load(path)
    let html     = document.html.toString()
    let first    = Utf8.indexOf(html, "max-width:816.00px;")
    let second   = Utf8.indexOf(html, "max-width:1056.00px;")
    let third    = Utf8.indexOf(html, "max-width:1056.00px;", second + 1)
    Swag.require(first < Utf8.indexOf(html, "Portrait"), html)
    Swag.require(second < Utf8.indexOf(html, "Wide one") and Utf8.indexOf(html, "Wide one") < third, html)
    Swag.require(third < Utf8.indexOf(html, "Wide two") and Utf8.indexOf(html, "Wide two") < html.count, html)
}
