#global internal
#global namespace Viewers.Xlsx

using Core, Gui, Pixel

private enum SparklineKind
{
    Line
    Column
    WinLoss
}

private enum SparklineScale
{
    Individual
    Group
    Manual
}

private enum SparklineBlanks
{
    Gap
    Span
    Zero
}

private struct SparklineRange
{
    low:  f64 = Swag.F64.Inf
    high: f64 = Swag.F64.NegInf
}

impl SparklineRange
{
    mtd include(value: f64)
    {
        if Math.isFinite(value)
        {
            .low  = Math.min(.low, value)
            .high = Math.max(.high, value)
        }
    }
}

struct SparklineGroup
{
    readonly kind:          SparklineKind
    readonly blanks:        SparklineBlanks
    readonly minScale:      SparklineScale
    readonly maxScale:      SparklineScale
    readonly manual:        SparklineRange
    readonly shared:        SparklineRange
    readonly weight:        f32 = 1
    readonly ink:           u32 = 0xFF0070C0
    readonly axisInk:       u32 = 0xFF000000
    readonly markersInk:    u32 = 0xFF0070C0
    readonly firstInk:      u32 = 0xFF0070C0
    readonly lastInk:       u32 = 0xFF0070C0
    readonly highInk:       u32 = 0xFF0070C0
    readonly lowInk:        u32 = 0xFF0070C0
    readonly negativeInk:   u32 = 0xFFFF0000
    readonly marks:         bool
    readonly first:         bool
    readonly last:          bool
    readonly high:          bool
    readonly low:           bool
    readonly negative:      bool
    readonly axis:          bool
    readonly includeHidden: bool
    readonly reverse:       bool
}

struct Sparkline
{
    address:         Address
    group:           u32
    private source:  String
    readonly values: Array!{f64}
    private range:   SparklineRange
}

impl Sparkline
{
    mtd const sourceReference()->string => .source.toString()
}

private func sparklineEnabled(token: *const Package.Token, key: string)->bool
{
    let value = token.attribute(key)
    return value == "1" or value == "true"
}

private func sparklineScale(value: string)->SparklineScale
{
    switch value
    {
    case "group":  return .Group
    case "custom": return .Manual
    default:       return .Individual
    }
}

private func sparklineStyle(token: *const Package.Token)->SparklineGroup
{
    var group: SparklineGroup
    switch token.attribute("type")
    {
    case "column":  group.kind = .Column
    case "stacked": group.kind = .WinLoss
    default:        group.kind = .Line
    }

    switch token.attribute("displayEmptyCellsAs")
    {
    case "span": group.blanks = .Span
    case "zero": group.blanks = .Zero
    default:     group.blanks = .Gap
    }

    group.minScale      = sparklineScale(token.attribute("minAxisType") orelse "")
    group.maxScale      = sparklineScale(token.attribute("maxAxisType") orelse "")
    group.manual.low    = catch StrConv.toF64(token.attribute("manualMin") orelse "") orelse Swag.F64.Inf
    group.manual.high   = catch StrConv.toF64(token.attribute("manualMax") orelse "") orelse Swag.F64.NegInf
    group.marks         = sparklineEnabled(token, "markers")
    group.first         = sparklineEnabled(token, "first")
    group.last          = sparklineEnabled(token, "last")
    group.high          = sparklineEnabled(token, "high")
    group.low           = sparklineEnabled(token, "low")
    group.negative      = sparklineEnabled(token, "negative")
    group.axis          = sparklineEnabled(token, "displayXAxis")
    group.includeHidden = sparklineEnabled(token, "displayHidden")
    group.reverse       = sparklineEnabled(token, "rightToLeft")
    let weight = catch StrConv.toF64(token.attribute("lineWeight") orelse "") orelse 0.75
    if Math.isFinite(weight)
    {
        group.weight = cast(f32, Math.clamp(weight * (96.0 / 72.0), 0.5, 12))
    }

    return group
}

private func readSparkline(scan: *Package.Scanner, group: u32)->Sparkline
{
    var spark = Sparkline{address: UnsetWorksheetAddress, group: group}
    var position: String
    var field:    string = ""
    var token:    Package.Token
    while scan.next(ref token)
    {
        if token.kind == .Start and not token.empty
        {
            if token.isElement("f")
            {
                field = "f"
            }
            else if token.isElement("sqref")
            {
                field = "sqref"
            }
        }
        else if token.kind == .End
        {
            if token.isElement("sparkline")
            {
                break
            }

            field = ""
        }
        else if token.kind == .Text
        {
            if field == "f"
            {
                spark.source += token.text
            }
            else if field == "sqref"
            {
                position += token.text
            }
        }
    }

    spark.address = catch referenceAddress(Latin1.trim(position)) orelse UnsetWorksheetAddress

    return spark
}

impl Sheet
{
    mtd readSparklines(source: string, colors: *const CellColors, budget: u64) fail
        where ends .sparklineGroups
        where ends .sparklines
    {
        var scan = Package.Scanner.create(source)
        var token: Package.Token
        while scan.next(ref token)
        {
            if token.kind != .Start or not token.isElement("sparklineGroup") or token.empty
            {
                continue
            }

            var group      = sparklineStyle(ref token)
            let groupIndex = cast(u32, .sparklineGroups.count)
            let first      = .sparklines.count
            while scan.next(ref token)
            {
                if token.kind == .End and token.isElement("sparklineGroup")
                {
                    break
                }

                if token.kind != .Start
                {
                    continue
                }

                if token.isElement("sparkline") and not token.empty
                {
                    var item = readSparkline(ref scan, groupIndex)
                    if item.address != UnsetWorksheetAddress and not item.source.isEmpty()
                    {
                        .readingBytes += #sizeof(Sparkline) + item.source.count
                        if .readingBytes > budget
                        {
                            fail Errors.UnsupportedFormatError{texts().err_TooLarge}
                        }

                        .sparklines.add(#move item)
                    }
                }
                else if token.isElement("colorSeries")
                {
                    group.ink = colors.color(ref token, group.ink).argb
                }
                else if token.isElement("colorMarkers")
                {
                    group.markersInk = colors.color(ref token, group.markersInk).argb
                }
                else if token.isElement("colorFirst")
                {
                    group.firstInk = colors.color(ref token, group.firstInk).argb
                }
                else if token.isElement("colorLast")
                {
                    group.lastInk = colors.color(ref token, group.lastInk).argb
                }
                else if token.isElement("colorHigh")
                {
                    group.highInk = colors.color(ref token, group.highInk).argb
                }
                else if token.isElement("colorLow")
                {
                    group.lowInk = colors.color(ref token, group.lowInk).argb
                }
                else if token.isElement("colorNegative")
                {
                    group.negativeInk = colors.color(ref token, group.negativeInk).argb
                }
                else if token.isElement("colorAxis")
                {
                    group.axisInk = colors.color(ref token, group.axisInk).argb
                }
            }

            if .sparklines.count != first
            {
                .readingBytes += #sizeof(SparklineGroup)
                if .readingBytes > budget
                {
                    fail Errors.UnsupportedFormatError{texts().err_TooLarge}
                }

                .sparklineGroups.add(#move group)
            }
        }

        .sparklines.sort(func(a, b) => a.address.row == b.address.row ? a.address.column <=> b.address.column : a.address.row <=> b.address.row)
    }

    mtd const firstSparkline(row: u32)->u64
    {
        var first = 0_u64
        var last  = .sparklines.count
        while first < last
        {
            let middle = first + (last - first) / 2
            if .sparklines[middle].address.row < row
            {
                first = middle + 1
            }
            else
            {
                last = middle
            }
        }

        return first
    }
}

private func sparklineHidden(sheet: *const Sheet, address: Address)->bool
{
    if sheet.referenceHiddenColumns.contains(address.column) or
       (address.column < sheet.columns.count and sheet.columns[address.column].hidden)
    {
        return true
    }

    let row = sheet.findRow(address.row)
    return row < sheet.rows.count and sheet.rows[row].index == address.row and sheet.rows[row].hidden
}

impl Workbook
{
    mtd bindSparklines(budget: *u64)
    {
        let sheets = .sheets.toSlice()
        for ref sheet, sheetIndex in .sheets
        {
            for ref spark in sheet.sparklines
            {
                let reference = catch worksheetVector(Latin1.trim(spark.source), sheets, sheetIndex) orelse {}
                spark.source = {}
                let bytes = cast(u64, reference.count()) * #sizeof(f64)
                if not bytes or
                   bytes > deref budget or
                   not sheets[reference.sheet].referenceAvailable(reference)
                {
                    continue
                }

                deref budget     -= bytes
                sheet.cacheBytes += bytes
                let group  = ref sheet.sparklineGroups[spark.group]
                let source = ref sheets[reference.sheet]
                spark.values.reserve(reference.count())
                for index in 0 until reference.count()
                {
                    let address = reference.address(index)
                    if not group.includeHidden and sparklineHidden(source, address)
                    {
                        continue
                    }

                    let cell  = source.cellAt(address)
                    let value = cell and cell.numeric ? cell.number : group.blanks == .Zero ? 0 : Swag.F64.NaN
                    spark.values.add(value)
                    spark.range.include(value)
                    group.shared.include(value)
                }
            }
        }
    }
}

private func sparklineLimits(group: *const SparklineGroup, spark: *const Sparkline)->SparklineRange
{
    if group.kind == .WinLoss
    {
        return {-1, 1}
    }

    var range = spark.range
    if group.minScale == .Group and Math.isFinite(group.shared.low)
    {
        range.low = group.shared.low
    }
    else if group.minScale == .Manual and Math.isFinite(group.manual.low)
    {
        range.low = group.manual.low
    }

    if group.maxScale == .Group and Math.isFinite(group.shared.high)
    {
        range.high = group.shared.high
    }
    else if group.maxScale == .Manual and Math.isFinite(group.manual.high)
    {
        range.high = group.manual.high
    }

    if range.high <= range.low
    {
        return {spark.range.low - 1, spark.range.high + 1}
    }

    return range
}

private func sparklineMark(group: *const SparklineGroup, spark: *const Sparkline, value: f64, index: u64)->u32
{
    if group.first and not index
    {
        return group.firstInk
    }

    if group.last and index + 1 == spark.values.count
    {
        return group.lastInk
    }

    if group.high and value == spark.range.high
    {
        return group.highInk
    }

    if group.low and value == spark.range.low
    {
        return group.lowInk
    }

    if group.negative and value < 0
    {
        return group.negativeInk
    }

    return group.marks ? group.markersInk : 0
}

private func sparkY(plot: Math.Rectangle, range: SparklineRange, value: f64)->f32
{
    return plot.bottom() - plot.height * cast(f32, Math.saturate((value - range.low) / (range.high - range.low)))
}

private func paintSparkline(painter: *Painter, cell: Math.Rectangle, spark: *const Sparkline, group: *const SparklineGroup)
{
    if spark.values.isEmpty() or not Math.isFinite(spark.range.low)
    {
        return
    }

    var plot = cell
    plot.inflate(-4, -2)
    if plot.isEmpty()
    {
        return
    }

    let range = sparklineLimits(group, spark)
    if not Math.isFinite(range.high - range.low) or range.high <= range.low
    {
        return
    }

    let baseline = sparkY(plot, range, 0)
    if group.axis and range.low <= 0 and range.high >= 0
    {
        painter.drawLine(plot.x, baseline, plot.right(), baseline, Color.fromArgb(group.axisInk))
    }

    let ink         = Color.fromArgb(group.ink)
    let slots       = cast(f32, spark.values.count)
    let slot        = plot.width / slots
    var previous: Math.Vector2
    var hasPrevious = false
    for value, index in spark.values
    {
        if not Math.isFinite(value)
        {
            hasPrevious = hasPrevious and group.blanks == .Span
            continue
        }

        let position = group.reverse ? spark.values.count - 1 - index : index
        let mark     = sparklineMark(group, spark, value, index)
        if group.kind != .Line
        {
            if group.kind == .WinLoss and not value
            {
                continue
            }

            let height   = group.kind != .WinLoss ? value : value > 0 ? 1 : -1
            let y        = sparkY(plot, range, height)
            let barWidth = slot * 0.72
            let top      = y > baseline ? baseline : Math.min(y, baseline - 1)
            painter.fillRect(plot.x + slot * (cast(f32, position) + 0.5) - barWidth * 0.5, top, barWidth, Math.max(Math.abs(y - baseline), 1), mark ? Color.fromArgb(mark) : ink)
            continue
        }

        let x     = slots == 1 ? plot.horzCenter() : plot.x + plot.width * cast(f32, position) / (slots - 1)
        let point = Math.Vector2{x, sparkY(plot, range, value)}
        if hasPrevious
        {
            painter.drawLine(previous.x, previous.y, point.x, point.y, ink, group.weight)
        }

        if mark
        {
            let size = Math.max(group.weight * 2.8, 2.5)
            painter.fillEllipse(point.x, point.y, size * 0.5, size * 0.5, Color.fromArgb(mark))
        }

        previous    = point
        hasPrevious = true
    }
}

impl Grid
{
    mtd paintSparklines(painter: *Painter, data: Math.Rectangle, firstRow, lastRow, firstColumn, lastColumn: u32)
        where ends painter
    {
        let sheet = unwrap .sheet
        for sortIndex in sheet.firstSparkline(firstRow) until sheet.sparklines.count
        {
            let spark   = ref sheet.sparklines[sortIndex]
            let address = spark.address
            if address.row > lastRow
            {
                return
            }

            if address.column >= sheet.frozenColumns and (address.column < firstColumn or address.column > lastColumn)
            {
                continue
            }

            let range = .mergedRange(address)
            let cell  = .cellRect(range.first, range.last)
            let clip  = Math.Rectangle.intersect(cell, .dataPane(address, data))
            if not clip.isEmpty()
            {
                painter.pushClippingRect(clip)
                paintSparkline(painter, cell, spark, ref sheet.sparklineGroups[spark.group])
                painter.popClippingRect()
            }
        }
    }
}
