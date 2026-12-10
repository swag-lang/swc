#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Gui.Testing, Pixel, Viewers

// A worksheet chart may reference cells across sheets and use no cached chart data.
#test
{
    let parts = [
        {part: "xl/workbook.xml", source: "<workbook><sheets><sheet name='Chart' id='s'/><sheet name='Source data' id='a'/></sheets></workbook>"},
        {part: "xl/_rels/workbook.xml.rels", source: """
            <Relationships>
              <Relationship Id='s' Type='local/worksheet' Target='worksheets/chart.xml'/>
              <Relationship Id='a' Type='local/worksheet' Target='worksheets/data.xml'/>
            </Relationships>"""},
        {part: "xl/worksheets/chart.xml", source: "<worksheet><sheetData><row r='2'><c r='B2'><v>1</v></c></row></sheetData><drawing id='d'/></worksheet>"},
        {part: "xl/worksheets/data.xml", source: """
            <worksheet><sheetData>
              <row r='1'><c r='B1' t='inlineStr'><is><t>Population</t></is></c></row>
              <row r='2'><c r='A2'><v>1950</v></c><c r='B2'><v>68.155</v></c></row>
              <row r='3'><c r='A3'><v>1980</v></c></row>
              <row r='4'><c r='A4'><v>2000</v></c><c r='B4'><v>242.31</v></c></row>
              <row r='5'><c r='A5'><v>2023</v></c><c r='B5'><v>408.114</v></c></row>
            </sheetData></worksheet>"""},
        {part: "xl/worksheets/_rels/chart.xml.rels", source: "<Relationships><Relationship Id='d' Type='local/drawing' Target='../drawings/drawing.xml'/></Relationships>"},
        {part: "xl/drawings/drawing.xml", source: """
            <xdr:wsDr>
              <xdr:oneCellAnchor>
                <xdr:from><xdr:col>1</xdr:col><xdr:row>1</xdr:row></xdr:from>
                <xdr:ext cx='3810000' cy='1905000'/>
                <xdr:graphicFrame><a:graphic><a:graphicData><c:chart r:id='c'/></a:graphicData></a:graphic></xdr:graphicFrame>
              </xdr:oneCellAnchor>
            </xdr:wsDr>"""},
        {part: "xl/drawings/_rels/drawing.xml.rels", source: "<Relationships><Relationship Id='c' Type='local/chart' Target='../charts/chart.xml'/></Relationships>"},
        {part: "xl/charts/chart.xml", source: """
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
    Swag.require(values.count == 4 and values[0] == 68.155 and values[3] == 408.114 and not Math.isFinite(values[1]))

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
            painted = painted or frame.pixelColor(x, y) == Color.fromArgb(0xFF4472C4)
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
    let path = scopeTestDataPath("viewer.monthly-budget.xlsx")
    let archive = expect Archive.Zip.load(path)
    let parts = Package.PartReader{path, ref archive, "", ""}
    let source = expect parts.text("xl/charts/chart1.xml")
    let themeSource = expect parts.text("xl/theme/theme1.xml")
    var theme = Package.OfficeTheme.defaults()
    theme.read(themeSource)
    let cached = Xlsx.WorksheetChart.parse(source, [], 0, ref theme)
    Swag.require(cached.columns and cached.transparent and cached.gapWidth == 37)
    Swag.require(cached.categories.count == 2 and cached.categories[0] == "Income" and cached.categories[1] == "Expenses")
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
    Swag.require(grid.sheet!.pictures.count == 1)
    let bounds = grid.sheet.pictures[0].bounds(grid)
    let cellRect = grid.cellRect({10, 4}, {10, 4})
    let point = grid.localToSurface(Math.Point{cellRect.x + 6, cellRect.y + 17.5})
    Swag.require(Math.abs(bounds.width - 500) < 70 and Math.abs(bounds.height - 370) < 60)
    let frame = host.render(window)
    let income = frame.pixelColor(cast(s32, point.x + 150), cast(s32, point.y + 225))
    let expenses = frame.pixelColor(cast(s32, point.x + 360), cast(s32, point.y + 225))
    Swag.require(income.argb == series.pointColors[0] and expenses == light)
}
