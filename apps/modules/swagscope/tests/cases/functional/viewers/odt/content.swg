#global #[Swag.StrictSafety]
#global private

using Core, Gui, Viewers

// A complete Gutenberg book survives an ODT round-trip as hundreds of readable paragraphs.
#test
{
    let document = expect Odt.Document.load(scopeTestFixturePath("odt/christmas-carol.odt"))
    Swag.require(document.paragraphs > 800 and document.paragraphs < 900)
    Swag.require(Utf8.contains(document.html, "Marley was dead") and document.images == 0)
    Swag.require(document.readingWidth > 790 and Utf8.contains(document.html, "padding:76px 76px 76px 76px"))
}

// A LibreOffice-authored package sets the reading width and body inset from its page style.
#test
{
    let document = expect Odt.Document.load(scopeTestFixturePath("odt/sample.odt"))
    Swag.require(document.readingWidth > 790 and document.readingWidth < 800)
    Swag.require(Utf8.contains(document.html, "padding:76px 76px 76px 76px;box-sizing:border-box;"))
}

// Saved fields, whitespace, bookmarks and nested lists retain their readable sequence.
#test
{
    let path = odtTestPackage("""<text:h text:outline-level="2">A heading</text:h><text:p><text:bookmark-start text:name="later"/>One<text:s text:c="2"/>two<text:tab/>three<text:line-break/><text:a xlink:href="#later">Back</text:a><text:a xlink:href="https://example.invalid">Outside</text:a><text:page-number>7</text:page-number></text:p><text:list><text:list-item><text:p>First</text:p><text:list><text:list-item><text:p>Nested</text:p></text:list-item></text:list></text:list-item></text:list>""")
    defer discard catch File.delete(path)
    let document = expect Odt.Document.load(path)
    Swag.require(document.paragraphs == 4)
    for text in ["<h2", "id=\"later\"", "href=\"#later\"", "&emsp;", "<br>", "Outside", "7", "Nested", "•"]
    {
        Swag.require(Utf8.contains(document.html, text), text)
    }

    Swag.require(Utf8.contains(document.html, "<a href=\"https://example.invalid\" rel=\"noopener noreferrer\">"))
}

// A link that is not a plain web or mail address keeps its text and loses its target.
#test
{
    let path = odtTestPackage("""<text:p><text:a xlink:href="javascript:alert(1)">Script</text:a> <text:a xlink:href="file:///etc/passwd">Local</text:a> <text:a xlink:href="../other.odt">Sibling</text:a></text:p>""")
    defer discard catch File.delete(path)
    let document = expect Odt.Document.load(path)
    Swag.require(Utf8.contains(document.html, "Script") and Utf8.contains(document.html, "Sibling"))
    Swag.require(not Utf8.contains(document.html, "href"), document.html)
}

// Revision records without a mark in the text, hidden sections and scripts stay out; notes and annotations leave a marker.
#test
{
    let path = odtTestPackage("""<text:tracked-changes><text:p>Deleted private wording</text:p></text:tracked-changes><text:section text:display="none"><text:p>Hidden private wording</text:p></text:section><office:scripts><text:p>Script wording</text:p></office:scripts><text:p>Before<office:annotation><text:p>Editor wording</text:p></office:annotation>After<text:note><text:note-body><text:p>Footnote body</text:p></text:note-body></text:note></text:p>""")
    defer discard catch File.delete(path)
    let document = expect Odt.Document.load(path)
    for hidden in ["Deleted private", "Hidden private", "Script wording"]
    {
        Swag.require(not Utf8.contains(document.html, hidden), hidden)
    }

    Swag.require(Utf8.contains(document.html, "Editor wording") and Utf8.contains(document.html, "Footnote body"))
    Swag.require(Utf8.contains(document.html, "href=\"#odt-comment-1\"><sup>[1]</sup></a>") and Utf8.contains(document.html, "href=\"#odt-footnote-1\"><sup>1</sup></a>"))
    Swag.require(Utf8.indexOf(document.html, "After") < Utf8.indexOf(document.html, "Footnote body"))
    Swag.require(Utf8.contains(document.html, "Before") and
                 Utf8.contains(document.html, "After") and
                 document.omitted == 0)
}

// Repeated Writer table cells and rows copy both their content and document statistics.
#test
{
    let path = odtTestPackage("""<table:table><table:table-row table:number-rows-repeated="2"><table:table-cell table:number-columns-repeated="2"><text:p>A repeated cell</text:p></table:table-cell></table:table-row></table:table><text:p>After the table</text:p>""")
    defer discard catch File.delete(path)
    let document = expect Odt.Document.load(path)
    Swag.require(document.tables == 1 and document.paragraphs == 5)
    Swag.require(Utf8.contains(document.html, "After the table"))
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    let panel  = assume cast(*Odt.Panel, window.currentView)
    Swag.require(panel.view != null)
}

// Writer merge origins own their rows and columns, including placeholders with hidden contents.
#test
{
    const Source = """

        <table:table>
        <table:table-row>
        <table:table-cell table:number-rows-spanned="2"><text:p>Vertical label</text:p></table:table-cell>
        <table:table-cell table:number-columns-spanned="2"><text:p>Heading across columns</text:p></table:table-cell>
        <table:covered-table-cell><text:p>Hidden horizontal content</text:p></table:covered-table-cell>
        </table:table-row>
        <table:table-row>
        <table:covered-table-cell><text:p>Hidden vertical content</text:p></table:covered-table-cell>
        <table:table-cell><text:p>First body cell</text:p></table:table-cell>
        <table:table-cell><text:p>Second body cell</text:p></table:table-cell>
        </table:table-row>
        </table:table><text:p>After the merged table</text:p>
        """
    let path = odtTestPackage(Source)
    defer discard catch File.delete(path)
    let document = expect Odt.Document.load(path)
    Swag.require(not document.simplified and document.paragraphs == 5 and document.tables == 1, document.html)
    Swag.require(Utf8.contains(document.html, "<td rowspan=\"2\" style=\"\">"), document.html)
    Swag.require(Utf8.contains(document.html, "<td colspan=\"2\" style=\"\">"), document.html)
    Swag.require(not Utf8.contains(document.html, "Hidden ") and Utf8.contains(document.html, "After the merged table"), document.html)
}

// Unsupported merge extents still leave readable cells and a layout notice.
#test
{
    const Source = """

        <table:table><table:table-row table:number-rows-repeated="2">
        <table:table-cell table:number-columns-spanned="257"><text:p>Oversized</text:p></table:table-cell>
        <table:table-cell table:number-rows-spanned="2"><text:p>Repeated merge</text:p></table:table-cell>
        </table:table-row></table:table>
        """
    let path = odtTestPackage(Source)
    defer discard catch File.delete(path)
    let document = expect Odt.Document.load(path)
    Swag.require(document.simplified and document.paragraphs == 4, document.html)
    Swag.require(not Utf8.contains(document.html, "colspan") and not Utf8.contains(document.html, "rowspan"), document.html)
}

// Unsupported pictures remain explicit and cannot read a URL or a path outside the package.
#test
{
    let path = odtTestPackage("""<text:p>Before<draw:frame><draw:image xlink:href="https://example.invalid/image.png"/></draw:frame><draw:image xlink:href="%2e%2e/image.png"/><draw:image xlink:href="file:///tmp/image.png"/>After</text:p>""")
    defer discard catch File.delete(path)
    let document = expect Odt.Document.load(path)
    Swag.require(document.images == 0 and document.omitted == 3)
    Swag.require(Utf8.contains(document.html, "Before") and Utf8.contains(document.html, "After"))
    Swag.require(not Utf8.contains(document.html, "<img"))
}

// Empty documents remain valid and their French details refresh without requiring a paragraph.
#test
{
    let path = odtTestPackage("")
    defer discard catch File.delete(path)
    let document = expect Odt.Document.load(path)
    Swag.require(document.paragraphs == 0)
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, path, true, 560, 400)
    defer discard catch host.app.setLanguage(ReferenceLanguage)
    expect host.app.setLanguage("fr")
    Swag.require(Odt.texts().ui_Name == "Document OpenDocument")
    let panel = assume cast(*Odt.Panel, window.currentView)
    Swag.require(panel.view != null)
}

// Wrong package identities, malformed XML and encrypted packages fail with a useful explanation.
#test
{
    let wrong     = odtTestPackage("<text:p>Body</text:p>", mime: "application/vnd.oasis.opendocument.spreadsheet")
    let broken    = odtTestPackage("<text:p>Unclosed")
    let encrypted = odtTestPackage("", manifest: "<manifest><encryption-data/></manifest>")
    defer discard catch File.delete(wrong)
    defer discard catch File.delete(broken)
    defer discard catch File.delete(encrypted)
    for path in [wrong, broken, encrypted]
    {
        var error: Swag.Error
        discard catch Odt.Document.load(path.toString()) into error
        Swag.require(error.value() is Errors.InvalidFormatError or error.value() is Errors.UnsupportedFormatError)
    }
}

// A dark authored page keeps otherwise automatic body text readable.
#test
{
    let path = odtTestPackage("<text:p>A dark page stays readable.</text:p>", styles: "<styles><page-layout-properties background-color='#000000'/></styles>")
    defer discard catch File.delete(path)
    let document = expect Odt.Document.load(path)
    Swag.require(Utf8.contains(document.html, "background-color:#000000;color:#FFFFFF"))
}

// A black highlight on a paragraph's text keeps automatic text readable and paints only behind
// the text, not behind an empty paragraph or the whole block.
#test
{
    let path = odtTestPackage("<text:p text:style-name=\"Mark\">Label</text:p><text:p text:style-name=\"Mark\"/>",
                              styles: "<styles><style name=\"Mark\" family=\"paragraph\"><text-properties background-color=\"#000000\"/></style></styles>")
    defer discard catch File.delete(path)
    let document = expect Odt.Document.load(path)
    let html     = document.html
    let first    = Utf8.indexOf(html, "background-color:#000000;")
    Swag.require(first != Swag.U64.Max and Utf8.indexOf(html, "background-color:#000000;", first + 1) == Swag.U64.Max, html)
    Swag.require(Utf8.indexOf(html, "<span style=\"", first - 80) != Swag.U64.Max)
    Swag.require(Utf8.contains(html, "color:#FFFFFF;"), html)
    Swag.require(Utf8.contains(html, "<br>"))
}

// A package-local formula can replace an unavailable vector preview without evaluating embedded content.
#test
{
    const Content  = """

        <document-content><body><text><p>Before
        <frame><object href="./Object 1"/><image href="ObjectReplacements/Object 1"/></frame>After
        <frame><object href="./Object 2"/></frame>
        <frame><object href="https://example.invalid/formula"/></frame>
        </p></text></body></document-content>

        """
    const Formula  = """

        <math xmlns="http://www.w3.org/1998/Math/MathML"><semantics>
        <msubsup><mi mathvariant="italic">SO</mi><mn>4</mn><mrow><mn>2</mn><mtext>-&lt;</mtext></mrow></msubsup>
        <annotation encoding="StarMath 5.0">Source annotation</annotation>
        </semantics></math>

        """
    const Fraction = """

        <math xmlns="http://www.w3.org/1998/Math/MathML"><mfrac><mn>1</mn><mn>2</mn></mfrac></math>

        """
    let names = ["mimetype", "content.xml", "Object 1/content.xml", "Object 2/content.xml", "ObjectReplacements/Object 1"]
    let texts = ["application/vnd.oasis.opendocument.text", Content, Formula, Fraction, "VCLMTF"]
    var entries: Array!{ZipFixtureEntry}
    for name, index in names
    {
        var entry: ZipFixtureEntry
        entry.name = name
        entry.plain.add(texts[index])
        entry.packed = entry.plain
        entries.add(#move entry)
    }

    let path = Testing.tempFilePath("scope-odt-math-", ".odt")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries.toSlice()).toSlice())
    let document = expect Odt.Document.load(path)
    let formula  = Utf8.indexOf(document.html, "<i>SO</i>")
    Swag.require(document.omitted == 1 and document.images == 0)
    Swag.require(Utf8.indexOf(document.html, "Before") < formula and formula < Utf8.indexOf(document.html, "After"))
    Swag.require(Utf8.contains(document.html, ">2-&lt;</span><span style=\"display:block\">4</span>"))
    Swag.require(Utf8.contains(document.html, "border-bottom:1px solid\">1</span><span style=\"display:block;padding:0 0.2em\">2</span>"))
    Swag.require(not Utf8.contains(document.html, "Source annotation"))
}

// Fractions, roots and matrices stack their parts and stay centered on the line that holds them.
#test
{
    const Content  = """

        <document-content><body><text><p>Rule
        <frame><object href="./Object 1"/></frame>
        <frame><object href="./Object 2"/></frame>
        <frame><object href="./Object 3"/></frame>Stop</p></text></body></document-content>

        """
    const Fraction = """

        <math xmlns="http://www.w3.org/1998/Math/MathML"><semantics><mfrac><mrow><mi>x</mi><mo>+</mo><mn>1</mn></mrow>
        <msqrt><mi>y</mi></msqrt></mfrac><annotation encoding="StarMath 5.0">x+1 over sqrt y</annotation></semantics></math>

        """
    const Matrix   = """

        <math xmlns="http://www.w3.org/1998/Math/MathML"><semantics><mrow><mo fence="true" stretchy="true">(</mo>
        <mrow><mtable><mtr><mtd><mn>1</mn></mtd><mtd><mn>2</mn></mtd></mtr><mtr><mtd><mn>3</mn></mtd><mtd><mn>4</mn></mtd></mtr></mtable></mrow>
        <mo fence="true" stretchy="true">)</mo></mrow></semantics></math>

        """
    const Root     = """

        <math xmlns="http://www.w3.org/1998/Math/MathML"><mroot><mi>a</mi><mn>3</mn></mroot></math>

        """
    let names = ["mimetype", "content.xml", "Object 1/content.xml", "Object 2/content.xml", "Object 3/content.xml"]
    let texts = ["application/vnd.oasis.opendocument.text", Content, Fraction, Matrix, Root]
    var entries: Array!{ZipFixtureEntry}
    for name, index in names
    {
        var entry: ZipFixtureEntry
        entry.name = name
        entry.plain.add(texts[index])
        entry.packed = entry.plain
        entries.add(#move entry)
    }

    let path = Testing.tempFilePath("scope-odt-math-layout-", ".odt")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries.toSlice()).toSlice())
    let document = expect Odt.Document.load(path)
    let html     = document.html
    Swag.require(document.omitted == 0)
    Swag.require(Utf8.contains(html, "display:inline-block;text-align:center;margin:0 0.1em"))
    Swag.require(Utf8.contains(html, "&radic;<span style=\"border-top:1px solid\">y</span>"))
    Swag.require(Utf8.contains(html, "vertical-align:middle"))
    Swag.require(Utf8.indexOf(html, "<span style=\"display:block;text-align:center;white-space:nowrap\">") != Swag.U64.Max)
    Swag.require(Utf8.contains(html, "font-size:2.6em"))
    Swag.require(Utf8.contains(html, ">3</span><span style=\"display:inline-block;min-width:1.4em"))
    Swag.require(Utf8.contains(html, "<sup style=\"font-size:60%\">3</sup>&radic;<span style=\"border-top:1px solid\">a</span>"))
    Swag.require(Utf8.indexOf(html, "Rule") < Utf8.indexOf(html, "Stop"))
}

// Column styles keep their saved widths, which stretch to the width of the table, and row styles keep
// their minimum height on the row's cells. Covered cells stay out of the reading flow.
#test
{
    let document = expect Odt.Document.load(scopeTestFixturePath("odt/table-columns.odt"))
    let html     = document.html
    Swag.require(document.tables == 2)
    Swag.require(Utf8.contains(html, "<colgroup><col style=\"width:56.693pt;\"></colgroup><colgroup><col style=\"width:170.079pt;\"></colgroup><colgroup><col style=\"width:113.386pt;\"></colgroup><thead><tr>"), html)
    Swag.require(Utf8.contains(html, "<colgroup><col style=\"width:33.333%;\"><col style=\"width:33.333%;\"><col style=\"width:33.333%;\"></colgroup><tr>"), html)
    Swag.require(Utf8.contains(html, "<td colspan=\"2\" style=\"padding:2.835pt;box-sizing:border-box;min-height:42.520pt;border-left:1px solid #000000;"), html)
    Swag.require(Utf8.contains(html, "<td rowspan=\"2\" "), html)
    Swag.require(not Utf8.contains(document.details(), "simplified"), document.details())
}
