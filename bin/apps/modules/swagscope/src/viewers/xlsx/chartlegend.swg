#global internal
#global namespace Viewers.Xlsx

using Core, Gui, Pixel

impl WorksheetChart
{
    mtd const legendOnRight()->bool => .legend and .legendPosition != 'b'

    mtd const paintLegendEntry(painter: *Painter, font: *Font, index: u64, x, y: f32, ink: Color)
    {
        let series = ref .series[index]
        let color  = Color.fromArgb(series.color ? series.color : ChartSeriesColors[index])
        if .columns or .horizontal or .area or .line3D
        {
            painter.fillRect(x, y - 4, 12, 8, color)
        }
        else
        {
            if series.curveVisible
            {
                painter.drawLine(x, y, x + 12, y, color, series.curveWidth)
            }

            drawChartMarker(painter, series.curveMarker, {x + 6, y}, color)
        }

        painter.drawString(x + 16, font.opticalLineTop(y), series.name, font, ink)
    }

    mtd const paintBottomLegend(painter: *Painter, bounds: Math.Rectangle, font: *Font)->f32
    {
        let fullWidth = bounds.width - 16
        let rowHeight = Math.max(font.height + 5, 16)
        var widths: [ChartSeriesColors.count] f32
        var rows:   [ChartSeriesColors.count] f32
        var rowAt:  [ChartSeriesColors.count] u32
        var row       = 0_u32
        for ref series, index in .series
        {
            let width = Math.min(Painter.measureStringSnapped(series.name, font) + 28, fullWidth)
            if rows[row] + width > fullWidth
            {
                row += 1
            }

            widths[index] = width
            rowAt[index]  = row
            rows[row]     += width
        }

        let shown  = Math.min(row + 1, cast(u32, Math.max(Math.floor((bounds.height * 0.35 - 8) / rowHeight), 1)))
        let height = cast(f32, shown) * rowHeight + 8
        let start  = bounds.bottom() - height
        painter.pushClippingRect({bounds.x + 8, start, fullWidth, height - 4})
        defer painter.popClippingRect()
        let background = Color.fromArgb(.background ? .background : 0xFFFFFFFF)
        let brightness = cast(u32, background.r) * 299 + cast(u32, background.g) * 587 + cast(u32, background.b) * 114
        let ink        = Color.fromArgb(brightness < 100_000 ? 0xFFF0F0F0_u32 : 0xFF3F3F3F_u32)
        for line in 0 until shown
        {
            let x = bounds.horzCenter() - rows[line] / 2
            let y = start + (cast(f32, line) + 0.5) * rowHeight
            var indexInRow = 0_f32
            for position in .series.count where rowAt[position] == line
            {
                .paintLegendEntry(painter, font, position, x + indexInRow + 6, y, ink)
                indexInRow += widths[position]
            }
        }

        return height
    }
}
