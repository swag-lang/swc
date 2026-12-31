#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Xlsx

using Core, Gui, Pixel

private struct AreaSample
{
    x:      f32
    top:    f32
    bottom: f32
}

private func paintAreaRun(painter: *Painter, samples: [..] const AreaSample, ink: Color, outline: u32, width: f32)
{
    if samples.count < 2
    {
        return
    }

    var path: LinePath
    path.start(samples[0].x, samples[0].top)
    for index in 1 until samples.count
    {
        path.lineTo(samples[index].x, samples[index].top)
    }

    for step in 0 until samples.count
    {
        let sample = ref samples[samples.count - 1 - step]
        path.lineTo(sample.x, sample.bottom)
    }

    path.close()
    painter.fillPath(ref path, ink)
    if outline
    {
        painter.drawPath(ref path, Color.fromArgb(outline), width)
    }
}

// Splits gaps and sign changes so an area never forms a self-intersecting polygon.
func paintChartArea(painter: *Painter, plot: Math.Rectangle, series: *const WorksheetChartSeries, count: u64, low, high: f64, stack: *ChartStackLayout, ink: Color)
    where ends painter.commandBuffer
    where ends painter.gradientStops
    where ends painter.curState
    where ends painter.scanContourEnds
    where ends painter.scanPoints
    where ends painter.vertexBuffer
{
    var samples: Array!{AreaSample}
    painter.pushClippingRect(plot)
    defer painter.popClippingRect()

    let intervals = Math.max(count - 1, 1)
    var previous  = 0_f32
    for value, index in series.values
    {
        if not Math.isFinite(value)
        {
            paintAreaRun(painter, samples.toSlice(), ink, series.outline, series.outlineWidth)
            samples.clear()
            previous = 0
            continue
        }

        let segment      = stack.segment(index, value)
        let x            = plot.x + plot.width * cast(f32, index) / cast(f32, intervals)
        let top          = plot.y + plot.height * cast(f32, ((high - segment.end) / (high - low)))
        let bottom       = plot.y + plot.height * cast(f32, ((high - segment.start) / (high - low)))
        let signedHeight = bottom - top
        if not samples.isEmpty() and ((previous < 0 and signedHeight >= 0) or (previous > 0 and signedHeight <= 0))
        {
            let ratio    = previous / (previous - signedHeight)
            let last     = samples.back()
            let crossX   = last.x + (x - last.x) * ratio
            let crossY   = last.bottom + (bottom - last.bottom) * ratio
            let crossing = AreaSample{crossX, crossY, crossY}
            samples.add(crossing)
            paintAreaRun(painter, samples.toSlice(), ink, series.outline, series.outlineWidth)
            samples.clear()
            if signedHeight
            {
                samples.add(crossing)
            }
        }

        samples.add({x, top, bottom})
        previous = signedHeight
    }

    paintAreaRun(painter, samples.toSlice(), ink, series.outline, series.outlineWidth)
}
