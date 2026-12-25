#global internal
#global namespace Shading

// The fog past the end of the volumetric grid, whose density decays with the height. The opaque and the blended surfaces share it.

// The fog that goes on past the grid.
struct FogTail
{
    profile:  F32x4     // Density, base height and falloff, then the anisotropy of the phase.
    extra:    F32x4     // Direction to another light, then the distance where the fog ends.
    radiance: F32x3     // Of this light.
    ambient:  F32x4     // Texture of the light of the sky in float bits, its strength, then the one of the lights of the scene.
    lights:   U32x4     // Light data in X; bit 0 of Z tells whether the lights of the scene count.
}

private func fogPhase(cosine, anisotropy: f32)->f32
{
    let g = clamp(anisotropy, -0.95_f32, 0.95_f32)
    let denominator = Swag.max(1 + g * g - 2 * g * cosine, 1e-3)
    return (1 - g * g) / (4 * Pi * denominator * Swag.sqrt(denominator))
}

impl FogTail
{
    // Returns the light and the transmittance of `medium` after `distance` more meters of fog along the unit direction `ray`, from
    // `origin`. `reach` is the length of the grid.
    mtd const extend(medium: F32x4, origin, ray: F32x3, distance, reach: f32)->F32x4
    {
        let profile = .profile
        let ambient = .ambient
        let segment = Swag.exp(-heightOpticalDepth(profile.xyz, origin.y, ray.y, distance))
        var light: F32x3
        if ambient.y > 0
        {
            light = fetchTexel(cast #bit (u32, ambient.x), [0, 0]).xyz * (0.282095 * ambient.y)
        }

        if (.lights.z & 1) != 0 and ambient.z > 0
        {
            let texels = bufferAt!{U32x4}(.lights.x)
            let count  = texels[2].w
            let first  = texels[3].x
            for slot in count
            {
                let record    = cast([*] const F32x4, ref texels[first + texels[4 + slot].x * 6 + 1])
                let toward    = -record[0].xyz
                let reached   = Swag.exp(-heightOpticalDepth(profile.xyz, origin.y, toward.y, reach))
                let scattered = reached * fogPhase(Swag.vecDot(ray, toward), profile.w) + (1 - reached) * ambient.z / (4 * Pi)
                light += record[1].xyz * (scattered * ambient.z)
            }
        }

        if Swag.vecReduceAdd(.radiance) > 0
        {
            light += .radiance * fogPhase(Swag.vecDot(ray, normalize(.extra.xyz)), profile.w)
        }

        return withAlpha(medium.xyz + medium.w * (1 - segment) * light, medium.w * segment)
    }
}
