#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// How light crosses the volume behind a transmissive surface, after the Khronos glTF Sample Viewer.

// Returns the direction that a ray takes past a surface, zero where it reflects whole. `ratio` is the index of the side that it leaves
// over the one of the side that it enters.
func refractVolumeRay(incident, normal: F32x3, ratio: f32)->F32x3
{
    let cosine = Swag.vecDot(normal, incident)
    let square = 1 - ratio * ratio * (1 - cosine * cosine)
    return square < 0 ? splat3(0) : incident * ratio - normal * (ratio * cosine + Swag.sqrt(square))
}

// Returns the roughness of a lobe past a surface: an index near one bends the light less, and spreads it less.
func refractedRoughness(roughness, ior: f32)->f32 => roughness * clamp(ior * 2 - 2, 0.0_f32, 1.0_f32)

impl DrawConstants
{
    // Returns the mean scale of the transform along the axes of the mesh.
    mtd const meanScale()->f32
    {
        var sum: f32
        for i in 3
        {
            let axis = .model[i].xyz
            sum += Swag.sqrt(Swag.vecDot(axis, axis))
        }

        return sum / 3
    }

    // Returns the refracted path through the volume. A receiving plane bounds the path in mesh units.
    mtd const refractedPath(normal, toward: F32x3, thickness, ior: f32, position: F32x3 = [0, 0, 0], refractionPlane = false)->F32x3
    {
        let first = .normals[0]
        if thickness <= 0 or first.w == 0
        {
            return splat3(0)
        }

        // The length of the ray in the units of the mesh scales it, without a change of its direction in the world.
        let refracted    = refractVolumeRay(-toward, normalize(normal), 1 / ior)
        let local: F32x3 = [Swag.vecDot(first.xyz, refracted), Swag.vecDot(.normals[1].xyz, refracted), Swag.vecDot(.normals[2].xyz, refracted)]
        let localLength  = Swag.sqrt(Swag.vecDot(local, local))
        if localLength <= 0
        {
            return splat3(0)
        }

        var length = thickness / localLength
        if refractionPlane
        {
            let height = Swag.vecDot(.normals[2].xyz, position - .model[3].xyz)
            if height > 0 and -local.z * length > height
            {
                length = height / -local.z
            }
        }

        return refracted * length
    }
}

// Returns the light that is left after `distance` in a medium where white light takes `color` after `reach`, zero for a clear one.
// Dispersed wavelengths can travel different distances.
func attenuate(light, distance, color: F32x3, reach: f32)->F32x3
{
    return reach == 0 ? light : Swag.pow(color, distance / reach) * light
}
