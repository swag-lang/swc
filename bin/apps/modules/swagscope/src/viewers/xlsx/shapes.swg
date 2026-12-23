#global internal
#global namespace Viewers.Xlsx

using Core, Gui, Pixel

enum ArrowHead
{
    Triangle
    Stealth
    Diamond
    Oval
    Open
}

// One paragraph of a text whose paragraphs differ in size, alignment or face.
struct WorksheetParagraph
{
    text:       RichString
    fontName:   String
    size:       f32
    horizontal: StringHorzAlignment
}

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
    heads:       [2] ArrowHead
    headLengths: [2] f32         // The length of each head, or 0 for the usual one.
    dashes:      Array!{f32}     // Marks and gaps of the stroke, in line widths.
    roundDashes: bool
    bitmap:      ShapeBitmap     // A picture or pattern over the fill.
    paragraphs:  Array!{WorksheetParagraph}     // Replaces `text` while painting when its paragraphs differ.
    turn:        f32             // The rotation of the text inside its box, in degrees.
    horizontal:  StringHorzAlignment
    vertical:    StringVertAlignment
    link:        String
    outline:     Pptx.ShapeGeometry     // The paths of any other preset or custom outline, in pixels of `outlineSize`.
    outlineSize: Math.Vector2

    present:   bool
    isPicture: bool     // The drawing is a picture, and its bitmap fills the frame.
    limited:   bool     // Part of the drawing is left out or approximated.
    textRuns:  u32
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

// The marks and gaps of a preset dash, in line widths, as Excel and Calc draw them.
private func presetDashes(name: string)->Array!{f32}
{
    var result: #returntype
    switch name
    {
    case "dash":          result = [4, 3]
    case "dot":           result = [1, 3]
    case "sysDash":       result = [3, 1]
    case "sysDot":        result = [1, 1]
    case "dashDot":       result = [4, 3, 1, 3]
    case "lgDash":        result = [8, 3]
    case "lgDashDot":     result = [8, 3, 1, 3]
    case "lgDashDotDot":  result = [8, 3, 1, 3, 1, 3]
    case "sysDashDot":    result = [3, 1, 1, 1]
    case "sysDashDotDot": result = [3, 1, 1, 1, 1, 1]
    }

    return result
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
    result.readPaint(source, ref shape, theme)
    result.round    = shape.round
    result.ellipse  = shape.ellipse
    result.fill     = shapeHexColor(shape.fill)
    result.line     = shapeHexColor(shape.line)
    result.rotation = shape.rotation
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
    var token:      Package.Token
    var run:        RichStyle
    var paragraph:  RichStyle
    var insideBody       = false
    var insideText       = false
    var insideProperties = false
    var haveSize         = false
    var haveAlignment    = false
    var paragraphs: Array!{WorksheetParagraph}
    var runFace:    String
    var runSize          = 0.0_f32
    var sizeScale        = 1.0_f32
    let baseAlignment    = result.horizontal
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
                if result.bitmap.wanted() and (not paint.fill or not result.bitmap.pattern.isEmpty())
                {
                    // The bitmap replaces the fill of the shape's style.
                    result.fill = 0
                }
                else if paint.fill or paint.noFill
                {
                    result.fill = paint.fill
                }

                if paint.line or paint.noLine
                {
                    result.line = paint.line
                }

                result.gradient = #move paint.gradient
            }
            else if token.isElement("txBody")
            {
                insideBody = not token.empty
            }
            else if insideBody and token.isElement("bodyPr")
            {
                switch token.attribute("vert") orelse "horz"
                {
                case "horz":           break
                case "vert", "eaVert": result.turn = 90
                case "vert270":        result.turn = 270
                default:               result.limited = true
                }

                result.wrap = token.attribute("wrap") != "none"
            }
            else if insideBody and token.isElement("normAutofit")
            {
                let scale = catch StrConv.toU32(token.attribute("fontScale") orelse "") orelse 100_000
                sizeScale = cast(f32, Math.clamp(scale, 10_000, 100_000)) / 100_000
            }
            else if insideBody and token.isElement("pPr")
            {
                if let alignment = token.attribute("algn")
                {
                    let side: StringHorzAlignment = alignment == "ctr" ? .Center : alignment == "r" ? .Right : .Left
                    result.limited = result.limited or alignment == "just" or alignment == "dist"
                    if not haveAlignment
                    {
                        result.horizontal = side
                        haveAlignment     = true
                    }

                    if not paragraphs.isEmpty()
                    {
                        paragraphs[paragraphs.count - 1].horizontal = side
                    }
                }
            }
            else if insideBody and token.isElement("buChar") and not paragraphs.isEmpty()
            {
                let mark = Format.toString("% ", token.attribute("char") orelse "•")
                result.text.append(mark)
                paragraphs[paragraphs.count - 1].text.append(mark)
            }
            else if insideBody and (token.isElement("buAutoNum") or token.isElement("buBlip"))
            {
                result.limited = true
            }
            else if insideBody and token.isElement("p")
            {
                if not result.text.isEmpty()
                {
                    result.text.append("\n")
                }

                paragraph = {}
                run       = paragraph
                runSize   = 0
                runFace.clear()
                paragraphs.add(WorksheetParagraph{horizontal: baseAlignment})
            }
            else if insideBody and token.isElement("r")
            {
                run     = paragraph
                runSize = 0
                runFace.clear()
            }
            else if insideBody and (token.isElement("rPr") or token.isElement("defRPr") or token.isElement("endParaRPr"))
            {
                if let size = token.attribute("sz")
                {
                    runSize = cast(f32, catch StrConv.toU32(size) orelse 0) / 100
                }

                if token.isElement("endParaRPr")
                {
                    // The size of the paragraph mark holds the height of an empty line.
                    if not paragraphs.isEmpty() and paragraphs[paragraphs.count - 1].text.isEmpty()
                    {
                        paragraphs[paragraphs.count - 1].size = runSize
                    }

                    continue
                }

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
            else if insideProperties and token.isElement("latin")
            {
                runFace = style.fontFamily(token.attribute("typeface") orelse "")
                if result.fontName.isEmpty()
                {
                    result.fontName = runFace
                }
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
                if not paragraphs.isEmpty()
                {
                    paragraphs[paragraphs.count - 1].text.append("\n")
                }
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
            if not paragraphs.isEmpty()
            {
                let item = ref paragraphs[paragraphs.count - 1]
                if item.text.text.count == 0 or item.size == 0
                {
                    item.size     = runSize
                    item.fontName = runFace
                }
                else if runSize and
                        Latin1.trim(token.text).count and
                        (runSize != item.size or runFace != item.fontName)
                {
                    // One paragraph takes the size and the face of its first run.
                    result.limited = true
                }

                item.text.append(token.text, run)
            }
        }
    }

    result.size *= sizeScale
    var mixed = false
    for ref item in paragraphs
    {
        item.size = item.size ? item.size * sizeScale : result.size
        mixed     = mixed or
                    item.size != result.size or
                    item.horizontal != result.horizontal or
                    (not item.fontName.isEmpty() and item.fontName != result.fontName)
    }

    if mixed
    {
        result.paragraphs = #move paragraphs
    }

    if result.fontName.isEmpty()
    {
        result.fontName = theme.minorFont
    }

    result.present = result.fill != 0 or
                     not result.gradient.stops.isEmpty() or
                     result.line != 0 or
                     not result.text.isEmpty() or
                     not result.equation.isEmpty() or
                     result.bitmap.wanted()
    result.mirror(shape.flipHorizontal, shape.flipVertical)
    return result
}

impl WorksheetShape
{
    // Keeps the paths of an outline that a rectangle, a rounded rectangle or an ellipse does not draw.
    private mtd readOutline(shape: *const Pptx.SlideShape)
    {
        .limited     = (shape.omissions & Pptx.SlideOmission.Paint) != 0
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
            .limited = .limited or
                       (shape.connector and
                        not shape.connectorLine and
                        not shape.bentConnector and
                        not shape.isCurvedConnector())
            return
        }

        let boxed = shape.geometryKind == "rect" or
                    shape.geometryKind == "ellipse" or
                    (shape.geometryKind == "roundRect" and shape.adjustments.isEmpty())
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

    // Reads the stroke, the heads and the bitmap of the drawing, and notes the effects that are left out.
    private mtd readPaint(source: string, shape: *const Pptx.SlideShape, theme: *const Package.OfficeTheme)
    {
        // The size of a head in line widths.
        func reach(value: maybe string)->f32
        {
            let size = value orelse "med"
            return size == "sm" ? 2 : size == "lg" ? 5 : 3
        }

        .isPicture = shape.picture
        .lineWidth = Math.clamp(shape.lineWidth, 0.25, 48)
        if not shape.blipId.isEmpty()
        {
            .bitmap.link   = shape.blipId
            .bitmap.crop   = shape.blipCrop
            .bitmap.inset  = shape.fillRect
            .bitmap.alpha  = shape.blipAlpha
            .bitmap.tiled  = shape.blipTile
            .bitmap.offset = shape.tileOffset
            .bitmap.scale  = shape.tileScale
            .bitmap.mirror = shape.tileFlip
            .bitmap.align  = shape.tileAlign
        }

        var scan      = Package.Scanner.create(source)
        var token: Package.Token
        var heads: [2] Math.Vector2
        var inside    = false
        var inBlip    = false
        var inLine    = false
        var inEffects = false
        while scan.next(ref token)
        {
            if token.isElement("spPr")
            {
                inside = token.kind == .Start and not token.empty
            }
            else if token.isElement("txBody") or token.isElement("style")
            {
                break
            }
            else if token.isElement("ln") and inside
            {
                inLine = token.kind == .Start and not token.empty
                if token.kind == .Start
                {
                    if let width = token.attribute("w")
                    {
                        .lineWidth = Math.clamp(cast(f32, catch StrConv.toU32(width) orelse 9525) / 9525, 0.25, 48)
                    }

                    .roundDashes = token.attribute("cap") == "rnd"
                    .limited     = .limited or (token.attribute("cmpd") orelse "sng") != "sng"
                }
            }
            else if token.isElement("blip")
            {
                inBlip = token.kind == .Start and not token.empty
            }
            else if token.isElement("effectLst")
            {
                inEffects = token.kind == .Start and not token.empty
            }
            else if token.kind != .Start
            {
                continue
            }
            else if inEffects or token.isElement("effectDag") or token.isElement("grpFill")
            {
                .limited = true
            }
            else if token.isElement("bevelT") or
                    token.isElement("bevelB") or
                    (token.isElement("sp3d") and token.attribute("extrusionH") != null)
            {
                .limited = true
            }
            else if inBlip
            {
                .limited = .limited or
                           token.isElement("duotone") or
                           token.isElement("grayscl") or
                           token.isElement("biLevel") or
                           token.isElement("clrChange") or
                           (token.isElement("lum") and not token.attributes.isEmpty())
            }
            else if inside and not inLine and token.isElement("pattFill") and not token.empty
            {
                .bitmap = readPatternFill(ref scan, theme, token.attribute("prst") orelse "pct50")
            }
            else if not inLine
            {
                continue
            }
            else if token.isElement("prstDash")
            {
                .dashes = presetDashes(token.attribute("val") orelse "")
            }
            else if token.isElement("ds")
            {
                let mark = catch StrConv.toU32(token.attribute("d") orelse "") orelse 100_000
                let gap  = catch StrConv.toU32(token.attribute("sp") orelse "") orelse 100_000
                if .dashes.count < 32
                {
                    .dashes.add(Math.clamp(cast(f32, mark) / 100_000, 0.05, 1000))
                    .dashes.add(Math.clamp(cast(f32, gap) / 100_000, 0.05, 1000))
                }
            }
            else if token.isElement("gradFill") or token.isElement("pattFill")
            {
                .limited = true
            }
            else if token.isElement("headEnd") or token.isElement("tailEnd")
            {
                let end  = token.isElement("tailEnd") ? 1_u64 : 0
                let kind = token.attribute("type") orelse "none"
                if kind != "none"
                {
                    heads[end]  = {reach(token.attribute("w")), reach(token.attribute("len"))}
                    .heads[end] = kind == "stealth" ? .Stealth :
                                  kind == "diamond" ? .Diamond :
                                  kind == "oval" ? .Oval :
                                  kind == "arrow" ? .Open :
                                  .Triangle
                }
            }
        }

        if .roundDashes
        {
            // A round cap reaches half a line width past each end of its mark.
            for index in .dashes.count
            {
                .dashes[index] = (index & 1) == 0 ? Math.max(.dashes[index] - 1, 0.05) : .dashes[index] + 1
            }
        }

        // Heads keep a readable size on a thin line.
        let unit = Math.max(.lineWidth, 2)
        for head, index in heads
        {
            .arrows[index]      = head.x * unit
            .headLengths[index] = head.y * unit
        }
    }

    // Reflects the drawing inside its box, before its rotation. Text keeps its reading direction.
    mtd mirror(horizontal, vertical: bool)
    {
        for direction in 2 where direction ? vertical : horizontal
        {
            .bitmap.flipped[direction] = not .bitmap.flipped[direction]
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
               .outlineBytes() + .gradient.stops.count * #sizeof(GradientStop) + .equation.retainedBytes() +
               .paragraphs.count * (#sizeof(WorksheetParagraph) + #sizeof(RichSpan)) + 2 * (.paragraphs.isEmpty() ? 0 : .text.text.count)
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

    private mtd const strokePen(zoom: f32)->Pen
    {
        var pen = Pen.createSolid(Color.fromArgb(.line), Math.max(.lineWidth * zoom, 0.5))
        pen.begCapStyle = .roundDashes ? .Round : .None
        pen.endCapStyle = pen.begCapStyle
        if not .dashes.isEmpty()
        {
            pen.dashStyle = .Pattern
            pen.pattern   = .dashes
            if .roundDashes
            {
                pen.dashBegCapStyle = .Round
                pen.dashEndCapStyle = .Round
            }
        }

        return pen
    }

    // Draws a head whose tip points along `along`, and returns how much of the stroke it replaces.
    private mtd const paintHead(painter: *Painter, tip, along: Math.Vector2, index: u64, zoom: f32)->f32
    {
        let ink   = Brush.createSolid(Color.fromArgb(.line))
        let half  = .arrows[index] * zoom / 2
        let depth = (.headLengths[index] ? .headLengths[index] : .arrows[index]) * zoom
        func place(tip, along: Math.Vector2, back, side: f32)->Math.Vector2 => {tip.x - along.x * back - along.y * side, tip.y - along.y * back + along.x * side}

        switch .heads[index]
        {
        case .Triangle:
            var head = [tip, place(tip, along, depth, half), place(tip, along, depth, -half)]
            painter.fillPolygon(head[until head.count], ink)
            return depth * 0.8

        case .Stealth:
            var path: LinePath
            for corner, at in [tip, place(tip, along, depth, half), place(tip, along, depth * 0.6, 0), place(tip, along, depth, -half)]
            {
                if at
                {
                    path.lineTo(corner.x, corner.y)
                }
                else
                {
                    path.start(corner.x, corner.y)
                }
            }

            path.close()
            painter.fillPath(ref path, ink)
            return depth * 0.5

        case .Diamond:
            var head = [place(tip, along, -depth / 2, 0), place(tip, along, 0, half), place(tip, along, depth / 2, 0), place(tip, along, 0, -half)]
            painter.fillPolygon(head[until head.count], ink)
            return 0

        case .Oval:
            painter.pushTransform()
            let pivot = painter.transform().transformPoint(tip)
            painter.rotateTransform(Math.Angle.fromRadians(Math.atan2(along.y, along.x)), pivot.x, pivot.y)
            painter.fillEllipse(tip.x, tip.y, depth / 2, half, ink)
            painter.popTransform()
            return 0

        case .Open:
            let width = Math.max(.lineWidth * zoom, 0.5)
            var pen   = Pen.createSolid(Color.fromArgb(.line), width)
            pen.begCapStyle = .None
            pen.endCapStyle = .None
            var path: LinePath
            let inner = place(tip, along, width * 0.6, 0)
            let first = place(tip, along, depth, half)
            let last  = place(tip, along, depth, -half)
            path.start(first.x, first.y)
            path.lineTo(inner.x, inner.y)
            path.lineTo(last.x, last.y)
            painter.drawPath(ref path, pen)
            return width
        }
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

        painter.drawLine(stroke[0].x, stroke[0].y, stroke[1].x, stroke[1].y, ink, Math.max(.lineWidth * zoom, 0.5))
    }

    private mtd const inkBrush(rect: Math.Rectangle)->Brush => .gradient.stops.isEmpty() ? Brush.createSolid(Color.fromArgb(.fill)) : .gradient.brush(rect)

    private mtd const paintOutline(painter: *Painter, rect: Math.Rectangle, zoom: f32, texture: Texture)
    {
        let scale = .outlineScale(rect)
        for ref path in .outline.paths
        {
            // The stroke stops inside each head, whose tip stays on the saved end.
            let stroked = path.stroked and .line != 0 and .lineWidth > 0
            var cuts: [2] Math.Vector2
            for width, index in .arrows where width > 0 and stroked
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
                if length > 0
                {
                    let along = Math.Vector2{deltaX / length, deltaY / length}
                    let cut   = Math.min(.paintHead(painter, tip, along, index, zoom), length)
                    cuts[index] = {-along.x * cut, -along.y * cut}
                }
            }

            var contours: LinePathList
            var contour:  maybe *LinePath
            for ref command, at in path.commands
            {
                let last = at + 1 == path.commands.count
                let x    = rect.x + command.target.x * scale.x + (at ? 0 : cuts[0].x) + (last ? cuts[1].x : 0)
                let y    = rect.y + command.target.y * scale.y + (at ? 0 : cuts[0].y) + (last ? cuts[1].y : 0)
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

            if path.fill != .None and (.fill or not .gradient.stops.isEmpty() or .bitmap.shown)
            {
                if .fill or not .gradient.stops.isEmpty()
                {
                    painter.fillPath(ref contours, .inkBrush(rect), .EvenOdd)
                }

                if .bitmap.shown
                {
                    painter.fillPath(ref contours, .bitmap.brush(texture, rect), .EvenOdd)
                }

                if path.fill != .Normal
                {
                    // A shaded face of a solid preset mixes black or white into the same fill.
                    let base   = path.fill == .Darken or path.fill == .DarkenLess ? 0_u32 : 0xFFFFFF
                    let weight = path.fill == .Darken or path.fill == .Lighten ? 0x66000000_u32 : 0x33000000
                    painter.fillPath(ref contours, Color.fromArgb(weight | base), .EvenOdd)
                }
            }

            if stroked
            {
                painter.drawPath(ref contours, .strokePen(zoom))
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

    mtd paint(painter: *Painter, bounds: Math.Rectangle, theme: *Theme, zoom = 1.0_f32, texture = Texture{})
    {
        let rect = bounds
        if .rotation
        {
            let pivot = painter.transform().transformPoint(Math.Vector2{rect.horzCenter(), rect.vertCenter()})
            let reach = .line ? .lineWidth * zoom : 0
            let clip  = .visualBounds(rect)
            painter.pushClippingRect({clip.x - reach, clip.y - reach, clip.width + 2 * reach, clip.height + 2 * reach})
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
            .paintOutline(painter, rect, zoom, texture)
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
        for layer in 2 where layer ? .bitmap.shown : .fill != 0 or not .gradient.stops.isEmpty()
        {
            let ink = layer ? .bitmap.brush(texture, rect) : .inkBrush(rect)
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
            let pen = .strokePen(zoom)
            if not .corners.isEmpty()
            {
                painter.drawPath(ref outline, pen)
            }
            else if .ellipse
            {
                painter.drawEllipse(rect.horzCenter(), rect.vertCenter(), rect.width / 2, rect.height / 2, pen)
            }
            else if .round
            {
                painter.drawRoundRect(rect, radius, radius, pen)
            }
            else
            {
                painter.drawRect(rect, pen)
            }
        }

        .paintText(painter, rect, theme, zoom)
    }

    private mtd paintText(painter: *Painter, bounds: Math.Rectangle, theme: *Theme, zoom: f32)
    {
        var rect = .textBounds(bounds)
        if .turn
        {
            // The text lies along the other side of its box.
            let pivot = painter.transform().transformPoint(Math.Vector2{rect.horzCenter(), rect.vertCenter()})
            painter.pushTransform()
            painter.rotateTransform(Math.Angle.fromDegrees(.turn), pivot.x, pivot.y)
            rect = {rect.horzCenter() - rect.height / 2, rect.vertCenter() - rect.width / 2, rect.height, rect.width}
        }

        defer
        {
            if .turn
            {
                painter.popTransform()
            }
        }

        let turned = .rotation != 0 or .turn != 0
        if .text.isEmpty()
        {
            if not .equation.isEmpty()
            {
                var box = rect
                box.applyPadding(.inset * zoom)
                let size = Math.clamp(.size, 1, 160) * 4 / 3 * zoom
                .equation.paint(painter, box, theme, size, Color.fromArgb(.color), clip: not turned)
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
        if not turned and .wrap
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

            format.flags = turned or not .wrap ? .Default : .Clip
        }

        let box = Math.Rectangle{rect.x + left, rect.y + top, rect.width - left - right, rect.height - top - bottom}
        if not .paragraphs.isEmpty()
        {
            .paintParagraphs(painter, box, theme, zoom, format)
        }
        else if not box.isEmpty()
        {
            painter.drawRichString(box, ref .text, format, forceCompute: true)
        }
    }

    // Stacks paragraphs that each have their own size, face and alignment.
    private mtd paintParagraphs(painter: *Painter, box: Math.Rectangle, theme: *Theme, zoom: f32, base: RichStringFormat)
    {
        if box.isEmpty()
        {
            return
        }

        var formats: Array!{RichStringFormat}
        var heights: Array!{f32}
        var total = 0.0_f32
        for ref item in .paragraphs
        {
            var font = CellFont{size: Math.clamp(item.size, 1, 160)}
            font.resolveFamily(item.fontName.isEmpty() ? .fontName : item.fontName)
            var format = base
            format.font          = cellRunFamily(ref font, theme, zoom)
            format.horzAlignment = item.horizontal
            format.vertAlignment = .Top
            format.flags         = .wrap ? .WordWrap : .Default
            var height = format.font.regular!.height
            if not item.text.isEmpty()
            {
                item.text.compute()
                Painter.computeLayout({0, 0, box.width, 16384}, ref item.text, format)
                height = Math.max(item.text.boundRect.height, height)
            }

            formats.add(format)
            heights.add(height)
            total += height
        }

        var top = box.y
        if .vertical == .Center
        {
            top += (box.height - total) / 2
        }
        else if .vertical == .Bottom
        {
            top += box.height - total
        }

        for ref item, index in .paragraphs
        {
            if not item.text.isEmpty()
            {
                painter.drawRichString({box.x, top, box.width, heights[index]}, ref item.text, formats[index], forceCompute: true)
            }

            top += heights[index]
        }
    }
}
