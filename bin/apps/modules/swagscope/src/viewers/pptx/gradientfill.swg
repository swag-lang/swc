#global internal
#global namespace Viewers.Pptx

using Core

// Converts the children of a DrawingML `gradFill` to a CSS gradient, or an empty string for a form
// the viewer does not draw. `source` runs from the first child through the closing tag.
func drawingGradientCss(source: string, theme: *const SlideTheme)->String
{
    var scan         = Package.Scanner.create(source)
    var token: Package.Token
    var stops: String
    var count        = 0_u32
    var stopStart    = Swag.U64.Max
    var stopPosition = 0_u32
    var angle        = 0.0_f64
    var radial       = false
    var supported    = true
    while scan.next(ref token)
    {
        if token.kind == .Start and token.isElement("gs") and not token.empty
        {
            stopStart    = scan.offset
            stopPosition = catch StrConv.toU32(token.attribute("pos") orelse "") orelse Swag.U32.Max
        }
        else if token.kind == .End and token.isElement("gs") and stopStart != Swag.U64.Max
        {
            let color = theme.transformedColor(source[stopStart until scan.offset], linearTintShade: true)
            if color.isEmpty() or stopPosition > 100_000 or count >= 16
            {
                return {}
            }

            if count
            {
                stops += ","
            }

            stops     += Format.toString("#% %{f2}%%", color, cast(f32, stopPosition) / 1000)
            count     += 1
            stopStart = Swag.U64.Max
        }
        else if token.kind == .Start and token.isElement("lin")
        {
            let units = catch StrConv.toS64(token.attribute("ang") orelse "0") orelse Swag.S64.Max
            if units < -21_600_000 or units > 21_600_000
            {
                return {}
            }

            angle = cast(f64, units) / 60_000
        }
        else if token.kind == .Start and token.isElement("path")
        {
            let kind = token.attribute("path") orelse ""
            radial    = kind == "circle"
            supported = radial
        }
    }

    if scan.damaged or not supported or count < 2
    {
        return {}
    }

    if radial
    {
        return Format.toString("radial-gradient(ellipse at center,%)", stops)
    }

    // DrawingML measures the direction clockwise from the positive x axis; CSS measures from up.
    return Format.toString("linear-gradient(%{f2}deg,%)", angle + 90, stops)
}
