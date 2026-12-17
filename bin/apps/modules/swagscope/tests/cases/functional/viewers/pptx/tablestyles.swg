#global private

using Core, Viewers

// The header is independent of horizontal bands, which start on the first body row.
// The alternate band can inherit the whole-table fill. Direct paint still wins.
#test
{
    const Styles = """
        <a:tblStyleLst>
          <a:tblStyle styleId="lecture">
            <a:wholeTbl><a:tcStyle>
              <a:tcBdr><a:left><a:ln><a:solidFill><a:srgbClr val="00FF00"/></a:solidFill></a:ln></a:left></a:tcBdr>
              <a:fill><a:solidFill><a:schemeClr val="accent1"><a:tint val="20000"/></a:schemeClr></a:solidFill></a:fill>
            </a:tcStyle></a:wholeTbl>
            <a:band1H><a:tcStyle><a:fill><a:solidFill>
              <a:schemeClr val="accent1"><a:tint val="40000"/></a:schemeClr>
            </a:solidFill></a:fill></a:tcStyle></a:band1H>
            <a:band2H><a:tcStyle><a:tcBdr/></a:tcStyle></a:band2H>
            <a:firstRow><a:tcStyle><a:fill><a:solidFill>
              <a:schemeClr val="accent1"/>
            </a:solidFill></a:fill></a:tcStyle></a:firstRow>
          </a:tblStyle>
        </a:tblStyleLst>
        """
    const Table  = """
        <a:tbl>
          <a:tblPr firstRow="1" bandRow="1"><a:tableStyleId>lecture</a:tableStyleId></a:tblPr>
          <a:tblGrid><a:gridCol w="240000"/></a:tblGrid>
          <a:tr h="80000"><a:tc/></a:tr>
          <a:tr h="80000"><a:tc><a:txBody><a:p><a:r><a:t>First</a:t></a:r></a:p></a:txBody></a:tc></a:tr>
          <a:tr h="80000"><a:tc/></a:tr>
          <a:tr h="80000"><a:tc><a:tcPr><a:solidFill><a:srgbClr val="123456"/></a:solidFill></a:tcPr></a:tc></a:tr>
        </a:tbl>
        """
    var theme = Pptx.SlideTheme.defaults()
    theme.office.colors[4] = "30ACEC"
    let result     = expect Pptx.SlideTable.parse(Table, ref theme, 640, Styles)
    let header     = Utf8.indexOf(result.html, "background-color:#30ACEC;")
    let firstBand  = Utf8.indexOf(result.html, "background-color:#CDE3F8;")
    let secondBand = Utf8.indexOf(result.html, "background-color:#E8F1FB;")
    let direct     = Utf8.indexOf(result.html, "background-color:#123456;")
    Swag.require(header < firstBand and firstBand < secondBand and secondBand < direct and direct < Swag.U64.Max)

    // A border color never paints a cell.
    Swag.require(not Utf8.contains(result.html, "background-color:#00FF00"))
    Swag.require(Utf8.contains(result.plainText, "First"))
}

// Merge attributes belong to the `a:tc` element. A continuation cell draws nothing and a cell in a
// merged block keeps the grid: the table has five cells, not nine.
#test
{
    const Table = """
        <a:tbl>
          <a:tblGrid><a:gridCol w="240000"/><a:gridCol w="240000"/><a:gridCol w="240000"/></a:tblGrid>
          <a:tr h="80000">
            <a:tc gridSpan="2"><a:txBody><a:p><a:r><a:t>Wide</a:t></a:r></a:p></a:txBody></a:tc>
            <a:tc hMerge="1"><a:txBody><a:p/></a:txBody></a:tc>
            <a:tc rowSpan="2"><a:txBody><a:p><a:r><a:t>Tall</a:t></a:r></a:p></a:txBody></a:tc>
          </a:tr>
          <a:tr h="80000">
            <a:tc><a:txBody><a:p><a:r><a:t>A</a:t></a:r></a:p></a:txBody></a:tc>
            <a:tc><a:txBody><a:p><a:r><a:t>B</a:t></a:r></a:p></a:txBody></a:tc>
            <a:tc vMerge="1"><a:txBody><a:p/></a:txBody></a:tc>
          </a:tr>
        </a:tbl>
        """
    var theme  = Pptx.SlideTheme.defaults()
    let result = expect Pptx.SlideTable.parse(Table, ref theme, 640)
    Swag.require(not result.requiresSimplified)
    Swag.require(Utf8.contains(result.html, "colspan=\"2\""))
    Swag.require(Utf8.contains(result.html, "rowspan=\"2\""))
    let html  = result.html.toString()
    var cells = 0_u64
    var at    = 0_u64
    while true
    {
        let found = Utf8.indexOf(html[at to], "<td")
        if found == Swag.U64.Max
        {
            break
        }

        cells += 1
        at    += found + 3
    }

    Swag.require(cells == 4)
    Swag.require(Utf8.contains(result.plainText, "Wide\t\tTall"))
}

// Cell lines, insets and anchors come from the cell properties. A line's own fill never paints the cell.
#test
{
    const Table = """
        <a:tbl>
          <a:tblGrid><a:gridCol w="240000"/><a:gridCol w="240000"/></a:tblGrid>
          <a:tr h="80000">
            <a:tc><a:txBody><a:p><a:r><a:t>Lined</a:t></a:r></a:p></a:txBody>
              <a:tcPr marL="190500" marT="0" anchor="ctr">
                <a:lnR w="38100"><a:solidFill><a:srgbClr val="FF0000"/></a:solidFill><a:prstDash val="dash"/></a:lnR>
                <a:lnB w="0"><a:noFill/></a:lnB>
              </a:tcPr></a:tc>
            <a:tc><a:txBody><a:p><a:r><a:t>Plain</a:t></a:r></a:p></a:txBody>
              <a:tcPr anchor="b"><a:solidFill><a:srgbClr val="00FF00"/></a:solidFill></a:tcPr></a:tc>
          </a:tr>
        </a:tbl>
        """
    var theme  = Pptx.SlideTheme.defaults()
    let result = expect Pptx.SlideTable.parse(Table, ref theme, 640)
    Swag.require(Utf8.contains(result.html, "border-right:0.6250vw dashed #FF0000;"))
    Swag.require(Utf8.contains(result.html, "border-bottom:0;"))
    Swag.require(Utf8.contains(result.html, "vertical-align:middle;"))
    Swag.require(Utf8.contains(result.html, "vertical-align:bottom;"))
    Swag.require(Utf8.contains(result.html, "padding:0.0000vw 1.5000vw 0.7500vw 3.1250vw;"))
    Swag.require(Utf8.contains(result.html, "background-color:#00FF00;"))
    Swag.require(not Utf8.contains(result.html, "background-color:#FF0000;"))
}

// A style region replaces the whole table's paint: the last row and column win over the bands, and
// a column region wins over a row region, as in Impress. Vertical bands count from the first column.
#test
{
    const Styles = """
        <a:tblStyleLst>
          <a:tblStyle styleId="regions">
            <a:wholeTbl><a:tcStyle><a:tcBdr>
              <a:insideH><a:ln w="12700"><a:solidFill><a:srgbClr val="00FF00"/></a:solidFill></a:ln></a:insideH>
            </a:tcBdr><a:fill><a:solidFill><a:srgbClr val="F0F0F0"/></a:solidFill></a:fill></a:tcStyle></a:wholeTbl>
            <a:band1V><a:tcStyle><a:fill><a:solidFill><a:srgbClr val="111111"/></a:solidFill></a:fill></a:tcStyle></a:band1V>
            <a:lastCol><a:tcStyle><a:fill><a:solidFill><a:srgbClr val="222222"/></a:solidFill></a:fill></a:tcStyle></a:lastCol>
            <a:lastRow><a:tcStyle><a:tcBdr><a:top><a:ln w="38100"><a:solidFill><a:srgbClr val="0000FF"/></a:solidFill></a:ln></a:top></a:tcBdr>
              <a:fill><a:solidFill><a:srgbClr val="333333"/></a:solidFill></a:fill></a:tcStyle></a:lastRow>
          </a:tblStyle>
        </a:tblStyleLst>
        """
    const Table  = """
        <a:tbl>
          <a:tblPr lastRow="1" lastCol="1" bandCol="1"><a:tableStyleId>regions</a:tableStyleId></a:tblPr>
          <a:tblGrid><a:gridCol w="100000"/><a:gridCol w="100000"/><a:gridCol w="100000"/></a:tblGrid>
          <a:tr h="80000"><a:tc/><a:tc/><a:tc/></a:tr>
          <a:tr h="80000"><a:tc/><a:tc/><a:tc/></a:tr>
          <a:tr h="80000"><a:tc/><a:tc/><a:tc/></a:tr>
        </a:tbl>
        """
    var theme  = Pptx.SlideTheme.defaults()
    let result = expect Pptx.SlideTable.parse(Table, ref theme, 640, Styles)
    let band   = Utf8.indexOf(result.html, "background-color:#111111;")
    let last   = Utf8.indexOf(result.html, "background-color:#222222;")
    let bottom = Utf8.indexOf(result.html, "background-color:#333333;")
    let plain  = Utf8.indexOf(result.html, "background-color:#F0F0F0;")
    Swag.require(band < plain and plain < last and last < bottom and bottom < Swag.U64.Max)
    Swag.require(Utf8.contains(result.html, "border-bottom:1px solid #00FF00;"))
    Swag.require(Utf8.contains(result.html, "border-bottom:0.6250vw solid #0000FF;"))
}

// A table without a style list entry is a thin black grid, and a built-in Medium Style 2 asks for
// its accent regions on every edge of the table.
#test
{
    const Table = """
        <a:tbl>
          <a:tblGrid><a:gridCol w="240000"/></a:tblGrid>
          <a:tr h="80000"><a:tc><a:txBody><a:p><a:r><a:t>Only</a:t></a:r></a:p></a:txBody></a:tc></a:tr>
        </a:tbl>
        """
    var theme  = Pptx.SlideTheme.defaults()
    let result = expect Pptx.SlideTable.parse(Table, ref theme, 640)
    Swag.require(Utf8.contains(result.html, "border-left:1px solid #000000;"))
    Swag.require(Utf8.contains(result.html, "border-bottom:1px solid #000000;"))
}
