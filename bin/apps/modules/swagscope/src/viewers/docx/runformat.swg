#global internal
#global namespace Viewers.Docx

using Core, Pixel

enum FormatSwitch
{
    Inherit
    Off
    On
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
    limited:        bool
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
            var safe   = name.count <= 256
            for byte in name where byte < 128 and
                                   not Latin1.isLetterOrDigit(byte) and
                                   byte != ' '_u8 and
                                   byte != '-'_u8 and
                                   byte != '.'_u8
            {
                safe = false
            }

            if safe
            {
                .family = name
            }
            else
            {
                .limited = true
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
                func modifier(value: maybe string)->{valid: bool, value: u32}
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

                    let number = catch StrConv.toU32(Format.toString("0x%", value)) { result.valid = false; return result; }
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

                let rgb = catch StrConv.toU32(Format.toString("0x%", color)) { .limited = true; return; }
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

        // Automatic text takes a readable color over an authored highlight, as Word and Writer do.
        var color = .color
        if not .highlight.isEmpty() and .highlight != "none" and (color.isEmpty() or color == "auto")
        {
            let value = catch StrConv.toU32(Format.toString("0x%", .highlight)) orelse 0xFFFFFF_u32
            let luma  = ((value >> 16) & 255) * 299 + ((value >> 8) & 255) * 587 + (value & 255) * 114
            color = luma < 128000 ? "FFFFFF" : "000000"
        }

        if not color.isEmpty()
        {
            result += color == "auto" ? String.from("color:inherit;") : Format.toString("color:#%;", color)
        }

        if not .highlight.isEmpty()
        {
            result += .highlight == "none" ? String.from("background-color:transparent;") : Format.toString("background-color:#%;", .highlight)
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

    // Content has already been escaped, or is trusted embedded-image markup.
    mtd const appendHtml(output: *String, content: string)
    {
        if .hidden == .On
        {
            return
        }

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

        deref output += content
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
