#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

const LeafWindSpatialX = 1.503671_f32     // Flutter radians per metre along the absolute grid.
const LeafWindSpatialZ = 1.993911_f32

struct WindSample
{
    mean:      #simd [4] f32     // Mean world velocity in XYZ, gust amplitude in W.
    direction: #simd [4] f32     // Unit flow in XYZ, leaf time minus the phase of the current origin in W.
    along:     #simd [4] f32     // Wave vector in radians per meter, phase at the origin in W.
    across:    #simd [4] f32
}

func sampleWind(wind: WindSample, position: #simd [3] f32)->#simd [3] f32
{
    if wind.mean.w == 0
    {
        return wind.mean.xyz
    }

    let along  = Swag.vecDot(wind.along.xyz, position) + wind.along.w
    let across = Swag.vecDot(wind.across.xyz, position) + wind.across.w
    let pulse  = 0.73 * Swag.sin(along) + 0.27 * Swag.sin(along * 2 + across + 0.7)
    let eddy   = 0.24 * Swag.sin(along * 2 - across - 0.65)
    let side: #simd [3] f32 = [-wind.direction.z, 0, wind.direction.x]
    return wind.mean.xyz + wind.mean.w * (wind.direction.xyz * pulse + side * eddy)
}
