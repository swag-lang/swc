#global internal
#global namespace Viewers.Odp

using Core, Gui, Pixel

// A chart painted for a drawing page, with the values it shows for the reading view.
struct ChartPicture
{
    html:    String
    reading: String
    plain:   String
    bytes:   u64
}

// Paints a chart at twice the size of its frame, with the type that a drawing gives the parts of a chart.
func drawChart(chart: *Xlsx.WorksheetChart, size: Math.Vector2)->ChartPicture fail
{
    const LabelSize = 13.3333_f32     // 10 points.
    const TitleSize = 17.3333_f32     // 13 points.

    // The painter spaces a chart for the 11 pixel labels of a workbook.
    const PainterLabel = 11.0_f32
    var result: #returntype
    if size.x < 60 or size.y < 45
    {
        fail Errors.UnsupportedFormatError{texts().err_Invalid}
    }

    let density = Math.min(2, 2400 / Math.max(size.x, size.y))
    var canvas  = try ImageCanvas.create(cast(s32, Math.round(size.x * density)), cast(s32, Math.round(size.y * density)))
    canvas.clear(Color{})
    let painter = ref canvas.painter
    let fonts   = painter.renderer().fontCache()
    let label   = fonts.createFont(try embeddedTypeFace(false, .Regular), cast(u32, Math.round(LabelSize * density)))
    let title   = fonts.createFont(try embeddedTypeFace(false, .Regular), cast(u32, Math.round(TitleSize * density)))
    chart.zoom       = LabelSize * density / PainterLabel
    chart.frameWidth *= density
    for ref series in chart.series
    {
        series.curveWidth   *= density
        series.outlineWidth *= density
    }

    chart.paint(painter, {0, 0, size.x * density, size.y * density}, label, title)
    let image = try canvas.toImage()
    let bytes = try Png.encodeToBytes(image)
    let name  = chart.title.isEmpty() ? Pptx.texts().ui_ImageDescription : chart.title.toString()
    result.bytes = bytes.count
    result.html  = Package.embeddedImageHtml(bytes.toSlice(), "image/png", 0, 0, name)
    if result.html.isEmpty()
    {
        fail Errors.UnsupportedFormatError{texts().err_Invalid}
    }

    result.reading = result.html
    result.reading += "<table style=\"border-collapse:collapse;font-size:12px\"><tbody>"
    for ref series in chart.series
    {
        for value, index in series.values where Math.isFinite(value)
        {
            let category = index < chart.categories.count ? chart.categories[index] : ""
            let number   = Xlsx.generalNumber(value)
            result.reading += "<tr><td style=\"padding:2px 8px\">"
            Package.appendHtmlEscaped(ref result.reading, series.name)
            result.reading += "</td><td style=\"padding:2px 8px\">"
            Package.appendHtmlEscaped(ref result.reading, category)
            result.reading += "</td><td style=\"padding:2px 8px;text-align:right\">"
            Package.appendHtmlEscaped(ref result.reading, number)
            result.reading += "</td></tr>"
            result.plain   += Format.toString("%\t%\t%\n", series.name, category, number)
        }
    }

    result.reading += "</tbody></table>"
    return result
}
