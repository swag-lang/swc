#global internal
#global namespace Viewers.Ods

using Core

private const ChartPointLimit = 4096
private const ChartLabelLimit = 1024

private struct ChartCell
{
    text:  String
    value: f64 = Swag.F64.NaN
}

private struct LineStyle
{
    name:         String
    color:        u32
    width:        f32  = 2
    marker:       Xlsx.ChartMarker
    stroke:       bool = true
    seriesInRows: bool
    fill:         u32
    gapWidth:     u32  = Swag.U32.Max
    overlap:      s32  = Swag.S32.Max
    dataStyle:    String
    stack:        Xlsx.ChartStack
    vertical:     bool
    labels:       bool
    labelPlace:   u8
    smooth:       bool
    labelStyle:   bool     // The labels carry a number style of their own instead of the source's.
    arrow:        bool     // A floating line ends in an arrow head (`draw:marker-end`).
    centered:     bool     // The text of a floating frame is centered horizontally.
    middle:       bool     // The text of a floating frame is centered vertically.
    percent:      bool     // The labels show the share of a pie slice.
    category:     bool     // The labels show the category of a pie slice.
    reversed:     bool     // The axis runs backwards (`chart:reverse-direction`).
    startAngle:   u32      // Where a pie starts, in degrees clockwise from the top.
    shifted:      bool     // The category axis puts its points between the tick marks (`loext:major-origin` 0.5).
}

// Calc's automatic series palette, used when a series has no saved color.
private const SeriesPalette = [0xFF004586_u32, 0xFFFF420E_u32, 0xFFFFD320_u32, 0xFF579D1C_u32,
                               0xFF7E0021_u32, 0xFF83CAFF_u32, 0xFF314004_u32, 0xFFAECF00_u32]

func chartLength(value: string)->struct {pixels: f32, valid: bool}
{
    let size = Odf.canvasPoints(value)
    return {cast(f32, size.value * 4 / 3), size.valid}
}

// Only the saved paragraph belongs to the label. Draw descriptions may contain cell references.
private func chartText(scan: *Package.Scanner, first: *const Package.Token)->String fail
{
    var result: #returntype = first.attribute("string-value") orelse ""
    if result.count > ChartLabelLimit
    {
        fail Errors.UnsupportedFormatError{}
    }

    if first.empty
    {
        return result
    }

    var token: Package.Token
    var depth     = 1_u32
    var paragraph = 0_u32
    var seen      = false
    while depth and scan.next(ref token)
    {
        if token.kind == .Start and not token.empty
        {
            depth += 1
            if depth == 2 and token.isElement("p")
            {
                if seen
                {
                    if result.count >= ChartLabelLimit
                    {
                        fail Errors.UnsupportedFormatError{}
                    }

                    result += " "
                }
                else
                {
                    result.clear()
                }

                seen      = true
                paragraph = depth
            }
        }
        else if token.kind == .Text and paragraph
        {
            result += token.text
            if result.count > ChartLabelLimit
            {
                fail Errors.UnsupportedFormatError{}
            }
        }
        else if token.kind == .End
        {
            if paragraph == depth
            {
                paragraph = 0
            }

            depth -= 1
        }
    }

    return result
}

private func readLineStyle(scan: *Package.Scanner, first: *const Package.Token)->LineStyle
{
    var result: #returntype = {name: first.attribute("name") orelse "", dataStyle: first.attribute("data-style-name") orelse ""}
    if first.empty
    {
        return result
    }

    var token: Package.Token
    while scan.next(ref token)
    {
        if token.kind == .End and token.isElement("style")
        {
            break
        }

        if token.kind != .Start
        {
            continue
        }

        if token.isElement("graphic-properties")
        {
            let color = Odf.rgb(token.attribute("stroke-color") orelse "")
            let width = chartLength(token.attribute("stroke-width") orelse "")
            result.color    = Xlsx.drawingHexColor(color)
            result.fill     = Xlsx.drawingHexColor(Odf.rgb(token.attribute("fill-color") orelse ""))
            result.stroke   = token.attribute("stroke") != "none"
            result.arrow    = token.attribute("marker-end") != null
            result.centered = token.attribute("textarea-horizontal-align") == "center"
            result.middle   = token.attribute("textarea-vertical-align") == "middle"
            if token.attribute("fill") == "none"
            {
                result.fill = 0
            }

            if width.valid and width.pixels > 0
            {
                result.width = Math.min(width.pixels, 24)
            }
        }
        else if token.isElement("chart-properties")
        {
            result.marker.kind  = .None
            result.seriesInRows = token.attribute("data-row-source") == "rows"
            result.gapWidth     = Math.min(500, catch StrConv.toU32(token.attribute("gap-width") orelse "") orelse 100)
            result.overlap      = Math.clamp(catch StrConv.toS32(token.attribute("overlap") orelse "") orelse 0, -100, 100)

            result.vertical = token.attribute("vertical") == "true"
            result.stack    = token.attribute("percentage") == "true" ? .Percent : token.attribute("stacked") == "true" ? .Values : .None
            let shown = token.attribute("data-label-number")
            result.labels   = shown == "value" or shown == "value-and-percentage"
            result.percent  = shown == "percentage" or shown == "value-and-percentage"
            result.category = token.attribute("data-label-text") == "true"
            result.reversed = token.attribute("reverse-direction") == "true"

            // Calc counts the angle of the first slice counter-clockwise from the right, 90 degrees by default.
            let angle = Math.clamp(catch StrConv.toS32(token.attribute("angle-offset") orelse "") orelse 90, -360, 360)
            result.startAngle = cast(u32, (450 - angle) % 360)
            result.smooth     = token.attribute("interpolation") == "cubic-spline" or token.attribute("interpolation") == "b-spline"
            result.labelStyle = token.attribute("link-data-style-to-source") == "false"
            result.shifted    = token.attribute("major-origin") == "0.5"
            switch token.attribute("label-position") orelse ""
            {
            case "outside":     result.labelPlace = 'o'_u8
            case "center":      result.labelPlace = 'c'_u8
            case "inside":      result.labelPlace = 'i'_u8
            case "near-origin": result.labelPlace = 'b'_u8
            }

            if token.attribute("symbol-type") == "named-symbol"
            {
                switch token.attribute("symbol-name") orelse ""
                {
                case "square":  result.marker.kind = .Square
                case "diamond": result.marker.kind = .Diamond
                case "circle":  result.marker.kind = .Circle
                case "arrow-up", "arrow-down": result.marker.kind = .Triangle
                }

                let size = chartLength(token.attribute("symbol-width") orelse "")
                if size.valid and size.pixels > 0
                {
                    result.marker.size = Math.min(size.pixels, 24)
                }
            }
        }
    }

    return result
}

private func chartRepeat(token: *const Package.Token, name: string, limit: u64)->u64 fail
{
    let count = catch StrConv.toU64(token.attribute(name) orelse "1") orelse 0
    if not count or count > limit
    {
        fail Errors.UnsupportedFormatError{}
    }

    return count
}

private func readChartRow(scan: *Package.Scanner, columns: u64)->Array!{ChartCell} fail
{
    var result: #returntype
    var token:  Package.Token
    while scan.next(ref token)
    {
        if token.kind == .End and token.isElement("table-row")
        {
            break
        }

        if token.kind != .Start or (not token.isElement("table-cell") and not token.isElement("covered-table-cell"))
        {
            continue
        }

        let repeat = try chartRepeat(ref token, "number-columns-repeated", columns - result.count)
        let value  = catch StrConv.toF64(token.attribute("value") orelse "") orelse Swag.F64.NaN
        let text   = try chartText(scan, ref token)
        for _ in repeat
        {
            result.add(ChartCell{text, value})
        }
    }

    result.resize(columns)
    return result
}

// Calc stores series vertically. Empty cached positions, including the tail, occupy category slots.
private func readChartCache(scan: *Package.Scanner, chart: *Xlsx.WorksheetChart)->bool fail
{
    var token: Package.Token
    var header  = false
    var finite  = false
    let columns = chart.series.count + 1
    while scan.next(ref token)
    {
        if token.kind == .End and token.isElement("table")
        {
            break
        }

        if token.isElement("table-header-rows")
        {
            header = token.kind == .Start and not token.empty
        }
        else if token.kind == .Start and token.isElement("table-row")
        {
            let repeat = try chartRepeat(ref token, "number-rows-repeated", ChartPointLimit - chart.categories.count)
            let row    = token.empty ? Array!{ChartCell}{} : try readChartRow(scan, columns)
            if header
            {
                if row.count
                {
                    for ref series, index in chart.series
                    {
                        series.name = chart.retainText(row[index + 1].text)
                    }
                }
            }
            else
            {
                let category = row.count ? chart.retainText(row[0].text) : ""
                for _ in repeat
                {
                    chart.categories.add(category)
                    for ref series, index in chart.series
                    {
                        let value = row.count ? row[index + 1].value : Swag.F64.NaN
                        series.values.add(value)
                        finite = finite or Math.isFinite(value)

                        // A scatter chart reads its horizontal positions from the first column, the shared domain.
                        if chart.scatter != .None
                        {
                            series.xValues.add(row.count ? row[0].value : Swag.F64.NaN)
                        }
                    }
                }
            }
        }
    }

    return finite
}

private func isClass(kind, name: string)->bool => kind == name or
                                                  (kind.count > name.count and
                                                   Utf8.endsWith(kind, name) and
                                                   kind[kind.count - name.count - 1] == ':'_u8)

private func isLine(kind: string)->bool => isClass(kind, "line")

private func isBar(kind: string)->bool => isClass(kind, "bar")

private func isArea(kind: string)->bool => isClass(kind, "area")

private func isRound(kind: string)->bool => isClass(kind, "circle") or isClass(kind, "ring")

private func isScatter(kind: string)->bool => isClass(kind, "scatter")

private func applyBarSpacing(chart: *Xlsx.WorksheetChart, style: *const LineStyle)
{
    if style.gapWidth != Swag.U32.Max
    {
        chart.gapWidth = style.gapWidth
    }

    if style.overlap != Swag.S32.Max
    {
        chart.overlap = style.overlap
    }
}

// Reads the cached projection of a line, column, area, pie, ring or scatter chart, with stacked, percentage and
// horizontal bars, a line group over the columns, a secondary value axis and one shared domain
// for the scatter series; other chart classes stay omitted.
private func readEmbeddedChart(source: string)->Xlsx.WorksheetChart fail
{
    var chart: Xlsx.WorksheetChart
    chart.calcScale = true
    var styles: Array!{LineStyle}
    var data:   DataStyles
    data.read(source)
    var bars    = false
    var scatter = false
    var round   = false
    var started = false
    var domain: String     // The cell range of the scatter series' shared horizontal values.
    chart.gapWidth = 100
    var pointIndex = 0_u64
    var scan       = Package.Scanner.create(source)
    var token: Package.Token
    var axis:  String
    var serial     = false
    var cached     = false
    var afterPlot  = false     // The lines and frames saved after the plot area float over the chart.
    var frame: Xlsx.ChartCallout
    var framed     = false
    var smooth     = false     // Calc's cubic-spline interpolation on the plot area smooths every line series.
    while scan.next(ref token)
    {
        if token.kind == .End and token.isElement("axis")
        {
            axis.clear()
        }

        if token.kind == .End and token.isElement("plot-area")
        {
            afterPlot = true
        }

        if token.kind != .Start
        {
            continue
        }

        if token.isElement("style") and
           (token.attribute("family") == "chart" or token.attribute("family") == "graphic") and
           not started
        {
            if styles.count >= 128
            {
                return {}
            }

            styles.add(readLineStyle(ref scan, ref token))
        }
        else if token.isElement("chart") and token.attribute("class") != null
        {
            let kind = token.attribute("class") orelse ""
            chart.line    = isLine(kind)
            bars          = isBar(kind)
            scatter       = isScatter(kind)
            chart.columns = bars
            chart.area    = isArea(kind)
            round         = isRound(kind)
            started       = true
            if round
            {
                chart.pie           = isClass(kind, "ring") ? .Doughnut : .Pie
                chart.pieReversed   = true
                chart.pieVaryColors = true
                for index in chart.pieColors.count
                {
                    chart.pieColors[index] = SeriesPalette[index % SeriesPalette.count]
                }
            }

            if scatter
            {
                chart.scatter = .LinesAndMarkers
            }

            for style in styles where style.name == token.attribute("style-name") and not style.stroke
            {
                chart.frame = 0
                break
            }

            if (not chart.line and not bars and not scatter and not chart.area and not round) or token.empty
            {
                return {}
            }
        }
        else if started
        {
            if token.isElement("wall")
            {
                for style in styles where style.name == token.attribute("style-name") and style.fill
                {
                    // The grid lines of the painter would vanish on a wall of their own gray.
                    chart.plotFill = style.fill == 0xFFD9D9D9 ? 0 : style.fill
                    break
                }
            }

            if afterPlot and (token.isElement("line") or token.isElement("frame"))
            {
                var callout: Xlsx.ChartCallout
                let name = token.attribute("style-name") orelse ""
                for ref style in styles where style.name == name
                {
                    callout.color    = style.color ? style.color : 0xFF000000
                    callout.width    = style.width
                    callout.fill     = style.fill
                    callout.border   = style.stroke
                    callout.centered = style.centered
                    callout.middle   = style.middle
                    callout.arrow    = style.arrow ? 9 : 0
                    break
                }

                if token.isElement("line")
                {
                    callout.line   = true
                    callout.start  = {chartLength(token.attribute("x1") orelse "").pixels, chartLength(token.attribute("y1") orelse "").pixels}
                    callout.finish = {chartLength(token.attribute("x2") orelse "").pixels, chartLength(token.attribute("y2") orelse "").pixels}
                    if chart.callouts.count < 64
                    {
                        chart.callouts.add(callout)
                    }
                }
                else
                {
                    callout.box = {chartLength(token.attribute("x") orelse "").pixels, chartLength(token.attribute("y") orelse "").pixels,
                                   chartLength(token.attribute("width") orelse "").pixels, chartLength(token.attribute("height") orelse "").pixels}
                    frame  = callout
                    framed = not token.empty
                }
            }
            else if framed and token.isElement("text-box")
            {
                framed = false
                let text = try chartText(ref scan, ref token)
                if not text.isEmpty() and chart.callouts.count < 64
                {
                    frame.texts.add(text)
                    chart.callouts.add(frame)
                }
            }
            else if token.isElement("plot-area")
            {
                serial = (token.attribute("data-row-source") orelse "columns") == "columns"
                let name = token.attribute("style-name") orelse ""
                for ref style in styles where style.name == name
                {
                    if bars
                    {
                        chart.stack      = style.stack
                        chart.horizontal = style.vertical
                        chart.columns    = not style.vertical
                    }
                    else if chart.area
                    {
                        chart.stack = style.stack
                    }
                    else if round
                    {
                        chart.pieRotation = style.startAngle
                    }

                    applyBarSpacing(ref chart, style)
                    smooth = style.smooth
                    if style.seriesInRows
                    {
                        serial = false
                    }

                    break
                }
            }
            else if token.isElement("axis")
            {
                axis = token.empty ? "" : (token.attribute("dimension") orelse "")
                let secondary = axis == "y" and token.attribute("name") == "secondary-y"
                if secondary
                {
                    axis = "y2"
                }

                // Calc stores the bar spacing on the primary value axis style, with the number style of the labels.
                let name = token.attribute("style-name") orelse ""
                for ref style in styles where style.name == name
                {
                    if not secondary
                    {
                        applyBarSpacing(ref chart, style)
                    }

                    if round
                    {
                        // The value axis turns the slices and the category axis orders the rings.
                        if axis == "y"
                        {
                            chart.pieReversed = not style.reversed
                        }
                        else if axis == "x"
                        {
                            chart.pieOuterFirst = style.reversed
                        }

                        break
                    }

                    if axis == "x"
                    {
                        chart.shiftedCategories = chart.line and style.shifted
                    }

                    if axis != "x" and style.dataStyle.count
                    {
                        let code = data.code(style.dataStyle.toString())
                        if secondary
                        {
                            chart.secondaryFormat.code = code
                        }
                        else if scatter
                        {
                            chart.yAxis.format.code = code
                        }
                        else
                        {
                            chart.axisFormat.code = code
                        }
                    }

                    if axis == "x" and scatter and style.dataStyle.count
                    {
                        chart.xAxis.format.code = data.code(style.dataStyle.toString())
                    }

                    break
                }
            }
            else if token.isElement("grid") and axis == "y"
            {
                chart.gridLines  = true
                chart.yAxis.grid = true
            }
            else if token.isElement("grid") and axis == "x"
            {
                chart.xAxis.grid = true
            }
            else if token.isElement("domain") and scatter
            {
                let range = token.attribute("cell-range-address") orelse ""
                if not domain.isEmpty() and domain != range
                {
                    return {}     // Series with their own horizontal values are not read.
                }

                domain = range
            }
            else if token.isElement("subtitle")
            {
                chart.subtitle = try chartText(ref scan, ref token)
            }
            else if token.isElement("title")
            {
                let label = try chartText(ref scan, ref token)
                switch axis.toString()
                {
                case "x" where scatter: chart.xAxis.title = label
                case "y" where scatter: chart.yAxis.title = label
                case "x":               chart.categoryTitle = label
                case "y":               chart.valueTitle = label
                case "y2":              chart.secondaryTitle = label
                case "":                chart.title = label
                }
            }
            else if token.isElement("legend")
            {
                chart.legend = true
                switch token.attribute("legend-position")
                {
                case "bottom": chart.legendPosition = 'b'
                case "top":    chart.legendPosition = 't'
                case "start":  chart.legendPosition = 'l'
                default:       chart.legendPosition = 'r'
                }

                if token.attribute("legend-expansion") == "custom"
                {
                    let x      = chartLength(token.attribute("x") orelse "")
                    let y      = chartLength(token.attribute("y") orelse "")
                    let width  = chartLength(token.attribute("width") orelse "")
                    let height = chartLength(token.attribute("height") orelse "")
                    if x.valid and
                       y.valid and
                       width.valid and
                       height.valid and
                       width.pixels > 0 and
                       height.pixels > 0
                    {
                        chart.legendPosition = 'm'
                        chart.legendBox      = {x.pixels, y.pixels, width.pixels, height.pixels}
                    }
                }
            }
            else if token.isElement("series")
            {
                let kind   = token.attribute("class") orelse ""
                let asLine = bars and kind.count and isLine(kind)
                if chart.series.count >= Xlsx.ChartSeriesColors.count or
                   (kind.count and chart.line and not isLine(kind)) or
                   (kind.count and scatter and not isScatter(kind)) or
                   (kind.count and chart.area and not isArea(kind)) or
                   (kind.count and round and not isRound(kind)) or
                   (kind.count and bars and not isBar(kind) and not asLine)
                {
                    return {}
                }

                let name   = token.attribute("style-name") orelse ""
                var series = Xlsx.WorksheetChartSeries{curveVisible: true, curveWidth: 2, asLine: asLine}
                series.secondary    = token.attribute("attached-axis") == "secondary-y"
                chart.secondaryAxis = chart.secondaryAxis or series.secondary
                for ref style in styles where style.name == name
                {
                    series.curveMarker  = style.marker
                    series.curveVisible = style.stroke
                    series.curveWidth   = style.width
                    series.color        = (bars and not asLine) or chart.area or round ? style.fill : style.color
                    series.labels       = style.labels
                    series.labelPlace   = style.labelPlace
                    series.pieLabels    = {value: style.labels, category: style.category, percent: style.percent, present: round}
                    series.smooth       = smooth and (not bars or asLine)
                    if style.labels and style.labelStyle and style.dataStyle.count
                    {
                        series.labelFormat.code = data.code(style.dataStyle.toString())
                    }

                    break
                }

                if not series.color
                {
                    series.color = SeriesPalette[chart.series.count % SeriesPalette.count]
                }

                chart.series.add(#move series)
                pointIndex = 0
            }
            else if token.isElement("data-point") and
                    (bars or round) and
                    not chart.series.isEmpty() and
                    not chart.series[chart.series.count - 1].asLine
            {
                // Individually colored bars; points without a saved fill keep the series color.
                let repeat = Math.min(catch StrConv.toU64(token.attribute("repeated") orelse "1") orelse 1, ChartPointLimit)
                let name   = token.attribute("style-name") orelse ""
                var fill   = 0_u32
                for ref style in styles where style.name == name
                {
                    fill = style.fill
                    break
                }

                if fill and pointIndex + repeat <= ChartPointLimit
                {
                    let colors = ref chart.series[chart.series.count - 1].pointColors
                    colors.resize(Math.max(colors.count, pointIndex + repeat))
                    for offset in repeat
                    {
                        colors[pointIndex + offset] = fill
                    }
                }

                pointIndex += repeat
            }
            else if token.isElement("table") and serial and not token.empty and chart.series.count
            {
                cached = try readChartCache(ref scan, ref chart)
                break
            }
        }
    }

    if chart.pie == .Doughnut
    {
        // Calc gives the hole the thickness of a ring.
        chart.pieHole = cast(u32, 100 / (chart.series.count + 1))
    }

    return cached ? #move chart : Xlsx.WorksheetChart{}
}

// Reads the chart an embedded object holds, or an empty chart. The document's replacement preview is left inert.
func readChartObject(parts: *const Package.PartReader, target: string)->Xlsx.WorksheetChart
    where result from nothing
{
    if Utf8.contains(target, ":") or Utf8.contains(target, "#") or Utf8.contains(target, "?")
    {
        return {}
    }

    let directory = Package.resolvePath("", target)
    if directory.isEmpty()
    {
        return {}
    }

    let path   = Format.toString("%/content.xml", directory)
    let source = catch parts.text(path, required: false, limit: 512 * 1024) orelse ""
    return catch readEmbeddedChart(source) orelse Xlsx.WorksheetChart{}
}
