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
    horizontal:  StringHorzAlignment
    vertical:    StringVertAlignment
    link:        String

    present:  bool
    textRuns: u32
}

private func shapeHexColor(source: string)->u32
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

    if shape.diamond or
       shape.triangle or
       shape.octagon or
       shape.lineShape or
       shape.geometryKind == "rightBrace" or
       shape.star4 or
       shape.star5 or
       shape.wedgeRectCallout or
       not shape.clipPolygon.isEmpty()
    {
        return result
    }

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
    return result
}

impl WorksheetShape
{
    private mtd textPalette(color: u32)->u32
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
        return #sizeof(WorksheetShape) + 2 * (.text.text.count + .fontName.count + .link.count + .textRuns * #sizeof(RichSpan)) +
               .gradient.stops.count * #sizeof(GradientStop) + .equation.retainedBytes()
    }

    mtd const visualBounds(rect: Math.Rectangle)->Math.Rectangle
    {
        if not .rotation
        {
            return rect
        }

        let radians = Math.Angle.fromDegrees(.rotation).radians
        let sin     = Math.abs(Math.sin(radians))
        let cos     = Math.abs(Math.cos(radians))
        let width   = rect.width * cos + rect.height * sin
        let height  = rect.width * sin + rect.height * cos
        return {rect.horzCenter() - width * 0.5, rect.vertCenter() - height * 0.5, width, height}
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

    mtd paint(painter: *Painter, rect: Math.Rectangle, theme: *Theme, zoom = 1.0_f32)
    {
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

        let radius = Math.min(rect.width, rect.height) / 6
        if .fill or not .gradient.stops.isEmpty()
        {
            let ink = .gradient.stops.isEmpty() ? Brush.createSolid(Color.fromArgb(.fill)) : .gradient.brush(rect)
            if .ellipse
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
            if .ellipse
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
        if not .rotation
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

            format.flags = .rotation ? .Default : .Clip
        }

        let box = Math.Rectangle{rect.x + left, rect.y + top, rect.width - left - right, rect.height - top - bottom}
        if not box.isEmpty()
        {
            painter.drawRichString(box, ref .text, format, forceCompute: true)
        }
    }
}
