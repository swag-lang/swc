#global internal
#global namespace Viewers.Xlsx

using Core, Gui, Pixel

struct WorksheetShape
{
    text:        RichString
    fontName:    String
    size:        f32 = 11
    color:       u32 = 0xFF000000
    fill:        u32
    line:        u32
    lineWidth:   f32
    inset:       Math.Vector4
    round:       bool
    ellipse:     bool
    horizontal: StringHorzAlignment
    vertical:   StringVertAlignment
    link:        String

    present:     bool
    textRuns:    u32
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

    if shape.diamond or shape.triangle or shape.octagon or shape.lineShape or shape.rightBrace or
       shape.star4 or shape.star5 or shape.wedgeRectCallout or not shape.clipPolygon.isEmpty()
    {
        return result
    }

    result.round = shape.round
    result.ellipse = shape.ellipse
    result.fill = shapeHexColor(shape.fill)
    result.line = shapeHexColor(shape.line)
    result.lineWidth = shape.lineWidth
    result.inset = shape.inset
    result.vertical = shape.centered ? .Center : shape.bottomed ? .Bottom : .Top
    switch shape.textAlign.toString()
    {
    case "center", "ctr": result.horizontal = .Center
    case "right", "r":    result.horizontal = .Right
    default:              result.horizontal = .Left
    }

    let defaultColor = shapeHexColor(shape.textColor)
    if defaultColor
    {
        result.color = defaultColor
    }

    var scan = Package.Scanner.create(source)
    var token: Package.Token
    var run: RichStyle
    var insideBody = false
    var insideText = false
    var insideProperties = false
    var haveSize = false
    var haveColor = false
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
            else if token.isElement("txBody")
            {
                insideBody = not token.empty
            }
            else if insideBody and token.isElement("p") and not result.text.isEmpty()
            {
                result.text.append("\n")
            }
            else if insideBody and token.isElement("r")
            {
                run = {}
            }
            else if insideBody and (token.isElement("rPr") or token.isElement("defRPr"))
            {
                insideProperties = not token.empty
                run.bold   = token.attribute("b") == "1" or token.attribute("b") == "true"
                run.italic = token.attribute("i") == "1" or token.attribute("i") == "true"
                let under  = token.attribute("u")
                run.underline = under == "dbl" ? .DoubleUnderline : under == "sng" ? .Underline : .None
                if not haveSize
                {
                    if let size = token.attribute("sz")
                    {
                        let points = catch StrConv.toU32(size) orelse 0
                        if points
                        {
                            result.size = cast(f32, points) / 100
                            haveSize = true
                        }
                    }
                }
            }
            else if insideProperties and token.isElement("latin") and result.fontName.isEmpty()
            {
                result.fontName = style.fontFamily(token.attribute("typeface") orelse "")
            }
            else if insideProperties and token.isElement("solidFill") and not token.empty and not haveColor
            {
                let color = readDrawingSolidFill(ref scan, theme)
                if color
                {
                    result.color = color
                    haveColor = true
                }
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

    result.present = result.fill != 0 or result.line != 0 or not result.text.isEmpty()
    return result
}

impl WorksheetShape
{
    mtd const readingBytes()->u64
    {
        return #sizeof(WorksheetShape) + 2 * (.text.text.count + .fontName.count + .link.count + .textRuns * #sizeof(RichSpan))
    }

    mtd paint(painter: *Painter, rect: Math.Rectangle, theme: *Theme)
    {
        let radius = Math.min(rect.width, rect.height) / 6
        if .fill
        {
            let ink = Color.fromArgb(.fill)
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
            return
        }

        var font = CellFont{size: Math.clamp(.size, 1, 160)}
        font.resolveFamily(.fontName)
        var format: RichStringFormat
        format.font = cellRunFamily(ref font, theme, painter.renderer().fontCache())
        format.palette[0] = Color.fromArgb(.color)
        format.horzAlignment = .horizontal
        format.vertAlignment = .vertical
        format.flags = .WordWrap | .Clip
        let actualHeight = format.font.regular!.height
        let maxVerticalInset = Math.max((rect.height - actualHeight) * 0.5, 0)
        let top = Math.min(.inset.y, maxVerticalInset)
        let bottom = Math.min(.inset.w, maxVerticalInset)
        let box = Math.Rectangle{rect.x + .inset.x, rect.y + top, rect.width - .inset.x - .inset.z, rect.height - top - bottom}
        if not box.isEmpty()
        {
            painter.drawRichString(box, ref .text, format, forceCompute: true)
        }
    }
}
