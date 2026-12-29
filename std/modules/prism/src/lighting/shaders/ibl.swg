#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// What the shaders read of an environment.
struct EnvironmentConstants
{
    rotation: Columns4x4     // Turns world directions into environment directions.
    params:   F32x4          // Intensity, levels of the specular cube, levels of the sheen cube, background intensity.
    maps:     U32x4          // Texture table entries of the specular cube, the irradiance, the BRDF table and the sheen cube.
    samplers: U32x4          // Sampler table entries of the cube and table samplers, then packed half floats for background RGB.
}

// Returns real spherical harmonic `index`, in band order, at unit direction `d`.
func sphericalHarmonic(index: u32, d: F32x3)->f32
{
    switch index
    {
    case 0:  return 0.282095
    case 1:  return 0.488603 * d.y
    case 2:  return 0.488603 * d.z
    case 3:  return 0.488603 * d.x
    case 4:  return 1.092548 * d.x * d.y
    case 5:  return 1.092548 * d.y * d.z
    case 6:  return 0.315392 * (3 * d.z * d.z - 1)
    case 7:  return 1.092548 * d.x * d.z
    default: return 0.546274 * (d.x * d.x - d.y * d.y)
    }
}

impl EnvironmentConstants
{
    mtd const toLocal(direction: F32x3)->F32x3 => turn(.rotation, direction)

    // Returns level `level` of the specular cube along a direction of the environment.
    mtd const specular(direction: F32x3, level: f32)->F32x3
    {
        return sampleCube(.maps.x, .samplers.x, direction, level).xyz
    }
}

// The environment as the forward passes read it. `isDark` tells that only the lights of the scene count.
struct Sky
{
    #[Swag.View]
    record: *const EnvironmentConstants
    isDark: bool
}

impl Sky
{
    mtd const intensity()->f32 => .isDark ? 0.0_f32 : .record.params.x

    // Returns the radiance that a white Lambertian surface of normal `normal` sends back.
    mtd const diffuse(normal: F32x3)->F32x3
    {
        let intensity = .intensity()
        if intensity == 0
        {
            return splat3(0)
        }

        let direction = .record.toLocal(normal)
        var sum: F32x3
        for i in 9_u32
        {
            sum += fetchTexel(.record.maps.y, [cast(s32, i), 0]).xyz * sphericalHarmonic(i, direction)
        }

        return Swag.max(sum, splat3(0)) * intensity
    }

    // Returns the light around `direction`, of any length, that a surface of a perceptual roughness mirrors.
    mtd const mirrored(direction: F32x3, roughness: f32)->F32x3
    {
        let intensity = .intensity()
        if intensity == 0
        {
            return splat3(0)
        }

        return .record.specular(.record.toLocal(normalize(direction)), roughness * (.record.params.y - 1)) * intensity
    }

    // Returns what the GGX lobe of a view of cosine `nv` keeps of the reflectance at normal incidence, and what it adds to it.
    mtd const lobe(nv, roughness: f32)->F32x2
    {
        return sampleTexture(.record.maps.z, .record.samplers.y, clamp(cast(F32x2, [nv, roughness]), splat2(0), splat2(1))).xy
    }

    // Returns the share of the light that a white cloth of a perceptual roughness reflects, and that the layers below lose.
    mtd const sheenAlbedo(nv, roughness: f32)->f32
    {
        return sampleTexture(.record.maps.z, .record.samplers.y, clamp(cast(F32x2, [nv, roughness]), splat2(0), splat2(1))).w
    }

    // Returns the light around `direction` that a white cloth of a perceptual roughness reflects, before its albedo.
    mtd const cloth(direction: F32x3, roughness: f32)->F32x3
    {
        let intensity = .intensity()
        if intensity == 0
        {
            return splat3(0)
        }

        let local = .record.toLocal(normalize(direction))
        return sampleCube(.record.maps.w, .record.samplers.x, local, roughness * (.record.params.z - 1)).xyz * intensity
    }
}
