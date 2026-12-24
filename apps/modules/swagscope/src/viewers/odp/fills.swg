#global internal
#global namespace Viewers.Odp

using Core

// An ODF angle is a number of degrees with an optional unit, or tenths of a degree without one.
private func angleDegrees(value: string)->f32
{
    var text   = Latin1.trim(value)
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

// Blends two `RRGGBB` colors, where 0 gives `start` and 1 gives `finish`.
private func mixedColor(start, finish: string, amount: f32)->String
{
    let first  = catch StrConv.toU32(Format.toString("0x%", start)) orelse 0
    let second = catch StrConv.toU32(Format.toString("0x%", finish)) orelse 0
    var channels: [3] u32
    for shift, index in [16_u32, 8, 0]
    {
        let low  = cast(f32, (first >> shift) & 255)
        let high = cast(f32, (second >> shift) & 255)
        channels[index] = cast(u32, Math.clamp(Math.round(low + (high - low) * amount), 0, 255))
    }

    return Format.toString("%{X02}%{X02}%{X02}", channels[0], channels[1], channels[2])
}

// Cuts a polygon to the box, edge by edge, because HtmlView paints a clip polygon beyond its element.
private func clippedToBox(points: [..] const Math.Vector2, width, height: f32)->Array!{Math.Vector2}
{
    var current: Array!{Math.Vector2}
    for point in points
    {
        current.add(point)
    }

    for edge in 4
    {
        if current.isEmpty()
        {
            break
        }

        let useX  = edge < 2
        let bound = edge == 0 or edge == 2 ? 0.0_f32 : (edge == 1 ? width : height)
        let sign  = edge == 0 or edge == 2 ? 1.0_f32 : -1.0_f32
        var kept: Array!{Math.Vector2}
        for index in current.count
        {
            let before  = current[index == 0 ? current.count - 1 : index - 1]
            let after   = current[index]
            let beforeD = ((useX ? before.x : before.y) - bound) * sign
            let afterD  = ((useX ? after.x : after.y) - bound) * sign
            if (beforeD >= 0) != (afterD >= 0)
            {
                let amount = beforeD / (beforeD - afterD)
                kept.add(Math.Vector2{before.x + (after.x - before.x) * amount, before.y + (after.y - before.y) * amount})
            }

            if afterD >= 0
            {
                kept.add(after)
            }
        }

        current = kept
    }

    return current
}

// Formats one polygon of a clipped layer, in percent of the box it fills.
private func layerHtml(color: string, source: [..] const Math.Vector2, width, height: f32)->String
{
    let points = clippedToBox(source, width, height)
    if points.count < 3
    {
        return {}
    }

    var result: String = Format.toString("<div style=\"position:absolute;left:0;top:0;width:100%%;height:100%%;background-color:#%;clip-path:polygon(", color)
    for point, index in points
    {
        if index
        {
            result += ","
        }

        result += Format.toString("%{f2}%% %{f2}%%", point.x / width * 100, point.y / height * 100)
    }

    result += ");\"></div>"
    return result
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

impl Gradient
{
    // The gradient as an SVG definition named `paint`, in the coordinates of a box of `size`.
    mtd const svg(size: Math.Vector2)->String
    {
        func stop(offset: f32, color: string)->String => Format.toString("<stop offset=\"%{f4}\" stop-color=\"#%\"/>", offset / 100, color)

        if .start.isEmpty() or .end.isEmpty()
        {
            return {}
        }

        let first  = scaledColor(.start.toString(), .startIntensity)
        let second = scaledColor(.end.toString(), .endIntensity)
        var result: #returntype
        switch .kind.toString()
        {
        case "linear", "axial":
            let turn   = (180 - .angle) * Math.ConstF32.Pi / 180
            let sine   = Math.sin(turn)
            let cosine = Math.cos(turn)
            let half   = (Math.abs(size.x * sine) + Math.abs(size.y * cosine)) / 2
            result = Format.toString("<defs><linearGradient id=\"paint\" gradientUnits=\"userSpaceOnUse\" x1=\"%{f3}\" y1=\"%{f3}\" x2=\"%{f3}\" y2=\"%{f3}\">",
                                     size.x / 2 - sine * half,
                                     size.y / 2 + cosine * half,
                                     size.x / 2 + sine * half,
                                     size.y / 2 - cosine * half)
            if .kind == "linear"
            {
                result += stop(0, first)
                result += stop(.border, first)
                result += stop(100, second)
            }
            else
            {
                result += stop(.border / 2, second)
                result += stop(50, first)
                result += stop(100 - .border / 2, second)
            }

            result += "</linearGradient></defs>"

        case "radial":
            let radius = Math.sqrt(size.x * size.x + size.y * size.y) / 2
            result = Format.toString("<defs><radialGradient id=\"paint\" gradientUnits=\"userSpaceOnUse\" cx=\"%{f3}\" cy=\"%{f3}\" r=\"%{f3}\">",
                                     size.x * .centerX / 100,
                                     size.y * .centerY / 100,
                                     radius)
            result += stop(0, second)
            result += stop(100 - .border, first)
            result += "</radialGradient></defs>"
        }

        return result
    }

    mtd const middle()->String
    {
        return mixedColor(scaledColor(.start.toString(), .startIntensity), scaledColor(.end.toString(), .endIntensity), 0.5)
    }
}

impl Gradient
{
    // HtmlView paints only linear gradients, so the square, rectangular, radial and ellipsoid forms
    // are stacked polygons from the outer start color to the inner end color, laid out as Impress
    // does: the square keeps its larger side, the rotation widens the extent, and the border keeps
    // the outer band of start color. `width` and `height` are the painted box in pixels.
    mtd const layers(width, height: f32)->String
    {
        var result: String
        let kind = .kind.toString()
        if .start.isEmpty() or
           .end.isEmpty() or
           width < 1 or
           height < 1 or
           (kind != "square" and kind != "rectangular" and kind != "radial" and kind != "ellipsoid")
        {
            return result
        }

        let outer   = scaledColor(.start.toString(), .startIntensity)
        let inner   = scaledColor(.end.toString(), .endIntensity)
        let radians = .angle * Math.ConstF32.Pi / 180
        let sine    = Math.sin(radians)
        let cosine  = Math.cos(radians)
        var sizeX   = width
        var sizeY   = height
        if kind == "square"
        {
            sizeX = Math.max(width, height)
            sizeY = sizeX
        }
        else if kind == "radial"
        {
            sizeX = Math.sqrt(width * width + height * height)
            sizeY = sizeX
        }
        else if kind == "ellipsoid"
        {
            sizeX = width * 1.4142
            sizeY = height * 1.4142
        }

        if kind == "square" or kind == "rectangular"
        {
            let across = Math.abs(cosine) * sizeX + Math.abs(sine) * sizeY
            let down   = Math.abs(cosine) * sizeY + Math.abs(sine) * sizeX
            sizeX = across
            sizeY = down
        }

        let keep    = 1 - .border / 100
        let halfX   = keep * sizeX / 2
        let halfY   = keep * sizeY / 2
        let centerX = width * .centerX / 100
        let centerY = height * .centerY / 100

        // The step count follows the largest channel change, as Impress's automatic steps do.
        let first  = catch StrConv.toU32(Format.toString("0x%", outer)) orelse 0
        let second = catch StrConv.toU32(Format.toString("0x%", inner)) orelse 0
        var change = 0_u32
        for shift in [16_u32, 8, 0]
        {
            let low  = (first >> shift) & 255
            let high = (second >> shift) & 255
            change = Math.max(change, low > high ? low - high : high - low)
        }

        let steps = Math.clamp(change, 1_u32, 32_u32)
        result += Format.toString("<div style=\"position:absolute;left:0;top:0;width:100%%;height:100%%;background-color:#%\"></div>", outer)
        let round = kind == "radial" or kind == "ellipsoid"
        for step in steps
        {
            let scale   = 1 - cast(f32, step) / cast(f32, steps)
            let color   = mixedColor(inner, outer, scale - 0.5 / cast(f32, steps))
            var points: Array!{Math.Vector2}
            let corners = round ? 40 : 4
            for corner in corners
            {
                var x, y: f32
                if round
                {
                    let turn = cast(f32, corner) * 2 * Math.ConstF32.Pi / 40
                    x = Math.cos(turn) * halfX * scale
                    y = Math.sin(turn) * halfY * scale
                }
                else
                {
                    x = (corner == 0 or corner == 3 ? -halfX : halfX) * scale
                    y = (corner < 2 ? -halfY : halfY) * scale
                }

                points.add(Math.Vector2{centerX + x * cosine + y * sine, centerY - x * sine + y * cosine})
            }

            result += layerHtml(color, points.toSlice(), width, height)
        }

        return result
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
        let distance = Odf.canvasPoints(token.attribute("distance") orelse "")
        result.distance = distance.valid ? cast(f32, distance.value * 4 / 3) : 0
        return result
    }

    // HtmlView has no repeating gradient, so each line of a set of parallels is a thin polygon cut to
    // the box. `solid` is the color behind the lines, or empty when the hatch is transparent.
    mtd const layers(solid: string, width, height: f32)->String
    {
        var result: String
        if .color.isEmpty() or .distance < 2 or width < 1 or height < 1
        {
            return result
        }

        var angles: [3] f32
        var count = 1
        angles[0] = .rotation
        switch .kind.toString()
        {
        case "single":
            break

        case "double":
            angles[1] = .rotation + 90
            count     = 2

        case "triple":
            angles[1] = .rotation + 90
            angles[2] = .rotation + 45
            count     = 3

        default:
            return result
        }

        if solid.count
        {
            result += Format.toString("<div style=\"position:absolute;left:0;top:0;width:100%%;height:100%%;background-color:#%\"></div>", solid)
        }

        let diagonal = Math.sqrt(width * width + height * height)
        for index in count
        {
            let radians = angles[index] * Math.ConstF32.Pi / 180
            let alongX  = Math.cos(radians)
            let alongY  = -Math.sin(radians)
            let acrossX = -alongY
            let acrossY = alongX

            // The lines run along `(alongX, alongY)`, spaced across the box by its projection.
            var low  = Swag.F32.Max
            var high = -Swag.F32.Max
            for corner in 4
            {
                let offset = (corner & 1 ? width : 0) * acrossX + (corner & 2 ? height : 0) * acrossY
                low  = Math.min(low, offset)
                high = Math.max(high, offset)
            }

            let first = cast(s64, Math.floor(low / .distance))
            let last  = cast(s64, Math.ceil(high / .distance))
            if (last - first) * cast(s64, count) > 600
            {
                return {}
            }

            // Each line is one thin quad cut to the box.
            for line in first to last
            {
                let across = cast(f32, line) * .distance
                let startX = across * acrossX - alongX * diagonal
                let startY = across * acrossY - alongY * diagonal
                let endX   = across * acrossX + alongX * diagonal
                let endY   = across * acrossY + alongY * diagonal
                let quad: [4] Math.Vector2 = [
                    Math.Vector2{startX - acrossX / 2, startY - acrossY / 2},
                    Math.Vector2{endX - acrossX / 2, endY - acrossY / 2},
                    Math.Vector2{endX + acrossX / 2, endY + acrossY / 2},
                    Math.Vector2{startX + acrossX / 2, startY + acrossY / 2}]
                result += layerHtml(.color.toString(), quad, width, height)
            }
        }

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
        var count = 1
        angles[0] = .rotation
        switch .kind.toString()
        {
        case "single":
            break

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
