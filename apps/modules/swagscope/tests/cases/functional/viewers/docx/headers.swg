#global private

using Core, Gui, Viewers

// Header and footer paragraphs preserve text order while escaping markup and retaining line breaks.
#test
{
    let header = expect Docx.HeaderFooterReader.parse("""<w:hdr><w:p><w:r><w:t>Quarter &amp; year</w:t></w:r></w:p>
        <w:p><w:r><w:t>Second line</w:t><w:br/><w:t>continued</w:t><w:tab/><w:t>page</w:t></w:r></w:p></w:hdr>""")
    Swag.require(header.html == "<p>Quarter &amp; year</p><p>Second line<br>continued&emsp;page</p>")
    Swag.require(not header.limited)
}

// A footer part uses the same ordered paragraph projection.
#test
{
    let footer = expect Docx.HeaderFooterReader.parse("<w:ftr><w:p><w:r><w:t>Confidential</w:t></w:r></w:p></w:ftr>")
    Swag.require(footer.html == "<p>Confidential</p>" and not footer.limited)
}

// Header and footer paragraph alignment and direct run formatting remain visible.
#test
{
    let footer = expect Docx.HeaderFooterReader.parse("""<w:ftr><w:p><w:pPr><w:jc w:val="right"/></w:pPr><w:r><w:rPr><w:b/><w:sz w:val="20"/><w:u w:val="single"/></w:rPr><w:t>Page</w:t></w:r></w:p></w:ftr>""")
    Swag.require(footer.html == "<p style=\"text-align:right;\"><span style=\"font-size:10.0pt;\"><b><u>Page</u></b></span></p>", footer.html)
    Swag.require(not footer.limited)
}

// Header style tab stops place centered and right-aligned text across the available line.
#test
{
    var theme  = Package.OfficeTheme.defaults()
    let styles = expect Docx.StyleCatalog.parse("""<styles><style type="paragraph" styleId="Header"><pPr><tabs><tab pos="4153" val="center"/><tab pos="8306" val="right"/></tabs></pPr></style></styles>""", ref theme)
    let header = expect Docx.HeaderFooterReader.parseWithStyles("""<w:hdr><w:p><w:pPr><w:pStyle w:val="Header"/></w:pPr><w:r><w:tab/><w:tab/><w:t>Title</w:t></w:r></w:p></w:hdr>""", ref styles)
    Swag.require(Utf8.contains(header.html, "<p style=\"tab-size:35.45pt;-swc-tab-origin:0.00pt;-swc-tab-stops:207.65pt center,415.30pt right;\">\t\tTitle</p>"), header.html)
    Swag.require(not header.limited)
}

// Complex Word page fields retain dynamic markers instead of freezing their cached result.
#test
{
    let header = expect Docx.HeaderFooterReader.parse("""<w:hdr><w:p><w:r><w:fldChar w:fldCharType="begin"/><w:instrText> PAGE </w:instrText><w:fldChar w:fldCharType="separate"/><w:t>7</w:t><w:fldChar w:fldCharType="end"/></w:r></w:p></w:hdr>""")
    Swag.require(header.html == "<p>{{SWAGSCOPE_PAGE}}</p>" and not header.limited)
}

// Margin-relative tab positions use the page content box, even in a narrower view.
#test
{
    let footer = expect Docx.HeaderFooterReader.parse("""<w:ftr><w:p><w:pPr><w:ind w:left="360" w:right="720"/></w:pPr><w:r><w:ptab w:alignment="center" w:relativeTo="margin" w:leader="none"/><w:t>Centered footer</w:t><w:ptab w:alignment="right" w:relativeTo="margin" w:leader="none"/><w:t>Page marker</w:t></w:r></w:p></w:ftr>""")
    Swag.require(not footer.limited)
    let html = Format.toString("""<html><body style="margin:0"><div style="padding-left:32px;padding-right:64px"><div style="display:flex;justify-content:space-between"><span>Left edge</span><span>Right edge</span></div><footer>%</footer></div></body></html>""", footer.html)
    var host: Testing.HeadlessHost
    host.setup(720, 360)
    let view = HtmlView.createText(ref host.root, html)

    func findBounds(view: *HtmlView, text: string)->Math.Rectangle
    {
        Swag.require(view.findText(text), text)
        var result: #returntype
        Swag.require(view.searchMatchRect(ref result), text)
        return result
    }

    var previousMarginWidth: f32
    for width in [720.0_f32, 420.0_f32]
    {
        view.resize(width, 360)
        view.applyLayout()
        let leftEdge    = findBounds(view, "Left edge")
        let rightEdge   = findBounds(view, "Right edge")
        let center      = findBounds(view, "Centered footer")
        let page        = findBounds(view, "Page marker")
        let midpoint    = (leftEdge.x + rightEdge.right()) * 0.5
        let marginWidth = rightEdge.right() - leftEdge.x
        if previousMarginWidth > 0
        {
            Swag.require(previousMarginWidth - marginWidth > 100)
        }

        Swag.require(Math.abs(center.horzCenter() - midpoint) < 1)
        Swag.require(Math.abs(page.right() - rightEdge.right()) < 1)
        Swag.require(Math.abs(page.y - center.y) < 1)
        previousMarginWidth = marginWidth
    }
}

// Unsupported position references and page-number formats keep readable cached content.
#test
{
    let footer = expect Docx.HeaderFooterReader.parse("""<w:ftr><w:p><w:r><w:t>Title</w:t><w:ptab w:alignment="center" w:relativeTo="indent" w:leader="none"/></w:r><w:fldSimple w:instr=" PAGE \\* roman "><w:r><w:t>iv</w:t></w:r></w:fldSimple></w:p></w:ftr>""")
    Swag.require(footer.html == "<p>Title&emsp;iv</p>" and footer.limited, footer.html)
}

// The package relationship IDs connect section references to their bounded header/footer parts.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/headers.docx"))
    Swag.require(Utf8.contains(document.html,
                               "<header><p>Field notes</p></header><div class=\"docx-page-body\" style=\"width:100%;box-sizing:border-box;flex:1 0 auto;\"><p>Document body</p></div><footer><p>Page footer</p></footer></div>"),
                 document.html)
    Swag.require(not document.pageElementsSimplified)
    Swag.require(not Utf8.contains(document.details(), "headers and footers simplified"))
}

// Simple default headers and footers appear inside each page box after a hard page break.
#test
{
    var entries: [4] ZipFixtureEntry
    entries[0].name = "word/document.xml"
    entries[0].plain.add("""<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><w:body><w:p><w:r><w:t>First page</w:t><w:br w:type="page"/><w:t>Second page</w:t></w:r></w:p><w:sectPr><w:headerReference w:type="default" r:id="rIdHeader"/><w:footerReference w:type="default" r:id="rIdFooter"/></w:sectPr></w:body></w:document>""")
    entries[0].packed = entries[0].plain
    entries[1].name   = "word/_rels/document.xml.rels"
    entries[1].plain.add("""<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rIdHeader" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/header" Target="header1.xml"/><Relationship Id="rIdFooter" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/footer" Target="footer1.xml"/></Relationships>""")
    entries[1].packed = entries[1].plain
    entries[2].name   = "word/header1.xml"
    entries[2].plain.add("""<w:hdr xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:p><w:r><w:t>Section heading </w:t></w:r><w:fldSimple w:instr=" PAGE "><w:r><w:t>99</w:t></w:r></w:fldSimple><w:r><w:t> of </w:t></w:r><w:fldSimple w:instr="NUMPAGES"><w:r><w:t>99</w:t></w:r></w:fldSimple></w:p></w:hdr>""")
    entries[2].packed = entries[2].plain
    entries[3].name   = "word/footer1.xml"
    entries[3].plain.add("""<w:ftr xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:p><w:r><w:ptab w:alignment="center" w:relativeTo="margin" w:leader="none"/><w:t>Classified</w:t><w:ptab w:alignment="right" w:relativeTo="margin" w:leader="none"/><w:fldChar w:fldCharType="begin"/><w:instrText> PAGE   \\* Arabic   \\* MERGEFORMAT </w:instrText><w:fldChar w:fldCharType="separate"/><w:t>99</w:t><w:fldChar w:fldCharType="end"/></w:r></w:p></w:ftr>""")
    entries[3].packed = entries[3].plain
    let path = Gui.Testing.tempFilePath("scope-word-page-headers-", ".docx")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries[0 until entries.count]).toSlice())
    let document     = expect Docx.Document.load(path)
    let html         = document.html
    let firstHeader  = Utf8.indexOf(html, "<header><p>Section heading 1 of 2</p></header>")
    let firstBody    = Utf8.indexOf(html, "First page")
    let firstFooter  = Utf8.indexOf(html, "<span style=\"text-align:center;\">Classified</span><span style=\"text-align:right;\">1</span></p></footer>")
    let secondHeader = Utf8.indexOf(html[firstFooter to], "<header><p>Section heading 2 of 2</p></header>")
    let secondBody   = Utf8.indexOf(html, "Second page")
    let secondFooter = Utf8.indexOf(html[secondBody to], "<span style=\"text-align:center;\">Classified</span><span style=\"text-align:right;\">2</span></p></footer>")
    Swag.require(firstHeader < firstBody and firstBody < firstFooter, html)
    Swag.require(secondHeader != Swag.U64.Max and secondHeader + firstFooter < secondBody, html)
    Swag.require(secondFooter != Swag.U64.Max, html)
    Swag.require(not document.pageElementsSimplified)
}

// First, even, default, and following-section page elements are selected independently.
#test
{
    var entries: [11] ZipFixtureEntry
    entries[0].name = "word/document.xml"
    entries[0].plain.add("""<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><w:body><w:p><w:pPr><w:sectPr><w:headerReference w:type="first" r:id="hFirst"/><w:headerReference w:type="even" r:id="hEven"/><w:headerReference w:type="default" r:id="hDefault"/><w:footerReference w:type="first" r:id="fFirst"/><w:footerReference w:type="even" r:id="fEven"/><w:footerReference w:type="default" r:id="fDefault"/><w:titlePg/></w:sectPr></w:pPr><w:r><w:t>First page</w:t><w:br w:type="page"/><w:t>Even page</w:t></w:r></w:p><w:p><w:r><w:t>Next section</w:t><w:br w:type="page"/><w:t>Next section second page</w:t></w:r></w:p><w:sectPr><w:headerReference w:type="default" r:id="hNext"/><w:footerReference w:type="default" r:id="fNext"/><w:pgNumType w:start="9"/></w:sectPr></w:body></w:document>""")
    entries[0].packed = entries[0].plain
    entries[1].name   = "word/_rels/document.xml.rels"
    entries[1].plain.add("""<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="hFirst" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/header" Target="header1.xml"/><Relationship Id="hEven" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/header" Target="header2.xml"/><Relationship Id="hDefault" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/header" Target="header3.xml"/><Relationship Id="fFirst" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/footer" Target="footer1.xml"/><Relationship Id="fEven" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/footer" Target="footer2.xml"/><Relationship Id="fDefault" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/footer" Target="footer3.xml"/><Relationship Id="hNext" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/header" Target="header4.xml"/><Relationship Id="fNext" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/footer" Target="footer4.xml"/><Relationship Id="settings" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/settings" Target="preferences.xml"/></Relationships>""")
    entries[1].packed = entries[1].plain
    let names: [8] string = ["word/header1.xml", "word/header2.xml", "word/header3.xml", "word/footer1.xml", "word/footer2.xml", "word/footer3.xml", "word/header4.xml", "word/footer4.xml"]
    let texts: [8] string = ["First header", "Even header", "Default header", "First page ", "Even page ", "Default page ", "Next section header", "Next section page "]
    for name, index in names
    {
        entries[index + 2].name = name
        let isFooter = Utf8.contains(name, "footer")
        let text     = texts[index]
        if isFooter
        {
            entries[index + 2].plain.add(Format.toString("""<w:ftr xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:p><w:r><w:ptab w:alignment="center" w:relativeTo="margin" w:leader="none"/><w:t>%</w:t><w:ptab w:alignment="right" w:relativeTo="margin" w:leader="none"/></w:r><w:fldSimple w:instr="PAGE"><w:r><w:t>99</w:t></w:r></w:fldSimple></w:p></w:ftr>""", text))
        }
        else
        {
            entries[index + 2].plain.add(Format.toString("<w:hdr xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:p><w:r><w:t>%</w:t></w:r></w:p></w:hdr>", text))
        }

        entries[index + 2].packed = entries[index + 2].plain
    }

    entries[10].name = "word/preferences.xml"
    entries[10].plain.add("""<w:settings xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:evenAndOddHeaders/></w:settings>""")
    entries[10].packed = entries[10].plain

    let path = Gui.Testing.tempFilePath("scope-word-page-element-variants-", ".docx")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries[0 until entries.count]).toSlice())
    let document = expect Docx.Document.load(path)
    Swag.require(Utf8.contains(document.html, "<header><p>First header</p></header>") and
                 Utf8.contains(document.html, "<span style=\"text-align:center;\">First page </span><span style=\"text-align:right;\">1</span></p></footer>"),
                 document.html)
    Swag.require(Utf8.contains(document.html, "<header><p>Even header</p></header>") and
                 Utf8.contains(document.html, "<span style=\"text-align:center;\">Even page </span><span style=\"text-align:right;\">2</span></p></footer>"),
                 document.html)
    Swag.require(Utf8.contains(document.html, "<header><p>Next section header</p></header>") and
                 Utf8.contains(document.html, "<span style=\"text-align:center;\">Next section page </span><span style=\"text-align:right;\">9</span></p></footer>"),
                 document.html)
    Swag.require(not document.pageElementsSimplified)
    Swag.require(Utf8.contains(document.html, "<span style=\"text-align:center;\">Even page </span><span style=\"text-align:right;\">10</span></p></footer>"), document.html)
}

// Missing section references inherit each preceding variant, including empty replacements.
#test
{
    const Document  = """
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><w:body>
          <w:p><w:pPr><w:sectPr><w:headerReference w:type="default" r:id="header"/>
            <w:footerReference w:type="default" r:id="old"/><w:footerReference w:type="first" r:id="first"/>
            <w:footerReference w:type="even" r:id="even"/></w:sectPr></w:pPr>
            <w:r><w:t>Opening</w:t><w:br w:type="page"/><w:t>Opening second page</w:t></w:r></w:p>
          <w:p><w:pPr><w:sectPr><w:footerReference w:type="default" r:id="new"/><w:titlePg/></w:sectPr></w:pPr>
            <w:r><w:t>Linked cover</w:t><w:br w:type="page"/><w:t>Linked continuation</w:t></w:r></w:p>
          <w:p><w:pPr><w:sectPr/></w:pPr><w:r><w:t>Follow-on</w:t></w:r></w:p>
          <w:p><w:pPr><w:sectPr><w:footerReference w:type="default" r:id="empty"/></w:sectPr></w:pPr>
            <w:r><w:t>Empty override</w:t></w:r></w:p>
          <w:p><w:r><w:t>Linked empty</w:t></w:r></w:p><w:sectPr/>
        </w:body></w:document>"""
    const Relations = """
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="header" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/header" Target="heading.xml"/>
          <Relationship Id="old" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/footer" Target="old.xml"/>
          <Relationship Id="first" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/footer" Target="first.xml"/>
          <Relationship Id="even" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/footer" Target="even.xml"/>
          <Relationship Id="new" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/footer" Target="new.xml"/>
          <Relationship Id="empty" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/footer" Target="empty.xml"/>
        </Relationships>"""
    const Header    = """<w:hdr xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:p><w:r><w:t>Running header</w:t></w:r></w:p></w:hdr>"""
    const Empty     = """<w:ftr xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"/>"""
    let texts = ["Earlier default", "Inherited first", "Dormant even", "Nearest default"]
    var footers: [4] String
    for text, index in texts
    {
        footers[index] = Format.toString("""<w:ftr xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:p><w:r><w:t>%</w:t></w:r></w:p></w:ftr>""", text)
    }

    let entries: [8] StoredZipFile = [
        {name: "word/document.xml",            bytes: cast([..] const u8, Document)},
        {name: "word/_rels/document.xml.rels", bytes: cast([..] const u8, Relations)},
        {name: "word/heading.xml",             bytes: cast([..] const u8, Header)},
        {name: "word/empty.xml",               bytes: cast([..] const u8, Empty)},
        {name: "word/old.xml",                 bytes: cast([..] const u8, footers[0].toString())},
        {name: "word/first.xml",               bytes: cast([..] const u8, footers[1].toString())},
        {name: "word/even.xml",                bytes: cast([..] const u8, footers[2].toString())},
        {name: "word/new.xml",                 bytes: cast([..] const u8, footers[3].toString())}]

    let path = Gui.Testing.tempFilePath("scope-word-linked-page-elements-", ".docx")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, storedZipBytes(entries).toSlice())
    let document = expect Docx.Document.load(path)
    let html     = document.html.toString()
    Swag.require(not document.pageElementsSimplified and not Utf8.contains(html, "Dormant even"), html)
    Swag.require(Utf8.contains(html, "Opening second page</p></div><footer><p>Earlier default</p></footer>"), html)
    Swag.require(Utf8.contains(html, "Linked cover</p></div><footer><p>Inherited first</p></footer>"), html)
    Swag.require(Utf8.contains(html, "Linked continuation</p></div><footer><p>Nearest default</p></footer>"), html)
    Swag.require(Utf8.contains(html, "Follow-on</p></div><footer><p>Nearest default</p></footer>"), html)
    Swag.require(Utf8.contains(html, "<header><p>Running header</p></header><div class=\"docx-page-body\""), html)
    let emptyAt = Utf8.indexOf(html, "Empty override")
    Swag.require(emptyAt != Swag.U64.Max and not Utf8.contains(html[emptyAt to], "<footer>"), html)
}

// A damaged optional header does not prevent its body or valid footer from opening.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/bad-header.docx"))
    Swag.require(Utf8.contains(document.html, "<p>Document body</p>"))
    Swag.require(Utf8.contains(document.html, "<footer><p>Page footer</p></footer></div>"))
    Swag.require(not Utf8.contains(document.html, "<header>"))
    Swag.require(Utf8.contains(document.details(), "headers and footers simplified"))
}

// A different package part cannot be mistaken for a header or footer.
#test
{
    var error: Swag.Error
    discard catch Docx.HeaderFooterReader.parse("<w:document><w:p/></w:document>") into error
    Swag.require(error.value() is Errors.InvalidFormatError)
}

// The ruler of a header takes the default tab stop of the document.
#test
{
    var styles: Docx.StyleCatalog
    let header = expect Docx.HeaderFooterReader.parseWithStyles("""<w:hdr><w:p><w:pPr><w:tabs><w:tab w:val="left" w:pos="2000"/></w:tabs></w:pPr><w:r><w:t>A</w:t><w:tab/><w:t>B</w:t></w:r></w:p></w:hdr>""", ref styles, 1000)
    Swag.require(Utf8.contains(header.html, "tab-size:50.00pt;"), header.html)
}
