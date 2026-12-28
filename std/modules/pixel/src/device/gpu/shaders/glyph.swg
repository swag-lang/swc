#global internal
#global namespace DeviceShaders
#global #[Swag.StrictSafety]

using Swag, Core, Core.Math.Simd

struct GlyphVertex
{
    #[Swag.ShaderField(.Smooth, 0)]
    position: F32x2

    #[Swag.ShaderField(.Smooth, 1)]
    atlasUv: F32x2

    #[Swag.ShaderField(.Smooth, 2)]
    bgra: F32x4
}

struct GlyphVaryings
{
    #[Swag.ShaderField(.Position)]
    position: F32x4

    #[Swag.ShaderField(.Smooth, 0)]
    color: F32x4

    #[Swag.ShaderField(.Smooth, 1)]
    uv: F32x2

    #[Swag.ShaderField(.Smooth, 2)]
    path: F32x2

    #[Swag.ShaderField(.Smooth, 3)]
    atlasUv: F32x2
}

struct BitmapPush
{
    brush:   BrushPush
    atlas:   u32
    sampler: u32
    gamma:   f32
}

struct MsdfPush
{
    brush:         BrushPush
    atlas:         u32
    gamma:         f32
    range:         f32
    effects:       u32
    effectsBuffer: u32
    effectsIndex:  u32
}

struct GlyphEffects
{
    outlineColor: F32x4
    glowColor:    F32x4
    faceDilate:   f32
    faceSoftness: f32
    outlineWidth: f32
    glowOffset:   f32
    glowInner:    f32
    glowOuter:    f32
    glowPower:    f32
    bevel:        f32
}

#[Swag.Shader(.Vertex)]
func glyphVertex(#[Swag.StageInput] vertex: GlyphVertex, push: BrushPush)->GlyphVaryings
{
    return {
        position: clipPosition(push.transform, vertex.position),
        color: vertex.bgra.zyxw,
        uv: textureCoordinates(push.mapping, vertex.position),
        path: vertex.position,
        // The font cache maintains a bottom-up atlas, including its dirty rectangles.
        atlasUv: [vertex.atlasUv.x, 1 - vertex.atlasUv.y]}
}

#[Swag.Shader(.Fragment)]
func bitmapFragment(input: GlyphVaryings, push: BitmapPush)->F32x4
{
    let coverage = sampleTexture(push.atlas, push.sampler, input.atlasUv).r
    var color    = input.color * sampleBrush(push.brush, input.path, input.uv)
    color.w *= Swag.pow(coverage, push.gamma)
    return finishPaint(push.brush, color)
}

private func medianDistance(value: F32x3)->f32
{
    return Swag.max(Swag.min(value.r, value.g), Swag.min(Swag.max(value.r, value.g), value.b))
}

private func sampleDistanceField(atlas: *const Swag.Gpu.Texture2D, size: S32x2, uv: F32x2)->F32x4
{
    const MinUv: F32x2 = [0, 0]
    const MaxUv: F32x2 = [1, 1]
    const First: S32x2 = [0, 0]

    // Manual bilinear sampling keeps the precision of the distance and bevel after scaling.
    let point: F32x2 = Swag.min(Swag.max(uv, MinUv), MaxUv) * cast(F32x2, size) - 0.5
    let floor        = Swag.floor(point)
    let weight       = point - floor
    let texel        = cast(S32x2, floor)
    let low          = Swag.min(Swag.max(texel, First), size - 1)
    let high         = Swag.min(Swag.max(texel + 1, First), size - 1)
    let a            = Swag.Gpu.fetch(atlas, low)
    let b            = Swag.Gpu.fetch(atlas, [high.x, low.y])
    let c            = Swag.Gpu.fetch(atlas, [low.x, high.y])
    let d            = Swag.Gpu.fetch(atlas, high)

    return blendTexels(a, b, c, d, weight)
}

private func glyphCoverage(atlas: *const Swag.Gpu.Texture2D, size: S32x2, uv: F32x2, range: f32)->f32
{
    let distance = medianDistance(sampleDistanceField(atlas, size, uv).rgb)
    return clampUnit((distance - 0.5) * range + 0.5)
}

private func bevelColor(atlas: *const Swag.Gpu.Texture2D, size: S32x2, uv: F32x2, sd, range, bevel: f32, color: F32x3)->F32x3
{
    // At a positive-height Vulkan viewport both screen derivatives already point right and down.
    let dx              = sampleDistanceField(atlas, size, uv + Swag.Gpu.dFdx(uv)).a - sd
    let dy              = sampleDistanceField(atlas, size, uv + Swag.Gpu.dFdy(uv)).a - sd
    let gradient: F32x2 = [dx, dy]
    let length          = Swag.vecLength(gradient)
    let strength        = Math.smoothstep(0, 0.6 / range, length)
    const UpperLeft: F32x2 = [-0.70710678118, -0.70710678118]
    let light = length > 1e-6_f32 ? Swag.vecDot(gradient / length, UpperLeft) : 0
    return color * Swag.min(Swag.max(1 + bevel * light * strength, 0.25), 1.75)
}

private func effectColor(effect: GlyphEffects, atlas: *const Swag.Gpu.Texture2D, size: S32x2, uv: F32x2, range: f32, face: F32x4)->F32x4
{
    let field     = sampleDistanceField(atlas, size, uv)
    let median    = medianDistance(field.rgb)
    let distance  = field.a
    let softness  = effect.faceSoftness * range
    let edgeWidth = Swag.max(1, softness)
    let faceEdge  = 0.5 - effect.faceDilate
    let outerEdge = faceEdge - effect.outlineWidth

    // The true SDF in alpha has no corner rays and covers the outline, glow and softened face.
    let faceDistance = median + (distance - median) * clampUnit(softness - 1)
    let faceOpacity  = clampUnit((faceDistance - faceEdge) * range / edgeWidth + 0.5) * face.a
    let outline      = clampUnit((distance - outerEdge) * range / edgeWidth + 0.5) * effect.outlineColor.a
    let shapeAlpha   = faceOpacity + outline * (1 - faceOpacity)
    let rgb          = effect.bevel > 0 ? bevelColor(atlas, size, uv, distance, range, effect.bevel, face.rgb) : face.rgb
    let shape        = shapeAlpha > 0.0001_f32 ? (rgb * faceOpacity + effect.outlineColor.rgb * outline * (1 - faceOpacity)) / shapeAlpha : rgb

    var glow: f32
    if effect.glowColor.a > 0
    {
        let delta   = Swag.abs(distance - (0.5 - effect.glowOffset))
        let falloff = 1 - Math.smoothstep(effect.glowInner, effect.glowOuter, delta)
        glow = Swag.pow(clampUnit(falloff), Swag.max(effect.glowPower, 0.0001_f32)) * effect.glowColor.a
    }

    let alpha  = shapeAlpha + glow * (1 - shapeAlpha)
    let output = alpha > 0.0001_f32 ? (shape * shapeAlpha + effect.glowColor.rgb * glow * (1 - shapeAlpha)) / alpha : shape
    return [output, alpha]
}

#[Swag.Shader(.Fragment)]
func msdfFragment(input: GlyphVaryings, push: MsdfPush)->F32x4
{
    let atlas     = textureAt(push.atlas)
    let size      = Swag.Gpu.extent(atlas)
    let units     = push.range / cast(F32x2, size)
    let footprint = Swag.Gpu.fwidth(input.atlasUv)
    let range     = Swag.max(0.5 * (units.x / footprint.x + units.y / footprint.y), 1)
    var color     = input.color * sampleBrush(push.brush, input.path, input.uv)

    if push.effects != 0
    {
        let effects = Swag.Gpu.readBuffer!{GlyphEffects}(DescriptorSet, BufferBinding, push.effectsBuffer)
        return finishPaint(push.brush, effectColor(effects[push.effectsIndex], atlas, size, input.atlasUv, range, color))
    }

    // Four samples across the pixel footprint keep minified glyph edges clean.
    let offset        = footprint * 0.25
    let across: F32x2 = [offset.x, -offset.y]
    let a             = glyphCoverage(atlas, size, input.atlasUv - offset, range)
    let b             = glyphCoverage(atlas, size, input.atlasUv + across, range)
    let c             = glyphCoverage(atlas, size, input.atlasUv - across, range)
    let d             = glyphCoverage(atlas, size, input.atlasUv + offset, range)
    color.w *= Swag.pow((a + b + c + d) * 0.25, push.gamma)
    return finishPaint(push.brush, color)
}
