#global internal
#global namespace Viewers.Odp

using Core

// An ODF angle is a number of degrees with an optional unit, or tenths of a degree without one.
private func angleDegrees(value: string)->f32
{
    var text = Latin1.trim(value)
    var tenths = true
    if Utf8.endsWith(text, "deg")
    {
        text   = Latin1.trim(text[0 until text.count - 3])
        tenths = false
    }

    let number = catch StrConv.toF64(text) { return 0 }
    if not Math.isFinite(number) or Math.abs(number) > 1_000_000
    {
        return 0
    }

    return cast(f32, tenths ? number / 10 : number)
}

private func percentValue(value: string, fallback: f32)->f32
{
    var text = Latin1.trim(value)
    if Utf8.endsWith(text, "%")
    {
        text = Latin1.trim(text[0 until text.count - 1])
    }

    let number = catch StrConv.toF64(text) { return fallback }
    if not Math.isFinite(number)
    {
        return fallback
    }

    return Math.clamp(cast(f32, number), 0, 1000)
}

// Applies an ODF gradient intensity, where 100% keeps the color.
private func scaledColor(color: string, intensity: f32)->String
{
    let rgb = catch StrConv.toU32(Format.toString("0x%", color)) { return String.from(color) }
    var channels: [3] u32
    for shift, index in [16_u32, 8, 0]
    {
        let value = cast(f32, (rgb >> shift) & 255) * intensity / 100
        channels[index] = cast(u32, Math.clamp(Math.round(value), 0, 255))
    }

    return Format.toString("%{X02}%{X02}%{X02}", channels[0], channels[1], channels[2])
}

// One named `draw:gradient`, drawn as a CSS gradient on a shape or page.
struct Gradient
{
    kind:           String
    start:          String
    end:            String
    startIntensity: f32 = 100
    endIntensity:   f32 = 100
    angle:          f32
    border:         f32
    centerX:        f32 = 50
    centerY:        f32 = 50
}

impl Gradient
{
    func read(token: *const Package.Token)->Gradient
    {
        var result: #returntype
        result.kind           = String.from(token.attribute("style") orelse "linear")
        result.start          = Odf.rgb(token.attribute("start-color") orelse "")
        result.end            = Odf.rgb(token.attribute("end-color") orelse "")
        result.startIntensity = percentValue(token.attribute("start-intensity") orelse "", 100)
        result.endIntensity   = percentValue(token.attribute("end-intensity") orelse "", 100)
        result.angle          = angleDegrees(token.attribute("angle") orelse "")
        result.border         = Math.min(percentValue(token.attribute("border") orelse "", 0), 100)
        result.centerX        = Math.min(percentValue(token.attribute("cx") orelse "", 50), 100)
        result.centerY        = Math.min(percentValue(token.attribute("cy") orelse "", 50), 100)
        return result
    }

    // The start color sits at the top of a linear gradient, at the middle of an axial one and at
    // the outer edge of a radial one; angles turn counter-clockwise. Returns an empty string for
    // the square and rectangular forms, which have no CSS counterpart.
    mtd const css()->String
    {
        if .start.isEmpty() or .end.isEmpty()
        {
            return {}
        }

        let first  = Format.toString("#%", scaledColor(.start.toString(), .startIntensity))
        let second = Format.toString("#%", scaledColor(.end.toString(), .endIntensity))
        switch .kind.toString()
        {
        case "linear":
            return Format.toString("linear-gradient(%{f2}deg,% 0%%,% %{f2}%%,% 100%%)", 180 - .angle, first, first, .border, second)
        case "axial":
            let edge = .border / 2
            return Format.toString("linear-gradient(%{f2}deg,% 0%%,% %{f2}%%,% 50%%,% %{f2}%%,% 100%%)",
                                   180 - .angle,
                                   second,
                                   second,
                                   edge,
                                   first,
                                   second,
                                   100 - edge,
                                   second)
        case "radial", "ellipsoid":
            let shape = .kind == "radial" ? "circle" : "ellipse"
            return Format.toString("radial-gradient(% farthest-corner at %{f2}%% %{f2}%%,% 0%%,% %{f2}%%,% 100%%)",
                                   shape,
                                   .centerX,
                                   .centerY,
                                   second,
                                   first,
                                   100 - .border,
                                   first)
        }

        return {}
    }
}

// One named `draw:hatch`: parallel lines at an angle, doubled or tripled into a mesh.
struct Hatch
{
    kind:     String
    color:    String
    distance: f32
    rotation: f32
}

impl Hatch
{
    func read(token: *const Package.Token)->Hatch
    {
        var result: #returntype
        result.kind     = String.from(token.attribute("style") orelse "single")
        result.color    = Odf.rgb(token.attribute("color") orelse "")
        result.rotation = angleDegrees(token.attribute("rotation") orelse "")
        let distance    = Odf.canvasPoints(token.attribute("distance") orelse "")
        result.distance = distance.valid ? cast(f32, distance.value * 4 / 3) : 0
        return result
    }

    // The lines use viewport widths so they scale with the fitted canvas. `solid` is the color
    // behind the lines, or empty when the hatch is transparent.
    mtd const css(solid: string, pageWidth: f32)->String
    {
        if .color.isEmpty() or .distance < 1 or pageWidth < 1
        {
            return {}
        }

        var angles: [3] f32
        var count   = 1
        angles[0]   = .rotation
        switch .kind.toString()
        {
        case "single": break
        case "double":
            angles[1] = .rotation + 90
            count     = 2
        case "triple":
            angles[1] = .rotation + 90
            angles[2] = .rotation + 45
            count     = 3
        default:
            return {}
        }

        let period = .distance / pageWidth * 100
        let line   = 100 / pageWidth
        var result: String
        for index in count
        {
            if index
            {
                result += ","
            }

            // The gradient axis is perpendicular to its stripes, and CSS measures it clockwise from up.
            result += Format.toString("repeating-linear-gradient(%{f2}deg,#% 0,#% %{f4}vw,transparent %{f4}vw,transparent %{f4}vw)",
                                      0 - angles[index],
                                      .color,
                                      .color,
                                      line,
                                      line,
                                      period)
        }

        if solid.count
        {
            result += Format.toString(" #%", solid)
        }

        return result
    }
}
