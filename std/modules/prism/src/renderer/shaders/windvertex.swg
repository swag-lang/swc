#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

const LeafWindWave: F32x3 = [8.4, 5.1, 7.3]

struct WindBend
{
    offset:      F32x3
    branchAxis:  F32x3
    leafAxis:    F32x3
    branchSlope: F32x3
    leafSlope:   F32x3
}

impl WindBend
{
    // Apply the differential of the displacement in mesh space to the tangent frame.
    mtd const tangent(rest: F32x3)->F32x3
        => rest + .branchAxis * Swag.vecDot(.branchSlope, rest) + .leafAxis * Swag.vecDot(.leafSlope, rest)

    mtd const normal(rest: F32x3)->F32x3
    {
        let x     = .tangent([1, 0, 0])
        let y     = .tangent([0, 1, 0])
        let z     = .tangent([0, 0, 1])
        let local = Swag.vecCross(y, z) * rest.x + Swag.vecCross(z, x) * rest.y + Swag.vecCross(x, y) * rest.z
        return Swag.vecDot(local, local) > 1e-12 ? local : rest
    }
}

// Average flutter slopes when the wave can no longer be reconstructed at the render scale.
func flutterSlopeWeight(worldWave, verticalRay: F32x3, clipW, height: f32)->f32
{
    let span  = verticalRay * clipW
    let phase = Swag.vecDot(span, span) * Swag.vecDot(worldWave, worldWave)
    if clipW <= 0 or phase <= 0 or height <= 0
    {
        return 1
    }

    // The inverse projection's vertical direction gives world units for a unit of clip Y,
    // independent of lens shift and jitter. A wavelength of two to four pixels fades in.
    let scale         = height * 3.14159265_f32
    let pixelsSquared = (scale * scale) / phase
    return smoothstep(4, 16, pixelsSquared)
}

// Bend builds up from the root. A shorter wave moves nearby leaf surfaces independently.
// The displacement is bounded by the sum of the two authored offsets in mesh space.
#[Swag.StrictFloat]
func windBend(wind: WindSample, response: F32x4, model: Columns4x4, position: F32x3)->WindBend
{
    var result: WindBend
    if windReachOf(response) <= 0 or Swag.vecAll(wind.mean.xyz == 0)
    {
        return result
    }

    let air              = sampleWind(wind, strictPlace(model, position).xyz)
    let strength         = Swag.min(Swag.sqrt(Swag.vecDot(air, air)) / 6, 1)
    let projected: F32x3 = [Swag.vecDot(model[0].xyz, air), Swag.vecDot(model[1].xyz, air), Swag.vecDot(model[2].xyz, air)]
    let peak             = Swag.vecReduceMax(Swag.abs(projected))
    if peak == 0
    {
        return result
    }

    let local       = projected / peak
    let flow        = local * (strength / Swag.sqrt(Swag.vecDot(local, local)))
    let height      = clamp((position.y - response.x) * response.y, 0.0_f32, 1.0_f32)
    let slope       = height > 0 and height < 1 ? response.y : 0
    let canopy      = height * height
    let wave        = LeafWindWave
    let root        = model[3]
    let rootPhase   = root.x * LeafWindSpatialX + root.z * LeafWindSpatialZ - wind.direction.w
    let phase       = Swag.vecDot(position, wave) + rootPhase
    let flutter     = Swag.sin(phase)
    let leaves      = canopy * height * response.w
    result.branchAxis  = flow
    result.leafAxis    = flow * 0.4 + cast(F32x3, [0, 0.6, 0]) * strength
    result.offset      = flow * (canopy * response.z) + result.leafAxis * (leaves * flutter)
    result.branchSlope = [0, 2 * height * slope * response.z, 0]
    result.leafSlope   = wave * (leaves * Swag.cos(phase)) + cast(F32x3, [0, 3 * canopy * response.w * slope * flutter, 0])
    return result
}
