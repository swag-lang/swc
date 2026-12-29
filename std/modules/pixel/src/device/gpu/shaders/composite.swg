#global internal
#global namespace DeviceShaders
#global #[Swag.StrictSafety]

using Swag, Core.Math.Simd

struct CompositePush
{
    source:     u32
    backdrop:   u32
    origin:     S32x2
    mode:       BlendingMode
    writeAlpha: u32
}

private func blendSeparable(src, dst: f32, mode: BlendingMode)->f32
{
    switch mode
    {
    case .Multiply:
        return src * dst

    case .Screen:
        return src + dst - src * dst

    case .Overlay:
        return dst <= 0.5 ? 2 * src * dst : 1 - 2 * (1 - src) * (1 - dst)

    case .Darken:
        return Swag.min(src, dst)

    case .Lighten:
        return Swag.max(src, dst)

    case .ColorDodge:
        return dst == 0 ? 0 : (src == 1 ? 1 : Swag.min(1, dst / (1 - src)))

    case .ColorBurn:
        return dst == 1 ? 1 : (src == 0 ? 0 : 1 - Swag.min(1, (1 - dst) / src))

    case .HardLight:
        return src <= 0.5 ? 2 * src * dst : 1 - 2 * (1 - src) * (1 - dst)

    case .SoftLight:
        if src <= 0.5
        {
            return dst - (1 - 2 * src) * dst * (1 - dst)
        }

        let soft = dst <= 0.25 ? ((16 * dst - 12) * dst + 4) * dst : Swag.sqrt(dst)
        return dst + (2 * src - 1) * (soft - dst)

    case .Difference:
        return Swag.abs(dst - src)

    case .Exclusion:
        return dst + src - 2 * dst * src

    default:
        return src
    }
}

private func blendLuminosity(color: F32x3)->f32 => Swag.vecDot(color, [0.3, 0.59, 0.11])

private func blendSaturation(color: F32x3)->f32
{
    return Swag.max(color.r, Swag.max(color.g, color.b)) - Swag.min(color.r, Swag.min(color.g, color.b))
}

private func setBlendSaturation(color: F32x3, saturation: f32)->F32x3
{
    let span = blendSaturation(color)
    const Black: F32x3 = [0, 0, 0]
    if span == 0
    {
        return Black
    }

    return (color - Swag.min(color.r, Swag.min(color.g, color.b))) * saturation / span
}

private func setBlendLuminosity(color: F32x3, target: f32)->F32x3
{
    var result     = color + target - blendLuminosity(color)
    let luminosity = blendLuminosity(result)
    let low        = Swag.min(result.r, Swag.min(result.g, result.b))
    let high       = Swag.max(result.r, Swag.max(result.g, result.b))
    if low < 0
    {
        result = luminosity + (result - luminosity) * luminosity / (luminosity - low)
    }

    if high > 1
    {
        result = luminosity + (result - luminosity) * (1 - luminosity) / (high - luminosity)
    }

    return result
}

private func blendRgb(src, dst: F32x3, mode: BlendingMode)->F32x3
{
    switch mode
    {
    case .Hue:        return setBlendLuminosity(setBlendSaturation(src, blendSaturation(dst)), blendLuminosity(dst))
    case .Saturation: return setBlendLuminosity(setBlendSaturation(dst, blendSaturation(src)), blendLuminosity(dst))
    case .Color:      return setBlendLuminosity(src, blendLuminosity(dst))
    case .Luminosity: return setBlendLuminosity(dst, blendLuminosity(src))
    default:          return [blendSeparable(src.r, dst.r, mode), blendSeparable(src.g, dst.g, mode), blendSeparable(src.b, dst.b, mode)]
    }
}

#[Swag.Shader.Fragment]
func compositeFragment(push: CompositePush)->F32x4
{
    let pixel = cast(S32x2, Swag.Shader.fragmentPosition().xy)
    let src   = Swag.Shader.fetch(textureAt(push.source), pixel)
    if src.a == 0
    {
        Swag.Shader.discardFragment()
    }

    let dst = Swag.Shader.fetch(textureAt(push.backdrop), pixel - push.origin)
    switch push.mode
    {
    case .Sub:    return src - dst
    case .SubDst: return dst - src
    case .Min:    return Swag.min(src, dst)
    case .DstIn:  return dst * src.a
    default:      break
    }

    // With alpha writes disabled, the stored backdrop color is already opaque.
    let da = push.writeAlpha != 0 ? dst.a : 1
    const Black: F32x3 = [0, 0, 0]
    let backdrop = da > 0 ? saturateColor(dst.rgb / da) : Black
    let mixed    = blendRgb(src.rgb, backdrop, push.mode)
    let rgb      = mixed * src.a * da + src.rgb * src.a * (1 - da) + dst.rgb * (1 - src.a)
    return [rgb, src.a + da * (1 - src.a)]
}
