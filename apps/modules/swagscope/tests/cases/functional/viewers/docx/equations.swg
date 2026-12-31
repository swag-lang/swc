#global #[Swag.StrictSafety]
#global private

using Core, Gui, Gui.Testing, Viewers

// Writes a document around a body, and returns its path.
func equationFile(body: string, name = "body")->String
{
    let source = Format.toString("<w:document xmlns:w=\"w\" xmlns:m=\"m\"><w:body>%</w:body></w:document>", body)
    var entries: Array!{ZipFixtureEntry}
    entries.resize(1)
    entries[0].name = "word/document.xml"
    entries[0].plain.add(source)
    entries[0].packed = entries[0].plain
    let path = tempFilePath(Format.toString("scope-docx-equation-%-", name), ".docx")
    discard expect File.writeAllBytes(path, buildZipEntries(entries.toSlice()).toSlice())
    return path
}

func loadEquations(body: string)->Docx.Document
{
    let path = equationFile(body)
    defer discard catch File.delete(path)
    return expect Docx.Document.load(path)
}

// An element that holds other markup, with the attributes its name carries.
func wrap(name: string, parts: [..] const String)->String
{
    let space = Utf8.indexOf(name, ' '_rune)
    var result: String = Format.toString("<%>", name)
    for ref part in parts
    {
        result += deref part
    }

    result += Format.toString("</%>", space == Swag.U64.Max ? name : name[until space])
    return result
}

func letters(name, text: string)->String => wrap(name, [Format.toString("<m:r><m:t>%</m:t></m:r>", text)])

func value(name, text: string)->String => Format.toString("<% m:val=\"%\"/>", name, text)

func math(parts: [..] const String)->String => wrap("w:p", [wrap("m:oMath", parts)])

func fraction(upper, lower: string)->String => wrap("m:f", [letters("m:num", upper), letters("m:den", lower)])

// The formulas a document sets, one kind of structure a paragraph.
func samples()->String
{
    var body: String
    body += math([wrap("m:sSup", [letters("m:e", "x"), letters("m:sup", "2B")]), letters("m:box", "="), wrap("m:sSub", [letters("m:e", "x"), letters("m:sub", "3")]), String.from("<m:r><m:t>-1</m:t></m:r>")])
    body += math([fraction("NUMA", "DENA"), String.from("<m:r><m:t>+1</m:t></m:r>")])
    body += math([wrap("m:rad", [wrap("m:radPr", [value("m:degHide", "0")]), letters("m:deg", "3"), letters("m:e", "RADA")])])
    body += math([wrap("m:d", [wrap("m:dPr", [value("m:begChr", "["), value("m:endChr", "]")]),
                               wrap("m:e", [wrap("m:m", [wrap("m:mr", [letters("m:e", "MATA"), letters("m:e", "MATBB")]),
                                                         wrap("m:mr", [letters("m:e", "MATC"), letters("m:e", "MATD")])])])])])
    body += math([wrap("m:nary", [wrap("m:naryPr", [value("m:chr", "∑")]), letters("m:sub", "LOWA"), letters("m:sup", "UPPA"), letters("m:e", "SUMA")])])
    body += math([wrap("m:nary", [letters("m:sub", "LOWB"), letters("m:sup", "UPPB"), letters("m:e", "INTB")])])
    body += math([wrap("m:func", [wrap("m:fName", [wrap("m:limLow", [wrap("m:e", [String.from("<m:r><m:rPr><m:sty m:val=\"p\"/></m:rPr><m:t>lim</m:t></m:r>")]), letters("m:lim", "LIMA")])]), letters("m:e", "FUNA")])])
    body += math([wrap("m:acc", [wrap("m:accPr", [value("m:chr", "\u20D7")]), letters("m:e", "v")]),
                  wrap("m:acc", [letters("m:e", "a")]),
                  wrap("m:bar", [wrap("m:barPr", [value("m:pos", "top")]), letters("m:e", "w")]),
                  wrap("m:groupChr", [letters("m:e", "GRPA")])])
    body += math([wrap("m:d", [wrap("m:dPr", [value("m:begChr", "{"), value("m:endChr", "")]), wrap("m:e", [wrap("m:eqArr", [letters("m:e", "ROWA, &amp;x&gt;0"), letters("m:e", "ROWB, &amp;x≤0")])])])])
    body += math([wrap("m:sPre", [letters("m:sub", "a"), letters("m:sup", "b"), letters("m:e", "PREA")]),
                  wrap("m:borderBox", [letters("m:e", "BOXA")]),
                  wrap("m:sSubSup", [letters("m:e", "SSSA"), letters("m:sub", "i"), letters("m:sup", "n")])])
    body += wrap("w:p", [wrap("m:oMathPara", [wrap("m:oMathParaPr", [value("m:jc", "right")]), letters("m:oMath", "DISPLAYA")])])
    return body
}

// Each structure of a formula keeps its layout: parts stand above, below or beside each other, not in one line of text.
#test
{
    let document = loadEquations(samples())
    Swag.require(not document.equationsSimplified and not Utf8.contains(document.details(), Docx.texts().ui_EquationsSimplified))

    var host: HeadlessHost
    host.setup(1000, 1400)
    let view = HtmlView.createText(ref host.root, document.html)
    view.resize(1000, 1400)
    view.applyLayout()

    func box(view: *HtmlView, text: string)->Math.Rectangle
    {
        Swag.require(view.findText(text), text)
        var result: #returntype
        Swag.require(view.searchMatchRect(ref result), text)
        return result
    }

    let numerator   = box(view, "NUMA")
    let denominator = box(view, "DENA")
    Swag.require(numerator.vertCenter() + 12 < denominator.vertCenter() and Math.abs(numerator.horzCenter() - denominator.horzCenter()) < 3)

    Swag.require(denominator.bottom() < box(view, "RADA").bottom())

    let first  = box(view, "MATA")
    let second = box(view, "MATBB")
    let third  = box(view, "MATC")
    let fourth = box(view, "MATD")
    Swag.require(first.right() < second.x and
                 first.vertCenter() + 12 < third.vertCenter() and
                 Math.abs(second.horzCenter() - fourth.horzCenter()) < 3)

    let lower = box(view, "LOWA")
    let upper = box(view, "UPPA")
    let term  = box(view, "SUMA")
    Swag.require(upper.bottom() < lower.y and upper.right() < term.x + 1 and lower.right() < term.x + 1)

    let start = box(view, "LOWB")
    let end   = box(view, "UPPB")
    Swag.require(end.y < start.y and Math.abs(end.x - start.x) < 3 and end.right() < box(view, "INTB").x + 1)
    Swag.require(box(view, "LIMA").right() < box(view, "FUNA").x + 1)

    let rowA = box(view, "ROWA")
    let rowB = box(view, "ROWB")
    Swag.require(rowA.vertCenter() + 12 < rowB.vertCenter() and Math.abs(rowA.x - rowB.x) < 3)
    Swag.require(box(view, "DISPLAYA").right() > 900)
}

// A formula keeps its place in a table cell and its bounded text card, and an object this reader does not draw keeps
// its text and is announced.
#test
{
    let cell  = wrap("w:tbl", [wrap("w:tr", [wrap("w:tc", [math([fraction("CELLN", "CELLD")])])])])
    let table = loadEquations(cell)
    Swag.require(Utf8.contains(table.html, "border-bottom:1px solid") and
                 Utf8.contains(table.html, "CELLN</i>") and
                 Utf8.contains(table.html, "</td>"))

    let path = equationFile(math([fraction("CARDN", "CARDD")]), "card")
    defer discard catch File.delete(path)
    let card = expect Docx.loadPreviewHtml(path)
    Swag.require(Utf8.contains(card, "border-bottom:1px solid") and Utf8.contains(card, "CARDD"))

    let unknown = loadEquations(math([letters("m:future", "12"), String.from("<m:r><m:t>34</m:t></m:r>")]))
    Swag.require(unknown.equationsSimplified and Utf8.contains(unknown.html, "1234"))
    Swag.require(Utf8.contains(unknown.details(), Docx.texts().ui_EquationsSimplified))
}

// A revision around a formula or inside it is listed with its text, and the accepted reading leaves out what it deletes.
#test
{
    let document = loadEquations("""
        <w:p><w:r><w:t>Before </w:t></w:r>
        <w:ins w:id="1" w:author="Ann"><m:oMath><m:r><m:t>111</m:t></m:r></m:oMath></w:ins>
        <w:del w:id="2" w:author="Bob"><m:oMath><m:r><m:t>222</m:t></m:r></m:oMath></w:del>
        <m:oMath><m:f><m:num><m:r><m:t>333</m:t></m:r><w:del w:id="3" w:author="Bob"><m:r><m:t>444</m:t></m:r></w:del></m:num>
        <m:den><w:ins w:id="4" w:author="Ann"><m:r><m:t>555</m:t></m:r></w:ins></m:den></m:f></m:oMath></w:p>
        """)
    Swag.require(document.changes.count == 4)
    for text, index in ["111", "222", "444", "555"]
    {
        Swag.require(document.changes[index].text == text, text)
        Swag.require(Utf8.contains(document.html, text))
    }

    Swag.require(Utf8.contains(document.html, "text-decoration:line-through"))
    let accepted = document.acceptedHtml
    Swag.require(Utf8.contains(accepted, "111") and
                 Utf8.contains(accepted, "333") and
                 Utf8.contains(accepted, "555"))
    Swag.require(not Utf8.contains(accepted, "222") and not Utf8.contains(accepted, "444"))
}

// The notes, comments and page headers of a document keep the structure of their formulas.
#test
{
    const Fraction = "<w:p><m:oMath><m:f><m:num><m:r><m:t>12</m:t></m:r></m:num><m:den><m:r><m:t>34</m:t></m:r></m:den></m:f></m:oMath></w:p>"
    let footnote = expect Docx.FootnoteCatalog.parse(Format.toString("<w:footnotes><w:footnote w:id=\"1\">%</w:footnote></w:footnotes>", Fraction))
    let endnote  = expect Docx.EndnoteCatalog.parse(Format.toString("<w:endnotes><w:endnote w:id=\"1\">%</w:endnote></w:endnotes>", Fraction))
    let comment  = expect Docx.CommentCatalog.parse(Format.toString("<w:comments><w:comment w:id=\"1\" w:author=\"Ann\">%</w:comment></w:comments>", Fraction))
    let header   = expect Docx.HeaderFooterReader.parse(Format.toString("<w:hdr>%</w:hdr>", Fraction))
    for html in [footnote.lookup("1").html, endnote.lookup("1").html, comment.lookup("1").html, header.html]
    {
        let markup = html.toString()
        Swag.require(Utf8.contains(markup, "border-bottom:1px solid") and
                     Utf8.contains(markup, "12</span>") and
                     Utf8.contains(markup, "34</span>"),
                     markup)
    }
}

// A document saved by LibreOffice keeps its formulas on lines of their own height: none runs over the next one.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/equations/libreoffice-math.docx"))
    Swag.require(not document.equationsSimplified)

    var host: HeadlessHost
    host.setup(1000, 1400)
    let view = HtmlView.createText(ref host.root, document.html)
    view.resize(1000, 1400)
    view.applyLayout()

    var bottom = 0.0_f32
    for index in 1 to 12
    {
        var label: Math.Rectangle
        Swag.require(view.findText(Format.toString("Formula %:", index)))
        Swag.require(view.searchMatchRect(ref label))
        Swag.require(label.y >= bottom - 2)
        bottom = label.bottom()
    }

    // The quadratic formula stands over its denominator, and its line makes room for it.
    var last, denominator: Math.Rectangle
    Swag.require(view.searchMatchRect(ref last))
    Swag.require(view.findText("2a") and view.searchMatchRect(ref denominator))
    Swag.require(denominator.vertCenter() < last.y)
}

// A formula nested beyond what a page can show keeps its text and is announced.
#test
{
    var content = letters("m:e", "77")
    for _ in 40
    {
        content = wrap("m:e", [wrap("m:rad", [content])])
    }

    let document = loadEquations(math([content]))
    Swag.require(document.equationsSimplified and Utf8.contains(document.html, "77"))

    // Text that a damaged object holds outside its parts reads after it.
    let stray = loadEquations(math([wrap("m:f", [letters("m:num", "11"), String.from("<m:r><m:t>55</m:t></m:r>"), letters("m:den", "22")])]))
    Swag.require(stray.equationsSimplified and Utf8.contains(stray.html, "11") and Utf8.contains(stray.html, "55"))
}
