#global internal
#global namespace Viewers.Xlsx

using Core, Pixel

// The colors that a chart saves for its data labels.
struct ChartLabelLook
{
    ink:       u32
    fill:      u32
    line:      u32
    lineWidth: f32
}

impl ChartLabelLook
{
    // Reads the look that `token` opens. Returns false for any other element, which is left to the caller.
    mtd read(scan: *Package.Scanner, token: *const Package.Token, theme: *const Package.OfficeTheme)->bool
    {
        if token.empty
        {
            return false
        }

        if token.isElement("spPr")
        {
            let paint = readDrawingPaint(scan, theme)
            .fill      = paint.fill ? paint.fill : paint.gradient.stops.isEmpty() ? 0 : paint.gradient.stops[0].color.argb
            .line      = paint.noLine ? 0 : paint.line
            .lineWidth = paint.lineWidth
            return true
        }

        if not token.isElement("txPr")
        {
            return false
        }

        var inside = false
        var inner: Package.Token
        while scan.next(ref inner)
        {
            if inner.isElement("defRPr")
            {
                inside = inner.kind == .Start and not inner.empty
            }
            else if inner.kind == .End and inner.isElement("txPr")
            {
                break
            }
            else if inside and inner.kind == .Start and inner.isElement("solidFill") and not inner.empty
            {
                .ink = readDrawingSolidFill(scan, theme)
            }
        }

        return true
    }

    // Draws `text` around `center`. `ink` stands in for a color that is not saved.
    mtd const paint(painter: *Painter, center: Math.Vector2, text: string, font: *Font, ink: Color, zoom: f32)
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
        where ends painter
    {
        if (.fill or .line) and text.count
        {
            let width  = Painter.measureStringSnapped(text, font) + 6 * zoom
            let height = font.height + 2 * zoom
            let box    = Math.Rectangle{center.x - width / 2, center.y - height / 2, width, height}
            if .fill
            {
                painter.fillRect(box, Color.fromArgb(.fill))
            }

            if .line
            {
                painter.drawRect(box, Color.fromArgb(.line), Math.max(.lineWidth * zoom, 0.5))
            }
        }

        painter.drawStringCenter(center.x, center.y, text, font, .ink ? Color.fromArgb(.ink) : ink)
    }
}
