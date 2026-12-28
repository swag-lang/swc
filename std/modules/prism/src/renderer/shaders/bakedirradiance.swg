#global internal
#global namespace Shading

const BakedIrradianceStride = 3_u32

struct IrradianceSample
{
    u, v:              F32x3
    texture, sampler:  u32
    set:               u32
    strength:          f32
    coefficientRecord: u32
    shadowRecord:      u32
}

func irradianceSample(table, index: u32)->IrradianceSample
{
    let rows     = bufferAt!{F32x4}(table)
    let first    = (index - 1) * BakedIrradianceStride
    let binding  = rows[first + 2]
    let entries  = cast #bit(U32x3, binding.xyz)
    let second   = rows[first + 1]
    let firstRow = rows[first]
    return {firstRow.xyz, second.xyz, cast #bit(u32, rows[entries.x].x), entries.y, entries.z, binding.w,
            cast #bit(u32, second.w), cast #bit(u32, firstRow.w)}
}

struct BakedShadowVisibility
{
    keys:  U32x4
    value: F32x4
}

impl BakedShadowVisibility
{
    mtd const forLight(key: u32)->f32
    {
        return key != 0 ? Swag.vecReduceMin(Swag.vecSelect(.keys == key, .value, splat4(1))) : 1
    }
}

// Reads the optional shadow atlas coordinates and its shared texture entry.
func bakedShadowSample(table, record: u32)->IrradianceSample
{
    let rows = bufferAt!{F32x4}(table)
    let u    = rows[record]
    let v    = rows[record + 1]
    let slot = cast #bit(u32, u.w)
    return {u: u.xyz, v: v.xyz, texture: cast #bit(u32, rows[slot].x), sampler: cast #bit(u32, v.w)}
}

func bakedShadowVisibility(table, record: u32, distance: F32x4)->BakedShadowVisibility
{
    let rows       = bufferAt!{F32x4}(table)
    let keys       = cast #bit(U32x4, rows[record + 2])
    let inverse    = rows[record + 3]
    let visibility = clamp((distance - 0.5) * inverse + 0.5, splat4(0), splat4(1))
    return {keys, visibility * visibility}
}

impl IrradianceSample
{
    mtd const position(at: F32x2)->F32x2  => [Swag.vecDot(.u.xy, at) + .u.z, Swag.vecDot(.v.xy, at) + .v.z]
    mtd const direction(by: F32x2)->F32x2 => [Swag.vecDot(.u.xy, by), Swag.vecDot(.v.xy, by)]
}

// Names the optional linear coefficient texture and its sampler. A missing level still uses the
// undirected response of the irradiance atlas.
func irradianceCoefficients(table, record: u32)->U32x2
{
    if record == 0
    {
        return [0, 0]
    }

    let rows = bufferAt!{F32x4}(table)
    let source = cast #bit(U32x2, rows[record + 2].xy)
    return [cast #bit(u32, rows[source.x].x), source.y]
}

func directionalIrradiance(table, record: u32, sample: F32x4, normal: F32x3)->f32
{
    let rows = bufferAt!{F32x4}(table)
    let coefficients = sample * rows[record] + rows[record + 1]
    return Swag.max(Swag.vecDot(coefficients.xyz, normal) + coefficients.w, 0)
}

// The direction of a panorama agrees with the environment baker. A mirror ball puts +Z at
// its center and folds the opposite direction around its edge.
func mappedReflection(direction: F32x3, roughness, strength: f32, from: U32x2, first, second: F32x3)->F32x4
{
    if from.x == 0 or strength == 0
    {
        return splat4(0)
    }

    var uv: F32x2
    if strength < 0
    {
        let diameter = 2 * Swag.sqrt(Swag.max(2 * (1 + direction.z), 1e-8))
        uv = 0.5 + cast(F32x2, [direction.x, -direction.y]) / diameter
    }
    else
    {
        uv = [0.5 + Swag.atan2(direction.z, direction.x) / (2 * Pi), Swag.acos(clamp(direction.y, -1.0_f32, 1.0_f32)) / Pi]
    }

    let at: F32x2 = [Swag.vecDot(first.xy, uv) + first.z, Swag.vecDot(second.xy, uv) + second.z]
    let size       = Swag.Shader.extent(textureAt(from.x))
    let level      = roughness * Swag.log2(cast(f32, Swag.max(size.x, size.y)))
    return withAlpha(sampleTexture(from.x, from.y, at, level).xyz, Swag.abs(strength))
}
