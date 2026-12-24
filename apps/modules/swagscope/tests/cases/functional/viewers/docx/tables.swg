#global private

using Core, Gui, Viewers

// Word grid spans, cell widths, and vertical alignment become HTML table-cell attributes.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/table-span.docx"))
    Swag.require(document.tables == 1)
    Swag.require(Utf8.contains(document.html, "<table><tr><td colspan=\"2\" style=\"vertical-align:middle;width:273.60px;\"><p>Spans two columns</p></td><td><p>Third column</p></td></tr>"), document.html)
    Swag.require(Utf8.contains(document.html, "<tr><td><p>One</p></td><td><p>Two</p></td><td><p>Three</p></td></tr></table>"), document.html)
}

// Vertical restarts span their continuation row without rendering an extra continuation cell.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/table-merge.docx"))
    Swag.require(document.tables == 1)
    Swag.require(Utf8.contains(document.html, "<td rowspan=\"10\"><p>First vertical merge</p></td>"), document.html)
    Swag.require(Utf8.contains(document.html, "<td rowspan=\"10\"><p>Second vertical merge</p></td>"), document.html)
    Swag.require(Utf8.contains(document.html, "<td><p>Outer cell</p></td></tr><tr><td><p>Next row cell</p></td></tr>"), document.html)
    Swag.require(not Utf8.contains(document.details(), "some table cell merges simplified"))
}

// A vertical merge can continue across a horizontally spanned cell.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/table-merge-span.docx"))
    Swag.require(Utf8.contains(document.html, "<td rowspan=\"2\" colspan=\"2\"><p>Vertical merge across columns</p></td>"), document.html)
    Swag.require(Utf8.contains(document.html, "<td><p>Next row cell</p></td>"), document.html)
    Swag.require(not Utf8.contains(document.details(), "some table cell merges simplified"))
}

// Nested tables retain their content without reporting an unsupported merge.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/nested-table.docx"))
    Swag.require(document.tables == 2)
    Swag.require(Utf8.contains(document.html, "<table><tr><td><p>Outer cell</p><table><tr><td><p>Nested cell</p></td></tr></table></td></tr></table>"), document.html)
    Swag.require(not Utf8.contains(document.details(), "some table cell merges simplified"))
}

// Unmatched continuation cells remain visible and disclose the simplified merge.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/bad-table-merge.docx"))
    Swag.require(Utf8.contains(document.html, "<td><p>Unmatched merge</p></td>"), document.html)
    Swag.require(Utf8.contains(document.details(), "some table cell merges simplified"))
}

// Saved fills and the inherited solid grid preserve merged-cell geometry.
#test
{
    const Document = """
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>
          <w:tbl><w:tblPr><w:tblStyle w:val="Child"/><w:tblBorders><w:left w:val="single" w:sz="6" w:color="45B0E1"/></w:tblBorders></w:tblPr>
            <w:tr><w:tc><w:tcPr><w:tcW w:w="1440" w:type="dxa"/><w:gridSpan w:val="2"/><w:vMerge w:val="restart"/>
                <w:shd w:val="clear" w:fill="DAE9F7"/></w:tcPr><w:p><w:r><w:t>Spanned blue cell</w:t></w:r></w:p></w:tc>
              <w:tc><w:p><w:r><w:t>Inherited cell fill</w:t></w:r></w:p></w:tc></w:tr>
            <w:tr><w:tc><w:tcPr><w:gridSpan w:val="2"/><w:vMerge/></w:tcPr><w:p/></w:tc>
              <w:tc><w:tcPr><w:tcBorders><w:top w:val="single" w:sz="6" w:color="A1D8E7"/><w:left w:val="nil"/></w:tcBorders>
                <w:shd w:val="nil"/></w:tcPr><w:p><w:r><w:t>Explicit edge suppression</w:t></w:r></w:p></w:tc></w:tr>
          </w:tbl>
          <w:tbl><w:tr><w:tc><w:p><w:r><w:t>Separate plain table</w:t></w:r></w:p></w:tc></w:tr></w:tbl>
          <w:sectPr/>
        </w:body></w:document>"""
    const Styles   = """
        <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:style w:type="table" w:styleId="Base"><w:tblPr><w:tblBorders>
            <w:top w:val="single" w:sz="4" w:color="auto"/>
            <w:insideH w:val="single" w:sz="4" w:color="000000"/>
            <w:insideV w:val="single" w:sz="6" w:color="000000"/>
          </w:tblBorders></w:tblPr></w:style>
          <w:style w:type="table" w:styleId="Child"><w:basedOn w:val="Base"/>
            <w:tblPr><w:shd w:val="clear" w:fill="CAEDFB"/></w:tblPr></w:style>
        </w:styles>"""
    let entries: [2] StoredZipFile = [
        {name: "word/document.xml", bytes: cast([..] const u8, Document)},
        {name: "word/styles.xml",   bytes: cast([..] const u8, Styles)}]
    let path = Gui.Testing.tempFilePath("scope-word-table-paint-", ".docx")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, storedZipBytes(entries).toSlice())
    let document = expect Docx.Document.load(path)
    let html     = withoutCellWidths(document.html.toString())
    Swag.require(not document.stylesSimplified and not document.tableMergesSimplified, html)
    Swag.require(Utf8.contains(html, "<td rowspan=\"2\" colspan=\"2\" style=\"background-color:#DAE9F7;border-top:1.0000px solid;border-left:1.0000px solid #45B0E1;\">"), html)
    Swag.require(Utf8.contains(html, "<td style=\"background-color:#CAEDFB;border-top:1.0000px solid;border-left:1.0000px solid #000000;\"><p><span style=\"font-weight:normal;font-style:normal;\">Inherited cell fill"), html)
    Swag.require(Utf8.contains(html, "<td style=\"border-top:1.0000px solid #A1D8E7;border-left:1.0000px solid #000000;\"><p><span style=\"font-weight:normal;font-style:normal;\">Explicit edge suppression"), html)
    Swag.require(Utf8.contains(html, "<table><tr><td><p><span style=\"font-weight:normal;font-style:normal;\">Separate plain table"), html)
}

// Saved row qualifiers select horizontal band fills, including an explicit absence of one; direct cell paint and disabled bands win.
#test
{
    const Source = """
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>
          <w:tbl><w:tblPr><w:tblStyle w:val="Child"/><w:tblLook w:noHBand="0"/></w:tblPr>
            <w:tr><w:trPr><w:cnfStyle w:firstRow="1"/></w:trPr>
              <w:tc><w:p><w:r><w:t>Header</w:t></w:r></w:p></w:tc></w:tr>
            <w:tr><w:trPr><w:cnfStyle w:oddHBand="1"/><w:trPrChange><w:trPr><w:cnfStyle w:evenHBand="1"/></w:trPr></w:trPrChange></w:trPr>
              <w:tc><w:p><w:r><w:t>Odd</w:t></w:r></w:p></w:tc>
              <w:tc><w:tcPr><w:shd w:val="nil"/></w:tcPr><w:p><w:r><w:t>Direct no fill</w:t></w:r></w:p></w:tc></w:tr>
            <w:tr><w:trPr><w:cnfStyle w:val="000000010000"/></w:trPr>
              <w:tc><w:p><w:r><w:t>Even</w:t></w:r></w:p></w:tc></w:tr>
            <w:tr><w:trPr><w:cnfStyle w:val="000000000000"/></w:trPr><w:tc><w:p><w:r><w:t>Plain</w:t></w:r></w:p></w:tc></w:tr>
          </w:tbl>
          <w:tbl><w:tblPr><w:tblStyle w:val="Child"/><w:tblLook w:val="0200"/></w:tblPr>
            <w:tr><w:trPr><w:cnfStyle w:oddHBand="1"/></w:trPr>
              <w:tc><w:p><w:r><w:t>Disabled</w:t></w:r></w:p></w:tc></w:tr>
          </w:tbl>
        </w:body></w:document>"""
    const Styles = """
        <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:style w:type="table" w:styleId="Base"><w:tblStylePr w:type="band1Horz">
            <w:tcPr><w:shd w:val="clear" w:fill="C1E4F5" w:themeFill="accent1"/></w:tcPr>
          </w:tblStylePr></w:style>
          <w:style w:type="table" w:styleId="Child"><w:basedOn w:val="Base"/><w:tblStylePr w:type="band2Horz">
            <w:tcPr><w:shd w:val="clear" w:fill="F8ECC9"/></w:tcPr>
          </w:tblStylePr></w:style>
        </w:styles>"""
    let entries: [2] StoredZipFile = [
        {name: "word/document.xml", bytes: cast([..] const u8, Source)},
        {name: "word/styles.xml",   bytes: cast([..] const u8, Styles)}]
    let path = Gui.Testing.tempFilePath("scope-word-row-bands-", ".docx")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, storedZipBytes(entries).toSlice())
    let document = expect Docx.Document.load(path)
    let html     = withoutCellWidths(document.html.toString())
    Swag.require(Utf8.contains(html, "<td style=\"background-color:#C1E4F5;\"><p><span style=\"font-weight:normal;font-style:normal;\">Odd"), html)
    Swag.require(Utf8.contains(html, "<td style=\"background-color:#F8ECC9;\"><p><span style=\"font-weight:normal;font-style:normal;\">Even"), html)
    for label in ["Header", "Direct no fill", "Plain", "Disabled"]
    {
        let unpainted = Format.toString("<td><p><span style=\"font-weight:normal;font-style:normal;\">%", label)
        Swag.require(Utf8.contains(html, unpainted.toString()), html)
    }
}

// Rows without a qualifier take their conditional region from the table look. The header row
// and first column win over the bands, which count from the first row after the header.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/table-style-banding.docx"))
    let html     = withoutCellWidths(document.html.toString())
    let run      = "<p style=\"margin-bottom:0.00pt;\"><span style=\"font-size:11.0pt;font-family:'Liberation Sans';font-weight:normal;font-style:normal;\">"
    Swag.require(document.tables == 2)
    Swag.require(Utf8.contains(html, "<td style=\"background-color:#1F3864;color:#FFFFFF;\">"), html)
    Swag.require(Utf8.contains(html, "<b>R0C1</b>"), html)
    Swag.require(Utf8.contains(html, Format.toString("<td style=\"background-color:#C6E0B4;border-top:1.0000px solid #808080;\">%R1C0", run).toString()), html)
    Swag.require(Utf8.contains(html, Format.toString("<td style=\"background-color:#D9E2F3;border-top:1.0000px solid #808080;\">%R1C1", run).toString()), html)
    Swag.require(Utf8.contains(html, Format.toString("<td style=\"background-color:#F8CBAD;border-top:1.0000px solid #808080;\">%R2C1", run).toString()), html)
    Swag.require(Utf8.contains(html, Format.toString("<td style=\"background-color:#D9E2F3;border-top:1.0000px solid #808080;\">%R3C2", run).toString()), html)

    // Without header or first-column switches the first body row starts the first band.
    Swag.require(Utf8.contains(html, Format.toString("<td style=\"background-color:#D9E2F3;\">%R0C0", run).toString()), html)
    Swag.require(Utf8.contains(html, Format.toString("<td style=\"background-color:#F8CBAD;border-top:1.0000px solid #808080;\">%R1C0", run).toString()), html)

    // The last row takes its region fill and leaves the bands.
    Swag.require(Utf8.contains(html, "<td style=\"background-color:#FFE699;border-top:1.0000px solid #808080;\">"), html)
    Swag.require(Utf8.contains(html, "<b>R5C2</b>"), html)
    Swag.require(not document.stylesSimplified)
}

// The markup without the widths that the saved grid gives to cells, for the checks of their paint and heights.
private func withoutCellWidths(html: string)->String
{
    var result: String
    var at    = 0_u64
    var found = Utf8.indexOf(html, ";width:")
    while found < html.count
    {
        // The semicolon stays, and the declaration after it goes.
        result += html[at until found + 1]
        at     = Utf8.indexOf(html, ';'_rune, found + 1) + 1
        found  = Utf8.indexOf(html, ";width:", at)
    }

    result += html[at until html.count]
    return result
}

// The opening tag of the table cell that holds a label.
private func cellTag(html, label: string)->string
{
    // The closing tag keeps a colour such as C00000 from matching the label C00.
    let at = Utf8.indexOf(html, Format.toString("%</", label).toString())
    Swag.require(at < html.count, label)
    var start = at
    while start > 0 and not Utf8.startsWith(html[start until html.count], "<td")
    {
        start -= 1
    }

    return html[start until Utf8.indexOf(html, '>'_rune, start) + 1]
}

// A cell carries the fill of the region it sits in, or none.
private func requireFill(html, label, fill: string)
{
    let tag = cellTag(html, label)
    if fill.count
    {
        Swag.require(Utf8.contains(tag, Format.toString("background-color:#%;", fill).toString()), Format.toString("% %", label, tag).toString())
    }
    else
    {
        Swag.require(not Utf8.contains(tag, "background-color"), Format.toString("% %", label, tag).toString())
    }
}

// The last row, the last column and the corner regions of a table style follow the table look.
// Corners win over the header and footer rows, which win over the first and last columns, which win over the bands.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/table-style-regions.docx"))
    let html     = document.html.toString()
    Swag.require(document.tables == 13)
    Swag.require(not document.stylesSimplified, html)

    // A: every switch is on.
    requireFill(html, "A00", "FF99CC")
    requireFill(html, "A01", "F4B183")
    requireFill(html, "A02", "F4B183")
    requireFill(html, "A03", "66FFFF")
    requireFill(html, "A10", "9DC3E6")
    requireFill(html, "A11", "")
    requireFill(html, "A13", "FFE699")
    requireFill(html, "A23", "FFE699")
    requireFill(html, "A30", "FF9900")
    requireFill(html, "A31", "A9D18E")
    requireFill(html, "A32", "A9D18E")
    requireFill(html, "A33", "BFBFBF")

    // The text of a corner keeps the weight of its row and the colour of its column.
    Swag.require(Utf8.contains(html, "<b>A00</b>"), html)
    Swag.require(Utf8.contains(html, "<b>A33</b>"), html)
    Swag.require(not Utf8.contains(html, "<b>A11</b>"), html)
    Swag.require(Utf8.contains(html, "<span style=\"color:#C00000;font-style:normal;\"><b>A03</b>"), html)
    Swag.require(Utf8.contains(html, "<span style=\"color:#C00000;font-style:normal;\"><b>A33</b>"), html)

    // B: a corner needs both of its regions to be on.
    requireFill(html, "B00", "")
    requireFill(html, "B03", "FFE699")
    requireFill(html, "B30", "A9D18E")
    requireFill(html, "B33", "BFBFBF")

    // C and D: the header row is the first row, and a single cell is the corner.
    requireFill(html, "C00", "FF99CC")
    requireFill(html, "C01", "F4B183")
    requireFill(html, "C03", "66FFFF")
    requireFill(html, "D00", "FF99CC")

    // E: the last column is the last cell of each row, whatever its span.
    requireFill(html, "E03", "66FFFF")
    requireFill(html, "E12", "FFE699")
    requireFill(html, "E22", "FFE699")
    requireFill(html, "E30", "FF9900")
    requireFill(html, "E33", "BFBFBF")

    // F: a row qualifier does not enable a region that the look leaves off.
    requireFill(html, "F10", "")
    requireFill(html, "F11", "")

    // G: the last column alone.
    requireFill(html, "G00", "")
    requireFill(html, "G03", "FFE699")
    requireFill(html, "G33", "FFE699")

    // H: without corner regions the rows win over the columns.
    requireFill(html, "H00", "F4B183")
    requireFill(html, "H02", "F4B183")
    requireFill(html, "H10", "9DC3E6")
    requireFill(html, "H11", "")
    requireFill(html, "H12", "FFE699")
    requireFill(html, "H20", "A9D18E")
    requireFill(html, "H22", "A9D18E")

    // I and J: a single row is not a last row, but its first and last cells are columns.
    requireFill(html, "I00", "")
    requireFill(html, "I01", "")
    requireFill(html, "J00", "9DC3E6")
    requireFill(html, "J01", "")
    requireFill(html, "J02", "FFE699")

    // K to M: the last row and the last column leave the bands, which count from the header.
    requireFill(html, "K00", "")
    requireFill(html, "K10", "CCE0F5")
    requireFill(html, "K20", "")
    requireFill(html, "K30", "CCE0F5")
    requireFill(html, "K50", "")
    Swag.require(Utf8.contains(html, "<b>K50</b>"), html)
    requireFill(html, "L00", "CCE0F5")
    requireFill(html, "L20", "CCE0F5")
    requireFill(html, "L40", "")
    Swag.require(Utf8.contains(html, "<b>L40</b>"), html)
    requireFill(html, "M00", "F5CCE0")
    requireFill(html, "M01", "")
    requireFill(html, "M02", "F5CCE0")
    requireFill(html, "M04", "")
}

// Pattern shading blends its pattern colour into the fill at the pattern's coverage; stripes
// approximate half coverage and disclose it. Automatic text turns light on a dark result.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/table-shading-patterns.docx"))
    let html     = document.html
    Swag.require(Utf8.contains(html, "<td style=\"background-color:#FF0000;color:#FFFFFF;"), html)
    Swag.require(Utf8.contains(html, "<td style=\"background-color:#000000;color:#FFFFFF;"), html)
    Swag.require(Utf8.contains(html, "<td style=\"background-color:#FFBF00;"), html)
    Swag.require(Utf8.contains(html, "<td style=\"background-color:#BFBFBF;"), html)
    Swag.require(not Utf8.contains(html, "<td style=\"background-color:#BFBFBF;color:#FFFFFF;"), html)
    Swag.require(Utf8.contains(html, "<td style=\"background-color:#808080;color:#FFFFFF;"), html)
    Swag.require(Utf8.contains(html, "<td style=\"background-color:#FF8000;"), html)
    Swag.require(document.stylesSimplified)
}

// A row height is a minimum the content can exceed; a row whose rule is automatic keeps its content height.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/table-row-heights.docx"))
    let html     = withoutCellWidths(document.html.toString())
    Swag.require(Utf8.contains(html, "<td style=\"border-top:1.0000px solid;border-left:1.0000px solid;border-right:1.0000px solid;min-height:55.53px;\">"), html)
    Swag.require(Utf8.contains(html, "<td style=\"border-top:1.0000px solid;border-left:1.0000px solid;border-right:1.0000px solid;min-height:40.00px;\">"), html)
    Swag.require(Utf8.contains(html, "<td style=\"border-top:1.0000px solid;border-left:1.0000px solid;border-bottom:1.0000px solid;border-right:1.0000px solid;min-height:20.00px;\">"), html)
    Swag.require(Utf8.contains(html, "<td style=\"border-top:1.0000px solid;border-left:1.0000px solid;border-right:1.0000px solid;\">"), html)
    Swag.require(not document.stylesSimplified)
}

// A shared edge is painted once, by the cell that follows it. The wider of the two borders wins, the following
// cell wins a tie, a cell edge that is declared absent gives way, and a table edge competes as the border of a
// cell that declares none.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/table-shared-borders.docx"))
    let html     = document.html.toString()
    Swag.require(document.tables == 14)
    Swag.require(not document.stylesSimplified, html)

    // Pairs of the cell before the edge and the cell after it, and the edge that remains.
    const Left: [10] { before, after, edge: string } = [
        {"T1L",  "T1R",  "4.0000px solid #FF0000"},
        {"T2L",  "T2R",  "4.0000px solid #FF0000"},
        {"T3L",  "T3R",  "2.0000px solid #0000FF"},
        {"T4L",  "T4R",  "2.0000px solid #FF0000"},
        {"T5L",  "T5R",  "2.0000px solid #0000FF"},
        {"T6L",  "T6R",  "2.0000px solid #FF0000"},
        {"T7L",  "T7R",  "1.0000px solid #0000FF"},
        {"T8L",  "T8R",  "2.0000px solid #0000FF"},
        {"T9L",  "T9R",  "4.0000px solid #00AA00"},
        {"T10L", "T10R", "4.0000px solid #00AA00"}]
    for pair in Left
    {
        let after = cellTag(html, pair.after)
        Swag.require(Utf8.contains(after, Format.toString("border-left:%;", pair.edge).toString()), Format.toString("% %", pair.after, after).toString())
        Swag.require(not Utf8.contains(cellTag(html, pair.before), "border-right"), pair.before)
    }

    const Top: [4] { before, after, edge: string } = [
        {"T11U", "T11D", "4.0000px solid #FF0000"},
        {"T12U", "T12D", "4.0000px solid #FF0000"},
        {"T13U", "T13D", "2.0000px solid #0000FF"},
        {"T14U", "T14D", "4.0000px solid #00AA00"}]
    for pair in Top
    {
        let after = cellTag(html, pair.after)
        Swag.require(Utf8.contains(after, Format.toString("border-top:%;", pair.edge).toString()), Format.toString("% %", pair.after, after).toString())
        Swag.require(not Utf8.contains(cellTag(html, pair.before), "border-bottom"), pair.before)
    }
}

// A table is as wide as it says: its own width, else the columns Word saved for it. A cell's width is the
// width of its column, so the painted borders and the cell padding come out of its content, and the last
// column ends on the table's right edge. Writer's 108-twip padding is the default.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/table-widths.docx"))
    let html     = document.html.toString()
    Swag.require(document.tables == 8)
    Swag.require(Utf8.contains(html, "<table style=\"width:624.00px;\">"), html)
    Swag.require(Utf8.contains(html, "<table style=\"width:600.00px;max-width:100%;\">"), html)
    Swag.require(Utf8.contains(html, "<table style=\"width:50.00%;\">"), html)
    Swag.require(Utf8.contains(html, "<table style=\"width:400.00px;margin-left:48.00px;\">"), html)
    Swag.require(Utf8.contains(html, "<table style=\"width:133.33px;max-width:100%;\">"), html)
    Swag.require(Utf8.contains(html, "<table style=\"width:100.00%;\">"), html)
    Swag.require(Utf8.contains(html, "<table style=\"width:266.67px;\">"), html)

    // Each 3120-twip column is 208 pixels: the padding of 14.4 and the borders leave the content.
    Swag.require(Utf8.contains(cellTag(html, "W1A"), "width:192.27px;"), cellTag(html, "W1A"))
    Swag.require(Utf8.contains(cellTag(html, "W1B"), "width:192.27px;"), cellTag(html, "W1B"))
    Swag.require(Utf8.contains(cellTag(html, "W1C"), "width:190.93px;"), cellTag(html, "W1C"))
    Swag.require(Utf8.contains(cellTag(html, "W2C"), "width:249.60px;"), cellTag(html, "W2C"))
    Swag.require(Utf8.contains(cellTag(html, "W8A"), "width:117.60px;"), cellTag(html, "W8A"))

    // The columns of the 50 and 100 percent tables come from their saved grids, not from their percentage cells.
    Swag.require(Utf8.contains(cellTag(html, "W4A"), "width:140.27px;"), cellTag(html, "W4A"))
    Swag.require(Utf8.contains(cellTag(html, "W7A"), "width:296.27px;"), cellTag(html, "W7A"))
    Swag.require(not document.stylesSimplified)
}

// The outer edge of a table shows the border of the cell that touches it, else the table's; a double border beats
// a single one of any width, which beats a dashed or a dotted one; an edge declared absent shows the table's
// inside border that the cell before it inherits; and every one of these styles is drawn.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/table-border-precedence.docx"))
    let html     = document.html.toString()
    Swag.require(document.tables == 9)
    Swag.require(not document.stylesSimplified, html)

    // E1: the cell's thin blue top and left replace the table's thick red edges; the bottom and right stay the table's.
    let e1a = cellTag(html, "E1A")
    Swag.require(Utf8.contains(e1a, "border-top:1.0000px solid #0000FF;border-left:1.0000px solid #0000FF;border-bottom:4.0000px solid #FF0000;"), e1a)
    Swag.require(not Utf8.contains(e1a, "border-right"), e1a)
    let e1b = cellTag(html, "E1B")
    Swag.require(Utf8.contains(e1b, "border-top:4.0000px solid #FF0000;border-left:1.0000px solid #000000;border-bottom:4.0000px solid #FF0000;border-right:4.0000px solid #FF0000;"), e1b)

    Swag.require(Utf8.contains(cellTag(html, "E2R"), "border-left:3.0000px double #FF0000;"), cellTag(html, "E2R"))
    Swag.require(Utf8.contains(cellTag(html, "E3R"), "border-left:3.0000px double #FF0000;"), cellTag(html, "E3R"))
    Swag.require(Utf8.contains(cellTag(html, "E4R"), "border-left:1.0000px solid #0000FF;"), cellTag(html, "E4R"))
    Swag.require(Utf8.contains(cellTag(html, "E5R"), "border-left:1.0000px solid #0000FF;"), cellTag(html, "E5R"))
    Swag.require(Utf8.contains(cellTag(html, "E6A"), "border-top:2.0000px dashed #FF0000;"), cellTag(html, "E6A"))
    Swag.require(Utf8.contains(cellTag(html, "E6B"), "border-top:2.0000px dotted #FF0000;"), cellTag(html, "E6B"))

    // E7 and E8: a nil outer edge hides the table's; a nil inner edge shows what the cell before inherits.
    Swag.require(not Utf8.contains(cellTag(html, "E7L"), "border-left"), cellTag(html, "E7L"))
    Swag.require(Utf8.contains(cellTag(html, "E7R"), "border-left:4.0000px solid #00AA00;"), cellTag(html, "E7R"))
    Swag.require(Utf8.contains(cellTag(html, "E8R"), "border-left:4.0000px solid #00AA00;"), cellTag(html, "E8R"))
    Swag.require(not Utf8.contains(cellTag(html, "E8R"), "border-right"), cellTag(html, "E8R"))

    // E9: a cell before a vertically merged cell paints only an edge it declares, and the merged cell shows no
    // inside border that nothing declares.
    Swag.require(Utf8.contains(cellTag(html, "E9A2"), "border-right:2.0000px solid #FF0000;"), cellTag(html, "E9A2"))
    Swag.require(Utf8.contains(cellTag(html, "E9B"), "border-left:2.0000px solid #FF0000;"), cellTag(html, "E9B"))
}

// The left edge of a vertically merged cell shows only a border that one of the two cells declares, and the cell after
// a merged one meets the merged cell's right edge on every row the merge spans.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/table-merge-edges.docx"))
    let html     = document.html.toString()
    Swag.require(document.tables == 5)
    for label in ["M1B", "M2B", "M3B", "M4B"]
    {
        Swag.require(not Utf8.contains(cellTag(html, label), "border-left"), cellTag(html, label))
    }

    Swag.require(Utf8.contains(cellTag(html, "M5C1"), "border-left:4.0000px solid #0000FF;"), cellTag(html, "M5C1"))
    Swag.require(Utf8.contains(cellTag(html, "M5C2"), "border-left:4.0000px solid #0000FF;"), cellTag(html, "M5C2"))
}

// A row height that Word stores in fractional twips, as the 18F team charter does for 41.62 points, is a minimum too.
#test
{
    const Source = """
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>
          <w:tbl><w:tr><w:trPr><w:trHeight w:val="832.3828125" w:hRule="atLeast"/></w:trPr>
            <w:tc><w:p><w:r><w:t>Tall</w:t></w:r></w:p></w:tc></w:tr></w:tbl>
        </w:body></w:document>"""
    let entries: [1] StoredZipFile = [{name: "word/document.xml", bytes: cast([..] const u8, Source)}]
    let path = Gui.Testing.tempFilePath("scope-word-fractional-row-", ".docx")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, storedZipBytes(entries).toSlice())
    let document = expect Docx.Document.load(path)
    Swag.require(Utf8.contains(document.html, "min-height:55.47px;"), document.html)
}

// A cell is padded by the margin it declares, else its table's or its table style's, else Writer's 108 twips left and
// right and nothing above and below; the document stylesheet carries that default and a cell writes any other padding.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/table-padding.docx"))
    let html     = document.html.toString()
    Swag.require(document.tables == 6)
    Swag.require(Utf8.contains(html, "td{padding:0 7.2px}"), html)
    Swag.require(not Utf8.contains(cellTag(html, "P1A"), "padding"), cellTag(html, "P1A"))
    Swag.require(Utf8.contains(cellTag(html, "P1A"), "width:296.27px;"), cellTag(html, "P1A"))
    Swag.require(Utf8.contains(cellTag(html, "P2A"), "padding:8.00px 24.00px 8.00px 24.00px;width:262.67px;"), cellTag(html, "P2A"))

    // A cell margin replaces the table's side by side; a side it leaves out keeps the table's. P3A takes the top margin
    // of P3B, the largest of its row.
    Swag.require(Utf8.contains(cellTag(html, "P3A"), "padding:13.33px 24.00px 0.00px 24.00px;"), cellTag(html, "P3A"))
    Swag.require(Utf8.contains(cellTag(html, "P3B"), "padding:13.33px 48.00px 0.00px 0.00px;"), cellTag(html, "P3B"))

    // A table style supplies the margins of the tables that use it.
    Swag.require(Utf8.contains(cellTag(html, "P4A"), "padding:4.00px 16.00px 4.00px 16.00px;"), cellTag(html, "P4A"))
    Swag.require(Utf8.contains(cellTag(html, "P4B"), "padding:4.00px 16.00px 13.33px 16.00px;"), cellTag(html, "P4B"))
    Swag.require(Utf8.contains(cellTag(html, "P5A"), "padding:0.00px 0.00px 0.00px 0.00px;width:310.67px;"), cellTag(html, "P5A"))
    Swag.require(Utf8.contains(cellTag(html, "P6B"), "padding:0.00px 24.00px 0.00px 24.00px;"), cellTag(html, "P6B"))
    Swag.require(not document.stylesSimplified, html)
}

// Writer lays a table out on its saved grid, whatever the cells prefer: a percentage or a dxa `w:tcW` that disagrees
// with the grid, a fixed or an autofit layout, and a grid that differs from the table width, which scales it. Cells
// that the grid does not cover keep their own widths, and a percentage needs a table with a width in pixels.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/table-width-gaps.docx"))
    let html     = document.html.toString()
    Swag.require(document.tables == 13)

    // G1 and G2: percentage cells give way to the equal grid columns of 208 and 312 pixels.
    Swag.require(Utf8.contains(cellTag(html, "G1A"), "width:192.27px;"), cellTag(html, "G1A"))
    Swag.require(Utf8.contains(cellTag(html, "G1C"), "width:190.93px;"), cellTag(html, "G1C"))
    Swag.require(Utf8.contains(cellTag(html, "G2A"), "width:296.27px;"), cellTag(html, "G2A"))

    // G3 and G4: a fixed layout takes the grid, not the cells.
    Swag.require(Utf8.contains(cellTag(html, "G3A"), "width:296.27px;"), cellTag(html, "G3A"))
    Swag.require(Utf8.contains(cellTag(html, "G4A"), "width:184.27px;"), cellTag(html, "G4A"))

    // G5 and G6: auto cells take their grid columns, not their content.
    Swag.require(Utf8.contains(cellTag(html, "G5A"), "width:296.27px;"), cellTag(html, "G5A"))
    Swag.require(Utf8.contains(cellTag(html, "G6A"), "width:184.27px;"), cellTag(html, "G6A"))

    // G7: a 6000-twip grid fits the 9360-twip table.
    Swag.require(Utf8.contains(cellTag(html, "G7A"), "width:296.27px;"), cellTag(html, "G7A"))

    // G8: a grid of 2000 and 7360 twips keeps its proportions, which auto cells do not state.
    Swag.require(Utf8.contains(cellTag(html, "G8A"), "width:117.60px;"), cellTag(html, "G8A"))

    // G11: without a grid the cells state the widths.
    Swag.require(Utf8.contains(cellTag(html, "G11A"), "width:50.93px;"), cellTag(html, "G11A"))
    Swag.require(Utf8.contains(cellTag(html, "G11B"), "width:316.27px;"), cellTag(html, "G11B"))

    // G12 and G13: dxa cells that disagree with the grid give way to it.
    Swag.require(Utf8.contains(cellTag(html, "G12A"), "width:296.27px;"), cellTag(html, "G12A"))
    Swag.require(Utf8.contains(cellTag(html, "G13A"), "width:296.27px;"), cellTag(html, "G13A"))

    // G9 and G10: without a grid Writer shares the width equally, whatever the percentages say: half of the text width
    // for a 50 percent table, all of it for a table without a width.
    Swag.require(Utf8.contains(cellTag(html, "G9A"), "width:140.27px;"), cellTag(html, "G9A"))
    Swag.require(Utf8.contains(cellTag(html, "G9B"), "width:138.93px;"), cellTag(html, "G9B"))
    Swag.require(Utf8.contains(cellTag(html, "G10A"), "width:296.27px;"), cellTag(html, "G10A"))
    Swag.require(Utf8.contains(cellTag(html, "G10B"), "width:294.93px;"), cellTag(html, "G10B"))
    Swag.require(not document.stylesSimplified)
}

// Writer raises every cell of a row to the largest top margin that one of its cells declares, so the texts of the row
// start at the same height; the next row keeps the table's margin. Cell margins and table indents leave an autofit
// table where its indent puts it.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/table-margins.docx"))
    let html     = document.html.toString()
    Swag.require(document.tables == 11)
    for label in ["M10A", "M10B", "M10C"]
    {
        Swag.require(Utf8.contains(cellTag(html, label), "padding:20.00px 7.20px 0.00px 7.20px;"), cellTag(html, label))
    }

    for label in ["M10D", "M10E", "M10F", "M1A", "M9A"]
    {
        Swag.require(not Utf8.contains(cellTag(html, label), "padding"), cellTag(html, label))
    }

    // The margin of a single cell raises that cell's whole row and a margin left out keeps the table's.
    Swag.require(Utf8.contains(cellTag(html, "M11A"), "padding:20.00px 7.20px 13.33px 7.20px;"), cellTag(html, "M11A"))
    Swag.require(Utf8.contains(cellTag(html, "M11B"), "padding:20.00px 7.20px 0.00px 7.20px;"), cellTag(html, "M11B"))
    Swag.require(Utf8.contains(cellTag(html, "M5A"), "padding:0.00px 6.67px 0.00px 20.00px;"), cellTag(html, "M5A"))
    Swag.require(Utf8.contains(cellTag(html, "M6A"), "padding:0.00px 7.20px 0.00px 16.67px;"), cellTag(html, "M6A"))
}
