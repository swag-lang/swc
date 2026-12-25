#global internal
#global namespace Shading

// What the shaders read of an environment, with the bytes of `EnvironmentRecord`.
struct EnvironmentConstants
{
    rotation: Columns4x4     // Turns world directions into environment directions.
    params:   F32x4          // Intensity, levels of the specular cube, levels of the sheen cube, zero.
    maps:     U32x4          // Texture table entries of the specular cube, the irradiance, the BRDF table and the sheen cube.
    samplers: U32x4          // Sampler table entries of the cube sampler and of the table sampler, then zeros.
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
