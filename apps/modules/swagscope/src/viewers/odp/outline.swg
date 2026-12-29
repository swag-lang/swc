#global internal
#global namespace Viewers.Odp

using Core

// The work one outline may ask for, whatever its author wrote.
private const OutlinePointLimit = 8192_u64

// The farthest a point may lie from its box, in canvas pixels.
private const OutlineReach = 20_000.0_f64

// One run of contours that is filled and stroked together. A shaded part is lighter or darker than the
// fill of the shape, as the lid of a can is.
struct OutlinePart
{
    data:    String
    filled:  bool = true
    stroked: bool = true
    shade:   f32
}

// Where a stroke ends and which way it leaves the shape there.
struct OutlineEnd
{
    at:        Math.Vector2
    direction: Math.Vector2
    present:   bool
}

// The vector outline of a drawing object, in canvas pixels from the corner of its box.
struct Outline
{
    parts:       Array!{OutlinePart}
    evenOdd:     bool = true
    low:         Math.Vector2
    high:        Math.Vector2
    ends:        [2] OutlineEnd
    open:        bool     // A contour is left open, so that nothing is filled.
    textArea:    Math.Rectangle
    hasTextArea: bool
}

// How an outline is painted. The fill can be a gradient, given as SVG definitions that name `paint`.
struct OutlinePaint
{
    fill:      String
    fillAlpha: f32 = 1
    gradient:  String
}

// Writes contours given in the coordinates of their author as SVG path data in canvas pixels.
struct OutlinePen
{
    data:     String
    scale:    [2] f64 = [1, 1]
    origin:   [2] f64
    shift:    [2] f64
    stretch:  [2] f64 = [Swag.F64.NaN, Swag.F64.NaN]     // The coordinate beyond which a stretched shape moves by `extra`.
    extra:    [2] f64
    mirror:   [2] bool
    size:     [2] f64
    skew:     [4] f64 = [1, 0, 0, 1]     // What a turn leaves of the transform of the object, about the center of its box.
    grown:    [2] f64
    skewed:   bool
    at:       [2] f64
    start:    [2] f64
    low:      Math.Vector2
    high:     Math.Vector2
    first:    OutlineEnd
    last:     OutlineEnd
    points:   u64
    segments: u64
    contours: u64
    drawn:    bool     // The open contour has a segment.
    leftOpen: bool
}

// The end of a stroke at `at` that goes on to `toward`, or nothing when the two points are the same.
private func strokeEnd(at, toward: Math.Vector2)->OutlineEnd
{
    let x      = at.x - toward.x
    let y      = at.y - toward.y
    let length = Math.sqrt(x * x + y * y)
    return length < 0.0001 ? OutlineEnd{} : OutlineEnd{at, {x / length, y / length}, true}
}

impl OutlinePen
{
    // One authored coordinate on its way to the canvas.
    mtd const along(value: f64, axis: u64)->f64
    {
        var result = (value - .origin[axis]) * .scale[axis] + .shift[axis]
        if Math.isFinite(.stretch[axis]) and value > .stretch[axis]
        {
            result += .extra[axis]
        }

        return .mirror[axis] ? .size[axis] - result : result
    }

    mtd const place(x, y: f64)->[2] f64
    {
        var result: [2] f64
        result[0] = .along(x, 0)
        result[1] = .along(y, 1)
        if .skewed
        {
            let across = result[0] - .size[0] / 2
            let down   = result[1] - .size[1] / 2
            result[0] = .skew[0] * across + .skew[1] * down + .grown[0] / 2
            result[1] = .skew[2] * across + .skew[3] * down + .grown[1] / 2
        }

        return result
    }

    mtd add(x, y: f64)->Math.Vector2 fail
    {
        let point = .place(x, y)
        .points += 1
        if .points > OutlinePointLimit or
           not Math.isFinite(point[0]) or
           not Math.isFinite(point[1]) or
           Math.abs(point[0]) > OutlineReach or
           Math.abs(point[1]) > OutlineReach
        {
            fail Errors.InvalidFormatError{}
        }

        let result = Math.Vector2{cast(f32, point[0]), cast(f32, point[1])}
        if .points == 1
        {
            .low  = result
            .high = result
        }

        .low.x  = Math.min(.low.x, result.x)
        .low.y  = Math.min(.low.y, result.y)
        .high.x = Math.max(.high.x, result.x)
        .high.y = Math.max(.high.y, result.y)
        .data   += Format.toString(" %{f3} %{f3}", result.x, result.y)
        return result
    }

    // Keeps the first point of the stroke and the way it leaves the shape there.
    mtd leave(from, toward: Math.Vector2)
    {
        if not .first.present
        {
            .first = strokeEnd(from, toward)
        }
    }

    // Keeps the last point of the stroke, which every segment moves.
    mtd arrive(from, target: Math.Vector2)
    {
        let end = strokeEnd(target, from)
        if end.present
        {
            .last = end
        }
    }

    mtd const point()->Math.Vector2
    {
        let point = .place(.at[0], .at[1])
        return {cast(f32, point[0]), cast(f32, point[1])}
    }

    mtd segment() fail
    {
        if not .contours
        {
            fail Errors.InvalidFormatError{}
        }

        .drawn    = true
        .segments += 1
    }
}

impl OutlinePen
{
    // Maps an authored box onto the object's own size.
    mtd fit(x, y, width, height: f64, size: Math.Vector2)
    {
        .size[0]   = size.x
        .size[1]   = size.y
        .origin[0] = x
        .origin[1] = y
        .scale[0]  = width > 0 ? .size[0] / width : 0.0_f64
        .scale[1]  = height > 0 ? .size[1] / height : 0.0_f64
    }

    mtd moveTo(x, y: f64) fail
    {
        .leftOpen = .leftOpen or .drawn
        .drawn    = false
        .contours += 1
        .data     += "M"
        discard try .add(x, y)
        .at[0]    = x
        .at[1]    = y
        .start[0] = x
        .start[1] = y
    }

    mtd lineTo(x, y: f64) fail
    {
        try .segment()
        let from = .point()
        .data += "L"
        let target = try .add(x, y)
        .leave(from, target)
        .arrive(from, target)
        .at[0] = x
        .at[1] = y
    }

    mtd cubicTo(x1, y1, x2, y2, x, y: f64) fail
    {
        try .segment()
        let from = .point()
        .data += "C"
        let first  = try .add(x1, y1)
        let second = try .add(x2, y2)
        let target = try .add(x, y)

        // A control point on its own end says nothing of the direction there.
        .leave(from, first != from ? first : second != from ? second : target)
        .arrive(second != target ? second : first != target ? first : from, target)
        .at[0] = x
        .at[1] = y
    }

    mtd quadTo(x1, y1, x, y: f64) fail
    {
        let fromX = .at[0]
        let fromY = .at[1]
        try .cubicTo(fromX + (x1 - fromX) * 2 / 3, fromY + (y1 - fromY) * 2 / 3, x + (x1 - x) * 2 / 3, y + (y1 - y) * 2 / 3, x, y)
    }

    mtd close()
    {
        if .drawn
        {
            .data += "Z "
        }

        .drawn = false
        .at    = .start
    }

    // Draws the part of an ellipse from `start` through `sweep`, in radians that grow clockwise. The part begins a
    // contour of its own, or is joined to the current one by a line.
    mtd ellipse(centerX, centerY, radiusX, radiusY, start, sweep: f64, joined: bool) fail
    {
        let beginX = centerX + radiusX * Math.cos(start)
        let beginY = centerY + radiusY * Math.sin(start)
        if not joined or not .contours
        {
            try .moveTo(beginX, beginY)
        }
        else if Math.abs(beginX - .at[0]) > 0.001 or Math.abs(beginY - .at[1]) > 0.001
        {
            try .lineTo(beginX, beginY)
        }

        let turn  = Math.clamp(sweep, -Math.ConstF64.TwoPi, Math.ConstF64.TwoPi)
        let count = cast(u32, Math.max(Math.ceil(Math.abs(turn) / (Math.ConstF64.Pi / 2) - 0.0001), 1))
        let step  = turn / cast(f64, count)
        let reach = 4.0_f64 / 3 * Math.tan(step / 4)
        for index in count
        {
            let from   = start + step * cast(f64, index)
            let target = from + step
            try .cubicTo(centerX + radiusX * (Math.cos(from) - reach * Math.sin(from)),
                         centerY + radiusY * (Math.sin(from) + reach * Math.cos(from)),
                         centerX + radiusX * (Math.cos(target) + reach * Math.sin(target)),
                         centerY + radiusY * (Math.sin(target) - reach * Math.cos(target)),
                         centerX + radiusX * Math.cos(target),
                         centerY + radiusY * Math.sin(target))
        }
    }

    // The elliptical arc of SVG path data, through its center.
    private mtd arcTo(radiusX, radiusY, rotation: f64, large, clockwise: bool, x, y: f64) fail
    {
        let fromX = .at[0]
        let fromY = .at[1]
        var rx    = Math.abs(radiusX)
        var ry    = Math.abs(radiusY)
        if rx < 1e-9 or ry < 1e-9 or (fromX == x and fromY == y)
        {
            try .lineTo(x, y)
            return
        }

        let turn   = rotation * Math.ConstF64.Pi / 180
        let cosine = Math.cos(turn)
        let sine   = Math.sin(turn)
        let halfX  = (cosine * (fromX - x) + sine * (fromY - y)) / 2
        let halfY  = (cosine * (fromY - y) - sine * (fromX - x)) / 2
        let excess = halfX * halfX / (rx * rx) + halfY * halfY / (ry * ry)
        if excess > 1
        {
            rx *= Math.sqrt(excess)
            ry *= Math.sqrt(excess)
        }

        let square = rx * rx * halfY * halfY + ry * ry * halfX * halfX
        var factor = square > 0 ? Math.sqrt(Math.max((rx * rx * ry * ry - square) / square, 0.0_f64)) : 0.0_f64
        factor = large == clockwise ? -factor : factor
        let localX  = factor * rx * halfY / ry
        let localY  = -factor * ry * halfX / rx
        let centerX = cosine * localX - sine * localY + (fromX + x) / 2
        let centerY = sine * localX + cosine * localY + (fromY + y) / 2
        let begin   = Math.atan2((halfY - localY) / ry, (halfX - localX) / rx)
        var sweep   = Math.atan2((-halfY - localY) / ry, (-halfX - localX) / rx) - begin
        if clockwise and sweep < 0
        {
            sweep += Math.ConstF64.TwoPi
        }
        else if not clockwise and sweep > 0
        {
            sweep -= Math.ConstF64.TwoPi
        }

        let count = cast(u32, Math.max(Math.ceil(Math.abs(sweep) / (Math.ConstF64.Pi / 2) - 0.0001), 1))
        let step  = sweep / cast(f64, count)
        let reach = 4.0_f64 / 3 * Math.tan(step / 4)
        for index in count
        {
            let from   = begin + step * cast(f64, index)
            let target = from + step
            let ax     = rx * (Math.cos(from) - reach * Math.sin(from))
            let ay     = ry * (Math.sin(from) + reach * Math.cos(from))
            let bx     = rx * (Math.cos(target) + reach * Math.sin(target))
            let by     = ry * (Math.sin(target) - reach * Math.cos(target))
            let cx     = rx * Math.cos(target)
            let cy     = ry * Math.sin(target)
            let last   = index + 1 == count
            try .cubicTo(centerX + cosine * ax - sine * ay,
                         centerY + sine * ax + cosine * ay,
                         centerX + cosine * bx - sine * by,
                         centerY + sine * bx + cosine * by,
                         last ? x : centerX + cosine * cx - sine * cy,
                         last ? y : centerY + sine * cx + cosine * cy)
        }
    }

    // Draws SVG path data. The data that reaches the picture is written anew from the numbers read here.
    mtd path(commands: string) fail
    {
        if not commands.count or commands.count > 64 * 1024
        {
            fail Errors.InvalidFormatError{}
        }

        var read     = DrawPathReader{source: commands}
        var command  = 0_u8
        var previous = 0_u8
        var control: [2] f64
        read.skipSeparators()
        while read.offset < commands.count
        {
            let letter = commands[read.offset]
            if Latin1.isLetter(letter)
            {
                command     = letter
                read.offset += 1
            }
            else if command == 'M'_u8 or command == 'm'_u8
            {
                command = command == 'M'_u8 ? 'L'_u8 : 'l'_u8
            }
            else if not command or command == 'Z'_u8 or command == 'z'_u8
            {
                fail Errors.InvalidFormatError{}
            }

            let relative = command >= 'a'_u8
            let kind     = relative ? command - 32_u8 : command
            let baseX    = relative ? .at[0] : 0.0_f64
            let baseY    = relative ? .at[1] : 0.0_f64
            switch kind
            {
            case 'M':
                let x = baseX + (try read.number())
                let y = baseY + (try read.number())
                try .moveTo(x, y)

            case 'L':
                let x = baseX + (try read.number())
                let y = baseY + (try read.number())
                try .lineTo(x, y)

            case 'H':
                let x = baseX + (try read.number())
                try .lineTo(x, .at[1])

            case 'V':
                let y = baseY + (try read.number())
                try .lineTo(.at[0], y)

            case 'C', 'S':
                var x1 = .at[0]
                var y1 = .at[1]
                if kind == 'C'_u8
                {
                    x1 = baseX + (try read.number())
                    y1 = baseY + (try read.number())
                }
                else if previous == 'C'_u8 or previous == 'S'_u8
                {
                    x1 = 2 * .at[0] - control[0]
                    y1 = 2 * .at[1] - control[1]
                }

                let x2 = baseX + (try read.number())
                let y2 = baseY + (try read.number())
                let x  = baseX + (try read.number())
                let y  = baseY + (try read.number())
                try .cubicTo(x1, y1, x2, y2, x, y)
                control[0] = x2
                control[1] = y2

            case 'Q', 'T':
                var x1 = .at[0]
                var y1 = .at[1]
                if kind == 'Q'_u8
                {
                    x1 = baseX + (try read.number())
                    y1 = baseY + (try read.number())
                }
                else if previous == 'Q'_u8 or previous == 'T'_u8
                {
                    x1 = 2 * .at[0] - control[0]
                    y1 = 2 * .at[1] - control[1]
                }

                let x = baseX + (try read.number())
                let y = baseY + (try read.number())
                try .quadTo(x1, y1, x, y)
                control[0] = x1
                control[1] = y1

            case 'A':
                let rx        = try read.number()
                let ry        = try read.number()
                let turn      = try read.number()
                let large     = try read.flag()
                let clockwise = try read.flag()
                let x         = baseX + (try read.number())
                let y         = baseY + (try read.number())
                try .arcTo(rx, ry, turn, large, clockwise, x, y)

            case 'Z':
                .close()

            default:
                fail Errors.InvalidFormatError{}
            }

            previous = kind
            read.skipSeparators()
        }
    }

    // Draws straight sides through `x,y` pairs separated by spaces.
    mtd polygon(points: string, closed: bool) fail
    {
        if not points.count or points.count > 64 * 1024
        {
            fail Errors.InvalidFormatError{}
        }

        var read = DrawPathReader{source: points}
        read.skipSeparators()
        while read.offset < points.count
        {
            let x = try read.number()
            let y = try read.number()
            if .contours
            {
                try .lineTo(x, y)
            }
            else
            {
                try .moveTo(x, y)
            }

            read.skipSeparators()
        }

        if closed
        {
            .close()
        }
    }

    // Moves the contours drawn so far to a part of the outline.
    mtd finishPart(outline: *Outline, filled = true, stroked = true, shade = 0.0_f32)
        where ends outline.parts
    {
        outline.open = outline.open or .leftOpen or .drawn
        if .segments and (filled or stroked)
        {
            outline.parts.add(OutlinePart{data: .data, filled: filled, stroked: stroked, shade: shade})
        }

        .data.clear()
        .segments = 0
        .contours = 0
        .drawn    = false
        .leftOpen = false
    }

    mtd const finish(outline: *Outline) fail
    {
        if outline.parts.isEmpty()
        {
            fail Errors.InvalidFormatError{}
        }

        outline.low     = .low
        outline.high    = .high
        outline.ends[0] = .first
        outline.ends[1] = .last
    }
}

// Reads the four numbers of a view box. Both sizes can be 0 for a straight line.
func drawViewBox(source: string)->struct {x: f64, y: f64, width: f64, height: f64} fail
{
    if source.count > 256
    {
        fail Errors.InvalidFormatError{}
    }

    var box = DrawPathReader{source: source}
    let x   = try box.number()
    let y   = try box.number()
    let w   = try box.number()
    let h   = try box.number()
    box.skipSeparators()
    if w < 0 or h < 0 or (w == 0 and h == 0) or box.offset != source.count
    {
        fail Errors.InvalidFormatError{}
    }

    return {x, y, w, h}
}

// Lightens or darkens a color the way Draw shades the sides of a solid.
private func shadedColor(color: string, shade: f32)->String
{
    if not shade
    {
        return String.from(color)
    }

    var channels: [3] f32
    var value = 0.0_f32
    for index in 3
    {
        channels[index] = cast(f32, catch StrConv.toU32(Format.toString("0x%", color[index * 2 until index * 2 + 2])) orelse 0) / 255
        value = Math.max(value, channels[index])
    }

    var result: #returntype
    for channel in channels
    {
        var shaded = channel * (1 + shade)
        if shade > 0
        {
            // The brightness goes up and the saturation goes down by the same share.
            let bright = value * (1 - shade) + shade
            shaded = value > 0 ? bright * (1 - (value - channel) / value * (1 - shade)) : bright
        }

        result += Format.toString("%{X02}", cast(u32, Math.clamp(Math.round(shaded * 255), 0, 255)))
    }

    return result
}

// Splits a contour that comes back to one of its points there, and drops what is too thin to show.
private func splitContour(points: [..] const Math.Vector2)->Array!{Array!{Math.Vector2}}
{
    func keep(result: *Array!{Array!{Math.Vector2}}, loop: [..] const Math.Vector2)
    {
        var area = 0.0_f32
        for point, index in loop
        {
            let next = loop[index + 1 < loop.count ? index + 1 : 0]
            area += point.x * next.y - next.x * point.y
        }

        if loop.count > 2 and Math.abs(area) > 0.1
        {
            var kept: Array!{Math.Vector2}
            kept.reserve(loop.count)
            for point in loop
            {
                kept.add(point)
            }

            result.add(#move kept)
        }
    }

    const Same = 0.02_f32
    var result: #returntype
    var open:   Array!{Math.Vector2}
    for point in points
    {
        for back in open.count
        {
            let at = open.count - 1 - back
            if Math.abs(open[at].x - point.x) < Same and Math.abs(open[at].y - point.y) < Same
            {
                keep(ref result, open[at until open.count])
                open.resize(at)
                break
            }
        }

        open.add(point)
    }

    keep(ref result, open.toSlice())
    return result
}

// Splits contours that cross themselves or each other into regions that a filler can take one at a time. Contours that
// need no such care come back as they are.
private func fillRegions(data: string, evenOdd: bool)->Array!{String}
{
    var result: #returntype
    var reader = DrawPathReader{source: data}
    var list:   Pixel.LinePathList
    var path:   maybe *Pixel.LinePath = null
    for
    {
        reader.skipSeparators()
        if reader.offset >= data.count
        {
            break
        }

        let command = data[reader.offset]
        reader.offset += 1
        if command == 'Z'
        {
            continue
        }

        var values: [6] f32
        for index in command == 'C' ? 6_u64 : 2_u64
        {
            values[index] = cast(f32, catch reader.number() orelse 0)
        }

        if command == 'M'
        {
            let next = list.newPath()
            next.start(values[0], values[1])
            path = next
        }
        else if path
        {
            if command == 'C'
            {
                path.bezierTo(values[4], values[5], values[0], values[1], values[2], values[3])
            }
            else
            {
                path.lineTo(values[0], values[1])
            }
        }
    }

    for index in list.count()
    {
        let contour = list.atMutable(index)
        contour.close()
        contour.flatten(.High, 4)
    }

    if not list.count() or (list.count() == 1 and list.atMutable(0).flattenedPolygon(.High).isSimple)
    {
        result.add(String.from(data))
        return result
    }

    // An outer contour comes back clockwise, and its holes follow it the other way around.
    list.clean(evenOdd ? .EvenOdd : .NonZero)
    for index in list.count()
    {
        let contour = list.atMutable(index)

        // The solver leaves polygons, which another quality would flatten again.
        let polygon = contour.flattenedPolygon()
        let outer   = polygon.isClockwise or result.isEmpty()
        var regions = splitContour(polygon.points.toSlice())
        for ref points in regions
        {
            if outer
            {
                result.add(String{})
            }
            else
            {
                // A hole that touches its outer contour would leave a region without an inside there.
                const Gap = 0.05_f32
                let middle = (polygon.minBounds + polygon.maxBounds) * 0.5
                for at in points.count
                {
                    let away     = middle - points[at]
                    let distance = away.length()
                    points[at] += distance > Gap ? away * (Gap / distance) : Math.Vector2{}
                }
            }

            let region = ref result[result.count - 1]
            for point, index in points
            {
                region.append(index ? "L" : "M")
                region.append(Format.toString("%{f3} %{f3} ", point.x, point.y))
            }

            region.append("Z ")
        }
    }

    return result
}

impl Outline
{
    mtd const overflow(size: Math.Vector2)->f32 => Math.max(Math.max(-.low.x, -.low.y), Math.max(.high.x - size.x, .high.y - size.y))

    // Returns an `<img>` of the outline that covers `size` and a padding on every side. No document markup reaches the
    // SVG: the numbers and colors in it were all read and written anew.
    mtd const image(look: *const StrokeLook, paint: *const OutlinePaint, size: Math.Vector2, description: string, layered = false)->struct {html: String, padding: f32}
    {
        var result: #returntype
        let stroked = not look.color.isEmpty()
        let filled  = not .open and (not paint.fill.isEmpty() or not paint.gradient.isEmpty())
        let over    = Math.max(.overflow(size), 0)
        if stroked
        {
            result.padding = .open ? look.padding() : 2 * look.width
        }

        // A point just beyond the box comes from the rounding of its author and fits in the padding.
        if over > 0.5 or not stroked
        {
            result.padding += over
        }

        var fills:   String
        var strokes: String
        for ref part in .parts
        {
            if filled and part.filled
            {
                let plain = paint.gradient.isEmpty()
                let color = plain ? Format.toString("#%", shadedColor(paint.fill.toString(), part.shade)) : String.from("url(#paint)")
                for ref region in fillRegions(part.data.toString(), .evenOdd)
                {
                    fills += Format.toString("<path d=\"%\" fill=\"%\" fill-rule=\"evenodd\"/>", region, color)
                    if part.shade and not plain
                    {
                        fills += Format.toString("<path d=\"%\" fill=\"%\" fill-opacity=\"%{f3}\" fill-rule=\"evenodd\"/>",
                                                 region,
                                                 part.shade > 0 ? "#ffffff" : "#000000",
                                                 Math.abs(part.shade))
                    }
                }
            }

            if stroked and part.stroked
            {
                strokes += Format.toString("<path d=\"%\" %/>", part.data, look.attributes())
            }
        }

        if stroked and .open
        {
            for end in 2 where look.ends[end].present and .ends[end].present
            {
                strokes += look.ends[end].marker.svg(.ends[end].at, .ends[end].direction, look.ends[end].width, look.ends[end].centered, look.color.toString())
            }
        }

        let width  = size.x + 2 * result.padding
        let height = size.y + 2 * result.padding
        if width <= 0 or height <= 0 or (fills.isEmpty() and strokes.isEmpty())
        {
            result.padding = 0
            return result
        }

        var svg: String = Format.toString("<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 %{f4} %{f4}\">%<g transform=\"translate(%{f4} %{f4})\">",
                                          width,
                                          height,
                                          paint.gradient,
                                          result.padding,
                                          result.padding)
        svg += Format.toString("<g opacity=\"%{f4}\">%</g><g opacity=\"%{f4}\">%</g></g></svg>", paint.fillAlpha, fills, look.alpha, strokes)
        if layered
        {
            result.html = Format.toString("<img style=\"position:absolute;left:%{f4}%%;top:%{f4}%%;width:%{f4}%%;height:%{f4}%%;max-width:none\" alt=\"",
                                          -result.padding / size.x * 100,
                                          -result.padding / size.y * 100,
                                          width / size.x * 100,
                                          height / size.y * 100)
        }
        else
        {
            result.html = "<img style=\"display:block;max-width:100%;height:auto\" alt=\""
        }

        Package.appendHtmlEscaped(ref result.html, description)
        result.html += "\" src=\"data:image/svg+xml;base64,"
        result.html += Base64.encode(cast([..] const u8, svg.toString()))
        result.html += "\">"
        return result
    }
}
