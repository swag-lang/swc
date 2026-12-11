#global if #command == Swag.CompilerCommand.Test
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
    Swag.require(not Utf8.contains(result.html, "#00FF00"))
    Swag.require(Utf8.contains(result.plainText, "First"))
}
