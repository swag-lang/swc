#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The passes that prepare the maps of an environment, after the Khronos glTF Sample Viewer (source/shaders/ibl_filtering.frag).

// The push constants of a filter pass.
struct FilterPush
{
    face:       s32     // Cube face drawn.
    samples:    s32
    sourceSize: s32     // Size of a face of the source.
    output:     Texels!{.Rgba32F}     // Image that the projection of a cube writes.
    roughness:  f32
    level:      f32             // Level of the source that a mirror or the projection reads.
    size:       f32             // Size of the level or of the table drawn.
    largest:    f32             // Largest value written.
    source:     u32             // Table entry of the image read, a cube or not,
    sampler:    SamplerSlot     // and its sampler.
}

private func sampleSource(push: *const FilterPush, direction: F32x3, level: f32)->F32x3
{
    return SampledCube{push.source}.sample(push.sampler, direction, level).xyz
}

// Returns the direction through point `uv` of cube face `face`, with `uv` from -1 to 1 along the coordinates of the face: the face
// selection used by the graphics APIs, inverted.
private func cubeDirection(face: s32, uv: F32x2)->F32x3
{
    switch face
    {
    case 0:  return [1, -uv.y, -uv.x]
    case 1:  return [-1, -uv.y, uv.x]
    case 2:  return [uv.x, 1, uv.y]
    case 3:  return [uv.x, -1, -uv.y]
    case 4:  return [uv.x, -uv.y, 1]
    default: return [-uv.x, -uv.y, -1]
    }
}

// Returns the direction of the fragment on the face drawn. The first row of the level is the row of `t` zero on every backend.
private func drawnDirection(push: *const FilterPush)->F32x3
{
    return normalize(cubeDirection(push.face, Swag.Shader.fragmentPosition().xy / push.size * 2 - 1))
}

// Returns point `index` of the `count` points of Hammersley.
private func hammersley(index, count: s32)->F32x2
{
    return [cast(f32, index) / cast(f32, count), cast(f32, Swag.Shader.reverseBits(cast(u32, index))) * 2.3283064365386963e-10]
}

// Returns the direction of the lobe around Z at an angle of `turn` revolutions.
private func aroundZ(turn, sinTheta, cosTheta: f32)->F32x3
{
    let phi = 2 * Pi * turn
    return [sinTheta * Swag.cos(phi), sinTheta * Swag.sin(phi), cosTheta]
}

// Two axes that make a frame with a normal.
private struct TangentFrame { tangent, bitangent, normal: F32x3 }

private func tangentFrame(normal: F32x3)->TangentFrame
{
    let up: F32x3 = 1 - Swag.abs(normal.y) <= 1e-7 ? [0, 0, normal.y > 0 ? 1.0_f32 : -1.0] : [0, 1, 0]
    let tangent   = normalize(Swag.vecCross(up, normal))
    return {tangent, Swag.vecCross(normal, tangent), normal}
}

impl TangentFrame
{
    mtd const place(local: F32x3)->F32x3 => normalize(.tangent * local.x + .bitangent * local.y + .normal * local.z)
}

private func mirrored(direction, half: F32x3)->F32x3 => normalize(half * (2 * Swag.vecDot(direction, half)) - direction)

// Returns GGX half vector `index` of `count` around Z.
private func ggxHalf(index, count: s32, alpha: f32)->F32x3
{
    let xi       = hammersley(index, count)
    let cosTheta = clamp(Swag.sqrt((1 - xi.y) / (1 + (alpha * alpha - 1) * xi.y)), 0.0_f32, 1.0_f32)
    return aroundZ(xi.x, Swag.sqrt(1 - cosTheta * cosTheta), cosTheta)
}

// Returns the level that a sample of density `density` reads: one below the one whose texel covers its solid angle.
//
// A texel of the full width blurs the lobe by as much again as a sample stands for, a bias that only falls as 1 / samples; the
// Hammersley points are stratified, so the narrower footprint leaves no gaps where the radiance is smooth. Two levels below, a small
// bright sun shows between the samples. Against the converged integral, 256 samples read this way err less than 1024 read at the
// full footprint.
private func footprintLevel(push: *const FilterPush, density: f32)->f32
{
    let size = cast(f32, push.sourceSize)
    return 0.5 * Swag.log2(6 * size * size / (cast(f32, push.samples) * density)) - 1
}

// Draws one face of a radiance cube from an equirectangular image whose first row is the zenith and whose center column looks toward
// +X, as the glTF Sample Viewer reads panoramas.
#[Swag.Shader.Fragment]
func projectPanorama(given: FilterPush)->F32x4
{
    let push      = ref given
    let d         = drawnDirection(push)
    let uv: F32x2 = [0.5 + Swag.atan2(d.z, d.x) / (2 * Pi), Swag.acos(clamp(d.y, -1.0_f32, 1.0_f32)) / Pi]

    // Values beyond the range of the format of the cube would become infinite.
    return withAlpha(Swag.min(Sampled{push.source}.sample(push.sampler, uv).xyz, splat3(push.largest)), 1)
}

// Prefilters one face of one level of a specular cube: the radiance of the source cube, mipmapped, convolved with the GGX lobe of the
// roughness of the level for a view along the normal. Samples that stand for a larger solid angle read a smaller mip of the source
// (filtered importance sampling, Colbert and Krivanek 2007).
#[Swag.Shader.Fragment]
func filterSpecular(given: FilterPush)->F32x4
{
    let push = ref given
    let n    = drawnDirection(push)

    // A mirror reflects the source as is, read at the level of the size drawn.
    if push.roughness == 0
    {
        return withAlpha(sampleSource(push, n, push.level), 1)
    }

    let alpha = push.roughness * push.roughness
    let frame = tangentFrame(n)
    var color:  F32x3
    var weight: f32
    for i in push.samples
    {
        let local   = ggxHalf(i, push.samples, alpha)
        let density = distributionGgx(alpha, local.z) / 4
        let l       = mirrored(n, frame.place(local))
        let nl      = Swag.vecDot(n, l)
        if nl > 0
        {
            color  += sampleSource(push, l, footprintLevel(push, density)) * nl
            weight += nl
        }
    }

    return withAlpha(color / (weight > 0 ? weight : cast(f32, push.samples)), 1)
}

// Prefilters one face of one level of a sheen cube: the radiance of the source cube, mipmapped, convolved with the "Charlie" sheen
// lobe of the roughness of the level for a view along the normal, with filtered importance sampling as the specular cube.
//
// With the view along the normal, a half vector reflects it above the horizon only within 45 degrees of the normal, and the lobe
// peaks at grazing half vectors: sampled whole, as the Sample Viewer samples it, it wastes most samples below the horizon (all but 2%
// at a sheen roughness of a third). The half vectors are drawn from the lobe truncated at 45 degrees instead, so that every sample
// counts, and each one reads the radiance one level finer than its footprint, as the specular samples do.
#[Swag.Shader.Fragment]
func filterSheen(given: FilterPush)->F32x4
{
    // Sine of the widest half vector that reflects the normal above the horizon.
    const MaxSinTheta = 0.70710678_f32

    let push      = ref given
    let roughness = Swag.max(push.roughness, 1e-3)
    let alpha     = roughness * roughness
    let n         = drawnDirection(push)
    let frame     = tangentFrame(n)

    // The share of the lobe within `MaxSinTheta`, which divides the density of the truncated lobe.
    let exponent = alpha / (2 * alpha + 1)
    let share    = Swag.max(Swag.pow(MaxSinTheta, 1 / exponent), 1e-30)
    var color:  F32x3
    var weight: f32
    for i in push.samples
    {
        // Half vectors follow the Charlie distribution: sin(theta) = xi ^ (alpha / (2 alpha + 1)), scaled to the truncated lobe.
        let xi       = hammersley(i, push.samples)
        let sinTheta = MaxSinTheta * Swag.pow(xi.y, exponent)
        let cosTheta = Swag.sqrt(Swag.max(1 - sinTheta * sinTheta, 0))
        let l        = mirrored(n, frame.place(aroundZ(xi.x, sinTheta, cosTheta)))
        let nl       = Swag.vecDot(n, l)
        if nl > 0
        {
            let density = charlieDistribution(roughness, cosTheta) / (4 * share)
            color  += sampleSource(push, l, Swag.max(footprintLevel(push, Swag.max(density, 1e-6)), 0)) * nl
            weight += nl
        }
    }

    return withAlpha(weight > 0 ? color / weight : splat3(0), 1)
}

// Returns the solid angle of the area of a face from its center to point (x, y).
private func areaElement(x, y: f32)->f32 => Swag.atan2(x * y, Swag.sqrt(x * x + y * y + 1))

// A texel of a face of the cube that is projected on the spherical harmonics.
private struct CubeTexel
{
    direction:  F32x3
    solidAngle: f32
}

private func cubeTexel(face, x, y, size: s32)->CubeTexel
{
    let step         = 2 / cast(f32, size)
    let first: F32x2 = [cast(f32, x) * step - 1, cast(f32, y) * step - 1]
    let last         = first + step
    return {normalize(cubeDirection(face, (first + last) * 0.5)),
            areaElement(first.x, first.y) - areaElement(first.x, last.y) - areaElement(last.x, first.y) + areaElement(last.x, last.y)}
}

// Clamped cosine convolution over pi: one for band zero, 2/3 for band one, 1/4 for band two.
private func bandShare(index: u32)->f32 => index == 0 ? 1.0_f32 : index < 4 ? 2.0_f32 / 3 : 0.25

// Projects the radiance of a cube on the nine real spherical harmonics of bands zero to two, one coefficient per fragment of a row of
// nine texels. Each texel of the level read weighs its exact solid angle. The coefficient is then convolved with the clamped cosine
// and divided by pi, so that `EnvironmentLight.diffuse` returns the radiance that a white Lambertian surface reflects.
#[Swag.Shader.Fragment]
func projectIrradiance(given: FilterPush)->F32x4
{
    let push  = ref given
    let index = cast(u32, Swag.Shader.fragmentPosition().x)
    let size  = push.sourceSize
    var sum: F32x3
    for face in 6_s32
    {
        for y in size
        {
            for x in size
            {
                let texel = cubeTexel(face, x, y, size)
                sum += sampleSource(push, texel.direction, push.level) * (sphericalHarmonic(index, texel.direction) * texel.solidAngle)
            }
        }
    }

    return withAlpha(sum * bandShare(index), 1)
}

private groupshared var PartialSums: [9 * 64] F32x3

// Projects the radiance of a cube as [[projectIrradiance]] does, all the coefficients at once.
//
// One group owns the complete projection. Each lane samples a disjoint subsequence of the cube, sharing each sample across the nine
// coefficients.
#[Swag.Shader.Compute(64)]
func projectIrradianceCube(given: FilterPush)
{
    let push = ref given
    let lane = Swag.Shader.localInvocationIndex()
    let size = push.sourceSize
    let area = size * size
    var sums: [9] F32x3
    var at   = cast(s32, lane)
    while at < 6 * area
    {
        let texel    = cubeTexel(at / area, at % size, (at / size) % size, size)
        let radiance = sampleSource(push, texel.direction, push.level) * texel.solidAngle
        for i in 9_u32
        {
            sums[i] += radiance * sphericalHarmonic(i, texel.direction)
        }

        at += 64
    }

    for i in 9_u32
    {
        PartialSums[i * 64 + lane] = sums[i]
    }

    var stride = 32_u32
    while stride
    {
        Swag.Shader.workgroupBarrier()
        if lane < stride
        {
            for i in 9_u32
            {
                PartialSums[i * 64 + lane] += PartialSums[i * 64 + lane + stride]
            }
        }

        stride /= 2
    }

    Swag.Shader.workgroupBarrier()
    if lane < 9
    {
        Swag.Shader.store(push.output.image(), [cast(s32, lane), 0], withAlpha(PartialSums[lane * 64] * bandShare(lane), 1))
    }
}

// Integrates the split-sum tables, for the cosine between view and normal along `s` and the perceptual roughness along `t`, after the
// glTF Sample Viewer (https://bruop.github.io/ibl):
// - red and green: the scale and the bias the GGX lobe applies to F0, with the height-correlated Smith visibility, by GGX importance
//   sampling;
// - blue: unused, zero;
// - alpha: the directional albedo of the "Charlie" sheen lobe with the visibility of Estevez and Kulla, which scales the prefiltered
//   sheen light and which the layers under a sheen lose. The fit of that visibility overshoots at low roughness and grazing angles:
//   the albedo is clamped to one, so a sheen never reflects more light than it receives.
#[Swag.Shader.Fragment]
func integrateReflectance(given: FilterPush)->F32x4
{
    let push           = ref given
    let uv             = Swag.Shader.fragmentPosition().xy / push.size
    let nv             = uv.x
    let roughness      = uv.y
    let alpha          = roughness * roughness
    let v:       F32x3 = [Swag.sqrt(1 - nv * nv), 0, nv]
    var fresnel: F32x2
    for i in push.samples
    {
        let h  = ggxHalf(i, push.samples, alpha)
        let l  = mirrored(v, h)
        let nl = clamp(l.z, 0.0_f32, 1.0_f32)
        if nl > 0
        {
            // The visibility over the density of the sample; the 4 of the density comes out.
            let vh     = clamp(Swag.vecDot(v, h), 0.0_f32, 1.0_f32)
            let weight = 4 * visibilitySmith(alpha, nl, nv) * vh * nl / h.z
            let bias   = schlickWeight(vh)
            fresnel += cast(F32x2, [1 - bias, bias]) * weight
        }
    }

    // The sheen lobe lies near the horizon: half vectors are drawn uniformly over the hemisphere, whose density of reflected
    // directions is 1 / (8 pi vh).
    var albedo: f32
    for i in push.samples
    {
        let xi       = hammersley(i, push.samples)
        let cosTheta = 1 - xi.y
        let h        = aroundZ(xi.x, Swag.sqrt(Swag.max(1 - cosTheta * cosTheta, 0)), cosTheta)
        let nl       = clamp(mirrored(v, h).z, 0.0_f32, 1.0_f32)
        if nl > 0
        {
            let vh = clamp(Swag.vecDot(v, h), 0.0_f32, 1.0_f32)
            albedo += charlieDistribution(roughness, cosTheta) * sheenVisibility(nl, nv, roughness) * nl * vh * 8 * Pi
        }
    }

    let count = cast(f32, push.samples)
    return [fresnel.x / count, fresnel.y / count, 0, Swag.min(albedo / count, 1)]
}
