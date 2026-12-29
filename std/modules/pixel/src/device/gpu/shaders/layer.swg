#global internal
#global namespace DeviceShaders
#global #[Swag.StrictSafety]

using Swag, Core.Math.Simd

struct BlurPush
{
    brush:  BrushPush
    step:   F32x2
    radius: f32
}

struct ResolvePush
{
    brush:    BrushPush
    factor:   s32
    bottomUp: u32
}

enum BackdropMode: u32
{
    GaussianHorizontal
    GaussianVertical
    KawaseDown
    KawaseUp
    Material
}

struct BackdropPush
{
    brush:      BrushPush
    sourceSize: F32x2
    texel:      F32x2
    radius:     f32
    saturation: f32
    tint:       F32x4
    mode:       BackdropMode
}

struct CapturePush
{
    origin:  S32x2
    texture: u32
}

#[Swag.Shader.Fragment]
func captureFragment(push: CapturePush)->F32x4
{
    let pixel = cast(S32x2, Swag.Shader.fragmentPosition().xy)
    return Swag.Shader.fetch(textureAt(push.texture), pixel + push.origin)
}

#[Swag.Shader.Vertex]
func layerVertex(#[Swag.Shader.StageInput] vertex: PaintVertex, push: BrushPush)->RgbaVaryings
{
    return {
        position: clipPosition(push.transform, vertex.position),
        color: vertex.bgra.zyxw,
        uv: textureCoordinates(push.mapping, vertex.position)}
}

#[Swag.Shader.Fragment]
func blurFragment(input: RgbaVaryings, push: BlurPush)->F32x4
{
    let gray = push.brush.source == .GrayTexture or push.brush.source == .GrayAtlasRect
    if push.radius <= 0.000001
    {
        return finishPaint(push.brush, input.color * swizzleBc4(sampleTexture(push.brush.texture, push.brush.sampler, input.uv), gray))
    }

    var distance = -push.radius
    var uv       = input.uv + push.step * distance
    var sum: F32x4
    let variance = 2 * push.radius * push.radius
    let scale    = 0.5135 / Swag.pow(push.radius, 0.96)
    while distance <= push.radius
    {
        let weight = scale * Swag.exp((-distance * distance) / variance)
        sum      += sampleTexture(push.brush.texture, push.brush.sampler, uv) * weight
        uv       += push.step
        distance += 1
    }

    return finishPaint(push.brush, input.color * swizzleBc4(sum, gray))
}

#[Swag.Shader.Fragment]
func resolveFragment(input: RgbaVaryings, push: ResolvePush)->F32x4
{
    let factor  = Swag.min(Swag.max(push.factor, 1), 8)
    let texture = textureAt(push.brush.texture)
    let size    = Swag.Shader.extent(texture)

    // Start the sample block at the content's top-left. Padding stays outside the footprint.
    const MinUv: F32x2 = [0, 0]
    const EndUv: F32x2 = [0.999999, 0.999999]
    let uv    = Swag.min(Swag.max(input.uv, MinUv), EndUv)
    let texel = cast(S32x2, uv * cast(F32x2, size))
    let base  = (texel / factor) * factor
    var sum: F32x4
    for y in 8_s32
    {
        if y >= factor
        {
            break
        }

        for x in 8_s32
        {
            if x >= factor
            {
                break
            }

            let offset: S32x2 = [x, y]
            var at = Swag.min(base + offset, size - 1)
            if push.bottomUp != 0
            {
                at.y = size.y - 1 - at.y
            }

            sum += Swag.Shader.fetch(texture, at)
        }
    }

    // The paintAlpha target holds premultiplied samples which resolve to straight alpha.
    let alpha = sum.a / cast(f32, factor * factor)
    const EmptyColor: F32x3 = [0, 0, 0]
    let rgb  = sum.a > 0.00001_f32 ? sum.rgb / sum.a : EmptyColor
    let resolved: F32x4 = [rgb, alpha]
    let gray = push.brush.source == .GrayTexture or push.brush.source == .GrayAtlasRect
    return finishPaint(push.brush, input.color * swizzleBc4(resolved, gray))
}

private func sampleBackdrop(push: BackdropPush, uv: F32x2)->F32x3
{
    let low  = 0.5 * push.texel
    let high = (push.sourceSize - 0.5) * push.texel
    let at   = Swag.min(Swag.max(uv, low), high)
    return sampleTexture(push.brush.texture, push.brush.sampler, at).rgb
}

private func gaussianBackdrop(push: BackdropPush, uv: F32x2)->F32x3
{
    let sigma       = Swag.max(push.radius / 3, 0.001)
    let variance    = 2 * sigma * sigma
    let reach       = cast(s32, Swag.ceil(push.radius))
    let axis: F32x2 = [push.mode == .GaussianHorizontal ? push.texel.x : 0,
                       push.mode == .GaussianVertical ? push.texel.y : 0]
    var sum:   F32x3
    var total: f32
    for tap in -reach to reach
    {
        let weight = Swag.exp(-cast(f32, tap * tap) / variance)
        sum   += sampleBackdrop(push, uv + axis * cast(f32, tap)) * weight
        total += weight
    }

    return sum / total
}

private func downsampleBackdrop(push: BackdropPush, uv: F32x2)->F32x3
{
    let delta = push.texel * push.radius
    let opposite: F32x2 = [delta.x, -delta.y]
    var sum   = sampleBackdrop(push, uv) * 4
    sum += sampleBackdrop(push, uv + delta)
    sum += sampleBackdrop(push, uv - delta)
    sum += sampleBackdrop(push, uv + opposite)
    sum += sampleBackdrop(push, uv - opposite)
    return sum / 8
}

private func upsampleBackdrop(push: BackdropPush, uv: F32x2)->F32x3
{
    let delta             = push.texel * push.radius
    let horizontal: F32x2 = [2 * delta.x, 0]
    let vertical:   F32x2 = [0, 2 * delta.y]
    let opposite:   F32x2 = [delta.x, -delta.y]
    var sum               = sampleBackdrop(push, uv - horizontal)
    sum += sampleBackdrop(push, uv + horizontal)
    sum += sampleBackdrop(push, uv - vertical)
    sum += sampleBackdrop(push, uv + vertical)
    sum += sampleBackdrop(push, uv + delta) * 2
    sum += sampleBackdrop(push, uv - delta) * 2
    sum += sampleBackdrop(push, uv + opposite) * 2
    sum += sampleBackdrop(push, uv - opposite) * 2
    return sum / 12
}

private func tintBackdrop(push: BackdropPush, uv: F32x2)->F32x3
{
    const Luminance: F32x3 = [0.2126, 0.7152, 0.0722]
    let source      = sampleBackdrop(push, uv)
    let luma        = Swag.vecDot(source, Luminance)
    let gray: F32x3 = [luma, luma, luma]
    let color       = gray + (source - gray) * push.saturation
    return color + (push.tint.rgb - color) * push.tint.a
}

#[Swag.Shader.Fragment]
func backdropFragment(input: RgbaVaryings, push: BackdropPush)->F32x4
{
    let uv = input.uv * push.sourceSize * push.texel
    var color: F32x3
    switch #complete push.mode
    {
    case .GaussianHorizontal, .GaussianVertical: color = gaussianBackdrop(push, uv)
    case .KawaseDown: color = downsampleBackdrop(push, uv)
    case .KawaseUp:   color = upsampleBackdrop(push, uv)
    case .Material:   color = tintBackdrop(push, uv)
    }

    // Captured framebuffer alpha can be scratch coverage. The background itself is opaque.
    let filtered: F32x4 = [saturateColor(color), 1]
    return finishPaint(push.brush, input.color * filtered)
}
