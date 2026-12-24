#global internal
#global namespace Viewers.Odp

using Core

private const EquationLimit      = 512_u64
private const EquationDepthLimit = 64_u32
private const EquationWorkLimit  = 200_000_u64

// One `draw:equation`, whose value is worked out when another equation or the path asks for it.
private struct Equation
{
    name:    String
    formula: String
    value:   f64
    known:   bool
    open:    bool     // The equation is being worked out, so that one that needs itself fails.
}

// The `draw:enhanced-geometry` of a custom shape: a path whose points can be numbers, handles and equations.
struct EnhancedGeometry
{
    kind:          String
    path:          String
    viewBox:       String
    textAreas:     String
    subViews:      Array!{f64}     // The sizes of the boxes that the parts of an OOXML path use.
    modifiers:     Array!{f64}
    stretch:       [2] f64 = [Swag.F64.NaN, Swag.F64.NaN]
    mirror:        [2] bool
    extruded:      bool
    equations:     Array!{Equation}
    index:         HashTable!{String, u64}
    logical:       [2] f64     // The size of the shape in hundredths of a millimeter.
    box:           [4] f64
    hasFill:       bool
    hasStroke:     bool
    private depth: u32
    private work:  u64
}

// Reads one formula or one parameter of the path.
private struct FormulaReader
{
    text:   string = ""
    offset: u64
}

private impl FormulaReader
{
    mtd skipSpaces()
    {
        while .offset < .text.count and Latin1.isSpace(.text[.offset])
        {
            .offset += 1
        }
    }

    mtd peek()->u8
    {
        .skipSpaces()
        return .offset < .text.count ? .text[.offset] : 0_u8
    }

    mtd take(byte: u8)->bool
    {
        if .peek() != byte
        {
            return false
        }

        .offset += 1
        return true
    }

    mtd expectByte(byte: u8) fail
    {
        if not .take(byte)
        {
            fail Errors.InvalidFormatError{}
        }
    }

    mtd name()->string
    {
        let start = .offset
        while .offset < .text.count and (Latin1.isLetterOrDigit(.text[.offset]) or .text[.offset] == '_')
        {
            .offset += 1
        }

        return .text[start until .offset]
    }

    mtd number()->f64 fail
    {
        var read   = DrawPathReader{source: .text, offset: .offset}
        let result = try read.number()
        .offset = read.offset
        return result
    }
}

private impl EnhancedGeometry
{
    mtd equation(name: string)->f64 fail
    {
        let entry = .index.tryFind(String.from(name))
        if not entry
        {
            fail Errors.InvalidFormatError{}
        }

        let at = entry.value
        if .equations[at].known
        {
            return .equations[at].value
        }

        if .equations[at].open
        {
            fail Errors.InvalidFormatError{}
        }

        .equations[at].open = true
        let formula = .equations[at].formula
        var read    = FormulaReader{text: formula.toString()}
        let value   = try .sum(ref read)
        if read.peek() or not Math.isFinite(value)
        {
            fail Errors.InvalidFormatError{}
        }

        .equations[at].value = value
        .equations[at].known = true
        .equations[at].open  = false
        return value
    }

    mtd sum(read: *FormulaReader)->f64 fail
    {
        .depth += 1
        .work  += 1
        if .depth > EquationDepthLimit * 4 or .work > EquationWorkLimit
        {
            fail Errors.InvalidFormatError{}
        }

        var result = try .product(read)
        while true
        {
            if read.take('+'_u8)
            {
                result += try .product(read)
            }
            else if read.take('-'_u8)
            {
                result -= try .product(read)
            }
            else
            {
                break
            }
        }

        .depth -= 1
        return result
    }

    mtd product(read: *FormulaReader)->f64 fail
    {
        var result = try .factor(read)
        while true
        {
            if read.take('*'_u8)
            {
                result *= try .factor(read)
            }
            else if read.take('/'_u8)
            {
                // A shape without a height would divide by 0, which Draw reads as 0.
                let divisor = try .factor(read)
                result = divisor ? result / divisor : 0.0_f64
            }
            else
            {
                break
            }
        }

        return result
    }

    mtd factor(read: *FormulaReader)->f64 fail
    {
        // A loop reads a run of signs, whose length the document chooses.
        var negative = false
        while true
        {
            if read.take('-'_u8)
            {
                negative = not negative
            }
            else if not read.take('+'_u8)
            {
                break
            }
        }

        let value = try .operand(read)
        return negative ? -value : value
    }

    // A number, a parameter, a named value, a call or a sum in parentheses.
    mtd operand(read: *FormulaReader)->f64 fail
    {
        let byte = read.peek()
        if read.take('('_u8)
        {
            let result = try .sum(read)
            try read.expectByte(')'_u8)
            return result
        }

        if byte == '$'_u8 or byte == '?'_u8
        {
            return try .parameter(read)
        }

        if not Latin1.isLetter(byte)
        {
            return try read.number()
        }

        let name = read.name()
        if read.peek() == '('_u8
        {
            return try .call(read, name)
        }

        switch name
        {
        case "pi":        return Math.ConstF64.Pi
        case "left":      return .box[0]
        case "top":       return .box[1]
        case "right":     return .box[0] + .box[2]
        case "bottom":    return .box[1] + .box[3]
        case "width":     return .box[2]
        case "height":    return .box[3]
        case "logwidth":  return .logical[0]
        case "logheight": return .logical[1]
        case "hasstroke": return .hasStroke ? 1.0_f64 : 0.0_f64
        case "hasfill":   return .hasFill ? 1.0_f64 : 0.0_f64
        case "xstretch":  return Math.isFinite(.stretch[0]) ? .stretch[0] : 0.0_f64
        case "ystretch":  return Math.isFinite(.stretch[1]) ? .stretch[1] : 0.0_f64
        default:          fail Errors.InvalidFormatError{}
        }
    }

    mtd call(read: *FormulaReader, name: string)->f64 fail
    {
        try read.expectByte('('_u8)
        var values: [3] f64
        var count = 0_u64
        while true
        {
            values[count] = try .sum(read)
            count         += 1
            if count == 3 or not read.take(','_u8)
            {
                break
            }
        }

        try read.expectByte(')'_u8)
        let wanted = name == "if" ? 3_u64 : name == "min" or name == "max" or name == "atan2" ? 2_u64 : 1_u64
        if count != wanted
        {
            fail Errors.InvalidFormatError{}
        }

        switch name
        {
        case "abs":   return Math.abs(values[0])
        case "sqrt":  return Math.sqrt(Math.max(values[0], 0.0_f64))
        case "sin":   return Math.sin(values[0])
        case "cos":   return Math.cos(values[0])
        case "tan":   return Math.tan(values[0])
        case "atan":  return Math.atan(values[0])
        case "atan2": return Math.atan2(values[0], values[1])
        case "min":   return Math.min(values[0], values[1])
        case "max":   return Math.max(values[0], values[1])
        case "if":    return values[0] > 0 ? values[1] : values[2]
        default:      fail Errors.InvalidFormatError{}
        }
    }

    // A number, a handle (`$0`) or an equation (`?f0`).
    mtd parameter(read: *FormulaReader)->f64 fail
    {
        if read.take('?'_u8)
        {
            .depth += 1
            if .depth > EquationDepthLimit * 4
            {
                fail Errors.InvalidFormatError{}
            }

            let result = try .equation(read.name())
            .depth -= 1
            return result
        }

        if read.take('$'_u8)
        {
            let at = catch StrConv.toU64(read.name()) orelse Swag.U64.Max
            return at < .modifiers.count ? .modifiers[at] : 0.0_f64
        }

        return try read.number()
    }

    // How much the sides of a solid differ from its front, which its type gives when the path does not.
    mtd const typeShade(index: u64)->f32
    {
        var shades: [..] const f32 = []
        switch .kind.toString()
        {
        case "can":  shades = [0.0_f32, 0.4]
        case "cube": shades = [0.0_f32, 0.2, -0.2]
        case "smiley", "paper": shades = [0.0_f32, -0.3]
        case "quad-bevel", "mso-spt84", "mso-spt189": shades = [0.0_f32, 0.2, -0.6, -0.3, 0.4]
        }

        return shades.count ? shades[index % shades.count] : 0.0_f32
    }

    // An arc of the ellipse in the box of the first two points, between the rays to the last two.
    mtd boxArc(pen: *OutlinePen, values: [8] f64, clockwise, joined: bool) fail
    {
        let centerX = (values[0] + values[2]) / 2
        let centerY = (values[1] + values[3]) / 2
        let radiusX = Math.abs(values[2] - values[0]) / 2
        let radiusY = Math.abs(values[3] - values[1]) / 2
        if radiusX <= 0 or radiusY <= 0
        {
            return
        }

        let start = Math.atan2((values[5] - centerY) / radiusY, (values[4] - centerX) / radiusX)
        let end   = Math.atan2((values[7] - centerY) / radiusY, (values[6] - centerX) / radiusX)
        var sweep = end - start
        if clockwise and sweep <= 0
        {
            sweep += Math.ConstF64.TwoPi
        }
        else if not clockwise and sweep >= 0
        {
            sweep -= Math.ConstF64.TwoPi
        }

        try pen.ellipse(centerX, centerY, radiusX, radiusY, start, sweep, joined)
    }

    // The part of the path that shares one paint, and how it changes that paint.
    mtd fitPart(pen: *OutlinePen, size: Math.Vector2, part: u64)
    {
        var width  = .box[2]
        var height = .box[3]
        if part * 2 + 1 < .subViews.count and .subViews[part * 2] > 0 and .subViews[part * 2 + 1] > 0
        {
            width  = .subViews[part * 2]
            height = .subViews[part * 2 + 1]
        }

        pen.fit(.box[0], .box[1], width, height, size)
        pen.mirror = .mirror

        // A stretched shape keeps the scale of its short side at both ends of the long one.
        for axis in 2 where Math.isFinite(.stretch[axis])
        {
            let other = 1 - axis
            if pen.scale[axis] > pen.scale[other]
            {
                pen.scale[axis]   = pen.scale[other]
                pen.stretch[axis] = .stretch[axis]
                pen.extra[axis]   = pen.size[axis] - (axis == 0 ? width : height) * pen.scale[axis]
                break
            }
        }
    }
}

// The angle on the circle of the point where a ray at `angle` leaves an ellipse with the given radii.
private func rayAngle(angle, radiusX, radiusY: f64)->f64 => Math.atan2(radiusX * Math.sin(angle), radiusY * Math.cos(angle))

impl EnhancedGeometry
{
    func read(source: string)->EnhancedGeometry fail
    {
        var result: #returntype
        var scan = Package.Scanner.create(source)
        var token:  Package.Token
        while scan.next(ref token)
        {
            if token.kind != .Start
            {
                continue
            }

            if token.isElement("enhanced-geometry")
            {
                result.kind      = token.attribute("type") orelse ""
                result.path      = token.attribute("drawooo:enhanced-path") orelse token.attribute("enhanced-path") orelse ""
                result.viewBox   = token.attribute("viewBox") orelse ""
                result.textAreas = token.attribute("text-areas") orelse ""
                result.mirror[0] = token.attribute("mirror-horizontal") == "true"
                result.mirror[1] = token.attribute("mirror-vertical") == "true"
                result.extruded  = token.attribute("extrusion") == "true"
                for name, axis in ["path-stretchpoint-x", "path-stretchpoint-y"]
                {
                    if let value = token.attribute(name)
                    {
                        result.stretch[axis] = catch StrConv.toF64(value) orelse Swag.F64.NaN
                    }
                }

                for name, list in ["modifiers", "sub-view-size"]
                {
                    var numbers = DrawPathReader{source: token.attribute(name) orelse ""}
                    numbers.skipSeparators()
                    while numbers.offset < numbers.source.count
                    {
                        let value = catch numbers.number() { break }
                        if list == 0
                        {
                            result.modifiers.add(value)
                        }
                        else
                        {
                            result.subViews.add(value)
                        }

                        if result.modifiers.count + result.subViews.count > 256
                        {
                            fail Errors.OverflowError{texts().err_TooLarge}
                        }

                        numbers.skipSeparators()
                    }
                }
            }
            else if token.isElement("equation")
            {
                let name = String.from(token.attribute("name") orelse "")
                if result.equations.count >= EquationLimit
                {
                    fail Errors.OverflowError{texts().err_TooLarge}
                }

                if name.count and name.count <= 64 and not result.index.tryFind(name)
                {
                    result.index.add(name, result.equations.count)
                    result.equations.add(Equation{name: name, formula: String.from(token.attribute("formula") orelse "")})
                }
            }
        }

        return result
    }

    // Works out the path for a box of `size` canvas pixels.
    mtd outline(size: Math.Vector2, frame: *const OutlinePen)->Outline fail
    {
        var result: #returntype
        if .path.isEmpty() or .path.count > 64 * 1024 or .extruded
        {
            fail Errors.InvalidFormatError{}
        }

        .logical[0] = size.x * 2540 / 96
        .logical[1] = size.y * 2540 / 96
        let box = catch drawViewBox(.viewBox.toString()) orelse {x: 0, y: 0, width: 0, height: 0}
        .box = [box.x, box.y, box.width, box.height]
        if not box.width or not box.height
        {
            // Coordinates without a box of their own are hundredths of a millimeter.
            .box = [0, 0, .logical[0], .logical[1]]
        }

        var pen = deref frame
        .fitPart(ref pen, size, 0)
        var read      = FormulaReader{text: .path.toString()}
        var part      = 0_u64
        var colored   = 0_u64
        var filled    = true
        var stroked   = true
        var shade     = 0.0_f32
        var hasShade  = false
        var command   = 0_u8
        var alternate = false
        while true
        {
            let byte = read.peek()
            if not byte
            {
                break
            }

            .work += 1
            if .work > EquationWorkLimit
            {
                fail Errors.InvalidFormatError{}
            }

            if Latin1.isLetter(byte)
            {
                command     = byte
                alternate   = false
                read.offset += 1
                switch command
                {
                case 'Z':
                    pen.close()

                case 'F':
                    filled = false

                case 'S':
                    stroked = false

                case 'H':
                    shade    = -0.4
                    hasShade = true

                case 'I':
                    shade    = -0.2
                    hasShade = true

                case 'J':
                    shade    = 0.4
                    hasShade = true

                case 'K':
                    shade    = 0.2
                    hasShade = true

                case 'N':
                    pen.finishPart(ref result, filled, stroked, not filled ? 0.0_f32 : hasShade ? shade : .typeShade(colored))
                    colored  += filled ? 1_u64 : 0_u64
                    filled   = true
                    stroked  = true
                    hasShade = false
                    part     += 1
                    .fitPart(ref pen, size, part)

                default:
                    break
                }

                continue
            }

            var arity = 0_u64
            switch command
            {
            case 'M', 'L', 'X', 'Y': arity = 2
            case 'Q', 'G':           arity = 4
            case 'C', 'T', 'U':      arity = 6
            case 'A', 'B', 'V', 'W': arity = 8
            default:                 fail Errors.InvalidFormatError{}
            }

            var values: [8] f64
            for index in arity
            {
                values[index] = try .parameter(ref read)
                discard read.take(','_u8)
            }

            const Degree = Math.ConstF64.Pi / 180
            switch command
            {
            case 'M':
                try pen.moveTo(values[0], values[1])
                command = 'L'

            case 'L':
                try pen.lineTo(values[0], values[1])

            case 'C':
                try pen.cubicTo(values[0], values[1], values[2], values[3], values[4], values[5])

            case 'Q':
                try pen.quadTo(values[0], values[1], values[2], values[3])

            case 'X', 'Y':

                // A quarter of an ellipse that leaves along one axis and arrives along the other.
                const Kappa = 0.5522847498_f64
                let fromX   = pen.at[0]
                let fromY   = pen.at[1]
                let acrossX = values[0] - fromX
                let acrossY = values[1] - fromY
                let along   = (command == 'X'_u8) != alternate
                alternate = not alternate
                if along
                {
                    try pen.cubicTo(fromX + acrossX * Kappa, fromY, values[0], values[1] - acrossY * Kappa, values[0], values[1])
                }
                else
                {
                    try pen.cubicTo(fromX, fromY + acrossY * Kappa, values[0] - acrossX * Kappa, values[1], values[0], values[1])
                }

            case 'T', 'U':
                let start = values[4] * Degree
                var sweep = (values[5] - values[4]) * Degree
                if Math.abs(sweep) >= Math.ConstF64.TwoPi - 0.0001
                {
                    sweep = Math.ConstF64.TwoPi
                }
                else if sweep < 0
                {
                    sweep += Math.ConstF64.TwoPi
                }

                try pen.ellipse(values[0], values[1], values[2], values[3], start, sweep, command == 'T'_u8)

            case 'G':

                // The angles are those of the rays through the ellipse, and not those of the circle that it flattens.
                let start = rayAngle(values[2] * Degree, values[0], values[1])
                var sweep = values[3] * Degree
                if Math.abs(sweep) < Math.ConstF64.TwoPi - 0.0001
                {
                    let turned = rayAngle((values[2] + values[3]) * Degree, values[0], values[1]) - start
                    sweep = turned < 0 and sweep > 0 ? turned + Math.ConstF64.TwoPi : turned > 0 and sweep < 0 ? turned - Math.ConstF64.TwoPi : turned
                }

                try pen.ellipse(pen.at[0] - values[0] * Math.cos(start),
                                pen.at[1] - values[1] * Math.sin(start),
                                values[0],
                                values[1],
                                start,
                                sweep,
                                true)

            case 'A':
                try .boxArc(ref pen, values, false, true)

            case 'B':
                try .boxArc(ref pen, values, false, false)

            case 'W':
                try .boxArc(ref pen, values, true, true)

            case 'V':
                try .boxArc(ref pen, values, true, false)
            }
        }

        pen.finishPart(ref result, filled, stroked, not filled ? 0.0_f32 : hasShade ? shade : .typeShade(colored))
        try pen.finish(ref result)

        // A part left open is filled across its opening, which only an open path of its own is not.
        result.open = false
        if not .textAreas.isEmpty()
        {
            .fitPart(ref pen, size, 0)
            pen.skewed = false
            read       = FormulaReader{text: .textAreas.toString()}
            var edges: [4] f64
            for index in 4
            {
                edges[index] = try .parameter(ref read)
                discard read.take(','_u8)
            }

            let first  = pen.place(edges[0], edges[1])
            let second = pen.place(edges[2], edges[3])
            result.textArea = {cast(f32, Math.min(first[0], second[0])),
                               cast(f32, Math.min(first[1], second[1])),
                               cast(f32, Math.abs(second[0] - first[0])),
                               cast(f32, Math.abs(second[1] - first[1]))}

            // An area whose edges changed places holds nothing, and the text takes the whole box.
            result.hasTextArea = edges[2] > edges[0] and
                                 edges[3] > edges[1] and
                                 result.textArea.width > 1 and
                                 result.textArea.height > 1
        }

        return result
    }
}
