#global internal
#global namespace Viewers.Xlsx

using Core, Pixel

struct ChartGradient
{
    angle: f32
    stops: Array!{GradientStop}
}

func readChartGradient(scan: *Package.Scanner, theme: *const Package.OfficeTheme)->ChartGradient
{
    var result: ChartGradient
    var token:  Package.Token
    while scan.next(ref token)
    {
        if token.kind == .End and token.isElement("gradFill")
        {
            break
        }

        if token.kind != .Start
        {
            continue
        }

        if token.isElement("gs") and not token.empty
        {
            let position = catch StrConv.toU32(token.attribute("pos") orelse "") orelse 0
            let color    = readDrawingSolidFill(scan, theme, "gs")
            if color
            {
                result.stops.add({cast(f32, Math.min(position, 100000)) / 100000, Color.fromArgb(color)})
            }
        }
        else if token.isElement("lin")
        {
            let angle = catch StrConv.toU32(token.attribute("ang") orelse "") orelse 0
            result.angle = cast(f32, angle % 21600000) / 60000
        }
    }

    result.stops.sort(func(a, b) => a.offset <=> b.offset)
    return result
}

impl ChartGradient
{
    mtd const brush(rect: Math.Rectangle, shade = 0.0_f32)->Brush
    {
        if .stops.count == 1
        {
            return Brush.createSolid(Color.darker(.stops[0].color, shade))
        }

        let radians = Math.Angle.fromDegrees(.angle).radians
        let dx      = Math.cos(radians)
        let dy      = Math.sin(radians)
        let span    = (Math.abs(dx) * rect.width + Math.abs(dy) * rect.height) * 0.5
        let cx      = rect.horzCenter()
        let cy      = rect.vertCenter()
        var brush   = Brush{type: .LinearGradient, gradientStart: {cx - dx * span, cy - dy * span},
                            gradientEnd: {cx + dx * span, cy + dy * span}}
        for stop in .stops
        {
            brush.addGradientStop(stop.offset, Color.darker(stop.color, shade))
        }

        return brush
    }
}
