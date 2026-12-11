#global if #command == Swag.CompilerCommand.Test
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
          <title><p>Download totals</p></title><legend legend-position="end"/><plot-area>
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
    Swag.require(chart.line and chart.legend and chart.gridLines and chart.series.count == 1)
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
