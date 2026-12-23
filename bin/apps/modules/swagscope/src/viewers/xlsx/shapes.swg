#global internal
#global namespace Viewers.Xlsx

using Core, Gui, Pixel

struct WorksheetShape
{
    text:        RichString
    equation:    WorksheetMath
    fontName:    String
    size:        f32  = 11
    color:       u32  = 0xFF000000
    palette:     [3] u32
    fill:        u32
    gradient:    ChartGradient
    line:        u32
    lineWidth:   f32
    rotation:    f32
    savedBounds: Math.Rectangle
    inset:       Math.Vector4
    insetMask:   u8
    wrap:        bool = true
    round:       bool
    ellipse:     bool
    corners:     Array!{Math.Vector2}     // A closed polygon outline, in fractions of the box.
    textArea:    Math.Rectangle = {0, 0, 1, 1}     // The part of the box that holds the text, in fractions.
    segment:     bool     // A straight line from `ends[0]` to `ends[1]`, in fractions of the box.
    ends:        [2] Math.Vector2
    arrows:      [2] f32     // The width of the arrow head at each end, or 0 for a bare end.
    horizontal:  StringHorzAlignment
    vertical:    StringVertAlignment
    link:        String
    outline:     Pptx.ShapeGeometry     // The paths of any other preset or custom outline, in pixels of `outlineSize`.
    outlineSize: Math.Vector2

    present:  bool
    limited:  bool     // Part of the drawing is left out or approximated.
    textRuns: u32
}

// Reads the corners of a CSS polygon such as `50% 0,100% 100%,0 100%` as fractions of the box.
func shapeCorners(source: string)->Array!{Math.Vector2}
{
    var result: #returntype
    for pair in Tokenize.split(source, ','_rune)
    {
        let words = Tokenize.split(Latin1.trim(pair), ' '_rune)
        if words.count != 2 or result.count == 256
        {
            return {}
        }

        var corner: [2] f32
        for word, axis in words
        {
            let digits = Utf8.endsWith(word, "%") ? word[until word.count - 1] : word
            corner[axis] = (catch StrConv.toF32(digits) { return {} ; }) / 100
        }

        result.add({corner[0], corner[1]})
    }

    return result.count >= 3 ? result : {}
}

// The outline of a polygonal preset, named as OOXML or ODF saves it, or nothing for another shape.
func shapePresetCorners(kind: string)->Array!{Math.Vector2}
{
    var outline: string = ""
    switch kind
    {
    case "triangle", "isosceles-triangle", "flowChartExtract", "flowchart-extract": outline = "50% 0,100% 100%,0 100%"
    case "flowChartMerge", "flowchart-merge":                         outline = "0 0,100% 0,50% 100%"
    case "rtTriangle", "right-triangle":                              outline = "0 0,100% 100%,0 100%"
    case "diamond", "flowChartDecision", "flowchart-decision":        outline = "50% 0,100% 50%,50% 100%,0 50%"
    case "parallelogram":                                             outline = "25% 0,100% 0,75% 100%,0 100%"
    case "flowChartInputOutput", "flowchart-data":                    outline = "20% 0,100% 0,80% 100%,0 100%"
    case "trapezoid":                                                 outline = "25% 0,75% 0,100% 100%,0 100%"
    case "hexagon", "flowChartPreparation", "flowchart-preparation":  outline = "20% 0,80% 0,100% 50%,80% 100%,20% 100%,0 50%"
    case "octagon":                                                   outline = "29.3% 0,70.7% 0,100% 29.3%,100% 70.7%,70.7% 100%,29.3% 100%,0 70.7%,0 29.3%"
    case "pentagon":                                                  outline = "50% 0,100% 38.2%,80.9% 100%,19.1% 100%,0 38.2%"
    case "plus", "cross":                                             outline = "25% 0,75% 0,75% 25%,100% 25%,100% 75%,75% 75%,75% 100%,25% 100%,25% 75%,0 75%,0 25%,25% 25%"
    case "rightArrow", "right-arrow":                                 outline = "0 25%,75% 25%,75% 0,100% 50%,75% 100%,75% 75%,0 75%"
    case "leftArrow", "left-arrow":                                   outline = "100% 25%,25% 25%,25% 0,0 50%,25% 100%,25% 75%,100% 75%"
    case "upArrow", "up-arrow":                                       outline = "25% 100%,25% 25%,0 25%,50% 0,100% 25%,75% 25%,75% 100%"
    case "downArrow", "down-arrow":                                   outline = "25% 0,75% 0,75% 75%,100% 75%,50% 100%,0 75%,25% 75%"
    case "leftRightArrow", "left-right-arrow":                        outline = "0 50%,20% 0,20% 25%,80% 25%,80% 0,100% 50%,80% 100%,80% 75%,20% 75%,20% 100%"
    case "homePlate", "pentagon-right":                               outline = "0 0,75% 0,100% 50%,75% 100%,0 100%"
    case "chevron":                                                   outline = "0 0,75% 0,100% 50%,75% 100%,0 100%,25% 50%"
    case "flowChartOffpageConnector", "flowchart-off-page-connector": outline = "0 0,100% 0,100% 80%,50% 100%,0 80%"
    case "star4":                                                     outline = "50% 0,62% 38%,100% 50%,62% 62%,50% 100%,38% 62%,0 50%,38% 38%"
    case "star5":                                                     outline = "50% 0,61.8% 38.2%,100% 38.2%,69.1% 61.8%,80.9% 100%,50% 76.4%,19.1% 100%,30.9% 61.8%,0 38.2%,38.2% 38.2%"
    }

    return outline.count ? shapeCorners(outline) : {}
}

// The part of a preset's box that Excel and Calc give to its text, in fractions.
func shapePresetTextArea(kind: string)->Math.Rectangle
{
    switch kind
    {
    case "ellipse", "flowChartConnector", "flowchart-connector":                            return {0.146, 0.146, 0.708, 0.708}
    case "triangle", "isosceles-triangle", "flowChartExtract", "flowchart-extract":         return {0.25, 0.5, 0.5, 0.5}
    case "flowChartMerge", "flowchart-merge":                                               return {0.25, 0, 0.5, 0.5}
    case "rtTriangle", "right-triangle":                                                    return {0.083, 0.583, 0.5, 0.334}
    case "diamond", "flowChartDecision", "flowchart-decision":                              return {0.25, 0.25, 0.5, 0.5}
    case "parallelogram", "flowChartInputOutput", "flowchart-data", "hexagon", "trapezoid": return {0.15, 0.1, 0.7, 0.8}
    case "octagon":                                                                         return {0.146, 0.146, 0.708, 0.708}
    case "pentagon", "star4", "star5":                                                      return {0.25, 0.3, 0.5, 0.45}
    case "plus", "cross":                                                                   return {0, 0.25, 1, 0.5}
    case "rightArrow", "right-arrow":                                                       return {0, 0.25, 0.875, 0.5}
    case "leftArrow", "left-arrow":                                                         return {0.125, 0.25, 0.875, 0.5}
    case "upArrow", "up-arrow":                                                             return {0.25, 0.125, 0.5, 0.875}
    case "downArrow", "down-arrow":                                                         return {0.25, 0, 0.5, 0.875}
    case "leftRightArrow", "left-right-arrow":                                              return {0.1, 0.25, 0.8, 0.5}
    case "homePlate", "pentagon-right":                                                     return {0, 0, 0.875, 1}
    case "chevron":                                                                         return {0.25, 0, 0.5, 1}
    case "flowChartOffpageConnector", "flowchart-off-page-connector":                       return {0, 0, 1, 0.8}
    }

    return {0, 0, 1, 1}
}

func shapeHexColor(source: string)->u32
{
    if source.count == 7 and source[0] == '#'_u8
    {
        return drawingHexColor(source[1 to])
    }

    return drawingHexColor(source)
}

func readWorksheetShape(source: string, theme: *const Package.OfficeTheme, links: [..] const Package.Relationship)->WorksheetShape
{
    var result: #returntype
    var style = Pptx.SlideTheme.defaults()
    style.office = deref theme
    let shape = catch Pptx.SlideShape.parse(source, ref style) { return result; }
    if shape.hidden
    {
        return result
    }

    result.readOutline(ref shape)
    result.round     = shape.round
    result.ellipse   = shape.ellipse
    result.fill      = shapeHexColor(shape.fill)
    result.line      = shapeHexColor(shape.line)
    result.lineWidth = shape.lineWidth
    result.rotation  = shape.rotation
    if shape.hasOffset and shape.hasExtent
    {
        result.savedBounds = shape.bounds
    }

    result.inset     = shape.inset
    result.insetMask = shape.insetMask
    result.vertical  = shape.centered ? .Center : shape.bottomed ? .Bottom : .Top
    switch shape.textAlign.toString()
    {
    case "center", "ctr": result.horizontal = .Center
    case "right", "r":    result.horizontal = .Right
    default: result.horizontal = .Left
    }

    let defaultColor = shapeHexColor(shape.textColor)
    if defaultColor
    {
        result.color = defaultColor
    }

    var scan             = Package.Scanner.create(source)
    var token:     Package.Token
    var run:       RichStyle
    var paragraph: RichStyle
    var insideBody       = false
    var insideText       = false
    var insideProperties = false
    var haveSize         = false
    var haveAlignment    = false
    while scan.next(ref token)
    {
        if token.kind == .Start
        {
            if not insideBody and token.isElement("hlinkClick")
            {
                let id = token.attribute("id") orelse ""
                for ref link in links where link.id == id and not link.fragment.isEmpty()
                {
                    result.link = link.fragment
                    break
                }
            }
            else if not insideBody and token.isElement("spPr") and not token.empty
            {
                var paint = readDrawingPaint(ref scan, theme)
                if paint.fill or paint.noFill
                {
                    result.fill = paint.fill
                }

                if paint.line or paint.noLine
                {
                    result.line      = paint.line
                    result.lineWidth = paint.lineWidth
                }

                result.gradient = #move paint.gradient
            }
            else if token.isElement("txBody")
            {
                insideBody = not token.empty
            }
            else if insideBody and token.isElement("bodyPr")
            {
                result.wrap = token.attribute("wrap") != "none"
            }
            else if insideBody and token.isElement("pPr") and not haveAlignment
            {
                if let alignment = token.attribute("algn")
                {
                    result.horizontal = alignment == "ctr" ? .Center : alignment == "r" ? .Right : .Left
                    haveAlignment     = true
                }
            }
            else if insideBody and token.isElement("p")
            {
                if not result.text.isEmpty()
                {
                    result.text.append("\n")
                }

                paragraph = {}
                run       = paragraph
            }
            else if insideBody and token.isElement("r")
            {
                run = paragraph
            }
            else if insideBody and (token.isElement("rPr") or token.isElement("defRPr"))
            {
                insideProperties = not token.empty
                if let bold = token.attribute("b")
                {
                    run.bold = bold == "1" or bold == "true"
                }

                if let italic = token.attribute("i")
                {
                    run.italic = italic == "1" or italic == "true"
                }

                if let under = token.attribute("u")
                {
                    run.underline = under == "dbl" ? .DoubleUnderline : under == "sng" ? .Underline : .None
                }

                if token.empty and token.isElement("defRPr")
                {
                    paragraph = run
                }

                if not haveSize
                {
                    if let size = token.attribute("sz")
                    {
                        let points = catch StrConv.toU32(size) orelse 0
                        if points
                        {
                            result.size = cast(f32, points) / 100
                            haveSize    = true
                        }
                    }
                }
            }
            else if insideProperties and token.isElement("latin") and result.fontName.isEmpty()
            {
                result.fontName = style.fontFamily(token.attribute("typeface") orelse "")
            }
            else if insideProperties and token.isElement("solidFill") and not token.empty
            {
                let color = readDrawingSolidFill(ref scan, theme)
                if color
                {
                    run.paletteIndex = result.textPalette(color)
                }
            }
            else if insideBody and token.isElement("oMath") and not token.empty
            {
                result.equation.read(ref scan)
            }
            else if insideBody and token.isElement("t")
            {
                insideText = not token.empty
            }
            else if insideBody and token.isElement("br")
            {
                result.text.append("\n")
            }
        }
        else if token.kind == .End
        {
            if token.isElement("t")
            {
                insideText = false
            }
            else if token.isElement("rPr") or token.isElement("defRPr")
            {
                if token.isElement("defRPr")
                {
                    paragraph = run
                }

                insideProperties = false
            }
            else if token.isElement("txBody")
            {
                break
            }
        }
        else if insideText
        {
            result.text.append(token.text, run)
            result.textRuns += 1
        }
    }

    if result.fontName.isEmpty()
    {
        result.fontName = theme.minorFont
    }

    result.present = result.fill != 0 or
                     not result.gradient.stops.isEmpty() or
                     result.line != 0 or
                     not result.text.isEmpty() or
                     not result.equation.isEmpty()
    result.mirror(shape.flipHorizontal, shape.flipVertical)
    return result
}

impl WorksheetShape
{
    // Keeps the paths of an outline that a rectangle, a rounded rectangle or an ellipse does not draw.
    private mtd readOutline(shape: *const Pptx.SlideShape)
    {
        // A stroke keeps its color when its pattern is left out, and a picture fill leaves the shape empty.
        .limited = shape.lineStyle != "solid" or
                   not shape.blipId.isEmpty() or
                   (shape.omissions & Pptx.SlideOmission.Paint) != 0
        .outlineSize = {shape.bounds.width, shape.bounds.height}
        if shape.connector or shape.lineShape
        {
            // The transform of the drawing applies to these points like to those of any other outline.
            var plain = deref shape
            plain.rotation       = 0
            plain.flipHorizontal = false
            plain.flipVertical   = false
            var path: Pptx.GeometryPath
            path.fill = .None
            for point, index in plain.connectorPath()
            {
                let at = Math.Vector2{point.x - plain.bounds.x, point.y - plain.bounds.y}
                path.commands.add(Pptx.GeometryCommand{index ? .Line : .Move, at, at, at})
            }

            .outline.paths.add(#move path)
            let head = Math.max(shape.lineWidth * 3, 6)
            .arrows  = [shape.lineHead ? head : 0, shape.lineTail ? head : 0]
            .limited = .limited or
                       (shape.connector and
                        not shape.connectorLine and
                        not shape.bentConnector and
                        not shape.isCurvedConnector())
            return
        }

        let boxed = shape.geometryKind == "rect" or
                    shape.geometryKind == "ellipse" or
                    shape.geometryKind == "roundRect"
        if boxed or (shape.geometryKind.isEmpty() and shape.customOutline.isEmpty())
        {
            return
        }

        // A shape without a saved size takes the proportions of its anchor.
        var sized = deref shape
        if .outlineSize.x <= 0 and .outlineSize.y <= 0
        {
            .outlineSize        = {100, 100}
            sized.bounds.width  = 100
            sized.bounds.height = 100
        }

        .outline = sized.geometry()
        .limited = .limited or .outline.approximate or .outline.paths.isEmpty()
        if .outline.hasTextArea and .outlineSize.x > 0 and .outlineSize.y > 0
        {
            .textArea = {.outline.textArea.x / .outlineSize.x,
                         .outline.textArea.y / .outlineSize.y,
                         .outline.textArea.width / .outlineSize.x,
                         .outline.textArea.height / .outlineSize.y}
        }
    }

    // Reflects the drawing inside its box, before its rotation. Text keeps its reading direction.
    mtd mirror(horizontal, vertical: bool)
    {
        for direction in 2 where direction ? vertical : horizontal
        {
            .outline.flip(.outlineSize.x, .outlineSize.y, horizontal: not direction)
            if direction
            {
                .textArea.y = 1 - .textArea.bottom()
            }
            else
            {
                .textArea.x = 1 - .textArea.right()
            }
        }
    }

    mtd textPalette(color: u32)->u32
    {
        if color == .color
        {
            return 0
        }

        for slot in 0 until .palette.count
        {
            if not .palette[slot] or .palette[slot] == color
            {
                .palette[slot] = color
                return cast(u32, slot + 1)
            }
        }

        return 0
    }

    mtd const readingBytes()->u64
    {
        return #sizeof(WorksheetShape) + 2 * (.text.text.count + .fontName.count + .link.count + .textRuns * #sizeof(RichSpan)) + .corners.count * #sizeof(Math.Vector2) +
               .outlineBytes() + .gradient.stops.count * #sizeof(GradientStop) + .equation.retainedBytes()
    }

    private mtd const outlineBytes()->u64
    {
        var bytes = 0_u64
        for ref path in .outline.paths
        {
            bytes += #sizeof(Pptx.GeometryPath) + path.commands.count * #sizeof(Pptx.GeometryCommand)
        }

        return bytes
    }

    // The scale from the saved outline to its painted box. A flat outline has nothing to scale on one axis.
    private mtd const outlineScale(rect: Math.Rectangle)->Math.Vector2
    {
        return {.outlineSize.x > 0 ? rect.width / .outlineSize.x : 1, .outlineSize.y > 0 ? rect.height / .outlineSize.y : 1}
    }

    mtd const visualBounds(rect: Math.Rectangle)->Math.Rectangle
    {
        var box = rect
        if .segment or not .outline.paths.isEmpty()
        {
            // A line needs room for its stroke and heads beyond a box that can have no height.
            let reach = Math.max(.lineWidth, .arrows[0], .arrows[1])
            if not .segment
            {
                let scale  = .outlineScale(rect)
                let extent = .outline.extent()
                let left   = Math.min(rect.x, rect.x + extent.x * scale.x)
                let top    = Math.min(rect.y, rect.y + extent.y * scale.y)
                let right  = Math.max(rect.right(), rect.x + extent.right() * scale.x)
                let bottom = Math.max(rect.bottom(), rect.y + extent.bottom() * scale.y)
                box = {left, top, right - left, bottom - top}
            }

            box = {box.x - reach, box.y - reach, box.width + 2 * reach, box.height + 2 * reach}
        }

        if not .rotation
        {
            return box
        }

        // The box turns about the center of the anchor, which an outline can leave on one side.
        let radians = Math.Angle.fromDegrees(.rotation).radians
        let sin     = Math.sin(radians)
        let cos     = Math.cos(radians)
        let offsetX = box.horzCenter() - rect.horzCenter()
        let offsetY = box.vertCenter() - rect.vertCenter()
        let width   = box.width * Math.abs(cos) + box.height * Math.abs(sin)
        let height  = box.width * Math.abs(sin) + box.height * Math.abs(cos)
        return {rect.horzCenter() + offsetX * cos - offsetY * sin - width * 0.5,
                rect.vertCenter() + offsetX * sin + offsetY * cos - height * 0.5,
                width,
                height}
    }

    mtd const contains(rect: Math.Rectangle, point: Math.Point)->bool
    {
        if not .rotation
        {
            return rect.contains(point)
        }

        let radians = Math.Angle.fromDegrees(.rotation).radians
        let sin     = Math.sin(radians)
        let cos     = Math.cos(radians)
        let x       = point.x - rect.horzCenter()
        let y       = point.y - rect.vertCenter()
        return rect.contains(Math.Point{rect.horzCenter() + x * cos + y * sin, rect.vertCenter() - x * sin + y * cos})
    }

    private mtd const paintSegment(painter: *Painter, rect: Math.Rectangle, zoom: f32)
    {
        let ink = Color.fromArgb(.line)
        var points: [2] Math.Vector2
        for end, index in .ends
        {
            points[index] = {rect.x + end.x * rect.width, rect.y + end.y * rect.height}
        }

        let deltaX = points[1].x - points[0].x
        let deltaY = points[1].y - points[0].y
        let length = Math.sqrt(deltaX * deltaX + deltaY * deltaY)
        if length <= 0
        {
            return
        }

        // The stroke stops inside each head, whose tip stays on the saved end.
        var stroke = points
        for width, index in .arrows where width > 0
        {
            let sense = index ? 1.0_f32 : -1.0_f32
            let along = Math.Vector2{sense * deltaX / length, sense * deltaY / length}
            let half  = width * zoom / 2
            let depth = Math.min(half * 3, length)
            let tip   = points[index]
            let base  = Math.Vector2{tip.x - along.x * depth, tip.y - along.y * depth}
            var head  = [tip,
                         Math.Vector2{base.x - along.y * half, base.y + along.x * half},
                         Math.Vector2{base.x + along.y * half, base.y - along.x * half}]
            painter.fillPolygon(head[until head.count], Brush.createSolid(ink))
            stroke[index] = {tip.x - along.x * depth * 0.7, tip.y - along.y * depth * 0.7}
        }

        painter.drawLine(stroke[0].x, stroke[0].y, stroke[1].x, stroke[1].y, ink, Math.max(.lineWidth, 0.5))
    }

    private mtd const paintOutline(painter: *Painter, rect: Math.Rectangle, zoom: f32)
    {
        let scale = .outlineScale(rect)
        for ref path in .outline.paths
        {
            var contours: LinePathList
            var contour:  maybe *LinePath
            for ref command in path.commands
            {
                let x = rect.x + command.target.x * scale.x
                let y = rect.y + command.target.y * scale.y
                if command.kind == .Move
                {
                    contour = contours.newPath()
                    contour.start(x, y)
                    continue
                }

                if not contour
                {
                    continue
                }

                switch command.kind
                {
                case .Line:  contour.lineTo(x, y)
                case .Close: contour.close()

                case .Cubic: contour.bezierTo(x,
                                              y,
                                              rect.x + command.first.x * scale.x,
                                              rect.y + command.first.y * scale.y,
                                              rect.x + command.second.x * scale.x,
                                              rect.y + command.second.y * scale.y)

                default: break
                }
            }

            if path.fill != .None and (.fill or not .gradient.stops.isEmpty())
            {
                let ink = .gradient.stops.isEmpty() ? Brush.createSolid(Color.fromArgb(.fill)) : .gradient.brush(rect)
                painter.fillPath(ref contours, ink, .EvenOdd)
                if path.fill != .Normal
                {
                    // A shaded face of a solid preset mixes black or white into the same fill.
                    let base   = path.fill == .Darken or path.fill == .DarkenLess ? 0_u32 : 0xFFFFFF
                    let weight = path.fill == .Darken or path.fill == .Lighten ? 0x66000000_u32 : 0x33000000
                    painter.fillPath(ref contours, Color.fromArgb(weight | base), .EvenOdd)
                }
            }

            if not path.stroked or not .line or .lineWidth <= 0
            {
                continue
            }

            let ink = Color.fromArgb(.line)
            painter.drawPath(ref contours, Pen.createSolid(ink, .lineWidth))
            for width, index in .arrows where width > 0
            {
                let end = path.strokeEnd(index != 0)
                if not end.open
                {
                    continue
                }

                let tip    = Math.Vector2{rect.x + end.at.x * scale.x, rect.y + end.at.y * scale.y}
                let deltaX = tip.x - rect.x - end.from.x * scale.x
                let deltaY = tip.y - rect.y - end.from.y * scale.y
                let length = Math.sqrt(deltaX * deltaX + deltaY * deltaY)
                if length <= 0
                {
                    continue
                }

                let along = Math.Vector2{deltaX / length, deltaY / length}
                let depth = width * zoom
                let foot  = Math.Vector2{tip.x - along.x * depth, tip.y - along.y * depth}
                var head  = [tip,
                             Math.Vector2{foot.x - along.y * depth / 2, foot.y + along.x * depth / 2},
                             Math.Vector2{foot.x + along.y * depth / 2, foot.y - along.x * depth / 2}]
                painter.fillPolygon(head[until head.count], Brush.createSolid(ink))
            }
        }
    }

    // The box of the text before its insets.
    private mtd const textBounds(rect: Math.Rectangle)->Math.Rectangle
    {
        return {rect.x + .textArea.x * rect.width,
                rect.y + .textArea.y * rect.height,
                .textArea.width * rect.width,
                .textArea.height * rect.height}
    }

    mtd paint(painter: *Painter, bounds: Math.Rectangle, theme: *Theme, zoom = 1.0_f32)
    {
        let rect = bounds
        if .rotation
        {
            let pivot = painter.transform().transformPoint(Math.Vector2{rect.horzCenter(), rect.vertCenter()})
            painter.pushClippingRect(.visualBounds(rect))
            painter.pushTransform()
            painter.rotateTransform(Math.Angle.fromDegrees(.rotation), pivot.x, pivot.y)
        }

        defer
        {
            if .rotation
            {
                painter.popTransform()
                painter.popClippingRect()
            }
        }

        if .segment
        {
            .paintSegment(painter, rect, zoom)
            return
        }

        if not .outline.paths.isEmpty()
        {
            .paintOutline(painter, rect, zoom)
            .paintText(painter, rect, theme, zoom)
            return
        }

        var outline: LinePath
        for corner, index in .corners
        {
            let point = Math.Vector2{rect.x + corner.x * rect.width, rect.y + corner.y * rect.height}
            if index
            {
                outline.lineTo(point.x, point.y)
            }
            else
            {
                outline.start(point.x, point.y)
            }
        }

        if not .corners.isEmpty()
        {
            outline.close()
        }

        let radius = Math.min(rect.width, rect.height) / 6
        if .fill or not .gradient.stops.isEmpty()
        {
            let ink = .gradient.stops.isEmpty() ? Brush.createSolid(Color.fromArgb(.fill)) : .gradient.brush(rect)
            if not .corners.isEmpty()
            {
                painter.fillPath(ref outline, ink)
            }
            else if .ellipse
            {
                painter.fillEllipse(rect, ink)
            }
            else if .round
            {
                painter.fillRoundRect(rect, radius, radius, ink)
            }
            else
            {
                painter.fillRect(rect, ink)
            }
        }

        if .line and .lineWidth > 0
        {
            let ink = Color.fromArgb(.line)
            if not .corners.isEmpty()
            {
                painter.drawPath(ref outline, ink, .lineWidth)
            }
            else if .ellipse
            {
                painter.drawEllipse(rect.horzCenter(), rect.vertCenter(), rect.width / 2, rect.height / 2, ink, .lineWidth)
            }
            else if .round
            {
                painter.drawRoundRect(rect, radius, radius, ink, .lineWidth)
            }
            else
            {
                painter.drawRect(rect, ink, .lineWidth)
            }
        }

        .paintText(painter, rect, theme, zoom)
    }

    private mtd paintText(painter: *Painter, bounds: Math.Rectangle, theme: *Theme, zoom: f32)
    {
        let rect = .textBounds(bounds)
        if .text.isEmpty()
        {
            if not .equation.isEmpty()
            {
                var box = rect
                box.applyPadding(.inset * zoom)
                let size = Math.clamp(.size, 1, 160) * 4 / 3 * zoom
                .equation.paint(painter, box, theme, size, Color.fromArgb(.color), clip: not .rotation)
            }

            return
        }

        var font = CellFont{size: Math.clamp(.size, 1, 160)}
        font.resolveFamily(.fontName)
        var format: RichStringFormat
        format.font       = cellRunFamily(ref font, theme, zoom)
        format.palette[0] = Color.fromArgb(.color)
        for color, index in .palette where color
        {
            format.palette[index + 1] = Color.fromArgb(color)
        }

        format.horzAlignment = .horizontal
        format.vertAlignment = .vertical
        format.flags         = .wrap ? .WordWrap : .Default
        if not .rotation and .wrap
        {
            format.flags |= .Clip
        }

        let actualHeight     = format.font.regular!.height
        let maxVerticalInset = Math.max((rect.height - actualHeight) * 0.5, 0)
        let top              = Math.min(.inset.y * zoom, maxVerticalInset)
        let bottom           = Math.min(.inset.w * zoom, maxVerticalInset)
        var left             = .inset.x * zoom
        var right            = .inset.z * zoom
        if rect.height < actualHeight * 2 and not Utf8.contains(.text.text, '\n'_u8)
        {
            // A one-line control can use the implicit padding when the installed font is wider.
            if (.insetMask & 5) != 5
            {
                var natural = format
                natural.flags         = .Default
                natural.horzAlignment = .Left
                .text.compute()
                Painter.computeLayout({0, 0, Math.max(rect.width, 4096), actualHeight * 2}, ref .text, natural)
                let needed        = Math.max(.text.boundRect.width + 2 - (rect.width - left - right), 0)
                let flexibleLeft  = (.insetMask & 1) == 0 ? left : 0
                let flexibleRight = (.insetMask & 4) == 0 ? right : 0
                let flexible      = flexibleLeft + flexibleRight
                if flexible > 0
                {
                    let trim = Math.min(needed / flexible, 1)
                    left  -= flexibleLeft * trim
                    right -= flexibleRight * trim
                }
            }

            format.flags = .rotation or not .wrap ? .Default : .Clip
        }

        let box = Math.Rectangle{rect.x + left, rect.y + top, rect.width - left - right, rect.height - top - bottom}
        if not box.isEmpty()
        {
            painter.drawRichString(box, ref .text, format, forceCompute: true)
        }
    }
}
