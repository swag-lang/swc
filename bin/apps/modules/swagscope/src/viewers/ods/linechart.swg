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
}

private func chartLength(value: string)->{pixels: f32, valid: bool}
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
    var result: #returntype = {name: first.attribute("name") orelse ""}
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
            result.color  = Xlsx.drawingHexColor(color)
            result.stroke = token.attribute("stroke") != "none"
            if width.valid and width.pixels > 0
            {
                result.width = Math.min(width.pixels, 24)
            }
        }
        else if token.isElement("chart-properties")
        {
            result.marker.kind  = .None
            result.seriesInRows = token.attribute("data-row-source") == "rows"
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
        for repeat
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
                for repeat
                {
                    chart.categories.add(category)
                    for ref series, index in chart.series
                    {
                        let value = row.count ? row[index + 1].value : Swag.F64.NaN
                        series.values.add(value)
                        finite = finite or Math.isFinite(value)
                    }
                }
            }
        }
    }

    return finite
}

private func isLine(kind: string)->bool => kind == "line" or Utf8.endsWith(kind, ":line")

private func readLineChart(source: string)->Xlsx.WorksheetChart fail
{
    var chart:  Xlsx.WorksheetChart
    var styles: Array!{LineStyle}
    var scan   = Package.Scanner.create(source)
    var token:  Package.Token
    var axis:   String
    var serial = false
    var cached = false
    while scan.next(ref token)
    {
        if token.kind == .End and token.isElement("axis")
        {
            axis.clear()
        }

        if token.kind != .Start
        {
            continue
        }

        if token.isElement("style") and token.attribute("family") == "chart" and not chart.line
        {
            if styles.count >= 128
            {
                return {}
            }

            styles.add(readLineStyle(ref scan, ref token))
        }
        else if token.isElement("chart") and token.attribute("class") != null
        {
            chart.line = isLine(token.attribute("class") orelse "")
            if not chart.line or token.empty
            {
                return {}
            }
        }
        else if chart.line
        {
            if token.isElement("plot-area")
            {
                serial = (token.attribute("data-row-source") orelse "columns") == "columns"
                let name = token.attribute("style-name") orelse ""
                for ref style in styles where style.name == name and style.seriesInRows
                {
                    serial = false
                    break
                }
            }
            else if token.isElement("axis")
            {
                axis = token.empty ? "" : (token.attribute("dimension") orelse "")
            }
            else if token.isElement("grid") and axis == "y"
            {
                chart.gridLines = true
            }
            else if token.isElement("title")
            {
                let label = try chartText(ref scan, ref token)
                switch axis.toString()
                {
                case "x": chart.categoryTitle = label
                case "y": chart.valueTitle = label
                case "":  chart.title = label
                }
            }
            else if token.isElement("legend")
            {
                chart.legend         = true
                chart.legendPosition = token.attribute("legend-position") == "bottom" ? 'b'_u8 : 'r'_u8
            }
            else if token.isElement("series")
            {
                let kind = token.attribute("class") orelse ""
                if chart.series.count >= Xlsx.ChartSeriesColors.count or (kind.count and not isLine(kind))
                {
                    return {}
                }

                let name   = token.attribute("style-name") orelse ""
                var series = Xlsx.WorksheetChartSeries{curveVisible: true, curveWidth: 2}
                for ref style in styles where style.name == name
                {
                    series.curveMarker  = style.marker
                    series.curveVisible = style.stroke
                    series.curveWidth   = style.width
                    series.color        = style.color
                    break
                }

                chart.series.add(#move series)
            }
            else if token.isElement("table") and serial and not token.empty and chart.series.count
            {
                cached = try readChartCache(ref scan, ref chart)
                break
            }
        }
    }

    return cached ? #move chart : Xlsx.WorksheetChart{}
}

// Reads a package-local embedded line chart. The document's replacement preview is left inert.
func readChartFrame(scan: *Package.Scanner, frame: *const Package.Token, parts: maybe *const Package.PartReader, anchor: Xlsx.Address)->Xlsx.WorksheetPicture
{
    if frame.empty
    {
        return {}
    }

    let x      = chartLength(frame.attribute("x") orelse "0")
    let y      = chartLength(frame.attribute("y") orelse "0")
    let width  = chartLength(frame.attribute("width") orelse "")
    let height = chartLength(frame.attribute("height") orelse "")
    var depth  = 1_u32
    var target: String
    var token:  Package.Token
    while depth and scan.next(ref token)
    {
        if token.kind == .Start
        {
            if depth == 1 and token.isElement("object") and target.isEmpty()
            {
                target = token.attribute("href") orelse ""
            }

            if not token.empty
            {
                depth += 1
            }
        }
        else if token.kind == .End
        {
            depth -= 1
        }
    }

    if not parts or
       not x.valid or
       not y.valid or
       not width.valid or
       not height.valid or
       width.pixels <= 0 or
       height.pixels <= 0
    {
        return {}
    }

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
    var chart  = catch readLineChart(source) orelse Xlsx.WorksheetChart{}
    if chart.series.isEmpty()
    {
        return {}
    }

    return Xlsx.WorksheetPicture.anchoredChart(anchor, {x.pixels, y.pixels}, {width.pixels, height.pixels}, #move chart)
}
