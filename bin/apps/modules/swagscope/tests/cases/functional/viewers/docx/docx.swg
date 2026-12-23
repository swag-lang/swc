#global private

using Core, Gui, Gui.Testing, Viewers

// The generated Word conversion preserves the complete public-domain story and its late ending.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/christmas-carol.docx"))
    Swag.require(document.paragraphs > 800 and document.paragraphs < 900)
    Swag.require(Utf8.contains(document.html, "Marley was dead: to begin with."))
    Swag.require(Utf8.contains(document.html, "Scrooge was better than his word."))
    Swag.require(Utf8.contains(document.html, "God bless Us, Every One!"))
}

// The large Internet Governance report keeps its list numbering, authored page width and notes readable.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/internet-governance.docx"))
    let style    = Docx.readingStyle(ref document)
    Swag.require(document.paragraphs == 1922 and document.tables == 5)
    Swag.require(style.maxContentWidth > 793 and style.maxContentWidth < 794)
    Swag.require(Utf8.contains(document.html, "The WGIG held four meetings in Geneva"))
    Swag.require(Utf8.contains(document.html, "<h1 style=\"") and Utf8.contains(document.html, "font-size:11.0pt;"))
    Swag.require(Utf8.contains(document.html, "font-family:'Times New Roman';"))
    Swag.require(Utf8.contains(document.html, "border-bottom:1.50pt solid currentColor;padding-bottom:1.00pt;"))
    Swag.require(Utf8.contains(document.html, "min-height:1em;"))
    Swag.require(Utf8.contains(document.html, "letter-spacing:5.00pt;"))
    Swag.require(Utf8.contains(document.html, "<aside class=\"docx-footnotes\"><hr>"))
    Swag.require(Utf8.contains(document.html, "Introduction"))
    Swag.require(not document.stylesSimplified and
                 not document.footnotesSimplified and
                 not document.sectionLayoutSimplified)
    Swag.require(not Utf8.contains(document.details(), "simplified"), document.details())
}

// Basic Word content becomes a reading page with escaped text, tables, and named omissions.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/sample.docx"))
    Swag.require(document.paragraphs == 4 and document.tables == 1 and document.omittedImages == 1)
    Swag.require(Utf8.contains(document.html, "Hello &amp; welcome"))
    Swag.require(Utf8.contains(document.html, "<table><tr><td><p>One</p></td><td><p>Two</p></td></tr></table>"))
    Swag.require(Utf8.contains(document.html, "[Image not shown]"))
}

// The document opens through the registered reading viewer, before the ZIP fallback.
#test
{
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("docx/sample.docx"), false)
    Swag.require(window.choices[window.activeChoiceIndex].key == "docx")
    let view = assume cast(*Docx.Panel, window.instances[window.activeChoiceIndex].view)
    Swag.require(view.view != null and view.document.paragraphs == 4)
}

// A Word document from the Apache POI corpus retains its prose across formatted runs.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/poi-sample.docx"))
    Swag.require(document.paragraphs >= 3)
    Swag.require(Utf8.contains(document.html, "I am a test document"))
    Swag.require(Utf8.contains(document.html, "This is page two"))
    Swag.require(Utf8.contains(document.html, "</div><hr><div class=\"docx-section\""))
}

// Split text runs, tab characters, line breaks and escaped characters retain a readable order.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/runs.docx"))
    Swag.require(document.paragraphs == 2)
    Swag.require(Utf8.contains(document.html, "First run &amp; second\ttab<br>line"))
    Swag.require(Utf8.contains(document.html, "&lt;escaped&gt;"))
}

// Direct run formatting and paragraph properties become visible without changing text order.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/formatted.docx"))
    Swag.require(document.paragraphs == 3)
    Swag.require(Utf8.contains(document.html, "<h1 style=\"text-align:center;font-size:inherit;\"><b>Styled title</b></h1>"))
    Swag.require(Utf8.contains(document.html, "<p>Plain &amp; <i>italic</i> and <u><s>marked</s></u><span style=\"font-weight:normal;\"> text.</span></p>"))
    Swag.require(Utf8.contains(document.html, "<h2 style=\"text-align:right;font-size:inherit;\">Second heading</h2>"))
}

// An authored page break remains visible between text runs.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/pagebreak.docx"))
    Swag.require(Utf8.contains(document.html, "line</p></div></div><hr><div class=\"docx-section\""), document.html)
    Swag.require(Utf8.contains(document.html, "Page two"))
}

// DOCX reading width follows the final authored page size instead of a generic prose column.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/sections.docx"))
    let style    = Docx.readingStyle(ref document)
    Swag.require(document.pageWidth > 9000 and document.pageWidth < 10000)
    Swag.require(Math.abs(style.maxContentWidth - cast(f32, document.pageWidth) / 15) < 0.1)
}

// Local image relationships render inline; an external relationship stays an explicit omission.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/image.docx"))
    Swag.require(document.paragraphs == 3 and document.omittedImages == 1)
    Swag.require(Utf8.contains(document.html, "data:image/jpeg;base64,"))
    Swag.require(Utf8.contains(document.html, "width=\"320\" height=\"240\""))
    Swag.require(Utf8.contains(document.html, "alt=\"Grey &amp; silver arcs\""))
    Swag.require(Utf8.contains(document.html, "[Image not shown]: Remote chart"))
    Swag.require(not Utf8.contains(document.html, "example.invalid"))
}

// A published document mixes PNG and JPEG drawings with WMF and EMF ones.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/poi-pictures.docx"))
    Swag.require(document.paragraphs > 0 and not document.omittedImages and not document.stylesSimplified)
    Swag.require(Utf8.contains(document.html, "data:image/png;base64,"))
    Swag.require(Utf8.contains(document.html, "data:image/jpeg;base64,"))
    Swag.require(not Utf8.contains(document.html, "[Image not shown]"))
}

// A ZIP with no document body is rejected as a damaged Word document.
#test
{
    var loadError: Swag.Error
    discard catch Docx.Document.load(scopeTestFixturePath("docx/damaged.docx")) into loadError
    Swag.require(loadError.value() is Errors.InvalidFormatError)
}

// The first section is readable, but the body ends inside a paragraph.
#test
{
    const Source = """
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>
          <w:p><w:r><w:t>First page</w:t></w:r></w:p>
          <w:sectPr><w:pgSz w:w="12240" w:h="15840"/></w:sectPr>
          <w:p><w:r><w:t>Incomplete paragraph
        """
    let entries: [1] StoredZipFile = [{name: "word/document.xml", bytes: cast([..] const u8, Source)}]
    let path = Gui.Testing.tempFilePath("scope-word-truncated-", ".docx")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, storedZipBytes(entries).toSlice())

    var loadError: Swag.Error
    discard catch Docx.Document.load(path) into loadError
    Swag.require(loadError.value() is Errors.InvalidFormatError)
}

// An object with several renditions in `mc:AlternateContent` is read once: the first choice whose extensions are
// read, else the fallback. An object that only unread extensions describe keeps one notice at its place.
#test
{
    const Source = """
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"
                    xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006"><w:body>
          <w:p><w:r><mc:AlternateContent>
            <mc:Choice Requires="aink"><w:drawing><wp:inline xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing"><wp:docPr id="1" name="Shape" descr="Shape with names"/></wp:inline></w:drawing></mc:Choice>
            <mc:Fallback><w:pict><v:rect xmlns:v="urn:schemas-microsoft-com:vml"/></w:pict></mc:Fallback>
          </mc:AlternateContent></w:r></w:p>
          <w:p><w:r><mc:AlternateContent>
            <mc:Choice Requires="w14"><w:t>Choice text</w:t></mc:Choice>
            <mc:Fallback><w:t>Fallback text</w:t></mc:Fallback>
          </mc:AlternateContent></w:r></w:p>
          <w:p><w:r><mc:AlternateContent>
            <mc:Choice Requires="aink"><w:t>Unread choice</w:t></mc:Choice>
            <mc:Fallback><w:t>Read fallback</w:t></mc:Fallback>
          </mc:AlternateContent></w:r></w:p>
          <w:p><w:r><mc:AlternateContent>
            <mc:Choice Requires="w14 aink"><w:t>Needs both</w:t></mc:Choice>
            <mc:Choice Requires="w15"><w:t>Second choice</w:t></mc:Choice>
            <mc:Fallback><w:t>Never read</w:t></mc:Fallback>
          </mc:AlternateContent><w:t> after</w:t></w:r></w:p>
          <w:p><w:r><mc:AlternateContent>
            <mc:Choice Requires="wpg"><w:drawing><wp:inline xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing"><wp:docPr id="2" name="Group"/></wp:inline></w:drawing></mc:Choice>
          </mc:AlternateContent></w:r></w:p>
          <w:sectPr/>
        </w:body></w:document>"""
    let entries: [1] StoredZipFile = [{name: "word/document.xml", bytes: cast([..] const u8, Source)}]
    let path = Gui.Testing.tempFilePath("scope-word-alternate-", ".docx")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, storedZipBytes(entries).toSlice())
    let document = expect Docx.Document.load(path)
    let html     = document.html.toString()

    // The first object is announced once, from its fallback, and the last one without any fallback.
    Swag.require(document.omittedImages == 2, html)
    Swag.require(Utf8.contains(html, "Choice text"), html)
    Swag.require(not Utf8.contains(html, "Fallback text"), html)
    Swag.require(Utf8.contains(html, "Read fallback"), html)
    Swag.require(not Utf8.contains(html, "Unread choice"), html)
    Swag.require(not Utf8.contains(html, "Needs both"), html)
    Swag.require(Utf8.contains(html, "Second choice"), html)
    Swag.require(not Utf8.contains(html, "Never read"), html)
    Swag.require(Utf8.contains(html, " after"), html)
}
