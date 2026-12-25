#global internal
#global namespace Viewers.Trace

using Core, Gui, Pixel

private func counterY(value: f64, bounds: *const CounterBounds, plot: Math.Rectangle)->f32
{
    const MarkerRadius = 2.0
    if bounds.maximum == bounds.minimum or plot.height <= MarkerRadius * 2
    {
        return plot.vertCenter()
    }

    let span  = bounds.maximum - bounds.minimum
    let ratio = Math.isFinite(span) ? (value - bounds.minimum) / span :
                (value * 0.5 - bounds.minimum * 0.5) / (bounds.maximum * 0.5 - bounds.minimum * 0.5)
    return plot.bottom() - MarkerRadius - cast(f32, Math.clamp(ratio, 0, 1)) * (plot.height - 2 * MarkerRadius)
}

private func counterContinues(track: *const Track, index: u64)->bool
{
    return index > 0 and
           index < track.events.count and
           Math.isFinite(track.events[index - 1].value) and
           Math.isFinite(track.events[index].value)
}

impl Timeline
{
    mtd counterHit(trackIndex: u32, time, tolerance: f64)->Location
    {
        let track   = ref .document.tracks[trackIndex]
        let index   = track.counterIndex(time)
        var nearest = tolerance
        var result: Location
        let first   = index - Math.min(index, 1)
        let end     = Math.min(track.events.count, index + 1)
        for candidate in first until end
        {
            let sample   = ref track.events[candidate]
            let distance = Math.abs(time - sample.start)
            if distance <= nearest and Math.isFinite(sample.value)
            {
                result  = {trackIndex, cast(u32, candidate)}
                nearest = distance
            }
        }

        return result
    }

    mtd paintCounter(painter: *Painter, plot: Math.Rectangle, row: DisplayRow, y: f32)
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
        where ends painter
    {
        let track  = ref .document.tracks[row.track]
        let size   = .themeMetrics()
        let colors = .themeColors()
        let gap    = TraceSpacing
        var chart  = Math.Rectangle{plot.x, y + gap, plot.width, Math.max(0, row.height - 2 * gap)}
        if chart.isEmpty()
        {
            return
        }

        let first       = track.counterIndex(.start)
        let end         = track.counterIndex(.start + .span, after: true)
        let interpolate = track.counter.interpolation != .Samples

        // Explicit interpolation can enter the viewport from either side.
        let samplesFirst = interpolate and counterContinues(track, first) ? first - 1 : first
        let samplesEnd   = interpolate and counterContinues(track, end) ? end + 1 : end
        let bounds       = track.counterBounds(samplesFirst, samplesEnd)
        if not bounds.count
        {
            return
        }

        let showReadings = not .thumbnail and
                           .tracks[row.track].expanded and
                           chart.width >= 2 * size.inspector_LabelWidth
        let readingTop = chart.y
        if showReadings
        {
            let measure = .displayedMeasurement()
            if measure.hasDuration()
            {
                let measured = track.counterBounds(track.counterIndex(measure.startUs), track.counterIndex(measure.endUs, after: true))
                if measured.count
                {
                    let summary = Format.toString(texts().ui_CounterRange, measured.minimum, measured.maximum)
                    let room    = Math.max(0, chart.width - size.inspector_LabelWidth - 4 * gap)
                    let label   = Painter.elideString(summary, .monoFont, room)
                    let width   = Painter.measureString(label, .monoFont).width
                    let left    = Math.max(chart.x, .xAt(chart, measure.startUs))
                    let right   = Math.min(chart.right() - size.inspector_LabelWidth, .xAt(chart, measure.endUs))
                    let x       = right - left >= width + 4 * gap ? left : chart.x
                    .paintCounterReading(painter, x + width + 2 * gap, readingTop, label)

                    // Keep the summary clear of peaks even when the measure starts next to one.
                    chart.y      += .monoFont.height
                    chart.height -= .monoFont.height
                }
            }
        }

        let ink = colors.series[track.palette]
        painter.pushClippingRect(chart)
        if bounds.minimum < 0 and bounds.maximum > 0
        {
            let zero = Math.round(counterY(0, ref bounds, chart))
            painter.fillRect({chart.x, zero, chart.width, 1}, colors.line)
        }

        if samplesEnd - samplesFirst > chart.width * 2
        {
            .paintCounterEnvelope(painter, chart, track, ref bounds, ink)
        }
        else
        {
            .paintCounterSamples(painter, chart, track, ref bounds, samplesFirst, samplesEnd, ink)
        }

        let marker = .hovered.track == row.track ? .hovered : .selection
        if marker.track == row.track and .document.contains(marker)
        {
            let sample = .document.event(marker)
            if Math.isFinite(sample.value) and
               sample.start >= .start and
               sample.start <= .start + .span
            {
                let x   = Math.round(.xAt(chart, sample.start))
                let top = counterY(sample.value, ref bounds, chart)
                painter.fillRect({x, chart.y, 1, chart.height}, colors.arc.withAlphaF32(0.53))
                let sizeMark = gap * 1.5
                painter.fillRoundRect({x - sizeMark * 0.5, top - sizeMark * 0.5, sizeMark, sizeMark},
                                      size.corner_Chip,
                                      size.corner_Chip,
                                      colors.arc)
            }
        }

        painter.popClippingRect()
        if showReadings
        {
            let upper = Format.toString("%{g4}", bounds.maximum)
            let lower = Format.toString("%{g4}", bounds.minimum)
            .paintCounterReading(painter, chart.right() - gap, readingTop, upper)
            if bounds.minimum != bounds.maximum
            {
                .paintCounterReading(painter, chart.right() - gap, chart.bottom() - .monoFont.height, lower)
            }
        }
    }

    private mtd paintCounterReading(painter: *Painter, right, y: f32, text: string)
    {
        let size   = .themeMetrics()
        let colors = .themeColors()
        let gap    = TraceSpacing
        let width  = Painter.measureString(text, .monoFont).width
        let left   = Math.round(right - width)
        painter.fillRoundRect({left - gap, y, width + 2 * gap, .monoFont.height},
                              size.corner_Chip,
                              size.corner_Chip,
                              colors.surface)
        painter.drawString(left, y, text, .monoFont, colors.softText)
    }

    private mtd paintCounterEnvelope(painter: *Painter, chart: Math.Rectangle, track: *const Track, bounds: *const CounterBounds, ink: Color)
    {
        let columns = cast(u32, Math.ceil(chart.width))
        let step    = .span / columns
        var first   = track.counterIndex(.start)
        for x in columns
        {
            let time = .start + step * cast(f64, x + 1)
            let end  = track.counterIndex(time, after: x + 1 == columns)
            if end > first
            {
                let envelope = track.counterBounds(first, end)
                if envelope.count
                {
                    let top    = Math.round(counterY(envelope.maximum, bounds, chart))
                    let bottom = Math.round(counterY(envelope.minimum, bounds, chart))
                    painter.fillRect({chart.x + x, top, 1, Math.max(1, bottom - top + 1)}, ink)
                }
            }

            first = end
        }
    }

    private mtd paintCounterSamples(painter: *Painter, chart: Math.Rectangle, track: *const Track, bounds: *const CounterBounds, first, end: u64, ink: Color)
    {
        let radius = .themeMetrics().corner_Chip
        var previous:  Math.Point
        var connected: bool
        for index in first until end
        {
            let sample = ref track.events[index]
            if not Math.isFinite(sample.value)
            {
                connected = false
                continue
            }

            let point = Math.Point{.xAt(chart, sample.start), counterY(sample.value, bounds, chart)}
            if connected
            {
                let left  = Math.max(chart.x, previous.x)
                let right = Math.min(chart.right(), point.x)
                switch track.counter.interpolation
                {
                case .Linear where right >= left:
                    let width  = point.x - previous.x
                    let startY = width > 0 ? Math.lerp(previous.y, point.y, (left - previous.x) / width) : previous.y
                    let endY   = width > 0 ? Math.lerp(previous.y, point.y, (right - previous.x) / width) : point.y
                    painter.drawLine(left, startY, right, endY, ink, 1.35)

                case .Step where right >= left:
                    painter.drawLine(left, previous.y, right, previous.y, ink, 1.35)
                    if point.x <= chart.right()
                    {
                        painter.drawLine(point.x, previous.y, point.x, point.y, ink, 1.35)
                    }

                default:
                    break
                }
            }

            if point.x >= chart.x and point.x <= chart.right()
            {
                painter.fillRoundRect({point.x - 1.5, point.y - 1.5, 3, 3}, radius, radius, ink)
            }

            previous  = point
            connected = true
        }
    }
}
