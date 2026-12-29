#global internal
#global namespace Viewers.Docx

using Core, Pixel

enum FormatSwitch
{
    Inherit
    Off
    On
}

// Where `w:vertAlign` puts the text of a run.
enum RunScript
{
    Inherit
    Baseline
    Superscript
    Subscript
}

// Explicit states distinguish an inherited value from a direct-format reset.
struct RunFormat
{
    bold:           FormatSwitch
    italic:         FormatSwitch
    underline:      FormatSwitch
    underlineStyle: String
    strike:         FormatSwitch
    hidden:         FormatSwitch
    size:           u32     // Half-points.
    spacing:        s32     // Twips between Word glyphs.
    spacingSet:     bool
    width:          u32     // Word glyph width percentage.
    widthSet:       bool
    family:         String
    color:          String
    highlight:      String
    shade:          String           // `w:shd`: the fill behind the text, which a highlight covers.
    caps:           FormatSwitch     // `w:caps`
    smallCaps:      FormatSwitch     // `w:smallCaps`
    script:         RunScript        // `w:vertAlign`
    raise:          s32              // `w:position`, in half-points above the baseline.
    raiseSet:       bool
    csFamily:       String           // The complex-script face (`w:cs`, `w:csTheme`), for runs of Arabic, Hebrew and the like.
    csTheme:        String           // `major` or `minor` while the theme has not given the face yet.
    csSize:         u32              // `w:szCs`, in half-points.
    csBold:         FormatSwitch     // `w:bCs`
    csItalic:       FormatSwitch     // `w:iCs`
    rtl:            FormatSwitch     // `w:rtl`: the run is right to left and takes its complex-script formatting.
    complexScript:  FormatSwitch     // `w:cs`: the run takes its complex-script formatting.
    bidiLang:       String           // `w:lang w:bidi`, which picks the theme's face for the script.
    limited:        bool
}

// A character of a script that Word formats with the complex-script properties of a run: Hebrew, Arabic, Syriac, Thaana and
// their presentation forms.
func isComplexScript(c: rune)->bool
{
    return (c >= 0x0590 and c <= 0x08FF) or (c >= 0xFB1D and c <= 0xFDFF) or (c >= 0xFE70 and c <= 0xFEFF)
}

// Whether UTF-8 text has a byte that starts the encoding of a complex-script character, or of a neighbour of one.
private func mayHoldComplexScript(text: string)->bool
{
    for byte in text where byte >= 0xD6 and (byte <= 0xE0 or byte == 0xEF)
    {
        return true
    }

    return false
}

// The script tag of a theme `a:font` entry that a language of `w:lang w:bidi` is written in.
func themeScriptOf(language: string)->string
{
    var primary = language
    for byte, index in language where byte == '-'_u8
    {
        primary = language[0 until index]
        break
    }

    switch primary
    {
    case "ar", "fa", "ur", "ps", "sd", "ug", "ku", "ckb": return "Arab"
    case "he", "yi": return "Hebr"
    case "syr":      return "Syrc"
    case "dv":       return "Thaa"
    }

    return ""
}

// Whether a font name is plain enough to put in a style declaration.
func safeFontName(name: string)->bool
{
    if name.count > 256
    {
        return false
    }

    for byte in name where byte < 128 and
                           not Latin1.isLetterOrDigit(byte) and
                           byte != ' '_u8 and
                           byte != '-'_u8 and
                           byte != '.'_u8
    {
        return false
    }

    return true
}

// Writes escaped content with its lowercase letters as smaller capitals. Markup and character references are kept.
private func appendSmallCaps(output: *String, content: string)
{
    const Open = "<span style=\"font-size:0.8em;text-transform:uppercase;\">"
    var small = false
    var at    = 0_u64
    while at < content.count
    {
        let byte = content[at]
        var eat  = 1_u64
        var low  = byte >= 'a'_u8 and byte <= 'z'_u8
        if byte == '<'_u8 or byte == '&'_u8
        {
            let close = byte == '<'_u8 ? '>'_u8 : ';'_u8
            while at + eat < content.count and content[at + eat - 1] != close
            {
                eat += 1
            }
        }
        else if byte >= 128
        {
            let {c, eat: length} = Utf8.decodeRune(content[at to])
            eat = Math.max(length, 1)
            low = Unicode.isLower(c)
        }

        if low != small
        {
            deref output += low ? Open : "</span>"
            small        = low
        }

        deref output += content[at until at + eat]
        at += eat
    }

    if small
    {
        deref output += "</span>"
    }
}

impl RunFormat
{
    mtd overlay(other: *const RunFormat)
    {
        if other.bold != .Inherit
        {
            .bold = other.bold
        }

        if other.italic != .Inherit
        {
            .italic = other.italic
        }

        if other.strike != .Inherit
        {
            .strike = other.strike
        }

        if other.hidden != .Inherit
        {
            .hidden = other.hidden
        }

        if other.caps != .Inherit
        {
            .caps = other.caps
        }

        if other.smallCaps != .Inherit
        {
            .smallCaps = other.smallCaps
        }

        if other.csBold != .Inherit
        {
            .csBold = other.csBold
        }

        if other.csItalic != .Inherit
        {
            .csItalic = other.csItalic
        }

        if other.rtl != .Inherit
        {
            .rtl = other.rtl
        }

        if other.complexScript != .Inherit
        {
            .complexScript = other.complexScript
        }

        .copyDisplay(other)
    }

    // Character toggles compose in styles; direct formatting sets their state.
    mtd applyStyle(other: *const RunFormat)
    {
        if other.bold == .On
        {
            .bold = .bold == .On ? .Off : .On
        }

        if other.italic == .On
        {
            .italic = .italic == .On ? .Off : .On
        }

        if other.strike == .On
        {
            .strike = .strike == .On ? .Off : .On
        }

        if other.hidden == .On
        {
            .hidden = .hidden == .On ? .Off : .On
        }

        if other.caps == .On
        {
            .caps = .caps == .On ? .Off : .On
        }

        if other.smallCaps == .On
        {
            .smallCaps = .smallCaps == .On ? .Off : .On
        }

        if other.csBold == .On
        {
            .csBold = .csBold == .On ? .Off : .On
        }

        if other.csItalic == .On
        {
            .csItalic = .csItalic == .On ? .Off : .On
        }

        if other.rtl != .Inherit
        {
            .rtl = other.rtl
        }

        if other.complexScript != .Inherit
        {
            .complexScript = other.complexScript
        }

        .copyDisplay(other)
    }

    private mtd copyDisplay(other: *const RunFormat)
    {
        if other.underline != .Inherit
        {
            .underline      = other.underline
            .underlineStyle = other.underlineStyle
        }

        if other.size
        {
            .size = other.size
        }

        if other.spacingSet
        {
            .spacing    = other.spacing
            .spacingSet = true
        }

        if other.widthSet
        {
            .width    = other.width
            .widthSet = true
        }

        if not other.family.isEmpty()
        {
            .family = other.family
        }

        if not other.color.isEmpty()
        {
            .color = other.color
        }

        if not other.highlight.isEmpty()
        {
            .highlight = other.highlight
        }

        if not other.shade.isEmpty()
        {
            .shade = other.shade
        }

        if other.script != .Inherit
        {
            .script = other.script
        }

        if other.raiseSet
        {
            .raise    = other.raise
            .raiseSet = true
        }

        if other.csSize
        {
            .csSize = other.csSize
        }

        if not other.csFamily.isEmpty()
        {
            .csFamily = other.csFamily
            .csTheme.clear()
        }
        else if not other.csTheme.isEmpty()
        {
            .csTheme = other.csTheme
            .csFamily.clear()
        }

        if not other.bidiLang.isEmpty()
        {
            .bidiLang = other.bidiLang
        }

        .limited = .limited or other.limited
    }

    mtd read(token: *const Package.Token, theme: *const Package.OfficeTheme)
    {
        let value   = token.attribute("val") orelse ""
        let enabled = value != "0" and value != "false" and value != "off"
        if token.isElement("b")
        {
            .bold = enabled ? .On : .Off
        }
        else if token.isElement("i")
        {
            .italic = enabled ? .On : .Off
        }
        else if token.isElement("strike")
        {
            .strike = enabled ? .On : .Off
        }
        else if token.isElement("dstrike")
        {
            // Two lines are drawn as one.
            .strike  = enabled ? .On : .Off
            .limited = .limited or enabled
        }
        else if token.isElement("caps")
        {
            .caps = enabled ? .On : .Off
        }
        else if token.isElement("smallCaps")
        {
            .smallCaps = enabled ? .On : .Off
        }
        else if token.isElement("vertAlign")
        {
            switch value
            {
            case "superscript": .script = .Superscript
            case "subscript":   .script = .Subscript
            default: .script = .Baseline
            }
        }
        else if token.isElement("position")
        {
            let raise = catch StrConv.toS32(value) orelse Swag.S32.Max
            if raise >= -3168 and raise <= 3168
            {
                .raise    = raise
                .raiseSet = true

                // One distance above or below the baseline stands for all.
                .limited = .limited or raise != 0
            }
            else
            {
                .limited = true
            }
        }
        else if token.isElement("shd")
        {
            let {color, limited} = readTableFill(token)
            .shade   = color.isEmpty() ? String.from("none") : color
            .limited = .limited or limited
        }
        else if token.isElement("vanish")
        {
            .hidden = enabled ? .On : .Off
        }
        else if token.isElement("u")
        {
            .underline = enabled and value != "none" ? .On : .Off
            if .underline == .On
            {
                switch value
                {
                case "", "single":
                    .underlineStyle = "single"

                case "double":
                    .underlineStyle = "double"

                case "dotted":
                    .underlineStyle = "dotted"

                case "dash", "dashLong":
                    .underlineStyle = "dashed"

                case "dotDash", "dotDotDash":
                    .underlineStyle = "dotted"

                case "wave":
                    .underlineStyle = "wavy"

                default:
                    .underlineStyle = "single"
                    .limited        = true
                }
            }
        }
        else if token.isElement("bCs")
        {
            .csBold = enabled ? .On : .Off
        }
        else if token.isElement("iCs")
        {
            .csItalic = enabled ? .On : .Off
        }
        else if token.isElement("rtl")
        {
            .rtl = enabled ? .On : .Off
        }
        else if token.isElement("cs")
        {
            .complexScript = enabled ? .On : .Off
        }
        else if token.isElement("lang")
        {
            let language = token.attribute("bidi") orelse ""
            if language.count <= 16
            {
                .bidiLang = language
            }
        }
        else if token.isElement("szCs")
        {
            let size = catch StrConv.toU32(value) orelse 0
            if size >= 1 and size <= 800
            {
                .csSize = size
            }
            else
            {
                .limited = true
            }
        }
        else if token.isElement("sz")
        {
            let size = catch StrConv.toU32(value) orelse 0
            if size >= 1 and size <= 800
            {
                .size = size
            }
            else
            {
                .limited = true
            }
        }
        else if token.isElement("spacing")
        {
            let spacing = catch StrConv.toS32(value) orelse -1
            if spacing >= -31680 and spacing <= 31680
            {
                .spacing    = spacing
                .spacingSet = true
            }
            else
            {
                .limited = true
            }
        }
        else if token.isElement("w")
        {
            let width = catch StrConv.toU32(value) orelse 0
            if width >= 50 and width <= 200
            {
                .width    = width
                .widthSet = true
            }
            else
            {
                .limited = true
            }
        }
        else if token.isElement("rFonts")
        {
            let named  = token.attribute("ascii") orelse token.attribute("hAnsi")
            let themed = token.attribute("asciiTheme") orelse token.attribute("hAnsiTheme") orelse ""
            let name   = named orelse (Utf8.startsWith(themed, "major") ? theme.majorFont.toString() : Utf8.startsWith(themed, "minor") ? theme.minorFont.toString() : "")
            if safeFontName(name)
            {
                .family = name
            }
            else
            {
                .limited = true
            }

            // The complex-script slot: an explicit face, else the theme's slot, which `resolveComplex` completes.
            let complex      = token.attribute("cs") orelse ""
            let complexTheme = token.attribute("cstheme") orelse token.attribute("csTheme") orelse ""
            if complex.count
            {
                if safeFontName(complex)
                {
                    .csFamily = complex
                    .csTheme.clear()
                }
                else
                {
                    .limited = true
                }
            }
            else if complexTheme.count
            {
                let major = Utf8.startsWith(complexTheme, "major")
                let face  = major ? theme.majorCs.toString() : theme.minorCs.toString()
                if face.count and safeFontName(face)
                {
                    .csFamily = face
                    .csTheme.clear()
                }
                else
                {
                    .csFamily.clear()
                    .csTheme = major ? "major" : "minor"
                }
            }
        }
        else if token.isElement("color")
        {
            let name   = token.attribute("themeColor") orelse ""
            var scheme = name
            if name == "text1" or name == "dark1"
            {
                scheme = "dk1"
            }
            else if name == "text2" or name == "dark2"
            {
                scheme = "dk2"
            }
            else if name == "background1" or name == "light1"
            {
                scheme = "lt1"
            }
            else if name == "background2" or name == "light2"
            {
                scheme = "lt2"
            }
            else if name == "hyperlink"
            {
                scheme = "hlink"
            }
            else if name == "followedHyperlink"
            {
                scheme = "folHlink"
            }

            var color  = theme.defined ? theme.color(scheme) : String{}
            let themed = not color.isEmpty()
            if color.isEmpty()
            {
                color = value
            }

            if color == "auto"
            {
                .color = "auto"
                return
            }

            if not Package.isRgbHex(color)
            {
                .limited = true
                return
            }

            let tint  = token.attribute("themeTint")
            let shade = token.attribute("themeShade")
            if themed and (tint or shade)
            {
                func modifier(value: maybe string)->struct {valid: bool, value: u32}
                {
                    var result: #returntype = {valid: true, value: 255}
                    if not value
                    {
                        return result
                    }

                    if value.count != 2 or
                       not Latin1.isHexDigit(value[0]) or
                       not Latin1.isHexDigit(value[1])
                    {
                        result.valid = false
                        return result
                    }

                    let number = catch StrConv.toU32(Format.toString("0x%", value)) { result.valid = false
                        return result }
                    result.value = number
                    return result
                }

                let tintValue  = modifier(tint)
                let shadeValue = modifier(shade)
                if not tintValue.valid or not shadeValue.valid
                {
                    .limited = true
                    return
                }

                let rgb = catch StrConv.toU32(Format.toString("0x%", color)) { .limited = true
                    return
                }
                if tintValue.value == 255 and shadeValue.value == 255
                {
                    .color = color
                    return
                }

                let source = Color.fromArgb(0xFF000000 | rgb)
                let hsl    = source.toHsl()

                // These Word modifiers operate on byte-scale luminance.
                let high      = Math.max(source.r, Math.max(source.g, source.b))
                let low       = Math.min(source.r, Math.min(source.g, source.b))
                var luminance = (cast(u32, high) + low) / 2
                luminance = luminance * shadeValue.value / 255
                luminance = luminance * tintValue.value / 255 + 255 - tintValue.value
                let adjusted = Color.fromHsl(hsl.h, hsl.s, cast(f32, luminance) / 255)
                color = Format.toString("%{X02}%{X02}%{X02}", adjusted.r, adjusted.g, adjusted.b)
            }

            .color = color
        }
        else if token.isElement("highlight")
        {
            switch value
            {
            case "yellow":      .highlight = "FFFF00"
            case "green":       .highlight = "00FF00"
            case "cyan":        .highlight = "00FFFF"
            case "magenta":     .highlight = "FF00FF"
            case "blue":        .highlight = "0000FF"
            case "red":         .highlight = "FF0000"
            case "darkBlue":    .highlight = "000080"
            case "darkCyan":    .highlight = "008080"
            case "darkGreen":   .highlight = "008000"
            case "darkMagenta": .highlight = "800080"
            case "darkRed":     .highlight = "800000"
            case "darkYellow":  .highlight = "808000"
            case "darkGray":    .highlight = "808080"
            case "lightGray":   .highlight = "C0C0C0"
            case "black":       .highlight = "000000"
            case "white":       .highlight = "FFFFFF"
            case "none":        .highlight = "none"
            default:            .limited = true
            }
        }
    }

    mtd const css()->String
    {
        var result:  #returntype
        let numbers: Globalization.NumberFormatInfo
        if .size
        {
            result += Format.toString("font-size:%pt;", numbers.format(cast(f64, .size) / 2, 1))
        }

        if not .family.isEmpty()
        {
            result += Format.toString("font-family:'%';", .family)
        }

        let widthSpacing  = .size and .widthSet and .width > 100 ? cast(s32, .size) * cast(s32, .width - 100) * 10 / 200 : 0
        let letterSpacing = (.spacingSet ? .spacing : 0) + widthSpacing
        if letterSpacing
        {
            result += Format.toString("letter-spacing:%pt;", numbers.format(cast(f64, letterSpacing) / 20, 2))
        }

        // Automatic text takes a readable color over an authored highlight or shading, as Word and Writer do.
        var color = .color
        let shown = .shownFill()
        if not shown.isEmpty() and shown != "none" and (color.isEmpty() or color == "auto")
        {
            let value = catch StrConv.toU32(Format.toString("0x%", shown)) orelse 0xFFFFFF_u32
            let luma  = ((value >> 16) & 255) * 299 + ((value >> 8) & 255) * 587 + (value & 255) * 114
            color = luma < 128000 ? "FFFFFF" : "000000"
        }

        if not color.isEmpty()
        {
            result += color == "auto" ? String.from("color:inherit;") : Format.toString("color:#%;", color)
        }

        if not shown.isEmpty()
        {
            result += shown == "none" ? String.from("background-color:transparent;") : Format.toString("background-color:#%;", shown)
        }

        if .caps == .On
        {
            result += "text-transform:uppercase;"
        }

        if .bold == .Off
        {
            result += "font-weight:normal;"
        }

        if .italic == .Off
        {
            result += "font-style:normal;"
        }

        if .underline == .On and .underlineStyle != "single"
        {
            result += "text-decoration-line:underline;"
            result += Format.toString("text-decoration-style:%;", .underlineStyle)
        }

        return result
    }

    // Completes the complex-script face from the theme once the whole run is read: the language of `w:lang w:bidi` picks
    // the face the theme names for its script when the theme's `a:cs` slot is empty.
    mtd resolveComplex(theme: *const Package.OfficeTheme)
    {
        if .csTheme.isEmpty()
        {
            return
        }

        let face = theme.complexFont(.csTheme == "major", themeScriptOf(.bidiLang.toString()))
        if not face.isEmpty() and safeFontName(face.toString())
        {
            .csFamily = face
        }

        .csTheme.clear()
    }

    // The format that the characters of a complex script take: the face, size, weight and slant of their own properties,
    // where Word ignores the Latin ones.
    mtd const complexView()->RunFormat
    {
        var view = deref me
        if not .csFamily.isEmpty()
        {
            view.family = .csFamily
        }

        if .csSize
        {
            view.size = .csSize
        }

        view.bold   = .csBold == .On ? .On : .Off
        view.italic = .csItalic == .On ? .On : .Off
        return view
    }

    // Content has already been escaped, or is trusted embedded-image markup. The characters of a complex script take
    // the complex-script formatting and the others keep the Latin one, as in Writer, which leaves the Latin letters of a
    // run flagged `w:rtl` or `w:cs` alone. Neutral characters and markup stay with the text around them; a flagged run
    // starts in the complex-script formatting for the neutral characters before its first letter.
    mtd const appendHtml(output: *String, content: string)
    {
        if .hidden == .On
        {
            return
        }

        // Most runs hold no letter of a complex script, and ask for no complex-script formatting either.
        if .rtl != .On and .complexScript != .On and not mayHoldComplexScript(content)
        {
            .appendRun(output, content)
            return
        }

        let view = .complexView()
        if view.size == .size and
           view.family == .family and
           view.bold == .bold and
           view.italic == .italic
        {
            .appendRun(output, content)
            return
        }

        var complex  = .rtl == .On or .complexScript == .On
        var start    = 0_u64
        var at       = 0_u64
        var inMarkup = false
        while at < content.count
        {
            let byte = content[at]
            if inMarkup
            {
                inMarkup = byte != '>'_u8
                at       += 1
                continue
            }

            if byte == '<'_u8
            {
                inMarkup = true
                at       += 1
                continue
            }

            // An ASCII letter is strong Latin text, a character of a complex script is strong complex text and
            // everything else is neutral.
            var strong = 0
            var eat    = 1_u64
            if byte < 0x80
            {
                strong = Latin1.isLetter(byte) ? 1 : 0
            }
            else
            {
                let {c, eat: length} = Utf8.decodeRune(content[at to])
                eat    = Math.max(length, 1)
                strong = isComplexScript(c) ? 2 : 1
            }

            if strong and (strong == 2) != complex
            {
                if at > start
                {
                    if complex
                    {
                        view.appendRun(output, content[start until at])
                    }
                    else
                    {
                        .appendRun(output, content[start until at])
                    }
                }

                start   = at
                complex = strong == 2
            }

            at += eat
        }

        if complex
        {
            view.appendRun(output, content[start to])
        }
        else
        {
            .appendRun(output, content[start to])
        }
    }

    // The color behind the text: the highlight, or the shading when there is none.
    private mtd const shownFill()->String => (.highlight.isEmpty() or .highlight == "none") and not .shade.isEmpty() ? .shade : .highlight

    private mtd const appendRun(output: *String, content: string)
    {
        let css = .css()
        if not css.isEmpty()
        {
            deref output += "<span style=\""
            Package.appendHtmlEscaped(output, css)
            deref output += "\">"
        }

        if .bold == .On
        {
            deref output += "<b>"
        }

        if .italic == .On
        {
            deref output += "<i>"
        }

        if .underline == .On and (.underlineStyle.isEmpty() or .underlineStyle == "single")
        {
            deref output += "<u>"
        }

        if .strike == .On
        {
            deref output += "<s>"
        }

        // Raised text keeps its size, and the canvas knows one distance above or below the baseline.
        // The canvas paints a background only behind the text its own element holds.
        let shown  = .shownFill()
        let marked = not shown.isEmpty() and
                     shown != "none" and
                     (.bold == .On or .italic == .On or .underline == .On or .strike == .On)
        if marked
        {
            deref output += Format.toString("<span style=\"background-color:#%;\">", shown)
        }

        let raised = .script == .Superscript or .script != .Subscript and .raise > 3
        let sunk   = .script == .Subscript or .script != .Superscript and .raise < -3
        let sized  = .script == .Superscript or .script == .Subscript
        if raised or sunk
        {
            deref output += sized ? (raised ? "<sup style=\"font-size:0.65em;\">" : "<sub style=\"font-size:0.65em;\">") : (raised ? "<span style=\"vertical-align:super;\">" : "<span style=\"vertical-align:sub;\">")
        }

        if .smallCaps == .On and .caps != .On
        {
            appendSmallCaps(output, content)
        }
        else
        {
            deref output += content
        }

        if raised or sunk
        {
            deref output += sized ? (raised ? "</sup>" : "</sub>") : "</span>"
        }

        if marked
        {
            deref output += "</span>"
        }

        if .strike == .On
        {
            deref output += "</s>"
        }

        if .underline == .On and (.underlineStyle.isEmpty() or .underlineStyle == "single")
        {
            deref output += "</u>"
        }

        if .italic == .On
        {
            deref output += "</i>"
        }

        if .bold == .On
        {
            deref output += "</b>"
        }

        if not css.isEmpty()
        {
            deref output += "</span>"
        }
    }
}
