#global #[Swag.StrictSafety]
#global public

using Core, Core.Math, Gpu

// A stationary field of baked diffuse lighting for receivers without an atlas lightmap.
//
// The volume uses three bands of spherical harmonics stored in padded bricks. All
// textures are ordered with X varying fastest, then Y and Z. The unsigned RGBA
// indirection texel gives a brick index in RGB and its side in grid cells in alpha.
// Each brick contains `brickSize + 1` voxels along each axis for linear filtering.
// Coefficient bytes encode signed ratios in the UE4.26 brick convention: 0.5
// is zero, and each higher harmonic is scaled by the channel's ambient coefficient
// and the maximum magnitude of its basis relative to the constant basis.
struct BakedLightVolume
{
    public bounds:        Bounds             // Valid region in volume coordinates.
    public worldToVolume: Matrix4x4 = Matrix4x4.createIdentity()     // Rigid transform, with optional reflection, from world coordinates.
    public gridSize:      [3] u32            // Dimensions of the indirection grid.
    public brickSize:     u32                // Interior side of a brick, before the one-voxel padding.
    public atlasSize:     [3] u32            // Dimensions of each texture that holds bricks.
    public indirection:   Array!{u8}         // RGBA byte texels of the grid.
    public ambient:       Array!{u8}         // Packed R11G11B10 floats of the zeroth harmonic.
    public coefficients:  [6] Array!{u8}     // Two normalized RGBA layers per RGB channel, in ascending SH order.
}

impl BakedLightVolume
{
    // Returns the number of bytes of texture data the volume owns.
    mtd const byteCount()->u64
    {
        var result = .indirection.count + .ambient.count
        for ref layer in .coefficients
        {
            result += layer.count
        }

        return result
    }

    // Reports whether the volume's dimensions and storage describe a complete, bounded volume.
    mtd const isValid()->bool
    {
        // This is the minimum 3D texture limit required of Vulkan devices.
        const MaxSide = 256_u32
        let extent = .bounds.size()
        if not extent.isFinite() or
           extent.x <= 0 or
           extent.y <= 0 or
           extent.z <= 0 or
           not .brickSize or
           .brickSize >= MaxSide or
           .byteCount() > 64 * 1024 * 1024
        {
            return false
        }

        var gridBytes  = 4_u64
        var atlasBytes = 4_u64
        for grid, axis in .gridSize
        {
            let atlas = .atlasSize[axis]
            if not grid or
               grid > MaxSide or
               atlas < .brickSize + 1 or
               atlas > MaxSide or
               atlas % (.brickSize + 1) != 0
            {
                return false
            }

            gridBytes  *= grid
            atlasBytes *= atlas
        }

        if .indirection.count != gridBytes or .ambient.count != atlasBytes
        {
            return false
        }

        for ref layer in .coefficients where layer.count != atlasBytes
        {
            return false
        }

        let x = .worldToVolume.transformDirection({1, 0, 0})
        let y = .worldToVolume.transformDirection({0, 1, 0})
        let z = .worldToVolume.transformDirection({0, 0, 1})
        const Epsilon = 1e-4_f32
        return .worldToVolume.m[0, 3] == 0 and
               .worldToVolume.m[1, 3] == 0 and
               .worldToVolume.m[2, 3] == 0 and
               .worldToVolume.m[3, 3] == 1 and
               .worldToVolume.transformPoint({}).isFinite() and
               x.isFinite() and
               y.isFinite() and
               z.isFinite() and
               Math.abs(x.lengthSquared() - 1) < Epsilon and
               Math.abs(y.lengthSquared() - 1) < Epsilon and
               Math.abs(z.lengthSquared() - 1) < Epsilon and
               Math.abs(x.dot(y)) < Epsilon and
               Math.abs(y.dot(z)) < Epsilon and
               Math.abs(z.dot(x)) < Epsilon
    }
}
