#global internal
#global namespace Viewers.Pptx

using Core, Pixel

private const ChartAccents:     [6] string = ["accent1", "accent2", "accent3", "accent4", "accent5", "accent6"]
private const ChartAutoMarkers: [5] string = ["square", "diamond", "triangle", "x", "circle"]
private const ChartTickLimit = 200_u64

// A value axis range with a step of 1, 2 or 5 times a power of ten.
struct ChartScale
{
    low:  f64
    high: f64 = 1
    unit: f64 = 1
}

impl ChartScale
{
    func step(span, intervals: f64)->f64
    {
        let raw       = span / Math.max(intervals, 1)
        let magnitude = Math.pow(10.0, Math.floor(Math.log10(raw)))
        if not Math.isFinite(magnitude) or magnitude <= 0
        {
            return 1
        }

        let units = raw / magnitude
        if units <= 1
        {
            return magnitude
        }

        if units <= 2
        {
            return 2 * magnitude
        }

        if units <= 5
        {
            return 5 * magnitude
        }

        return 10 * magnitude
    }

    // Fits the data range the way Impress and PowerPoint do: zero stays on bar scales, the range gets
    // 5% headroom on its free ends, and the step keeps the labels `spacing` pixels apart over `length`.
    func create(minimum, maximum, length, spacing: f64, includeZero: bool, fixedLow, fixedHigh, fixedUnit: f64, snapToZero = true)->ChartScale
    {
        var low  = minimum
        var high = maximum
        if includeZero or (snapToZero and low >= 0 and low <= high * 5 / 6)
        {
            low = Math.min(low, 0)
        }

        if includeZero and high < 0
        {
            high = 0
        }

        if high <= low
        {
            high = low + 1
        }

        let pad  = (high - low) * 0.05
        var unit = fixedUnit
        if Math.isNaN(unit) or unit <= 0
        {
            unit = ChartScale.step(high - low + pad, Math.floor(length / Math.max(spacing, 1)))
        }

        var result: ChartScale
        result.unit = unit
        result.low  = low != 0 ? Math.floor((low - pad) / unit) * unit : 0
        result.high = high > 0 ? Math.ceil((high + pad) / unit) * unit : 0
        if not Math.isNaN(fixedLow)
        {
            result.low = fixedLow
        }

        if not Math.isNaN(fixedHigh)
        {
            result.high = fixedHigh
        }

        if result.high <= result.low
        {
            result.high = result.low + unit
        }

        return result
    }

    mtd const ticks()->Array!{f64}
    {
        var result: Array!{f64}
        var index = 0_u64
        while index < ChartTickLimit
        {
            let value = Xlsx.chartTickValue(.low, cast(f64, index), .unit)
            if value > .high + .unit * 1e-6
            {
                break
            }

            result.add(value)
            index += 1
        }

        return result
    }
}

// The pixel geometry of a chart's plot area and its value scale, shared by every family's marks.
struct ChartPlot
{
    left:          f64
    top:           f64
    right:         f64
    bottom:        f64
    count:         u64
    horizontal:    bool
    between:       bool = true
    scale:         ChartScale
    valueReversed: bool
    ink:           u32  = 0xFF000000
}

impl ChartPlot
{
    // The theme's accent for a series or a point, shaded for each wrap past the sixth.
    func accent(theme: *const SlideTheme, index: u64)->u32
    {
        var hex = theme.color(ChartAccents[index % 6])
        if hex.isEmpty()
        {
            hex = "4472C4"
        }

        let cycle = index / 6
        if cycle == 1
        {
            hex = theme.transformLightness(hex.toString(), 0.6)
        }
        else if cycle >= 2
        {
            hex = theme.transformLightness(hex.toString(), 0.2, true)
        }

        return 0xFF000000 | (catch StrConv.toU32(Format.toString("0x%", hex)) orelse 0)
    }

    func seriesColor(model: *const ChartModel, theme: *const SlideTheme, series: u64)->u32
    {
        let item = ref model.series[series]
        return item.fill ? item.fill : ChartPlot.accent(theme, series)
    }

    func pointColor(model: *const ChartModel, theme: *const SlideTheme, series, point: u64)->u32
    {
        let item = ref model.series[series]
        for ref fill in item.points where fill.index == point
        {
            return fill.color
        }

        if model.family == .Pie or model.family == .Doughnut
        {
            return ChartPlot.accent(theme, point)
        }

        if model.varyColors and model.series.count == 1 and item.fill == 0 and model.family == .Bar
        {
            return ChartPlot.accent(theme, point)
        }

        return ChartPlot.seriesColor(model, theme, series)
    }

    func lineColor(model: *const ChartModel, theme: *const SlideTheme, series: u64)->u32
    {
        let item = ref model.series[series]
        if item.line
        {
            return item.line
        }

        return ChartPlot.seriesColor(model, theme, series)
    }

    func pixels(size: u32, fallback: u32)->f64
    {
        return cast(f64, size ? size : fallback) * 96 / 7200
    }

    func format(code: string, value: f64)->String
    {
        let format = Xlsx.NumberFormat{String.from(code.count == 0 ? "General" : code)}
        return format.format(Xlsx.generalNumber(value).toString()).text
    }

    // A dash pattern in pixels for a DrawingML preset, or an empty string for a solid line.
    func dashes(preset: string, width: f64)->String
    {
        let unit = Math.max(width, 1)
        switch preset
        {
        case "dash":                  return Format.toString("%{f2} %{f2}", 4 * unit, 3 * unit)
        case "sysDash":               return Format.toString("%{f2} %{f2}", 3 * unit, unit)
        case "dot", "sysDot":         return Format.toString("%{f2} %{f2}", unit, unit)
        case "lgDash":                return Format.toString("%{f2} %{f2}", 8 * unit, 3 * unit)
        case "dashDot", "sysDashDot": return Format.toString("%{f2} %{f2} %{f2} %{f2}", 4 * unit, 3 * unit, unit, 3 * unit)
        case "lgDashDot":             return Format.toString("%{f2} %{f2} %{f2} %{f2}", 8 * unit, 3 * unit, unit, 3 * unit)
        default:                      return {}
        }
    }

    // The coordinate of a value along the value axis.
    mtd const along(value: f64)->f64
    {
        let fraction = (value - .scale.low) / (.scale.high - .scale.low)
        let ratio    = .valueReversed ? 1 - fraction : fraction
        if .horizontal
        {
            return .left + ratio * (.right - .left)
        }

        return .bottom - ratio * (.bottom - .top)
    }

    // The span of one category slot along the category axis.
    mtd const slot()->f64
    {
        let length = .horizontal ? .bottom - .top : .right - .left
        return length / cast(f64, Math.max(.count, 1))
    }

    // The center of a category along the category axis. Vertical charts run left to right; horizontal
    // bar charts run bottom to top, as Impress and PowerPoint draw the first category.
    mtd const across(index: u64, reversed: bool)->f64
    {
        if .horizontal
        {
            let offset = (cast(f64, index) + 0.5) * .slot()
            return reversed ? .top + offset : .bottom - offset
        }

        let column = reversed and .count ? .count - 1 - index : index
        if not .between and .count > 1
        {
            return .left + cast(f64, column) * (.right - .left) / cast(f64, .count - 1)
        }

        return .left + (cast(f64, column) + 0.5) * .slot()
    }

    // Text of one data label: its enabled parts joined by the separator.
    func labelText(model: *const ChartModel, labels: *const ChartLabelStyle, series: u64, index: u64, total: f64)->String
    {
        if labels.enabled & .Hidden
        {
            return {}
        }

        if labels.fields & .Text
        {
            return labels.text
        }

        let item      = ref model.series[series]
        let separator = labels.separator.isEmpty() ? ", " : labels.separator.toString()
        var result: String
        if (labels.enabled & .Category) and index < model.categories.count
        {
            result += model.categories[index]
        }

        if labels.enabled & .Series
        {
            result += result.isEmpty() ? "" : separator
            result += item.title
        }

        if labels.enabled & .Value
        {
            result += result.isEmpty() ? "" : separator
            let code = labels.format.isEmpty() ? item.format.toString() : labels.format.toString()
            result += ChartPlot.format(code, item.numbers[index])
        }

        if (labels.enabled & .Percent) and total > 0
        {
            result += result.isEmpty() ? "" : separator
            let code = Utf8.contains(labels.format.toString(), "%") ? labels.format.toString() : "0%"
            result += ChartPlot.format(code, item.numbers[index] / total)
        }

        return result
    }

    // Point settings override defaults. A series point wins over the same point in its group.
    func labelAt(model: *const ChartModel, seriesIndex, pointIndex: u64)->ChartLabelStyle
    {
        let item   = ref model.series[seriesIndex]
        var result = model.hasSecondaryLine() and item.family == .Line ? model.lineLabels : model.labels
        result.overlay(ref item.labels.defaults)
        let groupPoints = ref model.groupLabelPoints[item.groupIndex]
        if let point = groupPoints.tryFind(pointIndex)
        {
            result.overlay(ref point.value)
        }

        if let point = item.labels.points.tryFind(pointIndex)
        {
            result.overlay(ref point.value)
        }

        return result
    }

    func labelInk(model: *const ChartModel, labels: *const ChartLabelStyle)->u32
    {
        return labels.ink ? labels.ink : model.baseInk ? model.baseInk : 0xFF000000_u32
    }

    func firstAxis(model: *const ChartModel, category: bool, vertical: s32 = -1)->ChartAxis
    {
        for ref axis in model.axes where axis.category == category
        {
            let isVertical = axis.position == 'l'_u8 or axis.position == 'r'_u8
            if vertical < 0 or (vertical == 1) == isVertical
            {
                return axis
            }
        }

        return ChartAxis{deleted: true}
    }

    func axisById(model: *const ChartModel, id: u64)->ChartAxis
    {
        for ref axis in model.axes where axis.id == id
        {
            return axis
        }

        return ChartAxis{deleted: true}
    }

    func axisFormat(model: *const ChartModel, axis: *const ChartAxis, family: ChartFamily)->string
        where result from model or axis
    {
        if not axis.format.isEmpty() and not axis.linked
        {
            return axis.format.toString()
        }

        for ref item in model.series where item.family == family
        {
            return item.format.toString()
        }

        return ""
    }

    // Paints the whole chart: background, title, legend, plot area, axes, marks and data labels.
    func paint(canvas: *ChartCanvas, model: *const ChartModel, theme: *const SlideTheme)
    {
        let width    = canvas.width
        let height   = canvas.height
        let ink      = model.baseInk ? model.baseInk : 0xFF000000_u32
        let baseSize = model.baseSize ? model.baseSize : 1000
        let legendPx = ChartPlot.pixels(model.legendSize, baseSize)
        let pie      = model.family == .Pie or model.family == .Doughnut
        let scatter  = model.family == .Scatter
        let bars     = model.family == .Bar
        let stacked  = model.grouping != .Clustered
        let padding  = 0.02 * width

        canvas.fillRect(0, 0, width, height, model.chartFill)

        // Title
        var titleBottom = 0.0_f64
        if model.hasTitle and not model.title.isEmpty()
        {
            let size   = ChartPlot.pixels(model.titleSize, baseSize * 13 / 10)
            let box    = size * 1.3
            let center = Math.max(0.061 * height, box * 0.5 + 4)
            canvas.text(0, center - box * 0.5, width, box, model.title.toString(), size, model.titleInk ? model.titleInk : ink, 'c'_u8, model.titleBold)
            titleBottom = center + box * 0.5
        }

        // Legend entries and the room they take.
        var names:  Array!{String}
        var colors: Array!{u32}
        if model.legend
        {
            if pie
            {
                for category, index in model.categories
                {
                    names.add(category)
                    colors.add(ChartPlot.pointColor(model, theme, 0, index))
                }
            }
            else
            {
                for item, index in model.series
                {
                    names.add(item.title)
                    let line = model.hasSecondaryLine() and item.family == .Line
                    colors.add((bars or model.family == .Area) and not line ?
                               ChartPlot.seriesColor(model, theme, index) : ChartPlot.lineColor(model, theme, index))
                }
            }

            let vertical = model.legendAt == 'r'_u8 or model.legendAt == 'l'_u8
            if (model.horizontal and not stacked and bars) or (bars and stacked and not model.horizontal and vertical)
            {
                var reversedNames:  Array!{String}
                var reversedColors: Array!{u32}
                var at = names.count
                while at > 0
                {
                    at -= 1
                    reversedNames.add(names[at])
                    reversedColors.add(colors[at])
                }

                names  = reversedNames
                colors = reversedColors
            }
        }

        let swatch          = legendPx * 0.7
        let lineLength      = legendPx * 1.2
        let lineKey         = model.family == .Line or scatter
        let keyWidth        = lineKey or model.hasSecondaryLine() ? lineLength : swatch
        var legendTextWidth = 0.0_f64
        var legendTotal     = 0.0_f64
        for name in names
        {
            let textWidth = ChartCanvas.textWidth(name.toString(), legendPx)
            legendTextWidth = Math.max(legendTextWidth, textWidth)
            legendTotal     += keyWidth + legendPx * 0.28 + textWidth + legendPx * 0.8
        }

        legendTotal -= legendPx * 0.8
        let legendBox       = keyWidth + legendPx * 0.28 + legendTextWidth
        let legendRow       = legendPx * 1.25
        var rightLimit      = width - padding
        var leftLimit       = padding
        var topLimit        = titleBottom ? titleBottom + 0.06 * height : 0.05 * height
        var bottomLimit     = height - 0.04 * height
        let legendTopRow    = titleBottom ? titleBottom + 0.04 * height : 0.035 * height
        let legendBottomRow = 0.965 * height - legendRow * 0.5
        let showLegend      = model.legend and not names.isEmpty()
        if showLegend
        {
            if model.legendAt == 'r'_u8
            {
                rightLimit = width - 0.015 * width - legendBox - 0.028 * width
            }
            else if model.legendAt == 'l'_u8
            {
                leftLimit = 0.015 * width + legendBox + 0.028 * width
            }
            else if model.legendAt == 't'_u8
            {
                topLimit = legendTopRow + legendRow * 0.5 + 0.054 * height
            }
            else
            {
                bottomLimit = legendBottomRow - 0.038 * height
            }
        }

        // Legend marks and names.
        if showLegend
        {
            let vertical  = model.legendAt == 'r'_u8 or model.legendAt == 'l'_u8
            var x         = 0.0_f64
            var y         = 0.0_f64
            let rowHeight = legendPx * 1.5
            if vertical
            {
                x = model.legendAt == 'r'_u8 ? width - 0.015 * width - legendBox : 0.015 * width
                y = (height - rowHeight * cast(f64, names.count)) * 0.5
            }
            else
            {
                x = (width - legendTotal) * 0.5
                y = model.legendAt == 't'_u8 ? legendTopRow : legendBottomRow
            }

            for name, index in names
            {
                let center = vertical ? y + rowHeight * 0.5 : y + legendRow * 0.5
                if lineKey or (model.hasSecondaryLine() and model.series[index].family == .Line)
                {
                    canvas.strokeLine(x, center, x + lineLength, center, colors[index], 2)
                    canvas.marker("square", x + lineLength * 0.5, center, legendPx * 0.35, colors[index])
                }
                else
                {
                    canvas.fillRect(x, center - swatch * 0.5, swatch, swatch, colors[index])
                }

                let textWidth = ChartCanvas.textWidth(name.toString(), legendPx)
                canvas.text(x + keyWidth + legendPx * 0.28, center - legendRow * 0.5, textWidth + 2, legendRow, name.toString(), legendPx, model.legendInk ? model.legendInk : ink, 'l'_u8)
                if vertical
                {
                    y += rowHeight
                }
                else
                {
                    x += keyWidth + legendPx * 0.28 + textWidth + legendPx * 0.8
                }
            }
        }

        if pie
        {
            let pieTop    = model.legendAt == 't'_u8 and showLegend ? topLimit - 0.017 * height : topLimit - 0.023 * height
            let pieBottom = model.legendAt == 'b'_u8 and showLegend ? bottomLimit - 0.007 * height : height - 0.04 * height
            ChartPlot.paintPie(canvas, model, theme, leftLimit, titleBottom or showLegend ? pieTop : 0.05 * height, rightLimit, pieBottom)
            return
        }

        ChartPlot.paintAxesAndMarks(canvas, model, theme, leftLimit, topLimit, rightLimit, bottomLimit)
    }

    // The widest tick label of a scale, as the axis would print it.
    func tickWidth(scale: *const ChartScale, code: string, size: f64)->f64
    {
        var result = 0.0_f64
        for value in scale.ticks()
        {
            result = Math.max(result, ChartCanvas.textWidth(ChartPlot.format(code, value).toString(), size))
        }

        return result
    }

    // Lays out and paints the axes, gridlines, series marks and data labels of every non-pie family.
    func paintAxesAndMarks(canvas: *ChartCanvas, model: *const ChartModel, theme: *const SlideTheme, leftLimit, topLimit, rightLimit, bottomLimit: f64)
    {
        let combo      = model.hasSecondaryLine()
        let scatter    = model.family == .Scatter
        let bars       = model.family == .Bar
        let horizontal = bars and model.horizontal
        let percent    = model.grouping == .Percent
        let stacked    = model.grouping != .Clustered and (bars or model.family == .Area)
        let baseSize   = model.baseSize ? model.baseSize : 1000
        let count      = scatter ? 0 : model.categories.count

        var categoryAxis: ChartAxis
        var valueAxis:    ChartAxis
        var secondaryAxis = ChartAxis{deleted: true}
        if combo
        {
            categoryAxis  = ChartPlot.axisById(model, model.categoryAxisId)
            valueAxis     = ChartPlot.axisById(model, model.primaryAxisId)
            secondaryAxis = ChartPlot.axisById(model, model.secondaryAxisId)
        }
        else if scatter
        {
            categoryAxis = ChartPlot.firstAxis(model, false, 0)
            valueAxis    = ChartPlot.firstAxis(model, false, 1)
        }
        else
        {
            categoryAxis = ChartPlot.firstAxis(model, true)
            valueAxis    = ChartPlot.firstAxis(model, false)
        }

        let categoryPx = ChartPlot.pixels(categoryAxis.size, baseSize)
        let valuePx    = ChartPlot.pixels(valueAxis.size, baseSize)
        let valueCode  = combo ? ChartPlot.axisFormat(model, ref valueAxis, .Bar) :
                         (not valueAxis.format.isEmpty() and not valueAxis.linked) ? valueAxis.format.toString() :
                         percent ? "0%" : model.series[0].format.toString()
        let secondaryPx   = ChartPlot.pixels(secondaryAxis.size, baseSize)
        let secondaryCode = combo ? ChartPlot.axisFormat(model, ref secondaryAxis, .Line) : ""
        let xCode         = (not categoryAxis.format.isEmpty() and not categoryAxis.linked) ? categoryAxis.format.toString() : ""

        // Data extent.
        var low      = 0.0_f64
        var high     = 0.0_f64
        var xLow     = 0.0_f64
        var xHigh    = 0.0_f64
        var first    = true
        var lineLow  = Swag.F64.Max
        var lineHigh = -Swag.F64.Max
        if percent
        {
            high = 1
        }
        else if stacked
        {
            for index in 0 until count
            {
                var positive = 0.0_f64
                var negative = 0.0_f64
                for item in model.series
                {
                    let number = item.numbers[index]
                    if number >= 0
                    {
                        positive += number
                    }
                    else
                    {
                        negative += number
                    }
                }

                high = Math.max(high, positive)
                low  = Math.min(low, negative)
            }
        }
        else
        {
            for item in model.series
            {
                if combo and item.family == .Line
                {
                    for number in item.numbers
                    {
                        lineLow  = Math.min(lineLow, number)
                        lineHigh = Math.max(lineHigh, number)
                    }

                    continue
                }

                for number in item.numbers
                {
                    low   = first ? number : Math.min(low, number)
                    high  = first ? number : Math.max(high, number)
                    first = false
                }
            }
        }

        if scatter
        {
            var firstX = true
            for item in model.series
            {
                for number in item.xs
                {
                    xLow   = firstX ? number : Math.min(xLow, number)
                    xHigh  = firstX ? number : Math.max(xHigh, number)
                    firstX = false
                }
            }
        }

        let includeZero = bars or model.family == .Area
        let fixedLow    = Math.isNaN(valueAxis.minimum) and percent ? 0.0 : valueAxis.minimum
        let fixedHigh   = Math.isNaN(valueAxis.maximum) and percent ? 1.0 : valueAxis.maximum
        var plot: ChartPlot
        plot.count         = cast(u64, count)
        plot.horizontal    = horizontal
        plot.between       = model.family != .Area
        plot.valueReversed = combo and valueAxis.reversed
        if not combo and (not valueAxis.deleted or not model.axes.isEmpty())
        {
            for ref axis in model.axes where not axis.category and not scatter
            {
                plot.between = axis.between
                break
            }
        }

        var xScale:         ChartScale
        var secondaryScale: ChartScale
        let gap = 0.38
        var catLabelWidth = 0.0_f64
        if horizontal
        {
            for category in model.categories
            {
                catLabelWidth = Math.max(catLabelWidth, ChartCanvas.textWidth(category.toString(), categoryPx))
            }

            catLabelWidth = Math.min(catLabelWidth, 0.3 * canvas.width)
        }

        var valueLabelWidth     = 0.05 * canvas.width
        var secondaryLabelWidth = valueLabelWidth
        var overhangLeft        = 0.0_f64
        var overhangRight       = 0.0_f64
        var labelLines          = 1_u64
        let valueOnRight        = combo ? valueAxis.position == 'r'_u8 :
                                  valueAxis.crosses == "max" and not horizontal and not scatter
        let reverseCategories = combo and categoryAxis.reversed
        let valueAtTop        = horizontal and categoryAxis.reversed and categoryAxis.crosses != "max"
        var crossValue        = 0.0_f64
        for pass in 0 until 2
        {
            discard pass
            let showValue     = not valueAxis.deleted and valueAxis.labelsAt != "none"
            let showCategory  = not categoryAxis.deleted and categoryAxis.labelsAt != "none"
            var leftReserve   = 0.0_f64
            var rightReserve  = 0.0_f64
            var topReserve    = 0.0_f64
            var bottomReserve = 0.0_f64
            if horizontal
            {
                if showCategory and (categoryAxis.labelsAt == "low" or crossValue <= plot.scale.low)
                {
                    leftReserve = catLabelWidth + gap * categoryPx
                }

                if showValue
                {
                    if valueAtTop
                    {
                        topReserve = valuePx * 1.25 + gap * valuePx
                    }
                    else
                    {
                        bottomReserve = valuePx * 1.25 + gap * valuePx
                    }
                }
            }
            else
            {
                if showValue
                {
                    if valueOnRight
                    {
                        rightReserve = valueLabelWidth + gap * valuePx
                    }
                    else
                    {
                        leftReserve = valueLabelWidth + gap * valuePx
                    }
                }

                if combo and not secondaryAxis.deleted and secondaryAxis.labelsAt != "none"
                {
                    if valueOnRight
                    {
                        leftReserve = secondaryLabelWidth + gap * secondaryPx
                    }
                    else
                    {
                        rightReserve = secondaryLabelWidth + gap * secondaryPx
                    }
                }

                if showCategory and (categoryAxis.labelsAt == "low" or crossValue <= plot.scale.low)
                {
                    bottomReserve = categoryPx * 1.2 * cast(f64, labelLines) + categoryPx * 0.05 + gap * categoryPx
                }
            }

            leftReserve  = Math.max(leftReserve, overhangLeft)
            rightReserve = Math.max(rightReserve, overhangRight)
            plot.left    = leftLimit + leftReserve
            plot.right   = rightLimit - rightReserve
            plot.top     = topLimit + topReserve
            plot.bottom  = bottomLimit - bottomReserve
            if plot.right - plot.left < 20 or plot.bottom - plot.top < 20
            {
                return
            }

            var spacing = valuePx * 1.5
            var length  = plot.bottom - plot.top
            if horizontal
            {
                spacing = ChartPlot.tickWidth(ref plot.scale, valueCode, valuePx) + valuePx * 2.5
                length  = plot.right - plot.left
            }

            plot.scale = ChartScale.create(low, high, length, spacing, includeZero, fixedLow, fixedHigh, valueAxis.unit)
            if horizontal
            {
                spacing    = ChartPlot.tickWidth(ref plot.scale, valueCode, valuePx) + valuePx * 2.5
                plot.scale = ChartScale.create(low, high, length, spacing, includeZero, fixedLow, fixedHigh, valueAxis.unit)
            }

            if scatter
            {
                let xSpacing = ChartPlot.tickWidth(ref plot.scale, xCode, categoryPx) + categoryPx * 2.5
                xScale = ChartScale.create(xLow, xHigh, plot.right - plot.left, xSpacing, false, categoryAxis.minimum, categoryAxis.maximum, categoryAxis.unit, false)
            }

            if combo
            {
                secondaryScale = ChartScale.create(lineLow,
                                                   lineHigh,
                                                   length,
                                                   secondaryPx * 1.5,
                                                   false,
                                                   secondaryAxis.minimum,
                                                   secondaryAxis.maximum,
                                                   secondaryAxis.unit)
                secondaryLabelWidth = ChartPlot.tickWidth(ref secondaryScale, secondaryCode, secondaryPx)
            }

            valueLabelWidth = ChartPlot.tickWidth(ref plot.scale, valueCode, valuePx)
            overhangLeft    = 0
            overhangRight   = 0
            if horizontal or scatter
            {
                let ticks = scatter ? xScale.ticks() : plot.scale.ticks()
                let code  = scatter ? xCode : valueCode
                let size  = scatter ? categoryPx : valuePx
                if not ticks.isEmpty()
                {
                    overhangLeft  = ChartCanvas.textWidth(ChartPlot.format(code, ticks[0]).toString(), size) * 0.5 + 4
                    overhangRight = ChartCanvas.textWidth(ChartPlot.format(code, ticks[ticks.count - 1]).toString(), size) * 0.5 + 4 + (horizontal ? 0.03 * canvas.width : 0)
                }
            }
            else if not plot.between and count > 1
            {
                overhangLeft  = ChartCanvas.textWidth(model.categories[0].toString(), categoryPx) * 0.5
                overhangRight = ChartCanvas.textWidth(model.categories[count - 1].toString(), categoryPx) * 0.5
            }

            if not horizontal and not scatter and plot.between and count
            {
                var widest = 0.0_f64
                for category in model.categories
                {
                    widest = Math.max(widest, ChartCanvas.textWidth(category.toString(), categoryPx))
                }

                let ratio = widest * 1.1 / Math.max(plot.slot(), 1)
                labelLines = ratio <= 1 ? 1 : cast(u64, Math.min(Math.ceil(ratio), 3))
            }

            crossValue = Math.clamp(0.0_f64, plot.scale.low, plot.scale.high)
            if categoryAxis.crosses == "min"
            {
                crossValue = plot.scale.low
            }
            else if categoryAxis.crosses == "max"
            {
                crossValue = plot.scale.high
            }
            else if not Math.isNaN(categoryAxis.crossesAt)
            {
                crossValue = Math.clamp(categoryAxis.crossesAt, plot.scale.low, plot.scale.high)
            }
        }

        let axisInk    = 0xFF878787_u32
        let slot       = plot.slot()
        let valueTicks = plot.scale.ticks()
        canvas.fillRect(plot.left, plot.top, plot.right - plot.left, plot.bottom - plot.top, model.plotFill)

        // Gridlines.
        if valueAxis.grid
        {
            let color = valueAxis.gridColor ? valueAxis.gridColor : axisInk
            for value in valueTicks
            {
                let position = plot.along(value)
                if horizontal
                {
                    canvas.strokeLine(position, plot.top, position, plot.bottom, color, 1)
                }
                else
                {
                    canvas.strokeLine(plot.left, position, plot.right, position, color, 1)
                }
            }
        }

        if scatter and categoryAxis.grid
        {
            let color = categoryAxis.gridColor ? categoryAxis.gridColor : axisInk
            for value in xScale.ticks()
            {
                let x = plot.left + (value - xScale.low) / (xScale.high - xScale.low) * (plot.right - plot.left)
                canvas.strokeLine(x, plot.top, x, plot.bottom, color, 1)
            }
        }
        else if categoryAxis.grid and count
        {
            let color = categoryAxis.gridColor ? categoryAxis.gridColor : axisInk
            for index in 0 to count
            {
                if horizontal
                {
                    let y = plot.bottom - cast(f64, index) * slot
                    canvas.strokeLine(plot.left, y, plot.right, y, color, 1)
                }
                else
                {
                    let x = plot.left + cast(f64, index) * slot
                    canvas.strokeLine(x, plot.top, x, plot.bottom, color, 1)
                }
            }
        }

        // Marks. Both scales use the same clipping rectangle and category slots.
        if combo
        {
            canvas.marks += Format.toString("<defs><clipPath id=\"plot\"><rect x=\"%{f2}\" y=\"%{f2}\" width=\"%{f2}\" height=\"%{f2}\"/></clipPath></defs><g clip-path=\"url(#plot)\">",
                                            plot.left,
                                            plot.top,
                                            plot.right - plot.left,
                                            plot.bottom - plot.top)
        }

        switch model.family
        {
        case .Bar:     ChartPlot.paintBars(canvas, model, theme, ref plot, categoryAxis.reversed)
        case .Line:    ChartPlot.paintLines(canvas, model, theme, ref plot, ref xScale)
        case .Area:    ChartPlot.paintAreas(canvas, model, theme, ref plot)
        case .Scatter: ChartPlot.paintLines(canvas, model, theme, ref plot, ref xScale)
        default:       break
        }

        var secondaryPlot = plot
        if combo
        {
            secondaryPlot.scale         = secondaryScale
            secondaryPlot.valueReversed = secondaryAxis.reversed
            ChartPlot.paintLines(canvas, model, theme, ref secondaryPlot, ref xScale, reverseCategories)
            canvas.marks += "</g>"
        }

        // Axis lines, ticks and labels.
        let ink         = model.baseInk ? model.baseInk : 0xFF000000_u32
        let categoryInk = categoryAxis.ink ? categoryAxis.ink : ink
        let valueInk    = valueAxis.ink ? valueAxis.ink : ink
        if not categoryAxis.deleted
        {
            let color  = categoryAxis.lineColor ? categoryAxis.lineColor : axisInk
            let atEdge = categoryAxis.labelsAt == "low" or crossValue <= plot.scale.low
            if scatter
            {
                let y = plot.along(crossValue)
                if not categoryAxis.noLine
                {
                    canvas.strokeLine(plot.left, y, plot.right, y, color, 1)
                }

                for value in xScale.ticks()
                {
                    let x = plot.left + (value - xScale.low) / (xScale.high - xScale.low) * (plot.right - plot.left)
                    if categoryAxis.ticks and not categoryAxis.noLine
                    {
                        canvas.strokeLine(x, y, x, y + 5, color, 1)
                    }

                    if categoryAxis.labelsAt != "none"
                    {
                        let text  = ChartPlot.format(xCode, value)
                        let wide  = ChartCanvas.textWidth(text, categoryPx) + 8
                        let place = categoryAxis.labelsAt == "low" or atEdge ? plot.bottom : y
                        canvas.text(x - wide * 0.5, place + gap * categoryPx, wide, categoryPx * 1.25, text, categoryPx, categoryInk)
                    }
                }
            }
            else if horizontal
            {
                let x = plot.along(crossValue)
                if not categoryAxis.noLine
                {
                    canvas.strokeLine(x, plot.top, x, plot.bottom, color, 1)
                }

                for index in 0 to count
                {
                    let y = plot.bottom - cast(f64, index) * slot
                    if categoryAxis.ticks and not categoryAxis.noLine
                    {
                        canvas.strokeLine(x - 5, y, x, y, color, 1)
                    }
                }

                if categoryAxis.labelsAt != "none"
                {
                    let edge = categoryAxis.labelsAt == "low" or atEdge ? plot.left : x
                    for category, index in model.categories
                    {
                        let y = plot.across(cast(u64, index), categoryAxis.reversed)
                        canvas.text(edge - gap * categoryPx - catLabelWidth - 4, y - categoryPx * 0.65, catLabelWidth + 4, categoryPx * 1.3, category.toString(), categoryPx, categoryInk, 'r'_u8)
                    }
                }
            }
            else
            {
                let y = plot.along(crossValue)
                if not categoryAxis.noLine
                {
                    canvas.strokeLine(plot.left, y, plot.right, y, color, 1)
                }

                for index in 0 to count
                {
                    let x = plot.between ? plot.left + cast(f64, index) * slot : plot.left + cast(f64, index) * (plot.right - plot.left) / cast(f64, Math.max(count - 1, 1))
                    if categoryAxis.ticks and
                       not categoryAxis.noLine and
                       (plot.between or index < count)
                    {
                        canvas.strokeLine(x, y, x, y + 5, color, 1)
                    }
                }

                if categoryAxis.labelsAt != "none"
                {
                    let place = categoryAxis.labelsAt == "low" or atEdge ? plot.bottom : y
                    let wrap  = plot.between and labelLines > 1
                    for category, index in model.categories
                    {
                        let x = plot.across(cast(u64, index), reverseCategories)
                        if wrap
                        {
                            canvas.text(x - slot * 0.5, place + gap * categoryPx, slot, categoryPx * 1.2, category.toString(), categoryPx, categoryInk, 'c'_u8, false, cast(u32, labelLines))
                        }
                        else
                        {
                            canvas.text(x - slot * 0.5, place + gap * categoryPx, slot, categoryPx * 1.25, category.toString(), categoryPx, categoryInk)
                        }
                    }
                }
            }
        }

        if not valueAxis.deleted
        {
            let color = valueAxis.lineColor ? valueAxis.lineColor : axisInk
            if horizontal
            {
                let y = valueAtTop ? plot.top : plot.bottom
                if not valueAxis.noLine
                {
                    canvas.strokeLine(plot.left, y, plot.right, y, color, 1)
                }

                for value in valueTicks
                {
                    let x = plot.along(value)
                    if valueAxis.ticks and not valueAxis.noLine
                    {
                        canvas.strokeLine(x, y, x, valueAtTop ? y - 5 : y + 5, color, 1)
                    }

                    if valueAxis.labelsAt != "none"
                    {
                        let text = ChartPlot.format(valueCode, value)
                        let wide = ChartCanvas.textWidth(text, valuePx) + 8
                        canvas.text(x - wide * 0.5, valueAtTop ? y - gap * valuePx - valuePx * 1.25 : y + gap * valuePx, wide, valuePx * 1.25, text, valuePx, valueInk)
                    }
                }
            }
            else
            {
                ChartPlot.paintValueAxis(canvas, ref plot, ref valueAxis, valueTicks.toSlice(), valueCode, valueOnRight, valuePx, valueLabelWidth, gap, color, valueInk)
            }
        }

        if combo and not secondaryAxis.deleted
        {
            let ticks   = secondaryScale.ticks()
            let color   = secondaryAxis.lineColor ? secondaryAxis.lineColor : axisInk
            let textInk = secondaryAxis.ink ? secondaryAxis.ink : ink
            ChartPlot.paintValueAxis(canvas, ref secondaryPlot, ref secondaryAxis, ticks.toSlice(), secondaryCode, not valueOnRight, secondaryPx, secondaryLabelWidth, gap, color, textInk)
        }
    }

    func paintValueAxis(canvas: *ChartCanvas, plot: *const ChartPlot, axis: *const ChartAxis, ticks: [..] const f64, format: string, right: bool, size, labelWidth, gap: f64, color, ink: u32)
    {
        let x = right ? plot.right : plot.left
        if not axis.noLine
        {
            canvas.strokeLine(x, plot.top, x, plot.bottom, color, 1)
        }

        for value in ticks
        {
            let y = plot.along(value)
            if axis.ticks and not axis.noLine
            {
                canvas.strokeLine(right ? x : x - 5, y, right ? x + 5 : x, y, color, 1)
            }

            if axis.labelsAt != "none"
            {
                let left = right ? x + gap * size : x - gap * size - labelWidth - 8
                let text = ChartPlot.format(format, value)
                canvas.text(left, y - size * 0.65, labelWidth + 8, size * 1.3, text, size, ink, right ? 'l'_u8 : 'r'_u8)
            }
        }
    }

    // Draws one data label next to a mark. `position` names the anchor: "ctr", "inEnd", "inBase", "outEnd",
    // "t", "b", "l" or "r"; (x, y) is the mark's anchor point and `forward` the direction away from the base.
    func paintLabel(canvas: *ChartCanvas, text: string, size: f64, x, y: f64, position: string, vertical: bool, positive: bool, ink: u32)
    {
        let lines = Tokenize.splitLines(text)
        var width = 0.0_f64
        for line in lines
        {
            width = Math.max(width, ChartCanvas.textWidth(line, size))
        }

        let boxWidth   = width + 6
        let lineHeight = size * 1.3
        let boxHeight  = lineHeight * cast(f64, lines.count)
        var left       = x - boxWidth * 0.5
        var top        = y - boxHeight * 0.5
        if vertical
        {
            if position == "outEnd" or position == "t"
            {
                top = positive ? y - boxHeight - 2 : y + 2
            }
            else if position == "b"
            {
                top = y + 2
            }
            else if position == "inEnd"
            {
                top = positive ? y + 2 : y - boxHeight - 2
            }
        }
        else
        {
            if position == "outEnd" or position == "r"
            {
                left = positive ? x + 3 : x - boxWidth - 3
            }
            else if position == "l"
            {
                left = x - boxWidth - 3
            }
            else if position == "inEnd"
            {
                left = positive ? x - boxWidth - 3 : x + 3
            }
        }

        for line, index in lines
        {
            canvas.text(left, top + cast(f64, index) * lineHeight, boxWidth, lineHeight, line, size, ink)
        }
    }

    func paintBars(canvas: *ChartCanvas, model: *const ChartModel, theme: *const SlideTheme, plot: *ChartPlot, reversed: bool)
    {
        let stacked   = model.grouping != .Clustered
        let percent   = model.grouping == .Percent
        let count     = model.categories.count
        let combo     = model.hasSecondaryLine()
        let series    = combo ? model.columnCount : model.series.count
        let slot      = plot.slot()
        let overlap   = Math.isNaN(model.overlap) ? (stacked ? 1.0 : 0.0) : Math.clamp(model.overlap / 100, -1, 1)
        let divisor   = stacked ? 1.0 : cast(f64, series) - cast(f64, series - 1) * overlap
        let barSize   = slot / (divisor + model.gap / 100)
        let groupSize = barSize * divisor
        let start     = (slot - groupSize) * 0.5
        let baseline  = Math.clamp(0.0_f64, plot.scale.low, plot.scale.high)
        let baseSize  = model.baseSize ? model.baseSize : 1000
        for index in 0 until count
        {
            var positive = 0.0_f64
            var negative = 0.0_f64
            var total    = 0.0_f64
            if percent
            {
                for item in model.series
                {
                    total += Math.abs(item.numbers[index])
                }
            }

            var column = 0_u64
            for item, seriesIndex in model.series where not combo or item.family == .Bar
            {
                let number     = item.numbers[index]
                var startValue = baseline
                var endValue   = number
                if stacked
                {
                    let amount = percent and total ? number / total : number
                    if number >= 0
                    {
                        startValue = positive
                        positive   += amount
                        endValue   = positive
                    }
                    else
                    {
                        startValue = negative
                        negative   += amount
                        endValue   = negative
                    }
                }

                let startAlong = plot.along(startValue)
                let endAlong   = plot.along(endValue)
                let offset     = stacked ? start : start + cast(f64, column) * barSize * (1 - overlap)
                column += 1
                var x = 0.0_f64
                var y = 0.0_f64
                var w = 0.0_f64
                var h = 0.0_f64
                if plot.horizontal
                {
                    x = Math.min(startAlong, endAlong)
                    w = Math.abs(endAlong - startAlong)
                    h = barSize
                    y = reversed ? plot.top + cast(f64, index) * slot + offset : plot.bottom - cast(f64, index) * slot - offset - barSize
                }
                else
                {
                    y = Math.min(startAlong, endAlong)
                    h = Math.abs(endAlong - startAlong)
                    w = barSize
                    let category = combo and reversed ? count - 1 - index : index
                    x = plot.left + cast(f64, category) * slot + offset
                }

                let color = ChartPlot.pointColor(model, theme, cast(u64, seriesIndex), cast(u64, index))
                if not item.noFill
                {
                    canvas.fillRect(x, y, w, h, color)
                }

                if item.line and not item.noLine
                {
                    canvas.path(Format.toString("M %{f2} %{f2} h %{f2} v %{f2} h %{f2} Z", x, y, w, h, -w), 0, item.line, Math.max(item.lineWidth, 1))
                }

                let labels = ChartPlot.labelAt(model, cast(u64, seriesIndex), cast(u64, index))
                let text   = ChartPlot.labelText(model, ref labels, cast(u64, seriesIndex), cast(u64, index), 0)
                if text.isEmpty()
                {
                    continue
                }

                let position = labels.position.isEmpty() ? (stacked ? "ctr" : "outEnd") : labels.position.toString()
                let size     = ChartPlot.pixels(labels.size, baseSize)
                let tip      = number >= 0 ? (plot.horizontal ? x + w : y) : (plot.horizontal ? x : y + h)
                if plot.horizontal
                {
                    ChartPlot.paintLabel(canvas, text.toString(), size, position == "ctr" ? x + w * 0.5 : tip, y + h * 0.5, position, false, number >= 0, ChartPlot.labelInk(model, ref labels))
                }
                else
                {
                    ChartPlot.paintLabel(canvas, text.toString(), size, x + w * 0.5, position == "ctr" ? y + h * 0.5 : tip, position, true, number >= 0, ChartPlot.labelInk(model, ref labels))
                }
            }
        }
    }

    // Builds a straight or smoothed (Catmull-Rom) path through the points.
    func pathThrough(xs, ys: [..] const f64, smooth: bool)->String
    {
        var result: String
        for index in 0 until xs.count
        {
            if index == 0
            {
                result += Format.toString("M %{f2} %{f2}", xs[0], ys[0])
            }
            else if smooth
            {
                let before = index > 1 ? index - 2 : index - 1
                let after  = index + 1 < xs.count ? index + 1 : index
                result += Format.toString(" C %{f2} %{f2} %{f2} %{f2} %{f2} %{f2}",
                                          xs[index - 1] + (xs[index] - xs[before]) / 6,
                                          ys[index - 1] + (ys[index] - ys[before]) / 6,
                                          xs[index] - (xs[after] - xs[index - 1]) / 6,
                                          ys[index] - (ys[after] - ys[index - 1]) / 6,
                                          xs[index],
                                          ys[index])
            }
            else
            {
                result += Format.toString(" L %{f2} %{f2}", xs[index], ys[index])
            }
        }

        return result
    }

    // Lines with markers for a line chart and for a scatter chart.
    func paintLines(canvas: *ChartCanvas, model: *const ChartModel, theme: *const SlideTheme, plot: *ChartPlot, xScale: *const ChartScale, reversed = false)
    {
        let scatter  = model.family == .Scatter
        let baseSize = model.baseSize ? model.baseSize : 1000
        for item, seriesIndex in model.series where not model.hasSecondaryLine() or item.family == .Line
        {
            let color = ChartPlot.lineColor(model, theme, cast(u64, seriesIndex))
            var xs: Array!{f64}
            var ys: Array!{f64}
            for number, index in item.numbers
            {
                if scatter
                {
                    xs.add(plot.left + (item.xs[index] - xScale.low) / (xScale.high - xScale.low) * (plot.right - plot.left))
                }
                else
                {
                    xs.add(plot.across(cast(u64, index), reversed))
                }

                ys.add(plot.along(number))
            }

            let width = item.lineWidth > 0 ? item.lineWidth : 3.0
            if not item.noLine and (not scatter or model.lines) and xs.count > 1
            {
                canvas.path(ChartPlot.pathThrough(xs.toSlice(), ys.toSlice(), item.smooth), 0, color, width, true)
            }

            if model.markers and item.marker != "none"
            {
                var symbol = item.marker.toString()
                if symbol.count == 0 or symbol == "auto"
                {
                    symbol = ChartAutoMarkers[seriesIndex % ChartAutoMarkers.count]
                }

                let size = item.markerSize > 0 ? item.markerSize * 96 / 72 : 7.0
                let fill = item.markerFill ? item.markerFill : color
                for index in 0 until xs.count
                {
                    canvas.marker(symbol, xs[index], ys[index], size, fill)
                }
            }

            for index in 0 until xs.count
            {
                let labels = ChartPlot.labelAt(model, cast(u64, seriesIndex), index)
                let text   = ChartPlot.labelText(model, ref labels, cast(u64, seriesIndex), index, 0)
                if text.isEmpty()
                {
                    continue
                }

                let size     = ChartPlot.pixels(labels.size, baseSize)
                let position = labels.position.isEmpty() ? "t" : labels.position.toString()
                let vertical = position != "r" and position != "l"
                ChartPlot.paintLabel(canvas, text.toString(), size, xs[index], ys[index], position, vertical, true, ChartPlot.labelInk(model, ref labels))
            }
        }
    }

    func paintAreas(canvas: *ChartCanvas, model: *const ChartModel, theme: *const SlideTheme, plot: *ChartPlot)
    {
        let stacked  = model.grouping != .Clustered
        let percent  = model.grouping == .Percent
        let count    = model.categories.count
        let baseline = Math.clamp(0.0_f64, plot.scale.low, plot.scale.high)
        var floors: Array!{f64}
        for column in 0 until count
        {
            discard column
            floors.add(baseline)
        }

        var totals: Array!{f64}
        for index in 0 until count
        {
            var total = 0.0_f64
            for item in model.series
            {
                total += Math.abs(item.numbers[index])
            }

            totals.add(total)
        }

        // Impress draws the first series of a standard area chart in front; stacked series add up in order.
        for step in 0 until model.series.count
        {
            let seriesIndex = stacked ? step : model.series.count - 1 - step
            let item        = ref model.series[seriesIndex]
            var xs:      Array!{f64}
            var tops:    Array!{f64}
            var bottoms: Array!{f64}
            for index in 0 until count
            {
                var value = item.numbers[index]
                if stacked
                {
                    let amount = percent and totals[index] ? value / totals[index] : value
                    value = floors[index] + amount
                }

                xs.add(plot.across(cast(u64, index), false))
                tops.add(plot.along(value))
                bottoms.add(plot.along(floors[index]))
                if stacked
                {
                    floors[index] = value
                }
            }

            var data: String = ChartPlot.pathThrough(xs.toSlice(), tops.toSlice(), false)
            var index        = count
            while index > 0
            {
                index -= 1
                data  += Format.toString(" L %{f2} %{f2}", xs[index], bottoms[index])
            }

            data += " Z"
            let color = ChartPlot.seriesColor(model, theme, cast(u64, seriesIndex))
            if not item.noFill
            {
                canvas.path(data, color, item.line and not item.noLine ? item.line : 0, Math.max(item.lineWidth, 1))
            }
        }
    }

    func paintPie(canvas: *ChartCanvas, model: *const ChartModel, theme: *const SlideTheme, left, top, right, bottom: f64)
    {
        let item     = ref model.series[0]
        let doughnut = model.family == .Doughnut
        let centerX  = (left + right) * 0.5
        let centerY  = (top + bottom) * 0.5
        let radius   = Math.min(right - left, bottom - top) * 0.5
        if radius < 8
        {
            return
        }

        let inner = doughnut ? radius * model.hole / 100 : 0.0
        var total = 0.0_f64
        for number in item.numbers
        {
            total += number
        }

        let baseSize = model.baseSize ? model.baseSize : 1000
        var angle    = model.firstAngle * Math.ConstF64.Pi / 180
        for number, index in item.numbers
        {
            let sweep = number / total * Math.ConstF64.TwoPi
            let color = ChartPlot.pointColor(model, theme, 0, cast(u64, index))
            let end   = angle + sweep
            let large = sweep > Math.ConstF64.Pi ? 1 : 0
            if sweep >= Math.ConstF64.TwoPi - 1e-6
            {
                var data: String = Format.toString("M %{f2} %{f2} A %{f2} %{f2} 0 1 1 %{f2} %{f2} A %{f2} %{f2} 0 1 1 %{f2} %{f2} Z", centerX, centerY - radius, radius, radius, centerX, centerY + radius, radius, radius, centerX, centerY - radius)
                if doughnut
                {
                    data += Format.toString(" M %{f2} %{f2} A %{f2} %{f2} 0 1 0 %{f2} %{f2} A %{f2} %{f2} 0 1 0 %{f2} %{f2} Z", centerX, centerY - inner, inner, inner, centerX, centerY + inner, inner, inner, centerX, centerY - inner)
                }

                canvas.path(data, color, 0, 0)
            }
            else if doughnut
            {
                canvas.path(Format.toString("M %{f2} %{f2} A %{f2} %{f2} 0 % 1 %{f2} %{f2} L %{f2} %{f2} A %{f2} %{f2} 0 % 0 %{f2} %{f2} Z",
                                            centerX + Math.sin(angle) * radius,
                                            centerY - Math.cos(angle) * radius,
                                            radius,
                                            radius,
                                            large,
                                            centerX + Math.sin(end) * radius,
                                            centerY - Math.cos(end) * radius,
                                            centerX + Math.sin(end) * inner,
                                            centerY - Math.cos(end) * inner,
                                            inner,
                                            inner,
                                            large,
                                            centerX + Math.sin(angle) * inner,
                                            centerY - Math.cos(angle) * inner),
                            color,
                            0,
                            0)
            }
            else
            {
                canvas.path(Format.toString("M %{f2} %{f2} L %{f2} %{f2} A %{f2} %{f2} 0 % 1 %{f2} %{f2} Z",
                                            centerX,
                                            centerY,
                                            centerX + Math.sin(angle) * radius,
                                            centerY - Math.cos(angle) * radius,
                                            radius,
                                            radius,
                                            large,
                                            centerX + Math.sin(end) * radius,
                                            centerY - Math.cos(end) * radius),
                            color,
                            0,
                            0)
            }

            let labels = ChartPlot.labelAt(model, 0, cast(u64, index))
            let text   = ChartPlot.labelText(model, ref labels, 0, cast(u64, index), total)
            if not text.isEmpty()
            {
                let middle   = angle + sweep * 0.5
                var place    = doughnut ? (radius + inner) * 0.5 : radius * 0.85
                let position = labels.position.toString()
                if position == "ctr"
                {
                    place = doughnut ? (radius + inner) * 0.5 : radius * 0.5
                }
                else if position == "outEnd"
                {
                    place = radius * 1.12
                }

                let size = ChartPlot.pixels(labels.size, baseSize)
                let x    = centerX + Math.sin(middle) * place
                let y    = centerY - Math.cos(middle) * place
                ChartPlot.paintLabel(canvas, text.toString(), size, x, y, "ctr", true, true, ChartPlot.labelInk(model, ref labels))
            }

            angle = end
        }
    }
}
