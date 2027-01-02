#global internal
#global namespace Viewers.Pptx

using Core

// The bullet or number that opens one paragraph of a slide text.
struct SlideBullet
{
    label:  String     // The glyph or number as the slide shows it, without markup.
    length: u64        // How many bytes of the paragraph's markup hold the label and the space after it.
}

// A safe reading projection of one slide or shape, including bounded raster pictures.
// The spacing one paragraph states, waiting for the paragraph count of its body.
private struct SlideTextSpacing
{
    offset:    u64     // Where the attributes of its opening tag go in the markup.
    index:     u64
    size:      u32     // The largest run size, or the paragraph mark's size, in hundredths of a point.
    alignment: string = ""
    before:    SlideSpacing
    after:     SlideSpacing
    line:      SlideSpacing
}

struct SlideText
{
    html:               String
    plainText:          String
    bullets:            Array!{SlideBullet}     // One entry per paragraph.
    omittedImages:      u64
    requiresSimplified: bool
}

// The running numbers of a text body, one sequence per list level.
struct SlideNumbering
{
    types:  [9] String
    starts: [9] u32
    values: [9] u32
}

impl SlideNumbering
{
    // The number of the next item. A repeated start continues the sequence that it opened, as PowerPoint
    // states it on every item.
    mtd next(level: u32, type: string, start: u32)->u32
    {
        let slot      = Math.min(level, 8)
        let continues = .values[slot] != 0 and .types[slot] == type and (not start or start == .starts[slot])
        if continues
        {
            .values[slot] += 1
        }
        else
        {
            .types[slot]  = type
            .starts[slot] = start
            .values[slot] = start ? start : 1
        }

        for deeper in slot + 1 until 9
        {
            .values[deeper] = 0
        }

        return .values[slot]
    }

    // An item without a number ends the sequences of its level and of the levels below it.
    mtd interrupt(level: u32)
    {
        for slot in Math.min(level, 8) until 9
        {
            .values[slot] = 0
        }
    }
}

// The label of an automatic number, or an empty string for a scheme that this viewer does not write.
func autoNumberLabel(type: string, value: u32)->String
{
    var number: String
    if Utf8.startsWith(type, "arabic")
    {
        number = Format.toString("%", value)
    }
    else if Utf8.startsWith(type, "alphaLc") or Utf8.startsWith(type, "alphaUc")
    {
        // Past the end of the alphabet the letter repeats: z, aa, bb.
        let letter = cast(u8, 'A'_u8 + cast(u8, (value - 1) % 26))
        for _ in 0 until Math.min((value - 1) / 26 + 1, 32)
        {
            number += letter
        }
    }
    else if (Utf8.startsWith(type, "romanLc") or Utf8.startsWith(type, "romanUc")) and value < 4000
    {
        const Values: [?] u32 = [1000, 900, 500, 400, 100, 90, 50, 40, 10, 9, 5, 4, 1]
        const Names = ["M", "CM", "D", "CD", "C", "XC", "L", "XL", "X", "IX", "V", "IV", "I"]
        var rest = value
        for amount, index in Values
        {
            while rest >= amount
            {
                number += Names[index]
                rest   -= amount
            }
        }
    }
    else
    {
        return number
    }

    if Utf8.startsWith(type, "alphaLc") or Utf8.startsWith(type, "romanLc")
    {
        number.makeLower()
    }

    if Utf8.endsWith(type, "ParenBoth") or type == "arabicParen"
    {
        return Format.toString("(%)", number)
    }

    if Utf8.endsWith(type, "ParenR")
    {
        return Format.toString("%)", number)
    }

    return Utf8.endsWith(type, "Period") ? Format.toString("%.", number) : number
}

// The character that a bullet font draws for an authored bullet. Symbol fonts give letters another shape.
func bulletGlyph(font, authored: string)->String
{
    let wingdings = font == "Wingdings"
    var result    = String.from(authored)
    if (not wingdings and font != "Symbol") or not authored.count
    {
        return result
    }

    let code  = cast(u32, Utf8.decodeRune(authored).c)
    let glyph = Rtf.symbolRune(code >= 0xF000 and code < 0xF100 ? code - 0xF000 : code, wingdings)
    if glyph
    {
        // The arrowheads and shadowed boxes of Wingdings are rare in text faces, so common marks stand for them.
        result.clear()
        switch cast(u32, glyph)
        {
        case 0x27A2, 0x27A4: result.append(cast(rune, 0x25BA))
        case 0x274F, 0x2750, 0x2751, 0x2752: result.append(cast(rune, 0x25A1))
        default: result.append(glyph)
        }
    }

    return result
}

private struct RunStyle
{
    bold:            bool
    plain:           bool     // An explicit `b="0"`, which overrides bold inherited from the shape.
    italic:          bool
    upright:         bool     // An explicit `i="0"`.
    underline:       bool
    plainLine:       bool     // An explicit `u="none"`, which keeps a link plain.
    underlineStyle:  string = ""
    approximateLine: bool     // The underline is drawn with a plainer line than the authored one.
    strike:          bool
    superscript:     bool
    subscript:       bool
    allCaps:         bool
    smallCaps:       bool
    link:            bool
    ownLinkColor:    bool     // The run keeps its own color although it is a link.
    size:            u32
    spacing:         f32     // Extra space between letters in points.
    color:           String
    highlight:       String
    family:          String
}

private impl RunStyle
{
    // The CSS of the canvas; the text view removes it.
    mtd const css(pageWidth, fontScale: f32, theme: *const SlideTheme)->String
    {
        var result: #returntype
        if .size
        {
            let pixels = cast(f32, Math.clamp(.size, 100_u32, 40000)) * fontScale / 100 * 96 / 72
            result += Format.toString("font-size:%{f4}vw;", pixels / pageWidth * 100)
        }

        let linkColor = .link and not .ownLinkColor ? theme.color("hlink") : String{}
        let color     = Package.isRgbHex(linkColor) ? linkColor.toString() : .color.toString()
        if color.count
        {
            result += Format.toString("color:#%;", color)
        }

        if not .highlight.isEmpty()
        {
            result += Format.toString("background-color:#%;", .highlight)
        }

        if not .family.isEmpty()
        {
            result += Format.toString("font-family:'%';", .family)
        }

        if .plain
        {
            result += "font-weight:400;"
        }

        if .upright
        {
            result += "font-style:normal;"
        }

        if .spacing != 0
        {
            result += Format.toString("letter-spacing:%{f4}vw;", .spacing * fontScale * 96 / 72 / pageWidth * 100)
        }

        if .allCaps
        {
            result += "text-transform:uppercase;"
        }

        return result
    }

    // Draws the lowercase letters of escaped text as smaller capitals.
    func smallCapitals(text: string)->String
    {
        var result: #returntype
        var at = 0_u64
        while at < text.count
        {
            // Markup and character references pass through.
            var end   = at
            let first = text[at]
            if first == '<'_u8 or first == '&'_u8
            {
                let close = Utf8.indexOf(text[at to], first == '<'_u8 ? '>'_rune : ';'_rune)
                end    = close == Swag.U64.Max ? text.count : at + close + 1
                result += text[at until end]
                at     = end
                continue
            }

            func lowered(value: u8)->bool => value >= 0x80 or (value >= 'a'_u8 and value <= 'z'_u8)
            let small = lowered(first)
            while end < text.count and
                  text[end] != '<'_u8 and
                  text[end] != '&'_u8 and
                  lowered(text[end]) == small
            {
                end += 1
            }

            result += small ? "<span style=\"font-size:80%;text-transform:uppercase;\">" : ""
            result += text[at until end]
            result += small ? "</span>" : ""
            at     = end
        }

        return result
    }

    mtd append(paragraph, run: *String, pageWidth, fontScale: f32, theme: *const SlideTheme, readerStyle: bool)
    {
        let style      = readerStyle ? String{} : .css(pageWidth, fontScale, theme)
        let underlined = .underline or (.link and not .plainLine)
        let underline  = readerStyle ? "" : .underlineStyle
        if not style.isEmpty()
        {
            deref paragraph += Format.toString("<span style=\"%\">", style)
        }

        deref paragraph += .bold ? "<b>" : ""
        deref paragraph += .italic ? "<i>" : ""
        if underlined
        {
            deref paragraph += underline.count ? Format.toString("<u style=\"text-decoration-style:%\">", underline) : String.from("<u>")
        }

        deref paragraph += .strike ? "<s>" : ""
        deref paragraph += .superscript ? "<sup>" : .subscript ? "<sub>" : ""
        if .smallCaps and not readerStyle
        {
            deref paragraph += smallCapitals(run.toString())
        }
        else
        {
            deref paragraph += deref run
        }

        deref paragraph += .superscript ? "</sup>" : .subscript ? "</sub>" : ""
        deref paragraph += .strike ? "</s>" : ""
        deref paragraph += underlined ? "</u>" : ""
        deref paragraph += .italic ? "</i>" : ""
        deref paragraph += .bold ? "</b>" : ""
        deref paragraph += style.isEmpty() ? "" : "</span>"
        (deref run).clear()
    }

    mtd readAttributes(token: *const Package.Token)
    {
        func enabled(value: maybe string)->bool => value == "1" or value == "true" or value == "on"
        .bold    = enabled(token.attribute("b"))
        .plain   = token.attribute("b") != null and not .bold
        .italic  = enabled(token.attribute("i"))
        .upright = token.attribute("i") != null and not .italic
        .strike  = token.attribute("strike") != null and token.attribute("strike") != "noStrike"
        .size    = catch StrConv.toU32(token.attribute("sz") orelse "") orelse 0
        if let underline = token.attribute("u")
        {
            .underline = underline != "none"
            .plainLine = not .underline
            switch underline
            {
            case "dotted", "dottedHeavy":         .underlineStyle = "dotted"
            case "none", "sng", "heavy", "words": break
            default: .approximateLine = true
            }
        }

        let raised = catch StrConv.toS64(token.attribute("baseline") orelse "") orelse 0
        .superscript = raised > 0
        .subscript   = raised < 0
        .allCaps     = token.attribute("cap") == "all"
        .smallCaps   = token.attribute("cap") == "small"
        let tracking = catch StrConv.toS64(token.attribute("spc") orelse "") orelse 0
        .spacing = cast(f32, Math.clamp(tracking, -400_000_s64, 400_000)) / 100
    }
}

impl SlideText
{
    // Reads the paragraphs of one shape, table cell or notes body. `fontScale` is the shape's autofit scale.
    // With `spaced`, the markup also carries the spacing each paragraph states: no space above the first one or
    // below the last, and percentages of the text size.
    func parse(source: string, images: *Package.ImageCatalog, theme: *const SlideTheme, pageWidth: f32, readerStyle = false, fontScale = 1.0_f32, spaced = false)->SlideText fail
    {
        func readPictureExtent(token: *const Package.Token, width, height: *u32)
        {
            let cx = catch StrConv.toU64(token.attribute("cx") orelse "")
            {
                return
            }
            let cy = catch StrConv.toU64(token.attribute("cy") orelse "")
            {
                return
            }
            if cx >= 9525 and cy >= 9525 and cx <= 39_014_400 and cy <= 39_014_400
            {
                deref width  = cast(u32, (cx + 4762) / 9525)
                deref height = cast(u32, (cy + 4762) / 9525)
            }
        }

        var result:             #returntype
        var scan                       = Package.Scanner.create(source)
        var token:              Package.Token
        var inText                     = false
        var inParagraph                = false
        var inParagraphProperties      = false
        var numbering:          SlideNumbering
        var level                      = 0_u32
        var bullet:             String     // The authored bullet, which waits for the paragraph's first content.
        var bulletFont:         String
        var bulletColor:        String
        var inBulletColor              = false
        var numberType:         String
        var numberStart                = 0_u32
        var opened                     = false     // The paragraph has content.
        var inRun                      = false
        var runStyle:           RunStyle
        var inRunProperties            = false
        var inRunLine                  = false     // The outline of the letters has its own fill.
        var inRunEffects               = false
        var fillStart                  = Swag.U64.Max
        var highlightStart             = Swag.U64.Max
        var alignment:          string = ""
        var paragraph:          String
        var run:                String
        var inPicture                  = false
        var pictureId:          String
        var pictureDescription: String
        var pictureWidth:       u32
        var pictureHeight:      u32
        var spacings:           Array!{SlideTextSpacing}
        var spacing:            SlideTextSpacing
        var spacingTarget               = 0_u32     // 1 for `spcBef`, 2 for `spcAft` and 3 for `lnSpc`.
        while scan.next(ref token)
        {
            // An empty paragraph shows neither its bullet nor its number.
            let content = inParagraph and
                          not opened and
                          ((token.kind == .Start and token.isElement("br")) or (token.kind == .Text and inText and token.text.count))
            if content
            {
                opened = true
                var entry: SlideBullet
                if not numberType.isEmpty()
                {
                    entry.label = autoNumberLabel(numberType, numbering.next(level, numberType, numberStart))
                    if entry.label.isEmpty()
                    {
                        result.requiresSimplified = true
                        entry.label = "•"
                    }
                }
                else
                {
                    numbering.interrupt(level)
                    entry.label = bulletGlyph(bulletFont, bullet)
                }

                if not entry.label.isEmpty()
                {
                    result.plainText += entry.label
                    result.plainText += " "
                    if not bulletColor.isEmpty()
                    {
                        paragraph += Format.toString("<span style=\"color:#%;\">", bulletColor)
                    }

                    Package.appendHtmlEscaped(ref paragraph, entry.label)
                    paragraph    += bulletColor.isEmpty() ? " " : "</span> "
                    entry.length = paragraph.count
                    result.bullets[result.bullets.count - 1] = entry
                }
            }

            if token.kind == .Start
            {
                if token.isElement("p")
                {
                    inParagraph = true
                    paragraph.clear()
                    alignment   = ""
                    level       = 0
                    numberStart = 0
                    opened      = false
                    spacing     = {}
                    bullet.clear()
                    numberType.clear()
                    bulletFont.clear()
                    bulletColor.clear()
                    result.bullets.add({})
                }
                else if inParagraph and token.isElement("pPr")
                {
                    inParagraphProperties = not token.empty
                    alignment = drawingParagraphAlignment(token.attribute("algn") orelse "")
                    level     = catch StrConv.toU32(token.attribute("lvl") orelse "") orelse 0
                }
                else if inParagraphProperties and (token.isElement("spcBef") or token.isElement("spcAft") or token.isElement("lnSpc"))
                {
                    spacingTarget = token.empty ? 0 : (token.isElement("spcBef") ? 1 : (token.isElement("spcAft") ? 2 : 3))
                }
                else if spacingTarget and (token.isElement("spcPct") or token.isElement("spcPts"))
                {
                    let value = drawingSpacing(ref token)
                    switch spacingTarget
                    {
                    case 1:  spacing.before = value
                    case 2:  spacing.after = value
                    default: spacing.line = value
                    }
                }
                else if inParagraph and token.isElement("endParaRPr")
                {
                    if not spacing.size
                    {
                        spacing.size = catch StrConv.toU32(token.attribute("sz") orelse "") orelse 0
                    }
                }
                else if inParagraphProperties and token.isElement("buFont")
                {
                    bulletFont = String.from(token.attribute("typeface") orelse "")
                }
                else if inParagraphProperties and token.isElement("buClr")
                {
                    inBulletColor = not token.empty
                }
                else if inBulletColor and SlideTheme.isColorElement(ref token)
                {
                    bulletColor = theme.colorElement(ref token)
                }
                else if inParagraphProperties and token.isElement("buChar")
                {
                    let value = token.attribute("char") orelse "•"
                    if value.count > 0 and value.count <= 8
                    {
                        bullet = value
                    }
                }
                else if inParagraphProperties and token.isElement("buAutoNum")
                {
                    numberType  = String.from(token.attribute("type") orelse "arabicPeriod")
                    numberStart = catch StrConv.toU32(token.attribute("startAt") orelse "") orelse 0
                    if numberStart > 1_000_000
                    {
                        numberStart = 0
                    }
                }
                else if inParagraphProperties and token.isElement("buBlip")
                {
                    // A picture bullet shows as the plain one.
                    bullet = "•"
                    result.requiresSimplified = true
                }
                else if inParagraph and (token.isElement("r") or token.isElement("fld"))
                {
                    inRun = true
                    run.clear()
                    runStyle = {}
                }
                else if inRun and token.isElement("rPr")
                {
                    runStyle.readAttributes(ref token)
                    spacing.size = Math.max(spacing.size, catch StrConv.toU32(token.attribute("sz") orelse "") orelse 0)
                    result.requiresSimplified = result.requiresSimplified or runStyle.approximateLine
                    inRunProperties = not token.empty
                }
                else if inRunProperties and token.isElement("ln")
                {
                    inRunLine = not token.empty
                }
                else if inRunProperties and token.isElement("effectLst")
                {
                    inRunEffects = not token.empty
                }
                else if inRunEffects or
                        (inRunLine and
                         (token.isElement("solidFill") or
                          token.isElement("gradFill") or
                          token.isElement("pattFill")))
                {
                    // Outlined letters, shadows and glows are not drawn.
                    result.requiresSimplified = true
                }
                else if inRunProperties and
                        not inRunLine and
                        (token.isElement("solidFill") or
                         token.isElement("gradFill") or
                         token.isElement("pattFill"))
                {
                    fillStart = token.empty ? Swag.U64.Max : scan.offset
                    if not token.isElement("solidFill")
                    {
                        // One color stands for the gradient or the pattern.
                        result.requiresSimplified = true
                    }
                }
                else if inRunProperties and token.isElement("highlight") and not token.empty
                {
                    highlightStart = scan.offset
                }
                else if inRunProperties and token.isElement("hlinkClick")
                {
                    let id     = token.attribute("r:id") orelse ""
                    let action = token.attribute("action") orelse ""
                    runStyle.link = id.count != 0 or action.count != 0
                }
                else if runStyle.link and token.isElement("hlinkClr")
                {
                    runStyle.ownLinkColor = token.attribute("val") == "tx"
                }
                else if inRunProperties and (token.isElement("latin") or token.isElement("cs"))
                {
                    let family = theme.fontFamily(token.attribute("typeface") orelse "")
                    if token.isElement("latin") or runStyle.family.isEmpty()
                    {
                        runStyle.family = family
                    }
                }
                else if token.isElement("t")
                {
                    inText = true
                }
                else if token.isElement("br")
                {
                    result.plainText += '\n'_u8
                    if inRun
                    {
                        run += "<br>"
                    }
                    else
                    {
                        paragraph += "<br>"
                    }
                }
                else if token.isElement("pic")
                {
                    inPicture = true
                    pictureId.clear()
                    pictureDescription.clear()
                    pictureWidth  = 0
                    pictureHeight = 0
                }
                else if inPicture and token.isElement("blip")
                {
                    if let id = token.attribute("r:embed") orelse token.attribute("embed")
                    {
                        pictureId = String.from(id)
                    }
                }
                else if inPicture and token.isElement("cNvPr")
                {
                    pictureDescription = token.attribute("descr") orelse token.attribute("title") orelse token.attribute("name") orelse ""
                }
                else if inPicture and token.isElement("ext") and not pictureWidth
                {
                    readPictureExtent(ref token, ref pictureWidth, ref pictureHeight)
                }

                if token.empty and token.isElement("pic")
                {
                    inPicture   = false
                    result.omittedImages += 1
                    result.html += "<p>"
                    Package.appendHtmlEscaped(ref result.html, texts().ui_ImageOmitted)
                    result.html += "</p>"
                }

                if token.empty and token.isElement("t")
                {
                    inText = false
                }

                if token.empty and token.isElement("p")
                {
                    result.html += "<p>&nbsp;</p>"
                    inParagraph = false
                }

                if token.empty and (token.isElement("r") or token.isElement("fld"))
                {
                    inRun = false
                }
            }
            else if token.kind == .End
            {
                if token.isElement("p")
                {
                    result.plainText += '\n'_u8
                    if inRun
                    {
                        runStyle.append(ref paragraph, ref run, pageWidth, fontScale, theme, readerStyle)
                    }

                    result.html += "<p"
                    if spaced and (spacing.before.set or spacing.after.set or spacing.line.set)
                    {
                        spacing.offset    = result.html.count
                        spacing.index     = result.bullets.count - 1
                        spacing.alignment = alignment
                        spacings.add(spacing)
                    }
                    else if alignment.count
                    {
                        result.html += " style=\"text-align:"
                        result.html += alignment
                        result.html += "\""
                    }

                    result.html += ">"
                    result.html += paragraph.isEmpty() ? "&nbsp;" : paragraph
                    result.html += "</p>"
                    inParagraph = false
                    inRun       = false
                }
                else if token.isElement("pPr")
                {
                    inParagraphProperties = false
                }
                else if token.isElement("spcBef") or token.isElement("spcAft") or token.isElement("lnSpc")
                {
                    spacingTarget = 0
                }
                else if token.isElement("r") or token.isElement("fld")
                {
                    if not run.isEmpty()
                    {
                        runStyle.append(ref paragraph, ref run, pageWidth, fontScale, theme, readerStyle)
                    }

                    inRun = false
                }
                else if token.isElement("rPr")
                {
                    inRunProperties = false
                    inRunLine       = false
                    inRunEffects    = false
                    fillStart       = Swag.U64.Max
                    highlightStart  = Swag.U64.Max
                }
                else if token.isElement("ln")
                {
                    inRunLine = false
                }
                else if token.isElement("effectLst")
                {
                    inRunEffects = false
                }
                else if fillStart != Swag.U64.Max and
                        (token.isElement("solidFill") or
                         token.isElement("gradFill") or
                         token.isElement("pattFill"))
                {
                    let color = theme.paintColor(source[fillStart until scan.offset])
                    if not color.isEmpty()
                    {
                        runStyle.color = color
                    }

                    fillStart = Swag.U64.Max
                }
                else if highlightStart != Swag.U64.Max and token.isElement("highlight")
                {
                    runStyle.highlight = theme.paintColor(source[highlightStart until scan.offset])
                    highlightStart     = Swag.U64.Max
                }
                else if token.isElement("buClr")
                {
                    inBulletColor = false
                }
                else if token.isElement("t")
                {
                    inText = false
                }
                else if token.isElement("pic")
                {
                    inPicture   = false
                    result.html += "<p>"
                    let image = images.html(pictureId, pictureWidth, pictureHeight, pictureDescription)
                    if image.isEmpty()
                    {
                        result.omittedImages += 1
                        Package.appendHtmlEscaped(ref result.html, texts().ui_ImageOmitted)
                        if not pictureDescription.isEmpty()
                        {
                            result.html += ": "
                            Package.appendHtmlEscaped(ref result.html, pictureDescription)
                        }
                    }
                    else
                    {
                        result.html += image
                    }

                    result.html += "</p>"
                }
            }
            else if inText
            {
                result.plainText += token.text
                if inRun
                {
                    Package.appendHtmlEscaped(ref run, token.text)
                }
                else
                {
                    Package.appendHtmlEscaped(ref paragraph, token.text)
                }
            }

            if result.html.count + paragraph.count + run.count > 32 * 1024 * 1024
            {
                fail Errors.OverflowError{texts().err_TooLarge}
            }
        }

        if scan.damaged
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        if not spacings.isEmpty()
        {
            var html: String
            var copied = 0_u64
            for ref entry in spacings
            {
                // A paragraph that states no size has the 18 points of the default text style.
                let points = cast(f32, Math.clamp(entry.size ? entry.size : 1800_u32, 100_u32, 40000)) / 100
                var css: String
                if entry.alignment.count
                {
                    css += Format.toString("text-align:%;", entry.alignment)
                }

                if entry.before.set and entry.index and entry.before.value > 0
                {
                    let length = entry.before.points ? entry.before.value : entry.before.value * points
                    css += Format.toString("padding-top:%{f4}vw;", length * 96 / 72 / pageWidth * 100)
                }

                if entry.after.set and entry.index + 1 < result.bullets.count and entry.after.value > 0
                {
                    let length = entry.after.points ? entry.after.value : entry.after.value * points
                    css += Format.toString("padding-bottom:%{f4}vw;", length * 96 / 72 / pageWidth * 100)
                }

                if entry.line.set
                {
                    let multiple = entry.line.points ? entry.line.value / points : entry.line.value * SlideLineHeight
                    if multiple > 0.2 and multiple < 20
                    {
                        css += Format.toString("line-height:%{f4};", multiple)
                    }
                }

                html += result.html.toString()[copied until entry.offset]
                if not css.isEmpty()
                {
                    html += Format.toString(" style=\"%\"", css)
                }

                copied = entry.offset
            }

            html += result.html.toString()[copied until result.html.count]
            result.html = #move html
        }

        return result
    }
}
