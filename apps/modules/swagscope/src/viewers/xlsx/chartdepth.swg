#global internal
#global namespace Viewers.Xlsx

using Core, Gui, Pixel

private struct RibbonProjection
{
    plot:   Math.Rectangle
    depthX: f32
    depthY: f32
    slope:  f32
}

impl RibbonProjection
{
    func create(plot: Math.Rectangle, pitch, yaw, depth: f32)->RibbonProjection
    {
        let vertical = Math.sin(Math.Angle.fromDegrees(pitch).radians)
        let side     = Math.sin(Math.Angle.fromDegrees(yaw).radians)
        let spacing  = Math.sqrt(depth / 100)
        return {plot, plot.width * Math.clamp(side * spacing * 0.61, -0.46, 0.46),
                plot.height * Math.clamp(vertical * spacing * 0.86, 0, 0.48),
                plot.height * side * vertical * 0.8}
    }

    mtd const point(x, height, depth: f32)->Math.Vector2
    {
        let width  = .plot.width - Math.abs(.depthX)
        let travel = .plot.height - Math.abs(.slope) - .depthY
        return {.plot.x + Math.max(-.depthX, 0) + x * width + depth * .depthX,
                .plot.bottom() - Math.max(.slope, 0) + x * .slope - depth * .depthY - height * travel}
    }
}

private func paintRibbon(painter: *Painter, projection: *const RibbonProjection, values: [..] const f64, count: u64, low, high: f64, start, end: f32, brush: Brush, series: *const WorksheetChartSeries)
{
    let intervals    = Math.max(count - 1, 1)
    var previousNear: Math.Vector2
    var previousFar:  Math.Vector2
    var havePrevious = false
    for value, index in values
    {
        if not Math.isFinite(value)
        {
            havePrevious = false
            continue
        }

        let x    = cast(f32, index) / cast(f32, intervals)
        let y    = cast(f32, ((value - low) / (high - low)))
        let near = projection.point(x, y, start)
        let far  = projection.point(x, y, end)
        if havePrevious
        {
            var strip: LinePath
            strip.start(previousNear.x, previousNear.y)
            strip.lineTo(near.x, near.y)
            strip.lineTo(far.x, far.y)
            strip.lineTo(previousFar.x, previousFar.y)
            strip.close()
            painter.fillPath(ref strip, brush)
            if series.outline
            {
                painter.drawLine(previousNear.x, previousNear.y, near.x, near.y, Color.fromArgb(series.outline), series.outlineWidth)
            }
        }

        previousNear = near
        previousFar  = far
        havePrevious = true
    }
}

impl WorksheetChart
{
    mtd const paintRibbonChart(painter: *Painter, bounds: Math.Rectangle, labelFont, titleFont: *Font, titleShift: f32)
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
        where ends painter
    {
        var minimum     = 0_f64
        var maximum     = 0_f64
        var count       = 0_u64
        var legendWidth = 0_f32
        for ref series in .series
        {
            count = Math.max(count, series.values.count)
            for value in series.values where Math.isFinite(value)
            {
                minimum = Math.min(minimum, value)
                maximum = Math.max(maximum, value)
            }

            if .legendOnRight()
            {
                legendWidth = Math.max(legendWidth, Painter.measureStringSnapped(series.name, labelFont) + 32)
            }
        }

        if count < 2
        {
            return
        }

        var stack = ChartStackLayout.create(.series.toSlice(), count, .stack, false)
        var stacked: Array!{Array!{f64}}
        if .stack != .None
        {
            minimum = stack.minimum
            maximum = stack.maximum
            for ref series in .series
            {
                var values: Array!{f64}
                for value, index in series.values
                {
                    values.add(Math.isFinite(value) ? stack.segment(index, value).end : Swag.F64.NaN)
                }

                stacked.add(#move values)
            }
        }

        let span = maximum - minimum
        if not Math.isFinite(span)
        {
            return
        }

        let ticks = Math.clamp(cast(f64, bounds.height / (labelFont.height * 2.5)), 3, 10)
        let step  = chartTickStep(span * 9 / ticks)
        let low   = Math.floor(minimum / step) * step
        let high  = Math.max(low + step, Math.ceil(maximum / step) * step)
        if not Math.isFinite(high - low)
        {
            return
        }

        var ink = Color.fromArgb(0xFF3F3F3F)
        if .background
        {
            let color     = Color.fromArgb(.background)
            let luminance = cast(u32, color.r) * 299 + cast(u32, color.g) * 587 + cast(u32, color.b) * 114
            if luminance < 100_000
            {
                ink = Color.fromArgb(0xFFF0F0F0)
            }
        }

        var titleSpace = .paintWrappedTitle(painter, bounds, titleFont, ink, titleShift)
        if .legendOnTop()
        {
            titleSpace += .paintLegendStrip(painter, bounds, labelFont, true, bounds.y + (.title.isEmpty() ? 4.0_f32 : titleSpace - 4))
        }

        let leftMargin = Math.max(Painter.measureStringSnapped(.valueLabel(low), labelFont),
                                  Painter.measureStringSnapped(.valueLabel(high), labelFont)) + 18
        let plot = Math.Rectangle{bounds.x + leftMargin, bounds.y + titleSpace,
                                  bounds.width - leftMargin - Math.min(legendWidth, bounds.width * 0.3) - 14,
                                  bounds.height - titleSpace - labelFont.height - 14}
        if plot.isEmpty()
        {
            return
        }

        let projection = RibbonProjection.create(plot, .depthAngle, cast(f32, .depthRotation), .depthPercent)
        let rule       = ink.withAlpha(55)
        let divisions  = cast(u32, Math.clamp(Math.round((high - low) / step), 1, 24))
        for tick in 0 until divisions + 1
        {
            let height = cast(f32, tick) / cast(f32, divisions)
            let near   = projection.point(0, height, 0)
            let rear   = projection.point(0, height, 1)
            let far    = projection.point(1, height, 1)
            if .gridLines or tick == 0
            {
                painter.drawLine(near.x, near.y, rear.x, rear.y, rule)
                painter.drawLine(rear.x, rear.y, far.x, far.y, rule)
            }

            let label = .valueLabel(chartTickValue(low, cast(f64, tick), step))
            let width = Painter.measureStringSnapped(label, labelFont)
            painter.drawString(near.x - width - 7, labelFont.opticalLineTop(near.y), label, labelFont, ink)
        }

        let labels = cast(u64, Math.max(Math.floor((plot.width - Math.abs(projection.depthX)) / 22), 1))
        let every  = Math.max((count + labels - 1) / labels, 1)
        for category, index in .categories where index < count and index % every == 0
        {
            let point = projection.point(cast(f32, index) / cast(f32, count - 1), 0, 0)
            painter.drawStringCenter(point.x, point.y + 11, category, labelFont, ink)
        }

        let depthSlot = 1.0_f32 / cast(f32, .series.count)
        for position in 0 until .series.count
        {
            let index  = .series.count - 1 - position
            let series = ref .series[index]
            let color  = Color.fromArgb(series.color ? series.color : ChartSeriesColors[index])
            let brush  = series.gradient.stops.isEmpty() ? Brush.createSolid(color) : series.gradient.brush(plot)
            let values = .stack == .None ? series.values.toSlice() : stacked[index].toSlice()
            let front  = depthSlot * (cast(f32, index) + 0.18)
            paintRibbon(painter, ref projection, values, count, low, high, front, front + depthSlot * 0.64, brush, series)
        }

        if .legendOnRight()
        {
            for index in .series.count
            {
                let x = plot.right() + 8
                let y = plot.vertCenter() - cast(f32, .series.count - 1) * 8 + cast(f32, index) * 16
                .paintLegendEntry(painter, labelFont, index, x, y, ink)
            }
        }
    }
}
