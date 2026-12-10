#global internal
#global namespace Viewers.Xlsx

using Core, Gui, Pixel

enum PieKind
{
    None
    Pie
    Doughnut
}

struct PieLabels
{
    value:    bool
    category: bool
    percent:  bool
    present:  bool
}

func readPieLabels(scan: *Package.Scanner)->PieLabels
{
    var labels = PieLabels{present: true}
    var depth = 1_u32
    var token: Package.Token
    while scan.next(ref token)
    {
        if token.kind == .End
        {
            depth -= 1
            if not depth
            {
                break
            }
        }
        else if token.kind == .Start
        {
            if depth == 1
            {
                let value = token.attribute("val")
                let enabled = value != "0" and value != "false"
                if token.isElement("showVal")
                {
                    labels.value = enabled
                }
                else if token.isElement("showCatName")
                {
                    labels.category = enabled
                }
                else if token.isElement("showPercent")
                {
                    labels.percent = enabled
                }
            }

            if not token.empty
            {
                depth += 1
            }
        }
    }

    return labels
}

private func piePoint(center: Math.Vector2, radius, angle: f32)->Math.Vector2
{
    return {center.x + Math.sin(angle) * radius, center.y - Math.cos(angle) * radius}
}

private func drawPieSlice(painter: *Painter, center: Math.Vector2, inner, outer, start, end: f32, ink: Color)
{
    let sweep = end - start
    if sweep <= 0.0001
    {
        return
    }

    if inner <= 0 and sweep >= Math.ConstF32.TwoPi - 0.0001
    {
        painter.fillEllipse(center.x, center.y, outer, outer, ink)
        return
    }

    let segments = cast(u32, Math.clamp(Math.ceil(Math.sqrt(outer) * sweep), 3, 160))
    var path: LinePath
    let origin = piePoint(center, outer, start)
    path.start(origin.x, origin.y)
    for step in 1 until segments + 1
    {
        let corner = piePoint(center, outer, start + sweep * cast(f32, step) / cast(f32, segments))
        path.lineTo(corner.x, corner.y)
    }

    if inner > 0
    {
        for step in 0 until segments + 1
        {
            let corner = piePoint(center, inner, end - sweep * cast(f32, step) / cast(f32, segments))
            path.lineTo(corner.x, corner.y)
        }
    }
    else
    {
        path.lineTo(center.x, center.y)
    }

    path.close()
    painter.fillPath(ref path, ink)
}

private func pieLabelColor(ink: Color)->Color
{
    let brightness = cast(u32, ink.r) * 299 + cast(u32, ink.g) * 587 + cast(u32, ink.b) * 114
    return Color.fromArgb(brightness >= 145_000 ? 0xFF202020_u32 : 0xFFFFFFFF_u32)
}

impl WorksheetChart
{
    private mtd const pieCategory(index: u64)->String
    {
        if index < .categories.count and .categories[index].count
        {
            return String.from(.categories[index])
        }

        return Format.toString("%", index + 1)
    }

    private mtd const pieColor(series: *const WorksheetChartSeries, index: u64)->Color
    {
        if index < series.pointColors.count and series.pointColors[index]
        {
            return Color.fromArgb(series.pointColors[index])
        }

        if .pieVaryColors
        {
            return Color.fromArgb(.pieColors[index % .pieColors.count])
        }

        return Color.fromArgb(series.color ? series.color : .pieColors[0])
    }

    private mtd const paintPieRing(painter: *Painter, center: Math.Vector2, series: *const WorksheetChartSeries,
                                   inner, outer, explosionScale: f32, font: *Font)
    {
        var largest = 0_f64
        for value in series.values where Math.isFinite(value)
        {
            largest = Math.max(largest, Math.abs(value))
        }

        if largest <= 0
        {
            return
        }

        var sum = 0_f64
        for value in series.values where Math.isFinite(value)
        {
            sum += Math.abs(value) / largest
        }

        let labels = series.pieLabels.present ? series.pieLabels : .pieLabels
        let rotation = Math.Angle.fromDegrees(cast(f32, .pieRotation)).radians
        var accumulated = 0_f64
        for value, index in series.values where value and Math.isFinite(value)
        {
            let fraction = (Math.abs(value) / largest) / sum
            let start = rotation + Math.ConstF32.TwoPi * cast(f32, accumulated)
            accumulated += fraction
            let end = rotation + Math.ConstF32.TwoPi * cast(f32, accumulated)
            let direction = (start + end) / 2
            let authored = index < series.explosions.count and series.explosions[index] != Swag.U32.Max ?
                           series.explosions[index] : series.explosion
            let offset = explosionScale * cast(f32, authored) / 100
            let sliceCenter = piePoint(center, offset, direction)
            let color = .pieColor(series, index)
            if inner > 0 and end - start >= Math.ConstF32.TwoPi - 0.0001
            {
                drawPieSlice(painter, sliceCenter, inner, outer, start, direction, color)
                drawPieSlice(painter, sliceCenter, inner, outer, direction, end, color)
            }
            else
            {
                drawPieSlice(painter, sliceCenter, inner, outer, start, end, color)
            }

            if labels.value or labels.category or labels.percent
            {
                var label = labels.category ? .pieCategory(index) : String{}
                if labels.value
                {
                    if not label.isEmpty()
                    {
                        label += " "
                    }
                    label += .valueLabel(value)
                }
                if labels.percent
                {
                    if not label.isEmpty()
                    {
                        label += " "
                    }
                    label += NumberFormat.builtIn(9).format(generalNumber(fraction)).text
                }

                let position = piePoint(sliceCenter, (inner + outer) * 0.5 + (outer - inner) * 0.14, direction)
                let available = (outer - inner) * Math.min(1.6_f32, (end - start))
                if Painter.measureStringSnapped(label, font) <= available
                {
                    painter.drawStringCenter(position.x, position.y, label, font, pieLabelColor(color))
                }
            }
        }
    }

    mtd const paintPie(painter: *Painter, bounds: Math.Rectangle, labelFont, titleFont: *Font)
    {
        if .series.isEmpty()
        {
            return
        }

        let ink = Color.fromArgb(0xFF3F3F3F)
        let titleSpace = .paintWrappedTitle(painter, bounds, titleFont, ink)
        let body = Math.Rectangle{bounds.x + 10, bounds.y + titleSpace, bounds.width - 20, bounds.height - titleSpace - 10}
        if body.isEmpty()
        {
            return
        }

        let ringCount = .pie == .Doughnut ? .series.count : 1
        var count = 0_u64
        for index in 0 until ringCount
        {
            count = Math.max(count, .series[index].values.count)
        }

        let rowHeight = labelFont.height + 5
        var disk = body
        var legend: Math.Rectangle
        var columns = 1_u64
        if .legend and count
        {
            var textWidth = 0_f32
            for index in 0 until count
            {
                textWidth = Math.max(textWidth, Painter.measureStringSnapped(.pieCategory(index), labelFont))
            }

            let side = .legendPosition == 'l'_u8 or .legendPosition == 'r'_u8
            if side
            {
                let width = Math.min(textWidth + 26, body.width * 0.38)
                let height = Math.min(cast(f32, count) * rowHeight, body.height)
                legend = {.legendPosition == 'l'_u8 ? body.x : body.right() - width,
                          body.y + (body.height - height) / 2, width, height}
                disk.width -= width
                if .legendPosition == 'l'_u8
                {
                    disk.x += width
                }
            }
            else
            {
                columns = cast(u64, Math.max(Math.floor(body.width / (textWidth + 26)), 1))
                let rows = (count + columns - 1) / columns
                let height = Math.min(cast(f32, rows) * rowHeight, body.height * 0.35)
                legend = {body.x, .legendPosition == 't'_u8 ? body.y : body.bottom() - height, body.width, height}
                disk.height -= height
                if .legendPosition == 't'_u8
                {
                    disk.y += height
                }
            }
        }

        let center = Math.Vector2{disk.horzCenter(), disk.vertCenter()}
        let room = Math.min(disk.width, disk.height) / 2
        var largestExplosion = 0_u32
        for index in 0 until ringCount
        {
            let series = ref .series[index]
            largestExplosion = Math.max(largestExplosion, series.explosion)
            for explosion in series.explosions where explosion != Swag.U32.Max
            {
                largestExplosion = Math.max(largestExplosion, explosion)
            }
        }

        let radius = (room - 5) / (1 + cast(f32, largestExplosion) / 100)
        if radius <= 0
        {
            return
        }

        let hole = .pie == .Doughnut ? radius * cast(f32, .pieHole) / 100 : 0
        let thickness = (radius - hole) / cast(f32, ringCount)
        for index in 0 until ringCount
        {
            let inner = hole + cast(f32, index) * thickness
            .paintPieRing(painter, center, ref .series[index], inner, inner + thickness, radius, labelFont)
        }

        if legend.isEmpty()
        {
            return
        }

        painter.pushClippingRect(legend)
        defer painter.popClippingRect()
        let columnWidth = legend.width / cast(f32, columns)
        let visibleRows = cast(u64, Math.floor(legend.height / rowHeight + 0.001))
        for index in 0 until Math.min(visibleRows * columns, count)
        {
            let row = index / columns
            let col = index % columns
            let x = legend.x + cast(f32, col) * columnWidth + 5
            let y = legend.y + (cast(f32, row) + 0.5) * rowHeight
            painter.fillRect(x, y - 4, 8, 8, .pieColor(ref .series[0], index))
            painter.drawString(x + 13, labelFont.opticalLineTop(y), .pieCategory(index), labelFont, ink)
        }
    }
}
