#global internal
#global namespace Viewers.Xlsx

using Core, Gui, Pixel

impl WorksheetChart
{
    // A pie places its own legend, so only the other painters ask where it goes.
    mtd const legendOnTop()->bool => .legend and .legendPosition == 't' and .pie == .None

    mtd const legendOnLeft()->bool => .legend and .legendPosition == 'l' and .pie == .None

    mtd const legendOnRight()->bool => .legend and
                                       .legendPosition != 'b' and
                                       .legendPosition != 'l' and
                                       .legendPosition != 'm' and
                                       not .legendOnTop()

    // A legend the author placed by hand floats over the chart in a box of its own.
    mtd const legendIsManual()->bool => .legend and .legendPosition == 'm' and .pie == .None and not .legendBox.isEmpty()

    // Number format of the labels along the value axis that a series is plotted against.
    mtd const valueLabelFor(secondary: bool, value: f64)->String
    {
        if secondary and not .secondaryFormat.code.isEmpty()
        {
            return .secondaryFormat.format(generalNumber(value)).text
        }

        if secondary and .secondaryStack == .Percent
        {
            return NumberFormat.builtIn(9).format(generalNumber(value)).text
        }

        return .valueLabel(value)
    }

    mtd const paintLegendEntry(painter: *Painter, font: *Font, index: u64, x, y: f32, ink: Color)
        where ends painter
    {
        let series = ref .series[index]
        let color  = Color.fromArgb(series.color ? series.color : ChartSeriesColors[index])
        let z      = .zoom
        if (.columns or .horizontal or .area or .line3D) and not series.asLine
        {
            painter.fillRect(x, y - 4 * z, 12 * z, 8 * z, color)
        }
        else
        {
            if series.curveVisible
            {
                painter.drawLine(x, y, x + 12 * z, y, color, series.curveWidth)
            }

            drawChartMarker(painter, series.curveMarker, {x + 6 * z, y}, color)
        }

        painter.drawString(x + 16 * z, font.opticalLineTop(y), series.name, font, ink)
    }

    // Spreads the entries over the box the author gave the legend, one equal share each.
    mtd const paintManualLegend(painter: *Painter, outer: Math.Rectangle, font: *Font)
        where ends painter
    {
        let box   = .legendBox
        let count = cast(f32, .series.count)
        let z     = .zoom
        let ink   = Color.fromArgb(0xFF3F3F3F)
        painter.pushClippingRect(outer)
        defer painter.popClippingRect()
        for index in .series.count
        {
            let y = outer.y + (box.y + (cast(f32, index) + 0.5) * box.height / count) * z
            .paintLegendEntry(painter, font, index, outer.x + box.x * z + 22 * z, y, ink)
        }
    }

    // Paints the legend as one column at the left edge, centered on the height, and returns its width.
    mtd const paintLeftLegend(painter: *Painter, bounds: Math.Rectangle, font: *Font)->f32
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
        where ends painter
    {
        var width = 0_f32
        for ref series in .series
        {
            width = Math.max(width, Painter.measureStringSnapped(series.name, font) + 32 * .zoom)
        }

        width = Math.min(width, bounds.width * 0.3)
        let background = Color.fromArgb(.background ? .background : 0xFFFFFFFF)
        let brightness = cast(u32, background.r) * 299 + cast(u32, background.g) * 587 + cast(u32, background.b) * 114
        let ink        = Color.fromArgb(brightness < 100_000 ? 0xFFF0F0F0_u32 : 0xFF3F3F3F_u32)
        painter.pushClippingRect({bounds.x, bounds.y, width, bounds.height})
        defer painter.popClippingRect()
        let top = bounds.vertCenter() - cast(f32, .series.count - 1) * 8 * .zoom
        for index in .series.count
        {
            .paintLegendEntry(painter, font, index, bounds.x + 10 * .zoom, top + cast(f32, index) * 16 * .zoom, ink)
        }

        return width + 8 * .zoom
    }

    mtd const paintBottomLegend(painter: *Painter, bounds: Math.Rectangle, font: *Font)->f32
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
        where ends painter => .paintLegendStrip(painter, bounds, font, false, 0)

    // Paints the legend as centered rows, either from `topY` or ending at the bottom of `bounds`, and returns their height.
    mtd const paintLegendStrip(painter: *Painter, bounds: Math.Rectangle, font: *Font, atTop: bool, topY: f32)->f32
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
        where ends painter
    {
        let z         = .zoom
        let fullWidth = bounds.width - 16 * z
        let rowHeight = Math.max(font.height + 5 * z, 16 * z)
        var widths: [ChartSeriesColors.count] f32
        var rows:   [ChartSeriesColors.count] f32
        var rowAt:  [ChartSeriesColors.count] u32
        var row       = 0_u32
        for ref series, index in .series
        {
            let width = Math.min(Painter.measureStringSnapped(series.name, font) + 28 * z, fullWidth)
            if rows[row] + width > fullWidth
            {
                row += 1
            }

            widths[index] = width
            rowAt[index]  = row
            rows[row]     += width
        }

        let shown  = Math.min(row + 1, cast(u32, Math.max(Math.floor((bounds.height * 0.35 - 8 * z) / rowHeight), 1)))
        let height = cast(f32, shown) * rowHeight + 8 * z
        let start  = atTop ? topY : bounds.bottom() - height
        painter.pushClippingRect({bounds.x + 8 * z, start, fullWidth, height - 4 * z})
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
                .paintLegendEntry(painter, font, position, x + indexInRow + 6 * z, y, ink)
                indexInRow += widths[position]
            }
        }

        return height
    }
}
