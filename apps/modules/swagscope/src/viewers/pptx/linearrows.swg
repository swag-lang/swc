#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Pptx

using Core

// The mark at one end of a line. The sizes are multiples of the line width.
struct SlideArrow
{
    kind:   string = ""     // `triangle`, `stealth`, `diamond`, `oval` or `arrow`, or empty for a plain end.
    length: f32    = 3
    width:  f32    = 3
}

// Reads a `headEnd` or `tailEnd` element.
func readLineArrow(token: *const Package.Token)->SlideArrow
{
    func multiple(size: string)->f32 => size == "sm" ? 2.0_f32 : size == "lg" ? 5.0 : 3.0
    var result: #returntype
    for kind in ["triangle", "stealth", "diamond", "oval", "arrow"] where token.attribute("type") == kind
    {
        result.kind = kind
    }

    result.length = multiple(token.attribute("len") orelse "med")
    result.width  = multiple(token.attribute("w") orelse "med")
    if result.kind == "arrow"
    {
        // An open head is drawn half a line wider and longer than a filled one.
        result.length += 0.5
        result.width  += 0.5
    }

    return result
}

impl SlideArrow
{
    // Heads stop shrinking with lines thinner than two points.
    func scale(lineWidth: f32)->f32 => Math.max(lineWidth, 2.6457)

    // How far the mark reaches from the line's end or axis, whichever is larger.
    mtd const reach(lineWidth: f32)->f32 => .kind.count ? Math.max(.length, .width) * scale(lineWidth) : 0

    // How much of the line the mark hides, so that a wide stroke does not show beside the tip.
    mtd const trim(lineWidth: f32)->f32
    {
        if not .kind.count or .kind == "oval" or .kind == "diamond"
        {
            return 0
        }

        return Math.min(.length * lineWidth / .width, .length * scale(lineWidth) * 0.36)
    }

    // The outline of the mark at `at`, for a line that arrives there from `from`.
    mtd const outline(at, from: Math.Vector2, lineWidth: f32)->Array!{Math.Vector2}
    {
        const Triangle: [?] Math.Vector2 = [{0, 0}, {0.5, 1}, {-0.5, 1}]
        const Stealth:  [?] Math.Vector2 = [{0, 0}, {0.5, 1}, {0, 0.6}, {-0.5, 1}]
        const Diamond:  [?] Math.Vector2 = [{0, -0.5}, {0.5, 0}, {0, 0.5}, {-0.5, 0}]
        const Open:     [?] Math.Vector2 = [{0, 0}, {0.5, 0.91}, {0.35, 1}, {0, 0.36}, {-0.35, 1}, {-0.5, 0.91}]

        var result: #returntype
        var points: Array!{Math.Vector2}     // Across the line, then back along it.
        switch .kind
        {
        case "triangle":
            points = Triangle

        case "stealth":
            points = Stealth

        case "diamond":
            points = Diamond

        case "arrow":
            points = Open

        case "oval":
            for step in 24
            {
                let angle = cast(f32, step) * Math.ConstF32.Pi / 12
                points.add(Math.Vector2{Math.cos(angle) / 2, Math.sin(angle) / 2})
            }

        default:
            return result
        }

        let deltaX = at.x - from.x
        let deltaY = at.y - from.y
        let span   = Math.sqrt(deltaX * deltaX + deltaY * deltaY)
        if span <= 0
        {
            return result
        }

        let unit   = Math.Vector2{deltaX / span, deltaY / span}
        let across = .width * scale(lineWidth)
        let along  = .length * scale(lineWidth)
        for point in points
        {
            result.add(Math.Vector2{at.x - unit.x * point.y * along - unit.y * point.x * across,
                                    at.y - unit.y * point.y * along + unit.x * point.x * across})
        }

        return result
    }
}

// Shortens a polyline by `distance` at its last point, or at its first when `tail` is false.
func trimPolyline(path: [..] const Math.Vector2, distance: f32, tail: bool)->Array!{Math.Vector2}
{
    var result: #returntype
    result.add(path)
    var left = distance
    while left > 0 and result.count >= 2
    {
        let last = tail ? result.count - 1 : 0_u64
        let next = tail ? result.count - 2 : 1_u64
        let at   = result[last]
        let from = result[next]
        let dx   = from.x - at.x
        let dy   = from.y - at.y
        let span = Math.sqrt(dx * dx + dy * dy)
        if span > left
        {
            result[last] = Math.Vector2{at.x + dx * left / span, at.y + dy * left / span}
            return result
        }

        if result.count == 2
        {
            return result
        }

        left -= span
        result.removeAt(last)
    }

    return result
}
