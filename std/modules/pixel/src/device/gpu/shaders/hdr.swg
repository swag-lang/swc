#global internal
#global namespace DeviceShaders
#global #[Swag.StrictSafety]

using Swag, Core.Math, Core.Math.Simd

// Converts HDR planes in a full-screen pass. Both input and output use top-first rows.

struct HdrPush
{
    levels:       F32x4         // Scale and offset of luma, then of chroma, for normalized samples.
    toCoded:      Matrix3x3     // Row-vector transform from luma and chroma to coded RGB.
    toSrgb:       Matrix3x3     // Row-vector transform from source light to linear sRGB at diffuse white.
    luminance:    [3] f32       // Luminance weights of the source primaries.
    luma:         u32           // Texture descriptor of the luma plane.
    chromaB:      u32           // Texture descriptor of the first chroma plane.
    chromaR:      u32           // Texture descriptor of the second chroma plane.
    opacity:      u32           // Texture descriptor of the opacity plane, when present.
    opacityScale: f32           // Scales the normalized opacity sample, or zero for an opaque picture.
    systemGamma:  f32           // HLG scene-to-display exponent, or zero for PQ.
    halfAxes:     u32           // Bit zero for half-width chroma, bit one for half-height chroma.
}

#assert(#sizeof(HdrPush) == 128)

struct HdrPoint
{
    #[Swag.Shader.Position]
    position: F32x4
}

#[Swag.Shader.Vertex]
func hdrVertex()->HdrPoint
{
    let index = Swag.Shader.vertexIndex()
    return {position: [index == 1 ? 3.0_f32 : -1.0_f32, index == 2 ? 3.0_f32 : -1.0_f32, 0, 1]}
}

private func pqLight(value: F32x3)->F32x3
{
    const Scale         = 32_f32 / 2523
    const Power         = 16384_f32 / 2610
    const Scales: F32x3 = [Scale, Scale, Scale]
    const Powers: F32x3 = [Power, Power, Power]
    let level = Swag.pow(value, Scales)
    const Zero: F32x3 = [0, 0, 0]
    let base = Swag.max(level - 0.8359375, Zero) / (18.8515625 - 18.6875 * level)
    return 10000 * Swag.pow(base, Powers)
}

private func hlgLight(value, weights: F32x3, systemGamma: f32)->F32x3
{
    let exponential = (Swag.exp((value - 0.55991073) / 0.17883277) + 0.28466892) / 12
    let scene       = Swag.vecSelect(value <= [0.5, 0.5, 0.5], value * value / 3, exponential)
    let luma        = Swag.vecDot(scene, weights)
    return luma > 0 ? scene * Swag.pow(luma, systemGamma - 1) : scene
}

private func hdrTransform(matrix: Matrix3x3, value: F32x3)->F32x3
{
    let red:   F32x3 = [matrix.m[0, 0], matrix.m[0, 1], matrix.m[0, 2]]
    let green: F32x3 = [matrix.m[1, 0], matrix.m[1, 1], matrix.m[1, 2]]
    let blue:  F32x3 = [matrix.m[2, 0], matrix.m[2, 1], matrix.m[2, 2]]
    return red * value.x + green * value.y + blue * value.z
}

private func encodeHdrSrgb(light: F32x3)->F32x3
{
    const Threshold     = 0.0031308_f32
    const Power         = 1_f32 / 2.4
    const Powers: F32x3 = [Power, Power, Power]
    let above = 1.055 * Swag.pow(light, Powers) - 0.055
    return Swag.vecSelect(light <= [Threshold, Threshold, Threshold], 12.92 * light, above)
}

#[Swag.Shader.Fragment]
func hdrFragment(push: HdrPush)->F32x4
{
    let place  = cast(S32x2, Swag.Shader.fragmentPosition().xy)
    let luma   = Swag.Shader.fetch(textureAt(push.luma), place).r * push.levels.x - push.levels.y
    let chroma = chromaAt(textureAt(push.chromaB), textureAt(push.chromaR), place, push.halfAxes) * push.levels.z - push.levels.w
    let coded  = saturateColor(hdrTransform(push.toCoded, [luma, chroma]))

    let weights: F32x3 = [push.luminance[0], push.luminance[1], push.luminance[2]]
    let source         = push.systemGamma > 0 ? hlgLight(coded, weights, push.systemGamma) : pqLight(coded)
    let light          = saturateColor(hdrTransform(push.toSrgb, source))
    let alpha          = push.opacityScale > 0 ? Swag.min(Swag.Shader.fetch(textureAt(push.opacity), place).r * push.opacityScale, 1) : 1
    return [encodeHdrSrgb(light), alpha]
}
