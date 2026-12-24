#global internal
#global namespace Viewers.Pptx

using Core

// A DrawingML gradient for CSS boxes and for SVG outlines.
struct SlideGradient
{
    css:         String     // A CSS background, or empty for a form the viewer does not draw.
    stops:       String     // The same stops as SVG elements.
    angle:       f64        // Clockwise from the positive x axis, in degrees.
    center:      Math.Vector2 = {0.5, 0.5}
    radial:      bool
    approximate: bool     // A rectangular path gradient is drawn as an elliptical one.
}

impl SlideGradient
{
    // The definition that fills `area` like the CSS form of the gradient.
    mtd const svg(id: string, area: Math.Rectangle)->String
    {
        let middle = Math.Vector2{area.x + area.width * .center.x, area.y + area.height * .center.y}
        if .radial
        {
            // CSS reaches the farthest corner, which lies at the square root of two of an ellipse's radii.
            let radiusX = Math.max(.center.x, 1 - .center.x) * area.width * 1.41421356
            let radiusY = Math.max(.center.y, 1 - .center.y) * area.height * 1.41421356
            return Format.toString("<defs><radialGradient id=\"%\" gradientUnits=\"userSpaceOnUse\" cx=\"0\" cy=\"0\" r=\"1\" gradientTransform=\"translate(%{f3} %{f3}) scale(%{f3} %{f3})\">%</radialGradient></defs>",
                                   id,
                                   middle.x,
                                   middle.y,
                                   Math.max(radiusX, 0.01),
                                   Math.max(radiusY, 0.01),
                                   .stops)
        }

        let radians = cast(f32, .angle * Math.ConstF64.Pi / 180)
        let cosine  = Math.cos(radians)
        let sine    = Math.sin(radians)
        let reach   = (Math.abs(cosine) * area.width + Math.abs(sine) * area.height) / 2
        return Format.toString("<defs><linearGradient id=\"%\" gradientUnits=\"userSpaceOnUse\" x1=\"%{f3}\" y1=\"%{f3}\" x2=\"%{f3}\" y2=\"%{f3}\">%</linearGradient></defs>",
                               id,
                               middle.x - cosine * reach,
                               middle.y - sine * reach,
                               middle.x + cosine * reach,
                               middle.y + sine * reach,
                               .stops)
    }
}

private struct GradientStop
{
    color:    String
    position: u32
}

// Reads the children of a DrawingML `gradFill`. `source` runs from the first child through the closing tag.
// A theme style's `placeholder` color replaces `phClr`.
func readDrawingGradient(source: string, theme: *const SlideTheme, placeholder: string = "")->SlideGradient
{
    var result: #returntype
    var scan         = Package.Scanner.create(source)
    var token:  Package.Token
    var stops:  Array!{GradientStop}
    var stopStart    = Swag.U64.Max
    var stopPosition = 0_u32
    while scan.next(ref token)
    {
        if token.kind == .Start and token.isElement("gs") and not token.empty
        {
            stopStart    = scan.offset
            stopPosition = catch StrConv.toU32(token.attribute("pos") orelse "") orelse Swag.U32.Max
        }
        else if token.kind == .End and token.isElement("gs") and stopStart != Swag.U64.Max
        {
            let color = theme.transformedColor(source[stopStart until scan.offset], linearTintShade: true, placeholder: placeholder)
            if color.isEmpty() or stopPosition > 100_000 or stops.count >= 16
            {
                return {}
            }

            // Stops may be written in any order.
            var at = stops.count
            while at > 0 and stops[at - 1].position > stopPosition
            {
                at -= 1
            }

            stops.insertAt(at, GradientStop{color, stopPosition})
            stopStart = Swag.U64.Max
        }
        else if token.kind == .Start and token.isElement("lin")
        {
            let units = catch StrConv.toS64(token.attribute("ang") orelse "0") orelse Swag.S64.Max
            if units < -21_600_000 or units > 21_600_000
            {
                return {}
            }

            result.angle = cast(f64, units) / 60_000
        }
        else if token.kind == .Start and token.isElement("path")
        {
            result.radial      = true
            result.approximate = token.attribute("path") != "circle"
        }
        else if token.kind == .Start and token.isElement("fillToRect")
        {
            func edge(token: *const Package.Token, name: string)->f32
            {
                let value = catch StrConv.toS64(token.attribute(name) orelse "0") orelse 0
                return cast(f32, Math.clamp(value, 0_s64, 100_000)) / 100_000
            }

            result.center = {(edge(ref token, "l") + 1 - edge(ref token, "r")) / 2, (edge(ref token, "t") + 1 - edge(ref token, "b")) / 2}
        }
    }

    if scan.damaged or stops.count < 2
    {
        return {}
    }

    var css: String
    for ref stop, index in stops
    {
        let position = cast(f32, stop.position) / 1000
        css += Format.toString("%#% %{f2}%%", index ? "," : "", stop.color, position)
        result.stops += Format.toString("<stop offset=\"%{f4}\" stop-color=\"#%\"/>", position / 100, stop.color)
    }

    if result.radial
    {
        let centered = Math.abs(result.center.x - 0.5) < 0.001 and Math.abs(result.center.y - 0.5) < 0.001
        let place    = centered ? String.from("center") : Format.toString("%{f2}%% %{f2}%%", result.center.x * 100, result.center.y * 100)
        result.css = Format.toString("radial-gradient(ellipse at %,%)", place, css)
        return result
    }

    // DrawingML measures the direction clockwise from the positive x axis; CSS measures from up.
    result.css = Format.toString("linear-gradient(%{f2}deg,%)", result.angle + 90, css)
    return result
}
