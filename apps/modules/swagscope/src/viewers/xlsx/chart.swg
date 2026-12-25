#global internal
#global namespace Viewers.Xlsx

using Core, Gui, Pixel

private const MaxChartPoints     = 4096_u32
private const MaxLinkedChartText = 8 * 1024 * 1024_u64
private const MaxChartSeries     = 8
private const ChartAccents       = ["accent1", "accent2", "accent3", "accent4", "accent5", "accent6"]
const ChartSeriesColors          = [0xFF4472C4_u32, 0xFFED7D31_u32, 0xFFA5A5A5_u32, 0xFFFFC000_u32,
                                    0xFF5B9BD5_u32, 0xFF70AD47_u32, 0xFF264478_u32, 0xFF9E480E_u32]

struct ChartPointGradient
{
    index:    u32
    gradient: ChartGradient
}

struct WorksheetChartSeries
{
    name:           string = ""
    values:         Array!{f64}
    xValues:        Array!{f64}
    curveMarker:    ChartMarker
    curveVisible:   bool
    curveWidth:     f32
    labels:         bool
    color:          u32
    outline:        u32
    outlineWidth:   f32
    gradient:       ChartGradient
    pointColors:    Array!{u32}
    pointGradients: Array!{ChartPointGradient}
    explosions:     Array!{u32}
    explosion:      u32
    pieLabels:      PieLabels
    asLine:         bool
    secondary:      bool
    labelPlace:     u8
    labelFormat:    NumberFormat
    labelLook:      ChartLabelLook
    hiddenLabels:   Array!{u32}     // The points whose own label is deleted.
    smooth:         bool
}

// The families of chart groups a plot area can hold, as the bits of `WorksheetChart.omittedKinds`.
const ChartKindLine    = 1_u32
const ChartKindColumn  = 2_u32
const ChartKindArea    = 4_u32
const ChartKindScatter = 8_u32
const ChartKindPie     = 16_u32
const ChartKindOther   = 32_u32

// Parts of a drawn series that are left out, in the same set of bits.
const ChartPartTrendline = 64_u32
const ChartPartErrorBars = 128_u32

private func chartGroupKind(token: *const Package.Token)->u32
{
    if token.isElement("lineChart") or token.isElement("line3DChart")
    {
        return ChartKindLine
    }

    if token.isElement("barChart") or token.isElement("bar3DChart")
    {
        return ChartKindColumn
    }

    if token.isElement("areaChart") or token.isElement("area3DChart")
    {
        return ChartKindArea
    }

    if token.isElement("scatterChart")
    {
        return ChartKindScatter
    }

    if token.isElement("pieChart") or
       token.isElement("pie3DChart") or
       token.isElement("doughnutChart") or
       token.isElement("ofPieChart")
    {
        return ChartKindPie
    }

    if token.isElement("radarChart") or
       token.isElement("bubbleChart") or
       token.isElement("stockChart") or
       token.isElement("surfaceChart") or
       token.isElement("surface3DChart")
    {
        return ChartKindOther
    }

    return 0
}

private func chartKindName(kind: u32)->string
{
    switch kind
    {
    case ChartKindLine:    return texts().ui_ChartKindLine
    case ChartKindColumn:  return texts().ui_ChartKindColumn
    case ChartKindArea:    return texts().ui_ChartKindArea
    case ChartKindScatter: return texts().ui_ChartKindScatter
    case ChartKindPie:     return texts().ui_ChartKindPie
    }

    return texts().ui_ChartKindOther
}

private enum ChartTitleRole
{
    None
    Chart
    Category
    Value
    SecondaryValue
}

// Axis identifiers of the chart groups, in the order the groups are saved. The first group owns
// the primary axes; a later group on other identifiers is drawn against the secondary value axis.
private struct ChartAxisIds
{
    group:          [2] u64
    groupCount:     u32
    primary:        [2] u64
    primaryCount:   u32
    secondary:      [2] u64
    secondaryCount: u32
}

impl ChartAxisIds
{
    mtd addGroupAxis(id: u64)
    {
        if .groupCount < 2
        {
            .group[.groupCount] = id
            .groupCount         += 1
        }
    }

    mtd const contains(ids: [2] u64, count: u32, id: u64)->bool
    {
        for index in 0 until count where ids[index] == id
        {
            return true
        }

        return false
    }

    // Closes the current group and reports whether it is drawn against the secondary axes.
    mtd finishGroup()->bool
    {
        if not .groupCount
        {
            return false
        }

        defer .groupCount = 0
        if not .primaryCount
        {
            for index in 0 until .groupCount
            {
                .primary[index] = .group[index]
            }

            .primaryCount = .groupCount
            return false
        }

        var shared = true
        for index in 0 until .groupCount where not .contains(.primary, .primaryCount, .group[index])
        {
            shared = false
        }

        if shared
        {
            return false
        }

        for index in 0 until .groupCount
        {
            .secondary[index] = .group[index]
        }

        .secondaryCount = .groupCount
        return true
    }

    mtd const isSecondary(id: u64)->bool => .contains(.secondary, .secondaryCount, id) and not .contains(.primary, .primaryCount, id)
}

private struct ChartCategoryGroup
{
    text:  string = ""
    first: u32
    last:  u32
    level: u32
}

struct ChartValueBounds
{
    minimum: f64 = Swag.F64.NaN
    maximum: f64 = Swag.F64.NaN
}

struct ChartValueScale
{
    low:      f64
    high:     f64
    step:     f64
    authored: bool
}

impl ChartValueScale
{
    func create(bounds: ChartValueBounds, minimum, maximum: f64, stack: ChartStack, margin: bool)->ChartValueScale
    {
        let fixedLow  = Math.isFinite(bounds.minimum)
        let fixedHigh = Math.isFinite(bounds.maximum)
        if (fixedLow or fixedHigh) and not (fixedLow and fixedHigh and bounds.maximum <= bounds.minimum)
        {
            let low  = fixedLow ? bounds.minimum : Math.min(minimum, bounds.maximum)
            let high = fixedHigh ? bounds.maximum : Math.max(maximum, bounds.minimum)
            let span = high - low
            if Math.isFinite(span)
            {
                // A fixed end outside the data still needs room for an automatic opposite end.
                let step         = chartTickStep(span > 0 ? span : Math.max(Math.abs(low), 1))
                let automatic    = chartAutoBounds(low, high, step, margin)
                let resolvedLow  = fixedLow ? low : Math.min(automatic.low, high - step)
                let resolvedHigh = fixedHigh ? high : Math.max(automatic.high, low + step)
                if resolvedHigh > resolvedLow and Math.isFinite(resolvedHigh - resolvedLow)
                {
                    return {resolvedLow, resolvedHigh, step, true}
                }
            }
        }

        let span      = maximum - minimum
        let step      = stack == .Percent and span <= 1 ? 0.1 : chartTickStep(span)
        let automatic = chartAutoBounds(minimum, maximum, step, margin)
        return {automatic.low, automatic.high, step}
    }

    mtd const divisions()->u32
    {
        let count = (.high - .low) / .step
        return cast(u32, Math.clamp(Math.round(count), 1, 24))
    }

    mtd const tickValue(tick, divisions: u32)->f64
    {
        if .authored
        {
            return tick == 0 ? .high : chartTickValue(.low, cast(f64, divisions - tick), .step)
        }

        return chartTickValue(.high, -cast(f64, tick), .step)
    }

    mtd const tickOffset(height: f32, tick, divisions: u32, value: f64)->f32
    {
        return .authored ? height * cast(f32, ((.high - value) / (.high - .low))) : height * cast(f32, tick) / cast(f32, divisions)
    }
}

struct WorksheetChart
{
    title:                    String
    categoryTitle:            String
    valueTitle:               String
    series:                   Array!{WorksheetChartSeries}
    categories:               Array!{string}
    groups:                   Array!{ChartCategoryGroup}
    levels:                   u32
    legend:                   bool
    legendPosition:           u8  = 'r'
    legendBox:                Math.Rectangle     // The box of a legend placed by hand (position `m`), in unzoomed pixels from the chart's corner.
    subtitle:                 String
    gridLines:                bool
    columns:                  bool
    horizontal:               bool
    area:                     bool
    line:                     bool
    line3D:                   bool
    reverseCategories:        bool
    reverseValues:            bool
    valueAxisTop:             bool
    transparent:              bool
    zoom:                     f32 = 1     // The sheet's view scale, which spaces the margins, ticks and legend swatches.
    background:               u32
    frame:                    u32 = 0xFFD9D9D9
    frameWidth:               f32 = 1
    gapWidth:                 u32 = 150
    overlap:                  s32
    valueBounds:              ChartValueBounds
    secondaryBounds:          ChartValueBounds
    hideValueLabels:          bool
    hideSecondaryValueLabels: bool
    axisFormat:               NumberFormat
    secondaryFormat:          NumberFormat
    secondaryTitle:           String
    secondaryAxis:            bool
    secondaryHidden:          bool
    stack:                    ChartStack
    calcScale:                bool           // Calc leaves an automatic axis a margin of 5 percent of the data span beyond the data.
    callouts:                 Array!{ChartCallout}     // Lines and text frames Calc floats over the chart.
    shiftedCategories:        bool           // The points of a line chart sit at the centers of their category slots, as columns do.
    secondaryStack:           ChartStack     // Stacking of a column group on the secondary axes, which clusters on its own.
    omittedKinds:             u32            // The ChartKind bits of the groups with series this chart cannot draw.
    pivot:                    bool
    plotFill:                 u32
    plotGradient:             ChartGradient
    backgroundGradient:       ChartGradient
    pie:                      PieKind
    pieRotation:              u32
    depthAngle:               f32 = 30
    depthRotation:            u32
    depthPercent:             f32 = 100
    pieHole:                  u32 = 50
    pieReversed:              bool     // Calc turns the slices counter-clockwise from the start angle.
    pieOuterFirst:            bool     // Calc puts the first series of a ring chart on the outer ring.
    pieVaryColors:            bool
    pieColors:                [MaxChartSeries] u32 = ChartSeriesColors
    pieLabels:                PieLabels
    scatter:                  ScatterStyle
    xAxis:                    ScatterAxis
    yAxis:                    ScatterAxis
    private cachedText = ConcatBuffer{granularity: 4096}
}

private func chartRange(reference: string, sheets: [..] const Sheet, sheetIndex: u64)->WorksheetVector fail
{
    let range = try worksheetVector(reference, sheets, sheetIndex)
    if range.count() > MaxChartPoints or not sheets[range.sheet].referenceAvailable(range)
    {
        fail Errors.InvalidFormatError{}
    }

    return range
}

private struct ChartData
{
    formula:    String
    points:     Array!{String}
    levels:     Array!{Array!{String}}
    savedCount: u32
}

// Literal and cached data carry explicit point indices. Gaps remain unpopulated.
private func readChartData(scan: *Package.Scanner, element: string)->ChartData
{
    var result: ChartData
    var index = 0_u32
    var field:  string = ""
    var level = Swag.U32.Max
    var token:  Package.Token
    while scan.next(ref token)
    {
        if token.kind == .Start
        {
            field = ""
            if token.isElement("pt")
            {
                index = catch StrConv.toU32(token.attribute("idx") orelse "") orelse MaxChartPoints
            }
            else if token.isElement("ptCount")
            {
                result.savedCount = Math.min(MaxChartPoints, catch StrConv.toU32(token.attribute("val") orelse "") orelse 0)
            }
            else if token.isElement("lvl") and not token.empty and result.levels.count < 8
            {
                level = cast(u32, result.levels.count)
                result.levels.resize(level + 1)
            }
            else if not token.empty and token.isElement("f")
            {
                field = "f"
            }
            else if not token.empty and token.isElement("v") and index < MaxChartPoints
            {
                let points = level == Swag.U32.Max ? ref result.points : ref result.levels[level]
                if index >= points.count
                {
                    points.resize(index + 1)
                }

                field = "v"
            }
        }
        else if token.kind == .End
        {
            if token.isElement(element)
            {
                break
            }

            if token.isElement("lvl")
            {
                level = Swag.U32.Max
            }

            if token.isElement("f") or token.isElement("v")
            {
                field = ""
            }
        }
        else if field == "f"
        {
            result.formula += token.text
        }
        else if field == "v"
        {
            let points = level == Swag.U32.Max ? ref result.points : ref result.levels[level]
            points[index] += token.text
        }
    }

    return result
}

func drawingHexColor(value: string)->u32
{
    if not Package.isRgbHex(value)
    {
        return 0
    }

    return 0xFF000000 | (catch StrConv.toU32(Format.toString("0x%", value)) orelse 0)
}

func readDrawingSolidFill(scan: *Package.Scanner, theme: *const Package.OfficeTheme, endName: string = "solidFill")->u32
{
    var color               = 0_u32
    var lightnessMultiplier = 1.0_f32
    var lightnessOffset     = 0.0_f32
    var saturation          = 1.0_f32
    var tint                = 1.0_f32
    var shade               = 1.0_f32
    var alpha               = 1.0_f32
    var token: Package.Token
    while scan.next(ref token)
    {
        if token.kind == .End and token.isElement(endName)
        {
            break
        }

        if token.kind != .Start
        {
            continue
        }

        let value = token.attribute("val") orelse ""
        if token.isElement("srgbClr")
        {
            color = drawingHexColor(value)
        }
        else if token.isElement("schemeClr")
        {
            let aliases = value == "tx1" ? "dk1" : value == "tx2" ? "dk2" : value == "bg1" ? "lt1" : value == "bg2" ? "lt2" : value
            color = drawingHexColor(theme.color(aliases))
        }
        else if token.isElement("sysClr")
        {
            color = drawingHexColor(token.attribute("lastClr") orelse "")
        }
        else if token.isElement("lumMod")
        {
            lightnessMultiplier = cast(f32, (catch StrConv.toU32(value) orelse 100_000)) / 100_000
        }
        else if token.isElement("lumOff")
        {
            lightnessOffset = cast(f32, (catch StrConv.toU32(value) orelse 0)) / 100_000
        }
        else if token.isElement("satMod")
        {
            saturation = cast(f32, (catch StrConv.toU32(value) orelse 100_000)) / 100_000
        }
        else if token.isElement("tint")
        {
            tint = cast(f32, (catch StrConv.toU32(value) orelse 100_000)) / 100_000
        }
        else if token.isElement("shade")
        {
            shade = cast(f32, (catch StrConv.toU32(value) orelse 100_000)) / 100_000
        }
        else if token.isElement("alpha")
        {
            alpha = cast(f32, (catch StrConv.toU32(value) orelse 100_000)) / 100_000
        }
    }

    if not color
    {
        return 0
    }

    var ink = Color.fromArgb(color)
    if lightnessMultiplier != 1 or lightnessOffset or saturation != 1
    {
        let hsl = ink.toHsl()
        ink = Color.fromHsl(hsl.h, Math.saturate(hsl.s * saturation), Math.saturate(hsl.l * lightnessMultiplier + lightnessOffset))
    }

    if tint != 1
    {
        ink = Color.lighter(ink, 1 - Math.saturate(tint))
    }

    if shade != 1
    {
        ink = Color.darker(ink, 1 - Math.saturate(shade))
    }

    return ink.withAlpha(cast(u8, Math.round(Math.saturate(alpha) * 255))).argb
}

struct DrawingPaintStyle
{
    fill:      u32
    gradient:  ChartGradient
    noFill:    bool
    line:      u32
    lineWidth: f32 = 2
    noLine:    bool
}

func readDrawingPaint(scan: *Package.Scanner, theme: *const Package.OfficeTheme)->DrawingPaintStyle
{
    var style: DrawingPaintStyle
    var lineDepth = 0_u32
    var depth     = 1_u32
    var token: Package.Token
    while scan.next(ref token)
    {
        if token.kind == .End
        {
            if depth == lineDepth
            {
                lineDepth = 0
            }

            depth -= 1
            if not depth
            {
                break
            }
        }
        else if token.kind == .Start
        {
            if depth == 1 and token.isElement("ln") and not token.empty
            {
                let width = catch StrConv.toU32(token.attribute("w") orelse "") orelse 19050
                style.lineWidth = Math.clamp(cast(f32, width) / 9525, 0.25, 16)
                depth           += 1
                lineDepth       = depth
            }
            else if token.isElement("noFill") and (depth == 1 or depth == lineDepth)
            {
                if lineDepth
                {
                    style.noLine = true
                }
                else
                {
                    style.noFill = true
                }

                if not token.empty
                {
                    depth += 1
                }
            }
            else if depth == 1 and not token.empty and token.isElement("pattFill")
            {
                let bitmap = readPatternFill(scan, theme, token.attribute("prst") orelse "pct50")
                style.fill = patternShade(bitmap.pattern, bitmap.ink, bitmap.paper)
            }
            else if depth == 1 and not token.empty and token.isElement("gradFill")
            {
                style.gradient = readChartGradient(scan, theme)
            }
            else if not token.empty and token.isElement("solidFill") and (depth == 1 or depth == lineDepth)
            {
                let color = readDrawingSolidFill(scan, theme)
                if lineDepth
                {
                    style.line = color
                }
                else
                {
                    style.fill = color
                }
            }
            else if not token.empty
            {
                depth += 1
            }
        }
    }

    return style
}

private func readChartPointStyle(scan: *Package.Scanner, theme: *const Package.OfficeTheme)->{index: u32, color: u32, explosion: u32, gradient: ChartGradient}
{
    var result = {index: MaxChartPoints, color: 0_u32, explosion: Swag.U32.Max, gradient: ChartGradient{}}
    var token: Package.Token
    while scan.next(ref token)
    {
        if token.kind == .End and token.isElement("dPt")
        {
            break
        }

        if token.kind != .Start
        {
            continue
        }

        if token.isElement("idx")
        {
            result.index = catch StrConv.toU32(token.attribute("val") orelse "") orelse MaxChartPoints
        }
        else if token.isElement("explosion")
        {
            result.explosion = Math.min(100, catch StrConv.toU32(token.attribute("val") orelse "") orelse 0)
        }
        else if token.isElement("spPr") and not token.empty
        {
            var paint = readDrawingPaint(scan, theme)
            result.color = paint.fill
            if not paint.gradient.stops.isEmpty()
            {
                if not result.color
                {
                    result.color = paint.gradient.stops[0].color.argb
                }

                result.gradient = #move paint.gradient
            }
        }
    }

    return result
}

private struct ChartReferences
{
    themeIndex:     u64 = Swag.U64.Max
    name:           ChartData
    categories:     ChartData
    values:         ChartData
    xValues:        ChartData
    marker:         ChartMarker
    labels:         bool
    paintStyle:     DrawingPaintStyle
    pointColors:    Array!{u32}
    pointGradients: Array!{ChartPointGradient}
    explosions:     Array!{u32}
    explosion:      u32
    pieLabels:      PieLabels
    labelPlace:     u8
    labelFormat:    String
    labelLook:      ChartLabelLook
    hiddenLabels:   Array!{u32}
    trendline:      bool
    errorBars:      bool
    smooth:         bool
}

// Reduces a saved data label position to the one a bar can honor: center, inside end, inside base or outside end.
private func chartLabelPlace(value: string)->u8
{
    switch value
    {
    case "ctr":    return 'c'_u8
    case "inEnd":  return 'i'_u8
    case "inBase": return 'b'_u8
    case "outEnd": return 'o'_u8
    default:       return 0
    }
}

private func readChartMarker(scan: *Package.Scanner, theme: *const Package.OfficeTheme)->ChartMarker
{
    var mark:  ChartMarker
    var token: Package.Token
    while scan.next(ref token)
    {
        if token.kind == .End and token.isElement("marker")
        {
            break
        }

        if token.kind != .Start
        {
            continue
        }

        let value = token.attribute("val") orelse ""
        if token.isElement("symbol")
        {
            switch value
            {
            case "none":     mark.kind = .None
            case "auto":     mark.kind = .Unspecified
            case "square":   mark.kind = .Square
            case "diamond":  mark.kind = .Diamond
            case "triangle": mark.kind = .Triangle
            case "plus":     mark.kind = .Cross
            case "x":        mark.kind = .X
            default:         mark.kind = .Circle
            }
        }
        else if token.isElement("size")
        {
            let points = catch StrConv.toU32(value) orelse 5
            mark.size = cast(f32, Math.clamp(points, 2, 72)) * (96.0 / 72.0)
        }
        else if token.isElement("spPr") and not token.empty
        {
            let style = readDrawingPaint(scan, theme)
            mark.color = style.fill ? style.fill : style.line
        }
    }

    return mark
}

// Moves past the children of the element that was just opened.
private func skipChartElement(scan: *Package.Scanner)
{
    var depth = 1_u32
    var token: Package.Token
    while depth and scan.next(ref token)
    {
        if token.kind == .End
        {
            depth -= 1
        }
        else if token.kind == .Start and not token.empty
        {
            depth += 1
        }
    }
}

// Reads the labels of a series that is not a pie. The look of a label never touches the look of its series.
private func readChartLabels(scan: *Package.Scanner, theme: *const Package.OfficeTheme, result: *ChartReferences)
{
    var inPoint = false
    var point   = 0_u32
    var token: Package.Token
    while scan.next(ref token)
    {
        if token.kind == .End and token.isElement("dLbls")
        {
            break
        }

        if token.isElement("dLbl")
        {
            inPoint = token.kind == .Start and not token.empty
        }
        else if token.kind != .Start
        {
            continue
        }
        else if inPoint
        {
            if token.isElement("idx")
            {
                point = catch StrConv.toU32(token.attribute("val") orelse "") orelse 0
            }
            else if token.isElement("delete") and
                    token.attribute("val") != "0" and
                    result.hiddenLabels.count < MaxChartPoints
            {
                result.hiddenLabels.add(point)
            }
        }
        else if token.isElement("extLst")
        {
            if not token.empty
            {
                skipChartElement(scan)
            }
        }
        else if result.labelLook.read(scan, ref token, theme)
        {
            continue
        }
        else if token.isElement("showVal")
        {
            result.labels = (token.attribute("val") orelse "1") != "0"
        }
        else if token.isElement("numFmt")
        {
            let linked = token.attribute("sourceLinked") orelse "0"
            if linked != "1" and linked != "true"
            {
                result.labelFormat = token.attribute("formatCode") orelse ""
            }
        }
        else if token.isElement("dLblPos")
        {
            result.labelPlace = chartLabelPlace(token.attribute("val") orelse "")
        }
    }
}

private func readChartSeries(scan: *Package.Scanner, theme: *const Package.OfficeTheme, pie: bool)->ChartReferences
{
    var result: ChartReferences
    var token:  Package.Token
    while scan.next(ref token)
    {
        if token.kind == .End and token.isElement("ser")
        {
            break
        }

        if token.kind != .Start
        {
            continue
        }

        if token.isElement("idx")
        {
            result.themeIndex = catch StrConv.toU64(token.attribute("val") orelse "") orelse Swag.U64.Max
        }
        else if token.isElement("tx") and not token.empty
        {
            result.name = readChartData(scan, "tx")
        }
        else if token.isElement("cat") and not token.empty
        {
            result.categories = readChartData(scan, "cat")
        }
        else if token.isElement("val") and not token.empty
        {
            result.values = readChartData(scan, "val")
        }
        else if token.isElement("xVal") and not token.empty
        {
            result.xValues = readChartData(scan, "xVal")
        }
        else if token.isElement("yVal") and not token.empty
        {
            result.values = readChartData(scan, "yVal")
        }
        else if token.isElement("marker") and not token.empty
        {
            result.marker = readChartMarker(scan, theme)
        }
        else if pie and token.isElement("dLbls") and not token.empty
        {
            result.pieLabels = readPieLabels(scan, theme)
        }
        else if token.isElement("dLbls") and not token.empty
        {
            readChartLabels(scan, theme, ref result)
        }
        else if (token.isElement("trendline") or token.isElement("errBars") or token.isElement("extLst")) and not token.empty
        {
            result.trendline = result.trendline or token.isElement("trendline")
            result.errorBars = result.errorBars or token.isElement("errBars")
            skipChartElement(scan)
        }
        else if pie and token.isElement("explosion")
        {
            result.explosion = Math.min(100, catch StrConv.toU32(token.attribute("val") orelse "") orelse 0)
        }
        else if token.isElement("smooth")
        {
            let value = token.attribute("val") orelse "1"
            result.smooth = value != "0" and value != "false"
        }
        else if token.isElement("spPr") and not token.empty
        {
            result.paintStyle = readDrawingPaint(scan, theme)
        }
        else if token.isElement("dPt") and not token.empty
        {
            var style = readChartPointStyle(scan, theme)
            if style.index < MaxChartPoints and style.color
            {
                if style.index >= result.pointColors.count
                {
                    result.pointColors.resize(style.index + 1)
                }

                result.pointColors[style.index] = style.color
            }

            if pie and style.index < MaxChartPoints and not style.gradient.stops.isEmpty()
            {
                result.pointGradients.add({style.index, #move style.gradient})
            }

            if pie and style.index < MaxChartPoints and style.explosion != Swag.U32.Max
            {
                while style.index >= result.explosions.count
                {
                    result.explosions.add(Swag.U32.Max)
                }

                result.explosions[style.index] = style.explosion
            }
        }
    }

    return result
}

private func chartValues(data: *const ChartData, sheets: [..] const Sheet, sheetIndex: u64, saved = false)->Array!{f64}
{
    let values      = catch chartRange(Latin1.trim(data.formula), sheets, sheetIndex) orelse {}
    var result: #returntype
    let cached      = Math.max(data.savedCount, cast(u32, data.points.count))
    let sourceCount = saved and cached ? 0 : values.count()
    for index in 0 until Math.max(sourceCount, cached)
    {
        var number = Swag.F64.NaN
        if index < sourceCount
        {
            let cell = sheets[values.sheet].cellAt(values.address(index))
            if cell and cell.numeric
            {
                number = cell.number
            }
        }

        if not Math.isFinite(number) and index < data.points.count
        {
            number = catch StrConv.toF64(Latin1.trim(data.points[index])) orelse Swag.F64.NaN
        }

        result.add(number)
    }

    return result
}

impl WorksheetChart
{
    mtd retainText(value: string)->string
    {
        if not value.count
        {
            return ""
        }

        let storage = .cachedText.reserveInPlace(value.count)
        Memory.copy(storage, value.buffer, value.count)
        return Swag.makeString(storage, value.count)
    }

    private mtd retainCellLabel(value: string, linked: bool)->string
    {
        if not linked
        {
            return value
        }

        // A linked worksheet may have been projected for this chart or may leave the sheet cache.
        return .cachedText.count() + value.count <= MaxLinkedChartText ? .retainText(value) : ""
    }

    private mtd appendSeries(references: *ChartReferences, sheets: [..] const Sheet, sheetIndex: u64, theme: *const Package.OfficeTheme, asLine: bool)
    {
        var entry = WorksheetChartSeries{labels: references.labels, asLine: asLine, labelPlace: references.labelPlace, smooth: references.smooth}
        entry.labelFormat.code = references.labelFormat
        entry.labelLook        = references.labelLook
        entry.hiddenLabels     = #move references.hiddenLabels
        .omittedKinds          |= (references.trendline ? ChartPartTrendline : 0) | (references.errorBars ? ChartPartErrorBars : 0)
        let themeIndex = references.themeIndex == Swag.U64.Max ? .series.count : references.themeIndex
        entry.pointColors = #move references.pointColors
        if .pie != .None
        {
            entry.color          = references.paintStyle.fill
            entry.explosion      = references.explosion
            entry.explosions     = #move references.explosions
            entry.pointGradients = #move references.pointGradients
            entry.pointGradients.sort(func(a, b) => a.index <=> b.index)
            entry.pieLabels = references.pieLabels
        }
        else if .scatter != .None
        {
            entry.xValues     = chartValues(ref references.xValues, sheets, sheetIndex)
            entry.curveMarker = references.marker
            if entry.curveMarker.kind == .Unspecified
            {
                entry.curveMarker.kind = .scatter == .Lines ? .None : .Circle
            }

            entry.curveVisible = .scatter != .Markers and not references.paintStyle.noLine
            entry.curveWidth   = references.paintStyle.lineWidth
            entry.color        = references.paintStyle.line
        }
        else if .line3D
        {
            entry.color    = references.paintStyle.fill
            entry.gradient = #move references.paintStyle.gradient
            if not entry.gradient.stops.isEmpty()
            {
                entry.color = entry.gradient.stops[0].color.argb
            }
            else if not entry.color and themeIndex < ChartAccents.count
            {
                entry.color = drawingHexColor(theme.color(ChartAccents[themeIndex]))
            }

            entry.outline      = references.paintStyle.line
            entry.outlineWidth = references.paintStyle.lineWidth
        }
        else if asLine or .line
        {
            entry.curveMarker  = references.marker
            entry.curveVisible = not references.paintStyle.noLine
            entry.curveWidth   = references.paintStyle.lineWidth
            entry.color        = references.paintStyle.line
            if not entry.color and themeIndex < ChartAccents.count
            {
                entry.color = drawingHexColor(theme.color(ChartAccents[themeIndex]))
            }
        }
        else if .columns or .horizontal or .area
        {
            entry.color    = references.paintStyle.fill
            entry.gradient = #move references.paintStyle.gradient
            if not entry.gradient.stops.isEmpty()
            {
                entry.color = entry.gradient.stops[0].color.argb
            }

            if (.stack != .None or .area) and not references.paintStyle.noLine
            {
                entry.outline      = references.paintStyle.line
                entry.outlineWidth = references.paintStyle.lineWidth
            }

            if not entry.color and themeIndex < ChartAccents.count
            {
                entry.color = drawingHexColor(theme.color(ChartAccents[themeIndex]))
            }
        }

        let name = catch chartRange(Latin1.trim(references.name.formula), sheets, sheetIndex) orelse {}
        if name.count() == 1 and (not .pivot or references.name.points.isEmpty())
        {
            let cell = sheets[name.sheet].cellAt(name.first)
            if cell
            {
                entry.name = .retainCellLabel(cell.text, name.sheet != sheetIndex)
            }
        }

        if not entry.name.count and not references.name.points.isEmpty()
        {
            entry.name = .retainText(references.name.points[0])
        }

        entry.values = chartValues(ref references.values, sheets, sheetIndex, saved: .pivot)
        var finite = false
        for number, index in entry.values where Math.isFinite(number)
        {
            if .scatter == .None or (index < entry.xValues.count and Math.isFinite(entry.xValues[index]))
            {
                finite = true
                break
            }
        }

        if not finite
        {
            return
        }

        if .categories.isEmpty() and not references.categories.levels.isEmpty()
        {
            .addCategoryLevels(ref references.categories, cast(u32, entry.values.count))
        }
        else if .categories.isEmpty()
        {
            // Pivot sources may contain rows the saved chart excluded, such as a grand total.
            let labels      = catch chartRange(Latin1.trim(references.categories.formula), sheets, sheetIndex) orelse {}
            let pointCount  = cast(u32, references.categories.points.count)
            let cached      = .pivot ? Math.max(references.categories.savedCount, pointCount) : pointCount
            let sourceCount = .pivot and cached ? 0 : labels.count()
            for index in 0 until Math.max(sourceCount, cached)
            {
                var text: string = ""
                if index < sourceCount
                {
                    let cell = sheets[labels.sheet].cellAt(labels.address(index))
                    if cell
                    {
                        text = .retainCellLabel(cell.text, labels.sheet != sheetIndex)
                    }
                }

                if not text.count and index < references.categories.points.count
                {
                    text = .retainText(references.categories.points[index])
                }

                .categories.add(text)
            }
        }

        .series.add(#move entry)
    }

    private mtd addCategoryLevels(data: *const ChartData, count: u32)
    {
        let leaf = ref data.levels[0]
        for index in 0 until count
        {
            .categories.add(index < leaf.count ? .retainText(leaf[index]) : "")
        }

        for ref entries, level in data.levels where level > 0
        {
            var first = Swag.U32.Max
            for ref text, index in entries where index < count and not text.isEmpty()
            {
                if first != Swag.U32.Max
                {
                    .groups[.groups.count - 1].last = cast(u32, index)
                }

                first = cast(u32, index)
                .groups.add({.retainText(deref text), first, count, cast(u32, level - 1)})
                .levels = cast(u32, level)
            }
        }
    }

    func parse(source: string, sheets: [..] const Sheet, sheetIndex: u64, theme: *const Package.OfficeTheme)->WorksheetChart
    {
        var result:      #returntype
        var scan               = Package.Scanner.create(source)
        var token:       Package.Token
        var line               = false
        var bar                = false
        var area               = false
        var scatter            = false
        var pie                = false
        var firstScatterAxis   = true
        var valueAxis          = false
        var valueScaling       = false
        var valueBounds: ChartValueBounds
        var categoryAxis       = false
        var afterChart         = false
        var plot               = false
        var depthView          = false
        var lineMarkers        = false
        var titleDeclared      = false
        var titleHasTextSource = false
        var automaticTitle     = false
        var titleRole:   ChartTitleRole
        var titleText          = false
        var comboLine          = false
        var flipPending        = false
        var secondaryAxis      = false
        var groupLabels        = false
        var groupPlace         = 0_u8
        var groupFormat: String
        var groupStart         = 0_u64
        var extraBar           = false
        var groupKind          = 0_u32
        var groupSeries        = 0_u32
        var groupBase          = 0_u64
        var axes:        ChartAxisIds
        while scan.next(ref token)
        {
            if token.kind == .Start
            {
                let kind = plot ? chartGroupKind(token) : 0
                if kind and not token.empty
                {
                    groupKind   = kind
                    groupSeries = 0
                    groupBase   = result.series.count
                }
                else if groupKind and token.isElement("ser")
                {
                    groupSeries += 1
                }

                if token.isElement("pivotSource")
                {
                    result.pivot = true
                }
                else if token.isElement("plotArea")
                {
                    plot = not token.empty
                }
                else if token.isElement("lineChart") or token.isElement("line3DChart")
                {
                    groupStart = result.series.count
                    if not token.empty and result.series.isEmpty()
                    {
                        line          = true
                        result.line   = true
                        result.line3D = token.isElement("line3DChart")
                    }
                    else if not token.empty and
                            (result.columns or (result.line and not result.line3D)) and
                            token.isElement("lineChart")
                    {
                        // A line group over a column group, or beside another line group, keeps its own series and may use the secondary axis.
                        line      = true
                        comboLine = true
                    }
                }
                else if line and token.isElement("marker")
                {
                    let enabled = token.attribute("val")
                    lineMarkers = enabled != "0" and enabled != "false"
                }
                else if token.isElement("barChart")
                {
                    groupStart  = result.series.count
                    flipPending = not token.empty and
                                  not result.series.isEmpty() and
                                  result.line and
                                  not result.line3D
                    extraBar = not token.empty and
                               not flipPending and
                               result.columns and
                               not result.horizontal and
                               not result.series.isEmpty()
                    bar = not token.empty and (result.series.isEmpty() or flipPending or extraBar)
                }
                else if token.isElement("areaChart")
                {
                    area        = not token.empty and result.series.isEmpty()
                    result.area = area
                }
                else if (token.isElement("pieChart") or
                         token.isElement("pie3DChart") or
                         token.isElement("doughnutChart")) and
                        not token.empty and
                        result.series.isEmpty()
                {
                    pie        = true
                    result.pie = token.isElement("pie3DChart") ? .Depth : token.isElement("pieChart") ? .Pie : .Doughnut
                }
                else if token.isElement("view3D")
                {
                    depthView = not token.empty
                }
                else if depthView and token.isElement("rotX")
                {
                    let rotation = catch StrConv.toS32(token.attribute("val") orelse "") orelse 30
                    result.depthAngle = cast(f32, Math.abs(Math.clamp(rotation, -90, 90)))
                }
                else if depthView and token.isElement("rotY")
                {
                    result.depthRotation = (catch StrConv.toU32(token.attribute("val") orelse "") orelse 0) % 360
                }
                else if depthView and token.isElement("depthPercent")
                {
                    let depth = catch StrConv.toU32(token.attribute("val") orelse "") orelse 100
                    result.depthPercent = cast(f32, Math.clamp(depth, 20, 2000))
                }
                else if pie and token.isElement("varyColors")
                {
                    let value = token.attribute("val")
                    result.pieVaryColors = value != "0" and value != "false"
                }
                else if pie and token.isElement("firstSliceAng")
                {
                    result.pieRotation = (catch StrConv.toU32(token.attribute("val") orelse "") orelse 0) % 360
                }
                else if pie and token.isElement("holeSize")
                {
                    result.pieHole = Math.clamp(catch StrConv.toU32(token.attribute("val") orelse "") orelse 50, 10, 90)
                }
                else if pie and token.isElement("dLbls") and not token.empty
                {
                    result.pieLabels = readPieLabels(ref scan, theme)
                }
                else if token.isElement("scatterChart") and not token.empty and result.series.isEmpty()
                {
                    scatter        = true
                    result.scatter = .Markers
                }
                else if scatter and token.isElement("scatterStyle")
                {
                    switch token.attribute("val")
                    {
                    case "line", "smooth": result.scatter = .Lines
                    case "lineMarker", "smoothMarker": result.scatter = .LinesAndMarkers
                    default: result.scatter = .Markers
                    }
                }
                else if bar and token.isElement("barDir")
                {
                    let direction = token.attribute("val")
                    if (flipPending or extraBar) and direction != "col"
                    {
                        bar      = false
                        extraBar = false
                    }
                    else if extraBar
                    {
                        // A further column group joins the columns; its stacking and cluster are its own.
                    }
                    else
                    {
                        if flipPending
                        {
                            // The saved line group came first: its series become the overlay of the column group.
                            for ref series in result.series
                            {
                                series.asLine = true
                            }

                            result.line = false
                        }

                        result.columns    = direction == "col"
                        result.horizontal = direction == "bar"
                    }

                    flipPending = false
                }
                else if extraBar and token.isElement("grouping")
                {
                    let grouping = token.attribute("val")
                    result.secondaryStack = grouping == "stacked" ? ChartStack.Values : grouping == "percentStacked" ? ChartStack.Percent : ChartStack.None
                }
                else if (bar or area or (line and result.line3D)) and token.isElement("grouping")
                {
                    switch token.attribute("val")
                    {
                    case "stacked":
                        result.stack = .Values

                    case "percentStacked":
                        result.stack = .Percent

                    case "clustered", "standard":
                        break

                    default:
                        result.columns    = false
                        result.horizontal = false
                        result.area       = false
                        area              = false
                        bar               = false
                    }
                }
                else if (line or area or scatter or pie or (bar and (result.columns or result.horizontal))) and
                        token.isElement("ser") and
                        not token.empty and
                        result.series.count < MaxChartSeries and
                        ((result.pie != .Pie and result.pie != .Depth) or result.series.isEmpty())
                {
                    var references = readChartSeries(ref scan, theme, pie)
                    result.appendSeries(ref references, sheets, sheetIndex, theme, comboLine)
                }
                else if token.isElement("axId") and not valueAxis and not categoryAxis and (line or bar)
                {
                    axes.addGroupAxis(catch StrConv.toU64(token.attribute("val") orelse "") orelse Swag.U64.Max)
                }
                else if token.isElement("axId") and valueAxis
                {
                    secondaryAxis        = axes.isSecondary(catch StrConv.toU64(token.attribute("val") orelse "") orelse Swag.U64.Max)
                    result.secondaryAxis = result.secondaryAxis or secondaryAxis
                }
                else if token.isElement("title")
                {
                    let role = categoryAxis ? ChartTitleRole.Category : valueAxis ? (secondaryAxis ? ChartTitleRole.SecondaryValue : .Value) : .Chart
                    titleDeclared = titleDeclared or role == .Chart
                    if not token.empty
                    {
                        titleRole = role
                    }
                }
                else if titleRole == .Chart and token.isElement("tx")
                {
                    titleHasTextSource = true
                }
                else if token.isElement("autoTitleDeleted")
                {
                    let value = token.attribute("val") orelse ""
                    automaticTitle = value == "0" or value == "false"
                }
                else if titleRole != .None and (token.isElement("t") or token.isElement("v"))
                {
                    titleText = not token.empty
                }
                else if token.isElement("legend")
                {
                    result.legend = true
                }
                else if token.isElement("legendPos")
                {
                    let position = token.attribute("val") orelse ""
                    if position.count == 1
                    {
                        result.legendPosition = position[0]
                    }
                }
                else if bar and token.isElement("gapWidth")
                {
                    result.gapWidth = Math.min(500, catch StrConv.toU32(token.attribute("val") orelse "") orelse 150)
                }
                else if bar and token.isElement("overlap")
                {
                    result.overlap = Math.clamp(catch StrConv.toS32(token.attribute("val") orelse "") orelse 0, -100, 100)
                }
                else if (bar or comboLine) and token.isElement("showVal")
                {
                    groupLabels = (token.attribute("val") orelse "1") != "0"
                }
                else if (bar or comboLine) and token.isElement("dLblPos")
                {
                    groupPlace = chartLabelPlace(token.attribute("val") orelse "")
                }
                else if (bar or comboLine) and
                        not valueAxis and
                        not categoryAxis and
                        token.isElement("numFmt")
                {
                    let linked = token.attribute("sourceLinked") orelse "0"
                    groupFormat = linked == "1" or linked == "true" ? "" : token.attribute("formatCode") orelse ""
                }
                else if token.isElement("valAx")
                {
                    if result.scatter != .None and not token.empty
                    {
                        var axis = readScatterAxis(ref scan)
                        if axis.position == 'b'_u8 or
                           axis.position == 't'_u8 or
                           (not axis.position and firstScatterAxis)
                        {
                            result.xAxis = #move axis
                        }
                        else
                        {
                            result.yAxis = #move axis
                        }

                        firstScatterAxis = false
                    }
                    else
                    {
                        valueAxis   = not token.empty
                        valueBounds = {}
                    }
                }
                else if token.isElement("catAx")
                {
                    categoryAxis = not token.empty
                }
                else if categoryAxis and token.isElement("orientation")
                {
                    result.reverseCategories = token.attribute("val") == "maxMin"
                }
                else if valueAxis and not secondaryAxis and token.isElement("orientation")
                {
                    result.reverseValues = token.attribute("val") == "maxMin"
                }
                else if valueAxis and token.isElement("scaling")
                {
                    valueScaling = not token.empty
                }
                else if valueScaling and token.isElement("min")
                {
                    valueBounds.minimum = catch StrConv.toF64(token.attribute("val") orelse "") orelse Swag.F64.NaN
                }
                else if valueScaling and token.isElement("max")
                {
                    valueBounds.maximum = catch StrConv.toF64(token.attribute("val") orelse "") orelse Swag.F64.NaN
                }
                else if valueAxis and not secondaryAxis and token.isElement("axPos")
                {
                    result.valueAxisTop = token.attribute("val") == "t"
                }
                else if valueAxis and token.isElement("numFmt")
                {
                    let code = token.attribute("formatCode") orelse ""
                    if secondaryAxis
                    {
                        result.secondaryFormat.code = code
                    }
                    else
                    {
                        result.axisFormat.code = code
                    }
                }
                else if valueAxis and not secondaryAxis and token.isElement("crossBetween")
                {
                    // The points of a line sit at the centers of their category slots, or on the ticks.
                    result.shiftedCategories = result.line and not result.area and token.attribute("val") == "between"
                }
                else if valueAxis and token.isElement("tickLblPos")
                {
                    let hidden = token.attribute("val") == "none"
                    if secondaryAxis
                    {
                        result.hideSecondaryValueLabels = hidden
                    }
                    else
                    {
                        result.hideValueLabels = hidden
                    }
                }
                else if valueAxis and secondaryAxis and token.isElement("delete")
                {
                    let deleted = token.attribute("val") orelse "1"
                    result.secondaryHidden = deleted != "0" and deleted != "false"
                }
                else if plot and
                        (result.stack != .None or result.area) and
                        not categoryAxis and
                        not valueAxis and
                        not bar and
                        not area and
                        token.isElement("spPr") and
                        not token.empty
                {
                    var paint = readDrawingPaint(ref scan, theme)
                    result.plotFill     = paint.fill
                    result.plotGradient = #move paint.gradient
                }
                else if afterChart and token.isElement("spPr") and not token.empty
                {
                    var paint = readDrawingPaint(ref scan, theme)
                    afterChart                = false
                    result.transparent        = paint.noFill
                    result.background         = paint.fill
                    result.backgroundGradient = #move paint.gradient
                    if paint.line
                    {
                        result.frame      = paint.line
                        result.frameWidth = paint.lineWidth
                    }
                    else if paint.noLine
                    {
                        result.frame = 0
                    }
                }
                else if token.isElement("majorGridlines")
                {
                    result.gridLines = true
                }
            }
            else if token.kind == .End
            {
                if groupKind and chartGroupKind(token) == groupKind
                {
                    // A group that saved series without adding any of them is left out of the drawing.
                    if groupSeries and result.series.count == groupBase
                    {
                        result.omittedKinds |= groupKind
                    }

                    groupKind = 0
                }

                if token.isElement("lineChart") or
                   token.isElement("line3DChart") or
                   token.isElement("barChart")
                {
                    let secondary = axes.finishGroup()
                    if extraBar and not secondary
                    {
                        // On the primary axes the group shares the first group's cluster and stacking.
                        result.secondaryStack = .None
                    }

                    for index in groupStart until result.series.count
                    {
                        result.series[index].secondary = secondary
                        result.series[index].labels    = result.series[index].labels or groupLabels
                        if not result.series[index].labelPlace
                        {
                            result.series[index].labelPlace = groupPlace
                        }

                        if result.series[index].labelFormat.code.isEmpty()
                        {
                            result.series[index].labelFormat.code = groupFormat
                        }
                    }

                    groupLabels = false
                    groupPlace  = 0
                    groupFormat.clear()
                }

                if token.isElement("lineChart") or token.isElement("line3DChart")
                {
                    line      = false
                    comboLine = false
                }
                else if token.isElement("barChart")
                {
                    bar      = false
                    extraBar = false
                }
                else if token.isElement("areaChart")
                {
                    area = false
                }
                else if token.isElement("scatterChart")
                {
                    scatter = false
                }
                else if token.isElement("pieChart") or
                        token.isElement("pie3DChart") or
                        token.isElement("doughnutChart")
                {
                    pie = false
                }
                else if token.isElement("view3D")
                {
                    depthView = false
                }
                else if token.isElement("plotArea")
                {
                    plot = false
                }
                else if token.isElement("chart")
                {
                    afterChart = true
                }
                else if token.isElement("valAx")
                {
                    if valueAxis and secondaryAxis
                    {
                        result.secondaryBounds = valueBounds
                    }
                    else if valueAxis
                    {
                        result.valueBounds = valueBounds
                    }

                    valueAxis     = false
                    valueScaling  = false
                    secondaryAxis = false
                }
                else if valueAxis and token.isElement("scaling")
                {
                    valueScaling = false
                }
                else if token.isElement("catAx")
                {
                    categoryAxis = false
                }
                else if token.isElement("title")
                {
                    titleRole = .None
                }
                else if token.isElement("t") or token.isElement("v")
                {
                    titleText = false
                }
            }
            else if titleText
            {
                switch titleRole
                {
                case .Chart:          result.title += token.text
                case .Category:       result.categoryTitle += token.text
                case .Value:          result.valueTitle += token.text
                case .SecondaryValue: result.secondaryTitle += token.text
                default:              break
                }
            }
        }

        if titleDeclared and
           automaticTitle and
           not titleHasTextSource and
           result.title.isEmpty() and
           result.series.count == 1
        {
            result.title = result.series[0].name
        }

        if result.pie != .None
        {
            for name, index in ChartAccents
            {
                let color = drawingHexColor(theme.color(name))
                if color
                {
                    result.pieColors[index] = color
                }
            }
        }

        if result.line or result.columns
        {
            const DefaultMarkers: [6] ChartMarkerKind = [.Square, .Diamond, .Triangle, .Cross, .X, .Circle]
            for ref series, index in result.series where (series.asLine or result.line) and series.curveMarker.kind == .Unspecified
            {
                series.curveMarker.kind = lineMarkers ? DefaultMarkers[index % DefaultMarkers.count] : .None
            }
        }

        // The category axis uses ordinal labels when no category range is saved.
        if (result.columns or result.horizontal or result.area or result.line) and result.categories.isEmpty()
        {
            var count = 0_u64
            for ref series in result.series
            {
                count = Math.max(count, series.values.count)
            }

            for index in 1 until count + 1
            {
                result.categories.add(result.retainText(Format.toString("%", index)))
            }
        }

        return result
    }

    mtd const retainedBytes()->u64
    {
        var bytes = .title.count + .categoryTitle.count + .valueTitle.count + .axisFormat.code.count + .cachedText.count() + .categories.count * #sizeof(string) + .series.count * #sizeof(WorksheetChartSeries)
        bytes += .groups.count * #sizeof(ChartCategoryGroup)
        bytes += .xAxis.title.count + .yAxis.title.count + .xAxis.format.code.count + .yAxis.format.code.count
        for ref series in .series
        {
            bytes += (series.values.count + series.xValues.count) * #sizeof(f64) + series.gradient.stops.count * #sizeof(GradientStop)
            bytes += (series.pointColors.count + series.explosions.count) * #sizeof(u32) + series.pointGradients.count * #sizeof(ChartPointGradient)
            for ref gradient in series.pointGradients
            {
                bytes += gradient.gradient.stops.count * #sizeof(GradientStop)
            }
        }

        return bytes
    }

    mtd const valueLabel(value: f64)->String
    {
        let stored = generalNumber(value)
        if .axisFormat.code.isEmpty()
        {
            return .stack == .Percent ? NumberFormat.builtIn(9).format(stored).text : stored
        }

        return .axisFormat.format(stored).text
    }

    mtd const paint(painter: *Painter, outer: Math.Rectangle, labelFont, titleFont: *Font)
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
        where ends painter
    {
        .paintBody(painter, outer, labelFont, titleFont)
        if .legendIsManual() and outer.width >= 120 and outer.height >= 90
        {
            .paintManualLegend(painter, outer, labelFont)
        }

        if not .subtitle.isEmpty() and
           .pie == .None and
           not .horizontal and
           outer.width >= 120 and
           outer.height >= 90
        {
            // The subtitle sits under the title the cartesian painter centers a little below the top.
            painter.pushClippingRect(outer)
            painter.drawStringCenter(outer.horzCenter(), .subtitleCenter(outer, labelFont, titleFont), .subtitle, labelFont, Color.fromArgb(0xFF595959))
            painter.popClippingRect()
        }

        if not .callouts.isEmpty() and outer.width >= 120 and outer.height >= 90
        {
            .paintCallouts(painter, outer, labelFont)
        }

        if .omittedKinds and outer.width >= 120 and outer.height >= 90
        {
            .paintOmission(painter, outer, labelFont)
        }
    }

    // Names the groups this chart saves and cannot draw, in the chart's own corner.
    private mtd const paintOmission(painter: *Painter, outer: Math.Rectangle, font: *Font)
    {
        var names: String
        const Kinds = [ChartKindLine, ChartKindColumn, ChartKindArea, ChartKindScatter, ChartKindPie, ChartKindOther]
        for kind in Kinds where (.omittedKinds & kind) != 0
        {
            if not names.isEmpty()
            {
                names += ", "
            }

            names += chartKindName(kind)
        }

        var text = names.isEmpty() ? String{} : Format.toString(texts().ui_ChartGroupsOmitted, names)
        names.clear()
        for part in [ChartPartTrendline, ChartPartErrorBars] where (.omittedKinds & part) != 0
        {
            names += names.isEmpty() ? "" : ", "
            names += part == ChartPartTrendline ? texts().ui_ChartTrendlines : texts().ui_ChartErrorBars
        }

        if not names.isEmpty()
        {
            text += text.isEmpty() ? "" : " · "
            text += Format.toString(texts().ui_ChartPartsOmitted, names)
        }

        let z = .zoom
        painter.pushClippingRect(outer)
        painter.drawString(outer.x + 8 * z, font.opticalLineTop(outer.y + 10 * z), text, font, Color.fromArgb(0xFF8A8A8A))
        painter.popClippingRect()
    }

    // The centre line of the subtitle the cartesian painter draws under its title.
    private mtd const subtitleCenter(outer: Math.Rectangle, labelFont, titleFont: *Font)->f32
    {
        return outer.y + Math.min(outer.height * 0.13, 36 * .zoom) + Math.max((titleFont.height + labelFont.height) * 0.5 + 2 * .zoom, 36 * .zoom)
    }

    private mtd const paintBody(painter: *Painter, outer: Math.Rectangle, labelFont, titleFont: *Font)
    {
        var bounds = outer
        if bounds.width < 120 or bounds.height < 90
        {
            return
        }

        let border = Color.fromArgb(0xFFD9D9D9)
        let ink    = Color.fromArgb(0xFF3F3F3F)
        let z      = .zoom
        painter.pushClippingRect(bounds)
        defer painter.popClippingRect()
        if not .transparent
        {
            painter.fillRect(bounds, Color.fromArgb(.background ? .background : 0xFFFFFFFF_u32))
            if not .backgroundGradient.stops.isEmpty()
            {
                painter.fillRect(bounds, .backgroundGradient.brush(bounds))
            }

            if .frame
            {
                painter.drawRect(bounds, Color.fromArgb(.frame), .frameWidth)
            }
        }

        if .pie != .None
        {
            .paintPie(painter, bounds, labelFont, titleFont)
            return
        }

        if .legend and .legendPosition == 'b' and not .series.isEmpty()
        {
            bounds.height -= .paintBottomLegend(painter, bounds, labelFont)
        }

        var titleShift = 0.0_f32
        if .legendOnLeft() and not .series.isEmpty()
        {
            titleShift   = .paintLeftLegend(painter, bounds, labelFont)
            bounds.x     += titleShift
            bounds.width -= titleShift
        }

        if .line3D
        {
            .paintRibbonChart(painter, bounds, labelFont, titleFont, titleShift)
            return
        }

        if .scatter != .None
        {
            .paintScatter(painter, bounds, labelFont, titleFont, titleShift)
            return
        }

        if not .horizontal and not .title.isEmpty()
        {
            painter.drawStringCenter(bounds.x + (bounds.width - titleShift) * 0.5, bounds.y + Math.min(bounds.height * 0.13, 36 * z), .title, titleFont, ink)
        }

        var minimum          = 0.0_f64
        var maximum          = 0.0_f64
        var secondaryMinimum = 0.0_f64
        var secondaryMaximum = 0.0_f64
        var count            = 0_u64
        var legendWidth      = 0.0_f32
        for ref series in .series
        {
            count = Math.max(count, series.values.count)
            let mode = series.secondary ? .secondaryStack : .stack
            for value in series.values where Math.isFinite(value) and (series.asLine or mode == .None)
            {
                if series.secondary
                {
                    secondaryMinimum = Math.min(secondaryMinimum, value)
                    secondaryMaximum = Math.max(secondaryMaximum, value)
                }
                else
                {
                    minimum = Math.min(minimum, value)
                    maximum = Math.max(maximum, value)
                }
            }

            if .legendOnRight()
            {
                legendWidth = Math.max(legendWidth, Painter.measureStringSnapped(series.name, labelFont) + 32 * z)
            }
        }

        var stack = ChartStackLayout.create(.series.toSlice(), count, .stack, false)
        var secondaryStack = ChartStackLayout.create(.series.toSlice(), count, .secondaryStack, true)
        if .stack != .None
        {
            minimum = Math.min(minimum, stack.minimum)
            maximum = Math.max(maximum, stack.maximum)
        }

        if .secondaryStack != .None
        {
            secondaryMinimum = Math.min(secondaryMinimum, secondaryStack.minimum)
            secondaryMaximum = Math.max(secondaryMaximum, secondaryStack.maximum)
        }

        let span = maximum - minimum
        if not count or not Math.isFinite(span)
        {
            return
        }

        // Calc keeps a margin between the data and an automatic axis end: the 3,350 total of a stacked
        // chart ends its axis at 4,000, where an exact major unit adds one more.
        let margin = .calcScale and .stack != .Percent

        // Horizontal bars still use their own automatic-axis layout.
        let primary = ChartValueScale.create(.horizontal ? ChartValueBounds{} : .valueBounds, minimum, maximum, .stack, margin)
        let low     = primary.low
        let high    = primary.high
        if not Math.isFinite(high - low)
        {
            return
        }

        // Series on the secondary value axis share the categories and keep a scale of their own.
        let secondary     = ChartValueScale.create(.secondaryBounds, secondaryMinimum, secondaryMaximum, .secondaryStack, .calcScale and .secondaryStack != .Percent)
        let secondaryLow  = secondary.low
        let secondaryHigh = secondary.high
        if .horizontal
        {
            .paintHorizontalBars(painter, bounds, labelFont, titleFont, count, low, high, primary.step, legendWidth, ref stack, titleShift)
            return
        }

        let highText           = .valueLabel(high)
        let lowText            = .valueLabel(low)
        let valueTitleSpace    = .valueTitle.isEmpty() ? 0 : labelFont.height + 8 * z
        let categoryTitleSpace = .categoryTitle.isEmpty() ? 0 : labelFont.height + 7 * z
        let labelWidth         = .hideValueLabels ? 0 : Math.max(Painter.measureStringSnapped(highText, labelFont),
                                                                 Painter.measureStringSnapped(lowText, labelFont))
        let leftMargin = labelWidth + 18 * z + valueTitleSpace
        var topMargin  = .title.isEmpty() ? (.columns ? 32.0_f32 : 14.0_f32) * z : Math.min(bounds.height * 0.26, 73 * z)
        if not .subtitle.isEmpty()
        {
            // Calc moves the plot down under the subtitle, about 26 pixels below its text.
            topMargin = Math.max(topMargin, .subtitleCenter(bounds, labelFont, titleFont) - bounds.y + 26 * z)
        }

        if .legendOnTop()
        {
            let stripY = .title.isEmpty() ? 6.0_f32 * z : Math.min(bounds.height * 0.13, 36 * z) + 16 * z
            topMargin = Math.max(topMargin, stripY + .paintLegendStrip(painter, bounds, labelFont, true, bounds.y + stripY))
        }

        let groupHeight   = labelFont.height + 5 * z
        let groupingSpace = Math.min(cast(f32, .levels) * groupHeight, bounds.height * 0.24)

        // Calc leaves about 26 pixels under the plot for the category labels.
        let bottomMargin  = (.calcScale ? 26.0_f32 * z + groupingSpace : .columns ? 32.0_f32 * z + groupingSpace : .area ? 32.0_f32 * z : 43.0_f32 * z) + categoryTitleSpace
        let showSecondary = .secondaryAxis and not .secondaryHidden and Math.isFinite(secondaryHigh - secondaryLow)
        var rightMargin   = 0.0_f32
        if showSecondary
        {
            let labelSpace = .hideSecondaryValueLabels ? 0 : Math.max(Painter.measureStringSnapped(.valueLabelFor(true, secondaryHigh), labelFont),
                                                                      Painter.measureStringSnapped(.valueLabelFor(true, secondaryLow), labelFont))
            rightMargin = labelSpace + 14 * z + (.secondaryTitle.isEmpty() ? 0 : labelFont.height + 8 * z)
        }

        let plot = Math.Rectangle{bounds.x + leftMargin, bounds.y + topMargin,
                                  bounds.width - leftMargin - rightMargin - Math.min(legendWidth, bounds.width * 0.3) - 16 * z,
                                  bounds.height - topMargin - bottomMargin}
        if plot.isEmpty()
        {
            return
        }

        if .plotFill
        {
            painter.fillRect(plot, Color.fromArgb(.plotFill))
        }
        else if not .plotGradient.stops.isEmpty()
        {
            painter.fillRect(plot, .plotGradient.brush(plot))
        }

        let axis = .columns ? Color.fromArgb(0xFFA3ADC0) : border
        if .columns
        {
            painter.drawLine(plot.x, plot.y, plot.x, plot.bottom(), axis)
        }

        let divisions = primary.divisions()
        for tick in 0 until divisions + 1
        {
            let value = primary.tickValue(tick, divisions)
            let y     = plot.y + primary.tickOffset(plot.height, tick, divisions, value)
            if .gridLines or tick == divisions
            {
                painter.drawLine(plot.x, y, plot.right(), y, tick == divisions ? axis : border)
            }

            if .columns
            {
                painter.drawLine(plot.x - 4 * z, y, plot.x, y, axis)
            }

            if not .hideValueLabels
            {
                let label = .valueLabel(value)
                let width = Painter.measureStringSnapped(label, labelFont)
                painter.drawString(plot.x - width - 8 * z, labelFont.opticalLineTop(y), label, labelFont, ink)
            }
        }

        if showSecondary
        {
            let divisions = secondary.divisions()
            for tick in 0 until divisions + 1
            {
                let value = secondary.tickValue(tick, divisions)
                let y     = plot.y + secondary.tickOffset(plot.height, tick, divisions, value)
                painter.drawLine(plot.right(), y, plot.right() + 4 * z, y, axis)
                if not .hideSecondaryValueLabels
                {
                    painter.drawString(plot.right() + 8 * z, labelFont.opticalLineTop(y), .valueLabelFor(true, value), labelFont, ink)
                }
            }

            painter.drawLine(plot.right(), plot.y, plot.right(), plot.bottom(), axis)
            if not .secondaryTitle.isEmpty()
            {
                .paintVerticalAxisTitle(painter, {plot.right() + rightMargin - labelFont.height * 0.5 - 2 * z, plot.vertCenter()}, .secondaryTitle, labelFont, ink)
            }
        }

        let intervals  = Math.max(count - 1, 1)
        let labels     = cast(u64, Math.max(Math.floor(plot.width / (26 * z)), 1))
        let slotWidth  = plot.width / cast(f32, count)
        let labelEvery = Math.max((count + labels - 1) / labels, 1)
        let centered   = .columns or .shiftedCategories
        for category, index in .categories where index < count and index % labelEvery == 0
        {
            if centered
            {
                let x = plot.x + slotWidth * (cast(f32, index) + 0.5)
                painter.drawStringCenter(x, plot.bottom() + 13 * z, category, labelFont, ink)
                continue
            }

            let x         = plot.x + plot.width * cast(f32, index) / cast(f32, intervals)
            let labelSlot = plot.width / cast(f32, intervals) * cast(f32, labelEvery)
            if .area or Painter.measureStringSnapped(category, labelFont) + 8 * z <= labelSlot
            {
                painter.drawStringCenter(x, plot.bottom() + 13 * z, category, labelFont, ink)
                continue
            }

            let center = Math.Vector2{x - 7 * z, plot.bottom() + 18 * z}
            let pivot  = painter.transform().transformPoint(center)
            painter.pushTransform()
            painter.rotateTransform(Math.Angle.fromDegrees(-45), pivot.x, pivot.y)
            painter.drawStringCenter(center.x, center.y, category, labelFont, ink)
            painter.popTransform()
        }

        if not .valueTitle.isEmpty()
        {
            .paintVerticalAxisTitle(painter, {bounds.x + labelFont.height * 0.75, plot.vertCenter()}, .valueTitle, labelFont, ink)
        }

        if not .categoryTitle.isEmpty()
        {
            painter.drawStringCenter(plot.horzCenter(), bounds.bottom() - labelFont.height * 0.75, .categoryTitle, labelFont, ink)
        }

        if .columns and not .groups.isEmpty()
        {
            .paintColumnGroups(painter, plot, labelFont, ink, axis, slotWidth, groupHeight, groupingSpace)
        }

        // The columns of each value axis form a cluster of their own over the same categories.
        var barCounts: [2] u32
        for ref series in .series where not series.asLine
        {
            barCounts[series.secondary ? 1 : 0] += 1
        }

        let stackedGroups: [2] bool = [.stack != .None, .secondaryStack != .None]
        let stacked = .stack != .None
        if .area
        {
            if primary.authored
            {
                painter.pushClippingRect(plot)
            }

            for position in 0 until .series.count
            {
                // In an overlaid area the first saved series is in front of the others.
                let index  = stacked ? position : .series.count - 1 - position
                let series = ref .series[index]
                let color  = Color.fromArgb(series.color ? series.color : ChartSeriesColors[index])
                paintChartArea(painter, plot, series, count, low, high, ref stack, color)
            }

            if primary.authored
            {
                painter.popClippingRect()
            }
        }

        // Column series are painted first so that overlaid line series stay in front of them.
        var barIndexes: [2] u32
        for pass in 0 until 2
        {
            for ref series, seriesIndex in .series where series.asLine == (pass == 1)
            {
                let color       = Color.fromArgb(series.color ? series.color : ChartSeriesColors[seriesIndex])
                let scale       = series.secondary ? secondary : primary
                let seriesLow   = scale.low
                let seriesHigh  = scale.high
                var previous: Math.Vector2
                var hasPrevious = false
                let group       = series.secondary ? 1 : 0
                let thisBar     = barIndexes[group]
                let stacked     = stackedGroups[group]
                let cluster     = stacked ? 1 : cast(f32, barCounts[group])
                let barWidth    = slotWidth / (cluster + cast(f32, .gapWidth) / 100)
                if not series.asLine
                {
                    barIndexes[group] += 1
                }

                // A smoothed series needs the points around each segment, so every position is known beforehand.
                var curve:   Array!{Math.Vector2}
                var moments: Array!{f64}
                if series.smooth and series.curveVisible and not .area
                {
                    for value, index in series.values
                    {
                        let curveX = centered ? Math.mulAdd(slotWidth, cast(f32, index) + 0.5, plot.x) : plot.x + plot.width * cast(f32, index) / cast(f32, intervals)
                        let curveY = Math.isFinite(value) ? Math.mulAdd(plot.height, cast(f32, (seriesHigh - value) / (seriesHigh - seriesLow)), plot.y) : Swag.F32.NaN
                        curve.add({curveX, curveY})
                    }

                    if .calcScale
                    {
                        moments = naturalSplineMoments(curve.toSlice())
                    }
                }

                if scale.authored
                {
                    painter.pushClippingRect(plot)
                }

                for value, index in series.values where not .area
                {
                    if not Math.isFinite(value)
                    {
                        hasPrevious = false
                        continue
                    }

                    let pointX = centered ? Math.mulAdd(slotWidth, cast(f32, index) + 0.5, plot.x) : plot.x + plot.width * cast(f32, index) / cast(f32, intervals)
                    let point  = Math.Vector2{pointX, Math.mulAdd(plot.height, cast(f32, (seriesHigh - value) / (seriesHigh - seriesLow)), plot.y)}
                    if .columns and not series.asLine
                    {
                        let center   = plot.x + slotWidth * (cast(f32, index) + 0.5)
                        let x        = stacked ? center - barWidth * 0.5 : center + barWidth * (cast(f32, thisBar) - cluster * 0.5)
                        let segment  = series.secondary ? secondaryStack.segment(index, value) : stack.segment(index, value)
                        let top      = plot.y + plot.height * cast(f32, ((seriesHigh - segment.end) / (seriesHigh - seriesLow)))
                        let baseline = plot.y + plot.height * cast(f32, ((seriesHigh - segment.start) / (seriesHigh - seriesLow)))
                        let authored = index < series.pointColors.count and series.pointColors[index] != 0
                        let fill     = authored ? Color.fromArgb(series.pointColors[index]) : color
                        let bar      = Math.Rectangle{x, Math.min(top, baseline), barWidth, Math.abs(top - baseline)}
                        painter.fillRect(bar, authored or series.gradient.stops.isEmpty() ? Brush.createSolid(fill) : series.gradient.brush(bar))
                        if series.outline and not bar.isEmpty()
                        {
                            painter.drawRect(bar, Color.fromArgb(series.outline), series.outlineWidth)
                        }

                        if series.labels and not series.hiddenLabels.contains(cast(u32, index))
                        {
                            // A stacked segment is labelled at its center, a clustered bar above its end.
                            let place  = series.labelPlace ? series.labelPlace : stacked ? 'c'_u8 : 'o'_u8
                            var labelY = top + (value < 0 ? 11 * z : -11 * z)
                            if place == 'c'_u8
                            {
                                labelY = (top + baseline) * 0.5
                            }
                            else if place == 'i'_u8
                            {
                                labelY = top + (value < 0 ? -11 * z : 11 * z)
                            }
                            else if place == 'b'_u8
                            {
                                labelY = baseline + (value < 0 ? 11 * z : -11 * z)
                            }

                            series.labelLook.paint(painter, {x + barWidth * 0.5, labelY}, .seriesLabel(series, value, true), labelFont, ink, z)
                        }

                        continue
                    }

                    if hasPrevious and series.curveVisible
                    {
                        if series.smooth and .calcScale
                        {
                            drawSplineSegment(painter, previous, point, moments[index - 1], moments[index], color, series.curveWidth)
                        }
                        else if series.smooth
                        {
                            let before = index >= 2 ? chartNeighbour(curve.toSlice(), index - 2, previous) : previous
                            let after  = chartNeighbour(curve.toSlice(), index + 1, point)
                            drawSmoothSegment(painter, before, previous, point, after, color, series.curveWidth)
                        }
                        else
                        {
                            painter.drawLine(previous.x, previous.y, point.x, point.y, color, series.curveWidth)
                        }
                    }

                    drawChartMarker(painter, series.curveMarker, point, color)
                    if series.labels and not series.hiddenLabels.contains(cast(u32, index))
                    {
                        series.labelLook.paint(painter, {point.x, point.y - 11 * z}, .seriesLabel(series, value, false), labelFont, ink, z)
                    }

                    previous    = point
                    hasPrevious = true
                }

                if scale.authored
                {
                    painter.popClippingRect()
                }

                if .legendOnRight()
                {
                    let x = plot.right() + rightMargin + 12 * z
                    let y = plot.y + plot.height * 0.5 + cast(f32, seriesIndex) * 16 * z
                    .paintLegendEntry(painter, labelFont, seriesIndex, x, y, ink)
                }
            }
        }
    }

    // Data labels show the stored value; a percent-stacked chart still labels values, not shares,
    // and its axis format is the percentage scale of the axis, not the format of the values.
    // A format saved with the series wins over the axis format.
    mtd const seriesLabel(series: *const WorksheetChartSeries, value: f64, bar: bool)->String
    {
        if not series.labelFormat.code.isEmpty()
        {
            return series.labelFormat.format(generalNumber(value)).text
        }

        return bar ? .dataLabel(value) : .valueLabelFor(series.secondary, value)
    }

    private mtd const dataLabel(value: f64)->String
    {
        if .stack == .Percent
        {
            return generalNumber(value)
        }

        return .valueLabel(value)
    }

    private mtd const paintVerticalAxisTitle(painter: *Painter, position: Math.Vector2, title: string, font: *Font, ink: Color)
    {
        let pivot = painter.transform().transformPoint(position)
        painter.pushTransform()
        painter.rotateTransform(Math.Angle.fromDegrees(-90), pivot.x, pivot.y)
        painter.drawStringCenter(position.x, position.y, title, font, ink)
        painter.popTransform()
    }

    private mtd const paintColumnGroups(painter: *Painter, plot: Math.Rectangle, labelFont: *Font, ink, rule: Color, slot, lineHeight, space: f32)
    {
        for ref group in .groups
        {
            let y = plot.bottom() + 22 + cast(f32, group.level) * lineHeight
            if y + lineHeight > plot.bottom() + space + 22
            {
                continue
            }

            let first = plot.x + cast(f32, group.first) * slot
            let last  = plot.x + cast(f32, group.last) * slot
            painter.drawLine(first, y, last, y, rule)
            painter.drawLine(first, y, first, y + lineHeight, rule)
            painter.drawLine(last, y, last, y + lineHeight, rule)
            painter.pushClippingRect({first, y, last - first, lineHeight})
            painter.drawStringCenter((first + last) * 0.5, y + lineHeight * 0.5, group.text, labelFont, ink)
            painter.popClippingRect()
        }
    }

    // Centers the title over the chart, whose left `shift` was given to a legend column.
    mtd const paintWrappedTitle(painter: *Painter, area: Math.Rectangle, font: *Font, ink: Color, shift: f32 = 0)->f32
    {
        var bounds = area
        bounds.x     -= shift
        bounds.width += shift
        if .title.isEmpty()
        {
            return 10
        }

        let width  = bounds.width - 16
        let lines  = Painter.measureStringSnapped(.title, font) > width ? 2 : 1
        let height = Math.min(cast(f32, lines) * font.height + 5, bounds.height * 0.32)
        var title: RichString
        title.set(.title)
        var format: RichStringFormat
        format.font.regular  = font
        format.palette[0]    = ink
        format.flags         = .WordWrap | .Clip
        format.horzAlignment = .Center
        format.vertAlignment = .Center
        format.maxLines      = cast(u32, lines)
        painter.drawRichString({bounds.x + 8, bounds.y + 4, width, height}, ref title, format)
        return height + 10
    }

    private mtd const paintHorizontalBars(painter: *Painter, bounds: Math.Rectangle, labelFont, titleFont: *Font, count: u64, low, high, step: f64, legendWidth: f32, stack: *ChartStackLayout, titleShift: f32)
    {
        let ink  = Color.fromArgb(0xFF3F3F3F)
        let rule = Color.fromArgb(0xFFD9D9D9)
        let z    = .zoom
        var categoryWidth = 0_f32
        for category, index in .categories where index < count
        {
            categoryWidth = Math.max(categoryWidth, Painter.measureStringSnapped(category, labelFont))
        }

        let categoryTitleSpace = .categoryTitle.isEmpty() ? 0 : labelFont.height + 8 * z
        let valueTitleSpace    = .valueTitle.isEmpty() ? 0 : labelFont.height + 7 * z
        let leftMargin         = Math.min(categoryWidth + 18 * z, bounds.width * 0.4) + categoryTitleSpace
        let titleSpace         = .paintWrappedTitle(painter, bounds, titleFont, ink, titleShift)
        let tickSpace          = labelFont.height + 13 * z
        var legendSpace        = 0.0_f32
        if .legendOnTop()
        {
            legendSpace = .paintLegendStrip(painter, bounds, labelFont, true, bounds.y + (.title.isEmpty() ? 4.0_f32 * z : titleSpace - 4 * z))
        }

        let topMargin    = titleSpace + legendSpace + (.valueAxisTop ? tickSpace + valueTitleSpace : 0)
        let bottomMargin = .valueAxisTop ? 12.0_f32 * z : tickSpace + valueTitleSpace + 4 * z
        let plot         = Math.Rectangle{bounds.x + leftMargin, bounds.y + topMargin,
                                          bounds.width - leftMargin - Math.min(legendWidth, bounds.width * 0.3) - 16 * z,
                                          bounds.height - topMargin - bottomMargin}
        if plot.isEmpty()
        {
            return
        }

        if .plotFill
        {
            painter.fillRect(plot, Color.fromArgb(.plotFill))
        }
        else if not .plotGradient.stops.isEmpty()
        {
            painter.fillRect(plot, .plotGradient.brush(plot))
        }

        let divisions = cast(u32, Math.max(Math.min(24.0, Math.round((high - low) / step)), 1.0))
        let labelY    = .valueAxisTop ? plot.y - 12 * z : plot.bottom() + 13 * z
        for tick in 0 until divisions + 1
        {
            let ratio = cast(f32, tick) / cast(f32, divisions)
            let x     = plot.x + plot.width * (.reverseValues ? 1 - ratio : ratio)
            if .gridLines
            {
                painter.drawLine(x, plot.y, x, plot.bottom(), rule)
            }

            painter.drawStringCenter(x, labelY, .valueLabel(chartTickValue(low, cast(f64, tick), step)), labelFont, ink)
        }

        if not .categoryTitle.isEmpty()
        {
            .paintVerticalAxisTitle(painter, {bounds.x + labelFont.height * 0.75, plot.vertCenter()}, .categoryTitle, labelFont, ink)
        }

        if not .valueTitle.isEmpty()
        {
            let y = .valueAxisTop ? bounds.y + titleSpace + labelFont.height * 0.75 : bounds.bottom() - labelFont.height * 0.75
            painter.drawStringCenter(plot.horzCenter(), y, .valueTitle, labelFont, ink)
        }

        let slot       = plot.height / cast(f32, count)
        let labelEvery = cast(u64, Math.max(Math.ceil(labelFont.height / slot), 1))
        painter.pushClippingRect({bounds.x, plot.y, leftMargin, plot.height})
        for category, index in .categories where index < count and index % labelEvery == 0
        {
            let row   = .reverseCategories ? index : count - index - 1
            let y     = plot.y + (cast(f32, row) + 0.5) * slot
            let width = Painter.measureStringSnapped(category, labelFont)
            painter.drawString(plot.x - width - 8 * z, labelFont.opticalLineTop(y), category, labelFont, ink)
        }

        painter.popClippingRect()

        let spacing   = .stack == .None ? 1 - cast(f32, .overlap) / 100 : 0
        let cluster   = 1 + cast(f32, .series.count - 1) * spacing
        let thickness = slot / (cluster + cast(f32, .gapWidth) / 100)
        for ref series, seriesIndex in .series
        {
            let color = Color.fromArgb(series.color ? series.color : ChartSeriesColors[seriesIndex])
            let verticalOffset = (cast(f32, seriesIndex) * spacing - cluster * 0.5) * thickness
            for value, index in series.values where Math.isFinite(value)
            {
                let row      = .reverseCategories ? index : count - index - 1
                let y        = plot.y + (cast(f32, row) + 0.5) * slot + verticalOffset
                let segment  = stack.segment(index, value)
                let end      = cast(f32, ((segment.end - low) / (high - low)))
                let start    = cast(f32, ((segment.start - low) / (high - low)))
                let x        = plot.x + plot.width * (.reverseValues ? 1 - end : end)
                let baseline = plot.x + plot.width * (.reverseValues ? 1 - start : start)
                let authored = index < series.pointColors.count and series.pointColors[index] != 0
                let fill     = authored ? Color.fromArgb(series.pointColors[index]) : color
                let bar      = Math.Rectangle{Math.min(x, baseline), y, Math.abs(x - baseline), thickness}
                painter.fillRect(bar, authored or series.gradient.stops.isEmpty() ? Brush.createSolid(fill) : series.gradient.brush(bar))
                if series.outline and not bar.isEmpty()
                {
                    painter.drawRect(bar, Color.fromArgb(series.outline), series.outlineWidth)
                }

                if series.labels and not series.hiddenLabels.contains(cast(u32, index))
                {
                    let label  = .seriesLabel(series, value, true)
                    let width  = Painter.measureStringSnapped(label, labelFont)
                    let place  = series.labelPlace ? series.labelPlace : .stack != .None ? 'c'_u8 : 'o'_u8
                    var labelX = x >= baseline ? x + 3 * z : x - width - 3 * z
                    if place == 'c'_u8
                    {
                        labelX = (x + baseline - width) * 0.5
                    }
                    else if place == 'i'_u8
                    {
                        labelX = x >= baseline ? x - width - 3 : x + 3
                    }
                    else if place == 'b'_u8
                    {
                        labelX = x >= baseline ? baseline + 3 : baseline - width - 3
                    }

                    series.labelLook.paint(painter, {labelX + width / 2, y + thickness * 0.5}, label, labelFont, ink, z)
                }
            }

            if .legendOnRight()
            {
                let x = plot.right() + 12
                let y = plot.y + plot.height * 0.5 + cast(f32, seriesIndex) * 16
                .paintLegendEntry(painter, labelFont, seriesIndex, x, y, ink)
            }
        }
    }
}

// The ends of an automatic value axis: the major units around the data, plus, when `margin`
// is set, room for 5 percent of the data span beyond an end the data does not already clear.
func chartAutoBounds(minimum, maximum, step: f64, margin: bool)->{low: f64, high: f64}
{
    var result: #returntype
    result.low  = Math.floor(minimum / step) * step
    result.high = Math.max(result.low + step, Math.ceil(maximum / step) * step)
    if margin
    {
        let room = 0.05 * (maximum - minimum)
        if maximum > 0
        {
            result.high = Math.max(result.high, Math.ceil((maximum + room) / step) * step)
        }

        if minimum < 0
        {
            result.low = Math.min(result.low, Math.floor((minimum - room) / step) * step)
        }
    }

    return result
}

// The value of the tick `count` steps above `origin`, or below it when `count` is negative.
//
// An origin such as 0.3 is not an exact multiple of its step, and the tick on zero then gets a tiny remainder, which
// a label would print as "-0%". A value that is negligible beside the step is zero.
func chartTickValue(origin, count, step: f64)->f64
{
    let value = origin + count * step
    return Math.abs(value) < Math.abs(step) * 1e-9 ? 0 : value
}

func chartTickStep(span: f64)->f64
{
    if span <= 0
    {
        return 1
    }

    let raw       = span / 9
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
