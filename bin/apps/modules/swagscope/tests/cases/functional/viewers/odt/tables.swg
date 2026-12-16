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
        <table:table-row><table:table-cell><text:p>a</text:p></table:table-cell><table:table-cell><text:p>b</text:p></table:table-cell></table:table-row></table:table>"""
    const Styles = """
        <styles><style name="Wide" family="table-column"><table-column-properties column-width="1cm" rel-column-width="3*"/></style>
        <style name="Narrow" family="table-column"><table-column-properties column-width="9cm" rel-column-width="1*"/></style></styles>"""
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
        <table:table-row><table:table-cell><text:p>a</text:p></table:table-cell><table:table-cell><text:p>b</text:p></table:table-cell></table:table-row></table:table>"""
    const Styles = """
        <styles><style name="Shared" family="table-column"><table-column-properties column-width="1cm" rel-column-width="3*"/></style>
        <style name="Fixed" family="table-column"><table-column-properties column-width="9cm"/></style></styles>"""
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
        <table:table><table:table-row table:style-name="Optimal"><table:table-cell><text:p>a</text:p></table:table-cell></table:table-row></table:table>"""
    const Styles = """
        <styles><style name="Optimal" family="table-row"><table-row-properties row-height="1cm" use-optimal-row-height="true"/></style></styles>"""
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
    let first    = Utf8.indexOf(html, Widths)
    Swag.require(first != Swag.U64.Max and Utf8.indexOf(html, Widths, first + 1) != Swag.U64.Max)
}

// The Writer table layout is shown in the viewer: relative shares, a clipped row, a repeated
// header and wrapped columns.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("odt/table-layout.odt"), true, "viewer.odt.table-layout.paper", 960, 900)
}
