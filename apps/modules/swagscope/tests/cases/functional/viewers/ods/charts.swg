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
    Swag.require(chart.line and
                 chart.legend and
                 chart.legendOnLeft() and
                 chart.gridLines and
                 chart.series.count == 1)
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
    Swag.require(shared.series[1].name == "Profit" and
                 shared.series[1].asLine and
                 shared.series[1].values[2] == -50)

    // The Margin line belongs to the secondary value axis, which has its own title and percent format.
    let stacked = ref pictures[1].chart
    Swag.require(stacked.columns and stacked.stack == .Values and stacked.secondaryAxis)
    Swag.require(stacked.series.count == 3 and not stacked.series[1].secondary)
    Swag.require(stacked.series[2].name == "Margin" and stacked.series[2].asLine and stacked.series[2].secondary)
    Swag.require(stacked.secondaryTitle == "Margin" and stacked.secondaryFormat.format("0.25").text == "25%")
    Swag.require(stacked.axisFormat.code.count and stacked.valueTitle.isEmpty())

    let share = ref pictures[2].chart
    Swag.require(share.horizontal and
                 not share.columns and
                 share.stack == .Percent and
                 share.legendPosition == 't')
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

// Calc keeps a margin of 5 percent of the data span beyond an automatic axis end, which Excel's own workbooks do not get here.
#test
{
    let bounds = Xlsx.chartAutoBounds(0, 3350, 500, true)
    Swag.require(bounds.low == 0 and bounds.high == 4000)
    Swag.require(Xlsx.chartAutoBounds(0, 3350, 500, false).high == 3500)
    let mixed = Xlsx.chartAutoBounds(-50, 2100, 500, true)
    Swag.require(mixed.low == -500 and mixed.high == 2500)
    Swag.require(Xlsx.chartAutoBounds(0, 2000, 500, true).high == 2500)

    let workbook = expect Ods.load(scopeTestFixturePath("ods/chart-combos.ods"))
    let xlsx     = expect Xlsx.Workbook.load(scopeTestFixturePath("xlsx/chart-combos.xlsx"))
    Swag.require(workbook.sheets[0].pictures[1].chart.calcScale and not xlsx.sheets[0].pictures[1].chart.calcScale)
}

// Calc's subtitle, hand-placed legend, cubic-spline interpolation and data-label number style are read with the chart.
#test
{
    let workbook = expect Ods.load(scopeTestFixturePath("ods/chart-styles.ods"))
    let pictures = ref workbook.sheets[0].pictures
    Swag.require(pictures.count == 2)

    let smooth = ref pictures[0].chart
    Swag.require(smooth.line and
                 smooth.title == "Smooth sales" and
                 smooth.subtitle == "Fictional monthly figures")
    Swag.require(smooth.series.count == 2 and smooth.series[0].smooth and smooth.series[1].smooth)

    // The legend box is the one Calc saved (8.68 cm, 0.9 cm, 2.8 x 1.5 cm at 96 dpi) and reserves no room beside the plot.
    Swag.require(smooth.legend and
                 smooth.legendPosition == 'm' and
                 smooth.legendIsManual() and
                 not smooth.legendOnRight())
    Swag.require(Math.abs(smooth.legendBox.x - 328.06) < 0.1 and Math.abs(smooth.legendBox.y - 34.02) < 0.1)
    Swag.require(Math.abs(smooth.legendBox.width - 105.83) < 0.1 and Math.abs(smooth.legendBox.height - 56.69) < 0.1)

    // The label format is the labels' own style, not the source's: Calc shows $1,200.
    let bars = ref pictures[1].chart
    Swag.require(bars.columns and bars.series.count == 1 and bars.series[0].labels and not bars.series[0].smooth)
    Swag.require(bars.series[0].labelFormat.code.contains("#,##0") and not bars.series[0].labelFormat.code.contains("[$"))
}

// Calc's scatter charts read their shared domain, symbols, lines and spline through the xlsx scatter projection.
#test
{
    let workbook = expect Ods.load(scopeTestFixturePath("ods/scatter-charts.ods"))
    let pictures = ref workbook.sheets[0].pictures
    Swag.require(pictures.count == 3)

    let lines = ref pictures[0].chart
    Swag.require(lines.scatter == .LinesAndMarkers and not lines.line and not lines.columns and lines.calcScale)
    Swag.require(lines.title == "Dose response" and
                 lines.xAxis.title == "Dose (mg)" and
                 lines.yAxis.title == "Response")
    Swag.require(lines.yAxis.grid and not lines.xAxis.grid and lines.legend and lines.legendOnRight())
    Swag.require(lines.series.count == 2 and
                 lines.series[0].name == "Response" and
                 lines.series[1].name == "Control")
    Swag.require(lines.series[0].xValues.count == 7 and
                 lines.series[0].xValues[0] == 0.5 and
                 lines.series[0].xValues[6] == 3.5)
    Swag.require(lines.series[1].xValues.count == 7 and lines.series[1].values[6] == 4.2)
    Swag.require(lines.series[0].curveVisible and
                 lines.series[0].curveMarker.kind == .Square and
                 lines.series[1].curveMarker.kind == .Diamond)
    Swag.require(not lines.series[0].smooth)

    // Symbols only: Calc saves no stroke, so the series draw no line.
    let points = ref pictures[1].chart
    Swag.require(points.scatter != .None and
                 not points.series[0].curveVisible and
                 not points.series[1].curveVisible)
    Swag.require(not points.legend)

    let curve = ref pictures[2].chart
    Swag.require(curve.series[0].smooth and curve.series[1].smooth and curve.series[0].curveVisible)

    // Calc ends an automatic axis past the data by 5 percent of its span: 7.4 ends at 8, 3.5 at 4 (not 3.5).
    let scale = Xlsx.ScatterScale.create(ref lines.xAxis, 0.5, 3.5, true)
    Swag.require(scale.low == 0 and scale.high == 4)
    Swag.require(Xlsx.ScatterScale.create(ref lines.xAxis, 0, 1, true).high >= 1.2)
    Swag.require(Xlsx.ScatterScale.create(ref lines.xAxis, 0, 1, false).high == 1)
}

// Calc's category axis puts line points at the centers of their slots, and its cubic spline is the natural spline of the values.
#test
{
    let workbook = expect Ods.load(scopeTestFixturePath("ods/chart-styles.ods"))
    let smooth   = ref workbook.sheets[0].pictures[0].chart
    let bars     = ref workbook.sheets[0].pictures[1].chart
    Swag.require(smooth.shiftedCategories and not bars.shiftedCategories)

    // Three points at 0, 1 and 2 with a peak in the middle: the natural spline's middle moment is -1.5 times the bend.
    let moments = Xlsx.naturalSplineMoments([Math.Vector2{0, 0}, Math.Vector2{1, 1}, Math.Vector2{2, 0}])
    Swag.require(moments.count == 3 and
                 moments[0] == 0 and
                 moments[2] == 0 and
                 Math.abs(moments[1] + 3) < 0.000001)

    // A gap ends a run, and a run of two points stays straight.
    let broken = Xlsx.naturalSplineMoments([Math.Vector2{0, 0}, Math.Vector2{1, 1}, Math.Vector2{2, Swag.F32.NaN}, Math.Vector2{3, 0}, Math.Vector2{4, 2}])
    Swag.require(broken.count == 5 and broken[0] == 0 and broken[1] == 0 and broken[3] == 0 and broken[4] == 0)
}

// Calc saves the lines and text frames drawn over a chart after the plot area. They are read as
// floating callouts and never change the plot.
#test
{
    let workbook = expect Ods.load(scopeTestFixturePath("ods/chart-callouts.ods"))
    let pictures = ref workbook.sheets[0].pictures
    Swag.require(pictures.count == 1)

    let chart = ref pictures[0].chart
    Swag.require(chart.line and chart.series.count == 1 and chart.title == "Release downloads")
    Swag.require(chart.callouts.count == 2)

    let frame = ref chart.callouts[0]
    Swag.require(not frame.line and frame.texts.count == 1 and frame.texts[0] == "1.8 released")
    Swag.require(frame.centered and frame.middle and frame.border and frame.fill == 0xFFFFF2CC)
    Swag.require(Math.abs(frame.box.x - 302.2) < 1 and Math.abs(frame.box.width - 136) < 1)

    let arrow = ref chart.callouts[1]
    Swag.require(arrow.line and arrow.arrow > 0 and arrow.color == 0xFFC0392B)
    Swag.require(Math.abs(arrow.start.x - 272) < 1 and Math.abs(arrow.finish.y - 121) < 1)
}
