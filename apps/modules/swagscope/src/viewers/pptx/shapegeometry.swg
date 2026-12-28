#global internal
#global namespace Viewers.Pptx

using Core

// One line per DrawingML preset: name, default adjustments, guide formulas, text rectangle and paths.
// `@name operations` derives a preset from another one by a flip or a transposition, and `~` marks a
// stand-in that does not follow the preset's authored outline.
private const PresetShapes = #include("presets/shapes.txt")

private const DegreeUnits      = 60_000.0_f64
private const EmuPerPixel      = 9525.0_f64
private const GuideLimit       = 1024_u64
private const PathCommandLimit = 8192_u64

// An authored adjustment of a preset, such as `adj1` = 25000.
struct GeometryAdjustment
{
    name:  String
    value: f64
}

enum GeometryFill
{
    Normal
    Lighten
    LightenLess
    Darken
    DarkenLess
    None
}

enum GeometryCommandKind: u8
{
    Move
    Line
    Cubic
    Close
}

// One step of a path. A line uses the last point only; arcs and quadratic curves are stored as cubics.
struct GeometryCommand
{
    kind:   GeometryCommandKind
    first:  Math.Vector2
    second: Math.Vector2
    target: Math.Vector2
}

// One sub-drawing of a shape with its own fill shade and stroke setting, in pixels from the shape's corner.
struct GeometryPath
{
    commands: Array!{GeometryCommand}
    fill:     GeometryFill
    stroked:  bool = true
}

// The paths of a preset or custom shape, evaluated for one size.
struct ShapeGeometry
{
    paths:       Array!{GeometryPath}
    textArea:    Math.Rectangle     // Where the text box lies, in pixels from the shape's corner.
    hasTextArea: bool
    approximate: bool     // The outline stands in for one the viewer does not know exactly.
}

impl GeometryPath
{
    // The path as SVG data, shifted by `offset`.
    mtd const svgData(offset: Math.Vector2)->String
    {
        var result: #returntype
        for ref command in .commands
        {
            let x = command.target.x + offset.x
            let y = command.target.y + offset.y
            switch command.kind
            {
            case .Move:  result += Format.toString("M%{f2} %{f2}", x, y)
            case .Line:  result += Format.toString("L%{f2} %{f2}", x, y)
            case .Close: result += "Z"

            case .Cubic: result += Format.toString("C%{f2} %{f2} %{f2} %{f2} %{f2} %{f2}",
                                                   command.first.x + offset.x,
                                                   command.first.y + offset.y,
                                                   command.second.x + offset.x,
                                                   command.second.y + offset.y,
                                                   x,
                                                   y)
            }
        }

        return result
    }

    // The path's points with every curve cut into short segments, for a path without gaps.
    mtd const polyline()->Array!{Math.Vector2}
    {
        const Steps = 24
        var result: #returntype
        for ref command in .commands where command.kind != .Close
        {
            if command.kind != .Cubic or result.isEmpty()
            {
                result.add(command.target)
                continue
            }

            let from = result.back()
            for step in 1 to Steps
            {
                let t = cast(f32, step) / Steps
                let u = 1 - t
                result.add(Math.Vector2{u * u * u * from.x + 3 * u * u * t * command.first.x + 3 * u * t * t * command.second.x + t * t * t * command.target.x,
                                        u * u * u * from.y + 3 * u * u * t * command.first.y + 3 * u * t * t * command.second.y + t * t * t * command.target.y})
            }
        }

        return result
    }

    // An open path can carry arrowheads. Returns its end point and the point it is approached from.
    mtd const strokeEnd(tail: bool)->struct {at: Math.Vector2, from: Math.Vector2, open: bool}
    {
        for ref command, index in .commands where command.kind == .Close or (command.kind == .Move and index > 0)
        {
            return {{}, {}, false}
        }

        let points = .polyline()
        if points.count < 2
        {
            return {{}, {}, false}
        }

        let step  = tail ? -1_s64 : 1_s64
        let start = tail ? cast(s64, points.count) - 1 : 0_s64
        var index = start + step
        while index >= 0 and index < cast(s64, points.count)
        {
            let at   = points[start]
            let from = points[index]
            if Math.abs(at.x - from.x) + Math.abs(at.y - from.y) > 0.05
            {
                return {at, from, true}
            }

            index += step
        }

        return {{}, {}, false}
    }
}

impl ShapeGeometry
{
    // The extent of every point, control points included.
    mtd const extent()->Math.Rectangle
    {
        var low  = Math.Vector2{Swag.F32.Max, Swag.F32.Max}
        var high = Math.Vector2{-Swag.F32.Max, -Swag.F32.Max}
        for ref path in .paths
        {
            for ref command in path.commands where command.kind != .Close
            {
                for point in [command.first, command.second, command.target]
                {
                    low.x  = Math.min(low.x, point.x)
                    low.y  = Math.min(low.y, point.y)
                    high.x = Math.max(high.x, point.x)
                    high.y = Math.max(high.y, point.y)
                }
            }
        }

        return low.x > high.x ? {} : Math.Rectangle{low.x, low.y, high.x - low.x, high.y - low.y}
    }

    // Reflects every path and the text area inside a box of this size.
    mtd flip(width, height: f32, horizontal: bool)
    {
        func mirror(point: *Math.Vector2, width, height: f32, horizontal: bool)
        {
            if horizontal
            {
                point.x = width - point.x
            }
            else
            {
                point.y = height - point.y
            }
        }

        for ref path in .paths
        {
            for ref command in path.commands
            {
                mirror(ref command.first, width, height, horizontal)
                mirror(ref command.second, width, height, horizontal)
                mirror(ref command.target, width, height, horizontal)
            }
        }

        if horizontal
        {
            .textArea.x = width - .textArea.right()
        }
        else
        {
            .textArea.y = height - .textArea.bottom()
        }
    }

    private mtd transpose()
    {
        for ref path in .paths
        {
            for ref command in path.commands
            {
                command.first  = {command.first.y, command.first.x}
                command.second = {command.second.y, command.second.x}
                command.target = {command.target.y, command.target.x}
            }
        }

        .textArea = {.textArea.y, .textArea.x, .textArea.height, .textArea.width}
    }
}

// Evaluates DrawingML guides and paths. Coordinates are EMU until a path is stored.
private struct GeometryEvaluator
{
    guides:   HashTable!{string, f64}
    damaged:  bool
    commands: u64
}

private impl GeometryEvaluator
{
    mtd start(width, height: f64)
    {
        let w  = Math.max(width, 1.0)
        let h  = Math.max(height, 1.0)
        let ss = Math.min(w, h)
        .guides.add("l", 0)
        .guides.add("t", 0)
        .guides.add("r", w)
        .guides.add("b", h)
        .guides.add("w", w)
        .guides.add("h", h)
        .guides.add("hc", w / 2)
        .guides.add("vc", h / 2)
        .guides.add("ss", ss)
        .guides.add("ls", Math.max(w, h))
        for part, index in [2.0_f64, 3, 4, 5, 6, 8, 10, 12, 32]
        {
            const WidthNames  = ["wd2", "wd3", "wd4", "wd5", "wd6", "wd8", "wd10", "wd12", "wd32"]
            const HeightNames = ["hd2", "hd3", "hd4", "hd5", "hd6", "hd8", "hd10", "hd12", "hd32"]
            const ShortNames  = ["ssd2", "ssd3", "ssd4", "ssd5", "ssd6", "ssd8", "ssd10", "ssd12", "ssd32"]
            .guides.add(WidthNames[index], w / part)
            .guides.add(HeightNames[index], h / part)
            .guides.add(ShortNames[index], ss / part)
        }

        .guides.add("ssd16", ss / 16)
        .guides.add("cd2", 10_800_000)
        .guides.add("cd4", 5_400_000)
        .guides.add("cd8", 2_700_000)
        .guides.add("3cd4", 16_200_000)
        .guides.add("3cd8", 8_100_000)
        .guides.add("5cd8", 13_500_000)
        .guides.add("7cd8", 18_900_000)
    }

    // The value of a guide name or a literal number.
    mtd value(name: string)->f64
    {
        if let entry = .guides.tryFind(name)
        {
            return entry.value
        }

        let number = catch StrConv.toF64(name)
        {
            .damaged = true
            return 0
        }

        return number
    }

    mtd define(name, formula: string)
    {
        let words = Tokenize.split(formula, ' '_u8)
        if words.isEmpty() or words.count > 4 or .guides.count >= GuideLimit
        {
            .damaged = true
            return
        }

        let x = words.count > 1 ? .value(words[1]) : 0.0_f64
        let y = words.count > 2 ? .value(words[2]) : 0.0_f64
        let z = words.count > 3 ? .value(words[3]) : 0.0_f64

        func radians(units: f64)->f64        => units / DegreeUnits * Math.ConstF64.Pi / 180
        func ratio(value, divisor: f64)->f64 => divisor == 0 ? 0.0 : value / divisor

        var result = 0.0_f64
        switch words[0]
        {
        case "val":  result = x
        case "*/":   result = ratio(x * y, z)
        case "+-":   result = x + y - z
        case "+/":   result = ratio(x + y, z)
        case "?:":   result = x > 0 ? y : z
        case "abs":  result = Math.abs(x)
        case "max":  result = Math.max(x, y)
        case "min":  result = Math.min(x, y)
        case "pin":  result = y < x ? x : (y > z ? z : y)
        case "sqrt": result = Math.sqrt(Math.max(x, 0.0))
        case "mod":  result = Math.sqrt(x * x + y * y + z * z)
        case "sin":  result = x * Math.sin(radians(y))
        case "cos":  result = x * Math.cos(radians(y))
        case "tan":  result = x * Math.tan(radians(y))
        case "at2":  result = Math.atan2(y, x) * 180 / Math.ConstF64.Pi * DegreeUnits
        case "cat2": result = x * Math.cos(Math.atan2(z, y))
        case "sat2": result = x * Math.sin(Math.atan2(z, y))
        default:     .damaged = true
        }

        if result != result or Math.abs(result) > 1.0e15
        {
            .damaged = true
            result   = 0
        }

        .guides.add(name, result)
    }
}

// Appends drawing commands to one path, scaling its own coordinate space to the shape.
private struct GeometryPen
{
    evaluator: *GeometryEvaluator
    path:      GeometryPath
    scaleX:    f64 = 1
    scaleY:    f64 = 1
    x, y:      f64
    startX:    f64
    startY:    f64
    started:   bool
}

private impl GeometryPen
{
    mtd point(x, y: f64)->Math.Vector2
    {
        func pixels(value: f64)->f32 => cast(f32, Math.clamp(value / EmuPerPixel, -20_000.0_f64, 20_000))
        return {pixels(x * .scaleX), pixels(y * .scaleY)}
    }

    mtd append(kind: GeometryCommandKind, first, second, target: Math.Vector2)
    {
        .evaluator.commands += 1
        if .evaluator.commands > PathCommandLimit
        {
            .evaluator.damaged = true
            return
        }

        .path.commands.add(GeometryCommand{kind, first, second, target})
    }

    mtd moveTo(x, y: f64)
    {
        let target = .point(x, y)
        .append(.Move, target, target, target)
        .x, .startX = x
        .y, .startY = y
        .started    = true
    }

    mtd lineTo(x, y: f64)
    {
        if not .started
        {
            .evaluator.damaged = true
            return
        }

        let target = .point(x, y)
        .append(.Line, target, target, target)
        .x = x
        .y = y
    }

    mtd cubicTo(x1, y1, x2, y2, x, y: f64)
    {
        if not .started
        {
            .evaluator.damaged = true
            return
        }

        .append(.Cubic, .point(x1, y1), .point(x2, y2), .point(x, y))
        .x = x
        .y = y
    }

    mtd quadTo(x1, y1, x, y: f64)
    {
        .cubicTo(.x + (x1 - .x) * 2 / 3, .y + (y1 - .y) * 2 / 3, x + (x1 - x) * 2 / 3, y + (y1 - y) * 2 / 3, x, y)
    }

    // Continues along an ellipse. DrawingML gives the direction of each end as seen from the centre, which
    // differs from the ellipse's own parameter unless its radii are equal.
    mtd arcTo(radiusX, radiusY, startUnits, sweepUnits: f64)
    {
        let wide  = Math.abs(radiusX)
        let tall  = Math.abs(radiusY)
        let start = startUnits / DegreeUnits * Math.ConstF64.Pi / 180
        let sweep = Math.clamp(sweepUnits / DegreeUnits, -360.0_f64, 360) * Math.ConstF64.Pi / 180
        if sweep == 0
        {
            return
        }

        func drift(angle, wide, tall: f64)->f64
        {
            // The parameter's lead over the seen angle, which never reaches a quarter turn.
            let seen = Math.atan2(Math.sin(angle), Math.cos(angle))
            var lead = Math.atan2(wide * Math.sin(angle), tall * Math.cos(angle)) - seen
            if lead > Math.ConstF64.Pi
            {
                lead -= 2 * Math.ConstF64.Pi
            }
            else if lead < -Math.ConstF64.Pi
            {
                lead += 2 * Math.ConstF64.Pi
            }

            return lead
        }

        let round   = wide > 0 and tall > 0
        let first   = start + (round ? drift(start, wide, tall) : 0.0)
        let last    = start + sweep + (round ? drift(start + sweep, wide, tall) : 0.0)
        let centerX = .x - wide * Math.cos(first)
        let centerY = .y - tall * Math.sin(first)
        let pieces  = Math.max(cast(s32, Math.ceil(Math.abs(last - first) / (Math.ConstF64.Pi / 2) - 0.0001)), 1)
        let step    = (last - first) / cast(f64, pieces)
        let reach   = 4.0 / 3 * Math.tan(step / 4)
        for piece in pieces
        {
            let from   = first + step * cast(f64, piece)
            let past   = from + step
            let endX   = centerX + wide * Math.cos(past)
            let endY   = centerY + tall * Math.sin(past)
            let startX = centerX + wide * Math.cos(from)
            let startY = centerY + tall * Math.sin(from)
            .cubicTo(startX - reach * wide * Math.sin(from),
                     startY + reach * tall * Math.cos(from),
                     endX + reach * wide * Math.sin(past),
                     endY - reach * tall * Math.cos(past),
                     endX,
                     endY)
        }
    }

    mtd close()
    {
        if .started
        {
            let target = .point(.startX, .startY)
            .append(.Close, target, target, target)
            .x = .startX
            .y = .startY
        }
    }
}

private func geometryFill(name: string)->GeometryFill
{
    switch name
    {
    case "lighten":     return .Lighten
    case "lightenLess": return .LightenLess
    case "darken":      return .Darken
    case "darkenLess":  return .DarkenLess
    case "none":        return .None
    default:            return .Normal
    }
}

// Reports whether the viewer draws the named preset.
func isKnownPreset(name: string)->bool => presetLine(name).count != 0

private func presetLine(name: string)->string
{
    if not name.count or name.count > 40
    {
        return ""
    }

    let source = cast(string, PresetShapes)
    let marker = Format.toString("\n% ", name)
    let first  = Utf8.startsWith(source, marker.toString()[1 to]) ? 0_u64 : Swag.U64.Max
    let found  = first == 0 ? 0_u64 : Utf8.indexOf(source, marker)
    if found == Swag.U64.Max
    {
        return ""
    }

    let start = first == 0 ? 0_u64 : found + 1
    let end   = Utf8.indexOf(source[start to], '\n'_rune)

    // The table is embedded as checked out, where a line can end with a carriage return.
    return Latin1.trim(end == Swag.U64.Max ? source[start to] : source[start until start + end])
}

// Evaluates a preset for a size in pixels. An unknown name or a formula without a value gives no path.
func presetGeometry(name: string, adjustments: [..] const GeometryAdjustment, width, height: f32)->ShapeGeometry
{
    let line = presetLine(name)
    if not line.count
    {
        return {}
    }

    let fields = Tokenize.split(line, '|'_u8, removeEmpty: false)
    if fields.count == 2
    {
        // Derived presets: evaluate the source on the turned box, then turn the result.
        let words   = Tokenize.split(fields[1], ' '_u8)
        let source  = words[0][1 to]
        var turned  = false
        var flipH   = false
        var flipV   = false
        var standIn = false
        for word in words
        {
            turned  = turned or word == "turn"
            flipH   = flipH or word == "flipH"
            flipV   = flipV or word == "flipV"
            standIn = standIn or word == "~"
        }

        var result = presetGeometry(source, adjustments, turned ? height : width, turned ? width : height)
        if turned
        {
            result.transpose()
        }

        if flipH
        {
            result.flip(width, height, horizontal: true)
        }

        if flipV
        {
            result.flip(width, height, horizontal: false)
        }

        result.approximate = result.approximate or standIn
        return result
    }

    if fields.count != 5
    {
        return {}
    }

    var evaluator: GeometryEvaluator
    evaluator.start(cast(f64, width) * EmuPerPixel, cast(f64, height) * EmuPerPixel)
    for word in Tokenize.split(fields[1], ' '_u8)
    {
        let equal = Utf8.indexOf(word, '='_rune)
        var value = evaluator.value(word[equal + 1 to])
        for ref adjustment in adjustments where adjustment.name == word[0 until equal]
        {
            value = adjustment.value
        }

        evaluator.guides.add(word[0 until equal], value)
    }

    // A preset with one adjustment is written with either `adj` or `adj1`.
    if adjustments.count == 1 and evaluator.guides.contains("adj") and adjustments[0].name == "adj1"
    {
        evaluator.guides.add("adj", adjustments[0].value)
    }

    for guide in Tokenize.split(fields[2], ';'_u8)
    {
        let text  = Latin1.trim(guide)
        let equal = Utf8.indexOf(text, '='_rune)
        if equal != Swag.U64.Max
        {
            evaluator.define(text[0 until equal], text[equal + 1 to])
        }
    }

    var result: ShapeGeometry
    result.approximate = Utf8.contains(fields[0], "~")
    let area = Tokenize.split(fields[3], ' '_u8)
    if area.count == 4
    {
        let left   = evaluator.value(area[0]) / EmuPerPixel
        let top    = evaluator.value(area[1]) / EmuPerPixel
        let right  = evaluator.value(area[2]) / EmuPerPixel
        let bottom = evaluator.value(area[3]) / EmuPerPixel
        result.textArea    = {cast(f32, left), cast(f32, top), cast(f32, Math.max(right - left, 0.0)), cast(f32, Math.max(bottom - top, 0.0))}
        result.hasTextArea = true
    }
    else
    {
        result.textArea = {0, 0, width, height}
    }

    var pen   = GeometryPen{evaluator: ref evaluator}
    let words = Tokenize.split(fields[4], ' '_u8)
    var at    = 0_u64
    while at < words.count
    {
        let word = words[at]
        var size = 0_u64
        switch word
        {
        case "M", "L": size = 2
        case "Q", "A": size = 4
        case "C":      size = 6
        }

        if at + size >= words.count + (size ? 0 : 1)
        {
            return {}
        }

        var values: [6] f64
        for index in size
        {
            values[index] = evaluator.value(words[at + 1 + index])
        }

        switch word
        {
        case "M":
            pen.moveTo(values[0], values[1])

        case "L":
            pen.lineTo(values[0], values[1])

        case "Q":
            pen.quadTo(values[0], values[1], values[2], values[3])

        case "A":
            pen.arcTo(values[0], values[1], values[2], values[3])

        case "C":
            pen.cubicTo(values[0], values[1], values[2], values[3], values[4], values[5])

        case "Z":
            pen.close()

        case "/":
            result.paths.add(pen.path)
            pen = GeometryPen{evaluator: ref evaluator}

        case "stroke:0":
            pen.path.stroked = false

        default:
            if Utf8.startsWith(word, "fill:")
            {
                pen.path.fill = geometryFill(word["fill:".count to])
            }
            else if Utf8.startsWith(word, "size:")
            {
                let sizes = Tokenize.split(word["size:".count to], ','_u8)
                pen.scaleX = cast(f64, width) * EmuPerPixel / evaluator.value(sizes[0])
                pen.scaleY = cast(f64, height) * EmuPerPixel / evaluator.value(sizes[1])
            }
        }

        at += size + 1
    }

    result.paths.add(pen.path)
    return evaluator.damaged ? {} : result
}

// Evaluates an authored `a:custGeom` element for a size in pixels. A path the reader cannot follow
// completely gives no geometry at all, so that a partial outline is never shown as the shape.
func customGeometry(source: string, width, height: f32)->ShapeGeometry
{
    // Guide names are borrowed from the source, which an entity would not allow.
    if Utf8.contains(source, "&")
    {
        return {}
    }

    var evaluator: GeometryEvaluator
    evaluator.start(cast(f64, width) * EmuPerPixel, cast(f64, height) * EmuPerPixel)
    var result: ShapeGeometry
    result.textArea = {0, 0, width, height}

    var pen    = GeometryPen{evaluator: ref evaluator}
    var scan   = Package.Scanner.create(source)
    var token:  Package.Token
    var inPath = false
    var points: [6] f64
    var count  = 0_u64
    while scan.next(ref token)
    {
        if token.kind == .Start
        {
            if token.isElement("gd")
            {
                evaluator.define(token.attribute("name") orelse "", token.attribute("fmla") orelse "")
            }
            else if token.isElement("rect")
            {
                let left   = evaluator.value(token.attribute("l") orelse "l") / EmuPerPixel
                let top    = evaluator.value(token.attribute("t") orelse "t") / EmuPerPixel
                let right  = evaluator.value(token.attribute("r") orelse "r") / EmuPerPixel
                let bottom = evaluator.value(token.attribute("b") orelse "b") / EmuPerPixel
                result.textArea    = {cast(f32, left), cast(f32, top), cast(f32, Math.max(right - left, 0.0)), cast(f32, Math.max(bottom - top, 0.0))}
                result.hasTextArea = true
            }
            else if token.isElement("path") and not token.empty
            {
                inPath           = true
                pen              = GeometryPen{evaluator: ref evaluator}
                pen.path.fill    = geometryFill(token.attribute("fill") orelse "norm")
                pen.path.stroked = token.attribute("stroke") != "0" and token.attribute("stroke") != "false"
                let pathWidth  = evaluator.value(token.attribute("w") orelse "0")
                let pathHeight = evaluator.value(token.attribute("h") orelse "0")
                pen.scaleX = pathWidth > 0 ? cast(f64, width) * EmuPerPixel / pathWidth : 1.0
                pen.scaleY = pathHeight > 0 ? cast(f64, height) * EmuPerPixel / pathHeight : 1.0
            }
            else if inPath and token.isElement("pt")
            {
                if count + 2 > points.count
                {
                    return {}
                }

                points[count]     = evaluator.value(token.attribute("x") orelse "")
                points[count + 1] = evaluator.value(token.attribute("y") orelse "")
                count             += 2
            }
            else if inPath and token.isElement("close")
            {
                pen.close()
            }
            else if inPath and token.isElement("arcTo")
            {
                pen.arcTo(evaluator.value(token.attribute("wR") orelse ""),
                          evaluator.value(token.attribute("hR") orelse ""),
                          evaluator.value(token.attribute("stAng") orelse ""),
                          evaluator.value(token.attribute("swAng") orelse ""))
            }
            else if inPath
            {
                count = 0
            }
        }
        else if token.kind == .End and inPath
        {
            if token.isElement("path")
            {
                inPath = false
                if not pen.path.commands.isEmpty()
                {
                    result.paths.add(pen.path)
                }
            }
            else if token.isElement("moveTo") and count == 2
            {
                pen.moveTo(points[0], points[1])
            }
            else if token.isElement("lnTo") and count == 2
            {
                pen.lineTo(points[0], points[1])
            }
            else if token.isElement("quadBezTo") and count == 4
            {
                pen.quadTo(points[0], points[1], points[2], points[3])
            }
            else if token.isElement("cubicBezTo") and count == 6
            {
                pen.cubicTo(points[0], points[1], points[2], points[3], points[4], points[5])
            }
            else if token.isElement("moveTo") or
                    token.isElement("lnTo") or
                    token.isElement("quadBezTo") or
                    token.isElement("cubicBezTo")
            {
                return {}
            }
        }

        if evaluator.damaged
        {
            return {}
        }
    }

    return scan.damaged or evaluator.damaged ? {} : result
}
