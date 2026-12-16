#global private

using Core, Gui, Viewers

// Word grid spans, cell widths, and vertical alignment become HTML table-cell attributes.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/table-span.docx"))
    Swag.require(document.tables == 1)
    Swag.require(Utf8.contains(document.html, "<table><tr><td colspan=\"2\" style=\"width:288.00px;vertical-align:middle;\"><p>Spans two columns</p></td><td><p>Third column</p></td></tr>"), document.html)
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
    let html     = document.html
    Swag.require(not document.stylesSimplified and not document.tableMergesSimplified, html)
    Swag.require(Utf8.contains(html, "<table style=\"border-top:1.0000px solid;border-left:1.0000px solid #45B0E1;\">"), html)
    Swag.require(Utf8.contains(html, "<td rowspan=\"2\" colspan=\"2\" style=\"width:96.00px;background-color:#DAE9F7;\">"), html)
    Swag.require(Utf8.contains(html, "<td style=\"background-color:#CAEDFB;border-left:1.0000px solid #000000;\"><p><span style=\"font-weight:normal;font-style:normal;\">Inherited cell fill"), html)
    Swag.require(Utf8.contains(html, "<td style=\"border-top:1.0000px solid #A1D8E7;\"><p><span style=\"font-weight:normal;font-style:normal;\">Explicit edge suppression"), html)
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
    let html     = document.html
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
    let html     = document.html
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

    // The last-row region is not applied and the notice says so.
    Swag.require(document.stylesSimplified)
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
    let html     = document.html
    Swag.require(Utf8.contains(html, "<td style=\"min-height:53.53px;\">"), html)
    Swag.require(Utf8.contains(html, "<td style=\"border-top:1.0000px solid;min-height:38.00px;\">"), html)
    Swag.require(Utf8.contains(html, "<td style=\"border-top:1.0000px solid;min-height:18.00px;\">"), html)
    Swag.require(Utf8.contains(html, "<td style=\"border-top:1.0000px solid;\">"), html)
    Swag.require(not document.stylesSimplified)
}
