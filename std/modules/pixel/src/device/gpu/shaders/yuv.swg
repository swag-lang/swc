#global internal
#global namespace DeviceShaders
#global #[Swag.StrictSafety]

using Swag, Core.Math.Simd

const NoOpacityPlane = 0xFFFF_FFFF_u32

struct YuvSampling
{
    lumaRed:       F32x4
    green:         F32x4
    chromaB:       u32
    chromaR:       u32
    opacity:       u32 = NoOpacityPlane
    chromaSampler: u32
}

struct YuvPush
{
    brush:  BrushPush
    planes: YuvSampling
}

struct UnpackYuvPush
{
    planes:   YuvSampling
    luma:     u32
    halfAxes: u32
}

private func yuvRgb(planes: YuvSampling, luma: f32, chroma: F32x2)->F32x3
{
    // Use Pixel's fixed-point conversion coefficients for the current video matrix and range.
    let c    = Swag.max(luma - planes.lumaRed.x, 0) * planes.lumaRed.y
    let d    = chroma.x - 128
    let e    = chroma.y - 128
    let side = c * planes.green.z + planes.green.w
    return [side + planes.lumaRed.z * e, c + planes.green.x * d + planes.green.y * e + 128, side + planes.lumaRed.w * d]
}

private func sampleYuv(push: YuvPush, uv: F32x2)->F32x4
{
    let lumaSize       = Swag.Shader.extent(textureAt(push.brush.texture))
    let chromaSize     = Swag.Shader.extent(textureAt(push.planes.chromaB))
    let covered: F32x2 = [
        cast(f32, chromaSize.x < lumaSize.x ? 2 * chromaSize.x : lumaSize.x),
        cast(f32, chromaSize.y < lumaSize.y ? 2 * chromaSize.y : lumaSize.y)]

    // A subsampled chroma texel covers two luma samples, including the final odd edge.
    let chromaUv = uv * cast(F32x2, lumaSize) / covered
    let luma     = sampleTexture(push.brush.texture, push.brush.sampler, uv).r * 255
    let cb       = sampleTexture(push.planes.chromaB, push.planes.chromaSampler, chromaUv).r
    let cr       = sampleTexture(push.planes.chromaR, push.planes.chromaSampler, chromaUv).r
    let rgb      = saturateColor(yuvRgb(push.planes, luma, [cb * 255, cr * 255]) / (256 * 255))
    var alpha    = 1_f32
    if push.planes.opacity != NoOpacityPlane
    {
        alpha = sampleTexture(push.planes.opacity, push.brush.sampler, uv).r
    }

    return [rgb, alpha]
}

#[Swag.Shader.Fragment]
func yuvFragment(input: RgbaVaryings, push: YuvPush)->F32x4
{
    return finishPaint(push.brush, input.color * sampleYuv(push, input.uv))
}

#[Swag.Shader.Fragment]
func yuvCoverageFragment(input: CoverageVaryings, push: YuvPush)->F32x4
{
    return finishCoverage(input.coverage, push.brush, input.color * sampleYuv(push, input.uv))
}

#[Swag.Shader.Fragment]
func unpackYuvFragment(push: UnpackYuvPush)->F32x4
{
    let at     = cast(S32x2, Swag.Shader.fragmentPosition().xy)
    let luma   = Swag.Shader.fetch(textureAt(push.luma), at).r
    let chroma = chromaAt(textureAt(push.planes.chromaB), textureAt(push.planes.chromaR), at, push.halfAxes)
    let rgb    = yuvRgb(push.planes, Swag.floor(luma * 255 + 0.5), Swag.floor(chroma * 255 + 0.5))
    var alpha  = 1_f32
    if push.planes.opacity != NoOpacityPlane
    {
        alpha = Swag.Shader.fetch(textureAt(push.planes.opacity), at).r
    }

    return [saturateColor(Swag.floor(rgb / 256) / 255), alpha]
}
