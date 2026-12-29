#global #[Swag.StrictSafety]
#global internal

using Core

const HtmlTransformValueLimit = 256_u64

// Resolves a length or percentage in the untransformed border box.
private func transformLength(value: string, basis: f32)->f32
{
    let number = htmlParseNumber(value)
    if not number.eat or not Math.isFinite(number.value) or Math.abs(number.value) > 1_000_000
    {
        return Swag.F32.NaN
    }

    switch value[number.eat to]
    {
    case "%":  return number.value * 0.01 * basis
    case "px": return number.value
    case "":   return number.value == 0 ? 0 : Swag.F32.NaN
    }

    return Swag.F32.NaN
}

private func transformOrigin(value: string, width, height: f32)->Math.Point
{
    let axes = htmlSplitValue(value, ' '_u8)
    if not axes.count or axes.count > 2
    {
        return {width * 0.5, height * 0.5}
    }

    var x = axes[0].toString()
    var y = axes.count > 1 ? axes[1].toString() : "center"
    if x == "top" or x == "bottom" or y == "left" or y == "right"
    {
        let first = x
        x = y
        y = first
    }

    switch x
    {
    case "left":   x = "0%"
    case "center": x = "50%"
    case "right":  x = "100%"
    }

    switch y
    {
    case "top":    y = "0%"
    case "center": y = "50%"
    case "bottom": y = "100%"
    }

    let left = transformLength(x, width)
    let top  = transformLength(y, height)
    if not Math.isFinite(left) or not Math.isFinite(top)
    {
        return {width * 0.5, height * 0.5}
    }

    return {left, top}
}

// Resolves box painting transforms without changing normal flow. CSS applies its
// list right to left, whereas Transform2.multiply applies its second matrix last.
func htmlBoxTransform(value, origin: string, rect: Math.Rectangle)->Math.Transform2
{
    let pivot  = transformOrigin(origin, rect.width, rect.height)
    let cx     = rect.x + pivot.x
    let cy     = rect.y + pivot.y
    let parts  = htmlSplitValue(value, ' '_u8)
    var result = Math.Transform2.Identity
    for part in parts
    {
        let text = part.toString()
        let end  = Utf8.indexOf(text, "(")
        if end == Swag.U64.Max
        {
            return Math.Transform2.Identity
        }

        let name = text[0 until end]
        let args = htmlFunctionArguments(text, name).arguments
        if not args.count or args.count > 2
        {
            return Math.Transform2.Identity
        }

        let first     = args[0].toString()
        var operation = Math.Transform2.Identity
        switch name
        {
        case "rotate":
            let number = htmlParseNumber(first)
            if args.count != 1 or
               not number.eat or
               not Math.isFinite(number.value) or
               Math.abs(number.value) > 1_000_000
            {
                return Math.Transform2.Identity
            }

            let unit = first[number.eat to]
            if unit != "deg" and (unit.count or number.value != 0)
            {
                return Math.Transform2.Identity
            }

            operation = Math.Transform2.createRotation(Math.toRadians(number.value), cx, cy)

        case "scale", "scaleX", "scaleY", "scalex", "scaley":
            let x      = htmlParseNumber(first)
            let second = args.count == 2 ? args[1].toString() : first
            let y      = htmlParseNumber(second)
            if (name != "scale" and args.count != 1) or
               not x.eat or
               x.eat != first.count or
               not y.eat or
               y.eat != second.count or
               not Math.isFinite(x.value) or
               not Math.isFinite(y.value) or
               Math.abs(x.value) < 0.0001 or
               Math.abs(x.value) > 100 or
               Math.abs(y.value) < 0.0001 or
               Math.abs(y.value) > 100
            {
                return Math.Transform2.Identity
            }

            operation = Math.Transform2.createScale(name == "scaleY" or name == "scaley" ? 1 : x.value,
                                                    name == "scaleX" or name == "scalex" ? 1 : y.value,
                                                    cx,
                                                    cy)

        case "translate", "translateX", "translateY", "translatex", "translatey":
            let horizontal = name != "translateY" and name != "translatey"
            let x = horizontal ? transformLength(first, rect.width) : 0
            let y = horizontal ? (args.count == 2 ? transformLength(args[1].toString(), rect.height) : 0) : transformLength(first, rect.height)
            if (name != "translate" and args.count != 1) or not Math.isFinite(x) or not Math.isFinite(y)
            {
                return Math.Transform2.Identity
            }

            operation = Math.Transform2.createTranslation(x, y)

        default:
            return Math.Transform2.Identity
        }

        operation.multiply(result)
        result = operation
    }

    for coefficient in [result.m11, result.m12, result.m21, result.m22, result.tx, result.ty]
    {
        if not Math.isFinite(coefficient) or Math.abs(coefficient) > 100_000_000
        {
            return Math.Transform2.Identity
        }
    }

    let determinant = result.m11 * result.m22 - result.m12 * result.m21
    return Math.abs(determinant) < 0.00000001 ? Math.Transform2.Identity : result
}
