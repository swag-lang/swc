#global internal
#global namespace Viewers.Xlsx

using Core, Gui, Pixel

enum ScatterStyle
{
    None
    Markers
    Lines
    LinesAndMarkers
}

enum ChartMarkerKind
{
    Unspecified
    None
    Circle
    Square
    Diamond
    Triangle
    Cross
    X
}

struct ChartMarker
{
    kind:  ChartMarkerKind
    size:  f32 = 5 * (96.0 / 72.0)
    color: u32
}

struct ScatterAxis
{
    title:      String
    format:     NumberFormat
    minimum:    f64 = Swag.F64.NaN
    maximum:    f64 = Swag.F64.NaN
    unit:       f64 = Swag.F64.NaN
    crossing:   f64 = Swag.F64.NaN
    position:   u8
    reverse:    bool
    grid:       bool
    hidden:     bool
    skipLabels: bool
}

func readScatterAxis(scan: *Package.Scanner)->ScatterAxis
{
    var axis:  ScatterAxis
    var token: Package.Token
    var title     = false
    var titleText = false
    while scan.next(ref token)
    {
        if token.kind == .Start
        {
            let value = token.attribute("val") orelse ""
            if token.isElement("min")
            {
                axis.minimum = catch StrConv.toF64(value) orelse Swag.F64.NaN
            }
            else if token.isElement("max")
            {
                axis.maximum = catch StrConv.toF64(value) orelse Swag.F64.NaN
            }
            else if token.isElement("majorUnit")
            {
                axis.unit = catch StrConv.toF64(value) orelse Swag.F64.NaN
            }
            else if token.isElement("crossesAt")
            {
                axis.crossing = catch StrConv.toF64(value) orelse Swag.F64.NaN
            }
            else if token.isElement("axPos") and value.count == 1
            {
                axis.position = value[0]
            }
            else if token.isElement("orientation")
            {
                axis.reverse = value == "maxMin"
            }
            else if token.isElement("numFmt")
            {
                axis.format.code = token.attribute("formatCode") orelse ""
            }
            else if token.isElement("majorGridlines")
            {
                axis.grid = true
            }
            else if token.isElement("delete")
            {
                axis.hidden = value == "1" or value == "true"
            }
            else if token.isElement("tickLblPos")
            {
                axis.skipLabels = value == "none"
            }
            else if token.isElement("title")
            {
                title = not token.empty
            }
            else if title and (token.isElement("t") or token.isElement("v"))
            {
                titleText = not token.empty
            }
        }
        else if token.kind == .End
        {
            if token.isElement("valAx")
            {
                break
            }

            if token.isElement("title")
            {
                title = false
            }
            else if token.isElement("t") or token.isElement("v")
            {
                titleText = false
            }
        }
        else if title and titleText
        {
            axis.title += token.text
        }
    }

    return axis
}

struct ScatterScale
{
    low:     f64
    high:    f64
    step:    f64
    reverse: bool
}

impl ScatterScale
{
    // With `margin`, an automatic end leaves room for 5 percent of the data span beyond the data, as Calc does.
    func create(axis: *const ScatterAxis, minimum, maximum: f64, margin: bool)->ScatterScale
    {
        var low  = Math.isFinite(axis.minimum) ? axis.minimum : Math.min(minimum, 0)
        var high = Math.isFinite(axis.maximum) ? axis.maximum : Math.max(maximum, 0)
        if high <= low
        {
            low  = Math.min(0, minimum)
            high = Math.max(1, maximum)
        }

        let span = high - low
        let step = Math.isFinite(axis.unit) and axis.unit > 0 and axis.unit >= span / 200 ?
                   axis.unit : chartTickStep(span)
        if not Math.isFinite(axis.minimum)
        {
            low = Math.floor(low / step) * step
        }

        if not Math.isFinite(axis.maximum)
        {
            high = Math.ceil(high / step) * step
            if margin and maximum > 0
            {
                high = Math.max(high, Math.ceil((maximum + 0.05 * (maximum - minimum)) / step) * step)
            }
        }

        if margin and not Math.isFinite(axis.minimum) and minimum < 0
        {
            low = Math.min(low, Math.floor((minimum - 0.05 * (maximum - minimum)) / step) * step)
        }

        return {low, high, step, axis.reverse}
    }

    mtd const valid()->bool => .high > .low and Math.isFinite(.high - .low)

    mtd const ratio(value: f64)->f32
    {
        let local = cast(f32, ((value - .low) / (.high - .low)))
        return .reverse ? 1 - local : local
    }

    mtd const crossing(value: f64)->f32
    {
        return .ratio(Math.clamp(Math.isFinite(value) ? value : 0, .low, .high))
    }
}

private func scatterLabel(scale: *const ScatterScale, ratio: f64, axis: *const ScatterAxis)->String
{
    let value  = Math.abs(ratio) < scale.step * 0.000001 ? 0 : ratio
    let stored = generalNumber(value)
    return axis.format.code.isEmpty() ? stored : axis.format.format(stored).text
}

func drawChartMarker(painter: *Painter, marker: ChartMarker, point: Math.Vector2, ink: Color)
    where ends painter
{
    let color = marker.color ? Color.fromArgb(marker.color) : ink
    let size  = marker.size
    let r     = size * 0.5
    switch marker.kind
    {
    case .None:
        break

    case .Square:
        painter.fillRect(point.x - r, point.y - r, size, size, color)

    case .Cross:
        painter.drawLine(point.x - r, point.y, point.x + r, point.y, color)
        painter.drawLine(point.x, point.y - r, point.x, point.y + r, color)

    case .X:
        painter.drawLine(point.x - r, point.y - r, point.x + r, point.y + r, color)
        painter.drawLine(point.x - r, point.y + r, point.x + r, point.y - r, color)

    case .Diamond, .Triangle:
        var path: LinePath
        if marker.kind == .Diamond
        {
            path.start(point.x, point.y - r)
            path.lineTo(point.x + r, point.y)
            path.lineTo(point.x, point.y + r)
            path.lineTo(point.x - r, point.y)
        }
        else
        {
            path.start(point.x, point.y - r)
            path.lineTo(point.x + r, point.y + r)
            path.lineTo(point.x - r, point.y + r)
        }

        path.close()
        painter.fillPath(ref path, color)

    default:
        painter.fillEllipse({point.x - r, point.y - r, size, size}, color)
    }
}

impl WorksheetChart
{
    mtd const paintScatter(painter: *Painter, bounds: Math.Rectangle, labelFont, titleFont: *Font, titleShift: f32)
    {
        var minX        = Swag.F64.Inf
        var maxX        = -Swag.F64.Inf
        var minY        = Swag.F64.Inf
        var maxY        = -Swag.F64.Inf
        var legendWidth = 0_f32
        let z           = .zoom
        for ref series in .series
        {
            for y, index in series.values where index < series.xValues.count and Math.isFinite(y)
            {
                let x = series.xValues[index]
                if Math.isFinite(x)
                {
                    minX = Math.min(minX, x)
                    maxX = Math.max(maxX, x)
                    minY = Math.min(minY, y)
                    maxY = Math.max(maxY, y)
                }
            }

            if .legendOnRight()
            {
                legendWidth = Math.max(legendWidth, Painter.measureStringSnapped(series.name, labelFont) + 32 * z)
            }
        }

        if not Math.isFinite(minX)
        {
            return
        }

        let xScale = ScatterScale.create(ref .xAxis, minX, maxX, .calcScale)
        let yScale = ScatterScale.create(ref .yAxis, minY, maxY, .calcScale)
        if not xScale.valid() or not yScale.valid()
        {
            return
        }

        let ink         = Color.fromArgb(0xFF3F3F3F)
        let rule        = Color.fromArgb(0xFFD9D9D9)
        let axis        = Color.fromArgb(0xFFA3ADC0)
        let yLow        = scatterLabel(ref yScale, yScale.low, ref .yAxis)
        let yHigh       = scatterLabel(ref yScale, yScale.high, ref .yAxis)
        let yLabelWidth = Math.max(Painter.measureStringSnapped(yLow, labelFont), Painter.measureStringSnapped(yHigh, labelFont))
        var topMargin   = .paintWrappedTitle(painter, bounds, titleFont, ink, titleShift)
        if .legendOnTop()
        {
            topMargin += .paintLegendStrip(painter, bounds, labelFont, true, bounds.y + (.title.isEmpty() ? 4.0_f32 : topMargin - 4))
        }

        let leftMargin = 10 * z + (.yAxis.skipLabels or .yAxis.hidden ? 0 : yLabelWidth) +
                         (.yAxis.title.isEmpty() ? 0 : labelFont.height + 5 * z)
        let bottomMargin = 8 * z + (.xAxis.skipLabels or .xAxis.hidden ? 0 : labelFont.height + 5 * z) +
                           (.xAxis.title.isEmpty() ? 0 : labelFont.height + 5 * z)
        let plot = Math.Rectangle{bounds.x + leftMargin, bounds.y + topMargin,
                                  bounds.width - leftMargin - Math.min(legendWidth, bounds.width * 0.3) - 16 * z,
                                  bounds.height - topMargin - bottomMargin}
        if plot.isEmpty()
        {
            return
        }

        let zeroY = plot.bottom() - yScale.crossing(.yAxis.crossing) * plot.height
        let zeroX = plot.x + xScale.crossing(.xAxis.crossing) * plot.width
        if not .xAxis.hidden
        {
            painter.drawLine(plot.x, zeroY, plot.right(), zeroY, axis)
        }

        if not .yAxis.hidden
        {
            painter.drawLine(zeroX, plot.y, zeroX, plot.bottom(), axis)
        }

        let xTicks = cast(u32, Math.min(200, Math.floor((xScale.high - xScale.low) / xScale.step + 0.000001)))
        let yTicks = cast(u32, Math.min(200, Math.floor((yScale.high - yScale.low) / yScale.step + 0.000001)))
        let xEvery = cast(u32, Math.max(1, Math.ceil(cast(f32, xTicks) * 29 * z / plot.width)))
        let yEvery = cast(u32, Math.max(1, Math.ceil(cast(f32, yTicks) * labelFont.height / plot.height)))
        for tick in 0 until xTicks + 1
        {
            let value = xScale.low + cast(f64, tick) * xScale.step
            let x     = plot.x + xScale.ratio(value) * plot.width
            if .xAxis.grid and Math.abs(x - zeroX) > 0.5
            {
                painter.drawLine(x, plot.y, x, plot.bottom(), rule)
            }

            if not .xAxis.hidden and not .xAxis.skipLabels and tick % xEvery == 0
            {
                painter.drawStringCenter(x, plot.bottom() + 10 * z, scatterLabel(ref xScale, value, ref .xAxis), labelFont, ink)
            }
        }

        for tick in 0 until yTicks + 1
        {
            let value = yScale.low + cast(f64, tick) * yScale.step
            let y     = plot.bottom() - yScale.ratio(value) * plot.height
            if .yAxis.grid and Math.abs(y - zeroY) > 0.5
            {
                painter.drawLine(plot.x, y, plot.right(), y, rule)
            }

            if not .yAxis.hidden and not .yAxis.skipLabels and tick % yEvery == 0
            {
                let label = scatterLabel(ref yScale, value, ref .yAxis)
                painter.drawString(plot.x - Painter.measureStringSnapped(label, labelFont) - 6 * z, labelFont.opticalLineTop(y), label, labelFont, ink)
            }
        }

        if not .xAxis.title.isEmpty()
        {
            painter.drawStringCenter(plot.horzCenter(), bounds.bottom() - labelFont.height / 2 - 4 * z, .xAxis.title, labelFont, ink)
        }

        if not .yAxis.title.isEmpty()
        {
            let center = Math.Vector2{bounds.x + labelFont.height * 0.65, plot.vertCenter()}
            let pivot  = painter.transform().transformPoint(center)
            painter.pushTransform()
            painter.rotateTransform(Math.Angle.fromDegrees(-90), pivot.x, pivot.y)
            painter.drawStringCenter(center.x, center.y, .yAxis.title, labelFont, ink)
            painter.popTransform()
        }

        for ref series, index in .series
        {
            let color = Color.fromArgb(series.color ? series.color : ChartSeriesColors[index])
            var clip  = plot
            clip.inflate(4 * z)
            painter.pushClippingRect(Math.Rectangle.intersect(bounds, clip))
            var previous: Math.Vector2
            var hasPrevious = false
            var curve:    Array!{Math.Vector2}
            var moments:  Array!{f64}
            if series.smooth and series.curveVisible
            {
                for y, pointIndex in series.values
                {
                    var spot = Math.Vector2{Swag.F32.NaN, Swag.F32.NaN}
                    if pointIndex < series.xValues.count and
                       Math.isFinite(series.xValues[pointIndex]) and
                       Math.isFinite(y)
                    {
                        spot = {Math.mulAdd(Math.clamp(xScale.ratio(series.xValues[pointIndex]), -4, 5), plot.width, plot.x),
                                Math.mulAdd(Math.clamp(yScale.ratio(y), -4, 5), -plot.height, plot.bottom())}
                    }

                    curve.add(spot)
                }

                // Calc's spline is the natural spline y(x), which needs the points to run left to right.
                if .calcScale and chartAscending(curve.toSlice())
                {
                    moments = naturalSplineMoments(curve.toSlice())
                }
            }

            for y, pointIndex in series.values
            {
                if pointIndex >= series.xValues.count or
                   not Math.isFinite(series.xValues[pointIndex]) or
                   not Math.isFinite(y)
                {
                    hasPrevious = false
                    continue
                }

                let fx    = Math.clamp(xScale.ratio(series.xValues[pointIndex]), -4, 5)
                let fy    = Math.clamp(yScale.ratio(y), -4, 5)
                let point = Math.Vector2{Math.mulAdd(fx, plot.width, plot.x), Math.mulAdd(fy, -plot.height, plot.bottom())}
                if series.curveVisible and hasPrevious
                {
                    if series.smooth and not moments.isEmpty()
                    {
                        drawSplineSegment(painter, previous, point, moments[pointIndex - 1], moments[pointIndex], color, series.curveWidth)
                    }
                    else if series.smooth
                    {
                        let before = pointIndex >= 2 ? chartNeighbour(curve.toSlice(), pointIndex - 2, previous) : previous
                        let after  = chartNeighbour(curve.toSlice(), pointIndex + 1, point)
                        drawSmoothSegment(painter, before, previous, point, after, color, series.curveWidth)
                    }
                    else
                    {
                        painter.drawLine(previous.x, previous.y, point.x, point.y, color, series.curveWidth)
                    }
                }

                if fx >= 0 and fx <= 1 and fy >= 0 and fy <= 1
                {
                    drawChartMarker(painter, series.curveMarker, point, color)
                }

                previous    = point
                hasPrevious = true
            }

            painter.popClippingRect()

            if .legendOnRight()
            {
                let x = plot.right() + 12 * z
                let y = plot.y + plot.height * 0.5 - cast(f32, .series.count - 1) * 8 * z + cast(f32, index) * 16 * z
                .paintLegendEntry(painter, labelFont, index, x, y, ink)
            }
        }
    }
}
