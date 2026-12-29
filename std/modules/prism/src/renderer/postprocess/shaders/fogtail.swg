#global internal
#global namespace Shading

// The fog past the end of the volumetric grid, whose density decays with the height. The opaque and the blended surfaces share it.

const FogAuthoredInscattering = 1_u32 << 17

impl LightRecord
{
    // The light kind's high half also stores the authored fog scattering gain.
    mtd const fogScatteringScale()->f32 => 1 + cast #bit (f32, .kind & 0xFFFF0000)
    mtd const scatteredIntensity()->F32x3 => .intensity * .fogScatteringScale()
}

// Composites the fog past the grid and applies any authored scattering colors.
struct FogTail
{
    profile:  F32x4     // Density, base height and falloff, then the anisotropy of the phase.
    extra:    F32x4     // Direction to another light, then the distance where the fog ends.
    radiance: F32x4     // Radiance of this light, or the authored directional radiance and its lobe exponent.
    ambient:  F32x4     // Sky texture and light scales, or the authored ambient radiance and directional start distance.
    lights:   U32x4     // Light data in X; bit 0 of Z tells whether the lights of the scene count.
}

impl FogTail
{
    mtd const hasAuthoredInscattering()->bool => (.lights.z & FogAuthoredInscattering) != 0

    // Stops a visible ray at the horizon, keeping all fog already covered by the grid.
    mtd const endOfRay(gridEnd, visibleEnd: f32)->f32 => Swag.min(visibleEnd, Swag.max(gridEnd, .extra.w))

    // Adds the authored radiance once, after integrating the grid and any analytic continuation.
    mtd const scatterAuthored(medium: F32x4, origin, ray: F32x3, distance: f32)->F32x4
    {
        let start = .ambient.w
        var light = medium.xyz + .ambient.xyz * (1 - medium.w)
        if distance > start and Swag.vecReduceAdd(.radiance.xyz) > 0
        {
            let alignment = Swag.min(Swag.vecDot(ray, .extra.xyz), 1)
            if alignment > 0
            {
                let depth = heightOpticalDepth(.profile.xyz, origin.y + ray.y * start, ray.y, distance - start)
                light += .radiance.xyz * (Swag.pow(alignment, .radiance.w) * (1 - Swag.exp(-depth)))
            }
        }

        return withAlpha(light, medium.w)
    }

    // Returns the light and the transmittance of `medium` after `distance` more meters of fog along the unit direction `ray`, from
    // `origin`. `reach` is the length of the grid.
    mtd const extend(medium: F32x4, origin, ray: F32x3, distance, reach: f32)->F32x4
    {
        let profile = .profile
        let segment = Swag.exp(-heightOpticalDepth(profile.xyz, origin.y, ray.y, distance))
        if .hasAuthoredInscattering()
        {
            return withAlpha(medium.xyz, medium.w * segment)
        }

        let ambient = .ambient
        let bias    = clamp(profile.w, -0.95_f32, 0.95_f32)
        var light: F32x3
        if ambient.y > 0
        {
            light = fetchTexel(cast #bit (u32, ambient.x), [0, 0]).xyz * (0.282095 * ambient.y)
        }

        if (.lights.z & 1) != 0 and ambient.z > 0
        {
            let texels = bufferAt!{U32x4}(.lights.x)
            let header = ref bufferAt!{LightDataHeader}(.lights.x)[0]
            let count  = header.clusterCounts.w
            let first  = header.sections.x
            for slot in count
            {
                let record    = cast(*const LightRecord, ref texels[first + header.directional[slot].x * 6])
                let toward    = -record.direction
                let reached   = Swag.exp(-heightOpticalDepth(profile.xyz, origin.y, toward.y, reach))
                let scattered = reached * fogPhase(Swag.vecDot(ray, toward), bias) + (1 - reached) * ambient.z / (4 * Pi)
                light += record.intensity * (scattered * (ambient.z * record.fogScatteringScale()))
            }
        }

        if Swag.vecReduceAdd(.radiance.xyz) > 0
        {
            light += .radiance.xyz * fogPhase(Swag.vecDot(ray, normalize(.extra.xyz)), bias)
        }

        return withAlpha(medium.xyz + medium.w * (1 - segment) * light, medium.w * segment)
    }
}
