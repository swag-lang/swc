#global #[Swag.StrictSafety]
#global public

using Core, Core.Math, Core.Math.Geometry, Gpu

// A cubemap of linear specular radiance with its authored roughness levels.
//
// `pixels` contains complete levels from largest to smallest. Each level contains six faces
// in [[Gpu.TextureView]] order. Roughness zero reads the largest level, one the smallest.
struct ReflectionCube
{
    public
    {
        size:   u32            // Width and height of a face at the largest level.
        levels: u32 = 1        // Number of authored levels.
        format: TextureFormat = .Rgba16Float     // RGBA8, sRGB RGBA8, RGBA16F or BC6H.
        pixels: Array!{u8}     // The scene owns the texels. Placements can share a cube.
    }
}

// Places a prefiltered cubemap in a world-space reflection volume.
//
// Shaded points within the box or sphere blend with the environment near its boundary.
// Reflected rays meet that boundary before being projected from the capture's optical center,
// stabilizing nearby reflections as the viewer moves. An explicit material reflection map
// still applies over this source.
struct ReflectionCapture
{
    public
    {
        cube:         u32                // Index in [[Prism.Scene.reflectionCubes]].
        influence:    Bounds             // World-space axis-aligned box of nonzero extent, used when the sphere's radius is zero.
        origin:       Vector3            // World-space optical center of the captured image.
        rotation:     Quaternion = Quaternion.Identity     // Rotation from the cube's axes to world space.
        fadeDistance: f32        = 1     // Distance inside the boundary over which coverage fades in, in scene units. Zero gives a hard edge.
        intensity:    f32        = 1     // Nonnegative multiplier of the cube's linear radiance.
        sphere:       Sphere3            // World-space sphere of positive radius. Its center can differ from the optical center.
    }
}
