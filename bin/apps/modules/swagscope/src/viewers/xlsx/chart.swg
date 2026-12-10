#global internal
#global namespace Viewers.Xlsx

using Core, Gui, Pixel

private const MaxChartPoints = 4096_u32
private const MaxChartSeries = 8

struct WorksheetChartSeries
{
    name:   string = ""
    values: Array!{f64}
    marker: bool
}

struct WorksheetChart
{
    title:      String
    series:     Array!{WorksheetChartSeries}
    categories: Array!{string}
    legend:     bool
    gridLines:  bool
}

private struct ChartRange
{
    sheet: u64
    first: Address
    rows:  u32
    cols:  u32
}

private func chartAddress(reference: string)->Address fail
{
    var cleaned: String
    for byte in reference where byte != '$'_u8
    {
        cleaned += byte
    }

    return try Address.parse(cleaned)
}

// The displayed series come from stored worksheet values. Nothing evaluates a formula.
private func chartRange(reference: string, sheets: [..] const Sheet, sheetIndex: u64)->ChartRange fail
{
    var result = ChartRange{sheet: sheetIndex}
    var addresses = reference
    let delimiter = Utf8.lastIndexOf(reference, '!'_rune)
    if delimiter != Swag.U64.Max
    {
        let quoted = reference[0 until delimiter]
        if not quoted.count
        {
            fail Errors.InvalidFormatError{}
        }

        var name: String
        if quoted[0] == '\''_u8 and quoted[quoted.count - 1] == '\''_u8
        {
            var at = 1_u64
            while at + 1 < quoted.count
            {
                let byte = quoted[at]
                name += byte
                at += 1
                if byte == '\''_u8
                {
                    at += 1
                }
            }
        }
        else
        {
            name = quoted
        }

        result.sheet = Swag.U64.Max
        for ref sheet, index in sheets where sheet.name == name
        {
            result.sheet = index
            break
        }

        addresses = reference[delimiter + 1 to]
    }

    let colon = Utf8.indexOf(addresses, ':'_rune)
    result.first = try chartAddress(colon == Swag.U64.Max ? addresses : addresses[0 until colon])
    let last = colon == Swag.U64.Max ? result.first : try chartAddress(addresses[colon + 1 to])
    if result.sheet >= sheets.count or last.row < result.first.row or last.column < result.first.column or
       (last.row != result.first.row and last.column != result.first.column)
    {
        fail Errors.InvalidFormatError{}
    }

    result.rows = last.row - result.first.row + 1
    result.cols = last.column - result.first.column + 1
    if Math.max(result.rows, result.cols) > MaxChartPoints
    {
        fail Errors.InvalidFormatError{}
    }

    return result
}

private enum ChartField
{
    None
    Name
    Categories
    Values
}

private struct ChartReferences
{
    name:       String
    categories: String
    values:     String
    marker:     bool
}

private func readChartSeries(scan: *Package.Scanner)->ChartReferences
{
    var result: ChartReferences
    var field: ChartField
    var formula = false
    var token: Package.Token
    while scan.next(ref token)
    {
        if token.kind == .Start
        {
            if token.isElement("tx")
            {
                field = .Name
            }
            else if token.isElement("cat")
            {
                field = .Categories
            }
            else if token.isElement("val")
            {
                field = .Values
            }
            else if token.isElement("f")
            {
                formula = not token.empty
            }
            else if token.isElement("symbol")
            {
                result.marker = (token.attribute("val") orelse "none") != "none"
            }
        }
        else if token.kind == .End
        {
            if token.isElement("ser")
            {
                break
            }

            if token.isElement("f")
            {
                formula = false
            }
        }
        else if formula
        {
            switch field
            {
            case .None:       break
            case .Name:       result.name += token.text
            case .Categories: result.categories += token.text
            case .Values:     result.values += token.text
            }
        }
    }

    return result
}

impl WorksheetChart
{
    private mtd appendSeries(references: *const ChartReferences, sheets: [..] const Sheet, sheetIndex: u64)
    {
        let values = catch chartRange(Latin1.trim(references.values), sheets, sheetIndex) { return; }
        var entry = WorksheetChartSeries{marker: references.marker}
        let name = catch chartRange(Latin1.trim(references.name), sheets, sheetIndex) orelse {}
        if name.rows == 1 and name.cols == 1
        {
            let cell = sheets[name.sheet].cellAt(name.first)
            if cell
            {
                entry.name = cell.text
            }
        }

        var finite = false
        for index in 0 until Math.max(values.rows, values.cols)
        {
            let address = Address{values.first.row + (values.rows == 1 ? 0 : index),
                                  values.first.column + (values.cols == 1 ? 0 : index)}
            let cell = sheets[values.sheet].cellAt(address)
            let valid = cell and cell.numeric and Math.isFinite(cell.number)
            entry.values.add(valid ? (unwrap cell).number : Swag.F64.NaN)
            finite = finite or valid
        }

        if not finite
        {
            return
        }

        if .categories.isEmpty()
        {
            let labels = catch chartRange(Latin1.trim(references.categories), sheets, sheetIndex) orelse {}
            for index in 0 until Math.max(labels.rows, labels.cols)
            {
                let address = Address{labels.first.row + (labels.rows == 1 ? 0 : index),
                                      labels.first.column + (labels.cols == 1 ? 0 : index)}
                let cell = sheets[labels.sheet].cellAt(address)
                .categories.add(cell ? cell.text : "")
            }
        }

        .series.add(#move entry)
    }

    func parse(source: string, sheets: [..] const Sheet, sheetIndex: u64)->WorksheetChart
    {
        var result: #returntype
        var scan = Package.Scanner.create(source)
        var token: Package.Token
        var line      = false
        var title     = false
        var titleText = false
        while scan.next(ref token)
        {
            if token.kind == .Start
            {
                if token.isElement("lineChart")
                {
                    line = not token.empty
                }
                else if line and token.isElement("ser") and not token.empty and result.series.count < MaxChartSeries
                {
                    let references = readChartSeries(ref scan)
                    result.appendSeries(ref references, sheets, sheetIndex)
                }
                else if token.isElement("title") and result.title.isEmpty()
                {
                    title = not token.empty
                }
                else if title and token.isElement("t")
                {
                    titleText = not token.empty
                }
                else if token.isElement("legend")
                {
                    result.legend = true
                }
                else if token.isElement("majorGridlines")
                {
                    result.gridLines = true
                }
            }
            else if token.kind == .End
            {
                if token.isElement("lineChart")
                {
                    line = false
                }
                else if token.isElement("title")
                {
                    title = false
                }
                else if token.isElement("t")
                {
                    titleText = false
                }
            }
            else if title and titleText
            {
                result.title += token.text
            }
        }

        return result
    }

    mtd const retainedBytes()->u64
    {
        var bytes = .title.count + .categories.count * #sizeof(string) + .series.count * #sizeof(WorksheetChartSeries)
        for ref series in .series
        {
            bytes += series.values.count * #sizeof(f64)
        }

        return bytes
    }

    mtd const paint(painter: *Painter, bounds: Math.Rectangle, labelFont, titleFont: *Font)
    {
        if bounds.width < 120 or bounds.height < 90
        {
            return
        }

        let border = Color.fromArgb(0xFFD9D9D9)
        let ink = Color.fromArgb(0xFF3F3F3F)
        painter.pushClippingRect(bounds)
        defer painter.popClippingRect()
        painter.fillRect(bounds, Color.fromArgb(0xFFFFFFFF))
        painter.drawRect(bounds, border)

        if not .title.isEmpty()
        {
            painter.drawStringCenter(bounds.x + bounds.width * 0.5, bounds.y + Math.min(bounds.height * 0.13, 36), .title, titleFont, ink)
        }

        var minimum = 0.0_f64
        var maximum = 0.0_f64
        var count = 0_u64
        var legendWidth = 0.0_f32
        for ref series in .series
        {
            count = Math.max(count, series.values.count)
            for value in series.values where Math.isFinite(value)
            {
                minimum = Math.min(minimum, value)
                maximum = Math.max(maximum, value)
            }

            if .legend
            {
                legendWidth = Math.max(legendWidth, Painter.measureStringSnapped(series.name, labelFont) + 32)
            }
        }

        let span = maximum - minimum
        if not count or not Math.isFinite(span)
        {
            return
        }

        let step = chartTickStep(span)
        let low  = Math.floor(minimum / step) * step
        let high = Math.max(low + step, Math.ceil(maximum / step) * step)
        let highText = Format.toString("%", high)
        let lowText  = Format.toString("%", low)
        let leftMargin = Math.max(Painter.measureStringSnapped(highText, labelFont),
                                  Painter.measureStringSnapped(lowText, labelFont)) + 18
        let topMargin  = .title.isEmpty() ? 14.0_f32 : Math.min(bounds.height * 0.26, 73)
        let plot = Math.Rectangle{bounds.x + leftMargin, bounds.y + topMargin,
                                  bounds.width - leftMargin - Math.min(legendWidth, bounds.width * 0.3) - 16,
                                  bounds.height - topMargin - 43}
        if plot.isEmpty()
        {
            return
        }

        let divisions = cast(u32, Math.min(24.0, Math.round((high - low) / step)))
        for tick in 0 until divisions + 1
        {
            let value = high - cast(f64, tick) * step
            let y = plot.y + plot.height * cast(f32, tick) / cast(f32, divisions)
            if .gridLines or tick == divisions
            {
                painter.drawLine(plot.x, y, plot.right(), y, border)
            }

            let label = Format.toString("%", value)
            let width = Painter.measureStringSnapped(label, labelFont)
            painter.drawString(plot.x - width - 8, labelFont.opticalLineTop(y), label, labelFont, ink)
        }

        let intervals = Math.max(count - 1, 1)
        let labels = cast(u64, Math.max(Math.floor(plot.width / 26), 1))
        let labelEvery = Math.max((count + labels - 1) / labels, 1)
        for category, index in .categories where index < count and index % labelEvery == 0
        {
            let x = plot.x + plot.width * cast(f32, index) / cast(f32, intervals)
            let center = Math.Vector2{x - 7, plot.bottom() + 18}
            let pivot = painter.transform().transformPoint(center)
            painter.pushTransform()
            painter.rotateTransform(Math.Angle.fromDegrees(-45), pivot.x, pivot.y)
            painter.drawStringCenter(center.x, center.y, category, labelFont, ink)
            painter.popTransform()
        }

        const Colors = [0xFF4472C4_u32, 0xFFED7D31_u32, 0xFFA5A5A5_u32, 0xFFFFC000_u32,
                        0xFF5B9BD5_u32, 0xFF70AD47_u32, 0xFF264478_u32, 0xFF9E480E_u32]
        for ref series, seriesIndex in .series
        {
            let color = Color.fromArgb(Colors[seriesIndex])
            var previous: Math.Vector2
            var hasPrevious = false
            for value, index in series.values
            {
                if not Math.isFinite(value)
                {
                    hasPrevious = false
                    continue
                }

                let point = Math.Vector2{plot.x + plot.width * cast(f32, index) / cast(f32, intervals),
                                         plot.y + plot.height * cast(f32, ((high - value) / (high - low)))}
                if hasPrevious
                {
                    painter.drawLine(previous.x, previous.y, point.x, point.y, color, 2)
                }

                if series.marker
                {
                    painter.fillRect(point.x - 2, point.y - 2, 4, 4, color)
                }

                previous    = point
                hasPrevious = true
            }

            if .legend
            {
                let x = plot.right() + 12
                let y = plot.y + plot.height * 0.5 + cast(f32, seriesIndex) * 16
                painter.drawLine(x, y, x + 12, y, color, 2)
                painter.drawString(x + 16, labelFont.opticalLineTop(y), series.name, labelFont, ink)
            }
        }
    }
}

private func chartTickStep(span: f64)->f64
{
    if span <= 0
    {
        return 1
    }

    let raw = span / 9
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
