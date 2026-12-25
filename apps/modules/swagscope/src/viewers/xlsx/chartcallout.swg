#global internal
#global namespace Viewers.Xlsx

using Core, Gui, Pixel

private const CalloutPaddingX = 9.5_f32     // Calc's 0.25 cm inner margin of a text frame at 96 dpi.
private const CalloutPaddingY = 4.7_f32     // Its 0.125 cm top and bottom margin.

// A line or text frame Calc saves after the plot area of a chart. It floats over the chart, in the
// chart's own pixels from its corner, and never moves the plot, the legend or the titles.
struct ChartCallout
{
    line:     bool
    box:      Math.Rectangle     // The text frame.
    start:    Math.Vector2       // The ends of a line.
    finish:   Math.Vector2
    texts:    Array!{String}     // One entry for each paragraph of a frame.
    color:    u32 = 0xFF000000
    width:    f32 = 1
    fill:     u32
    border:   bool
    arrow:    f32     // The size of the arrow head at the end of a line, zero without one.
    centered: bool
    middle:   bool
}

impl WorksheetChart
{
    mtd const paintCallouts(painter: *Painter, outer: Math.Rectangle, font: *Font)
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
        where ends painter
    {
        let z = .zoom
        painter.pushClippingRect(outer)
        defer painter.popClippingRect()
        for ref callout in .callouts
        {
            let color = Color.fromArgb(callout.color)
            if callout.line
            {
                let first = Math.Vector2{outer.x + callout.start.x * z, outer.y + callout.start.y * z}
                let last  = Math.Vector2{outer.x + callout.finish.x * z, outer.y + callout.finish.y * z}
                painter.drawLine(first.x, first.y, last.x, last.y, color, Math.max(callout.width * z, 1))
                let length = Math.sqrt((last.x - first.x) * (last.x - first.x) + (last.y - first.y) * (last.y - first.y))
                if callout.arrow > 0 and length > 0
                {
                    // The head is a filled triangle whose tip is the end of the line.
                    let size = callout.arrow * z
                    let dx   = (last.x - first.x) / length
                    let dy   = (last.y - first.y) / length
                    var path: LinePath
                    path.start(last.x, last.y)
                    path.lineTo(last.x - dx * size + dy * size * 0.4, last.y - dy * size - dx * size * 0.4)
                    path.lineTo(last.x - dx * size - dy * size * 0.4, last.y - dy * size + dx * size * 0.4)
                    path.close()
                    painter.fillPath(ref path, color)
                }

                continue
            }

            let box = Math.Rectangle{outer.x + callout.box.x * z, outer.y + callout.box.y * z, callout.box.width * z, callout.box.height * z}
            if callout.fill
            {
                painter.fillRect(box, Color.fromArgb(callout.fill))
            }

            if callout.border
            {
                painter.drawRect(box, color, Math.max(callout.width * z, 1))
            }

            painter.pushClippingRect(box)
            let ink    = Color.fromArgb(0xFF000000)
            let height = font.height + 2 * z
            let total  = height * cast(f32, callout.texts.count)
            var y      = callout.middle ? box.y + (box.height - total) * 0.5 : box.y + CalloutPaddingY * z
            for ref text in callout.texts
            {
                let measure = Painter.measureStringSnapped(text.toString(), font)
                let x       = callout.centered ? box.x + (box.width - measure) * 0.5 : box.x + CalloutPaddingX * z
                painter.drawString(x, font.opticalLineTop(y + height * 0.5), text.toString(), font, ink)
                y += height
            }

            painter.popClippingRect()
        }
    }
}
