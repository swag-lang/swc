#global internal
#global namespace Viewers.Docx

using Core

// How a drawing takes part in the text around it.
enum DrawingFlow
{
    Inline     // It stands in the line like a character.
    Layer      // It lies over or under the text.
    Float      // The text runs beside it.
    Block      // The text stops above it and goes on below it.
}

// The text boxes inside other text boxes that are read.
private const MaxTextBoxDepth = 3

// The parts of a `w:drawing`, `w:pict` or `w:object` that decide where it stands and what draws it.
struct AnchoredShape
{
    start:           u64      // Where the element starts in the source being read.
    isLegacy:        bool     // VML, which states its geometry in style declarations.
    isAnchor:        bool
    isShape:         bool     // One `wps:wsp`, or one VML shape.
    isGroup:         bool     // A `wpg:wgp` group or a `wpc:wpc` canvas.
    isRule:          bool     // A VML rectangle that Word draws as a horizontal rule.
    behind:          bool
    wrap:            string       = ""     // The local name of the `wp:wrap…` element.
    distance:        [4] s64     // EMU kept clear above, to the right, below and to the left.
    axis:            u8          // 1 inside `wp:positionH` and 2 inside `wp:positionV`.
    field:           u8          // 1 for the `wp:posOffset` and 2 for the `wp:align` text that follows.
    horizontalFrom:  String
    verticalFrom:    String
    horizontalAlign: String
    verticalAlign:   String
    horizontal:      s64     // EMU.
    vertical:        s64
    chartId:         String
    crop:            Math.Vector4     // `a:srcRect` left, top, right and bottom as signed fractions.
    rotation:        f32              // The turn of a picture, in degrees.
    fill:            String           // The paint of a VML shape.
    line:            String
    lineWidth:       f32
    insets:          Math.Vector4 = {9.6, 4.8, 9.6, 4.8}     // Of a VML text box, in pixels: left, top, right and bottom.
    boxDepth:        u64     // Nesting of `w:txbxContent`, whose markup is not read as part of the drawing.
    boxStart:        u64
    boxes:           Array!{String}     // The content of each text box, in document order.
    limited:         bool
}

// A drawing that waits for the paragraph that anchors it to be written.
struct PendingDrawing
{
    html:  String     // Its distance from the flow is the `DrawingTopMarker`.
    top:   f64        // Pixels from the top of the paragraph's text.
    apart: bool       // It leaves the flow, so its distance does not join the margin of the block before it.
}

private const DrawingTopMarker = "{{SWAGSCOPE_DRAWING_TOP}}"

// The pixels of a length in English metric units.
private func emuPixels(emu: s64)->String
{
    return pixels(cast(f64, emu) / 9525)
}

private func pixels(value: f64)->String
{
    let numbers: Globalization.NumberFormatInfo
    return numbers.format(value, 2)
}

private func emuAttribute(token: *const Package.Token, name: string)->s64
{
    let value = catch StrConv.toS64(token.attribute(name) orelse "") orelse 0
    return Math.clamp(value, -100_000_000_s64, 100_000_000)
}

// The pixels of a CSS length in a VML style.
private func legacyLength(value: string)->f64
{
    var count = value.count
    while count and (Latin1.isLetter(value[count - 1]) or value[count - 1] == '%'_u8)
    {
        count -= 1
    }

    let number = catch StrConv.toF64(value[0 until count]) orelse 0.0
    if not Math.isFinite(number) or Math.abs(number) > 100_000
    {
        return 0
    }

    switch value[count to]
    {
    case "pt": return number * 96 / 72
    case "in": return number * 96
    case "cm": return number * 96 / 2.54
    case "mm": return number * 96 / 25.4
    case "pc": return number * 16
    case "px": return number
    }

    return number
}

// The `RRGGBB` value of a VML color, such as `#4472c4 [3204]` or `red`, else nothing.
private func legacyColor(value: string)->String
{
    let name = Tokenize.prefixToWhitespace(value)
    if name.count == 7 and name[0] == '#'_u8 and Package.isRgbHex(name[1 to])
    {
        return String.from(name[1 to])
    }

    if name.count == 4 and name[0] == '#'_u8
    {
        var wide: String
        for digit in name[1 to]
        {
            wide += digit
            wide += digit
        }

        return Package.isRgbHex(wide) ? wide : String{}
    }

    switch name
    {
    case "white":  return "FFFFFF"
    case "black":  return "000000"
    case "red":    return "FF0000"
    case "yellow": return "FFFF00"
    case "blue":   return "0000FF"
    case "green":  return "008000"
    case "silver": return "C0C0C0"
    case "gray":   return "808080"
    }

    return {}
}

// Renames the Word shapes of a drawing to the names of a slide, whose reader draws the same DrawingML. Each text box
// becomes the text `#box:N#` with its position among the text boxes, because its content is read apart.
private func slideMarkup(source: string, width, height: s64)->String
{
    var result: String
    var scan           = Package.Scanner.create(source)
    var token:  Package.Token
    var at             = 0_u64
    var depth          = 0_u64
    var boxes          = 0_u64
    var hasBox         = false
    var tag:    string = "p:sp"
    for
    {
        let before = scan.offset
        if not scan.next(ref token)
        {
            break
        }

        if token.isElement("txbxContent") and token.kind != .Text
        {
            if token.kind == .Start and not token.empty
            {
                if not depth
                {
                    result += source[at until before]
                    hasBox = true
                }

                depth += 1
            }
            else if token.kind == .End and depth
            {
                depth -= 1
                if not depth
                {
                    at = scan.offset
                }
            }

            continue
        }

        if depth or token.kind == .Text
        {
            continue
        }

        let opens = token.kind == .Start
        if token.isElement("wsp")
        {
            result += source[at until before]
            if opens
            {
                // Word writes a connector as a shape that has connector properties or the outline of a line.
                let end   = Utf8.indexOf(source, ":wsp>", scan.offset)
                let shape = source[scan.offset until Math.min(end, source.count)]
                let line  = Utf8.contains(shape, "cNvCnPr") or
                            Utf8.contains(shape, "prst=\"line\"") or
                            Utf8.contains(shape, "Connector")
                tag    = line ? "p:cxnSp" : "p:sp"
                hasBox = false
            }

            result += opens ? "<" : "</"
            result += tag
            result += ">"
            at     = scan.offset
        }
        else if token.isElement("wgp") or token.isElement("wpc")
        {
            result += source[at until before]
            result += opens ? "<p:grpSp>" : "</p:grpSp>"
            if opens and token.isElement("wpc")
            {
                // A canvas places its shapes in its own box.
                result += Format.toString("<p:grpSpPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"%\" cy=\"%\"/><a:chOff x=\"0\" y=\"0\"/><a:chExt cx=\"%\" cy=\"%\"/></a:xfrm></p:grpSpPr>",
                                          width,
                                          height,
                                          width,
                                          height)
            }

            at = scan.offset
        }
        else if token.isElement("bodyPr")
        {
            if opens
            {
                result += source[at until before]
                result += "<p:txBody>"
                at     = before
            }

            if not opens or token.empty
            {
                result += source[at until scan.offset]
                if hasBox
                {
                    result += Format.toString("<a:p><a:r><a:t>#box:%#</a:t></a:r></a:p>", boxes)
                    boxes  += 1
                    hasBox = false
                }

                result += "</p:txBody>"
                at     = scan.offset
            }
        }
    }

    result += source[at to]
    return result
}

// Block markup that can stand inside a paragraph, where the HTML parser would close the paragraph at a `p` or `div`.
// Nothing when the markup has a table, a list or a heading, which need a block around them.
private func inlineMarkup(html: string)->String
{
    for tag in ["<table", "<ul", "<ol", "<li", "<h1", "<h2", "<h3", "<h4", "<h5", "<h6", "<hr"] where Utf8.contains(html, tag)
    {
        return {}
    }

    var result = String.from(html)
    for tag in ["p", "div"]
    {
        result.replace(Format.toString("<% style=\"", tag), "<span style=\"display:block;")
        result.replace(Format.toString("<%>", tag), "<span style=\"display:block;\">")
        result.replace(Format.toString("</%>", tag), "</span>")
    }

    return result
}

// Markup that a slide shape measures in viewport lengths of a 100 by 100 pixel page, in pixels.
private func slidePixels(html: String)->String
{
    var result = html
    result.replace("vw;", "px;")
    result.replace("vh;", "px;")
    result.replace("vw\"", "px\"")
    return result
}

// The index of the text box that a renamed shape carries, or `Swag.U64.Max`.
private func boxIndex(text: string)->u64
{
    let start = Utf8.indexOf(text, "#box:")
    if start == Swag.U64.Max or start >= text.count
    {
        return Swag.U64.Max
    }

    let rest = text[start + 5 to]
    let end  = Utf8.indexOf(rest, '#'_rune)
    return end >= rest.count ? Swag.U64.Max : catch StrConv.toU64(rest[0 until end]) orelse Swag.U64.Max
}

private impl Reader
{
    // The page of the section being read, which is known before its properties are reached.
    mtd const currentLayout()->PageLayout => .sectionIndex < .sectionLayouts.count ? .sectionLayouts[.sectionIndex] : .sectionLayout

    // Reads what places a drawing, and its text boxes. Returns whether the token is consumed, which is the case for all
    // the markup of a text box.
    mtd readShapeToken(token: *const Package.Token)->bool
    {
        let shape = ref .shape
        if token.kind == .Text
        {
            if shape.boxDepth
            {
                return true
            }

            if shape.field == 1
            {
                let value = catch StrConv.toS32(Latin1.trim(token.text.toString())) orelse 0
                if shape.axis == 1
                {
                    shape.horizontal = value
                }
                else
                {
                    shape.vertical = value
                }
            }
            else if shape.field == 2
            {
                if shape.axis == 1
                {
                    shape.horizontalAlign = Latin1.trim(token.text.toString())
                }
                else
                {
                    shape.verticalAlign = Latin1.trim(token.text.toString())
                }
            }

            return false
        }

        if token.kind == .End
        {
            if token.isElement("txbxContent") and shape.boxDepth
            {
                shape.boxDepth -= 1
                if not shape.boxDepth
                {
                    .readTextBox(token.nameStart)
                }

                return true
            }

            if shape.boxDepth
            {
                return true
            }

            if token.isElement("positionH") or token.isElement("positionV")
            {
                shape.axis = 0
            }
            else if token.isElement("posOffset") or token.isElement("align")
            {
                shape.field = 0
            }

            return false
        }

        if token.isElement("txbxContent")
        {
            if not token.empty
            {
                if not shape.boxDepth
                {
                    // The markup of the text box is the source between its start tag and its end tag.
                    shape.boxStart = Utf8.indexOf(.sourceText, '>'_rune, token.nameStart) + 1
                }

                shape.boxDepth += 1
            }

            return true
        }

        if shape.boxDepth
        {
            return true
        }

        if shape.isLegacy
        {
            .readLegacyToken(token)
        }
        else if token.isElement("anchor")
        {
            shape.isAnchor = true
            let behind = token.attribute("behindDoc") orelse "0"
            shape.behind   = behind == "1" or behind == "true"
            shape.distance = [emuAttribute(token, "distT"), emuAttribute(token, "distR"), emuAttribute(token, "distB"), emuAttribute(token, "distL")]
        }
        else if token.isElement("wrapNone") or
                token.isElement("wrapSquare") or
                token.isElement("wrapTight") or
                token.isElement("wrapThrough") or
                token.isElement("wrapTopAndBottom")
        {
            shape.wrap = token.isElement("wrapNone") ? "none" : token.isElement("wrapTopAndBottom") ? "block" : "square"
        }
        else if token.isElement("wgp") or token.isElement("wpc")
        {
            shape.isGroup = true
        }
        else if token.isElement("wsp")
        {
            shape.isShape = true
        }
        else if token.isElement("chart")
        {
            shape.chartId = token.attribute("r:id") orelse ""
        }
        else if token.isElement("positionH") or token.isElement("positionV")
        {
            shape.axis = token.isElement("positionH") ? 1 : 2
            let from = token.attribute("relativeFrom") orelse ""
            if shape.axis == 1
            {
                shape.horizontalFrom = from
            }
            else
            {
                shape.verticalFrom = from
            }
        }
        else if shape.axis and (token.isElement("posOffset") or token.isElement("align"))
        {
            shape.field = token.isElement("posOffset") ? 1 : 2
        }
        else if token.isElement("srcRect") and not shape.isGroup and not shape.isShape
        {
            func fraction(token: *const Package.Token, name: string)->f32
            {
                let value = catch StrConv.toS64(token.attribute(name) orelse "0") orelse 0
                return cast(f32, Math.clamp(value, -500_000_s64, 500_000)) / 100_000
            }

            let crop = Math.Vector4{fraction(token, "l"), fraction(token, "t"), fraction(token, "r"), fraction(token, "b")}
            if crop.x + crop.z < 0.99 and crop.y + crop.w < 0.99
            {
                shape.crop = crop
            }
        }
        else if token.isElement("xfrm") and not shape.isGroup and not shape.isShape
        {
            shape.rotation = cast(f32, (catch StrConv.toS64(token.attribute("rot") orelse "0") orelse 0) % 21_600_000) / 60_000
            shape.limited  = shape.limited or token.attribute("flipH") == "1" or token.attribute("flipV") == "1"
        }

        return false
    }

    // Reads the geometry of a VML shape. The shapes of a VML group are not placed.
    mtd readLegacyToken(token: *const Package.Token)
    {
        let shape = ref .shape
        if token.isElement("group") or
           token.isElement("line") or
           token.isElement("polyline") or
           token.isElement("textpath")
        {
            shape.limited = true
            return
        }

        if token.isElement("wrap")
        {
            let kind = token.attribute("type") orelse ""
            shape.wrap = kind == "square" or kind == "tight" or kind == "through" ? "square" : kind == "topAndBottom" ? "block" : "none"
            return
        }

        if token.isElement("textbox")
        {
            let inset = token.attribute("inset") orelse ""
            var at    = 0_u64
            var side  = 0
            while inset.count and at <= inset.count and side < 4
            {
                let comma = Utf8.indexOf(inset[at to], ','_rune)
                let end   = comma == Swag.U64.Max or at + comma > inset.count ? inset.count : at + comma
                let value = Latin1.trim(inset[at until end])
                if value.count
                {
                    let length = cast(f32, Math.clamp(legacyLength(value), 0, 400))
                    switch side
                    {
                    case 0: shape.insets.x = length
                    case 1: shape.insets.y = length
                    case 2: shape.insets.z = length
                    case 3: shape.insets.w = length
                    }
                }

                at   = end + 1
                side += 1
            }

            return
        }

        if not token.isElement("shape") and
           not token.isElement("rect") and
           not token.isElement("roundrect") and
           not token.isElement("oval")
        {
            return
        }

        if shape.isShape
        {
            shape.limited = true
            return
        }

        shape.isShape = true
        let rule = token.attribute("o:hr") orelse ""
        shape.isRule = rule == "t" or rule == "true"
        let filled  = token.attribute("filled") orelse "t"
        let stroked = token.attribute("stroked") orelse "t"
        if filled != "f" and filled != "false"
        {
            shape.fill = legacyColor(token.attribute("fillcolor") orelse "white")
        }

        if stroked != "f" and stroked != "false"
        {
            shape.line      = legacyColor(token.attribute("strokecolor") orelse "black")
            shape.lineWidth = cast(f32, Math.clamp(legacyLength(token.attribute("strokeweight") orelse "0.75pt"), 0.5, 100))
        }

        let style = token.attribute("style") orelse ""
        var at    = 0_u64
        while at < style.count
        {
            let semicolon = Utf8.indexOf(style[at to], ';'_rune)
            let end       = semicolon == Swag.U64.Max or at + semicolon > style.count ? style.count : at + semicolon
            let part      = style[at until end]
            at = end + 1
            let colon = Utf8.indexOf(part, ':'_rune)
            if colon >= part.count
            {
                continue
            }

            let value = Latin1.trim(part[colon + 1 to])
            switch Latin1.trim(part[0 until colon])
            {
            case "position":                         shape.isAnchor = value == "absolute"
            case "width":                            .imageWidth = cast(u32, Math.clamp(Math.round(legacyLength(value)), 0, 4096))
            case "height":                           .imageHeight = cast(u32, Math.clamp(Math.round(legacyLength(value)), 0, 4096))
            case "margin-left", "left":              shape.horizontal += cast(s64, legacyLength(value) * 9525)
            case "margin-top", "top":                shape.vertical += cast(s64, legacyLength(value) * 9525)
            case "z-index":                          shape.behind = Utf8.startsWith(value, "-")
            case "rotation":                         shape.limited = true
            case "mso-position-horizontal":          shape.horizontalAlign = value == "absolute" ? "" : value
            case "mso-position-vertical":            shape.verticalAlign = value == "absolute" ? "" : value
            case "mso-position-horizontal-relative": shape.horizontalFrom = value == "text" ? "column" : value
            case "mso-position-vertical-relative":   shape.verticalFrom = value == "text" ? "paragraph" : value
            }
        }

        // A shape without geometry of its own takes the size of the text or picture it holds.
        if not .imageWidth or not .imageHeight
        {
            .imageWidth  = 0
            .imageHeight = 0
        }
    }

    // Reads the text box that ended at `end` like a body of its own, with its tables, lists, pictures and styles.
    mtd readTextBox(end: u64)
    {
        let start = .shape.boxStart
        if end < start + 2 or end > .sourceText.count or .textBoxDepth >= MaxTextBoxDepth
        {
            .shape.limited = true
            .shape.boxes.add(String{})
            return
        }

        // The end tag begins two bytes before its name.
        var inner = Reader{showMarkup: .showMarkup,
                           inBody: true,
                           textBoxDepth: .textBoxDepth + 1,
                           defaultTabStop: .defaultTabStop,
                           sourceBase: .sourceBase + start}
        inner.sourceText    = .sourceText[start until end - 2]
        inner.unendedFields = .unendedFields
        .shareCatalogs(ref inner)
        var scan = Package.Scanner.create(inner.sourceText)
        var token: Package.Token
        while scan.next(ref token)
        {
            inner.readBodyToken(ref token)
        }

        inner.flushJoinHold()
        inner.closeLists()
        inner.shareCatalogs(me)
        .shape.boxes.add(#move inner.sectionHtml)

        let read = ref inner.document
        .document.omittedImages         += read.omittedImages
        .document.stylesSimplified      = .document.stylesSimplified or read.stylesSimplified
        .document.tableMergesSimplified = .document.tableMergesSimplified or read.tableMergesSimplified
        .document.linksSimplified       = .document.linksSimplified or read.linksSimplified
        .document.fieldsSimplified      = .document.fieldsSimplified or read.fieldsSimplified
        .document.equationsSimplified   = .document.equationsSimplified or read.equationsSimplified
        .document.commentsSimplified    = .document.commentsSimplified or read.commentsSimplified
        .document.usePaperColors        = .document.usePaperColors or read.usePaperColors
        .shape.limited = .shape.limited or scan.damaged or read.sectionLayoutSimplified
    }

    // Hands the parts of the package and the lists of the document over to the reader of a text box, and back.
    mtd shareCatalogs(other: *Reader)
    {
        other.styles                = #move .styles
        other.theme                 = #move .theme
        other.images                = #move .images
        other.numbering             = #move .numbering
        other.numberingLimited      = .numberingLimited
        other.comments              = #move .comments
        other.commentsLimited       = .commentsLimited
        other.commentReferences     = #move .commentReferences
        other.commentRangeStarts    = #move .commentRangeStarts
        other.commentRangeEnds      = #move .commentRangeEnds
        other.externalRelationships = #move .externalRelationships
        other.bookmarkNames         = #move .bookmarkNames
        other.bookmarkReferences    = #move .bookmarkReferences
        other.tableShapes           = #move .tableShapes
        other.slideTheme            = #move .slideTheme
        other.charts                = #move .charts
        other.authors               = #move .authors
        other.document.changes      = #move .document.changes
    }

    // Where the text around a drawing goes.
    mtd const drawingFlow()->DrawingFlow
    {
        let shape = ref .shape
        if not shape.isAnchor
        {
            return .Inline
        }

        if shape.behind or shape.wrap == "none" or shape.wrap.count == 0
        {
            return .Layer
        }

        // Text beside a centered or nearly full-width drawing would have no room to be read.
        let available = .drawingSpace()
        if shape.wrap == "block" or
           shape.horizontalAlign == "center" or
           available > 0 and
           .imageWidth > available * 0.85
        {
            return .Block
        }

        return .Float
    }

    // The pixel width of the text around the drawing, or zero when it is not known.
    mtd const drawingSpace()->f64 => .tableDepth or .textBoxDepth ? 0.0 : .textWidthPx()

    // The pixels between the left edge of the text and the drawing. Without a known width, an alignment to the right
    // or the center is approximated from the left.
    mtd const drawingLeft()->struct { left: f64, exact: bool }
    {
        let shape       = ref .shape
        let layout      = .currentLayout()
        let width       = cast(f64, .imageWidth)
        let space       = .drawingSpace()
        let marginLeft  = cast(f64, layout.marginMask & 8 ? layout.marginLeft : 1440) / 15
        let marginRight = cast(f64, layout.marginMask & 2 ? layout.marginRight : 1440) / 15
        var origin      = 0.0_f64
        var extent      = space
        switch shape.horizontalFrom.toString()
        {
        case "page":
            origin = -marginLeft
            extent = space > 0 ? space + marginLeft + marginRight : 0.0

        case "leftMargin", "insideMargin", "left-margin-area":
            origin = -marginLeft
            extent = marginLeft

        case "rightMargin", "outsideMargin", "right-margin-area":
            origin = space
            extent = space > 0 ? marginRight : 0.0
        }

        switch shape.horizontalAlign.toString()
        {
        case "", "left", "inside":
            let offset = shape.horizontalAlign.count ? 0.0 : cast(f64, shape.horizontal) / 9525
            return {origin + offset, origin == 0 or space > 0}

        case "center":
            return {origin + (extent - width) / 2, extent > 0}

        case "right", "outside":
            return {origin + extent - width, extent > 0}
        }

        return {origin, false}
    }

    // Writes the position of a drawing in its flow and its box model. `alignment` is the vertical place of its text.
    mtd placementCss(flow: DrawingFlow, alignment: string)->String
    {
        let shape  = ref .shape
        let width  = cast(f64, .imageWidth)
        let height = cast(f64, .imageHeight)
        var css    = flow == .Layer ? String.from("position:absolute;") : String.from("position:relative;")
        if alignment.count
        {
            css += Format.toString("display:flex;flex-direction:column;justify-content:%;", alignment)
        }
        else
        {
            css += flow == .Inline ? "display:inline-block;" : "display:block;"
        }

        css += "box-sizing:border-box;"
        if flow == .Layer
        {
            css += shape.behind ? "z-index:-1;" : "z-index:1;"
        }

        if .imageWidth or .imageHeight
        {
            css += Format.toString("width:%px;height:%px;", pixels(width), pixels(height))
        }

        if flow == .Inline
        {
            return css
        }

        let pageRelative = shape.verticalFrom.count and
                           shape.verticalFrom != "paragraph" and
                           shape.verticalFrom != "line"
        if flow == .Layer
        {
            // Writer anchors against the page or the paragraph the drawing sits in. The page is the positioned section;
            // the paragraph is where the flow puts the drawing, which an automatic inset keeps.
            if shape.horizontalFrom == "page"
            {
                switch shape.horizontalAlign.toString()
                {
                case "left", "inside":   css += "left:0px;"
                case "right", "outside": css += "right:0px;"
                case "center":           css += Format.toString("left:50%%;margin-left:-%px;", pixels(width / 2))
                default:                 css += Format.toString("left:%px;", emuPixels(shape.horizontal))
                }
            }
            else
            {
                let {left, exact} = .drawingLeft()
                shape.limited = shape.limited or not exact
                css += Format.toString("margin-left:%px;", pixels(left))
            }

            if pageRelative
            {
                css += .pageTopCss()
                return css
            }
        }
        else
        {
            let {left, exact} = .drawingLeft()
            let space         = .drawingSpace()
            shape.limited = shape.limited or
                            not exact or
                            pageRelative or
                            flow == .Float and
                            shape.vertical > 20 * 9525
            if flow == .Float
            {
                // The drawing goes to the side it is nearer to and keeps its distance to that edge.
                let toRight = shape.horizontalAlign == "right" or
                              shape.horizontalAlign == "outside" or
                              space > 0 and
                              left + width / 2 > space / 2
                let far = space > 0 ? space - left - width : 0.0
                css += toRight ? "float:right;" : "float:left;"
                css += Format.toString("margin-left:%px;margin-right:%px;",
                                       toRight ? emuPixels(shape.distance[3]) : pixels(left),
                                       toRight ? pixels(far) : emuPixels(shape.distance[1]))
            }
            else
            {
                css += shape.horizontalAlign == "center" ? String.from("margin-left:auto;margin-right:auto;") :
                       Format.toString("margin-left:%px;", pixels(left))
            }

            css += Format.toString("margin-bottom:%px;", emuPixels(shape.distance[2]))
        }

        if shape.verticalAlign.count and shape.verticalAlign != "top"
        {
            shape.limited = true
        }

        // The canvas ignores the top margin of a layer.
        css += flow == .Layer ? Format.toString("transform:translateY(%px);", DrawingTopMarker) : Format.toString("margin-top:%px;", DrawingTopMarker)
        return css
    }

    // The place of a layer that is measured from the page or its margins.
    mtd pageTopCss()->String
    {
        let shape  = ref .shape
        let layout = .currentLayout()
        let height = cast(f64, .imageHeight)
        let page   = cast(f64, layout.height) / 15
        let above  = cast(f64, layout.marginMask & 1 ? layout.marginTop : 1440) / 15
        let below  = cast(f64, layout.marginMask & 4 ? layout.marginBottom : 1440) / 15
        let ofPage = shape.verticalFrom == "page"
        let origin = ofPage ? "0px" : "{{SWAGSCOPE_MARGIN_TOP}}"
        switch shape.verticalAlign.toString()
        {
        case "":
            if shape.verticalFrom == "bottomMargin" and page > 0
            {
                return Format.toString("top:%px;", pixels(page - below + cast(f64, shape.vertical) / 9525))
            }

            return ofPage ? Format.toString("top:%px;", emuPixels(shape.vertical)) : Format.toString("top:calc(% + %px);", origin, emuPixels(shape.vertical))

        case "top", "inside":
            return Format.toString("top:%;", origin)

        case "center" where page > 0:
            return Format.toString("top:%px;", pixels(ofPage ? (page - height) / 2 : above + (page - above - below - height) / 2))

        case "bottom", "outside" where page > 0:
            return Format.toString("top:%px;", pixels(ofPage ? page - height : page - below - height))
        }

        shape.limited = true
        return Format.toString("top:%;", origin)
    }

    // The straight or bent line of a connector inside a box of the drawing.
    mtd lineHtml(shape: *const Pptx.SlideShape)->String
    {
        let points = shape.connectorPath()
        if shape.line.isEmpty() or points.count < 2
        {
            return {}
        }

        let stroke  = Math.max(shape.lineWidth, 0.5)
        let arrow   = Math.max(stroke * 3, 6)
        let padding = arrow + stroke
        var low     = points[0]
        var high    = points[0]
        for point in points
        {
            low  = {Math.min(low.x, point.x), Math.min(low.y, point.y)}
            high = {Math.max(high.x, point.x), Math.max(high.y, point.y)}
        }

        let width  = high.x - low.x + 2 * padding
        let height = high.y - low.y + 2 * padding
        var path: String
        for point, index in points
        {
            path += index ? "L" : "M"
            path += Format.toString("%{f2} %{f2}", point.x - low.x + padding, point.y - low.y + padding)
        }

        var svg = Format.toString("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"%{f2}\" height=\"%{f2}\" viewBox=\"0 0 %{f2} %{f2}\"><path d=\"%\" fill=\"none\" stroke=\"#%\" stroke-width=\"%{f3}\" stroke-opacity=\"%{f3}\"",
                                  width,
                                  height,
                                  width,
                                  height,
                                  path,
                                  shape.line,
                                  stroke,
                                  shape.lineAlpha)
        if shape.lineStyle != "solid" and not shape.dashRatios.isEmpty()
        {
            svg += " stroke-dasharray=\""
            for ratio, index in shape.dashRatios
            {
                svg += index ? "," : ""
                svg += Format.toString("%{f3}", ratio * stroke)
            }

            svg += "\""
        }

        svg += "/>"
        for tail in [false, true] where tail ? shape.lineTail : shape.lineHead
        {
            let tip    = tail ? points[points.count - 1] : points[0]
            let from   = tail ? points[points.count - 2] : points[1]
            let deltaX = tip.x - from.x
            let deltaY = tip.y - from.y
            let length = Math.sqrt(deltaX * deltaX + deltaY * deltaY)
            if length > 0
            {
                let unitX = deltaX / length
                let unitY = deltaY / length
                let x     = tip.x - low.x + padding
                let y     = tip.y - low.y + padding
                svg += Format.toString("<path d=\"M%{f2} %{f2}L%{f2} %{f2}L%{f2} %{f2}Z\" fill=\"#%\"/>",
                                       x,
                                       y,
                                       x - unitX * arrow - unitY * arrow / 2,
                                       y - unitY * arrow + unitX * arrow / 2,
                                       x - unitX * arrow + unitY * arrow / 2,
                                       y - unitY * arrow - unitX * arrow / 2,
                                       shape.line)
            }
        }

        svg += "</svg>"
        return Format.toString("<img alt=\"\" style=\"position:absolute;left:%px;top:%px;width:%px;height:%px;max-width:none\" src=\"data:image/svg+xml;base64,%\">",
                               pixels(low.x - padding),
                               pixels(low.y - padding),
                               pixels(width),
                               pixels(height),
                               Base64.encode(cast([..] const u8, svg.toString())))
    }

    // The paint of a shape below its text: declarations for a plain box, else an image of its outline.
    mtd shapePaint(shape: *Pptx.SlideShape)->struct { css: String, layer: String }
    {
        var result: #returntype
        if shape.connector or shape.lineShape
        {
            result.layer = .lineHtml(shape)
            return result
        }

        shape.bakePicture(ref .images)
        let boxed = shape.geometryKind.isEmpty() and shape.customOutline.isEmpty() or shape.geometryKind == "rect"
        if boxed and
           shape.fillGradient.isEmpty() and
           shape.fillImage.isEmpty() and
           shape.lineStyle == "solid"
        {
            if not shape.fill.isEmpty()
            {
                let rgb = catch StrConv.toU32(Format.toString("0x%", shape.fill)) orelse 0
                result.css += Format.toString("background-color:rgba(%,%,%,%);",
                                              (rgb >> 16) & 255,
                                              (rgb >> 8) & 255,
                                              rgb & 255,
                                              pixels(shape.fillAlpha))
            }

            if not shape.line.isEmpty()
            {
                result.css += Format.toString("border:%px solid #%;", pixels(Math.max(shape.lineWidth, 1)), shape.line)
            }

            return result
        }

        if not shape.fillImage.isEmpty()
        {
            result.layer += Format.toString("<img alt=\"\" style=\"position:absolute;left:0;top:0;width:%px;height:%px;max-width:none\" src=\"data:image/png;base64,%\">",
                                            pixels(shape.bounds.width),
                                            pixels(shape.bounds.height),
                                            shape.fillImage)
        }

        if not shape.fill.isEmpty() or not shape.line.isEmpty() or not shape.fillGradient.isEmpty()
        {
            result.layer += slidePixels(shape.vectorHtml(100, 100))
        }

        if shape.flipHorizontal or shape.flipVertical
        {
            // The outline is mirrored, and the text stays readable.
            result.layer = Format.toString("<span style=\"display:block;position:absolute;left:0;top:0;width:%px;height:%px;transform:scale(%,%);\">%</span>",
                                           pixels(shape.bounds.width),
                                           pixels(shape.bounds.height),
                                           shape.flipHorizontal ? "-1" : "1",
                                           shape.flipVertical ? "-1" : "1",
                                           result.layer)
        }

        return result
    }

    // Draws one shape, whose placement `css` states. A shape in a group is a layer of the group's box.
    mtd shapeBox(shape: *Pptx.SlideShape, css: String)->String
    {
        let {css: paint, layer} = .shapePaint(shape)
        let index  = boxIndex(shape.plainText)
        let inset  = shape.textInset()
        var result = Format.toString("<div style=\"%", css)
        result += paint
        if shape.rotation and not shape.connector
        {
            // The shape turns where its offset puts it.
            let turn  = Format.toString("rotate(%deg);", pixels(shape.rotation))
            let moved = Format.toString("transform:translateY(%px);", DrawingTopMarker)
            if Utf8.indexOf(result, moved) < result.count
            {
                result.replace(moved, Format.toString("transform:translateY(%px) %", DrawingTopMarker, turn))
            }
            else
            {
                result += "transform:"
                result += turn
            }
        }

        result += Format.toString("padding:%px %px %px %px;", pixels(inset.y), pixels(inset.z), pixels(inset.w), pixels(inset.x))
        if Package.isRgbHex(shape.textColor) and shape.textColor != "000000"
        {
            result += Format.toString("color:#%;", shape.textColor)
        }

        result += "\">"
        result += layer
        if index < .shape.boxes.count
        {
            // Positioned layers paint above plain text, so the text rises above them.
            result += layer.isEmpty() ? .shape.boxes[index] : Format.toString("<div style=\"position:relative;z-index:1;\">%</div>", .shape.boxes[index])
        }

        result         += "</div>"
        .shape.limited = .shape.limited or shape.isIncomplete()
        return result
    }

    // The picture of a relationship at a size in pixels, with its crop and its turn, or nothing.
    mtd pictureHtml(id: string, width, height: f64, crop: Math.Vector4, rotation: f32, description: string, fixed: bool)->String
    {
        let image = .images.html(id, cast(u32, Math.round(width)), cast(u32, Math.round(height)), description)
        let plain = crop.x == 0 and crop.y == 0 and crop.z == 0 and crop.w == 0
        if image.isEmpty() or width <= 0 or height <= 0 or plain and not rotation and not fixed
        {
            return image
        }

        let shownX = 1 - cast(f64, crop.x) - crop.z
        let shownY = 1 - cast(f64, crop.y) - crop.w
        var result = image
        result.replace("style=\"max-width:100%;height:auto\"",
                       Format.toString("style=\"position:absolute;left:%px;top:%px;width:%px;height:%px;max-width:none\"",
                                       pixels(-cast(f64, crop.x) / shownX * width),
                                       pixels(-cast(f64, crop.y) / shownY * height),
                                       pixels(width / shownX),
                                       pixels(height / shownY)))
        if plain and not rotation
        {
            return result
        }

        // A quarter turn swaps the sides of the box that the picture takes in the text.
        let quarter = Math.round(rotation / 90)
        let swapped = Math.abs(rotation - quarter * 90) < 0.01 and cast(s32, quarter) & 1 != 0
        let boxW    = swapped ? height : width
        let boxH    = swapped ? width : height
        var inner   = Format.toString("<span style=\"display:block;position:absolute;overflow:hidden;left:%px;top:%px;width:%px;height:%px;",
                                      pixels((boxW - width) / 2),
                                      pixels((boxH - height) / 2),
                                      pixels(width),
                                      pixels(height))
        if rotation
        {
            inner += Format.toString("transform:rotate(%deg);", pixels(rotation))
        }

        return Format.toString("<span style=\"display:inline-block;position:relative;width:%px;height:%px;\">%\">%</span></span>", pixels(boxW), pixels(boxH), inner, result)
    }

    // The shapes and pictures of a group or a canvas, as layers of one box, or nothing.
    mtd groupHtml(source: string, flow: DrawingFlow)->String
    {
        let markup = slideMarkup(source, cast(s64, .imageWidth) * 9525, cast(s64, .imageHeight) * 9525)
        let start  = Utf8.indexOf(markup, "<p:grpSp>")
        if start >= markup.count or not .imageWidth
        {
            return {}
        }

        var parseError: Swag.Error
        var group = catch Pptx.SlideGroup.parse(markup[start to], ref .slideTheme, ref .images) into parseError orelse {}
        if parseError.value() != null or group.shapes.isEmpty()
        {
            return {}
        }

        .shape.limited = .shape.limited or not group.supported
        var result = Format.toString("<div style=\"%\">", .placementCss(flow, ""))
        for ref shape in group.shapes
        {
            if not shape.positioned
            {
                .shape.limited = true
                continue
            }

            if shape.connector or shape.lineShape
            {
                // The points of a line are already in the coordinates of the group.
                result += .lineHtml(shape)
                continue
            }

            let bounds = shape.bounds
            var css    = Format.toString("position:absolute;box-sizing:border-box;left:%px;top:%px;width:%px;height:%px;",
                                         pixels(bounds.x),
                                         pixels(bounds.y),
                                         pixels(bounds.width),
                                         pixels(bounds.height))
            if shape.picture
            {
                let crop    = Math.Vector4{cast(f32, shape.cropLeft) / 100_000, cast(f32, shape.cropTop) / 100_000, cast(f32, shape.cropRight) / 100_000, cast(f32, shape.cropBottom) / 100_000}
                let picture = .pictureHtml(shape.blipId, bounds.width, bounds.height, crop, 0, "", true)
                if picture.isEmpty()
                {
                    .document.omittedImages += 1
                    css += "border:1px dashed #8A8A8A;"
                }

                if shape.rotation
                {
                    css += Format.toString("transform:rotate(%deg);", pixels(shape.rotation))
                }

                result += Format.toString("<div style=\"%\">%</div>", css, picture)
                continue
            }

            if shape.centered or shape.bottomed
            {
                css += Format.toString("display:flex;flex-direction:column;justify-content:%;", shape.centered ? "center" : "flex-end")
            }

            result += .shapeBox(shape, css)
        }

        result += "</div>"
        return result
    }

    // One shape with its text box, or nothing.
    mtd singleShapeHtml(source: string, flow: DrawingFlow)->String
    {
        var parseError: Swag.Error
        var drawn = catch Pptx.SlideShape.parse(slideMarkup(source, 0, 0), ref .slideTheme, ref .images) into parseError orelse {}
        if parseError.value() != null
        {
            return {}
        }

        // An unknown outline without text would be a misleading box.
        let index = boxIndex(drawn.plainText)
        if drawn.omissions & Pptx.SlideOmission.Outline and
           drawn.isIncomplete() and
           index >= .shape.boxes.count
        {
            return {}
        }

        if drawn.connector or drawn.lineShape
        {
            drawn.bounds = {0, 0, cast(f32, .imageWidth), cast(f32, .imageHeight)}
            return Format.toString("<div style=\"%\">%</div>", .placementCss(flow, ""), .lineHtml(drawn))
        }

        if .imageWidth
        {
            drawn.bounds = {0, 0, cast(f32, .imageWidth), cast(f32, .imageHeight)}
        }

        let alignment = drawn.centered ? "center" : drawn.bottomed ? "flex-end" : ""
        if flow == .Inline and alignment.count
        {
            // Only a block column shares out its free height, so the line holds a box around it. The empty
            // line under the column puts the bottom of the shape on the baseline of the text, rather than its last words.
            let column = Format.toString("display:flex;flex-direction:column;justify-content:%;box-sizing:border-box;width:%px;height:%px;",
                                         alignment,
                                         pixels(cast(f64, .imageWidth)),
                                         pixels(cast(f64, .imageHeight)))
            return Format.toString("<div style=\"%\">%<div style=\"font-size:0;line-height:0\"><span style=\"display:inline-block\"></span></div></div>",
                                   .placementCss(flow, ""),
                                   .shapeBox(ref drawn, column))
        }

        return .shapeBox(ref drawn, .placementCss(flow, alignment))
    }

    // A VML shape: the box of a text box, or a horizontal rule. Nothing for another outline.
    mtd legacyHtml(flow: DrawingFlow)->String
    {
        let shape = ref .shape
        if shape.isRule
        {
            return "<div style=\"border-top:1px solid #A0A0A0;margin:4px 0;\"></div>"
        }

        if shape.boxes.isEmpty()
        {
            return {}
        }

        var css = .placementCss(flow, "")
        if not shape.fill.isEmpty()
        {
            css += Format.toString("background-color:#%;", shape.fill)
        }

        if not shape.line.isEmpty()
        {
            css += Format.toString("border:%px solid #%;", pixels(Math.max(shape.lineWidth, 1)), shape.line)
        }

        css += Format.toString("padding:%px %px %px %px;", pixels(shape.insets.y), pixels(shape.insets.z), pixels(shape.insets.w), pixels(shape.insets.x))
        var result = Format.toString("<div style=\"%\">", css)
        for ref box in shape.boxes
        {
            result += deref box
        }

        result += "</div>"
        return result
    }

    // The chart of a relationship as a picture, or nothing.
    mtd chartHtml(flow: DrawingFlow)->String
    {
        for ref chart in .charts where chart.relationshipId == .shape.chartId
        {
            let width  = cast(f64, .imageWidth ? .imageWidth : 480_u32)
            let height = cast(f64, .imageHeight ? .imageHeight : 288_u32)
            var renderError: Swag.Error
            let drawn  = catch chart.render(width, height, 100, ref .slideTheme) into renderError orelse {}
            if renderError.value() != null
            {
                return {}
            }

            return Format.toString("<div style=\"%\">%</div>", .placementCss(flow, ""), slidePixels(drawn.html))
        }

        return {}
    }

    // Writes the drawing that ends before `end` in the source, or names it as omitted.
    mtd finishImage(end: u64)
    {
        if not .inImage
        {
            return
        }

        .inImage = false
        if .textPreview
        {
            return
        }

        var flow   = .drawingFlow()
        let shape  = ref .shape
        let source = shape.start < end and end <= .sourceText.count ? String.from(.sourceText[shape.start until end]) : String{}
        var html: String
        if shape.isLegacy and .imageId.isEmpty()
        {
            html = .legacyHtml(flow)
            flow = shape.isRule ? .Block : flow
        }
        else if shape.isGroup
        {
            html = .groupHtml(source, flow)
        }
        else if shape.isShape and not shape.isLegacy
        {
            html = .singleShapeHtml(source, flow)
        }
        else if not shape.chartId.isEmpty()
        {
            html = .chartHtml(flow)
        }
        else if not .imageId.isEmpty()
        {
            html = .pictureHtml(.imageId, cast(f64, .imageWidth), cast(f64, .imageHeight), shape.crop, shape.rotation, .imageDescription, flow != .Inline)
            if not html.isEmpty() and flow != .Inline
            {
                html = Format.toString("<div style=\"%\">%</div>", .placementCss(flow, ""), html)
            }
        }

        if html.isEmpty()
        {
            .document.omittedImages += 1
            var notice: String
            Package.appendHtmlEscaped(ref notice, texts().ui_ImageOmitted)
            if not .imageDescription.isEmpty()
            {
                notice += ": "
                Package.appendHtmlEscaped(ref notice, .imageDescription)
            }

            .appendInline(notice)
        }
        else
        {
            .paragraphHasDrawing = true
            var inline: String
            if flow == .Inline
            {
                inline = inlineMarkup(html)
                if inline.isEmpty()
                {
                    // A text box with a table or a list stands above its line.
                    flow = .Block
                    html.replace("display:inline-block;", "display:block;")
                    shape.limited = shape.limited or .paragraphHasText
                }
            }

            if flow == .Inline
            {
                .appendInline(inline)
            }
            else
            {
                // The offset from a page edge does not place a drawing that stands in the text.
                let fromText = shape.verticalFrom.isEmpty() or
                               shape.verticalFrom == "paragraph" or
                               shape.verticalFrom == "line"
                .pendingDrawings.add(PendingDrawing{#move html, fromText ? cast(f64, shape.vertical) / 9525 : 0.0, flow != .Block})
            }
        }

        .document.stylesSimplified = .document.stylesSimplified or shape.limited or .images.simplified
        .shape = {}
        .imageId.clear()
        .imageDescription.clear()
        .imageWidth  = 0
        .imageHeight = 0
    }

    // Writes the drawings that the paragraph anchors before the paragraph, whose text starts `gap` pixels below the
    // block before it, whose own margin is `margin` pixels of them.
    mtd writePendingDrawings(gap, margin: f64)
    {
        for ref drawing in .pendingDrawings
        {
            drawing.html.replace(DrawingTopMarker, pixels(drawing.top + gap - (drawing.apart ? margin : 0)))
            .sectionHtml += drawing.html
        }

        .pendingDrawings.clear()
    }
}
