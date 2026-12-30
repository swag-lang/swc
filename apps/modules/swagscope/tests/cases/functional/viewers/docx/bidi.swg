#global #[Swag.StrictSafety]
#global private

using Core, Gui, Gui.Testing, Viewers

// A table with `w:bidiVisual` runs its stored columns from the right edge: every row is laid out reversed, with each
// cell keeping its width, span and merge, while the same table without it keeps the stored order.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/bidi-table.docx"))
    let html     = document.html.toString()
    Swag.require(document.tables == 3)

    func before(page, first, second: string)->bool
    {
        let one = Utf8.indexOf(page, first)
        let two = Utf8.indexOf(page, second)
        return one != Swag.U64.Max and two != Swag.U64.Max and one < two
    }

    // The first table: the note column, stored last, comes first, and the code column, stored first, comes last.
    Swag.require(before(html, "BDNOTE-A", "BDSRC-A") and before(html, "BDSRC-A", "BD01-01"), html)
    Swag.require(before(html, "BDNOTE-B", "BDSRC-B") and before(html, "BDSRC-B", "BD01-02"), html)

    // Each cell keeps its fill and its grid width: the 1500-twip code cell is 100 px wide before its padding. The
    // borders follow the cells: the outer left border of the code cell is now its right border.
    Swag.require(Utf8.contains(html, "border-right:1.3333px solid #000000;width:84.27px;"), html)
    Swag.require(Utf8.contains(html, "background-color:#D9E2F3;"), html)

    // The control table keeps its stored order.
    let control = html[Utf8.indexOf(html, "BDCAPTION2") to]
    Swag.require(before(control, "BD01-01", "BDSRC-A") and before(control, "BDSRC-A", "BDNOTE-A"), control)

    // A span and a vertical merge: the spanning cell is on the right, the merged cell is the rightmost column.
    Swag.require(before(html, "BDS-C", "BDSPAN"), html)
    Swag.require(before(html, "BDV-C1", "BDV-B1") and before(html, "BDV-B1", "BDVM"), html)
    Swag.require(before(html, "BDV-C2", "BDV-B2"), html)
    Swag.require(Utf8.contains(html, "rowspan=\"2\""), html)
}

// A right-to-left paragraph starts at its right edge: `left` and `right` name the start and end sides, and an indent
// from the start is a margin on the right.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/bidi-table.docx"))
    let html     = document.html.toString()

    func paragraphOf(html, text: string)->string
    {
        let at    = Utf8.indexOf(html, text)
        let start = Utf8.lastIndexOf(html[0 until at], "<p style=\"")
        return html[start until at]
    }

    Swag.require(Utf8.contains(paragraphOf(html, "BDPARA starts"), "text-align:right;"), paragraphOf(html, "BDPARA starts"))
    Swag.require(Utf8.contains(paragraphOf(html, "BDPARA2"), "text-align:left;"), paragraphOf(html, "BDPARA2"))
    Swag.require(Utf8.contains(paragraphOf(html, "BDPARA3"), "margin-right:36.00pt;"), paragraphOf(html, "BDPARA3"))
    Swag.require(not Utf8.contains(paragraphOf(html, "BDPARA3"), "margin-left"), paragraphOf(html, "BDPARA3"))
}
