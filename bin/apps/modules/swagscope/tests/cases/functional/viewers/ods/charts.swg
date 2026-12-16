#global private

using Core, Gui, Gui.Testing, Viewers

// Saved chart data stays separate from cell text and follows its authored cell and offsets.
#test
{
    let worksheet = """
        <document-content><body><spreadsheet><table name="Downloads">
          <table-column style-name="wide"/>
          <table-row style-name="tall"><table-cell><p>Saved values</p></table-cell></table-row>
          <table-row style-name="tall"/><table-row style-name="tall"><table-cell/>
            <table-cell><p>Before</p><frame x="0.25in" y="0.125in" width="4in" height="3in">
              <object href="./Chart One"/><image href="./ObjectReplacements/Chart One"/>
            </frame><p>After</p></table-cell><table-cell><frame x="0" y="0" width="4in" height="3in">
              <object href="https://example.test/Chart"/>
            </frame></table-cell>
          </table-row><table-row number-rows-repeated="1048573"/>
        </table></spreadsheet></body></document-content>"""
    let styles    = """
        <styles><style name="wide" family="table-column"><table-column-properties column-width="1in"/></style>
          <style name="tall" family="table-row"><table-row-properties row-height="0.25in"/></style></styles>"""
    let object    = """
        <document-content><automatic-styles>
          <style name="series" family="chart"><chart-properties symbol-type="named-symbol" symbol-name="diamond"/>
            <graphic-properties stroke-color="#004586" stroke-width="3pt"/></style>
        </automatic-styles><body><chart><chart class="chart:line">
          <title><p>Download totals</p></title><legend legend-position="start"/><plot-area>
            <axis dimension="x"><title><p>Month</p></title></axis>
            <axis dimension="y"><title><p>Count</p></title><grid/></axis><series style-name="series"/>
          </plot-area><table>
            <table-header-rows><table-row><table-cell/><table-cell><p>Release <span>one</span></p><desc>QGIS.A2</desc></table-cell></table-row></table-header-rows>
            <table-rows>
              <table-row><table-cell><p>Month 1</p></table-cell><table-cell value="21"/></table-row>
              <table-row><table-cell><p>Month 2</p></table-cell><table-cell value="15"/></table-row>
              <table-row><table-cell><p>Month 3</p></table-cell><table-cell value="NaN"/></table-row>
              <table-row><table-cell><p>Month 4</p></table-cell><table-cell value="7"/></table-row>
              <table-row number-rows-repeated="14"><table-cell number-columns-repeated="2"/></table-row>
            </table-rows>
          </table></chart></chart></body></document-content>"""
    let parts     = [{name: "mimetype", value: "application/vnd.oasis.opendocument.spreadsheet"},
                     {name: "content.xml", value: worksheet},
                     {name: "styles.xml", value: styles},
                     {name: "Chart One/content.xml", value: object}]
    var entries: Array!{ZipFixtureEntry}
    for ref part in parts
    {
        var entry: ZipFixtureEntry
        entry.name = part.name
        entry.plain.add(part.value)
        entry.packed = entry.plain
        entries.add(#move entry)
    }

    let path = tempFilePath("scope-ods-line-chart-", ".ods")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, buildZipEntries(entries.toSlice()).toSlice())

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, true, width: 900, height: 620)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    let sheet  = unwrap grid.sheet
    Swag.require(sheet.rowCount == 3 and sheet.pictures.count == 1 and sheet.simplifiedStyles)
    Swag.require((unwrap sheet.cellAt({2, 1})).text == "Before\nAfter")
    let picture = ref sheet.pictures[0]
    let chart   = ref picture.chart
    Swag.require(chart.line and chart.legend and chart.legendOnLeft() and chart.gridLines and chart.series.count == 1)
    Swag.require(chart.title == "Download totals" and
                 chart.categoryTitle == "Month" and
                 chart.valueTitle == "Count")
    Swag.require(chart.categories.count == 18 and
                 chart.categories[2] == "Month 3" and
                 not chart.categories[17].count)
    let series = ref chart.series[0]
    Swag.require(series.name == "Release one" and series.color == 0xFF004586 and series.curveWidth == 4)
    Swag.require(series.curveMarker.kind == .Diamond and series.values.count == 18)
    Swag.require(series.values[0] == 21 and
                 not Math.isFinite(series.values[2]) and
                 series.values[3] == 7 and
                 not Math.isFinite(series.values[17]))

    let bounds = picture.bounds(grid)
    Swag.require(bounds == Math.Rectangle{120, 60, 384, 288})
    Swag.require(grid.totalHeight() >= bounds.bottom())
    let body    = grid.dataRect()
    let point   = grid.localToSurface(Math.Point{body.x + bounds.x, body.y + bounds.y})
    let frame   = host.render(window)
    var painted = 0_u64
    for y in 1 until cast(s32, bounds.height - 1)
    {
        for x in 1 until cast(s32, bounds.width - 1)
        {
            if frame.pixelColor(cast(s32, point.x) + x, cast(s32, point.y) + y).argb == series.color
            {
                painted += 1
            }
        }
    }

    Swag.require(painted > 100)
}

// Clustered column charts keep their saved categories, colors and gaps, and an end cell sizes the frame.
#test
{
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("ods/column-charts.ods"), true, width: 1200, height: 700)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    let sheet  = unwrap grid.sheet
    Swag.require(sheet.pictures.count == 2)

    let first = ref sheet.pictures[0].chart
    Swag.require(first.columns and not first.line and first.legend and first.gridLines)
    Swag.require(first.title == "Tenure band vs departures" and
                 first.categoryTitle == "Tenure band" and
                 first.valueTitle == "Crew count")
    Swag.require(first.categories.count == 4 and first.categories[3] == "10+ years")
    Swag.require(first.series.count == 2 and
                 first.series[0].name == "Stayed" and
                 first.series[0].color == 0xFF004586 and
                 first.series[1].name == "Left" and
                 first.series[1].color == 0xFFFF420E)
    Swag.require(first.series[0].values[0] == 210 and first.series[1].values[3] == 21)
    Swag.require(first.gapWidth == 100 and first.overlap == 0)

    // The Yes series has no saved value under Unknown, which leaves a gap.
    let second = ref sheet.pictures[1].chart
    Swag.require(second.categories.count == 3 and second.categories[2] == "Unknown")
    Swag.require(second.series[0].values[2] == 60 and not Math.isFinite(second.series[1].values[2]))

    // The saved 4 x 2 inch extent is stale: the frame ends 0.35 inch into K4 and 3.2 inches into row 4.
    let bounds = sheet.pictures[1].bounds(grid)
    let start  = sheet.pictures[0].bounds(grid)
    Swag.require(Math.abs(bounds.width - 451.2) < 2 and Math.abs(bounds.height - 297.6) < 0.01)
    Swag.require(Math.abs(start.width - 518.4) < 0.01 and Math.abs(start.height - 297.6) < 0.01)
    Swag.require(bounds.x > start.right() and Math.abs(bounds.y - start.y) < 0.01 + 4.8)
}

// Calc's combined column and line groups, secondary axis, stacked and horizontal bars follow the xlsx projection.
#test
{
    let workbook = expect Ods.load(scopeTestFixturePath("ods/chart-combos.ods"))
    let pictures = ref workbook.sheets[0].pictures
    Swag.require(pictures.count == 3)

    let shared = ref pictures[0].chart
    Swag.require(shared.columns and not shared.line and not shared.secondaryAxis and shared.legendPosition == 'b')
    Swag.require(shared.series.count == 2 and shared.series[0].name == "Sales" and not shared.series[0].asLine)
    Swag.require(shared.series[1].name == "Profit" and shared.series[1].asLine and shared.series[1].values[2] == -50)

    // The Margin line belongs to the secondary value axis, which has its own title and percent format.
    let stacked = ref pictures[1].chart
    Swag.require(stacked.columns and stacked.stack == .Values and stacked.secondaryAxis)
    Swag.require(stacked.series.count == 3 and not stacked.series[1].secondary)
    Swag.require(stacked.series[2].name == "Margin" and stacked.series[2].asLine and stacked.series[2].secondary)
    Swag.require(stacked.secondaryTitle == "Margin" and stacked.secondaryFormat.format("0.25").text == "25%")
    Swag.require(stacked.axisFormat.code.count and stacked.valueTitle.isEmpty())

    let share = ref pictures[2].chart
    Swag.require(share.horizontal and not share.columns and share.stack == .Percent and share.legendPosition == 't')
    Swag.require(share.series.count == 2 and share.series[0].labels and share.series[1].labels)
}

// An axis number style and the saved data labels reach the chart, so the budget columns read as $3,750.
#test
{
    let workbook = expect Ods.load(scopeTestFixturePath("ods/monthly-budget.ods"))
    let chart    = ref workbook.sheets[0].pictures[0].chart
    Swag.require(chart.columns and chart.series.count == 1 and chart.series[0].labels)
    Swag.require(chart.valueLabel(3750).toString() == "$3,750")
    Swag.require(chart.series[0].labelPlace == 'o'_u8)
}
