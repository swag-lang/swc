#global #[Swag.StrictSafety]
#global private

using Core, Gui, Viewers

// Relative column shares become percentages of the table, and they win over a conflicting
// absolute width, as in Writer.
#test
{
    let document = expect Odt.Document.load(scopeTestFixturePath("odt/table-layout.odt"))
    let html     = document.html
    Swag.require(Utf8.contains(html, "<colgroup><col style=\"width:16.666%;\"></colgroup><colgroup><col style=\"width:33.333%;\"></colgroup><colgroup><col style=\"width:50.001%;\"></colgroup>"))
    Swag.require(not Utf8.contains(document.details(), "simplified"), document.details())

    const Source = """

        <table:table><table:table-column table:style-name="Wide"/><table:table-column table:style-name="Narrow"/>
        <table:table-row><table:table-cell><text:p>a</text:p></table:table-cell><table:table-cell><text:p>b</text:p></table:table-cell></table:table-row></table:table>
        """
    const Styles = """

        <styles><style name="Wide" family="table-column"><table-column-properties column-width="1cm" rel-column-width="3*"/></style>
        <style name="Narrow" family="table-column"><table-column-properties column-width="9cm" rel-column-width="1*"/></style></styles>
        """
    let path = odtTestPackage(Source, styles: Styles)
    defer discard catch File.delete(path)
    let relative = expect Odt.Document.load(path)
    Swag.require(Utf8.contains(relative.html, "<col style=\"width:75.000%;\"></colgroup><colgroup><col style=\"width:25.000%;\">"), relative.html)
}

// A column without a share keeps the saved widths of all the others.
#test
{
    const Source = """

        <table:table><table:table-column table:style-name="Shared"/><table:table-column table:style-name="Fixed"/>
        <table:table-row><table:table-cell><text:p>a</text:p></table:table-cell><table:table-cell><text:p>b</text:p></table:table-cell></table:table-row></table:table>
        """
    const Styles = """

        <styles><style name="Shared" family="table-column"><table-column-properties column-width="1cm" rel-column-width="3*"/></style>
        <style name="Fixed" family="table-column"><table-column-properties column-width="9cm"/></style></styles>
        """
    let path = odtTestPackage(Source, styles: Styles)
    defer discard catch File.delete(path)
    let document = expect Odt.Document.load(path)
    Swag.require(Utf8.contains(document.html, "<col style=\"width:28.346pt;\"></colgroup><colgroup><col style=\"width:255.118pt;\">"), document.html)
}

// A fixed row height clips its cells, a minimum height grows with them, and an optimal row
// height only sets a minimum.
#test
{
    let document = expect Odt.Document.load(scopeTestFixturePath("odt/table-layout.odt"))
    let html     = document.html
    Swag.require(Utf8.contains(html, "box-sizing:border-box;height:25.512pt;overflow:hidden;"))
    Swag.require(Utf8.contains(html, "box-sizing:border-box;min-height:25.512pt;"))

    const Source = """

        <table:table><table:table-row table:style-name="Optimal"><table:table-cell><text:p>a</text:p></table:table-cell></table:table-row></table:table>
        """
    const Styles = """

        <styles><style name="Optimal" family="table-row"><table-row-properties row-height="1cm" use-optimal-row-height="true"/></style></styles>
        """
    let path = odtTestPackage(Source, styles: Styles)
    defer discard catch File.delete(path)
    let optimal = expect Odt.Document.load(path)
    Swag.require(Utf8.contains(optimal.html, "min-height:28.346pt;") and not Utf8.contains(optimal.html, "overflow:hidden"), optimal.html)
}

// Header rows keep their own group before the body rows, and column wrappers keep every column.
#test
{
    let document = expect Odt.Document.load(scopeTestFixturePath("odt/table-layout.odt"))
    let html     = document.html
    let head     = Utf8.indexOf(html, "<thead>")
    Swag.require(head != Swag.U64.Max and Utf8.indexOf(html, "</thead>") > head)
    Swag.require(Utf8.indexOf(html, "Item") > head and Utf8.indexOf(html, "Item") < Utf8.indexOf(html, "</thead>"))
    Swag.require(Utf8.indexOf(html, "Entry 1<") > Utf8.indexOf(html, "</thead>"))
    Swag.require(Utf8.indexOf(html, "<thead>", head + 1) == Swag.U64.Max)

    const Widths = "<colgroup><col style=\"width:56.693pt;\"></colgroup><colgroup><col style=\"width:113.386pt;\"></colgroup><colgroup><col style=\"width:170.079pt;\"></colgroup><tr>"
    let first = Utf8.indexOf(html, Widths)
    Swag.require(first != Swag.U64.Max and Utf8.indexOf(html, Widths, first + 1) != Swag.U64.Max)
}

// One table row of cells named `a`, `b`, `c` and `d`, which take the cell styles in order.
private func styledTable(table: string, styles: [..] const string)->String
{
    const Names = ["a", "b", "c", "d"]
    var result = Format.toString("""<table:table table:style-name="%"><table:table-row>""", table)
    for style, index in styles
    {
        result += Format.toString("""<table:table-cell table:style-name="%"><text:p>%</text:p></table:table-cell>""", style, Names[index])
    }

    result += "</table:table-row></table:table>"
    return result
}

// The markup of the cell that holds `text`, from its tag to the text.
private func cellMarkup(html: string, text: string)->string
{
    let end = Utf8.indexOf(html, Format.toString(">%<", text))
    Swag.require(end != Swag.U64.Max, html)
    var start = Utf8.indexOf(html, "<td")
    for
    {
        let next = Utf8.indexOf(html, "<td", start + 1)
        if next == Swag.U64.Max or next > end
        {
            return html[start until end]
        }

        start = next
    }
}

private const EdgeStyles = """

    <styles><style name="Plain" family="table"><table-properties width="8cm"/></style>
    <style name="Apart" family="table"><table-properties width="8cm" border-model="separating"/></style>
    <style name="Back" family="table"><table-properties width="8cm" writing-mode="rl-tb"/></style>
    <style name="Thin" family="table-cell"><table-cell-properties border="0.75pt solid #000000"/></style>
    <style name="Wide" family="table-cell"><table-cell-properties border="3pt solid #c00000"/></style>
    <style name="Twin" family="table-cell"><table-cell-properties border="3pt double-thin #0000c0"/></style>
    <style name="Bare" family="table-cell"><table-cell-properties border="none"/></style></styles>
    """

// Two cells share one line: the wider one, or the double one at equal widths.
#test
{
    let path = odtTestPackage(styledTable("Plain", ["Thin", "Wide", "Twin", "Bare"]).toString(), styles: EdgeStyles)
    defer discard catch File.delete(path)
    let document = expect Odt.Document.load(path)
    let html     = document.html.toString()
    Swag.require(not document.simplified)
    Swag.require(not Utf8.contains(cellMarkup(html, "a"), "border-right"), html)
    Swag.require(Utf8.contains(cellMarkup(html, "b"), "border-left:4px solid #c00000;"), html)
    Swag.require(not Utf8.contains(cellMarkup(html, "b"), "border-right"), html)
    Swag.require(Utf8.contains(cellMarkup(html, "c"), "border-left:4px double #0000c0;"), html)
    Swag.require(Utf8.contains(cellMarkup(html, "d"), "border-left:4px double #0000c0;"), html)
    Swag.require(not Utf8.contains(cellMarkup(html, "d"), "border-top"), html)
}

// Cells with borders of their own keep both lines.
#test
{
    let path = odtTestPackage(styledTable("Apart", ["Thin", "Wide"]).toString(), styles: EdgeStyles)
    defer discard catch File.delete(path)
    let document = expect Odt.Document.load(path)
    let html     = document.html.toString()
    Swag.require(Utf8.contains(cellMarkup(html, "a"), "border-right:1px solid #000000;"), html)
    Swag.require(Utf8.contains(cellMarkup(html, "b"), "border-left:4px solid #c00000;"), html)
}

// A table that reads from the right shows its first column last, with the starting edge of the cells on the right.
#test
{
    let path = odtTestPackage(styledTable("Back", ["Thin", "Wide"]).toString(), styles: EdgeStyles)
    defer discard catch File.delete(path)
    let document = expect Odt.Document.load(path)
    let html     = document.html.toString()
    Swag.require(Utf8.indexOf(html, ">b<") < Utf8.indexOf(html, ">a<"), html)
    Swag.require(Utf8.contains(cellMarkup(html, "b"), "border-right:4px solid #c00000;"), html)
    Swag.require(Utf8.contains(cellMarkup(html, "a"), "border-right:1px solid #000000;"), html)
}

// Neighbors that draw different lines along a merged cell each keep their part of the edge.
#test
{
    const Source = """

        <table:table><table:table-row>
        <table:table-cell table:style-name="Bare" table:number-rows-spanned="2"><text:p>tall</text:p></table:table-cell>
        <table:table-cell table:style-name="Wide"><text:p>one</text:p></table:table-cell></table:table-row>
        <table:table-row><table:covered-table-cell/>
        <table:table-cell table:style-name="Bare"><text:p>two</text:p></table:table-cell></table:table-row></table:table>
        """
    let path = odtTestPackage(Source, styles: EdgeStyles)
    defer discard catch File.delete(path)
    let document = expect Odt.Document.load(path)
    let html     = document.html.toString()
    Swag.require(Utf8.contains(cellMarkup(html, "one"), "border-left:4px solid #c00000;"), html)
    Swag.require(not Utf8.contains(cellMarkup(html, "two"), "border-left"), html)
    Swag.require(not Utf8.contains(cellMarkup(html, "tall"), "border"), html)
}

// Merged cells repeat along their row, and span more than 64 rows or columns.
#test
{
    const Source = """

        <table:table><table:table-row>
        <table:table-cell table:number-rows-spanned="101"><text:p>tall</text:p></table:table-cell>
        <table:table-cell table:number-columns-spanned="2" table:number-columns-repeated="50"><text:p>pair</text:p></table:table-cell></table:table-row>
        <table:table-row table:number-rows-repeated="100"><table:covered-table-cell/>
        <table:table-cell table:number-columns-spanned="100"><text:p>wide</text:p></table:table-cell></table:table-row></table:table>
        """
    let path = odtTestPackage(Source)
    defer discard catch File.delete(path)
    let document = expect Odt.Document.load(path)
    let html     = document.html.toString()
    Swag.require(not document.simplified and document.paragraphs == 151, document.details())
    Swag.require(Utf8.contains(html, "rowspan=\"101\"") and Utf8.contains(html, "colspan=\"100\""))
    var pairs = 0_u32
    var at    = Utf8.indexOf(html, ">pair<")
    while at != Swag.U64.Max
    {
        pairs += 1
        at    = Utf8.indexOf(html, ">pair<", at + 1)
    }

    Swag.require(pairs == 50)
}

// A cell that a sub-table splits leaves it all its room, and one line where both have a border.
#test
{
    const Source = """

        <table:table><table:table-row><table:table-cell table:style-name="Thin">
        <table:table table:is-sub-table="true"><table:table-row>
        <table:table-cell table:style-name="Thin"><text:p>one</text:p></table:table-cell>
        <table:table-cell table:style-name="Thin"><text:p>two</text:p></table:table-cell></table:table-row></table:table>
        </table:table-cell></table:table-row></table:table>
        """
    let path = odtTestPackage(Source, styles: EdgeStyles)
    defer discard catch File.delete(path)
    let document = expect Odt.Document.load(path)
    let html     = document.html.toString()
    Swag.require(document.tables == 2 and Utf8.contains(html, "margin:0;width:100%;"), html)
    Swag.require(Utf8.contains(html, "padding:0;border-left:1px"), html)
    Swag.require(not Utf8.contains(cellMarkup(html, "one"), "border"), html)
    Swag.require(Utf8.contains(cellMarkup(html, "two"), "border-left:1px"), html)
}

// Table tags that close in the wrong order leave an invalid document.
#test
{
    const Open = """<text:p>Before the table</text:p><table:table><table:table-row><table:table-cell><text:p>a</text:p>"""
    for ending in ["""<draw:frame><draw:text-box></table:table></draw:text-box></draw:frame></table:table-cell></table:table-row>""",
                   """<draw:frame><draw:text-box></table:table-cell></table:table-row></table:table></draw:text-box></draw:frame>""",
                   """</table:table></table:table-cell></table:table-row>""",
                   """</table:table-row></table:table-cell></table:table>""",
                   """<table:table></table:table-cell></table:table-row></table:table>"""]
    {
        var source: String = Open
        source += ending
        let path = odtTestPackage(source.toString())
        defer discard catch File.delete(path)
        var error: Swag.Error
        discard catch Odt.Document.load(path) into error
        Swag.require(error.value() is Errors.InvalidFormatError, ending)
    }

    // A cell needs a row, and a row needs a table.
    for body in ["<table:table><table:table-cell/></table:table>", "<table:table-row></table:table-row>"]
    {
        let path = odtTestPackage(body)
        defer discard catch File.delete(path)
        var error: Swag.Error
        discard catch Odt.Document.load(path) into error
        Swag.require(error.value() is Errors.InvalidFormatError, body)
    }
}

// Vertical alignment, turned text, nested tables, and the backgrounds of rows and columns, as Writer 24.2 saved them.
#test
{
    let path     = scopeTestFixturePath("odt/tables/complex.odt")
    let document = expect Odt.Document.load(path)
    let html     = document.html.toString()
    Swag.require(document.tables == 9 and not document.simplified, document.details())
    Swag.require(Utf8.contains(cellMarkup(html, "middle"), "vertical-align:middle;"))
    Swag.require(Utf8.contains(cellMarkup(html, "bottom"), "vertical-align:bottom;"))
    Swag.require(Utf8.contains(cellMarkup(html, "Upwards"), "rotate(-90deg)"))
    Swag.require(Utf8.contains(cellMarkup(html, "Down"), "rotate(90deg)"))
    Swag.require(Utf8.contains(cellMarkup(html, "shaded"), "background-color:#cfe2f3;"))

    // The column gives its style to the cells that name none.
    Swag.require(Utf8.contains(cellMarkup(html, "column"), "background-color:#ffd966;"))

    // The nested table comes between the paragraphs of its cell.
    let before = Utf8.indexOf(html, ">before<")
    let nested = Utf8.indexOf(html, "<table", before)
    Swag.require(nested < Utf8.indexOf(html, ">n1<") and Utf8.indexOf(html, ">n4<") < Utf8.indexOf(html, ">after<"))

    // The thumbnail stops inside a table, which keeps the cells read so far.
    let preview = expect Odt.loadPreview(path)
    Swag.require(Utf8.contains(cellMarkup(preview.html, "middle"), "vertical-align:middle;") and Utf8.endsWith(preview.html, "</table></body></html>"), preview.html)
}

// Merges, shared edges, turned text, nested tables and a table that reads from the right, on Encre.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("odt/tables/complex.odt"), false, "viewer.odt.complex-tables.encre", 720, 1100)
}

// The Writer table layout is shown in the viewer: relative shares, a clipped row, a repeated
// header and wrapped columns.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("odt/table-layout.odt"), true, "viewer.odt.table-layout.paper", 960, 900)
}
