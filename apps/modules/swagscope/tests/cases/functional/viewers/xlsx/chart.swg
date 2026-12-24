#global private

using Core, Gui, Gui.Testing, Pixel, Viewers

// A worksheet chart can resolve differently cased package paths and uncached values across sheets.
#test
{
    let parts = [
        {part: "xl/workbook.xml",                    source: "<workbook><sheets><sheet name='Chart' id='s'/><sheet name='Source data' id='a'/></sheets></workbook>"},
        {part: "xl/_rels/workbook.xml.rels",         source: """
            <Relationships>
              <Relationship Id='s' Type='local/worksheet' Target='worksheets/CHART.xml'/>
              <Relationship Id='a' Type='local/worksheet' Target='worksheets/data.xml'/>
            </Relationships>"""},
        {part: "xl/worksheets/chart.xml",            source: "<worksheet><sheetData><row r='2'><c r='B2'><v>1</v></c></row></sheetData><drawing id='d'/></worksheet>"},
        {part: "xl/worksheets/data.xml",             source: """
            <worksheet><sheetData>
              <row r='1'><c r='B1' t='inlineStr'><is><t>Population</t></is></c></row>
              <row r='2'><c r='A2'><v>1950</v></c><c r='B2'><v>68.155</v></c></row>
              <row r='3'><c r='A3'><v>1980</v></c></row>
              <row r='4'><c r='A4'><v>2000</v></c><c r='B4'><v>242.31</v></c></row>
              <row r='5'><c r='A5'><v>2023</v></c><c r='B5'><v>408.114</v></c></row>
            </sheetData></worksheet>"""},
        {part: "xl/worksheets/_rels/chart.xml.rels", source: "<Relationships><Relationship Id='d' Type='local/drawing' Target='../DRAWINGS/Drawing.xml'/></Relationships>"},
        {part: "xl/drawings/drawing.xml",            source: """
            <xdr:wsDr>
              <xdr:oneCellAnchor>
                <xdr:from><xdr:col>1</xdr:col><xdr:row>1</xdr:row></xdr:from>
                <xdr:ext cx='3810000' cy='1905000'/>
                <xdr:graphicFrame><a:graphic><a:graphicData><c:chart r:id='c'/></a:graphicData></a:graphic></xdr:graphicFrame>
              </xdr:oneCellAnchor>
            </xdr:wsDr>"""},
        {part: "xl/drawings/_rels/drawing.xml.rels", source: "<Relationships><Relationship Id='c' Type='local/chart' Target='../charts/chart.xml'/></Relationships>"},
        {part: "xl/charts/chart.xml",                source: """
            <c:chartSpace><c:chart>
              <c:title><c:tx><c:rich><a:p><a:r><a:t>Belize population</a:t></a:r></a:p></c:rich></c:tx></c:title>
              <c:plotArea>
                <c:lineChart><c:ser>
                  <c:tx><c:strRef><c:f>'Source data'!$B$1</c:f></c:strRef></c:tx>
                  <c:cat><c:numRef><c:f>'Source data'!$A$2:$A$5</c:f></c:numRef></c:cat>
                  <c:val><c:numRef><c:f>'Source data'!$B$2:$B$5</c:f></c:numRef></c:val>
                  <c:marker><c:symbol val='none'/></c:marker>
                </c:ser></c:lineChart>
                <c:valAx><c:majorGridlines/></c:valAx>
              </c:plotArea>
              <c:legend/>
            </c:chart></c:chartSpace>"""}]
    var entries: Array!{ZipFixtureEntry}
    for member in parts
    {
        var entry: ZipFixtureEntry
        entry.name = member.part
        entry.plain.add(member.source)
        entry.packed = entry.plain
        entries.add(#move entry)
    }

    let path = Gui.Testing.tempFilePath("scope-worksheet-chart-", ".xlsx")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries.toSlice()).toSlice())

    let workbook = expect Xlsx.Workbook.load(path)
    Swag.require(workbook.sheets[0].pictures.count == 1)
    let chart = ref workbook.sheets[0].pictures[0].chart
    Swag.require(chart.title == "Belize population" and chart.legend and chart.gridLines)
    Swag.require(chart.categories.count == 4 and chart.categories[0] == "1950" and chart.categories[3] == "2023")
    Swag.require(chart.series.count == 1 and chart.series[0].name == "Population")
    let values = ref chart.series[0].values
    Swag.require(values.count == 4 and
                 values[0] == 68.155 and
                 values[3] == 408.114 and
                 not Math.isFinite(values[1]))

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    let bounds = grid.sheet!.pictures[0].bounds(grid)
    Swag.require(bounds == Math.Rectangle{64, 20, 400, 200})
    Swag.require(grid.totalWidth() >= bounds.right() and grid.totalHeight() >= bounds.bottom())
    let cellRect = grid.cellRect({1, 1}, {1, 1})
    let point    = grid.localToSurface(Math.Point{cellRect.x + 2, cellRect.y + 2})
    let frame    = host.render(window)
    Swag.require(frame.pixelColor(cast(s32, point.x), cast(s32, point.y)) == Color.fromRgb(255, 255, 255))

    // The curve is visible over the worksheet, with ink left of the legend.
    var painted = false
    for y in cast(s32, point.y + 55) until cast(s32, point.y + 144)
    {
        for x in cast(s32, point.x + 185) until cast(s32, point.x + 288)
        {
            painted = painted or frame.pixelColor(x, y) == Color.fromArgb(chart.series[0].color)
        }
    }

    Swag.require(painted)

    // Tick labels stay below the baseline even when grid painting translates the origin.
    var labelPainted = false
    for y in cast(s32, point.y + 162) until cast(s32, point.y + 191)
    {
        for x in cast(s32, point.x + 14) until cast(s32, point.x + 52)
        {
            labelPainted = labelPainted or frame.pixelColor(x, y).r < 155
        }
    }

    Swag.require(labelPainted)
}

// The Budget authoring lives partly in literals and caches, even without the source sheet.
#test
{
    let path        = scopeTestFixturePath("xlsx/monthly-budget.xlsx")
    let archive     = expect Archive.Zip.load(path)
    let parts       = Package.PartReader{path, ref archive, "", ""}
    let source      = expect parts.text("xl/charts/chart1.xml")
    let themeSource = expect parts.text("xl/theme/theme1.xml")
    var theme       = Package.OfficeTheme.defaults()
    theme.read(themeSource)
    let cached = Xlsx.WorksheetChart.parse(source, [], 0, ref theme)
    Swag.require(cached.columns and cached.transparent and cached.gapWidth == 37)
    Swag.require(cached.categories.count == 2 and
                 cached.categories[0] == "Income" and
                 cached.categories[1] == "Expenses")
    let series = ref cached.series[0]
    Swag.require(series.name == "ChartData" and series.labels and not cached.legend)
    Swag.require(series.values.count == 2 and series.values[0] == 3750 and series.values[1] == 2336)
    Swag.require(series.pointColors.count == 2 and series.pointColors[0] == 0xFF7FD13B)
    let light = Color.fromArgb(series.pointColors[1])
    Swag.require(light.r > 190 and light.g > 225 and light.b > 165)
    Swag.require(cached.axisFormat.format("3750").text == "$3,750")

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, true, width: 1200, height: 900)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    Swag.require(grid.sheet!.pictures.count == 2)
    Swag.require(grid.sheet.pictures[1].shape.present)
    let bounds   = grid.sheet.pictures[0].bounds(grid)
    let cellRect = grid.cellRect({10, 4}, {10, 4})
    let point    = grid.localToSurface(Math.Point{cellRect.x + 6, cellRect.y + 17.5})
    Swag.require(Math.abs(bounds.width - 500) < 70 and Math.abs(bounds.height - 370) < 60)
    let frame    = host.render(window)
    let income   = frame.pixelColor(cast(s32, point.x + 150), cast(s32, point.y + 225))
    let expenses = frame.pixelColor(cast(s32, point.x + 360), cast(s32, point.y + 225))
    Swag.require(income.argb == series.pointColors[0] and expenses == light)
}

// A horizontal chart keeps its cached title, category order and overlapping series.
#test
{
    let source = """
        <c:chartSpace><c:chart>
          <c:title><c:tx><c:strRef><c:f>'County Ranking'!$B$7</c:f><c:strCache>
            <c:pt idx="0"><c:v>County ranking</c:v></c:pt>
          </c:strCache></c:strRef></c:tx></c:title>
          <c:plotArea>
            <c:barChart><c:barDir val="bar"/><c:grouping val="clustered"/>
              <c:ser>
                <c:spPr><a:solidFill><a:srgbClr val="195A82"/></a:solidFill></c:spPr>
                <c:cat><c:strLit><c:pt idx="0"><c:v>North</c:v></c:pt><c:pt idx="1"><c:v>South</c:v></c:pt></c:strLit></c:cat>
                <c:val><c:numLit><c:pt idx="0"><c:v>10</c:v></c:pt><c:pt idx="1"><c:v>6</c:v></c:pt></c:numLit></c:val>
              </c:ser>
              <c:ser>
                <c:spPr><a:solidFill><a:srgbClr val="FFF78C"/></a:solidFill></c:spPr>
                <c:val><c:numLit><c:pt idx="0"><c:v>4</c:v></c:pt></c:numLit></c:val>
              </c:ser>
              <c:gapWidth val="25"/><c:overlap val="100"/>
            </c:barChart>
            <c:catAx><c:scaling><c:orientation val="maxMin"/></c:scaling></c:catAx>
            <c:valAx><c:axPos val="t"/><c:majorGridlines/></c:valAx>
          </c:plotArea>
        </c:chart></c:chartSpace>
        """
    let theme  = Package.OfficeTheme.defaults()
    var chart  = Xlsx.WorksheetChart.parse(source, [], 0, ref theme)
    Swag.require(chart.horizontal and chart.reverseCategories and chart.valueAxisTop and chart.overlap == 100)
    Swag.require(chart.title == "County ranking" and
                 chart.categories[0] == "North" and
                 chart.categories[1] == "South")
    Swag.require(chart.series.count == 2 and chart.series[1].values[0] == 4)
    Swag.require(chart.series[0].color == 0xFF195A82 and chart.series[1].color == 0xFFFFF78C)

    var host: HeadlessHost
    let window  = framedViewerWindow(ref host, scopeTestFixturePath("xlsx/monthly-budget.xlsx"), true, width: 1200, height: 900)
    let panel   = assume cast(*Xlsx.Panel, window.currentView)
    let grid    = unwrap panel.grid
    let sheet   = unwrap grid.sheet
    let picture = ref sheet.pictures[0]
    picture.chart = #move chart
    let bounds = picture.bounds(grid)
    let first  = grid.localToSurface(Math.Point{bounds.x, bounds.y})
    let last   = grid.localToSurface(Math.Point{bounds.right(), bounds.bottom()})
    let frame  = host.render(window)

    var sameRow        = false
    var upperHighlight = false
    var lowerBlue      = false
    for y in cast(s32, Math.max(first.y, 0)) until cast(s32, Math.min(last.y, cast(f32, frame.height)))
    {
        var blue   = false
        var yellow = false
        for x in cast(s32, Math.max(first.x, 0)) until cast(s32, Math.min(last.x, cast(f32, frame.width)))
        {
            let color = frame.pixelColor(x, y).argb
            blue   = blue or color == 0xFF195A82
            yellow = yellow or color == 0xFFFFF78C
        }

        sameRow        = sameRow or (blue and yellow)
        upperHighlight = upperHighlight or (yellow and cast(f32, y) < (first.y + last.y) * 0.5)
        lowerBlue      = lowerBlue or (blue and not yellow and cast(f32, y) > (first.y + last.y) * 0.5)
    }

    Swag.require(sameRow and upperHighlight and lowerBlue)
}

// A chart sheet can be the active tab and read values from an ordinary worksheet.
#test
{
    let parts = [
        {part: "xl/workbook.xml",                     source: """
            <workbook><bookViews><workbookView activeTab='1'/></bookViews><sheets>
              <sheet name='Data' id='s'/><sheet name='Chart' id='c'/>
              <sheet name='Other chart' id='o'/>
            </sheets></workbook>"""},
        {part: "xl/_rels/workbook.xml.rels",          source: """
            <Relationships>
              <Relationship Id='s' Type='local/worksheet' Target='worksheets/data.xml'/>
              <Relationship Id='c' Type='local/chartsheet' Target='chartsheets/chart.xml'/>
              <Relationship Id='o' Type='local/chartsheet' Target='chartsheets/other.xml'/>
            </Relationships>"""},
        {part: "xl/worksheets/data.xml",              source: """
            <worksheet><sheetData>
              <row r='1'><c r='A1'><v>2</v></c></row>
              <row r='2'><c r='A2'><v>7</v></c></row>
            </sheetData></worksheet>"""},
        {part: "xl/chartsheets/chart.xml",            source: "<chartsheet><drawing id='d'/></chartsheet>"},
        {part: "xl/chartsheets/other.xml",            source: "<chartsheet><drawing id='unavailable'/></chartsheet>"},
        {part: "xl/chartsheets/_rels/chart.xml.rels", source: "<Relationships><Relationship Id='d' Type='local/drawing' Target='../drawings/drawing.xml'/></Relationships>"},
        {part: "xl/drawings/drawing.xml",             source: """
            <xdr:wsDr>
              <xdr:absoluteAnchor>
                <xdr:pos x='95250' y='190500'/><xdr:ext cx='3810000' cy='2381250'/>
                <xdr:graphicFrame><a:graphic><a:graphicData><c:chart r:id='c'/></a:graphicData></a:graphic></xdr:graphicFrame>
              </xdr:absoluteAnchor>
            </xdr:wsDr>"""},
        {part: "xl/drawings/_rels/drawing.xml.rels",  source: "<Relationships><Relationship Id='c' Type='local/chart' Target='../charts/chart.xml'/></Relationships>"},
        {part: "xl/charts/chart.xml",                 source: """
            <c:chartSpace><c:chart><c:plotArea>
              <c:barChart><c:barDir val='col'/><c:grouping val='clustered'/><c:ser>
                <c:spPr><a:solidFill><a:srgbClr val='276F52'/></a:solidFill></c:spPr>
                <c:cat><c:strLit><c:pt idx='0'><c:v>One</c:v></c:pt><c:pt idx='1'><c:v>Two</c:v></c:pt></c:strLit></c:cat>
                <c:val><c:numRef><c:f>Data!$A$1:$A$2</c:f></c:numRef></c:val>
              </c:ser></c:barChart><c:valAx/>
            </c:plotArea></c:chart></c:chartSpace>"""}]
    var entries: Array!{ZipFixtureEntry}
    for ref member in parts
    {
        var entry: ZipFixtureEntry
        entry.name = member.part
        entry.plain.add(member.source)
        entry.packed = entry.plain
        entries.add(#move entry)
    }

    let path = tempFilePath("scope-chart-sheet-", ".xlsx")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, buildZipEntries(entries.toSlice()).toSlice())

    let workbook = expect Xlsx.Workbook.load(path)
    Swag.require(workbook.activeSheet == 1 and workbook.sheets.count == 3 and workbook.cells == 2)
    Swag.require(workbook.sheets[1].chartSheet and workbook.sheets[1].pictures.count == 1)
    Swag.require(workbook.sheets[2].chartSheet and workbook.sheets[2].details() == Xlsx.texts().ui_ChartSheetUnavailable)
    let values = ref workbook.sheets[1].pictures[0].chart.series[0].values
    Swag.require(values.count == 2 and values[0] == 2 and values[1] == 7)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, true, width: 660, height: 480)
    let view   = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap view.grid
    let sheet  = unwrap grid.sheet
    Swag.require(view.sheet == 1 and not grid.hasSelection and not sheet.canReadAsText())
    Swag.require(grid.dataRect() == grid.clientRect())
    let bounds = sheet.pictures[0].bounds(grid)
    Swag.require(bounds == Math.Rectangle{10, 20, 400, 250})
    let point = grid.localToSurface(Math.Point{bounds.x, bounds.y})
    let frame = host.render(window)
    var bars  = 0_u64
    for y in cast(s32, point.y + 24) until cast(s32, point.y + 212)
    {
        for x in cast(s32, point.x + 45) until cast(s32, point.x + 382)
        {
            if frame.pixelColor(x, y).argb == 0xFF276F52
            {
                bars += 1
            }
        }
    }

    Swag.require(bars > 100)
    view.showSheet(0)
    Swag.require(view.grid.hasSelection and view.grid.selectedText() == "2")
    view.showSheet(2)
    Swag.require(not view.grid.hasSelection)
}

// An XY chart preserves irregular coordinates, authored axis bounds and invisible connecting lines.
#test
{
    let source = """
        <c:chartSpace><c:chart><c:plotArea>
          <c:scatterChart><c:scatterStyle val="lineMarker"/><c:ser>
            <c:tx><c:v>Cities</c:v></c:tx>
            <c:spPr><a:ln><a:noFill/></a:ln></c:spPr>
            <c:marker><c:symbol val="circle"/><c:size val="6"/>
              <c:spPr><a:solidFill><a:srgbClr val="2063C4"/></a:solidFill></c:spPr>
            </c:marker>
            <c:xVal><c:numLit><c:pt idx="0"><c:v>-105</c:v></c:pt><c:pt idx="2"><c:v>100</c:v></c:pt></c:numLit></c:xVal>
            <c:yVal><c:numLit><c:pt idx="0"><c:v>45</c:v></c:pt><c:pt idx="1"><c:v>50</c:v></c:pt><c:pt idx="2"><c:v>-30</c:v></c:pt></c:numLit></c:yVal>
          </c:ser><c:ser>
            <c:tx><c:v>Average</c:v></c:tx>
            <c:spPr><a:ln><a:noFill/></a:ln></c:spPr>
            <c:marker><c:symbol val="diamond"/>
              <c:spPr><a:solidFill><a:srgbClr val="F89716"/></a:solidFill></c:spPr>
            </c:marker>
            <c:xVal><c:numLit><c:pt idx="0"><c:v>-20</c:v></c:pt></c:numLit></c:xVal>
            <c:yVal><c:numLit><c:pt idx="0"><c:v>-15</c:v></c:pt></c:numLit></c:yVal>
          </c:ser></c:scatterChart>
          <c:valAx><c:scaling><c:min val="-180"/><c:max val="180"/></c:scaling><c:axPos val="b"/>
            <c:title><c:tx><c:rich><a:p><a:r><a:t>Longitude</a:t></a:r></a:p></c:rich></c:tx></c:title>
            <c:majorGridlines/><c:numFmt formatCode="0&quot;°&quot;"/><c:majorUnit val="60"/>
          </c:valAx>
          <c:valAx><c:scaling><c:min val="-90"/><c:max val="90"/></c:scaling><c:axPos val="l"/>
            <c:title><c:tx><c:rich><a:p><a:r><a:t>Latitude</a:t></a:r></a:p></c:rich></c:tx></c:title>
            <c:majorGridlines/><c:majorUnit val="30"/>
          </c:valAx>
        </c:plotArea><c:legend><c:legendPos val="b"/></c:legend></c:chart></c:chartSpace>"""
    let theme  = Package.OfficeTheme.defaults()
    var chart  = Xlsx.WorksheetChart.parse(source, [], 0, ref theme)
    Swag.require(chart.scatter == .LinesAndMarkers and chart.title.isEmpty() and chart.series.count == 2)
    Swag.require(chart.xAxis.title == "Longitude" and
                 chart.xAxis.minimum == -180 and
                 chart.xAxis.unit == 60 and
                 chart.xAxis.grid)
    Swag.require(chart.yAxis.title == "Latitude" and
                 chart.yAxis.maximum == 90 and
                 chart.yAxis.unit == 30 and
                 chart.yAxis.grid)
    Swag.require(chart.legend and not chart.legendOnRight())
    let series = ref chart.series[0]
    Swag.require(series.xValues.count == 3 and series.xValues[0] == -105 and not Math.isFinite(series.xValues[1]))
    Swag.require(series.xValues[2] == 100 and series.values[2] == -30 and not series.curveVisible)
    Swag.require(series.curveMarker.kind == .Circle and
                 series.curveMarker.size == 8 and
                 series.curveMarker.color == 0xFF2063C4)
    Swag.require(chart.series[1].curveMarker.kind == .Diamond)

    var host: HeadlessHost
    let window  = framedViewerWindow(ref host, scopeTestFixturePath("xlsx/monthly-budget.xlsx"), true, width: 1200, height: 900)
    let panel   = assume cast(*Xlsx.Panel, window.currentView)
    let grid    = unwrap panel.grid
    let picture = ref grid.sheet!.pictures[0]
    picture.chart = #move chart
    let bounds = picture.bounds(grid)
    let data   = grid.dataRect()
    let first  = grid.localToSurface(Math.Point{bounds.x + data.x, bounds.y + data.y})
    let last   = grid.localToSurface(Math.Point{bounds.right() + data.x, bounds.bottom() + data.y})
    let frame  = host.render(window)

    var upperLeft    = false
    var lowerRight   = false
    var average      = false
    var blueCount    = 0_u64
    var blueLegend   = false
    var orangeLegend = false
    for y in cast(s32, first.y) until cast(s32, last.y)
    {
        for x in cast(s32, first.x) until cast(s32, last.x)
        {
            let color = frame.pixelColor(x, y).argb
            if cast(f32, y) >= last.y - 22
            {
                blueLegend   = blueLegend or color == 0xFF2063C4
                orangeLegend = orangeLegend or color == 0xFFF89716
                continue
            }

            if color == 0xFF2063C4
            {
                upperLeft  = upperLeft or (cast(f32, x) < (first.x + last.x) / 2 and cast(f32, y) < (first.y + last.y) / 2)
                lowerRight = lowerRight or (cast(f32, x) > (first.x + last.x) / 2 and cast(f32, y) > (first.y + last.y) / 2)
                blueCount  += 1
            }

            average = average or color == 0xFFF89716
        }
    }

    Swag.require(upperLeft and lowerRight and average and blueCount >= 30 and blueCount < 150)
    Swag.require(blueLegend and orangeLegend)
}

// A pivot chart renders its saved multi-level categories and stacks values on either side of zero.
#test
{
    var model: [1] Xlsx.Sheet
    model[0].name     = "Data"
    model[0].rowCount = 3
    model[0].columns.add({})
    for index in 0 until 3
    {
        var row = Xlsx.Row{index: cast(u32, index)}
        row.cells.add(Xlsx.Cell{text: "99", number: 99, numeric: true})
        model[0].rows.add(#move row)
    }

    let source = """
        <c:chartSpace><c:pivotSource><c:name>Data!Pivot</c:name></c:pivotSource><c:chart><c:plotArea>
          <c:barChart><c:barDir val="col"/><c:grouping val="stacked"/><c:ser>
            <c:tx><c:v>Costs</c:v></c:tx>
            <c:spPr><a:solidFill><a:srgbClr val="8044C6"/></a:solidFill>
              <a:ln w="9525"><a:solidFill><a:srgbClr val="101010"/></a:solidFill></a:ln>
            </c:spPr>
            <c:cat><c:multiLvlStrRef><c:f>Data!$A$1:$B$3</c:f><c:multiLvlStrCache><c:ptCount val="2"/>
              <c:lvl><c:pt idx="0"><c:v>Western</c:v></c:pt><c:pt idx="1"><c:v>Eastern</c:v></c:pt></c:lvl>
              <c:lvl><c:pt idx="0"><c:v>2024</c:v></c:pt><c:pt idx="1"><c:v>2025</c:v></c:pt></c:lvl>
            </c:multiLvlStrCache></c:multiLvlStrRef></c:cat>
            <c:val><c:numRef><c:f>Data!$A$1:$A$3</c:f><c:numCache><c:ptCount val="2"/>
              <c:pt idx="0"><c:v>5</c:v></c:pt><c:pt idx="1"><c:v>4</c:v></c:pt>
            </c:numCache></c:numRef></c:val>
          </c:ser><c:ser>
            <c:tx><c:v>Fees</c:v></c:tx>
            <c:spPr><a:solidFill><a:srgbClr val="D28E32"/></a:solidFill></c:spPr>
            <c:val><c:numLit><c:pt idx="0"><c:v>8</c:v></c:pt><c:pt idx="1"><c:v>-3</c:v></c:pt></c:numLit></c:val>
          </c:ser></c:barChart>
          <c:valAx><c:majorGridlines/></c:valAx>
          <c:spPr><a:solidFill><a:srgbClr val="E0E2E5"/></a:solidFill></c:spPr>
        </c:plotArea></c:chart></c:chartSpace>"""
    let theme  = Package.OfficeTheme.defaults()
    var chart  = Xlsx.WorksheetChart.parse(source, model, 0, ref theme)
    Swag.require(chart.columns and chart.stack == .Values and chart.pivot and chart.series.count == 2)
    Swag.require(chart.categories.count == 2 and
                 chart.categories[0] == "Western" and
                 chart.categories[1] == "Eastern")
    Swag.require(chart.groups.count == 2 and chart.groups[0].text == "2024" and chart.groups[0].last == 1)
    Swag.require(chart.groups[1].text == "2025" and chart.groups[1].first == 1 and chart.groups[1].last == 2)
    Swag.require(chart.series[0].values.count == 2 and
                 chart.series[0].values[0] == 5 and
                 chart.series[0].values[1] == 4)
    Swag.require(chart.series[0].outline == 0xFF101010 and chart.plotFill == 0xFFE0E2E5)

    var stack = Xlsx.ChartStackLayout.create(chart.series.toSlice(), 2, .Percent)
    Swag.require(stack.maximum == 1 and Math.abs(stack.minimum - (-3.0 / 7.0)) < 0.00001)
    let first    = stack.segment(0, 5)
    let second   = stack.segment(0, 8)
    let positive = stack.segment(1, 4)
    let negative = stack.segment(1, -3)
    Swag.require(second.start == first.end and Math.abs(second.end - 1) < 0.00001)
    Swag.require(positive.start == 0 and negative.start == 0 and negative.end < 0)

    var host: HeadlessHost
    let window  = framedViewerWindow(ref host, scopeTestFixturePath("xlsx/monthly-budget.xlsx"), true, width: 1200, height: 900)
    let panel   = assume cast(*Xlsx.Panel, window.currentView)
    let grid    = unwrap panel.grid
    let picture = ref grid.sheet!.pictures[0]
    picture.chart = #move chart
    let bounds = picture.bounds(grid)
    let data   = grid.dataRect()
    let top    = grid.localToSurface(Math.Point{bounds.x + data.x, bounds.y + data.y})
    let bottom = grid.localToSurface(Math.Point{bounds.right() + data.x, bounds.bottom() + data.y})
    let frame  = host.render(window)

    var stacked = false
    for x in cast(s32, top.x + 75) until cast(s32, (top.x + bottom.x) / 2)
    {
        var firstPurple = Swag.S32.Max
        var firstGold   = Swag.S32.Max
        for y in cast(s32, top.y + 35) until cast(s32, bottom.y - 62)
        {
            let color = frame.pixelColor(x, y).argb
            if color == 0xFF8044C6
            {
                firstPurple = Math.min(firstPurple, y)
            }
            else if color == 0xFFD28E32
            {
                firstGold = Math.min(firstGold, y)
            }
        }

        stacked = stacked or (firstPurple != Swag.S32.Max and firstGold < firstPurple)
    }

    Swag.require(stacked)
}

// A doughnut retains its opening, saved slice angle and individual slice styles.
#test
{
    let source = """
        <c:chartSpace><c:chart><c:plotArea>
          <c:doughnutChart>
            <c:varyColors val="1"/><c:firstSliceAng val="90"/><c:holeSize val="65"/>
            <c:ser>
              <c:explosion val="12"/>
              <c:dPt><c:idx val="0"/><c:explosion val="0"/>
                <c:spPr><a:solidFill><a:srgbClr val="604999"/></a:solidFill></c:spPr>
              </c:dPt>
              <c:dPt><c:idx val="1"/>
                <c:spPr><a:solidFill><a:srgbClr val="A0BA38"/></a:solidFill></c:spPr>
              </c:dPt>
              <c:dLbls><c:showPercent val="1"/></c:dLbls>
              <c:cat><c:strLit><c:pt idx="0"><c:v>March</c:v></c:pt><c:pt idx="1"><c:v>April</c:v></c:pt></c:strLit></c:cat>
              <c:val><c:numLit><c:pt idx="0"><c:v>25</c:v></c:pt><c:pt idx="1"><c:v>75</c:v></c:pt></c:numLit></c:val>
            </c:ser>
            <c:dLbls><c:dLblPos val="ctr"/><c:showVal val="0"/><c:showPercent val="1"/></c:dLbls>
          </c:doughnutChart>
        </c:plotArea></c:chart></c:chartSpace>"""
    let theme  = Package.OfficeTheme.defaults()
    var chart  = Xlsx.WorksheetChart.parse(source, [], 0, ref theme)
    Swag.require(chart.pie == .Doughnut and chart.pieHole == 65 and chart.pieRotation == 90)
    Swag.require(chart.pieLabels.percent and not chart.pieLabels.value)
    Swag.require(chart.series.count == 1 and chart.categories[1] == "April")
    Swag.require(chart.series[0].pointColors[0] == 0xFF604999 and chart.series[0].pointColors[1] == 0xFFA0BA38)
    Swag.require(chart.series[0].explosion == 12 and chart.series[0].explosions[0] == 0)
    let labels = chart.series[0].pieLabels
    Swag.require(chart.pieLabels.position == .Center and labels.present and labels.percent)
    Swag.require(labels.radius(60, 100, chart.pieLabels.position) == 80)
    Swag.require(Math.abs(labels.radius(0, 100, .Inherit) - 64) < 0.001)

    // A series position explicitly overrides the chart's center setting.
    var overrideSource = String.from(source)
    overrideSource.replace("<c:dLbls><c:showPercent", "<c:dLbls><c:dLblPos val='outEnd'/><c:showPercent")
    let override = Xlsx.WorksheetChart.parse(overrideSource, [], 0, ref theme)
    Swag.require(override.series[0].pieLabels.position == .Other)
    Swag.require(Math.abs(override.series[0].pieLabels.radius(0, 100, override.pieLabels.position) - 64) < 0.001)

    var host: HeadlessHost
    let window  = framedViewerWindow(ref host, scopeTestFixturePath("xlsx/monthly-budget.xlsx"), true, width: 1200, height: 900)
    let panel   = assume cast(*Xlsx.Panel, window.currentView)
    let grid    = unwrap panel.grid
    let picture = ref grid.sheet!.pictures[0]
    picture.chart = #move chart
    let bounds = picture.bounds(grid)
    let data   = grid.dataRect()
    let center = grid.localToSurface(Math.Point{bounds.horzCenter() + data.x, bounds.vertCenter() + data.y})
    let frame  = host.render(window)
    let x      = cast(s32, center.x)
    let y      = cast(s32, center.y)
    Swag.require(frame.pixelColor(x, y).argb == 0xFFFFFFFF)
    let radius = (Math.min(bounds.width, bounds.height) * 0.5 - 15) / 1.12
    var purple = false
    var green  = false
    for dy in 8 until cast(s32, radius)
    {
        for dx in 8 until cast(s32, radius)
        {
            purple = purple or frame.pixelColor(x + dx, y + dy).argb == 0xFF604999
            green  = green or frame.pixelColor(x - dx, y - dy).argb == 0xFFA0BA38
        }
    }

    Swag.require(purple and green)
}

// An overlaid area keeps negative values and breaks the fill at missing categories.
#test
{
    let source = """
        <c:chartSpace><c:chart><c:plotArea>
          <c:areaChart><c:grouping val="standard"/>
            <c:ser><c:idx val="1"/><c:order val="0"/><c:tx><c:v>Front</c:v></c:tx>
              <c:spPr><a:solidFill><a:srgbClr val="A74453"/></a:solidFill></c:spPr>
              <c:val><c:numLit><c:ptCount val="5"/>
                <c:pt idx="0"><c:v>6</c:v></c:pt><c:pt idx="1"><c:v>-4</c:v></c:pt>
                <c:pt idx="3"><c:v>5</c:v></c:pt><c:pt idx="4"><c:v>7</c:v></c:pt>
              </c:numLit></c:val>
            </c:ser>
            <c:ser><c:idx val="0"/><c:order val="1"/><c:tx><c:v>Back</c:v></c:tx>
              <c:spPr><a:solidFill><a:srgbClr val="3C6497"/></a:solidFill></c:spPr>
              <c:val><c:numLit><c:ptCount val="5"/>
                <c:pt idx="0"><c:v>1</c:v></c:pt><c:pt idx="1"><c:v>1</c:v></c:pt><c:pt idx="2"><c:v>1</c:v></c:pt>
                <c:pt idx="3"><c:v>1</c:v></c:pt><c:pt idx="4"><c:v>1</c:v></c:pt>
              </c:numLit></c:val>
            </c:ser>
          </c:areaChart><c:valAx><c:majorGridlines/></c:valAx>
        </c:plotArea></c:chart></c:chartSpace>"""
    let theme  = Package.OfficeTheme.defaults()
    var chart  = Xlsx.WorksheetChart.parse(source, [], 0, ref theme)
    Swag.require(chart.area and chart.stack == .None and chart.series.count == 2)
    Swag.require(chart.categories.count == 5 and chart.categories[3] == "4")
    Swag.require(chart.series[0].name == "Front" and not Math.isFinite(chart.series[0].values[2]))

    var host: HeadlessHost
    let window  = framedViewerWindow(ref host, scopeTestFixturePath("xlsx/monthly-budget.xlsx"), true, width: 1200, height: 900)
    let panel   = assume cast(*Xlsx.Panel, window.currentView)
    let grid    = unwrap panel.grid
    let picture = ref grid.sheet!.pictures[0]
    picture.chart = #move chart
    let bounds = picture.bounds(grid)
    let data   = grid.dataRect()
    let corner = grid.localToSurface(Math.Point{bounds.x + data.x, bounds.y + data.y})
    let frame  = host.render(window)

    var above      = false
    var below      = false
    var rearInGap  = false
    var frontInGap = false
    for dy in 20 until cast(s32, bounds.height - 36)
    {
        for dx in 20 until cast(s32, bounds.width - 18)
        {
            let color  = frame.pixelColor(cast(s32, corner.x) + dx, cast(s32, corner.y) + dy).argb
            let middle = cast(f32, dx) > bounds.width * 0.45 and cast(f32, dx) < bounds.width * 0.65
            if middle
            {
                rearInGap  = rearInGap or color == 0xFF3C6497
                frontInGap = frontInGap or color == 0xFFA74453
            }
            else if color == 0xFFA74453
            {
                above = above or cast(f32, dy) < bounds.height * 0.5
                below = below or cast(f32, dy) > bounds.height * 0.65
            }
        }
    }

    Swag.require(above and below and rearInGap and not frontInGap)
}

// A line chart distinguishes the chart title from axis titles and keeps each series' ink and markers.
#test
{
    let source = """
        <c:chartSpace><c:chart>
          <c:title><c:tx><c:rich><a:p><a:r><a:t>Weekly report</a:t></a:r></a:p></c:rich></c:tx></c:title>
          <c:plotArea>
            <c:lineChart><c:grouping val="standard"/>
              <c:ser><c:idx val="1"/><c:order val="0"/><c:tx><c:v>Observed</c:v></c:tx>
                <c:spPr><a:ln w="28575"><a:solidFill><a:srgbClr val="58ADCB"/></a:solidFill></a:ln></c:spPr>
                <c:val><c:numLit><c:pt idx="0"><c:v>1</c:v></c:pt><c:pt idx="1"><c:v>5</c:v></c:pt></c:numLit></c:val>
              </c:ser>
              <c:ser><c:idx val="0"/><c:order val="1"/><c:tx><c:v>Expected</c:v></c:tx>
                <c:spPr><a:ln><a:noFill/></a:ln></c:spPr>
                <c:marker><c:symbol val="none"/></c:marker>
                <c:val><c:numLit><c:pt idx="0"><c:v>3</c:v></c:pt><c:pt idx="1"><c:v>6</c:v></c:pt></c:numLit></c:val>
              </c:ser><c:marker val="1"/>
            </c:lineChart>
            <c:catAx><c:title><c:tx><c:rich><a:p><a:r><a:t>Week</a:t></a:r></a:p></c:rich></c:tx></c:title></c:catAx>
            <c:valAx><c:title><c:tx><c:rich><a:p><a:r><a:t>Hours</a:t></a:r></a:p></c:rich></c:tx></c:title><c:majorGridlines/></c:valAx>
          </c:plotArea>
        </c:chart></c:chartSpace>"""
    let theme  = Package.OfficeTheme.defaults()
    let chart  = Xlsx.WorksheetChart.parse(source, [], 0, ref theme)
    Swag.require(chart.line and
                 chart.title == "Weekly report" and
                 chart.categoryTitle == "Week" and
                 chart.valueTitle == "Hours")
    Swag.require(chart.categories.count == 2 and chart.categories[0] == "1" and chart.categories[1] == "2")
    Swag.require(chart.series[0].curveVisible and
                 chart.series[0].curveWidth == 3 and
                 chart.series[0].color == 0xFF58ADCB)
    Swag.require(chart.series[0].curveMarker.kind == .Square and chart.series[1].curveMarker.kind == .None)
    Swag.require(not chart.series[1].curveVisible and chart.series[1].color == 0xFF4F81BD)
}

// A three-dimensional pie retains themed gradient stops and paints the shaded front wall.
#test
{
    let source = """
        <c:chartSpace><c:chart>
          <c:view3D><c:rotX val="30"/><c:rotY val="35"/><c:depthPercent val="120"/></c:view3D>
          <c:plotArea>
            <c:pie3DChart><c:varyColors val="1"/><c:ser>
              <c:dPt><c:idx val="0"/><c:spPr>
                <a:gradFill><a:gsLst>
                  <a:gs pos="0"><a:srgbClr val="A02020"><a:tint val="75000"/></a:srgbClr></a:gs>
                  <a:gs pos="50000"><a:srgbClr val="A02020"/></a:gs>
                  <a:gs pos="100000"><a:srgbClr val="A02020"><a:shade val="80000"/></a:srgbClr></a:gs>
                </a:gsLst><a:lin ang="5400000"/></a:gradFill>
              </c:spPr></c:dPt>
              <c:dPt><c:idx val="1"/><c:spPr><a:solidFill><a:srgbClr val="38945C"/></a:solidFill></c:spPr></c:dPt>
              <c:val><c:numLit><c:pt idx="0"><c:v>20</c:v></c:pt><c:pt idx="1"><c:v>80</c:v></c:pt></c:numLit></c:val>
            </c:ser></c:pie3DChart>
          </c:plotArea>
        </c:chart><c:spPr><a:solidFill><a:srgbClr val="E2EDD5"/></a:solidFill><a:ln><a:noFill/></a:ln></c:spPr></c:chartSpace>"""
    let theme  = Package.OfficeTheme.defaults()
    var chart  = Xlsx.WorksheetChart.parse(source, [], 0, ref theme)
    Swag.require(chart.pie == .Depth and
                 chart.depthAngle == 30 and
                 chart.depthRotation == 35 and
                 chart.depthPercent == 120)
    Swag.require(chart.background == 0xFFE2EDD5 and chart.frame == 0)
    let gradient = ref chart.series[0].pointGradients[0].gradient
    Swag.require(gradient.angle == 90 and gradient.stops.count == 3)
    Swag.require(gradient.stops[0].color.argb != gradient.stops[1].color.argb and gradient.stops[1].color.argb == 0xFFA02020)

    var host: HeadlessHost
    let window  = framedViewerWindow(ref host, scopeTestFixturePath("xlsx/monthly-budget.xlsx"), true, width: 1200, height: 900)
    let panel   = assume cast(*Xlsx.Panel, window.currentView)
    let grid    = unwrap panel.grid
    let picture = ref grid.sheet!.pictures[0]
    picture.chart = #move chart
    let bounds = picture.bounds(grid)
    let data   = grid.dataRect()
    let corner = grid.localToSurface(Math.Point{bounds.x + data.x, bounds.y + data.y})
    let frame  = host.render(window)

    let green  = Color.fromArgb(0xFF38945C)
    let shadow = Color.darker(green, 0.21)
    var top    = false
    var front  = false
    Swag.require(frame.pixelColor(cast(s32, corner.x + 3), cast(s32, corner.y + 3)).argb == 0xFFE2EDD5)
    for dy in 20 until cast(s32, bounds.height - 20)
    {
        for dx in 20 until cast(s32, bounds.width - 20)
        {
            let ink = frame.pixelColor(cast(s32, corner.x) + dx, cast(s32, corner.y) + dy)
            top   = top or ink == green
            front = front or (ink == shadow and cast(f32, dy) > bounds.height * 0.55)
        }
    }

    Swag.require(top and front)
}

// A three-dimensional line chart draws each saved numeric series as a filled depth ribbon.
#test
{
    let source = """
        <c:chartSpace><c:chart>
          <c:view3D><c:rotX val="15"/><c:rotY val="20"/></c:view3D>
          <c:plotArea>
            <c:line3DChart><c:grouping val="standard"/>
              <c:ser><c:idx val="0"/><c:spPr><a:solidFill><a:srgbClr val="A63142"/></a:solidFill><a:ln><a:noFill/></a:ln></c:spPr>
                <c:val><c:numLit><c:pt idx="0"><c:v>2</c:v></c:pt><c:pt idx="1"><c:v>4</c:v></c:pt><c:pt idx="2"><c:v>3</c:v></c:pt></c:numLit></c:val>
              </c:ser>
              <c:ser><c:idx val="1"/><c:spPr><a:solidFill><a:srgbClr val="326197"/></a:solidFill></c:spPr>
                <c:val><c:numLit><c:pt idx="0"><c:v>7</c:v></c:pt><c:pt idx="1"><c:v>5</c:v></c:pt><c:pt idx="2"><c:v>8</c:v></c:pt></c:numLit></c:val>
              </c:ser>
            </c:line3DChart><c:valAx><c:majorGridlines/></c:valAx>
          </c:plotArea>
        </c:chart></c:chartSpace>"""
    let theme  = Package.OfficeTheme.defaults()
    var chart  = Xlsx.WorksheetChart.parse(source, [], 0, ref theme)
    Swag.require(chart.line3D and chart.depthAngle == 15 and chart.depthRotation == 20)
    Swag.require(chart.series.count == 2 and chart.categories.count == 3 and chart.categories[2] == "3")
    Swag.require(chart.series[0].color == 0xFFA63142 and chart.series[0].outline == 0)

    var host: HeadlessHost
    let window  = framedViewerWindow(ref host, scopeTestFixturePath("xlsx/monthly-budget.xlsx"), true, width: 1200, height: 900)
    let panel   = assume cast(*Xlsx.Panel, window.currentView)
    let grid    = unwrap panel.grid
    let picture = ref grid.sheet!.pictures[0]
    picture.chart = #move chart
    let bounds = picture.bounds(grid)
    let data   = grid.dataRect()
    let corner = grid.localToSurface(Math.Point{bounds.x + data.x, bounds.y + data.y})
    let frame  = host.render(window)

    var red  = 0_u64
    var blue = 0_u64
    for dy in 20 until cast(s32, bounds.height - 20)
    {
        for dx in 20 until cast(s32, bounds.width - 20)
        {
            let ink = frame.pixelColor(cast(s32, corner.x) + dx, cast(s32, corner.y) + dy).argb
            if ink == 0xFFA63142
            {
                red += 1
            }
            else if ink == 0xFF326197
            {
                blue += 1
            }
        }
    }

    Swag.require(red > 300 and blue > 300)
}

// Excel saves a title shell and enables the automatic label for a single named series.
#test
{
    const Series = """
        <c:plotArea><c:lineChart><c:ser><c:tx><c:v>Revenue</c:v></c:tx>
          <c:val><c:numLit><c:pt idx='0'><c:v>12</c:v></c:pt></c:numLit></c:val>
        </c:ser></c:lineChart></c:plotArea></c:chart>"""
    let theme   = Package.OfficeTheme.defaults()
    let enabled = Xlsx.WorksheetChart.parse(Format.toString("%\n%", "<c:chart><c:title><c:layout/></c:title><c:autoTitleDeleted val='0'/>", Series), [], 0, ref theme)
    let deleted = Xlsx.WorksheetChart.parse(Format.toString("%\n%", "<c:chart><c:title/><c:autoTitleDeleted val='1'/>", Series), [], 0, ref theme)
    Swag.require(enabled.title == "Revenue" and deleted.title.isEmpty())
}

// Counts the pixels of one color inside the frame of a sheet picture.
func chartInk(frame: Pixel.Image, grid: *Xlsx.Grid, color: u32, index: u64)->u64
{
    let bounds = grid.sheet!.pictures[index].bounds(grid)
    let first  = grid.localToSurface(Math.Point{bounds.x, bounds.y})
    let last   = grid.localToSurface(Math.Point{bounds.right(), bounds.bottom()})
    var result = 0_u64
    for y in cast(s32, Math.max(first.y, 0)) until cast(s32, Math.min(last.y, cast(f32, frame.height)))
    {
        for x in cast(s32, Math.max(first.x, 0)) until cast(s32, Math.min(last.x, cast(f32, frame.width)))
        {
            if frame.pixelColor(x, y).argb == color
            {
                result += 1
            }
        }
    }

    return result
}

// Saved smoothing, data label formats and the left and top legends of the chart-legends workbook.
#test
{
    let workbook = expect Xlsx.Workbook.load(scopeTestFixturePath("xlsx/chart-legends.xlsx"))
    let pictures = ref workbook.sheets[0].pictures
    Swag.require(pictures.count == 3)

    let lines = ref pictures[0].chart
    Swag.require(lines.legend and
                 lines.legendOnLeft() and
                 not lines.legendOnRight() and
                 lines.legendPosition == 'l')
    Swag.require(lines.series.count == 2 and lines.series[0].smooth and not lines.series[1].smooth)

    let columns = ref pictures[1].chart
    Swag.require(columns.legendOnLeft() and columns.series[0].labels and columns.series[1].labels)
    Swag.require(columns.series[0].labelFormat.code == "$#,##0" and columns.series[1].labelFormat.code == "$#,##0")
    Swag.require(columns.seriesLabel(columns.series[0], 1200, true) == "$1,200")
    Swag.require(lines.seriesLabel(lines.series[0], 1200, false) == "1200")

    let scatter = ref pictures[2].chart
    Swag.require(scatter.legendOnTop() and
                 not scatter.legendOnRight() and
                 scatter.series[0].smooth and
                 scatter.series[0].curveVisible)
}

// Column and line groups share the category axis; a group on other axis identifiers keeps its own scale.
#test
{
    let path     = scopeTestFixturePath("xlsx/chart-combos.xlsx")
    let workbook = expect Xlsx.Workbook.load(path)
    let pictures = ref workbook.sheets[0].pictures
    Swag.require(pictures.count == 3)

    // Sales columns and a Profit line on the same axis pair keep both legend entries.
    let shared = ref pictures[0].chart
    Swag.require(shared.columns and not shared.line and not shared.secondaryAxis and shared.legendPosition == 'b')
    Swag.require(shared.series.count == 2 and shared.categories.count == 6)
    Swag.require(shared.series[0].name == "Sales" and not shared.series[0].asLine)
    Swag.require(shared.series[1].name == "Profit" and shared.series[1].asLine and not shared.series[1].secondary)
    Swag.require(shared.series[1].curveMarker.kind == .Circle and shared.series[1].curveVisible)
    Swag.require(shared.series[1].values.count == 6 and shared.series[1].values[2] == -50)

    // Stacked columns keep the line out of their totals; the margin axis has its own title and format.
    let stacked = ref pictures[1].chart
    Swag.require(stacked.columns and
                 stacked.stack == .Values and
                 stacked.secondaryAxis and
                 not stacked.secondaryHidden)
    Swag.require(stacked.series.count == 3 and
                 not stacked.series[0].secondary and
                 not stacked.series[1].secondary)
    Swag.require(stacked.series[2].name == "Margin" and stacked.series[2].asLine and stacked.series[2].secondary)
    Swag.require(stacked.axisFormat.code == "$#,##0" and
                 stacked.secondaryFormat.code == "0%" and
                 stacked.secondaryTitle == "Margin")
    Swag.require(stacked.valueTitle.isEmpty())
    let layout = Xlsx.ChartStackLayout.create(stacked.series.toSlice(), 6, stacked.stack)
    Swag.require(layout.maximum == 3350 and layout.minimum == 0)

    let share = ref pictures[2].chart
    Swag.require(share.horizontal and share.stack == .Percent and share.legendPosition == 't')
    Swag.require(share.series.count == 2 and share.series[0].labels and share.series[1].labels)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, true, width: 1300, height: 1000)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    let frame  = host.render(window)

    Swag.require(chartInk(frame, grid, shared.series[0].color, 0) > 600 and chartInk(frame, grid, shared.series[1].color, 0) > 100)
    Swag.require(chartInk(frame, grid, stacked.series[1].color, 1) > 300 and chartInk(frame, grid, stacked.series[2].color, 1) > 100)
}

// Pivot categories and values describe one saved chart even when the source range includes its total row.
#test
{
    var sheets: [1] Xlsx.Sheet
    sheets[0].name     = "Analysis"
    sheets[0].rowCount = 3
    sheets[0].columns.add({})
    for label, index in ["Feb", "Jan", "Total Result"]
    {
        var row = Xlsx.Row{index: cast(u32, index)}
        row.cells.add(Xlsx.Cell{text: label})
        sheets[0].rows.add(#move row)
    }

    let source = """
        <c:chartSpace><c:pivotSource><c:name>Analysis!Months</c:name></c:pivotSource><c:chart>
          <c:plotArea><c:barChart><c:barDir val="col"/><c:grouping val="clustered"/>
            <c:ser><c:tx><c:v>Sales</c:v></c:tx>
              <c:cat><c:strRef><c:f>Analysis!$A$1:$A$3</c:f><c:strCache><c:ptCount val="2"/>
                <c:pt idx="0"><c:v>Jan</c:v></c:pt><c:pt idx="1"><c:v>Feb</c:v></c:pt>
              </c:strCache></c:strRef></c:cat>
              <c:val><c:numLit><c:pt idx="0"><c:v>14</c:v></c:pt><c:pt idx="1"><c:v>11</c:v></c:pt></c:numLit></c:val>
            </c:ser>
          </c:barChart></c:plotArea><c:legend/>
        </c:chart></c:chartSpace>"""
    let theme  = Package.OfficeTheme.defaults()
    let chart  = Xlsx.WorksheetChart.parse(source, sheets, 0, ref theme)
    Swag.require(chart.pivot and chart.columns and chart.legend)
    Swag.require(chart.series[0].values.count == 2 and chart.categories.count == 2)
    Swag.require(chart.categories[0] == "Jan" and chart.series[0].values[0] == 14)
    Swag.require(chart.categories[1] == "Feb" and chart.series[0].values[1] == 11)
}

// A worksheet line crosses a saved zero floor without changing the saved negative points.
#test
{
    let source = """
        <c:chart><c:plotArea>
          <c:lineChart><c:ser>
            <c:spPr><a:ln w="38100"><a:solidFill><a:srgbClr val="D03060"/></a:solidFill></a:ln></c:spPr>
            <c:val><c:numLit>
              <c:pt idx="0"><c:v>20</c:v></c:pt><c:pt idx="1"><c:v>10</c:v></c:pt>
              <c:pt idx="2"><c:v>-10</c:v></c:pt><c:pt idx="3"><c:v>-20</c:v></c:pt>
            </c:numLit></c:val><c:marker><c:symbol val="none"/></c:marker>
          </c:ser><c:axId val="1"/><c:axId val="2"/></c:lineChart>
          <c:catAx><c:axId val="1"/><c:scaling><c:min val="5"/></c:scaling></c:catAx>
          <c:valAx><c:axId val="2"/><c:scaling><c:min val="0"/></c:scaling><c:majorGridlines/>
            <c:tickLblPos val="none"/>
          </c:valAx>
        </c:plotArea></c:chart>"""
    let theme  = Package.OfficeTheme.defaults()
    var chart  = Xlsx.WorksheetChart.parse(source, [], 0, ref theme)
    Swag.require(chart.valueBounds.minimum == 0 and not Math.isFinite(chart.valueBounds.maximum))
    Swag.require(chart.hideValueLabels and chart.gridLines)
    Swag.require(chart.series[0].values[2] == -10 and chart.series[0].values[3] == -20)
    let scale = Xlsx.ChartValueScale.create(chart.valueBounds, -20, 20, .None, false)
    Swag.require(scale.low == 0 and scale.high == 20)

    var host: HeadlessHost
    let window  = framedViewerWindow(ref host, scopeTestFixturePath("xlsx/monthly-budget.xlsx"), true, width: 1200, height: 900)
    let panel   = assume cast(*Xlsx.Panel, window.currentView)
    let grid    = unwrap panel.grid
    let picture = ref grid.sheet!.pictures[0]
    picture.chart = #move chart
    let bounds = picture.bounds(grid)
    let data   = grid.dataRect()
    let corner = grid.localToSurface(Math.Point{bounds.x + data.x, bounds.y + data.y})
    let frame  = host.render(window)

    var lastColoredColumn = 0_s32
    var lastColoredRow    = 0_s32
    for y in 0 until cast(s32, bounds.height)
    {
        for x in 0 until cast(s32, bounds.width)
        {
            if frame.pixelColor(cast(s32, corner.x) + x, cast(s32, corner.y) + y).argb == 0xFFD03060
            {
                lastColoredColumn = Math.max(lastColoredColumn, x)
                lastColoredRow    = Math.max(lastColoredRow, y)
            }
        }
    }

    // The line reaches the floor between the second and third points, then leaves no mark.
    Swag.require(cast(f32, lastColoredColumn) > bounds.width * 0.45 and cast(f32, lastColoredColumn) < bounds.width * 0.60)
    Swag.require(cast(f32, lastColoredRow) > bounds.height - 50 and cast(f32, lastColoredRow) < bounds.height - 40)
}

// A fixed upper bound retains an automatic lower bound; a chart with inconsistent limits falls back to its data.
#test
{
    let capped = Xlsx.ChartValueScale.create({maximum: 7}, -5, 20, .None, false)
    Swag.require(capped.authored and capped.high == 7 and capped.low <= -5)
    let fixed = Xlsx.ChartValueScale.create({minimum: 2, maximum: 7.5}, -5, 20, .None, false)
    let ticks = fixed.divisions()
    Swag.require(fixed.low == 2 and
                 fixed.high == 7.5 and
                 fixed.tickValue(0, ticks) == 7.5 and
                 fixed.tickValue(ticks, ticks) == 2)
    let invalid = Xlsx.ChartValueScale.create({minimum: 10, maximum: 5}, -5, 20, .None, false)
    Swag.require(not invalid.authored and invalid.low <= -5 and invalid.high >= 20)
}

// The tick on zero is exactly zero, although 0.3 is not three times 0.1. Tiny values keep their ticks.
#test
{
    let descending = Xlsx.ChartValueScale{high: 0.3, step: 0.1}
    Swag.require(descending.tickValue(3, 3) == 0)
    let authored = Xlsx.ChartValueScale{low: -0.3, high: 0.3, step: 0.1, authored: true}
    Swag.require(authored.tickValue(3, 6) == 0 and authored.tickValue(6, 6) == -0.3)
    let tiny = Xlsx.ChartValueScale{high: 3e-12, step: 1e-12}
    Swag.require(tiny.tickValue(2, 3) > 0.9e-12)
}

// A column group on a secondary value axis keeps its own cluster, and a group the viewer cannot draw is named in the chart.
#test
{
    let workbook = expect Xlsx.Workbook.load(scopeTestFixturePath("xlsx/chart-groups.xlsx"))
    let pictures = ref workbook.sheets[0].pictures
    Swag.require(pictures.count == 2)

    let columns = ref pictures[0].chart
    Swag.require(columns.columns and
                 columns.secondaryAxis and
                 columns.series.count == 3 and
                 columns.omittedKinds == 0)
    Swag.require(columns.series[0].name == "Sales" and
                 not columns.series[0].secondary and
                 not columns.series[0].asLine)
    Swag.require(columns.series[2].name == "Share" and
                 columns.series[2].secondary and
                 not columns.series[2].asLine)
    Swag.require(columns.secondaryFormat.code == "0%" and columns.secondaryStack == .None)

    // The area group saves one series that no painter draws: the chart keeps its columns and names the omission.
    let area = ref pictures[1].chart
    Swag.require(area.columns and area.series.count == 1 and area.omittedKinds == Xlsx.ChartKindArea)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("xlsx/chart-groups.xlsx"), true, width: 1100, height: 900)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    Swag.require((unwrap panel.grid).sheet!.pictures[1].chart.omittedKinds == Xlsx.ChartKindArea)
    Swag.require(Format.toString(Xlsx.texts().ui_ChartGroupsOmitted, Xlsx.texts().ui_ChartKindArea) == "Not drawn: area groups")
}

// The look of a label, a trendline or an extension never replaces the look of its series, and the parts that are
// left out are kept to be named.
#test
{
    let source = """
        <c:chartSpace><c:chart><c:plotArea>
          <c:barChart><c:barDir val="col"/><c:grouping val="clustered"/>
            <c:ser><c:idx val="0"/>
              <c:spPr><a:gradFill><a:gsLst><a:gs pos="0"><a:srgbClr val="195A82"/></a:gs><a:gs pos="100000"><a:srgbClr val="FFFFFF"/></a:gs></a:gsLst><a:lin ang="0"/></a:gradFill></c:spPr>
              <c:dLbls>
                <c:dLbl><c:idx val="1"/><c:delete val="1"/></c:dLbl>
                <c:spPr><a:pattFill prst="pct50"><a:fgClr><a:srgbClr val="000000"/></a:fgClr><a:bgClr><a:srgbClr val="FFFFFF"/></a:bgClr></a:pattFill><a:ln><a:noFill/></a:ln></c:spPr>
                <c:txPr><a:p><a:pPr><a:defRPr><a:solidFill><a:srgbClr val="C02030"/></a:solidFill></a:defRPr></a:pPr></a:p></c:txPr>
                <c:showVal val="1"/>
                <c:extLst><c:ext><c15:spPr><a:solidFill><a:srgbClr val="00FF00"/></a:solidFill></c15:spPr></c:ext></c:extLst>
              </c:dLbls>
              <c:trendline><c:spPr><a:ln><a:solidFill><a:srgbClr val="FF0000"/></a:solidFill></a:ln></c:spPr><c:trendlineType val="linear"/></c:trendline>
              <c:errBars><c:spPr><a:noFill/></c:spPr></c:errBars>
              <c:val><c:numLit><c:pt idx="0"><c:v>10</c:v></c:pt><c:pt idx="1"><c:v>6</c:v></c:pt></c:numLit></c:val>
            </c:ser>
          </c:barChart>
          <c:spPr><a:noFill/></c:spPr>
        </c:plotArea></c:chart>
        <c:spPr><a:gradFill><a:gsLst><a:gs pos="0"><a:srgbClr val="FFFFFF"/></a:gs><a:gs pos="100000"><a:srgbClr val="808080"/></a:gs></a:gsLst>
          <a:path path="circle"><a:fillToRect l="50000" t="-80000" r="50000" b="180000"/></a:path></a:gradFill></c:spPr>
        </c:chartSpace>
        """
    let theme  = Package.OfficeTheme.defaults()
    let chart  = Xlsx.WorksheetChart.parse(source, [], 0, ref theme)
    let series = ref chart.series[0]
    Swag.require(series.color == 0xFF195A82 and series.gradient.stops.count == 2 and series.labels)
    Swag.require(series.hiddenLabels.count == 1 and series.hiddenLabels[0] == 1)
    Swag.require(series.labelLook.ink == 0xFFC02030 and not series.labelLook.line)
    let shade = Color.fromArgb(series.labelLook.fill)
    Swag.require(shade.r > 120 and shade.r < 135 and shade.r == shade.g and shade.g == shade.b)
    Swag.require(chart.omittedKinds == Xlsx.ChartPartTrendline | Xlsx.ChartPartErrorBars)
    Swag.require(chart.backgroundGradient.stops.count == 2 and chart.backgroundGradient.round)
    Swag.require(Math.abs(chart.backgroundGradient.center.y + 0.8) < 0.001 and chart.backgroundGradient.center.x == 0.5)
}

// The points of a line sit between the ticks or on them, as the value axis states.
#test
{
    const Pattern = "<c:chartSpace><c:chart><c:plotArea><c:lineChart><c:ser><c:val><c:numLit><c:pt idx='0'><c:v>1</c:v></c:pt></c:numLit></c:val></c:ser></c:lineChart><c:valAx><c:crossBetween val='%'/></c:valAx></c:plotArea></c:chart></c:chartSpace>"
    let theme = Package.OfficeTheme.defaults()
    Swag.require(Xlsx.WorksheetChart.parse(Format.toString(Pattern, "between"), [], 0, ref theme).shiftedCategories)
    Swag.require(not Xlsx.WorksheetChart.parse(Format.toString(Pattern, "midCat"), [], 0, ref theme).shiftedCategories)
}
