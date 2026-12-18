#global internal
#global namespace Viewers.Pptx

using Core, Pixel

private const ChartSourceLimit = 1024 * 1024_u64
private const ChartPointLimit  = 512_u64
private const ChartSeriesLimit = 16_u64
private const ChartFrameLimit  = 8_u64

enum ChartFamily
{
    None
    Bar
    Line
    Area
    Pie
    Doughnut
    Scatter
}

enum ChartGrouping
{
    Clustered
    Stacked
    Percent
}

private enum ChartField
{
    None
    Title
    Category
    Value
    XValue
}

// One authored per-point color, such as a pie slice.
struct ChartPointFill
{
    index: u64
    color: u32
}

// Data label switches, from a `dLbls` element of a series or of the whole chart group.
struct ChartLabels
{
    present:   bool
    hidden:    bool
    value:     bool
    percent:   bool
    category:  bool
    series:    bool
    format:    String
    position:  String
    separator: String
    size:      u32
    ink:       u32
}

struct ChartSeries
{
    family:     ChartFamily
    title:      String
    values:     Array!{String}
    numbers:    Array!{f64}
    xs:         Array!{f64}
    fill:       u32
    line:       u32
    lineWidth:  f64
    noLine:     bool
    noFill:     bool
    dashes:     String
    marker:     String
    markerSize: f64
    markerFill: u32
    smooth:     bool
    points:     Array!{ChartPointFill}
    labels:     ChartLabels
    format:     String
}

struct ChartAxis
{
    id:        u64  = Swag.U64.Max
    category:  bool
    position:  u8
    deleted:   bool
    grid:      bool
    gridColor: u32
    lineColor: u32
    noLine:    bool
    reversed:  bool
    ticks:     bool = true
    between:   bool = true
    labelsAt:  String
    format:    String
    linked:    bool = true
    minimum:   f64  = Swag.F64.NaN
    maximum:   f64  = Swag.F64.NaN
    unit:      f64  = Swag.F64.NaN
    crossesAt: f64  = Swag.F64.NaN
    crosses:   String
    title:     String
    size:      u32
    ink:       u32
}

private struct ChartGroup
{
    family:     ChartFamily
    horizontal: bool
    grouping:   ChartGrouping
    varyColors: bool
    axes:       Array!{u64}
    labels:     ChartLabels
}

// The authored content of one chart: its family, series, axes and text, resolved to colors.
struct ChartModel
{
    family:          ChartFamily
    horizontal:      bool
    grouping:        ChartGrouping
    gap:             f64  = 150
    overlap:         f64  = Swag.F64.NaN
    firstAngle:      f64
    hole:            f64  = 50
    markers:         bool = true
    lines:           bool = true
    title:           String
    titleSize:       u32
    titleBold:       bool = true
    titleInk:        u32
    legendInk:       u32
    baseInk:         u32
    varyColors:      bool
    hasTitle:        bool
    legend:          bool
    legendAt:        u8   = 'r'_u8
    legendSize:      u32
    baseSize:        u32
    chartFill:       u32
    plotFill:        u32
    categories:      Array!{String}
    series:          Array!{ChartSeries}
    axes:            Array!{ChartAxis}
    labels:          ChartLabels
    lineLabels:      ChartLabels
    columnCount:     u64
    categoryAxisId:  u64  = Swag.U64.Max
    primaryAxisId:   u64  = Swag.U64.Max
    secondaryAxisId: u64  = Swag.U64.Max
}

impl ChartModel
{
    mtd const hasSecondaryLine()->bool => .secondaryAxisId != Swag.U64.Max
}

// One bounded cached chart, keyed by its relationship on the slide.
struct SlideChart
{
    relationshipId: String
    model:          ChartModel
    supported:      bool
}

// The slide canvas markup, the reading view and the plain text of one chart.
struct ChartMarkup
{
    html:      String
    reading:   String
    plainText: String
}

private func booleanValue(token: *const Package.Token)->bool
{
    let value = token.attribute("val") orelse "1"
    return value == "1" or value == "true"
}

private func sizeValue(token: *const Package.Token)->u32
{
    return catch StrConv.toU32(token.attribute("sz") orelse "") orelse 0
}

private func groupAxis(group: *const ChartGroup, axes: [..] const ChartAxis, category: bool)->maybe *const ChartAxis
{
    for id in group.axes where id != Swag.U64.Max
    {
        for ref axis in axes where axis.id == id and axis.category == category
        {
            return axis
        }
    }

    return null
}

private func supportedValueAxis(axis: *const ChartAxis)->bool
{
    for number in [axis.minimum, axis.maximum, axis.unit] where not Math.isNaN(number)
    {
        if not Math.isFinite(number) or Math.abs(number) > 1e100
        {
            return false
        }
    }

    return (Math.isNaN(axis.unit) or axis.unit > 0) and
           (Math.isNaN(axis.minimum) or Math.isNaN(axis.maximum) or axis.minimum < axis.maximum)
}

impl SlideChart
{
    // Reads bounded cached series and accepts two families when clustered columns and a line share
    // their category cache and use different value axes.
    func parse(source, relationshipId: string, theme: *const SlideTheme)->SlideChart fail
    {
        var result: #returntype
        result.relationshipId = relationshipId
        var model:      ChartModel
        var series:     Array!{ChartSeries}
        var groups:     Array!{ChartGroup}
        var scan            = Package.Scanner.create(source)
        var token:      Package.Token
        var inGroup         = false
        var unsupported     = false
        var inSeries        = false
        var inMarker        = false
        var inPoint         = false
        var inLabels        = false
        var inLabel         = false
        var inSeparator     = false
        var inTitle         = false
        var inLegend        = false
        var inAxis          = false
        var inAxisTitle     = false
        var inGrid          = false
        var inLine          = false
        var inPlot          = false
        var afterChart      = false
        var inTitleText     = false
        var inAxisText      = false
        var inFormatCode    = false
        var inTextProps     = false
        var titleDeleted    = false
        var shape           = 0
        var pointIndex      = Swag.U64.Max
        var pointColorIndex = Swag.U64.Max
        var sequentialIndex = 0_u64
        var field           = ChartField.None
        var inValue         = false
        var value:      String
        var formatCode: String

        while scan.next(ref token)
        {
            if token.kind == .Start
            {
                if token.isElement("barChart") or
                   token.isElement("lineChart") or
                   token.isElement("areaChart") or
                   token.isElement("pieChart") or
                   token.isElement("doughnutChart") or
                   token.isElement("scatterChart")
                {
                    var family = ChartFamily.Bar
                    if token.isElement("lineChart")
                    {
                        family = .Line
                    }
                    else if token.isElement("areaChart")
                    {
                        family = .Area
                    }
                    else if token.isElement("pieChart")
                    {
                        family = .Pie
                    }
                    else if token.isElement("doughnutChart")
                    {
                        family = .Doughnut
                    }
                    else if token.isElement("scatterChart")
                    {
                        family = .Scatter
                    }

                    var group = ChartGroup{family: family}
                    if not groups.isEmpty() and groups.back().family == family
                    {
                        // Plain charts already accept repeated groups of one family with shared settings.
                        let previous = groups.backPtr()
                        group.horizontal = previous.horizontal
                        group.grouping   = previous.grouping
                        group.varyColors = previous.varyColors
                        group.labels     = previous.labels
                    }

                    groups.add(group)
                    inGroup = not token.empty
                }
                else if token.isElement("radarChart") or
                        token.isElement("stockChart") or
                        token.isElement("surfaceChart") or
                        token.isElement("surface3DChart") or
                        token.isElement("bubbleChart") or
                        token.isElement("bar3DChart") or
                        token.isElement("line3DChart") or
                        token.isElement("area3DChart") or
                        token.isElement("pie3DChart") or
                        token.isElement("ofPieChart")
                {
                    unsupported = true
                }
                else if token.isElement("plotArea")
                {
                    inPlot = not token.empty
                }
                else if token.isElement("title")
                {
                    if inAxis
                    {
                        inAxisTitle = not token.empty
                    }
                    else
                    {
                        model.hasTitle = true
                        inTitle        = not token.empty
                    }
                }
                else if token.isElement("autoTitleDeleted")
                {
                    titleDeleted = booleanValue(ref token)
                }
                else if token.isElement("legend")
                {
                    model.legend = true
                    inLegend     = not token.empty
                }
                else if inLegend and token.isElement("legendPos")
                {
                    let position = token.attribute("val") orelse "r"
                    model.legendAt = position == "b" ? 'b'_u8 : position == "t" ? 't'_u8 : position == "l" ? 'l'_u8 : 'r'_u8
                }
                else if token.isElement("catAx") or
                        token.isElement("dateAx") or
                        token.isElement("valAx") or
                        token.isElement("serAx")
                {
                    model.axes.add({category: token.isElement("catAx") or token.isElement("dateAx")})
                    inAxis = not token.empty
                }
                else if token.isElement("axId")
                {
                    let id = catch StrConv.toU64(token.attribute("val") orelse "") orelse Swag.U64.Max
                    if inAxis
                    {
                        model.axes.backPtr().id = id
                    }
                    else if inGroup and not inSeries and groups.back().axes.count < 3
                    {
                        groups.backPtr().axes.add(id)
                    }
                }
                else if inAxis and not inAxisTitle and token.isElement("axPos")
                {
                    let position = token.attribute("val") orelse "b"
                    model.axes.backPtr().position = position == "b" ? 'b'_u8 : position == "t" ? 't'_u8 : position == "r" ? 'r'_u8 : 'l'_u8
                }
                else if inAxis and not inAxisTitle and token.isElement("orientation")
                {
                    model.axes.backPtr().reversed = (token.attribute("val") orelse "") == "maxMin"
                }
                else if inAxis and not inAxisTitle and token.isElement("min")
                {
                    model.axes.backPtr().minimum = catch StrConv.toF64(token.attribute("val") orelse "") orelse Swag.F64.NaN
                }
                else if inAxis and not inAxisTitle and token.isElement("max")
                {
                    model.axes.backPtr().maximum = catch StrConv.toF64(token.attribute("val") orelse "") orelse Swag.F64.NaN
                }
                else if inAxis and not inAxisTitle and token.isElement("majorUnit")
                {
                    model.axes.backPtr().unit = catch StrConv.toF64(token.attribute("val") orelse "") orelse Swag.F64.NaN
                }
                else if inAxis and not inAxisTitle and token.isElement("crossesAt")
                {
                    model.axes.backPtr().crossesAt = catch StrConv.toF64(token.attribute("val") orelse "") orelse Swag.F64.NaN
                }
                else if inAxis and not inAxisTitle and token.isElement("crosses")
                {
                    model.axes.backPtr().crosses = String.from(token.attribute("val") orelse "autoZero")
                }
                else if inAxis and not inAxisTitle and token.isElement("crossBetween")
                {
                    model.axes.backPtr().between = (token.attribute("val") orelse "between") == "between"
                }
                else if inAxis and not inAxisTitle and token.isElement("delete")
                {
                    model.axes.backPtr().deleted = booleanValue(ref token)
                }
                else if inAxis and not inAxisTitle and token.isElement("tickLblPos")
                {
                    model.axes.backPtr().labelsAt = String.from(token.attribute("val") orelse "nextTo")
                }
                else if inAxis and not inAxisTitle and token.isElement("majorTickMark")
                {
                    model.axes.backPtr().ticks = (token.attribute("val") orelse "out") != "none"
                }
                else if inAxis and token.isElement("majorGridlines")
                {
                    model.axes.backPtr().grid = true
                    inGrid = not token.empty
                }
                else if inAxis and not inAxisTitle and token.isElement("numFmt")
                {
                    model.axes.backPtr().format = String.from(token.attribute("formatCode") orelse "")
                    model.axes.backPtr().linked = (token.attribute("sourceLinked") orelse "0") == "1"
                }
                else if inGroup and token.isElement("dLbls")
                {
                    inLabels = not token.empty
                    if inSeries
                    {
                        series.backPtr().labels.present = true
                    }
                    else
                    {
                        groups.backPtr().labels.present = true
                    }
                }
                else if inLabels and token.isElement("dLbl")
                {
                    inLabel = not token.empty
                }
                else if inLabels and not inLabel and token.isElement("delete")
                {
                    let hidden = booleanValue(ref token)
                    if inSeries
                    {
                        series.backPtr().labels.hidden = hidden
                    }
                    else
                    {
                        groups.backPtr().labels.hidden = hidden
                    }
                }
                else if inLabels and not inLabel and token.isElement("showVal")
                {
                    let flag = booleanValue(ref token)
                    if inSeries
                    {
                        series.backPtr().labels.value = flag
                    }
                    else
                    {
                        groups.backPtr().labels.value = flag
                    }
                }
                else if inLabels and not inLabel and token.isElement("showPercent")
                {
                    let flag = booleanValue(ref token)
                    if inSeries
                    {
                        series.backPtr().labels.percent = flag
                    }
                    else
                    {
                        groups.backPtr().labels.percent = flag
                    }
                }
                else if inLabels and not inLabel and token.isElement("showCatName")
                {
                    let flag = booleanValue(ref token)
                    if inSeries
                    {
                        series.backPtr().labels.category = flag
                    }
                    else
                    {
                        groups.backPtr().labels.category = flag
                    }
                }
                else if inLabels and not inLabel and token.isElement("showSerName")
                {
                    let flag = booleanValue(ref token)
                    if inSeries
                    {
                        series.backPtr().labels.series = flag
                    }
                    else
                    {
                        groups.backPtr().labels.series = flag
                    }
                }
                else if inLabels and not inLabel and token.isElement("dLblPos")
                {
                    if inSeries
                    {
                        series.backPtr().labels.position = String.from(token.attribute("val") orelse "")
                    }
                    else
                    {
                        groups.backPtr().labels.position = String.from(token.attribute("val") orelse "")
                    }
                }
                else if inLabels and not inLabel and token.isElement("numFmt")
                {
                    if inSeries
                    {
                        series.backPtr().labels.format = String.from(token.attribute("formatCode") orelse "")
                    }
                    else
                    {
                        groups.backPtr().labels.format = String.from(token.attribute("formatCode") orelse "")
                    }
                }
                else if inLabels and not inLabel and token.isElement("separator")
                {
                    inSeparator = not token.empty
                }
                else if inGroup and token.isElement("barDir")
                {
                    groups.backPtr().horizontal = (token.attribute("val") orelse "col") == "bar"
                }
                else if inGroup and not inSeries and token.isElement("grouping")
                {
                    let grouping = token.attribute("val") orelse "standard"
                    if grouping == "stacked"
                    {
                        groups.backPtr().grouping = .Stacked
                    }
                    else if grouping == "percentStacked"
                    {
                        groups.backPtr().grouping = .Percent
                    }
                    else
                    {
                        groups.backPtr().grouping = .Clustered
                    }
                }
                else if token.isElement("gapWidth")
                {
                    model.gap = catch StrConv.toF64(token.attribute("val") orelse "") orelse 150
                }
                else if token.isElement("overlap")
                {
                    model.overlap = catch StrConv.toF64(token.attribute("val") orelse "") orelse Swag.F64.NaN
                }
                else if inGroup and token.isElement("varyColors")
                {
                    groups.backPtr().varyColors = booleanValue(ref token)
                }
                else if token.isElement("firstSliceAng")
                {
                    model.firstAngle = catch StrConv.toF64(token.attribute("val") orelse "") orelse 0
                }
                else if token.isElement("holeSize")
                {
                    model.hole = Math.clamp(catch StrConv.toF64(token.attribute("val") orelse "") orelse 50, 10, 90)
                }
                else if token.isElement("scatterStyle")
                {
                    let style = token.attribute("val") orelse "lineMarker"
                    model.lines = style != "marker" and style != "none"
                }
                else if inGroup and token.isElement("ser")
                {
                    if series.count == ChartSeriesLimit
                    {
                        return {}
                    }

                    series.add({family: groups.back().family})
                    inSeries = not token.empty
                }
                else if token.isElement("marker") and not inSeries
                {
                    model.markers = booleanValue(ref token)
                }
                else if inSeries and not inLabels and token.isElement("marker")
                {
                    inMarker = not token.empty
                }
                else if inMarker and token.isElement("symbol")
                {
                    series.backPtr().marker = String.from(token.attribute("val") orelse "")
                }
                else if inMarker and token.isElement("size")
                {
                    series.backPtr().markerSize = catch StrConv.toF64(token.attribute("val") orelse "") orelse 0
                }
                else if inSeries and token.isElement("dPt")
                {
                    inPoint         = not token.empty
                    pointColorIndex = Swag.U64.Max
                }
                else if inPoint and token.isElement("idx")
                {
                    pointColorIndex = catch StrConv.toU64(token.attribute("val") orelse "") orelse Swag.U64.Max
                }
                else if inSeries and not inLabels and token.isElement("smooth")
                {
                    series.backPtr().smooth = booleanValue(ref token)
                }
                else if token.isElement("spPr")
                {
                    shape = 0
                    if inLabels
                    {
                        shape = 0
                    }
                    else if inMarker
                    {
                        shape = 2
                    }
                    else if inPoint
                    {
                        shape = 3
                    }
                    else if inSeries
                    {
                        shape = 1
                    }
                    else if inGrid
                    {
                        shape = 4
                    }
                    else if inAxis and not inAxisTitle
                    {
                        shape = 5
                    }
                    else if afterChart
                    {
                        shape = 7
                    }
                    else if inPlot
                    {
                        shape = 6
                    }

                    if token.empty
                    {
                        shape = 0
                    }
                }
                else if shape != 0 and token.isElement("ln")
                {
                    inLine = not token.empty
                    if shape == 1 and inLine
                    {
                        let width = catch StrConv.toF64(token.attribute("w") orelse "") orelse 0
                        series.backPtr().lineWidth = width / 9525
                    }
                }
                else if shape == 1 and inLine and token.isElement("prstDash")
                {
                    series.backPtr().dashes = String.from(token.attribute("val") orelse "")
                }
                else if shape != 0 and token.isElement("noFill")
                {
                    if shape == 1 and inLine
                    {
                        series.backPtr().noLine = true
                    }
                    else if shape == 1
                    {
                        series.backPtr().noFill = true
                    }
                    else if shape == 5 and inLine
                    {
                        model.axes.backPtr().noLine = true
                    }
                }
                else if shape != 0 and
                        (token.isElement("solidFill") or token.isElement("gs")) and
                        not token.empty
                {
                    let color = Xlsx.readDrawingSolidFill(ref scan, ref theme.office, token.isElement("gs") ? "gs" : "solidFill")
                    if shape == 1 and inLine
                    {
                        series.backPtr().line = color
                    }
                    else if shape == 1 and not series.back().fill
                    {
                        series.backPtr().fill = color
                    }
                    else if shape == 2 and not inLine
                    {
                        series.backPtr().markerFill = color
                    }
                    else if shape == 3 and not inLine and pointColorIndex != Swag.U64.Max
                    {
                        series.backPtr().points.add({pointColorIndex, color})
                    }
                    else if shape == 4 and inLine
                    {
                        model.axes.backPtr().gridColor = color
                    }
                    else if shape == 5 and inLine
                    {
                        model.axes.backPtr().lineColor = color
                    }
                    else if shape == 6 and not inLine
                    {
                        model.plotFill = color
                    }
                    else if shape == 7 and not inLine
                    {
                        model.chartFill = color
                    }
                }
                else if inTextProps and token.isElement("solidFill") and not token.empty
                {
                    let color = Xlsx.readDrawingSolidFill(ref scan, ref theme.office)
                    if inTitle
                    {
                        model.titleInk = color
                    }
                    else if inLegend
                    {
                        model.legendInk = color
                    }
                    else if inAxis and not inAxisTitle
                    {
                        model.axes.backPtr().ink = color
                    }
                    else if inLabels and inSeries
                    {
                        series.backPtr().labels.ink = color
                    }
                    else if inLabels
                    {
                        groups.backPtr().labels.ink = color
                    }
                    else if afterChart
                    {
                        model.baseInk = color
                    }
                }
                else if token.isElement("defRPr") or token.isElement("rPr")
                {
                    inTextProps = not token.empty
                    let size = sizeValue(ref token)
                    if inTitle
                    {
                        if size and (not model.titleSize or token.isElement("rPr"))
                        {
                            model.titleSize = size
                        }

                        let bold = token.attribute("b") orelse ""
                        if bold.count
                        {
                            model.titleBold = bold != "0" and bold != "false"
                        }
                    }
                    else if inLegend and size
                    {
                        model.legendSize = size
                    }
                    else if inAxis and not inAxisTitle and size
                    {
                        model.axes.backPtr().size = size
                    }
                    else if inLabels and size
                    {
                        if inSeries
                        {
                            series.backPtr().labels.size = size
                        }
                        else
                        {
                            groups.backPtr().labels.size = size
                        }
                    }
                    else if afterChart and size
                    {
                        model.baseSize = size
                    }
                }
                else if token.isElement("t") and inTitle
                {
                    inTitleText = not token.empty
                }
                else if token.isElement("t") and inAxisTitle
                {
                    inAxisText = not token.empty
                }
                else if inSeries and not inLabels and not inMarker and not inPoint and token.isElement("tx")
                {
                    field = .Title
                    sequentialIndex = 0
                }
                else if inSeries and token.isElement("cat")
                {
                    field = .Category
                    sequentialIndex = 0
                }
                else if inSeries and (token.isElement("val") or token.isElement("yVal"))
                {
                    field = .Value
                    sequentialIndex = 0
                }
                else if inSeries and token.isElement("xVal")
                {
                    field = .XValue
                    sequentialIndex = 0
                }
                else if field == .Value and token.isElement("formatCode")
                {
                    inFormatCode = not token.empty
                    formatCode.clear()
                }
                else if field != .None and token.isElement("pt")
                {
                    pointIndex = catch StrConv.toU64(token.attribute("idx") orelse "") orelse Swag.U64.Max
                }
                else if field != .None and token.isElement("v")
                {
                    inValue = true
                    value.clear()
                    if pointIndex == Swag.U64.Max
                    {
                        pointIndex = sequentialIndex
                    }
                }
            }
            else if token.kind == .End
            {
                if token.isElement("v") and inValue
                {
                    if field == .Title and inSeries
                    {
                        series.backPtr().title = value
                    }
                    else if field == .Category and inSeries
                    {
                        if pointIndex >= ChartPointLimit
                        {
                            return {}
                        }

                        if pointIndex == model.categories.count
                        {
                            model.categories.add(value)
                        }
                        else if pointIndex >= model.categories.count or model.categories[pointIndex] != value
                        {
                            return {}
                        }
                    }
                    else if (field == .Value or field == .XValue) and inSeries
                    {
                        if pointIndex >= ChartPointLimit
                        {
                            return {}
                        }

                        let expected = field == .Value ? series.back().numbers.count : series.back().xs.count
                        if pointIndex != expected
                        {
                            return {}
                        }

                        var number = catch StrConv.toF64(value) orelse Swag.F64.NaN
                        if field == .XValue and Math.isNaN(number)
                        {
                            number = cast(f64, pointIndex + 1)
                        }

                        if not Math.isFinite(number) or number < -1e100 or number > 1e100
                        {
                            return {}
                        }

                        if field == .Value
                        {
                            series.backPtr().numbers.add(number)
                            series.backPtr().values.add(value)
                        }
                        else
                        {
                            series.backPtr().xs.add(number)
                        }
                    }

                    inValue         = false
                    pointIndex      = Swag.U64.Max
                    sequentialIndex += 1
                }
                else if token.isElement("formatCode") and inFormatCode
                {
                    inFormatCode = false
                    if series.back().format.isEmpty()
                    {
                        series.backPtr().format = formatCode
                    }
                }
                else if token.isElement("tx") or
                        token.isElement("cat") or
                        token.isElement("val") or
                        token.isElement("xVal") or
                        token.isElement("yVal")
                {
                    field = .None
                }
                else if token.isElement("ser")
                {
                    inSeries = false
                    inMarker = false
                    inPoint  = false
                    inLabels = false
                    shape    = 0
                    field    = .None
                }
                else if token.isElement("marker")
                {
                    inMarker = false
                }
                else if token.isElement("dPt")
                {
                    inPoint = false
                }
                else if token.isElement("dLbl")
                {
                    inLabel = false
                }
                else if token.isElement("dLbls")
                {
                    inLabels = false
                }
                else if token.isElement("defRPr") or token.isElement("rPr")
                {
                    inTextProps = false
                }
                else if token.isElement("spPr")
                {
                    shape  = 0
                    inLine = false
                }
                else if token.isElement("ln")
                {
                    inLine = false
                }
                else if token.isElement("majorGridlines")
                {
                    inGrid = false
                }
                else if token.isElement("t")
                {
                    inTitleText = false
                    inAxisText  = false
                }
                else if token.isElement("title")
                {
                    inTitle     = false
                    inAxisTitle = false
                }
                else if token.isElement("legend")
                {
                    inLegend = false
                }
                else if token.isElement("catAx") or
                        token.isElement("dateAx") or
                        token.isElement("valAx") or
                        token.isElement("serAx")
                {
                    inAxis = false
                }
                else if token.isElement("barChart") or
                        token.isElement("lineChart") or
                        token.isElement("areaChart") or
                        token.isElement("pieChart") or
                        token.isElement("doughnutChart") or
                        token.isElement("scatterChart")
                {
                    inGroup = false
                }
                else if token.isElement("plotArea")
                {
                    inPlot = false
                }
                else if token.isElement("chart")
                {
                    afterChart = true
                }
                else if token.isElement("separator")
                {
                    inSeparator = false
                }
            }
            else if inValue
            {
                value += token.text
            }
            else if inFormatCode
            {
                formatCode += token.text
            }
            else if inTitleText
            {
                model.title += token.text
            }
            else if inAxisText
            {
                model.axes.backPtr().title += token.text
            }
            else if inSeparator
            {
                if inSeries
                {
                    series.backPtr().labels.separator += token.text
                }
                else
                {
                    groups.backPtr().labels.separator += token.text
                }
            }

            if scan.offset > ChartSourceLimit
            {
                fail Errors.OverflowError{texts().err_TooLarge}
            }
        }

        if scan.damaged
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        model.series = series
        if titleDeleted
        {
            model.hasTitle = false
        }

        if model.hasTitle and model.title.isEmpty() and model.series.count == 1
        {
            model.title = model.series[0].title
        }

        if unsupported or groups.isEmpty() or model.series.isEmpty()
        {
            return result
        }

        var primary = groups.backPtr()
        var mixed   = false
        for ref group in groups where group.family != primary.family
        {
            mixed = true
            break
        }

        if mixed
        {
            if groups.count != 2
            {
                return result
            }

            let firstIsLine = groups[0].family == .Line
            let line        = ref groups[firstIsLine ? 0 : 1]
            primary = ref groups[firstIsLine ? 1 : 0]
            if primary.family != .Bar or
               primary.horizontal or
               primary.grouping != .Clustered or
               line.family != .Line or
               line.grouping != .Clustered or
               model.categories.count < 2 or
               primary.axes.count != 2 or
               line.axes.count != 2
            {
                return result
            }

            let category      = groupAxis(primary, model.axes.toSlice(), true)
            let lineCategory  = groupAxis(line, model.axes.toSlice(), true)
            let primaryAxis   = groupAxis(primary, model.axes.toSlice(), false)
            let secondaryAxis = groupAxis(line, model.axes.toSlice(), false)
            if not category or
               not lineCategory or
               not primaryAxis or
               not secondaryAxis or
               primaryAxis.id == secondaryAxis.id or
               not supportedValueAxis(primaryAxis) or
               not supportedValueAxis(secondaryAxis) or
               category.reversed != lineCategory.reversed
            {
                return result
            }

            for item in model.series where item.family == .Bar
            {
                model.columnCount += 1
            }

            if not model.columnCount or model.columnCount == model.series.count
            {
                return result
            }

            model.categoryAxisId  = category.id
            model.primaryAxisId   = primaryAxis.id
            model.secondaryAxisId = secondaryAxis.id
            model.lineLabels      = line.labels
        }

        model.family     = primary.family
        model.horizontal = primary.horizontal
        model.grouping   = primary.grouping
        model.varyColors = primary.varyColors
        model.labels     = primary.labels

        let scatter = model.family == .Scatter
        let pie     = model.family == .Pie or model.family == .Doughnut

        if not scatter and model.categories.isEmpty()
        {
            return result
        }

        for ref item in model.series
        {
            if scatter
            {
                if item.xs.count != item.numbers.count or item.numbers.isEmpty()
                {
                    return result
                }
            }
            else if item.numbers.count != model.categories.count
            {
                return result
            }
        }

        if model.family == .Line and (model.grouping != .Clustered or model.categories.count < 2)
        {
            return result
        }

        if pie
        {
            if model.series.count != 1
            {
                return result
            }

            for number in model.series[0].numbers where number <= 0
            {
                return result
            }
        }

        result.model     = model
        result.supported = true
        return result
    }

    // Draws the chart into a frame of the given pixel size. `pageWidth` is the slide's width in pixels,
    // the unit of the viewport lengths the markup uses.
    mtd const render(width, height, pageWidth: f64, theme: *const SlideTheme)->ChartMarkup fail
    {
        var canvas = ChartCanvas.create(width, height, pageWidth)
        ChartPlot.paint(ref canvas, ref .model, theme)
        let encoded = try canvas.bitmap()
        let model   = ref .model
        var result: ChartMarkup
        result.html = canvas.markup(encoded.toString())

        var kind: string = "Column"
        switch model.family
        {
        case .Bar:      kind = model.horizontal ? "Bar" : "Column"
        case .Line:     kind = "Line"
        case .Area:     kind = "Area"
        case .Pie:      kind = "Pie"
        case .Doughnut: kind = "Doughnut"
        case .Scatter:  kind = "Scatter"
        default:        break
        }

        if model.hasSecondaryLine()
        {
            kind = "Column and line"
        }

        let pie = model.family == .Pie or model.family == .Doughnut
        if pie
        {
            var total = 0.0_f64
            for number in model.series[0].numbers
            {
                total += number
            }

            result.reading = "<div style=\"display:flex;align-items:center;gap:12px\">"
            result.reading += Format.toString("<img width=\"%{f0}\" height=\"%{f0}\" style=\"max-width:45%%;height:auto\" alt=\"% chart with % categories\" src=\"data:image/png;base64,%\"><div role=\"table\" style=\"max-height:240px;overflow-y:auto;font-size:12px;line-height:14px\"><b>",
                                              width,
                                              height,
                                              kind,
                                              model.categories.count,
                                              encoded)
            Package.appendHtmlEscaped(ref result.reading, model.series[0].title.toString())
            result.reading += "</b>"
            for category, index in model.categories
            {
                let label   = model.series[0].values[index].toString()
                let percent = model.series[0].numbers[index] / total * 100
                let color   = ChartPlot.pointColor(model, theme, 0, index)
                result.reading += Format.toString("<div><span style=\"display:inline-block;width:10px;height:10px;background-color:#%\"></span> ", ChartCanvas.hex(color))
                Package.appendHtmlEscaped(ref result.reading, category.toString())
                result.reading += ": "
                Package.appendHtmlEscaped(ref result.reading, label)
                result.reading   += Format.toString(" (%{f1}%%)</div>", percent)
                result.plainText += model.series[0].title
                result.plainText += " — "
                result.plainText += category.toString()
                result.plainText += ": "
                result.plainText += label
                result.plainText += '\n'_u8
            }

            result.reading += "</div></div>"
            return result
        }

        result.reading = Format.toString("<img width=\"%{f0}\" height=\"%{f0}\" style=\"max-width:100%%;height:auto\" alt=\"% chart with % series and % categories\" src=\"data:image/png;base64,%\"><div role=\"table\" style=\"font-size:12px;line-height:14px\">",
                                         width,
                                         height,
                                         kind,
                                         model.series.count,
                                         model.family == .Scatter ? model.series[0].numbers.count : model.categories.count,
                                         encoded)
        for item in model.series
        {
            result.reading += "<div><b>"
            Package.appendHtmlEscaped(ref result.reading, item.title.toString())
            result.reading += "</b></div>"
            for _, index in item.numbers
            {
                var category: String
                if model.family == .Scatter
                {
                    category = Xlsx.generalNumber(item.xs[index])
                }
                else
                {
                    category = model.categories[index]
                }

                let label = item.values[index].toString()
                result.reading += "<div>"
                Package.appendHtmlEscaped(ref result.reading, category.toString())
                result.reading += ": "
                Package.appendHtmlEscaped(ref result.reading, label)
                result.reading   += "</div>"
                result.plainText += item.title
                result.plainText += " — "
                result.plainText += category.toString()
                result.plainText += ": "
                result.plainText += label
                result.plainText += '\n'_u8
            }
        }

        result.reading += "</div>"
        return result
    }
}

func chartsForSlide(source: string, parts: *const Package.PartReader, path: string, theme: *const SlideTheme)->Array!{SlideChart} fail
{
    let relationships = try parts.relationships(path)
    var result:   #returntype
    var scan = Package.Scanner.create(source)
    var token:    Package.Token
    var chartIds: Array!{String}
    while scan.next(ref token)
    {
        if token.kind != .Start or not token.isElement("chart")
        {
            continue
        }

        let id = token.attribute("r:id") orelse ""
        if not id.count
        {
            continue
        }

        var seen = false
        for existing in chartIds where existing.toString() == id
        {
            seen = true
        }

        if not seen
        {
            chartIds.add(id)
        }

        if chartIds.count > ChartFrameLimit
        {
            fail Errors.OverflowError{texts().err_TooLarge}
        }
    }

    if scan.damaged
    {
        fail Errors.InvalidFormatError{texts().err_Invalid}
    }

    var sourceBytes = 0_u64
    for id in chartIds
    {
        for relation in relationships where relation.id.toString() == id.toString() and Utf8.endsWith(relation.kind.toString(), "/chart")
        {
            let source = try parts.text(relation.path, required: false, limit: ChartSourceLimit)
            sourceBytes += source.count
            if sourceBytes > 4 * ChartSourceLimit
            {
                fail Errors.OverflowError{texts().err_TooLarge}
            }

            let chart = try SlideChart.parse(source, id.toString(), theme)
            if chart.supported
            {
                result.add(chart)
            }

            break
        }
    }

    return result
}

func findSlideChart(charts: [..] const SlideChart, source: string)->maybe *const SlideChart
{
    var scan = Package.Scanner.create(source)
    var token: Package.Token
    while scan.next(ref token)
    {
        if token.kind == .Start and token.isElement("chart")
        {
            let id = token.attribute("r:id") orelse ""
            for chart in charts where chart.relationshipId.toString() == id
            {
                return chart
            }
        }
    }

    return null
}
