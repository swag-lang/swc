#global internal
#global namespace Viewers.Odf

using Core

// Converts ODF's physical units to reading points, without accepting expressions or URLs.
func points(value: string)->struct {value: f64, valid: bool} => parsePoints(value, 1584)

// Draw and Impress use fitted geometry. Match the upper canvas size of the PowerPoint viewer,
// whose extent is in EMUs, at 12,700 EMUs per point.
func canvasPoints(value: string)->struct {value: f64, valid: bool} => parsePoints(value, 100_000_000.0_f64 / 12_700)

private func parsePoints(value: string, limit: f64)->struct {value: f64, valid: bool}
{
    if value == "0"
    {
        return {0.0_f64, true}
    }

    if value.count < 2
    {
        return {0.0_f64, false}
    }

    let unit   = value[value.count - 2 to]
    var factor = 0.0_f64
    switch unit
    {
    case "pt": factor = 1
    case "in": factor = 72
    case "cm": factor = 72 / 2.54
    case "mm": factor = 72 / 25.4
    case "pc": factor = 12
    case "px": factor = 0.75
    default:   return {0.0_f64, false}
    }

    let number = catch StrConv.toF64(value[until value.count - 2]) { return {0.0_f64, false} }
    let result = number * factor
    return {result, Math.isFinite(result) and Math.abs(result) <= limit}
}

// A relative share such as `21845*`, or 0 when the value is not one.
func relativeShare(value: string)->f64
{
    if not Utf8.endsWith(value, "*")
    {
        return 0
    }

    let share = catch StrConv.toF64(value[until value.count - 1]) orelse 0
    return Math.isFinite(share) and share > 0 and share <= 1_000_000 ? share : 0
}

func rgb(value: string)->String
{
    if value.count == 7 and value[0] == '#'_u8 and Package.isRgbHex(value[1 to])
    {
        return String.from(value[1 to])
    }

    return {}
}

func fontFamily(value: string)->String
{
    var name = Latin1.trim(value)
    if name.count >= 2 and ((name[0] == '\''_u8 and name[name.count - 1] == '\''_u8) or (name[0] == '"'_u8 and name[name.count - 1] == '"'_u8))
    {
        name = name[1 until name.count - 1]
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
