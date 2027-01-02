#global internal
#global namespace Viewers.Pptx

using Core

struct SlideParagraphStyle
{
    bullet:               String
    bulletColor:          String
    bulletFont:           String
    marginLeft:           u64
    indent:               s64
    fontSize:             u32
    bulletSizePercent:    u32
    bulletSizePoints:     u32        // Hundredths of a point; replaces the percentage when it is set.
    numberType:           String     // The automatic numbering scheme, or empty for a plain bullet.
    numberStart:          u32
    hasBulletColor:       bool
    hasBulletFont:        bool
    hasBulletSetting:     bool
    hasBulletSizePercent: bool
    hasFontSize:          bool
    hasIndent:            bool
    hasMarginLeft:        bool
}

// A line is this many times its font size tall, as Impress sets Carlito, the metric twin of Calibri.
const SlideLineHeight = 1.2_f32

// One paragraph spacing value: a fraction of the font size (before and after) or of the line height
// (line spacing), or an absolute length in points.
struct SlideSpacing
{
    value:  f32
    points: bool
    set:    bool
}

struct SlideParagraphStyles
{
    levels: [9] SlideParagraphStyle
}

private struct SlideParagraph
{
    level:    u32
    direct:   SlideParagraphStyle     // The bullet and the indents that the paragraph states itself.
    bullet:   SlideBullet             // The authored bullet that already opens the paragraph's markup.
    tabs:     String                  // The paragraph's tab stops as CSS.
    runs:     u32
    unsized:  u32     // How many of the runs take their size from the shape.
    leadSize: u32     // The size of the first run, which the bullet follows.
    color:    String
    fontSize: u32     // The largest run size, or the paragraph mark's size for an empty paragraph, in hundredths of a point.
    before:   SlideSpacing
    after:    SlideSpacing
    line:     SlideSpacing
}

private struct SlideParagraphTextStyle
{
    alignment: string = ""
    color:     String
    fontSize:  u32     // The level's default size in hundredths of a point, or zero.
    weight:    u32     // The level's CSS font weight, or zero.
    slant:     string = ""
    before:    SlideSpacing
    after:     SlideSpacing
    line:      SlideSpacing
}

// Reads the value of a `spcPct` or `spcPts` element: the fraction of the size for a percentage, the points otherwise.
func drawingSpacing(token: *const Package.Token)->SlideSpacing
{
    var result: #returntype
    let raw = catch StrConv.toS64(token.attribute("val") orelse "") orelse -1
    if raw < 0 or raw > 10_000_000
    {
        return result
    }

    result.points = token.isElement("spcPts")
    result.value  = cast(f32, raw) / (result.points ? 100 : 100_000)
    result.set    = true
    return result
}

func drawingParagraphAlignment(value: string)->string
{
    switch value
    {
    case "l":   return "left"
    case "ctr": return "center"
    case "r":   return "right"
    case "just", "dist": return "justify"
    default:    return ""
    }
}

func drawingParagraphLevel(token: *const Package.Token)->u32
{
    for levelName, level in ["lvl1pPr", "lvl2pPr", "lvl3pPr", "lvl4pPr", "lvl5pPr", "lvl6pPr", "lvl7pPr", "lvl8pPr", "lvl9pPr"]
        where token.isElement(levelName)
    {
        return cast(u32, level)
    }

    return Swag.U32.Max
}

impl SlideParagraphStyle
{
    mtd merge(source: *const SlideParagraphStyle)
    {
        if source.hasBulletSetting
        {
            .bullet           = source.bullet
            .numberType       = source.numberType
            .numberStart      = source.numberStart
            .hasBulletSetting = true
        }

        if source.hasBulletColor
        {
            .bulletColor    = source.bulletColor
            .hasBulletColor = true
        }

        if source.hasBulletFont
        {
            .bulletFont    = source.bulletFont
            .hasBulletFont = true
        }

        if source.hasBulletSizePercent
        {
            .bulletSizePercent    = source.bulletSizePercent
            .bulletSizePoints     = source.bulletSizePoints
            .hasBulletSizePercent = true
        }

        if source.hasFontSize
        {
            .fontSize    = source.fontSize
            .hasFontSize = true
        }

        if source.hasIndent
        {
            .indent    = source.indent
            .hasIndent = true
        }

        if source.hasMarginLeft
        {
            .marginLeft    = source.marginLeft
            .hasMarginLeft = true
        }
    }

    // Reads the indents of a `pPr` or `lvlNpPr` element.
    mtd readLayout(token: *const Package.Token)
    {
        if let marginLeft = token.attribute("marL")
        {
            .marginLeft    = Math.min(catch StrConv.toU64(marginLeft) orelse 0, 51_206_400)
            .hasMarginLeft = true
        }

        if let indent = token.attribute("indent")
        {
            .indent    = Math.clamp(catch StrConv.toS64(indent) orelse 0, -51_206_400_s64, 51_206_400)
            .hasIndent = true
        }
    }

    // Reads one bullet element of a paragraph's properties and reports whether it was one. The caller resolves
    // the color, which is an element of its own.
    mtd readBullet(token: *const Package.Token)->bool
    {
        if token.isElement("buChar")
        {
            .hasBulletSetting = true
            .bullet = String.from(token.attribute("char") orelse "")
            .numberType.clear()
        }
        else if token.isElement("buNone")
        {
            .hasBulletSetting = true
            .bullet.clear()
            .numberType.clear()
        }
        else if token.isElement("buAutoNum")
        {
            .hasBulletSetting = true
            .bullet.clear()
            .numberType  = String.from(token.attribute("type") orelse "arabicPeriod")
            .numberStart = catch StrConv.toU32(token.attribute("startAt") orelse "") orelse 0
        }
        else if token.isElement("buFont")
        {
            .bulletFont    = String.from(token.attribute("typeface") orelse "")
            .hasBulletFont = true
        }
        else if token.isElement("buSzPct")
        {
            .bulletSizePercent    = Math.min(catch StrConv.toU32(token.attribute("val") orelse "") orelse 0, 400_000)
            .bulletSizePoints     = 0
            .hasBulletSizePercent = true
        }
        else if token.isElement("buSzPts")
        {
            .bulletSizePoints     = Math.min(catch StrConv.toU32(token.attribute("val") orelse "") orelse 0, 40_000)
            .hasBulletSizePercent = true
        }
        else if token.isElement("buSzTx")
        {
            .bulletSizePercent    = 0
            .bulletSizePoints     = 0
            .hasBulletSizePercent = true
        }
        else if token.isElement("buClrTx")
        {
            .bulletColor.clear()
            .hasBulletColor = true
        }
        else
        {
            return false
        }

        return true
    }
}

impl SlideParagraphStyles
{
    // The style of a zero-based list level; levels past the ninth share its style.
    mtd forLevel(level: u32)->*SlideParagraphStyle => ref .levels[Math.min(level, 8)]

    mtd const at(level: u32)->*const SlideParagraphStyle => ref .levels[Math.min(level, 8)]

    mtd merge(source: *const SlideParagraphStyles)
    {
        for level in 9
        {
            .levels[level].merge(ref source.levels[level])
        }
    }
}

// One text or picture object, retaining its authored slide-space geometry and placeholder identity.
struct SlideShape
{
    html:                    String
    readingTextHtml:         String
    plainText:               String
    bounds:                  Math.Rectangle
    positioned:              bool
    hasOffset:               bool
    hasExtent:               bool
    rotation:                f32
    flipHorizontal:          bool
    flipVertical:            bool
    placeholder:             bool
    placeholderKind:         String
    placeholderIndex:        u32
    paragraphs:              Array!{SlideParagraph}
    paragraphStyles:         SlideParagraphStyles
    listTextStyles:          Array!{SlideParagraphTextStyle}
    spacedCells:             bool     // The markup is a table whose cells carry their own paragraph spacing.
    fontSize:                u32
    textColor:               String
    textBold:                bool
    textBoldSet:             bool
    textItalic:              bool
    textItalicSet:           bool
    fontFamily:              String     // The face of the text, as the shape or its master names it and then resolved.
    fontReference:           string       = ""     // `major` or `minor`, from the shape's style.
    textDirection:           string       = ""     // The `vert` value of a turned text body.
    columns:                 u32
    fill:                    String
    fillGradient:            String     // A CSS background gradient that replaces the solid `fill`.
    fillLayers:              String     // Stacked polygon boxes that paint a fill CSS cannot, below the text.
    strokeHtml:              String     // An image of a dashed or translucent stroke that CSS cannot draw, below the text.
    fillAlpha:               f32          = 1
    lineAlpha:               f32          = 1
    hasFill:                 bool
    line:                    String
    lineWidth:               f32
    lineStyle:               string       = "solid"     // A CSS border style; dashes and dots need a rectangular box or straight stroke.
    dashRatios:              Array!{f32}     // The preset dash's marks and gaps in line widths, for a stroke drawn from its polyline.
    round:                   bool
    roundFull:               bool
    ellipse:                 bool
    diamond:                 bool
    triangle:                bool
    rightArrow:              bool
    octagon:                 bool
    wedgeRectCallout:        bool
    calloutAdjust:           Math.Vector2 = {-20833, 62500}     // `adj1` and `adj2` of a rectangular callout.
    calloutImage:            String                             // Base64 PNG of the callout body and pointer.
    calloutBounds:           Math.Rectangle                     // Where that bitmap lies, relative to the shape.
    geometryKind:            String                             // The preset's name, or empty for a custom outline.
    adjustments:             Array!{GeometryAdjustment}         // The preset's authored adjustments.
    customOutline:           String                             // The `a:custGeom` element of a custom outline.
    vector:                  bool                               // The outline is drawn from its evaluated paths instead of a CSS box.
    miterJoin:               bool
    gradient:                SlideGradient
    lineShape:               bool
    lineHead:                bool
    lineTail:                bool
    headArrow:               SlideArrow
    tailArrow:               SlideArrow
    blipId:                  String         // The relationship of the picture, or of a picture fill.
    patternTile:             Array!{u8}     // The PNG tile of a pattern fill.
    svgId:                   String         // The SVG alternative that PowerPoint writes beside a bitmap.
    blipAlpha:               f32          = 1
    blipCrop:                Math.Vector4     // `srcRect` left, top, right and bottom as signed fractions.
    blipTile:                bool
    tileOffset:              Math.Vector2     // In pixels.
    tileScale:               Math.Vector2 = {1, 1}
    tileFlip:                String
    tileAlign:               String
    fillRect:                Math.Vector4     // `fillRect` insets of a stretched picture as fractions.
    fillImage:               String           // Base64 PNG of a picture fill, painted below the text.
    cropLeft:                u32
    cropTop:                 u32
    cropRight:               u32
    cropBottom:              u32
    star5:                   bool
    star4:                   bool
    clipPolygon:             String
    pathPadding:             f32
    flowChartExtract:        bool
    centered:                bool
    bottomed:                bool
    textAlign:               String
    bodyProperties:          bool
    noWrap:                  bool
    wrapSet:                 bool
    fontScale:               u32          = 100_000
    lineSpacingReduction:    u32
    fontScaleSet:            bool
    lineSpacingReductionSet: bool
    insetMask:               u8
    inset:                   Math.Vector4 = {9.6, 4.8, 9.6, 4.8}
    picture:                 bool
    connector:               bool
    connectorLine:           bool
    connectorReverse:        bool
    pathStroke:              bool     // The connector is drawn from its polyline, which carries any rotation.
    bentConnector:           u32      // The elbow preset's number (2 to 5), or 0 for a straight or non-connector shape.
    connectorAdjust:         Math.Vector3 = {50_000, 50_000, 50_000}
    unsupported:             bool
    omissions:               u32      // The `SlideOmission` bits that explain what `unsupported` leaves out.
    omissionFrame:           bool     // The frame only names content that the viewer does not show.
    hasTextBox:              bool     // A diagram shape states where its text lies.
    textBox:                 Math.Rectangle
    omissionOnly:            bool
    hidden:                  bool
    omittedImages:           u64
}

// What a simplified slide leaves out or only approximates. Values are bits, so a slide can collect them.
namespace SlideOmission
{
    const Picture    = 1_u32
    const Chart      = 2_u32
    const Diagram    = 4_u32
    const Object     = 8_u32
    const Table      = 16_u32
    const Outline    = 32_u32
    const Paint      = 64_u32
    const Text       = 128_u32
    const Placement  = 256_u32
    const Background = 512_u32
}

// A CSS color for an `RRGGBB` value, translucent when `alpha` is below one.
func alphaColor(rgb: string, alpha: f32)->String
{
    if alpha >= 1
    {
        return Format.toString("#%", rgb)
    }

    let value = catch StrConv.toU32(Format.toString("0x%", rgb)) orelse 0
    return Format.toString("rgba(%,%,%,%{f4})", (value >> 16) & 255, (value >> 8) & 255, value & 255, alpha)
}

// The marks and gaps of a preset dash, in multiples of the line width.
private func presetDashRatios(name: string)->Array!{f32}
{
    var result: #returntype
    switch name
    {
    case "dash":          result = [4, 3]
    case "sysDash":       result = [3, 1]
    case "dot", "sysDot": result = [1, 1]
    case "dashDot":       result = [4, 3, 1, 3]
    case "lgDash":        result = [8, 3]
    case "lgDashDot":     result = [8, 3, 1, 3]
    case "lgDashDotDot":  result = [8, 3, 1, 3, 1, 3]
    case "sysDashDot":    result = [3, 1, 1, 1]
    case "sysDashDotDot": result = [3, 1, 1, 1, 1, 1]
    }

    return result
}

private func emuValue(token: *const Package.Token, name: string)->f32
{
    let value = catch StrConv.toS64(token.attribute(name) orelse "") orelse 0

    // Keep hostile coordinates from creating enormous layout or paint regions.
    return cast(f32, Math.clamp(value, -100_000_000_s64, 100_000_000_s64)) / 9525
}

impl SlideShape
{
    // Fills the shape with a repeated tile, or marks its paint as missing when there is none.
    mtd setPattern(tile: Array!{u8})
    {
        if tile.isEmpty()
        {
            .simplify(SlideOmission.Paint)
            return
        }

        .patternTile = tile
        .blipTile    = true
        .tileAlign   = "tl"
        .tileFlip    = "none"
        .fill.clear()
    }

    // Marks the shape as drawn incompletely and records why.
    mtd simplify(omission: u32)
    {
        .unsupported = true
        .omissions   |= omission
    }

    // Whether a picture, or a pattern that is drawn as one, fills the outline.
    mtd const hasPictureFill()->bool => not .blipId.isEmpty() or not .patternTile.isEmpty()

    // An unsupported shape counts only when the slide would have shown it.
    mtd const isIncomplete()->bool => .unsupported and (.positioned or not .html.isEmpty())

    // Leaves out a shape whose outline is unknown and that holds no text: a plain box would misrepresent it.
    mtd hideUnknownOutline()
    {
        let drawn = .vector or not (.omissions & SlideOmission.Outline)
        if .unsupported and .html.isEmpty() and (not .omissions or not drawn)
        {
            .positioned = false
        }
    }

    // The outline of a preset or custom shape at its current size.
    mtd const geometry()->ShapeGeometry
    {
        if not .customOutline.isEmpty()
        {
            return customGeometry(.customOutline, .bounds.width, .bounds.height)
        }

        return .geometryKind.isEmpty() ? {} : presetGeometry(.geometryKind, .adjustments.toSlice(), .bounds.width, .bounds.height)
    }

    func parse(source: string, theme: *const SlideTheme, images: maybe *Package.ImageCatalog = null, pageWidth = 960.0)->SlideShape fail
    {
        var result: #returntype
        var scan                  = Package.Scanner.create(source)
        var token:  Package.Token
        var inTransform           = false
        var inProperties          = false
        var inLine                = false
        var inStyleLine           = false
        var inStyleFill           = false
        var inStyleFont           = false
        var inFill                = false
        var explicitFill          = false     // The shape properties already chose a fill, which a style reference must not replace.
        var explicitLine          = false
        var inFillColor           = false
        var inText                = false
        var inTextDefaults        = false
        var inTextDefaultFill     = false
        var inTextDefaultColor    = false
        var inExtensionList       = false
        var graphicFrame          = false
        var inParagraph           = false
        var inParagraphProperties = false
        var inListStyle           = false
        var inParagraphDefaults   = false
        var inBulletColor         = false
        var paragraphStyleLevel   = Swag.U32.Max
        var spacingTarget         = 0_u32     // 1 for `spcBef`, 2 for `spcAft` and 3 for `lnSpc` while one is open.
        var inTextTransform       = false
        var customStart           = Swag.U64.Max
        var inPreset              = false
        var lineWidthSet          = false
        var styleStart            = Swag.U64.Max     // Where the open `lnRef` or `fillRef` starts.
        var styleIndex            = 0_u64
        var gradientStart         = Swag.U64.Max
        var patternStart          = Swag.U64.Max
        var linePaintStart        = Swag.U64.Max     // Where the open gradient or pattern of a stroke starts.
        var inBlipFill            = false
        var inBlip                = false
        var runCount              = 0
        var sizedRuns             = 0
        var largestRun            = 0_u32
        for
        {
            let at = scan.offset
            if not scan.next(ref token)
            {
                break
            }

            if token.kind == .Start and token.isElement("extLst")
            {
                inExtensionList = true
                continue
            }
            else if token.kind == .End and token.isElement("extLst")
            {
                inExtensionList = false
                continue
            }

            if inExtensionList and inBlip and token.kind == .Start and token.isElement("svgBlip")
            {
                result.svgId = String.from(token.attribute("r:embed") orelse "")
            }

            if inExtensionList
            {
                continue
            }

            if token.kind == .End and token.isElement("blipFill")
            {
                inBlipFill = false
                inBlip     = false
            }
            else if token.kind == .End and token.isElement("blip")
            {
                inBlip = false
            }

            if token.kind == .Start
            {
                let listLevel = inListStyle ? drawingParagraphLevel(ref token) : Swag.U32.Max
                if token.isElement("pic")
                {
                    result.picture = true
                }

                if result.picture and token.isElement("srcRect")
                {
                    result.cropLeft   = catch StrConv.toU32(token.attribute("l") orelse "0") orelse 0
                    result.cropTop    = catch StrConv.toU32(token.attribute("t") orelse "0") orelse 0
                    result.cropRight  = catch StrConv.toU32(token.attribute("r") orelse "0") orelse 0
                    result.cropBottom = catch StrConv.toU32(token.attribute("b") orelse "0") orelse 0
                    if result.cropLeft >= 100_000 or
                       result.cropRight >= 100_000 or
                       result.cropTop >= 100_000 or
                       result.cropBottom >= 100_000 or
                       result.cropLeft + result.cropRight > 99_000 or
                       result.cropTop + result.cropBottom > 99_000
                    {
                        result.simplify(SlideOmission.Picture)
                        result.cropLeft   = 0
                        result.cropTop    = 0
                        result.cropRight  = 0
                        result.cropBottom = 0
                    }
                }

                if token.isElement("blipFill")
                {
                    inBlipFill = not token.empty
                }
                else if inBlipFill and token.isElement("blip")
                {
                    result.blipId = String.from(token.attribute("r:embed") orelse "")
                    inBlip        = not token.empty
                }
                else if inBlip and token.isElement("alphaModFix")
                {
                    let amount = catch StrConv.toS64(token.attribute("amt") orelse "100000") orelse 100_000
                    result.blipAlpha = cast(f32, Math.clamp(amount, 0_s64, 100_000)) / 100_000
                }
                else if inBlipFill and token.isElement("srcRect")
                {
                    func fraction(token: *const Package.Token, name: string)->f32
                    {
                        let value = catch StrConv.toS64(token.attribute(name) orelse "0") orelse 0
                        return cast(f32, Math.clamp(value, -500_000_s64, 500_000)) / 100_000
                    }

                    result.blipCrop = {fraction(ref token, "l"), fraction(ref token, "t"), fraction(ref token, "r"), fraction(ref token, "b")}
                }
                else if inBlipFill and token.isElement("fillRect")
                {
                    func inset(token: *const Package.Token, name: string)->f32
                    {
                        let value = catch StrConv.toS64(token.attribute(name) orelse "0") orelse 0
                        return cast(f32, Math.clamp(value, -500_000_s64, 500_000)) / 100_000
                    }

                    result.fillRect = {inset(ref token, "l"), inset(ref token, "t"), inset(ref token, "r"), inset(ref token, "b")}
                }
                else if inBlipFill and token.isElement("tile")
                {
                    result.blipTile = true
                    let tx = catch StrConv.toS64(token.attribute("tx") orelse "0") orelse 0
                    let ty = catch StrConv.toS64(token.attribute("ty") orelse "0") orelse 0
                    let sx = catch StrConv.toS64(token.attribute("sx") orelse "100000") orelse 100_000
                    let sy = catch StrConv.toS64(token.attribute("sy") orelse "100000") orelse 100_000
                    result.tileOffset = {cast(f32, Math.clamp(tx, -100_000_000_s64, 100_000_000)) / 9525, cast(f32, Math.clamp(ty, -100_000_000_s64, 100_000_000)) / 9525}
                    result.tileScale  = {cast(f32, Math.clamp(sx, 1_s64, 10_000_000)) / 100_000, cast(f32, Math.clamp(sy, 1_s64, 10_000_000)) / 100_000}
                    result.tileFlip   = String.from(token.attribute("flip") orelse "none")
                    result.tileAlign  = String.from(token.attribute("algn") orelse "tl")
                }

                if token.isElement("cxnSp")
                {
                    result.connector = true
                }

                if token.isElement("graphicFrame")
                {
                    graphicFrame = true
                }
                else if token.isElement("p")
                {
                    result.paragraphs.add({})
                    inParagraph = not token.empty
                }
                else if token.isElement("ph")
                {
                    result.placeholder      = true
                    result.placeholderKind  = token.attribute("type") orelse "obj"
                    result.placeholderIndex = catch StrConv.toU32(token.attribute("idx") orelse "0") orelse 0
                }
                else if token.isElement("lstStyle")
                {
                    inListStyle = not token.empty
                }
                else if listLevel < 9
                {
                    paragraphStyleLevel = token.empty ? Swag.U32.Max : listLevel
                    inParagraphDefaults = not token.empty
                    result.listTextStyles.growResize(cast(u64, listLevel) + 1)
                    result.listTextStyles[listLevel].alignment = drawingParagraphAlignment(token.attribute("algn") orelse "")
                    result.paragraphStyles.forLevel(listLevel).readLayout(ref token)
                }
                else if token.isElement("spcBef") or token.isElement("spcAft") or token.isElement("lnSpc")
                {
                    spacingTarget = token.empty ? 0 : (token.isElement("spcBef") ? 1 : (token.isElement("spcAft") ? 2 : 3))
                }
                else if spacingTarget and (token.isElement("spcPct") or token.isElement("spcPts"))
                {
                    let spacing = drawingSpacing(ref token)
                    if inListStyle and paragraphStyleLevel < result.listTextStyles.count
                    {
                        let style = ref result.listTextStyles[paragraphStyleLevel]
                        switch spacingTarget
                        {
                        case 1:  style.before = spacing
                        case 2:  style.after = spacing
                        default: style.line = spacing
                        }
                    }
                    else if inParagraphProperties and inParagraph and result.paragraphs.count
                    {
                        let paragraph = ref result.paragraphs[result.paragraphs.count - 1]
                        switch spacingTarget
                        {
                        case 1:  paragraph.before = spacing
                        case 2:  paragraph.after = spacing
                        default: paragraph.line = spacing
                        }
                    }
                }
                else if inParagraphDefaults and result.paragraphStyles.forLevel(paragraphStyleLevel).readBullet(ref token)
                {
                    // The bullet is part of the level's style.
                }
                else if inParagraphProperties and
                        inParagraph and
                        result.paragraphs[result.paragraphs.count - 1].direct.readBullet(ref token)
                {
                    // The paragraph states its own bullet.
                }
                else if (inParagraphDefaults or inParagraphProperties) and token.isElement("buClr")
                {
                    inBulletColor = not token.empty
                }
                else if inBulletColor and SlideTheme.isColorElement(ref token)
                {
                    let color = theme.colorElement(ref token)
                    if not color.isEmpty()
                    {
                        let style = inParagraphDefaults ? result.paragraphStyles.forLevel(paragraphStyleLevel) :
                                    ref result.paragraphs[result.paragraphs.count - 1].direct
                        style.bulletColor    = color
                        style.hasBulletColor = true
                    }
                }
                else if token.isElement("pPr")
                {
                    inParagraphProperties = not token.empty and inParagraph
                    if inParagraph
                    {
                        let paragraph = ref result.paragraphs[result.paragraphs.count - 1]
                        paragraph.level = catch StrConv.toU32(token.attribute("lvl") orelse "0") orelse 0
                        paragraph.direct.readLayout(ref token)
                    }
                }
                else if inParagraphProperties and token.isElement("tab")
                {
                    let position  = Math.max(emuValue(ref token, "pos"), 0)
                    let alignment = token.attribute("algn") orelse "l"
                    let paragraph = ref result.paragraphs[result.paragraphs.count - 1]
                    let kind      = alignment == "ctr" ? " center" : alignment == "r" ? " right" : alignment == "dec" ? " decimal" : ""
                    paragraph.tabs += paragraph.tabs.isEmpty() ? "" : ","
                    paragraph.tabs += Format.toString("%{f4}vw%", position / pageWidth * 100, kind)
                }
                else if token.isElement("cNvPr")
                {
                    result.hidden = token.attribute("hidden") == "1" or token.attribute("hidden") == "true"
                }
                else if token.isElement("spPr")
                {
                    inProperties = not token.empty
                }
                else if token.isElement("xfrm")
                {
                    inTransform = not token.empty
                    let rotation      = token.attribute("rot") orelse "0"
                    let rotationUnits = catch StrConv.toS64(rotation) orelse Swag.S64.Max
                    if rotationUnits < -21_600_000 or rotationUnits > 21_600_000
                    {
                        result.simplify(SlideOmission.Placement)
                    }
                    else
                    {
                        result.rotation = cast(f32, rotationUnits) / 60_000
                    }

                    result.flipHorizontal = token.attribute("flipH") == "1" or token.attribute("flipH") == "true"
                    result.flipVertical   = token.attribute("flipV") == "1" or token.attribute("flipV") == "true"
                }
                else if inTransform and token.isElement("off")
                {
                    result.bounds.x  = emuValue(ref token, "x")
                    result.bounds.y  = emuValue(ref token, "y")
                    result.hasOffset = true
                }
                else if inTransform and token.isElement("ext")
                {
                    result.bounds.width  = emuValue(ref token, "cx")
                    result.bounds.height = emuValue(ref token, "cy")
                    result.hasExtent     = result.bounds.width > 0 and result.bounds.height > 0
                }
                else if token.isElement("txXfrm")
                {
                    inTextTransform = not token.empty
                }
                else if inTextTransform and token.isElement("off")
                {
                    result.textBox.x = emuValue(ref token, "x")
                    result.textBox.y = emuValue(ref token, "y")
                }
                else if inTextTransform and token.isElement("ext")
                {
                    result.textBox.width  = emuValue(ref token, "cx")
                    result.textBox.height = emuValue(ref token, "cy")
                    result.hasTextBox     = result.textBox.width > 0 and result.textBox.height > 0
                }
                else if token.isElement("txBody")
                {
                    inText = not token.empty
                }
                else if inText and token.isElement("bodyPr")
                {
                    result.bodyProperties = token.attribute("anchor") != null
                    result.centered       = token.attribute("anchor") == "ctr"
                    result.bottomed       = token.attribute("anchor") == "b"
                    if let direction = token.attribute("vert") where not graphicFrame
                    {
                        result.textDirection = direction == "vert270" ? "vert270" :
                                               direction == "vert" or direction == "eaVert" ? "vert" :
                                               direction == "horz" ? "horz" : "stacked"
                    }

                    result.columns = catch StrConv.toU32(token.attribute("numCol") orelse "") orelse 0
                    if let wrap = token.attribute("wrap") where not graphicFrame
                    {
                        result.noWrap  = wrap == "none"
                        result.wrapSet = true
                    }

                    if token.attribute("lIns")
                    {
                        result.inset.x   = Math.max(emuValue(ref token, "lIns"), 0)
                        result.insetMask |= 1
                    }

                    if token.attribute("tIns")
                    {
                        result.inset.y   = Math.max(emuValue(ref token, "tIns"), 0)
                        result.insetMask |= 2
                    }

                    if token.attribute("rIns")
                    {
                        result.inset.z   = Math.max(emuValue(ref token, "rIns"), 0)
                        result.insetMask |= 4
                    }

                    if token.attribute("bIns")
                    {
                        result.inset.w   = Math.max(emuValue(ref token, "bIns"), 0)
                        result.insetMask |= 8
                    }
                }
                else if inText and token.isElement("normAutofit")
                {
                    if let fontScale = token.attribute("fontScale")
                    {
                        let scale = catch StrConv.toU32(fontScale) orelse 0
                        if scale > 0 and scale <= 100_000
                        {
                            result.fontScale    = scale
                            result.fontScaleSet = true
                        }
                    }

                    if let reduction = token.attribute("lnSpcReduction")
                    {
                        let value = catch StrConv.toU32(reduction) orelse Swag.U32.Max
                        if value <= 100_000
                        {
                            result.lineSpacingReduction    = value
                            result.lineSpacingReductionSet = true
                        }
                    }
                }
                else if inText and (token.isElement("r") or token.isElement("fld"))
                {
                    runCount += 1
                    if inParagraph
                    {
                        let paragraph = ref result.paragraphs[result.paragraphs.count - 1]
                        paragraph.runs    += 1
                        paragraph.unsized += 1
                    }
                }
                else if inText and token.isElement("rPr")
                {
                    let size = catch StrConv.toU32(token.attribute("sz") orelse "") orelse 0
                    if size
                    {
                        sizedRuns  += 1
                        largestRun = Math.max(largestRun, size)
                        if inParagraph and result.paragraphs.count
                        {
                            let paragraph = ref result.paragraphs[result.paragraphs.count - 1]
                            paragraph.fontSize = Math.max(paragraph.fontSize, size)
                            paragraph.unsized  -= Math.min(paragraph.unsized, 1)
                            if paragraph.runs == 1
                            {
                                paragraph.leadSize = size
                            }
                        }
                    }
                }
                else if inText and inParagraph and token.isElement("endParaRPr")
                {
                    let size = catch StrConv.toU32(token.attribute("sz") orelse "") orelse 0
                    if size and
                       result.paragraphs.count and
                       not result.paragraphs[result.paragraphs.count - 1].fontSize
                    {
                        result.paragraphs[result.paragraphs.count - 1].fontSize = size
                    }
                }
                else if inText and token.isElement("defRPr")
                {
                    let size = catch StrConv.toU32(token.attribute("sz") orelse "") orelse 0
                    if inListStyle and size and paragraphStyleLevel < result.listTextStyles.count
                    {
                        result.listTextStyles[paragraphStyleLevel].fontSize = size
                    }

                    if inListStyle and paragraphStyleLevel < result.listTextStyles.count
                    {
                        let style = ref result.listTextStyles[paragraphStyleLevel]
                        if let bold = token.attribute("b")
                        {
                            style.weight = bold == "1" or bold == "true" or bold == "on" ? 700 : 400
                        }

                        if let italic = token.attribute("i")
                        {
                            style.slant = italic == "1" or italic == "true" or italic == "on" ? "italic" : "normal"
                        }
                    }

                    if inParagraphDefaults and size
                    {
                        let style = result.paragraphStyles.forLevel(paragraphStyleLevel)
                        style.fontSize    = size
                        style.hasFontSize = true
                    }
                    else if not inParagraphDefaults and not result.fontSize
                    {
                        result.fontSize = size
                    }

                    if inListStyle and paragraphStyleLevel == 0 and token.attribute("b") != null
                    {
                        let bold = token.attribute("b") orelse ""
                        result.textBold    = bold == "1" or bold == "true" or bold == "on"
                        result.textBoldSet = true
                    }

                    if inListStyle and paragraphStyleLevel == 0 and token.attribute("i") != null
                    {
                        let italic = token.attribute("i") orelse ""
                        result.textItalic    = italic == "1" or italic == "true" or italic == "on"
                        result.textItalicSet = true
                    }

                    inTextDefaults = not token.empty
                }
                else if inTextDefaults and
                        inListStyle and
                        paragraphStyleLevel == 0 and
                        token.isElement("latin")
                {
                    result.fontFamily = String.from(token.attribute("typeface") orelse "")
                }
                else if inTextDefaults and token.isElement("solidFill")
                {
                    inTextDefaultFill = not token.empty
                }
                else if inTextDefaultFill and SlideTheme.isColorElement(ref token)
                {
                    let color = theme.colorElement(ref token)
                    if not color.isEmpty()
                    {
                        deref result.textColorSlot(paragraphStyleLevel, inParagraph) = color
                        inTextDefaultColor = not token.empty
                    }
                }
                else if inTextDefaultColor and (token.isElement("tint") or token.isElement("shade") or token.isElement("alpha"))
                {
                    let color = result.textColorSlot(paragraphStyleLevel, inParagraph)
                    deref color = theme.transformColorElement(deref color, ref token)
                }
                else if inTextDefaultColor and (token.isElement("lumMod") or token.isElement("lumOff"))
                {
                    let color = result.textColorSlot(paragraphStyleLevel, inParagraph)
                    deref color = theme.transformLuminance(deref color, ref token)
                }
                else if inProperties and token.isElement("prstGeom")
                {
                    let kind = token.attribute("prst") orelse "rect"
                    result.round            = kind == "roundRect"
                    result.ellipse          = kind == "ellipse"
                    result.diamond          = kind == "diamond"
                    result.triangle         = kind == "triangle"
                    result.rightArrow       = kind == "rightArrow"
                    result.octagon          = kind == "octagon"
                    result.wedgeRectCallout = kind == "wedgeRectCallout"
                    result.lineShape        = kind == "line" and not result.connector
                    result.star5            = kind == "star5"
                    result.star4            = kind == "star4"
                    result.flowChartExtract = kind == "flowChartExtract"
                    result.connectorLine    = result.connector and (kind == "line" or kind == "straightConnector1")
                    if result.connector and Utf8.startsWith(kind, "bentConnector") and kind.count == 14
                    {
                        let number = catch StrConv.toU32(kind[13 to]) orelse 0
                        result.bentConnector = number >= 2 and number <= 5 ? number : 0
                    }

                    result.geometryKind = kind
                    inPreset = not token.empty
                    if not isKnownPreset(kind) and
                       not result.connectorLine and
                       not result.bentConnector and
                       kind != "line"
                    {
                        result.simplify(SlideOmission.Outline)
                    }
                }
                else if inPreset and token.isElement("gd") and result.adjustments.count < 16
                {
                    let formula = token.attribute("fmla") orelse ""
                    let value   = Utf8.startsWith(formula, "val ") ? catch StrConv.toS64(formula[4 to]) orelse 0 : 0
                    let name    = token.attribute("name") orelse ""
                    result.adjustments.add(GeometryAdjustment{name, cast(f64, value)})
                    if name == "adj1"
                    {
                        result.calloutAdjust.x   = cast(f32, value)
                        result.connectorAdjust.x = cast(f32, value)
                    }
                    else if name == "adj2"
                    {
                        result.calloutAdjust.y   = cast(f32, value)
                        result.connectorAdjust.y = cast(f32, value)
                    }
                    else if name == "adj3"
                    {
                        result.connectorAdjust.z = cast(f32, value)
                    }
                }
                else if inProperties and token.isElement("custGeom") and not token.empty
                {
                    customStart = at
                }
                else if inProperties and token.isElement("custGeom")
                {
                    result.simplify(SlideOmission.Outline)
                }
                else if inProperties and token.isElement("ln")
                {
                    inLine           = not token.empty
                    lineWidthSet     = token.attribute("w") != null
                    result.lineWidth = Math.max(emuValue(ref token, "w"), 1)
                }
                else if inLine and token.isElement("miter")
                {
                    result.miterJoin = true
                }
                else if token.isElement("lnRef")
                {
                    inStyleLine = not token.empty
                    styleIndex  = catch StrConv.toU64(token.attribute("idx") orelse "1") orelse 1
                    let style = theme.lineStyle(styleIndex)
                    if style.width > 0 and not lineWidthSet
                    {
                        result.lineWidth = style.width
                    }

                    result.miterJoin = result.miterJoin or style.miter
                }
                else if token.isElement("fillRef")
                {
                    inStyleFill = not token.empty
                    styleStart  = scan.offset
                    styleIndex  = catch StrConv.toU64(token.attribute("idx") orelse "1") orelse 1
                }
                else if token.isElement("fontRef")
                {
                    inStyleFont = not token.empty
                    result.fontReference = token.attribute("idx") == "major" ? "major" : token.attribute("idx") == "minor" ? "minor" : ""
                }
                else if inStyleFont and SlideTheme.isColorElement(ref token)
                {
                    result.textColor = theme.colorElement(ref token)
                }
                else if inStyleLine and
                        not explicitLine and
                        styleIndex and
                        (token.isElement("schemeClr") or token.isElement("srgbClr"))
                {
                    let value = token.attribute("val") orelse ""
                    result.line = token.isElement("schemeClr") ? theme.color(value) : String.from(value)
                }
                else if inStyleLine and
                        not explicitLine and
                        (token.isElement("tint") or token.isElement("shade"))
                {
                    result.line = theme.transformColorElement(result.line, ref token)
                }
                else if inStyleFill and
                        not explicitFill and
                        styleIndex and
                        (token.isElement("schemeClr") or token.isElement("srgbClr"))
                {
                    let value = token.attribute("val") orelse ""
                    result.fill    = token.isElement("schemeClr") ? theme.color(value) : String.from(value)
                    result.hasFill = Package.isRgbHex(result.fill)
                }
                else if inLine and
                        (token.isElement("headEnd") or token.isElement("tailEnd")) and
                        token.attribute("type") != null and
                        token.attribute("type") != "none"
                {
                    if token.isElement("headEnd")
                    {
                        result.headArrow = readLineArrow(ref token)
                        result.lineHead  = result.headArrow.kind.count != 0
                    }
                    else
                    {
                        result.tailArrow = readLineArrow(ref token)
                        result.lineTail  = result.tailArrow.kind.count != 0
                    }
                }
                else if inLine and token.isElement("prstDash") and token.attribute("val") != "solid"
                {
                    let dash = token.attribute("val") orelse ""
                    result.lineStyle  = dash == "dot" or dash == "sysDot" ? "dotted" : "dashed"
                    result.dashRatios = presetDashRatios(dash)
                }
                else if inProperties and token.isElement("noFill")
                {
                    if inLine
                    {
                        result.line.clear()
                        explicitLine = true
                    }
                    else
                    {
                        result.fill.clear()
                        result.hasFill = true
                        explicitFill   = true
                    }
                }
                else if inProperties and not inLine and token.isElement("gradFill")
                {
                    result.hasFill = true
                    explicitFill   = true
                    if token.empty
                    {
                        result.simplify(SlideOmission.Paint)
                    }
                    else
                    {
                        gradientStart = scan.offset
                    }
                }
                else if inProperties and
                        inLine and
                        (token.isElement("gradFill") or token.isElement("pattFill"))
                {
                    // One color stands for the gradient or the pattern of a stroke.
                    explicitLine   = true
                    linePaintStart = token.empty ? Swag.U64.Max : scan.offset
                    result.simplify(SlideOmission.Paint)
                }
                else if inProperties and token.isElement("pattFill")
                {
                    result.hasFill = true
                    explicitFill   = true
                    patternStart   = token.empty ? Swag.U64.Max : at
                }
                else if inProperties and token.isElement("solidFill")
                {
                    inFill = not token.empty
                    if not inLine
                    {
                        result.hasFill = true
                        explicitFill   = true
                    }
                    else
                    {
                        explicitLine = true
                    }
                }
                else if inFill and SlideTheme.isColorElement(ref token)
                {
                    let color = theme.colorElement(ref token)
                    if not color.isEmpty()
                    {
                        if inLine
                        {
                            result.line = color
                        }
                        else
                        {
                            result.fill = color
                        }
                    }

                    inFillColor = not token.empty
                }
                else if inFillColor and (token.isElement("tint") or token.isElement("shade") or token.isElement("alpha"))
                {
                    if inLine
                    {
                        result.line = theme.transformColorElement(result.line, ref token)
                    }
                    else if token.isElement("alpha")
                    {
                        let amount = catch StrConv.toU32(token.attribute("val") orelse "") orelse Swag.U32.Max
                        if amount <= 100_000
                        {
                            result.fillAlpha = cast(f32, amount) / 100_000
                        }
                    }
                    else
                    {
                        result.fill = theme.transformColorElement(result.fill, ref token)
                    }
                }
                else if inFillColor and (token.isElement("lumMod") or token.isElement("lumOff"))
                {
                    let color = inLine ? ref result.line : ref result.fill
                    deref color = theme.transformLuminance(deref color, ref token)
                }
            }
            else if token.kind == .End
            {
                if token.isElement("xfrm")
                {
                    inTransform = false
                }
                else if token.isElement("txXfrm")
                {
                    inTextTransform = false
                }
                else if token.isElement("spPr")
                {
                    inProperties = false
                }
                else if token.isElement("txBody")
                {
                    inText = false
                }
                else if token.isElement("p")
                {
                    inParagraph = false
                }
                else if token.isElement("defRPr")
                {
                    inTextDefaults = false
                }
                else if linePaintStart != Swag.U64.Max and (token.isElement("gradFill") or token.isElement("pattFill"))
                {
                    let color = theme.transformedColor(source[linePaintStart until scan.offset], linearTintShade: true)
                    if not color.isEmpty()
                    {
                        result.line = color
                    }

                    linePaintStart = Swag.U64.Max
                }
                else if token.isElement("pattFill") and patternStart != Swag.U64.Max
                {
                    result.setPattern(drawingPatternTile(source[patternStart until scan.offset], theme))
                    patternStart = Swag.U64.Max
                }
                else if token.isElement("gradFill") and gradientStart != Swag.U64.Max
                {
                    result.gradient     = readDrawingGradient(source[gradientStart until scan.offset], theme)
                    result.fillGradient = result.gradient.css
                    if result.gradient.approximate or result.fillGradient.isEmpty()
                    {
                        result.simplify(SlideOmission.Paint)
                    }

                    gradientStart = Swag.U64.Max
                }
                else if token.isElement("solidFill")
                {
                    if inTextDefaultFill
                    {
                        inTextDefaultFill = false
                    }
                    else
                    {
                        inFill = false
                    }
                }
                else if SlideTheme.isColorElement(ref token)
                {
                    if inTextDefaultColor
                    {
                        inTextDefaultColor = false
                    }
                    else
                    {
                        inFillColor = false
                    }
                }
                else if token.isElement("ln")
                {
                    inLine = false
                }
                else if token.isElement("lnRef")
                {
                    inStyleLine = false
                }
                else if token.isElement("fillRef")
                {
                    if inStyleFill and not explicitFill and styleIndex and styleStart != Swag.U64.Max
                    {
                        // The theme's fill list draws the color that the reference names.
                        let color = theme.transformedColor(source[styleStart until scan.offset], linearTintShade: true)
                        if not color.isEmpty()
                        {
                            result.fill    = color
                            result.hasFill = true
                        }

                        let fill = theme.fillStyle(styleIndex, result.fill)
                        if not fill.color.isEmpty()
                        {
                            result.fill = fill.color
                        }

                        result.gradient     = fill.gradient
                        result.fillGradient = fill.gradient.css
                    }

                    inStyleFill = false
                }
                else if token.isElement("custGeom") and customStart != Swag.U64.Max
                {
                    // Bounded with the part, and far above what any authored freeform holds.
                    if scan.offset - customStart <= 1024 * 1024
                    {
                        result.customOutline = source[customStart until scan.offset]
                    }

                    customStart = Swag.U64.Max
                }
                else if token.isElement("prstGeom")
                {
                    inPreset = false
                }
                else if token.isElement("fontRef")
                {
                    inStyleFont = false
                }
                else if token.isElement("pPr")
                {
                    inParagraphProperties = false
                }
                else if token.isElement("spcBef") or token.isElement("spcAft") or token.isElement("lnSpc")
                {
                    spacingTarget = 0
                }
                else if token.isElement("p")
                {
                    inParagraph = false
                }
                else if inListStyle and drawingParagraphLevel(ref token) < 9
                {
                    inParagraphDefaults = false
                    paragraphStyleLevel = Swag.U32.Max
                }
                else if token.isElement("lstStyle")
                {
                    inListStyle = false
                }
                else if token.isElement("buClr")
                {
                    inBulletColor = false
                }
            }
        }

        if scan.damaged
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        if result.connector
        {
            let horizontal      = result.bounds.width > 0 and result.bounds.height == 0
            let vertical        = result.bounds.width == 0 and result.bounds.height > 0
            let diagonal        = result.bounds.width > 0 and result.bounds.height > 0
            let simpleTransform = not result.rotation
            result.connectorReverse = result.flipHorizontal != result.flipVertical

            // The clipped polygon of a diagonal would cut off its arrowheads, so lines with heads use the polyline too.
            // A dash pattern also needs the polyline, since a clipped polygon cannot carry one.
            let dashed = result.lineStyle != "solid" and not result.dashRatios.isEmpty()
            result.pathStroke = result.bentConnector != 0 or
                                result.isCurvedConnector() or
                                (result.connectorLine and
                                 (not simpleTransform or
                                  dashed or
                                  result.lineHead or
                                  result.lineTail))
            result.positioned = result.hasOffset and
                                (result.pathStroke ?
                                 (result.hasExtent or (result.connectorLine and (horizontal or vertical))) :
                                 (horizontal or vertical or diagonal))
            if not (result.connectorLine or result.bentConnector or result.isCurvedConnector()) or
               not result.positioned or
               result.line.isEmpty()
            {
                result.simplify(SlideOmission.Outline)
            }

            if (diagonal or result.pathStroke) and
               result.lineStyle != "solid" and
               (result.dashRatios.isEmpty() or not result.pathStroke)
            {
                // The diagonal stroke is a clipped polygon, which cannot carry a dash pattern.
                result.simplify(SlideOmission.Paint)
            }
        }
        else
        {
            result.positioned = result.hasOffset and
                                (result.hasExtent or
                                 (result.lineShape and (result.bounds.width > 0 or result.bounds.height > 0)))
            result.pathStroke = result.lineShape and result.positioned and (result.lineHead or result.lineTail)
        }

        if result.textDirection == "stacked" or result.columns > 1
        {
            result.simplify(SlideOmission.Text)
        }

        if images
        {
            let text = try SlideText.parse(source, images, theme, pageWidth, fontScale: cast(f32, result.fontScale) / 100_000)
            result.html          = text.html
            result.plainText     = text.plainText
            result.omittedImages = text.omittedImages
            if text.bullets.count == result.paragraphs.count
            {
                for ref paragraph, index in result.paragraphs
                {
                    paragraph.bullet = text.bullets[index]
                }
            }

            if text.requiresSimplified
            {
                result.simplify(SlideOmission.Text)
            }
        }

        if not result.listTextStyles.isEmpty() and not result.listTextStyles[0].color.isEmpty()
        {
            result.textColor = result.listTextStyles[0].color
        }

        result.chooseOutline()
        if result.hasTextBox
        {
            // The text box moves with the shape once it is stored relative to it.
            result.textBox.x -= result.bounds.x
            result.textBox.y -= result.bounds.y
        }

        if not result.fontSize and not result.listTextStyles.isEmpty()
        {
            result.fontSize = result.listTextStyles[0].fontSize
        }

        // Lines follow the text that is drawn: when every run states its size, the largest one replaces the list default.
        if runCount and runCount == sizedRuns
        {
            result.fontSize = largestRun
        }

        return result
    }

    mtd const isCurvedConnector()->bool => .connector and Utf8.startsWith(.geometryKind, "curvedConnector")

    // Decides whether the shape is a CSS box or a drawing of its evaluated outline. The box is kept for the plain
    // outlines it draws exactly: rectangles, ellipses, and filled shapes at their default proportions.
    private mtd chooseOutline()
    {
        if .connector
        {
            return
        }

        if not .customOutline.isEmpty()
        {
            if not .fill.isEmpty() and
               .fillGradient.isEmpty() and
               .line.isEmpty() and
               .plainText.isEmpty()
            {
                .clipPolygon = readLinearCustomPath(.customOutline)
            }

            .vector = .clipPolygon.isEmpty()
            let outline = .vector ? .geometry() : ShapeGeometry{}
            if .vector and outline.paths.isEmpty()
            {
                .vector = false
                .simplify(SlideOmission.Outline)
            }
        }
        else if .lineShape or .geometryKind.isEmpty() or not isKnownPreset(.geometryKind)
        {
            // A line is drawn from its box and an unknown preset keeps the plain box.
        }
        else
        {
            let outlined = not .line.isEmpty() and .lineWidth > 0
            let dashed   = outlined and .lineStyle != "solid"
            let boxed    = .geometryKind == "rect" or .geometryKind == "ellipse" or .geometryKind == "roundRect"
            let polygon  = .diamond or .triangle or .rightArrow or .octagon or .star5 or .star4
            if .geometryKind == "rect" or .geometryKind == "ellipse"
            {
                // A picture fill would cover the inner half of a CSS border.
                .vector = outlined and not .picture and .hasPictureFill()
            }
            else if .geometryKind == "roundRect"
            {
                .vector = not .adjustments.isEmpty() or dashed or .hasPictureFill()
            }
            else if .wedgeRectCallout
            {
                .vector = .fill.isEmpty() or not .fillGradient.isEmpty() or dashed
            }
            else
            {
                .vector = not polygon or outlined or not .adjustments.isEmpty() or .hasPictureFill()
            }

            if .vector and not boxed
            {
                let outline = .geometry()
                if outline.approximate or outline.paths.isEmpty()
                {
                    .simplify(SlideOmission.Outline)
                    .vector = not outline.paths.isEmpty()
                }
            }
        }

        // A stroked outline may lie on a line, which leaves one side of its box empty.
        .positioned = .positioned or (.vector and .hasOffset and (.bounds.width > 0 or .bounds.height > 0))
    }

    // Draws the evaluated outline as one image that covers the paths, their stroke and their arrowheads. The image
    // lies in the shape's box, which carries the rotation and the flips.
    mtd const vectorHtml(width, height: f32)->String
    {
        let outline        = .geometry()
        let stroke         = .line.isEmpty() ? 0.0_f32 : .lineWidth
        let heads          = stroke > 0 and (.lineHead or .lineTail)
        let reach          = heads ? Math.max(.headArrow.reach(stroke), .tailArrow.reach(stroke)) : 0.0_f32
        let padding        = stroke * 2 + reach + 1
        let extent         = outline.extent()
        let left           = Math.min(extent.x, 0) - padding
        let top            = Math.min(extent.y, 0) - padding
        let boxW           = Math.max(extent.right(), .bounds.width) + padding - left
        let boxH           = Math.max(extent.bottom(), .bounds.height) + padding - top
        let offset         = Math.Vector2{-left, -top}
        var source: String = Format.toString("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"%{f2}\" height=\"%{f2}\" viewBox=\"0 0 %{f2} %{f2}\">", boxW, boxH, boxW, boxH)
        var paint:  String
        if not .gradient.stops.isEmpty() and not .fillGradient.isEmpty()
        {
            source += .gradient.svg("fill", {offset.x, offset.y, .bounds.width, .bounds.height})
            paint  = "url(#fill)"
        }
        else if not .fill.isEmpty() and .fillImage.isEmpty()
        {
            paint = Format.toString("#%", .fill)
        }

        for ref path in outline.paths
        {
            let data = path.svgData(offset)
            if not paint.isEmpty() and path.fill != .None
            {
                source += Format.toString("<path d=\"%\" fill=\"%\" fill-opacity=\"%{f3}\" fill-rule=\"evenodd\"/>", data, paint, .fillAlpha)
            }

            // A shaded face of a solid preset mixes black or white into the same fill.
            if path.fill != .None and
               path.fill != .Normal and
               (not paint.isEmpty() or not .fillImage.isEmpty())
            {
                let dark   = path.fill == .Darken or path.fill == .DarkenLess
                let strong = path.fill == .Darken or path.fill == .Lighten
                source += Format.toString("<path d=\"%\" fill=\"%\" fill-opacity=\"%{f3}\" fill-rule=\"evenodd\"/>",
                                          data,
                                          dark ? "#000000" : "#FFFFFF",
                                          (strong ? 0.4_f32 : 0.2) * .fillAlpha)
            }

            if stroke <= 0 or not path.stroked
            {
                continue
            }

            // The stroke of an open path stops inside its heads.
            var line = data
            if heads and path.strokeEnd(true).open
            {
                let ends = trimPolyline(trimPolyline(path.polyline().toSlice(), .headArrow.trim(stroke), false).toSlice(), .tailArrow.trim(stroke), true)
                line.clear()
                for point, index in ends
                {
                    line += index ? "L" : "M"
                    line += Format.toString("%{f2} %{f2}", point.x + offset.x, point.y + offset.y)
                }
            }

            source += Format.toString("<path d=\"%\" fill=\"none\" stroke=\"#%\" stroke-width=\"%{f3}\" stroke-opacity=\"%{f3}\" stroke-linejoin=\"%\"",
                                      line,
                                      .line,
                                      stroke,
                                      .lineAlpha,
                                      .miterJoin ? "miter" : "round")
            if .lineStyle != "solid" and not .dashRatios.isEmpty()
            {
                source += " stroke-dasharray=\""
                for ratio, index in .dashRatios
                {
                    source += index ? "," : ""
                    source += Format.toString("%{f3}", ratio * stroke)
                }

                source += "\""
            }

            source += "/>"
            for tail in [false, true] where tail ? .lineTail : .lineHead
            {
                let end = path.strokeEnd(tail)
                if end.open
                {
                    let mark = tail ? .tailArrow : .headArrow
                    source += "<path d=\""
                    for point, index in mark.outline(end.at, end.from, stroke)
                    {
                        source += index ? "L" : "M"
                        source += Format.toString("%{f2} %{f2}", point.x + offset.x, point.y + offset.y)
                    }

                    source += Format.toString("Z\" fill=\"#%\" fill-opacity=\"%{f3}\"/>", .line, .lineAlpha)
                }
            }
        }

        source += "</svg>"
        return Format.toString("<img alt=\"\" style=\"position:absolute;left:%{f4}vw;top:%{f4}vh;width:%{f4}vw;height:%{f4}vh;max-width:none\" src=\"data:image/svg+xml;base64,%\">",
                               left / width * 100,
                               top / height * 100,
                               boxW / width * 100,
                               boxH / height * 100,
                               Base64.encode(cast([..] const u8, source.toString())))
    }

    // The text box's insets, measured from the shape's bounds. A preset or custom outline keeps text off its corners.
    mtd const textInset()->Math.Vector4
    {
        var result = .inset
        if (.geometryKind == "rect" and not .hasTextBox) or .lineShape or .connector
        {
            return result
        }

        let outline = .hasTextBox ? ShapeGeometry{textArea: .textBox, hasTextArea: true} : .geometry()
        if outline.hasTextArea and outline.textArea.width > 1 and outline.textArea.height > 1
        {
            result.x += Math.max(outline.textArea.x, 0)
            result.y += Math.max(outline.textArea.y, 0)
            result.z += Math.max(.bounds.width - outline.textArea.right(), 0)
            result.w += Math.max(.bounds.height - outline.textArea.bottom(), 0)
        }

        // Insets larger than the box would stretch it.
        let border = .vector or .line.isEmpty() ? 0.0_f32 : 2 * .lineWidth
        let across = result.x + result.z
        let down   = result.y + result.w
        let width  = Math.max(.bounds.width - border, 0)
        let height = Math.max(.bounds.height - border, 0)
        if across > width
        {
            result.x *= width / across
            result.z *= width / across
        }

        if down > height
        {
            result.y *= height / down
            result.w *= height / down
        }

        return result
    }

    mtd const isTextTurned()->bool
    {
        return (.textDirection == "vert" or .textDirection == "vert270") and
               not .picture and
               not .connector and
               not .lineShape and
               not .plainText.isEmpty()
    }

    // The text of a body that reads downward or upward: a box as wide as the shape is tall, turned by a quarter
    // about the shape's center.
    mtd const turnedTextHtml(width, height: f32)->String
    {
        let inset    = .textInset()
        let downward = .textDirection == "vert"

        // The insets belong to the sides of the shape: the first line runs along its right side when the text
        // reads downward, and along its left side when it reads upward.
        let padding = downward ? Math.Vector4{inset.z, inset.w, inset.x, inset.y} : Math.Vector4{inset.x, inset.y, inset.z, inset.w}
        return Format.toString("<div style=\"position:absolute;box-sizing:border-box;left:%{f4}vw;top:%{f4}vh;width:%{f4}vw;height:%{f4}vw;padding:%{f4}vw %{f4}vw %{f4}vw %{f4}vw;display:flex;flex-direction:column;justify-content:%;transform-origin:50%% 50%%;transform:rotate(%deg);z-index:1\">%</div>",
                               (.bounds.width - .bounds.height) / 2 / width * 100,
                               (.bounds.height - .bounds.width) / 2 / height * 100,
                               .bounds.height / width * 100,
                               .bounds.width / width * 100,
                               padding.x / width * 100,
                               padding.y / width * 100,
                               padding.z / width * 100,
                               padding.w / width * 100,
                               .centered ? "center" : .bottomed ? "flex-end" : "flex-start",
                               downward ? 90 : -90,
                               .html)
    }

    // Lists the corners of an elbow connector in slide space: the preset's polyline, mirrored by
    // the flips and then turned about the bounds' center, as DrawingML applies its transform.
    mtd const connectorPath()->Array!{Math.Vector2}
    {
        var result: #returntype
        let width  = .bounds.width
        let height = .bounds.height
        let first  = width * .connectorAdjust.x / 100_000
        let second = height * .connectorAdjust.y / 100_000
        let third  = width * .connectorAdjust.z / 100_000
        var local:  Array!{Math.Vector2}
        let curve  = .isCurvedConnector() ? .geometry() : ShapeGeometry{}
        if curve.paths.count
        {
            local = curve.paths[0].polyline()
        }
        else
        {
            local.add(Math.Vector2{0, 0})
        }

        if .bentConnector == 0
        {
            // A straight connector is the diagonal of its bounds, and a curved one already has its points.
        }
        else if .bentConnector == 2
        {
            local.add(Math.Vector2{width, 0})
        }
        else if .bentConnector == 3
        {
            local.add(Math.Vector2{first, 0})
            local.add(Math.Vector2{first, height})
        }
        else if .bentConnector == 4
        {
            local.add(Math.Vector2{first, 0})
            local.add(Math.Vector2{first, second})
            local.add(Math.Vector2{width, second})
        }
        else
        {
            local.add(Math.Vector2{first, 0})
            local.add(Math.Vector2{first, second})
            local.add(Math.Vector2{third, second})
            local.add(Math.Vector2{third, height})
        }

        if curve.paths.isEmpty()
        {
            local.add(Math.Vector2{width, height})
        }

        let radians = cast(f32, .rotation * Math.ConstF32.Pi / 180)
        let sine    = Math.sin(radians)
        let cosine  = Math.cos(radians)
        for point in local
        {
            let x = (.flipHorizontal ? width - point.x : point.x) - width / 2
            let y = (.flipVertical ? height - point.y : point.y) - height / 2
            result.add(Math.Vector2{.bounds.x + width / 2 + x * cosine - y * sine,
                                    .bounds.y + height / 2 + x * sine + y * cosine})
        }

        return result
    }

    // Draws an elbow connector as one polygon around its polyline plus arrowheads at its ends.
    // The element covers the stroke's extent, so no half of the line is cut off at the bounds.
    mtd const connectorHtml(width, height: f32)->String
    {
        var result: #returntype
        var points: Array!{Math.Vector2}
        for point in .connectorPath()
        {
            if points.isEmpty() or
               Math.abs(point.x - points[points.count - 1].x) > 0.01 or
               Math.abs(point.y - points[points.count - 1].y) > 0.01
            {
                points.add(point)
            }
        }

        if points.count < 2
        {
            return result
        }

        // Each head lies on an end of the path and points outward. The stroke stops inside it.
        var heads: Array!{Array!{Math.Vector2}}
        for tail in [false, true] where tail ? .lineTail : .lineHead
        {
            let mark = tail ? .tailArrow : .headArrow
            let last = points.count - 1
            heads.add(mark.outline(points[tail ? last : 0], points[tail ? last - 1 : 1], .lineWidth))
        }

        points = trimPolyline(points.toSlice(), .headArrow.trim(.lineWidth), false)
        points = trimPolyline(points.toSlice(), .tailArrow.trim(.lineWidth), true)
        var outlines: Array!{Array!{Math.Vector2}}
        if .lineStyle != "solid" and not .dashRatios.isEmpty()
        {
            var pattern: Array!{f32}
            for ratio in .dashRatios
            {
                pattern.add(ratio * .lineWidth)
            }

            for dash in dashPaths(points.toSlice(), pattern.toSlice())
            {
                outlines.add(strokeOutline(dash.toSlice(), .lineWidth))
            }
        }

        if outlines.isEmpty()
        {
            outlines.add(strokeOutline(points.toSlice(), .lineWidth))
        }

        for ref head in heads
        {
            outlines.add(head)
        }

        var low  = Math.Vector2{Swag.F32.Max, Swag.F32.Max}
        var high = Math.Vector2{-Swag.F32.Max, -Swag.F32.Max}

        func include(point: Math.Vector2, low, high: *Math.Vector2)
        {
            low.x  = Math.min(low.x, point.x)
            low.y  = Math.min(low.y, point.y)
            high.x = Math.max(high.x, point.x)
            high.y = Math.max(high.y, point.y)
        }

        for outline in outlines
        {
            for point in outline
            {
                include(point, ref low, ref high)
            }
        }

        let boxWidth  = Math.max(high.x - low.x, 0.01)
        let boxHeight = Math.max(high.y - low.y, 0.01)
        result += Format.toString("<div style=\"position:absolute;box-sizing:border-box;left:%{f4}%%;top:%{f4}%%;width:%{f4}%%;height:%{f4}%%\">",
                                  low.x / width * 100,
                                  low.y / height * 100,
                                  boxWidth / width * 100,
                                  boxHeight / height * 100)
        for outline in outlines where outline.count
        {
            result += Format.toString("<div style=\"position:absolute;left:0;top:0;width:100%%;height:100%%;background-color:%;clip-path:polygon(", alphaColor(.line.toString(), .lineAlpha))
            for index in outline.count
            {
                if index
                {
                    result += ","
                }

                result += Format.toString("%{f2}%% %{f2}%%", (outline[index].x - low.x) / boxWidth * 100, (outline[index].y - low.y) / boxHeight * 100)
            }

            result += ");\"></div>"
        }

        result += "</div>"
        return result
    }

    private mtd textColorSlot(listLevel: u32, inParagraph: bool)->*String
    {
        if listLevel < .listTextStyles.count
        {
            return ref .listTextStyles[listLevel].color
        }

        if inParagraph and not .paragraphs.isEmpty()
        {
            return ref .paragraphs[.paragraphs.count - 1].color
        }

        return ref .textColor
    }

    mtd inherit(parent: *const SlideShape)
    {
        if not .hasOffset and parent.hasOffset
        {
            .bounds.x  = parent.bounds.x
            .bounds.y  = parent.bounds.y
            .hasOffset = true
        }

        if not .hasExtent and parent.hasExtent
        {
            .bounds.width  = parent.bounds.width
            .bounds.height = parent.bounds.height
            .hasExtent     = true
        }

        .positioned = .hasOffset and .hasExtent
        if .geometryKind.isEmpty() and .customOutline.isEmpty()
        {
            .geometryKind  = parent.geometryKind
            .adjustments   = parent.adjustments
            .customOutline = parent.customOutline
            .round         = parent.round
            .ellipse       = parent.ellipse
            .diamond       = parent.diamond
            .triangle      = parent.triangle
            .chooseOutline()
        }

        if not .fontSize
        {
            // The list style counts before the size of the parent's sample text.
            let listed = parent.listTextStyles.isEmpty() ? 0_u32 : parent.listTextStyles[0].fontSize
            .fontSize = listed ? listed : parent.fontSize
        }

        if not .bodyProperties
        {
            .centered       = parent.centered
            .bottomed       = parent.bottomed
            .textAlign      = parent.textAlign
            .bodyProperties = parent.bodyProperties
        }

        if not .wrapSet and parent.wrapSet
        {
            .noWrap  = parent.noWrap
            .wrapSet = true
        }

        if not .fontScaleSet and parent.fontScaleSet
        {
            .fontScale    = parent.fontScale
            .fontScaleSet = true
        }

        if not .lineSpacingReductionSet and parent.lineSpacingReductionSet
        {
            .lineSpacingReduction    = parent.lineSpacingReduction
            .lineSpacingReductionSet = true
        }

        if not (.insetMask & 1)
        {
            .inset.x = parent.inset.x
        }

        if not (.insetMask & 2)
        {
            .inset.y = parent.inset.y
        }

        if not (.insetMask & 4)
        {
            .inset.z = parent.inset.z
        }

        if not (.insetMask & 8)
        {
            .inset.w = parent.inset.w
        }

        .insetMask |= parent.insetMask
        if .textColor.isEmpty()
        {
            .textColor = parent.textColor
        }

        if not .textBoldSet and parent.textBoldSet
        {
            .textBold    = parent.textBold
            .textBoldSet = true
        }

        if not .textItalicSet and parent.textItalicSet
        {
            .textItalic    = parent.textItalic
            .textItalicSet = true
        }

        if .fontFamily.isEmpty()
        {
            .fontFamily = parent.fontFamily
        }

        if not .textDirection.count
        {
            .textDirection = parent.textDirection
        }

        var paragraphStyles = parent.paragraphStyles
        paragraphStyles.merge(ref .paragraphStyles)
        .paragraphStyles = paragraphStyles
        .listTextStyles.growResize(parent.listTextStyles.count)
        for ref style, level in parent.listTextStyles
        {
            let current = ref .listTextStyles[level]
            if not current.alignment.count
            {
                current.alignment = style.alignment
            }

            if current.color.isEmpty()
            {
                current.color = style.color
            }

            if not current.fontSize
            {
                current.fontSize = style.fontSize
            }

            if not current.weight
            {
                current.weight = style.weight
            }

            if not current.slant.count
            {
                current.slant = style.slant
            }

            if not current.before.set
            {
                current.before = style.before
            }

            if not current.after.set
            {
                current.after = style.after
            }

            if not current.line.set
            {
                current.line = style.line
            }
        }

        if not .hasFill
        {
            .fill         = parent.fill
            .fillAlpha    = parent.fillAlpha
            .fillGradient = parent.fillGradient
            .gradient     = parent.gradient
            .hasFill      = parent.hasFill
        }
    }

    // The size that a paragraph's lines are measured with, in hundredths of a point: its largest run when every
    // run states a size, else the larger of those runs and what its list level gives the others.
    private mtd const paragraphSize(input: *const SlideParagraph, style: *const SlideParagraphStyle)->u32
    {
        if input.fontSize and not input.unsized
        {
            return input.fontSize
        }

        var inherited = input.level < .listTextStyles.count ? .listTextStyles[input.level].fontSize : 0
        if not inherited and style.hasFontSize
        {
            inherited = style.fontSize
        }

        if not inherited or input.level == 0
        {
            inherited = .fontSize
        }

        return Math.max(inherited, input.fontSize)
    }

    private func viewportLength(hundredths, fontScale: u32, pageWidth: f32)->f32
    {
        return cast(f32, hundredths) * cast(f32, fontScale) / 100_000 / 100 * 96 / 72 / pageWidth * 100
    }

    // The size of a paragraph's text, in points.
    private mtd const paragraphPoints(size: u32)->f32
    {
        return Math.clamp(cast(f32, size), 100, 40000) * cast(f32, .fontScale) / 100_000 / 100
    }

    // The line height of a paragraph as a multiple of its text size, or zero when it keeps the slide's own.
    private mtd const lineMultiple(input: *const SlideParagraph, size: u32)->f32
    {
        var line = input.line
        if not line.set and input.level < .listTextStyles.count
        {
            line = .listTextStyles[input.level].line
        }

        if not line.set
        {
            return 0
        }

        var multiple = line.points ? line.value / .paragraphPoints(size) : line.value * SlideLineHeight
        if .lineSpacingReductionSet and not line.points
        {
            multiple *= 1.0 - cast(f32, .lineSpacingReduction) / 100_000
        }

        return multiple > 0.2 and multiple < 20 ? multiple : 0
    }

    // CSS centers the letters in a taller or tighter line, where a slide moves only the space above them. Returns
    // how far the letters of a paragraph move down for that, as a percentage of the slide's width.
    private mtd const lineShift(styles: *const SlideParagraphStyles, index: u64, pageWidth: f32)->f32
    {
        if index >= .paragraphs.count
        {
            return 0
        }

        let input = ref .paragraphs[index]
        var style = deref styles.at(input.level)
        style.merge(ref input.direct)
        let size     = .paragraphSize(input, ref style)
        let multiple = .lineMultiple(input, size)
        return multiple ? (multiple - SlideLineHeight) / 2 * .paragraphPoints(size) * 96 / 72 / pageWidth * 100 : 0
    }

    // The CSS that spaces one paragraph: padding for the space above and below, the line height, and margins that
    // move its letters to where the slide has them.
    private mtd const spacingStyle(styles: *const SlideParagraphStyles, size: u32, index: u64, pageWidth: f32)->String
    {
        var result:    #returntype
        var inherited: SlideParagraphTextStyle
        let input = ref .paragraphs[index]
        if input.level < .listTextStyles.count
        {
            inherited = .listTextStyles[input.level]
        }

        let before = input.before.set ? input.before : inherited.before
        let after  = input.after.set ? input.after : inherited.after
        let points = .paragraphPoints(size)

        func space(value: SlideSpacing, fontPoints, width: f32)->f32
        {
            return (value.points ? value.value : value.value * fontPoints) * 96 / 72 / width * 100
        }

        if before.set and index > 0 and (before.value > 0)
        {
            result += Format.toString("padding-top:%{f4}vw;", space(before, points, pageWidth))
        }

        if after.set and index + 1 < .paragraphs.count and after.value > 0
        {
            result += Format.toString("padding-bottom:%{f4}vw;", space(after, points, pageWidth))
        }

        let multiple = .lineMultiple(input, size)
        if multiple
        {
            result += Format.toString("line-height:%{f4};", multiple)
        }

        // Two paragraphs share the margin between them, so both state it.
        let shift = .lineShift(styles, index, pageWidth)
        let above = shift - (index ? .lineShift(styles, index - 1, pageWidth) : 0.0_f32)
        let below = .lineShift(styles, index + 1, pageWidth) - shift
        if Math.abs(above) > 0.01
        {
            result += Format.toString("margin-top:%{f4}vw;", above)
        }

        if Math.abs(below) > 0.01
        {
            result += Format.toString("margin-bottom:%{f4}vw;", below)
        }

        return result
    }

    // The bullet or number that opens a paragraph. A hanging indent gives it a column of its own, so the text
    // starts at the paragraph's margin.
    private mtd const bulletHtml(label: string, input: *const SlideParagraph, style: *const SlideParagraphStyle, size: u32, pageWidth: f32)->String
    {
        var css: String
        let lead = input.leadSize ? input.leadSize : size
        var own  = lead
        if style.hasBulletSizePercent and style.bulletSizePoints
        {
            own = style.bulletSizePoints
        }
        else if style.hasBulletSizePercent and style.bulletSizePercent
        {
            own = cast(u32, cast(u64, lead) * style.bulletSizePercent / 100_000)
        }

        if style.hasIndent and style.indent < 0
        {
            // The column keeps its width unless the label may be wider.
            let column = cast(f32, -style.indent) / 9525
            let letter = cast(f32, own) * cast(f32, .fontScale) / 100_000 / 100 * 96 / 72
            let count  = cast(f32, Utf8.countRunes(label))
            let fits   = letter * (count > 1 ? count * 0.65 : 1.0) <= column
            css += Format.toString("display:inline-block;text-indent:0;%:%{f4}vw;", fits ? "width" : "min-width", column / pageWidth * 100)
        }

        if own > size
        {
            // A larger bullet does not spread the lines.
            css += Format.toString("line-height:%{f4};", cast(f32, size) / cast(f32, own))
        }

        if own != size
        {
            css += Format.toString("font-size:%{f4}vw;", viewportLength(own, .fontScale, pageWidth))
        }

        if style.hasBulletColor and not style.bulletColor.isEmpty()
        {
            css += Format.toString("color:#%;", style.bulletColor)
        }

        var text: String
        Package.appendHtmlEscaped(ref text, label)
        return css.isEmpty() ? Format.toString("% ", text) : Format.toString("<span style=\"%\">%&nbsp;</span>", css, text)
    }

    // Resolves the face of the text: the one the shape or its master names, else the theme's body face.
    mtd applyFontFamily(theme: *const SlideTheme)
    {
        if .fontFamily.isEmpty() and .placeholder
        {
            .fontFamily = theme.placeholderStyle(.placeholderKind.toString()).family
        }

        if .fontFamily.isEmpty()
        {
            .fontFamily = .isTitle() or .fontReference == "major" ? "+mj-lt" : "+mn-lt"
        }

        .fontFamily = theme.fontFamily(.fontFamily.toString())
    }

    // Applies what the paragraphs inherit from `styles`, the list styles of the shape, its placeholders and the
    // master, and what they state themselves.
    mtd applyParagraphStyles(styles: *const SlideParagraphStyles, pageWidth: f32)
    {
        if .paragraphs.isEmpty() or .html.isEmpty()
        {
            return
        }

        let source         = .html.toString()
        var html:      String
        var numbering: SlideNumbering
        var at             = 0_u64
        var paragraphIndex = 0_u64
        while at < source.count and paragraphIndex < .paragraphs.count
        {
            const Styled = "<p style=\""
            let direct    = Utf8.indexOf(source[at to], Styled)
            let paragraph = Math.min(Utf8.indexOf(source[at to], "<p>"), direct)
            if paragraph == Swag.U64.Max
            {
                break
            }

            let start      = at + paragraph
            let openingEnd = Utf8.indexOf(source[start to], '>'_rune)
            if openingEnd == Swag.U64.Max
            {
                break
            }

            let contentStart = start + openingEnd + 1
            let end = Utf8.indexOf(source[contentStart to], "</p>")
            if end == Swag.U64.Max
            {
                break
            }

            let contentEnd = contentStart + end
            let input      = ref .paragraphs[paragraphIndex]
            let empty      = contentEnd == contentStart or source[contentStart until contentEnd] == "&nbsp;"
            var style      = deref styles.at(input.level)
            style.merge(ref input.direct)
            html += source[at until start]
            var paragraphStyle: String
            var color = input.color.toString()
            if input.level < .listTextStyles.count
            {
                let defaults = ref .listTextStyles[input.level]
                if not color.count
                {
                    color = defaults.color.toString()
                }

                if paragraph != direct and defaults.alignment.count
                {
                    paragraphStyle += Format.toString("text-align:%;", defaults.alignment)
                }

                if input.level > 0 and defaults.weight and (defaults.weight == 700) != .textBold
                {
                    paragraphStyle += Format.toString("font-weight:%;", defaults.weight)
                }

                if input.level > 0 and
                   defaults.slant.count and
                   (defaults.slant == "italic") != .textItalic
                {
                    paragraphStyle += Format.toString("font-style:%;", defaults.slant)
                }
            }

            // Lines take the size of their own text; an empty paragraph keeps the size of its paragraph mark.
            let size = .paragraphSize(input, ref style)
            if size != .fontSize or (empty and input.fontSize)
            {
                paragraphStyle += Format.toString("font-size:%{f4}vw;", viewportLength(size, .fontScale, pageWidth))
            }

            if style.hasMarginLeft and style.marginLeft
            {
                paragraphStyle += Format.toString("margin-left:%{f4}vw;", cast(f32, style.marginLeft) / 9525 / pageWidth * 100)
            }

            if style.hasIndent and style.indent
            {
                paragraphStyle += Format.toString("text-indent:%{f4}vw;", cast(f32, style.indent) / 9525 / pageWidth * 100)
            }

            if not input.tabs.isEmpty()
            {
                paragraphStyle += Format.toString("-swc-tab-stops:%;", input.tabs)
            }

            // Spacing: Impress ignores the space above the first paragraph and below the last, adds the space
            // below one paragraph to the space above the next, and measures a percentage against the font size.
            // The cells of a table are each a body of their own, which the table has already spaced.
            if not .spacedCells
            {
                paragraphStyle += .spacingStyle(styles, size, paragraphIndex, pageWidth)
            }

            if paragraphStyle.isEmpty()
            {
                html += source[start until contentStart]
            }
            else if paragraph == direct
            {
                let directStyle = source[start + Styled.count until contentStart - 2]
                html += Format.toString("<p style=\"%;%\">", directStyle, paragraphStyle)
            }
            else
            {
                html += Format.toString("<p style=\"%\">", paragraphStyle)
            }

            var textStart = contentStart
            if not empty
            {
                var label = input.bullet.label
                if not label.isEmpty()
                {
                    textStart += Math.min(input.bullet.length, contentEnd - contentStart)
                }
                else if not input.direct.hasBulletSetting and not style.numberType.isEmpty()
                {
                    label = autoNumberLabel(style.numberType.toString(), numbering.next(input.level, style.numberType.toString(), style.numberStart))
                }
                else if not input.direct.hasBulletSetting and style.hasBulletSetting
                {
                    label = bulletGlyph(style.bulletFont.toString(), style.bullet.toString())
                }

                if style.numberType.isEmpty()
                {
                    numbering.interrupt(input.level)
                }

                if not label.isEmpty()
                {
                    html += .bulletHtml(label, input, ref style, size, pageWidth)
                }
            }

            let content = source[textStart until contentEnd]
            if color.count and color != .textColor and not empty
            {
                html += Format.toString("<span style=\"color:#%;\">%</span>", color, content)
            }
            else
            {
                html += content
            }

            html += "</p>"
            at   = contentEnd + 4
            paragraphIndex += 1
        }

        html  += source[at to]
        .html = html
    }

    // Supplies the text defaults a placeholder takes from the master's text styles when neither its own
    // list style nor its layout and master placeholders set them.
    mtd applyMasterTextStyle(theme: *const SlideTheme)
        where .listTextStyles keeps theme
        where ends .listTextStyles
    {
        if not .placeholder
        {
            return
        }

        let style = theme.placeholderStyle(.placeholderKind.toString())
        for level in 9 where not style.colors[level].isEmpty()
        {
            let color = theme.styleColor(style, cast(u32, level))
            if color.isEmpty()
            {
                continue
            }

            .listTextStyles.growResize(cast(u64, level) + 1)
            if .listTextStyles[level].color.isEmpty()
            {
                .listTextStyles[level].color = color
            }
        }

        for level in 9
        {
            .listTextStyles.growResize(cast(u64, level) + 1)
            let current = ref .listTextStyles[level]
            if not current.fontSize
            {
                current.fontSize = style.sizes[level]
            }

            if not current.before.set
            {
                current.before = style.before[level]
            }

            if not current.after.set
            {
                current.after = style.after[level]
            }

            if not current.line.set
            {
                current.line = style.line[level]
            }
        }

        // Left is the default direction of a paragraph, so only other alignments need stating.
        if style.align.count and style.align != "left"
        {
            .listTextStyles.growResize(1)
            if not .listTextStyles[0].alignment.count
            {
                .listTextStyles[0].alignment = style.align
            }
        }

        if not .textBoldSet and style.bold
        {
            .textBold = true
        }

        if not .textItalicSet and style.italic
        {
            .textItalic = true
        }

        if .textColor.isEmpty() and not .listTextStyles.isEmpty()
        {
            .textColor = .listTextStyles[0].color
        }
    }

    mtd const isTitle()->bool => .placeholderKind == "title" or .placeholderKind == "ctrTitle"

    // Whether the shape takes the master's body text style: every placeholder but titles and slide furniture.
    mtd const isBody()->bool
    {
        return .placeholder and
               not .isTitle() and
               .placeholderKind != "dt" and
               .placeholderKind != "ftr" and
               .placeholderKind != "sldNum" and
               .placeholderKind != "hdr"
    }

    // The placeholder that this one continues: the one with the same index in a layout, or the one with the same
    // role in a master.
    mtd const placeholderIn(shapes: [..] const SlideShape, inMaster = false)->maybe *const SlideShape
        where result from shapes
    {
        if not .placeholder
        {
            return null
        }

        if inMaster
        {
            for shape in shapes where shape.placeholder and
                                      (shape.placeholderKind == .placeholderKind or
                                       (.isTitle() and shape.isTitle()) or
                                       (.isBody() and shape.isBody()))
            {
                return shape
            }

            return null
        }

        for shape in shapes where shape.placeholder and shape.placeholderIndex == .placeholderIndex
        {
            return shape
        }

        for shape in shapes where shape.placeholder and
                                  ((.isTitle() and shape.isTitle()) or shape.placeholderKind == .placeholderKind)
        {
            return shape
        }

        return null
    }
}
