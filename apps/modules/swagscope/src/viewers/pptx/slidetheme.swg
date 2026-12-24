#global internal
#global namespace Viewers.Pptx

using Core, Pixel

// DrawingML colors belong to the document, independently of the application's palette.
struct SlideTheme
{
    office:    Package.OfficeTheme
    colorMap:  [4] String
    styles:    String         // The theme's `fmtScheme`, whose lists the shapes' style references index.
    titleSize: u32 = 4400     // Hundredths of a point.
    bodySize:  u32 = 1800
    otherSize: u32 = 1800

    // The first-level and per-level defaults from the master's text styles.
    titleStyle: SlideTextStyle
    bodyStyle:  SlideTextStyle
    otherStyle: SlideTextStyle
}

// One master text style (`titleStyle`, `bodyStyle` or `otherStyle`).
struct SlideTextStyle
{
    colors: [9] String     // DrawingML solid fill sources, one per list level, resolved on demand.
    sizes:  [9] u32        // Hundredths of a point, or zero when the level states none.
    before: [9] SlideSpacing
    after:  [9] SlideSpacing
    line:   [9] SlideSpacing
    align:  string = ""
    family: String     // The face of the first level, resolved against the theme.
    bold:   bool
    italic: bool
}

// One entry of the theme's line list.
struct SlideLineStyle
{
    width: f32     // In pixels, or zero when the theme has no such entry.
    miter: bool
}

// One entry of the theme's fill list, painted with the color of the reference to it.
struct SlideFillStyle
{
    color:    String
    gradient: SlideGradient
}

impl SlideTheme
{
    // The line style that `lnRef` names by its one-based index.
    mtd const lineStyle(index: u64)->SlideLineStyle
    {
        var result: #returntype
        var scan    = Package.Scanner.create(.styles)
        var token:  Package.Token
        var inList  = false
        var ordinal = 0_u64
        while index and scan.next(ref token)
        {
            if token.isElement("lnStyleLst")
            {
                inList = token.kind == .Start
            }
            else if inList and token.isElement("ln") and token.kind == .Start
            {
                ordinal += 1
                if ordinal == index
                {
                    let width = catch StrConv.toU64(token.attribute("w") orelse "9525") orelse 9525
                    result.width = cast(f32, Math.min(width, 20_116_800)) / 9525
                }
            }
            else if inList and ordinal == index and token.kind == .Start and token.isElement("miter")
            {
                result.miter = true
            }
        }

        return result
    }

    // The fill that `fillRef` names by its one-based index. A pattern or picture entry keeps the plain color.
    mtd const fillStyle(index: u64, color: string)->SlideFillStyle
    {
        let source = themeFill(.styles, index)
        var scan   = Package.Scanner.create(source)
        var token: Package.Token
        if not source.count or not scan.next(ref token)
        {
            return {}
        }

        if token.isElement("solidFill")
        {
            return {color: .transformedColor(source, linearTintShade: true, placeholder: color)}
        }

        return token.isElement("gradFill") ? {gradient: readDrawingGradient(source[scan.offset to], me, color)} : {}
    }

    func defaults()->SlideTheme
    {
        var result: #returntype
        result.office = Package.OfficeTheme.defaults()
        for value, index in ["dk1", "dk2", "lt1", "lt2"]
        {
            result.colorMap[index] = value
        }

        return result
    }

    // Resolves one list level's authored color in a master text style, or an empty string.
    mtd const styleColor(style: *const SlideTextStyle, level: u32)->String
    {
        if level >= 9 or style.colors[level].isEmpty()
        {
            return {}
        }

        return .transformedColor(style.colors[level].toString(), linearTintShade: true)
    }

    mtd const color(name: string)->String
    {
        var scheme = name
        for aliasName, index in ["tx1", "tx2", "bg1", "bg2"] where aliasName == name
        {
            scheme = .colorMap[index]
        }

        return .office.color(scheme)
    }

    // Whether a token opens one of the DrawingML color forms that `colorElement` reads.
    func isColorElement(token: *const Package.Token)->bool
    {
        return token.isElement("srgbClr") or
               token.isElement("schemeClr") or
               token.isElement("sysClr") or
               token.isElement("prstClr") or
               token.isElement("scrgbClr") or
               token.isElement("hslClr")
    }

    // The color that a DrawingML color element names before its transforms, or an empty string.
    mtd const colorElement(token: *const Package.Token)->String
    {
        func share(token: *const Package.Token, name: string)->f32
        {
            let value = catch StrConv.toS64(token.attribute(name) orelse "") orelse 0
            return cast(f32, Math.clamp(value, 0_s64, 100_000)) / 100_000
        }

        let value  = token.attribute("val") orelse ""
        var result = String.from(value)
        if token.isElement("schemeClr")
        {
            result = .color(value)
        }
        else if token.isElement("sysClr")
        {
            result = String.from(token.attribute("lastClr") orelse "")
        }
        else if token.isElement("prstClr")
        {
            // DrawingML shortens three words of the CSS names.
            var name: String
            for pair in [["dk", "dark"], ["lt", "light"], ["med", "medium"]] where Utf8.startsWith(value, pair[0]) and not Utf8.startsWith(value, pair[1])
            {
                name = pair[1]
                name += value[pair[0].count to]
            }

            // DrawingML writes the names in camel case and the table capitalizes them.
            var wanted = name.isEmpty() ? String.from(value) : name
            wanted.makeLower()
            for it in #typeof(Argb).values
            {
                var known = String.from(it.name)
                known.makeLower()
                if known == wanted
                {
                    let rgb = Color.fromArgb(deref cast(*const Argb, unwrap it.value))
                    result = Format.toString("%{X02}%{X02}%{X02}", rgb.r, rgb.g, rgb.b)
                    break
                }
            }
        }
        else if token.isElement("scrgbClr")
        {
            let rgb = Color.fromLinear({share(token, "r"), share(token, "g"), share(token, "b"), 1})
            result = Format.toString("%{X02}%{X02}%{X02}", rgb.r, rgb.g, rgb.b)
        }
        else if token.isElement("hslClr")
        {
            let hue = catch StrConv.toS64(token.attribute("hue") orelse "") orelse 0
            let rgb = Color.fromHsl(cast(f32, Math.clamp(hue, 0_s64, 21_600_000)) / 21_600_000, share(token, "sat"), share(token, "lum"))
            result = Format.toString("%{X02}%{X02}%{X02}", rgb.r, rgb.g, rgb.b)
        }

        return Package.isRgbHex(result) ? result : String{}
    }

    // The color of a fill's content as text shows it, with its translucency composed over the white page.
    mtd const paintColor(source: string)->String
    {
        let color = .transformedColor(source, linearTintShade: true)
        var scan  = Package.Scanner.create(source)
        var token: Package.Token
        while not color.isEmpty() and scan.next(ref token)
        {
            if token.kind == .Start and token.isElement("alpha")
            {
                return .transformColorElement(color, ref token)
            }
        }

        return color
    }

    mtd const fontFamily(value: string)->String
    {
        var name = value
        if Utf8.startsWith(value, "+mj-")
        {
            name = .office.majorFont.toString()
        }
        else if Utf8.startsWith(value, "+mn-")
        {
            name = .office.minorFont.toString()
        }

        if name.count > 256
        {
            return {}
        }

        for byte in name where byte < 128 and
                               not Latin1.isLetterOrDigit(byte) and
                               byte != ' '_u8 and
                               byte != '-'_u8 and
                               byte != '.'_u8
        {
            return {}
        }

        return String.from(name)
    }

    // Applies a DrawingML tint or shade in linear RGB, as PowerPoint and Impress do.
    // `value` uses OOXML's 100000 scale, where 100000 keeps the source color.
    mtd const transformColor(color: string, value: u32, tint: bool)->String
    {
        if not Package.isRgbHex(color)
        {
            return {}
        }

        let rgb      = catch StrConv.toU32(Format.toString("0x%", color)) { return {} }
        let endpoint = tint ? 1.0_f32 : 0.0_f32
        let source   = Color.fromArgb(0xFF000000 | rgb).toLinear()
        let amount   = cast(f32, Math.min(value, 100_000)) / 100_000
        let adjusted = Color.fromLinear(Math.Vector4.lerp({endpoint, endpoint, endpoint, 1}, source, amount))
        return Format.toString("%{X02}%{X02}%{X02}", adjusted.r, adjusted.g, adjusted.b)
    }

    // Composes a color of the given opacity over the white page, blending the stored RGB values directly.
    mtd const transformAlpha(color: string, value: u32)->String
    {
        if not Package.isRgbHex(color)
        {
            return {}
        }

        let rgb    = catch StrConv.toU32(Format.toString("0x%", color)) { return {} }
        let amount = Math.min(value, 100_000)
        let red    = .transformAlphaChannel((rgb >> 16) & 255, amount)
        let green  = .transformAlphaChannel((rgb >> 8) & 255, amount)
        let blue   = .transformAlphaChannel(rgb & 255, amount)
        return Format.toString("%{X02}%{X02}%{X02}", red, green, blue)
    }

    private mtd const transformAlphaChannel(channel, value: u32)->u32
    {
        return channel + (((255 - channel) * (100_000 - value) + 50_000) / 100_000)
    }

    // Applies one `tint`, `shade` or `alpha` child element to `color`; other elements leave it unchanged.
    mtd const transformColorElement(color: string, token: *const Package.Token)->String
    {
        let amount = catch StrConv.toU32(token.attribute("val") orelse "") orelse Swag.U32.Max
        if amount > 100_000
        {
            return String.from(color)
        }

        if token.isElement("alpha")
        {
            return .transformAlpha(color, amount)
        }

        return .transformColor(color, amount, token.isElement("tint"))
    }

    // Applies one `lumMod` or `lumOff` child element to `color`; an out-of-range amount leaves it unchanged.
    mtd const transformLuminance(color: string, token: *const Package.Token)->String
    {
        let additive = token.isElement("lumOff")
        let amount   = catch StrConv.toS32(token.attribute("val") orelse "") orelse Swag.S32.Max
        if amount < (additive ? -100_000 : 0) or amount > (additive ? 100_000 : 1_000_000)
        {
            return String.from(color)
        }

        return .transformLightness(color, cast(f32, amount) / 100_000, additive)
    }

    mtd const transformLightness(color: string, amount: f32, additive = false)->String
    {
        if not Package.isRgbHex(color)
        {
            return {}
        }

        let rgb  = catch StrConv.toU32(Format.toString("0x%", color)) orelse 0
        let hsl  = Color.fromArgb(0xFF000000 | rgb).toHsl()
        let next = Color.fromHsl(hsl.h, hsl.s, additive ? hsl.l + amount : hsl.l * amount)
        return Format.toString("%{X02}%{X02}%{X02}", next.r, next.g, next.b)
    }

    // Resolves one DrawingML color element, including its ordered transforms.
    // Theme fills apply tint and shade in linear RGB, with 100% retaining the source color.
    // A theme style's placeholder selects its input RGB and enables the bounded fill effects.
    mtd const transformedColor(source: string, linearTintShade = false, placeholder: string = "")->String
    {
        var scan    = Package.Scanner.create(source)
        var token: Package.Token
        var color: String
        var inColor = false
        while scan.next(ref token)
        {
            if token.kind == .Start and isColorElement(ref token)
            {
                inColor = not token.empty
                color   = token.isElement("schemeClr") and token.attribute("val") == "phClr" ?
                          String.from(placeholder) :
                          .colorElement(ref token)

                if not Package.isRgbHex(color)
                {
                    return ""
                }

                if not inColor
                {
                    break
                }
            }
            else if inColor and
                    token.kind == .Start and
                    (token.isElement("tint") or token.isElement("shade"))
            {
                let amount = catch StrConv.toU32(token.attribute("val") orelse "") orelse Swag.U32.Max
                if amount > 100_000
                {
                    return ""
                }

                if amount == 100_000
                {
                    continue
                }

                let number      = catch StrConv.toU32(Format.toString("0x%", color)) orelse 0
                let sourceColor = Color.fromArgb(0xFF000000 | number)
                let value       = cast(f32, amount) / 100_000
                if linearTintShade
                {
                    let endpoint = token.isElement("tint") ? 1.0_f32 : 0.0_f32
                    let adjusted = Color.fromLinear(Math.Vector4.lerp({endpoint, endpoint, endpoint, 1}, sourceColor.toLinear(), value))
                    color = Format.toString("%{X02}%{X02}%{X02}", adjusted.r, adjusted.g, adjusted.b)
                    continue
                }

                let hsl   = sourceColor.toHsl()
                let light = token.isElement("tint") ? hsl.l + (1 - hsl.l) * value : hsl.l * value
                var adjusted: Color
                if hsl.s == 0
                {
                    let gray = cast(u32, Math.round(light * 255))
                    adjusted = Color.fromArgb(0xFF000000 | (gray << 16) | (gray << 8) | gray)
                }
                else
                {
                    adjusted = Color.fromHsl(hsl.h, hsl.s, light)
                }

                color = Format.toString("%{X02}%{X02}%{X02}", adjusted.r, adjusted.g, adjusted.b)
            }
            else if inColor and
                    token.kind == .Start and
                    (token.isElement("lumMod") or token.isElement("lumOff"))
            {
                color = .transformLuminance(color, ref token)
            }
            else if inColor and token.kind == .Start and token.isElement("satMod")
            {
                let amount = catch StrConv.toU32(token.attribute("val") orelse "") { return {} }
                let rgb    = catch StrConv.toU32(Format.toString("0x%", color)) orelse 0
                let hsl    = Color.fromArgb(0xFF000000 | rgb).toHsl()
                let next   = Color.fromHsl(hsl.h, hsl.s * cast(f32, amount) / 100_000, hsl.l)
                color = Format.toString("%{X02}%{X02}%{X02}", next.r, next.g, next.b)
            }
            else if inColor and token.kind == .Start and placeholder.count and not token.isElement("alpha")
            {
                return {}
            }
            else if token.kind == .End and isColorElement(ref token)
            {
                break
            }
        }

        if scan.damaged
        {
            return ""
        }

        return color
    }

    mtd read(source: string)
        where ends .office.scriptFonts
    {
        .office.read(source)
        let stylesStart = Utf8.indexOf(source, "<a:fmtScheme")
        let stylesEnd   = Utf8.indexOf(source, "</a:fmtScheme>")
        if stylesStart != Swag.U64.Max and
           stylesEnd != Swag.U64.Max and
           stylesEnd > stylesStart and
           stylesEnd - stylesStart <= 128 * 1024
        {
            .styles = source[stylesStart until stylesEnd + "</a:fmtScheme>".count]
        }

        var scan              = Package.Scanner.create(source)
        var token:     Package.Token
        var textStyle: string = ""
        var level             = Swag.U32.Max
        var inDefaults        = false
        var fillStart         = Swag.U64.Max
        var spacing           = 0_u32
        while scan.next(ref token)
        {
            if token.kind == .Start
            {
                if token.isElement("clrMap") or token.isElement("overrideClrMapping")
                {
                    for name, index in ["tx1", "tx2", "bg1", "bg2"]
                    {
                        if let value = token.attribute(name)
                        {
                            .colorMap[index] = value
                        }
                    }
                }

                if token.isElement("titleStyle")
                {
                    textStyle = "title"
                }
                else if token.isElement("bodyStyle")
                {
                    textStyle = "body"
                }
                else if token.isElement("otherStyle")
                {
                    textStyle = "other"
                }
                else if textStyle.count and
                        not token.empty and
                        drawingParagraphLevel(ref token) != Swag.U32.Max
                {
                    level = drawingParagraphLevel(ref token)
                    if level == 0
                    {
                        .textStyleNamed(textStyle).align = drawingParagraphAlignment(token.attribute("algn") orelse "")
                    }
                }
                else if level != Swag.U32.Max and (token.isElement("spcBef") or token.isElement("spcAft") or token.isElement("lnSpc"))
                {
                    spacing = token.empty ? 0 : (token.isElement("spcBef") ? 1 : (token.isElement("spcAft") ? 2 : 3))
                }
                else if level != Swag.U32.Max and
                        spacing and
                        (token.isElement("spcPct") or token.isElement("spcPts"))
                {
                    let value = drawingSpacing(ref token)
                    let style = .textStyleNamed(textStyle)
                    switch spacing
                    {
                    case 1:  style.before[level] = value
                    case 2:  style.after[level] = value
                    default: style.line[level] = value
                    }
                }
                else if level != Swag.U32.Max and token.isElement("defRPr")
                {
                    let size = catch StrConv.toU32(token.attribute("sz") orelse "") orelse 0
                    if size >= 100 and size <= 40000 and level < 9
                    {
                        .textStyleNamed(textStyle).sizes[level] = size
                    }

                    if size >= 100 and size <= 40000 and level == 0
                    {
                        switch textStyle
                        {
                        case "title": .titleSize = size
                        case "body":  .bodySize = size
                        case "other": .otherSize = size
                        }
                    }

                    if level == 0 and token.attribute("b") != null
                    {
                        let bold = token.attribute("b") orelse ""
                        .textStyleNamed(textStyle).bold = bold == "1" or bold == "true" or bold == "on"
                    }

                    if level == 0 and token.attribute("i") != null
                    {
                        let italic = token.attribute("i") orelse ""
                        .textStyleNamed(textStyle).italic = italic == "1" or italic == "true" or italic == "on"
                    }

                    inDefaults = not token.empty
                }
                else if inDefaults and level == 0 and token.isElement("latin")
                {
                    // The theme part, which `+mj-` and `+mn-` name, is read after the master.
                    .textStyleNamed(textStyle).family = String.from(token.attribute("typeface") orelse "")
                }
                else if inDefaults and token.isElement("solidFill") and not token.empty
                {
                    fillStart = scan.offset
                }
            }
            else if token.kind == .End
            {
                if token.isElement("solidFill") and fillStart != Swag.U64.Max
                {
                    if scan.offset - fillStart <= 512
                    {
                        .textStyleNamed(textStyle).colors[level] = source[fillStart until scan.offset]
                    }

                    fillStart = Swag.U64.Max
                }
                else if token.isElement("defRPr")
                {
                    inDefaults = false
                }
                else if token.isElement("spcBef") or token.isElement("spcAft") or token.isElement("lnSpc")
                {
                    spacing = 0
                }
                else if drawingParagraphLevel(ref token) != Swag.U32.Max
                {
                    level      = Swag.U32.Max
                    inDefaults = false
                }
                else if token.isElement("titleStyle") or
                        token.isElement("bodyStyle") or
                        token.isElement("otherStyle")
                {
                    textStyle = ""
                }
            }
        }
    }

    private mtd textStyleNamed(name: string)->*SlideTextStyle
    {
        switch name
        {
        case "title": return ref .titleStyle
        case "body":  return ref .bodyStyle
        }

        return ref .otherStyle
    }

    // The master text style that governs a placeholder: titles, body text, or other slide furniture.
    mtd const placeholderStyle(kind: string)->*const SlideTextStyle
    {
        switch kind
        {
        case "title", "ctrTitle":   return ref .titleStyle
        case "dt", "ftr", "sldNum": return ref .otherStyle
        }

        return ref .bodyStyle
    }
}
