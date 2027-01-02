#global internal
#global namespace Viewers.Package

using Core, Pixel

// The DrawingML colors and line patterns that slides, charts and worksheet drawings resolve alike.

// The RGB digits that a DrawingML color element other than `schemeClr` names before its transforms, or an empty string.
func drawingColorValue(token: *const Token)->String
{
    func share(token: *const Token, name: string)->f32
    {
        let value = catch StrConv.toS64(token.attribute(name) orelse "") orelse 0
        return cast(f32, Math.clamp(value, 0_s64, 100_000)) / 100_000
    }

    let value = token.attribute("val") orelse ""
    var result: String
    if token.isElement("srgbClr")
    {
        result = value
    }
    else if token.isElement("sysClr")
    {
        result = token.attribute("lastClr") orelse ""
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

    return isRgbHex(result) ? result : String{}
}

// `a:tint` mixes a color with white and `a:shade` with black, in linear RGB. `amount` is the share of the source that
// stays, so one keeps it. The alpha of `color` is untouched.
func drawingTintShade(color: Color, amount: f32, tint: bool)->Color
{
    let endpoint = tint ? 1.0_f32 : 0.0_f32
    let source   = color.toLinear()
    let mixed    = Math.Vector4.lerp({endpoint, endpoint, endpoint, source.w}, source, Math.saturate(amount))
    return Color.fromLinear(mixed)
}

// The marks and gaps of a preset dash, in line widths, after the patterns of `ST_PresetLineDashVal`.
func presetDashRatios(name: string)->Array!{f32}
{
    var result: #returntype
    switch name
    {
    case "dash":          result = [4, 3]
    case "dot":           result = [1, 3]
    case "dashDot":       result = [4, 3, 1, 3]
    case "lgDash":        result = [8, 3]
    case "lgDashDot":     result = [8, 3, 1, 3]
    case "lgDashDotDot":  result = [8, 3, 1, 3, 1, 3]
    case "sysDash":       result = [3, 1]
    case "sysDot":        result = [1, 1]
    case "sysDashDot":    result = [3, 1, 1, 1]
    case "sysDashDotDot": result = [3, 1, 1, 1, 1, 1]
    }

    return result
}
