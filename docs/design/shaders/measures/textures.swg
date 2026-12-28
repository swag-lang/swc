// Shaders of Prism that read other textures than images of two dimensions, whose comments explain them: the integration of
// `volumetricfog.comp`, `hzb.comp` for the occlusion, `specular.frag`, `sceneresolve.frag` and the shadows of `lights.glsl`.
using Swag

alias F32x2  = #simd [2] f32
alias F32x3  = #simd [3] f32
alias F32x4  = #simd [4] f32
alias S32x2  = #simd [2] s32
alias S32x3  = #simd [3] s32
alias U32x2  = #simd [2] u32
alias U32x4  = #simd [4] u32
alias Matrix = [4] F32x4

struct ScreenView
{
    viewProjection, inverseViewProjection, view, inverseView, previousViewProjection: Matrix
    projection, viewport, jitter, camera, exposure: F32x4
    samplers: U32x4
    lens:     F32x4
}

const Pi = 3.14159265358979_f32

func dot2(a, b: F32x2)->f32        => a.x * b.x + a.y * b.y
func clamp(x, low, high: f32)->f32 => Swag.min(Swag.max(x, low), high)
func normalize(v: F32x3)->F32x3    => v * (1 / Swag.sqrt(Swag.vecDot(v, v)))
func cross(a, b: F32x3)->F32x3     => a.yzx * b.zxy - a.zxy * b.yzx

// ------------------------------------------------------------------------------------------------
// Volumetric fog

struct FogPush
{
    view, source, destination, slices: u32
    size:  U32x2
    far:   f32
    reach: u32
}

func linearDepth(view: *const ScreenView, d: f32)->f32
{
    return view.lens.y != 0 ? view.lens.x + d * view.lens.y : view.projection.w / (d * 2 - 1 + view.projection.z)
}

func fogViewRay(view: *const ScreenView, uv: F32x2)->F32x3
{
    if view.lens.y != 0
    {
        return [0, 0, -1]
    }

    let at = (uv * 2 - 1) / view.projection.xy
    return [at.x, at.y, -1]
}

func fogSliceDepth(s, slices, near, far: f32)->f32 => near * Swag.exp(s / slices * Swag.log(far / near))

#[Swag.Shader.Compute(8, 8)]
func integrateFog(push: FogPush)
{
    let column = Shader.globalInvocationId().xy
    if Swag.vecAny(column >= push.size)
    {
        return
    }

    let view         = Shader.readBuffer!{ScreenView}(0, 2, push.view)[0]
    let near         = Swag.max(linearDepth(ref view, 0), push.far * 1e-2)
    let slices       = cast(f32, push.slices)
    let place        = cast(S32x2, column)
    let visible      = Shader.fetch(Shader.texture2D(0, 0, push.reach), place).x
    let ray          = fogViewRay(ref view, (cast(F32x2, column) + 0.5) / cast(F32x2, push.size))
    let rayLength    = Swag.sqrt(Swag.vecDot(ray, ray))
    let source       = Shader.texture3D(0, 0, push.source)
    let destination  = Shader.image3D(0, 3, push.destination, .Rgba16F)
    var light: F32x3 = [0, 0, 0]
    var transmitted  = 1.0_f32
    var start        = near
    var z            = 0_u32
    while z < push.slices and start <= visible
    {
        let at: S32x3  = [place.x, place.y, cast(s32, z)]
        let cell       = Shader.fetch(source, at)
        let end        = fogSliceDepth(cast(f32, z + 1), slices, near, push.far)
        let extinction = Swag.max(cell.w, 1e-7)
        let length     = (end - start) * rayLength
        let optical    = extinction * length
        let segment    = Swag.exp(-optical)
        let integral   = optical < 0.001 ? length * (1 - 0.5 * optical) : (1 - segment) / extinction
        light       += transmitted * cell.xyz * integral
        transmitted *= segment
        start       = end
        Shader.store(destination, at, fogTexel(light, transmitted))
        z += 1
    }

    while z < push.slices
    {
        Shader.store(destination, [place.x, place.y, cast(s32, z)], fogTexel(light, transmitted))
        z += 1
    }
}

func fogTexel(light: F32x3, transmitted: f32)->F32x4
{
    let kept = Swag.min(light, 65504)
    return [kept.x, kept.y, kept.z, transmitted]
}

// ------------------------------------------------------------------------------------------------
// Pyramid of depths

struct PyramidPush
{
    view, depth, source: u32
    destination:         [4] u32
    linear:              u32
    level, levels:       u32
    sourceSize, size:    U32x2
    samples:             u32
    sampler:             u32
}

groupshared var Tile: [8, 8] F32x2

func corner(i: s32)->S32x2 => [i & 1, i >> 1]

func pixelDepths(push: *const PyramidPush, texel: S32x2)->F32x2
{
    if push.samples <= 1
    {
        var depth = Shader.fetch(Shader.texture2D(0, 0, push.depth), texel).x
        if push.linear != 0
        {
            let texels = Shader.buffer!{U32x2}(0, 2, push.linear)
            let bits   = texels[cast(u32, texel.y) * push.sourceSize.x + cast(u32, texel.x)].y
            if bits != 0xFFFF_FFFF
            {
                depth = Swag.min(depth, cast #bit(f32, bits))
            }
        }

        return [depth, depth]
    }

    var result: F32x2 = [1, 0]
    for i in cast(s32, push.samples)
    {
        let depth = Shader.fetch(Shader.texture2DMultisampled(0, 0, push.depth), texel, i).x
        result = [Swag.min(result.x, depth), Swag.max(result.y, depth)]
    }

    return result
}

#[Swag.Shader.Compute(8, 8)]
func buildPyramid(push: PyramidPush)
{
    let cell           = cast(S32x2, Shader.globalInvocationId().xy)
    let isInside       = Swag.vecAll(cast(U32x2, cell) < push.size)
    let last           = cast(S32x2, push.sourceSize) - 1
    var reduced: F32x2 = [1, 0]
    if isInside and push.level == 0
    {
        for i in 4_s32
        {
            let depths = pixelDepths(ref push, Swag.min(cell * 2 + corner(i), last))
            reduced = [Swag.min(reduced.x, depths.x), Swag.max(reduced.y, depths.y)]
        }
    }
    else if isInside
    {
        for i in 4_s32
        {
            let texel = Swag.min(cell * 2 + corner(i), last)
            let below = Shader.load(Shader.image2D(0, 3, push.source, .Rg32F), texel).xy
            reduced = [Swag.min(reduced.x, below.x), Swag.max(reduced.y, below.y)]
        }
    }

    if push.levels == 0
    {
        return
    }

    if isInside
    {
        Shader.store(Shader.image2D(0, 3, push.destination[0], .Rg32F), cell, [reduced.x, reduced.y, 0, 0])
    }

    let local = Shader.localInvocationId().xy
    Tile[local.y, local.x] = reduced
    for level in 1_u32 until push.levels
    {
        Shader.workgroupBarrier()
        let half = 1_u32 << (level - 1)
        let mask = 2 * half - 1
        if isInside and (local.x | local.y) & mask == 0
        {
            let b = Tile[local.y, local.x + half]
            let c = Tile[local.y + half, local.x]
            let d = Tile[local.y + half, local.x + half]
            reduced = [Swag.min(Swag.min(reduced.x, b.x), Swag.min(c.x, d.x)), Swag.max(Swag.max(reduced.y, b.y), Swag.max(c.y, d.y))]
            Tile[local.y, local.x] = reduced
            Shader.store(Shader.image2D(0, 3, push.destination[level], .Rg32F), cell >> cast(s32, level), [reduced.x, reduced.y, 0, 0])
        }
    }
}

// ------------------------------------------------------------------------------------------------
// Light of the surroundings

struct FilterPush
{
    face, samples, sourceSize, unused: s32
    params: F32x4
    source: U32x2
}

func cubeDirection(face: s32, uv: F32x2)->F32x3
{
    if face == 0
    {
        return [1, -uv.y, -uv.x]
    }

    if face == 1
    {
        return [-1, -uv.y, uv.x]
    }

    if face == 2
    {
        return [uv.x, 1, uv.y]
    }

    if face == 3
    {
        return [uv.x, -1, -uv.y]
    }

    return face == 4 ? [uv.x, -uv.y, 1] : [-uv.x, -uv.y, -1]
}

func distributionGgx(nh, alpha: f32)->f32
{
    let a = nh * alpha
    let f = (1 - nh) * (1 + nh) + a * a
    let d = alpha / f
    return d * d / Pi
}

func ggxSample(index, count: s32, frame: [3] F32x3, roughness: f32)->F32x4
{
    let xi: F32x2 = [cast(f32, index) / cast(f32, count), cast(f32, Shader.reverseBits(cast(u32, index))) * 2.3283064365386963e-10]
    let alpha     = roughness * roughness
    let cosTheta  = clamp(Swag.sqrt((1 - xi.y) / (1 + (alpha * alpha - 1) * xi.y)), 0, 1)
    let sinTheta  = Swag.sqrt(1 - cosTheta * cosTheta)
    let phi       = 2 * Pi * xi.x
    let h         = normalize(frame[0] * (sinTheta * Swag.cos(phi)) + frame[1] * (sinTheta * Swag.sin(phi)) + frame[2] * cosTheta)
    return [h.x, h.y, h.z, distributionGgx(cosTheta, alpha) / 4]
}

#[Swag.Shader.Fragment]
func filterSpecular(push: FilterPush)->F32x4
{
    let source     = Shader.textureCube(0, 0, push.source.x)
    let sampler    = Shader.sampler(0, 1, push.source.y)
    let sourceSize = cast(f32, push.sourceSize)
    let roughness  = push.params.x
    let n          = normalize(cubeDirection(push.face, Shader.fragmentPosition().xy / push.params.z * 2 - 1))
    if roughness == 0
    {
        let color = Shader.sampleLevel(source, sampler, n, push.params.y)
        return [color.x, color.y, color.z, 1]
    }

    var bitangent: F32x3 = [0, 1, 0]
    let up = n.y
    if 1 - Swag.abs(up) <= 1e-7
    {
        bitangent = [0, 0, up > 0 ? 1.0_f32 : -1.0]
    }

    let tangent          = normalize(cross(bitangent, n))
    let frame: [3] F32x3 = [tangent, cross(n, tangent), n]
    var color: F32x3     = [0, 0, 0]
    var weight           = 0.0_f32
    for i in push.samples
    {
        let h  = ggxSample(i, push.samples, frame, roughness)
        let l  = normalize(2 * Swag.vecDot(h.xyz, n) * h.xyz - n)
        let nl = Swag.vecDot(n, l)
        if nl > 0
        {
            let lod = 0.5 * Swag.log2(6 * sourceSize * sourceSize / (cast(f32, push.samples) * h.w)) - 1
            color  += Shader.sampleLevel(source, sampler, l, lod).xyz * nl
            weight += nl
        }
    }

    let result = weight > 0 ? color / weight : color / cast(f32, push.samples)
    return [result.x, result.y, result.z, 1]
}

// ------------------------------------------------------------------------------------------------
// Samples of a pixel

struct ResolvePush
{
    samples: u32
}

#[Swag.Shader.Fragment]
func resolveSamples(push: ResolvePush)->F32x4
{
    const Luminance: F32x3 = [0.2126, 0.7152, 0.0722]
    let source          = Shader.texture2DMultisampled(0, 0, push.samples)
    let texel           = cast(S32x2, Shader.fragmentPosition().xy)
    let count           = cast(s32, Shader.sampleCount(source))
    var weighted: F32x4 = [0, 0, 0, 0]
    var coverage        = 0.0_f32
    for i in count
    {
        let value       = Swag.min(Shader.fetch(source, texel, i), 65504)
        let alpha       = clamp(value.w, 0, 1)
        let luma        = Swag.max(Swag.vecDot(value.xyz, Luminance), 0)
        let weight      = alpha > 0 ? alpha / (alpha + luma) : 0
        let part: F32x4 = [value.x, value.y, value.z, alpha]
        weighted += part * weight
        coverage += alpha
    }

    coverage /= cast(f32, count)
    if weighted.w <= 0
    {
        return [0, 0, 0, 0]
    }

    let color = weighted.xyz / weighted.w * coverage
    return [color.x, color.y, color.z, coverage]
}

// ------------------------------------------------------------------------------------------------
// Soft shadow

struct ShadowPush
{
    receiver:      F32x4
    slope, offset: F32x2
    atlas, comparer, clamped: u32
    size:          f32
}

struct ShadowVarying
{
    at: F32x3
}

const ShadowDisk: [16] F32x2 = [
    [0.176777, 0.000000], [-0.225772, 0.206826],
    [0.034558, -0.393771], [0.284571, 0.371173],
    [-0.522223, -0.092374], [0.494695, -0.314685],
    [-0.165466, 0.615525], [-0.315561, -0.607594],
    [0.684642, 0.250030], [-0.712256, 0.294009],
    [0.343355, -0.733729], [0.253730, 0.808932],
    [-0.764746, -0.443186], [0.897134, -0.197232],
    [-0.547507, 0.778772], [-0.126487, -0.976090]]

func compareShadow(push: *const ShadowPush, uv: F32x2, receiver: F32x3)->f32
{
    let atlas = Shader.texture2D(0, 0, push.atlas)
    let slope = push.slope
    if Swag.vecAll(slope == [0.0_f32, 0.0])
    {
        return Shader.sampleCompare(atlas, Shader.sampler(0, 1, push.comparer), uv, receiver.z)
    }

    let position       = uv * push.size - 0.5
    let base           = Swag.floor(position)
    let f              = position - base
    let depth          = Shader.gather(atlas, Shader.sampler(0, 1, push.clamped), (base + 1) / push.size)
    let first          = receiver.z + dot2(slope, (uv - receiver.xy) * push.size - f)
    let rises:   F32x4 = [slope.y, slope.x + slope.y, slope.x, 0]
    let weights: F32x4 = [(1 - f.x) * f.y, f.x * f.y, f.x * (1 - f.y), (1 - f.x) * (1 - f.y)]
    let one:     F32x4 = [1, 1, 1, 1]
    return Swag.vecDot(Swag.vecSelect(depth < rises + first, one * 0, one), weights)
}

#[Swag.Shader.Fragment]
func softShadow(#[Swag.Shader.StageInput] input: ShadowVarying, push: ShadowPush)->f32
{
    var sum = 0.0_f32
    for offset in ShadowDisk
    {
        sum += compareShadow(ref push, input.at.xy + offset * push.offset, input.at)
    }

    return sum / 16
}
