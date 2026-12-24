#global private

using Core, Viewers

// Saved scales and traffic lights use cached values, including values hidden by filtering.
#test
{
    let source = """
                 <worksheet><sheetData>
                   <row r='1'><c r='A1'><v>0</v></c><c r='B1'><v>-1</v></c></row>
                   <row r='2' hidden='1'><c r='A2'><v>50</v></c><c r='B2'><v>899999</v></c></row>
                   <row r='3'><c r='A3'><v>100</v></c><c r='B3'><v>900000</v></c></row>
                 </sheetData>
                 <conditionalFormatting sqref='A1:A3'>
                   <cfRule type='colorScale' priority='3'><colorScale>
                     <cfvo type='min'/><cfvo type='percentile' val='50'/><cfvo type='max'/>
                     <color rgb='FFC00000'/><color rgb='FFFFFF00'/><color rgb='FF0070C0'/>
                   </colorScale></cfRule>
                 </conditionalFormatting>
                 <conditionalFormatting sqref='B1:B3'>
                   <cfRule type='iconSet' priority='2'><iconSet showValue='0'>
                     <cfvo type='percent' val='0'/><cfvo type='num' val='0' gte='0'/><cfvo type='num' val='900000' gte='0'/>
                   </iconSet></cfRule>
                   <cfRule type='cellIs' priority='1' stopIfTrue='1' operator='greaterThanOrEqual'>
                     <formula>900000</formula>
                   </cfRule>
                 </conditionalFormatting></worksheet>
                 """
    let path   = formattedWorkbookVariant("xl/worksheets/one.xml", "", source, replacePart: true)
    defer discard catch File.delete(path)
    let book  = expect Xlsx.Workbook.load(path)
    let sheet = ref book.sheets[0]
    Swag.require(sheet.conditionalVisual({0, 0}, 0).fill == 0xFFC00000)
    Swag.require(sheet.conditionalVisual({1, 0}, 50).fill == 0xFFFFFF00)
    Swag.require(sheet.conditionalVisual({2, 0}, 100).fill == 0xFF0070C0)
    let red   = sheet.conditionalVisual({0, 1}, -1)
    let amber = sheet.conditionalVisual({1, 1}, 899999)
    Swag.require(red.iconSet == .TrafficLights and red.iconIndex == 0)
    Swag.require(amber.iconSet == .TrafficLights and amber.iconIndex == 1 and not amber.showValue)
    Swag.require(sheet.conditionalVisual({2, 1}, 900000).iconSet == .None)
    Swag.require(sheet.conditionalVisual({2, 1}, 900000).showValue)
}

// These are the authored icon families and thresholds in Quarters and Bike rating.
#test
{
    let source = """
                 <worksheet><sheetData>
                   <row r='4'><c r='D4'><v>33</v></c><c r='E4'><v>1</v></c><c r='F4'><v>5</v></c></row>
                   <row r='5'><c r='D5'><v>45</v></c><c r='E5'><v>5</v></c><c r='F5'><v>2</v></c></row>
                 </sheetData>
                 <conditionalFormatting sqref='D4:D8'><cfRule type='iconSet' priority='1'><iconSet iconSet='3Symbols2' showValue='0'>
                   <cfvo type='percent' val='0'/><cfvo type='num' val='45'/><cfvo type='num' val='50'/>
                 </iconSet></cfRule></conditionalFormatting>
                 <conditionalFormatting sqref='E4:E8'><cfRule type='iconSet' priority='2'><iconSet iconSet='3Arrows' showValue='0'>
                   <cfvo type='percent' val='0'/><cfvo type='num' val='0'/><cfvo type='num' val='5'/>
                 </iconSet></cfRule></conditionalFormatting>
                 <conditionalFormatting sqref='F4:F8'><cfRule type='iconSet' priority='3'><iconSet iconSet='5Quarters' reverse='1'>
                   <cfvo type='percent' val='0'/><cfvo type='num' val='2'/><cfvo type='num' val='3'/><cfvo type='num' val='4'/><cfvo type='num' val='5'/>
                 </iconSet></cfRule></conditionalFormatting>
                 </worksheet>
                 """
    let path   = formattedWorkbookVariant("xl/worksheets/one.xml", "", source, replacePart: true)
    defer discard catch File.delete(path)
    let book  = expect Xlsx.Workbook.load(path)
    let sheet = ref book.sheets[0]

    let symbol = sheet.conditionalVisual({4, 3}, 45)
    let arrow  = sheet.conditionalVisual({4, 4}, 5)
    Swag.require(symbol.iconSet == .Symbols and symbol.iconIndex == 1 and not symbol.showValue)
    Swag.require(arrow.iconSet == .Arrows and arrow.iconIndex == 2 and not arrow.showValue)
    for index in 5
    {
        let quarter = sheet.conditionalVisual({3, 5}, cast(f64, index + 1))
        Swag.require(quarter.iconSet == .Quarters and quarter.iconIndex == 4 - index and quarter.showValue)
    }
}

// Differential formats are resolved against cached values and the original range anchor.
#test
{
    let source = """
                 <worksheet><sheetData>
                   <row r='4'><c r='A4' t='inlineStr'><is><t>North</t></is></c><c r='B4'><v>20</v></c>
                     <c r='C4'><v>31</v></c><c r='F4'><f>SUM(B4:E4)</f><v>100</v></c><c r='H4' t='b'><f>NOT(FALSE)</f><v>1</v></c></row>
                   <row r='5'><c r='A5' t='inlineStr'><is><t>South</t></is></c><c r='B5'><v>50</v></c>
                     <c r='C5'><v>35</v></c><c r='F5'><v>200</v></c><c r='H5' t='b'><v>0</v></c></row>
                   <row r='6'><c r='A6' t='inlineStr'><is><t>Mixed grain</t></is></c><c r='B6'><v>42</v></c><c r='C6'><v>192</v></c><c r='D6'><v>10</v></c><c r='E6'><v>10</v></c>
                     <c r='G6' t='inlineStr'><is><t>GrAiN</t></is></c></row>
                   <row r='7'><c r='A7' t='inlineStr'><is><t>Produce</t></is></c><c r='B7' t='inlineStr'><is><t>42</t></is></c><c r='C7'><v>351</v></c><c r='D7'><v>20</v></c><c r='E7'><v>20</v></c><c r='G7'><v>200</v></c></row>
                   <row r='8'><c r='A8' t='inlineStr'><is><t>Grain</t></is></c><c r='B8'><v>42</v></c><c r='D8'><v>30</v></c><c r='E8'><v>30</v></c><c r='G8' t='inlineStr'><is><t>grain</t></is></c></row>
                   <row r='9'><c r='A9'><v>46370</v></c><c r='B9'><v>46370</v></c><c r='C9'><v>46401</v></c></row>
                   <row r='10'><c r='A10'><v>39426</v></c><c r='B10' t='inlineStr'><is><t>Grain</t></is></c>
                     <c r='C10' t='inlineStr'><is><t>Finland</t></is></c><c r='D10'><v>470</v></c></row>
                   <row r='11'><c r='A11'><v>39426</v></c><c r='B11' t='inlineStr'><is><t>Produce</t></is></c>
                     <c r='C11' t='inlineStr'><is><t>Finland</t></is></c><c r='D11'><v>470</v></c></row>
                   <row r='12'><c r='A12'><v>39396</v></c><c r='B12' t='inlineStr'><is><t>Grain</t></is></c>
                     <c r='C12' t='inlineStr'><is><t>Finland</t></is></c><c r='D12'><v>470</v></c></row>
                   <row r='13'><c r='A13'><v>39426</v></c><c r='B13' t='inlineStr'><is><t>Grain</t></is></c>
                     <c r='C13' t='inlineStr'><is><t>Finland</t></is></c><c r='D13'><v>500</v></c></row>
                 </sheetData>
                 <conditionalFormatting sqref='C10:C13'><cfRule type='expression' dxfId='0' priority='1'>
                   <formula>AND(C10=C10,B10=&quot;Grain&quot;,MONTH(A10)=MONTH(TODAY()),D10&lt;500)</formula>
                 </cfRule></conditionalFormatting>
                 <conditionalFormatting sqref='A9'><cfRule type='timePeriod' timePeriod='thisMonth' dxfId='0' priority='1'/></conditionalFormatting>
                 <conditionalFormatting sqref='B9'><cfRule type='timePeriod' timePeriod='lastMonth' dxfId='0' priority='1'/></conditionalFormatting>
                 <conditionalFormatting sqref='C9'><cfRule type='timePeriod' timePeriod='nextMonth' dxfId='0' priority='1'/></conditionalFormatting>
                 <conditionalFormatting sqref='D6:D8'><cfRule type='top10' dxfId='0' priority='1' percent='1' rank='50'/></conditionalFormatting>
                 <conditionalFormatting sqref='E6:E8'><cfRule type='aboveAverage' dxfId='0' priority='1'/></conditionalFormatting>
                 <conditionalFormatting sqref='B6:B8 G6:G8 G6'><cfRule type='duplicateValues' dxfId='0' priority='1'/></conditionalFormatting>
                 <conditionalFormatting sqref='A6'><cfRule type='containsText' dxfId='0' priority='1' text='GRAIN'><formula>ISNUMBER(SEARCH(&quot;GRAIN&quot;,A6))</formula></cfRule></conditionalFormatting>
                 <conditionalFormatting sqref='A7:A8'><cfRule type='cellIs' dxfId='0' priority='1' operator='equal'><formula>$G$6</formula></cfRule></conditionalFormatting>
                 <conditionalFormatting sqref='C6:C7'><cfRule type='cellIs' dxfId='0' priority='1' operator='lessThan'><formula>$G$7</formula></cfRule></conditionalFormatting>
                 <conditionalFormatting sqref='A4:A5'><cfRule type='expression' dxfId='0' priority='1'><formula>MOD(ROW(),2)=1</formula></cfRule></conditionalFormatting>
                 <conditionalFormatting sqref='G4:G5'><cfRule type='expression' dxfId='0' priority='1'><formula>$H4</formula></cfRule></conditionalFormatting>
                 <conditionalFormatting sqref='B4:E5'>
                   <cfRule type='expression' dxfId='1' priority='2'><formula>B4&lt;=$F4*0.2</formula></cfRule>
                   <cfRule type='expression' dxfId='2' priority='3'><formula>B4&gt;=$F4*0.3</formula></cfRule>
                   <cfRule type='expression' dxfId='0' priority='4'><formula>UNSUPPORTED(B4)</formula></cfRule>
                 </conditionalFormatting></worksheet>
                 """
    let path   = formattedWorkbookVariant("xl/worksheets/one.xml", "", source, replacePart: true)
    defer discard catch File.delete(path)
    var book  = expect Xlsx.Workbook.load(path)
    let sheet = ref book.sheets[0]

    let styles       = """
                 <styleSheet><dxfs>
                   <dxf><fill><patternFill><bgColor rgb='FFDCE6F1'/></patternFill></fill><border><bottom style='thin'><color auto='1'/></bottom></border></dxf>
                   <dxf><font><b/><color rgb='FFFF0000'/></font><numFmt formatCode='(&quot;$&quot;00)'/></dxf>
                   <dxf><font><b/><u val='double'/><color rgb='FF00B050'/></font></dxf>
                 </dxfs></styleSheet>
                 """
    let theme        = Package.OfficeTheme.defaults()
    let colors       = expect Xlsx.CellColors.parse(styles, ref theme)
    let differential = Xlsx.readDifferentialStyles(styles, ref colors)
    sheet.visualRules = Xlsx.readVisualRules(source, ref colors, sheet, differential.toSlice())
    Swag.require(sheet.visualRules.count == 14 and sheet.simplifiedStyles)

    let cached = unwrap sheet.cellAt({3, 7})
    Swag.require(cached.boolean and not cached.numeric)
    Swag.require(sheet.conditionalVisual({3, 6}, Swag.F64.NaN).fill == 0xFFDCE6F1)
    Swag.require(not sheet.conditionalVisual({4, 6}, Swag.F64.NaN).fill)

    let band = sheet.conditionalVisual({4, 0}, Swag.F64.NaN)
    Swag.require(band.fill == 0xFFDCE6F1 and band.style!.edges[3].width == 1)
    Swag.require(not sheet.conditionalVisual({3, 0}, Swag.F64.NaN).fill)
    let low  = unwrap sheet.conditionalVisual({3, 1}, 20).style
    let high = unwrap sheet.conditionalVisual({3, 2}, 31).style
    Swag.require(low.fontColor == 0xFFFF0000 and low.bold == 1)
    Swag.require(low.format.format("20").text == "($20)")
    Swag.require(high.fontColor == 0xFF00B050 and high.underline == 2)
    Swag.require(not sheet.conditionalVisual({4, 1}, 50).style)
    Swag.require(sheet.conditionalVisual({4, 2}, 35).style!.fontColor == 0xFFFF0000)
    Swag.require(sheet.conditionalVisual({5, 0}, Swag.F64.NaN).fill == 0xFFDCE6F1)
    Swag.require(not sheet.conditionalVisual({6, 0}, Swag.F64.NaN).fill)
    Swag.require(sheet.conditionalVisual({7, 0}, Swag.F64.NaN).fill == 0xFFDCE6F1)
    Swag.require(sheet.conditionalVisual({5, 2}, 192).fill == 0xFFDCE6F1)
    Swag.require(not sheet.conditionalVisual({6, 2}, 351).fill)
    Swag.require(sheet.conditionalVisual({5, 1}, 42).fill == 0xFFDCE6F1)
    Swag.require(not sheet.conditionalVisual({6, 1}, Swag.F64.NaN).fill)
    Swag.require(sheet.conditionalVisual({7, 1}, 42).fill == 0xFFDCE6F1)
    Swag.require(sheet.conditionalVisual({5, 6}, Swag.F64.NaN).fill == 0xFFDCE6F1)
    Swag.require(not sheet.conditionalVisual({6, 6}, 200).fill)
    Swag.require(sheet.conditionalVisual({7, 6}, Swag.F64.NaN).fill == 0xFFDCE6F1)
    Swag.require(not sheet.conditionalVisual({5, 3}, 10).fill)
    Swag.require(not sheet.conditionalVisual({6, 3}, 20).fill)
    Swag.require(sheet.conditionalVisual({7, 3}, 30).fill == 0xFFDCE6F1)
    Swag.require(not sheet.conditionalVisual({6, 4}, 20).fill)
    Swag.require(sheet.conditionalVisual({7, 4}, 30).fill == 0xFFDCE6F1)
    let december = Time.DateTime{year: 2026, month: 12, day: 10}
    let january  = Time.DateTime{year: 2027, month: 1, day: 1}
    Swag.require(sheet.conditionalVisual({8, 0}, 46370, december).fill == 0xFFDCE6F1)
    Swag.require(not sheet.conditionalVisual({8, 0}, 46370 - 365, december).fill)
    Swag.require(sheet.conditionalVisual({8, 1}, 46370, january).fill == 0xFFDCE6F1)
    Swag.require(sheet.conditionalVisual({8, 2}, 46401, december).fill == 0xFFDCE6F1)
    Swag.require(sheet.conditionalVisual({9, 2}, Swag.F64.NaN, december).fill == 0xFFDCE6F1)
    for row in 10 until 13
    {
        Swag.require(not sheet.conditionalVisual({row, 2}, Swag.F64.NaN, december).fill)
    }

    sheet.autoFilter.date1904 = true
    Swag.require(sheet.conditionalVisual({8, 0}, 46370 - 1462, december).fill == 0xFFDCE6F1)
}

// Literal results and bounded cached-cell predicates can style empty worksheet cells.
#test
{
    let source = """
        <worksheet><sheetData>
          <row r='1'><c r='A1' t='inlineStr'><is><t>Name</t></is></c>
            <c r='B1' t='inlineStr'><is><t> </t></is></c>
            <c r='C1' t='e'><f>NA()</f><v>#N/A</v></c>
            <c r='D1' t='inlineStr'><is><t>#N/A</t></is></c>
          </row>
          <row r='2'><c r='A2' t='inlineStr'><is><t>NAME</t></is></c></row>
          <row r='4'/>
        </sheetData>
        <conditionalFormatting sqref='B1:C1'><cfRule type='cellIs' dxfId='0' priority='1' operator='equal'><formula>&quot; &quot;</formula></cfRule></conditionalFormatting>
        <conditionalFormatting sqref='A3'><cfRule type='expression' dxfId='0' priority='2'><formula>1</formula></cfRule></conditionalFormatting>
        <conditionalFormatting sqref='B3'><cfRule type='expression' dxfId='0' priority='3'><formula>0</formula></cfRule></conditionalFormatting>
        <conditionalFormatting sqref='C3'><cfRule type='expression' dxfId='0' priority='4'><formula>-1</formula></cfRule></conditionalFormatting>
        <conditionalFormatting sqref='A4'><cfRule type='expression' dxfId='0' priority='5'><formula>($A$1=A2)</formula></cfRule></conditionalFormatting>
        <conditionalFormatting sqref='B4'><cfRule type='expression' dxfId='0' priority='6'><formula>AND(B1=&quot; &quot;,LEN(A1)&gt;1)</formula></cfRule></conditionalFormatting>
        <conditionalFormatting sqref='C4:D4'><cfRule type='expression' dxfId='0' priority='7'><formula>ISERROR(C1)</formula></cfRule></conditionalFormatting>
        </worksheet>"""
    let path   = formattedWorkbookVariant("xl/worksheets/one.xml", "", source, replacePart: true)
    defer discard catch File.delete(path)
    var workbook = expect Xlsx.Workbook.load(path)
    let sheet    = ref workbook.sheets[0]

    let styles       = "<styleSheet><dxfs><dxf><fill><patternFill><bgColor rgb='FFFFE850'/></patternFill></fill></dxf></dxfs></styleSheet>"
    let theme        = Package.OfficeTheme.defaults()
    let colors       = expect Xlsx.CellColors.parse(styles, ref theme)
    let differential = Xlsx.readDifferentialStyles(styles, ref colors)
    sheet.visualRules = Xlsx.readVisualRules(source, ref colors, sheet, differential.toSlice())
    Swag.require(sheet.visualRules.count == 7 and sheet.cellAt({0, 2})!.error and not sheet.cellAt({0, 3})!.error)

    for address in [Xlsx.Address{0, 1}, Xlsx.Address{2, 0}, Xlsx.Address{2, 2}, Xlsx.Address{3, 0}, Xlsx.Address{3, 1}, Xlsx.Address{3, 2}]
    {
        Swag.require(sheet.conditionalVisual(address, Swag.F64.NaN).fill == 0xFFFFE850)
    }

    for address in [Xlsx.Address{0, 2}, Xlsx.Address{2, 1}, Xlsx.Address{3, 3}]
    {
        Swag.require(not sheet.conditionalVisual(address, Swag.F64.NaN).fill)
    }
}

// A cell-is rule between two limits and one past a single limit style the rules-gallery column, as Excel and Calc draw it.
#test
{
    let book  = expect Xlsx.Workbook.load(scopeTestFixturePath("xlsx/rules-gallery.xlsx"))
    let sheet = ref book.sheets[0]
    Swag.require(not sheet.simplifiedStyles)
    let inside = unwrap sheet.conditionalVisual({2, 4}, 15).style
    Swag.require(inside.fill == 0xFFC6EFCE and inside.bold == 1 and inside.fontColor == 0xFF006100)
    Swag.require(not sheet.conditionalVisual({4, 4}, 35).style)
    Swag.require(not sheet.conditionalVisual({1, 4}, 5).style)
    Swag.require((unwrap sheet.conditionalVisual({6, 4}, 45).style).fill == 0xFFFFC7CE)
    Swag.require((unwrap sheet.conditionalVisual({3, 4}, 30).style).fill == 0xFFC6EFCE)
}
