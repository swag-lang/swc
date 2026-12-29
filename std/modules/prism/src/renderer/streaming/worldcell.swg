#global #[Swag.StrictSafety]
#global public

using Core, Core.Math

// An absolute cell on an engine-defined horizontal grid.
//
// Keep the cell coordinates independent of the renderer's local origin. Quantize positions
// with floor division so the cell immediately below zero has coordinate -1.
struct WorldCell
{
    public
    {
        x: s32     // Column along the world X axis.
        z: s32     // Row along the world Z axis.
    }
}

impl WorldCell
{
    // Returns a stable key for [[Prism.WorldStreaming.prefetch]] across origin changes.
    //
    // The upper 32 bits hold the bits of X and the lower 32 bits those of Z. Use a single
    // grid per controller or provide your own keys when combining layers.
    mtd const id()->u64 => (cast(u64, cast #bit (u32, .x)) << 32) | cast #bit (u32, .z)

    // Lists nearby cells followed by the new cells along a predicted path.
    //
    // Replaces the caller's array and returns the length of the nearby prefix. This prefix
    // starts with the current cell and grows in square rings up to `radius` cells. The rest
    // is for hidden prefetch along the line toward `predicted`, at most `ahead` steps along
    // its longer axis. Each cell appears once. Coordinates outside the signed grid are clipped.
    //
    // Supply the cell at the end of the engine's prediction horizon. After a teleport use
    // the destination as both current and predicted until a new movement estimate is available.
    mtd const plan(predicted: WorldCell, cells: *Array!{WorldCell}, radius: u8 = 1, ahead: u8 = 4)->u64
        where ends cells
    {
        func append(cells: *Array!{WorldCell}, x, z: s64)
        {
            if x >= Swag.S32.Min and x <= Swag.S32.Max and z >= Swag.S32.Min and z <= Swag.S32.Max
            {
                cells.add(WorldCell{cast(s32, x), cast(s32, z)})
            }
        }

        let x     = cast(s64, .x)
        let z     = cast(s64, .z)
        let reach = cast(s64, radius)
        cells.clear()
        cells.add(WorldCell{.x, .z})
        for ring in 1_s64 to reach
        {
            for offset in -ring until ring
            {
                append(cells, x + offset, z - ring)
                append(cells, x + ring, z + offset)
                append(cells, x - offset, z + ring)
                append(cells, x - ring, z - offset)
            }
        }

        let nearby    = cells.count
        let dx        = cast(s64, predicted.x) - x
        let dz        = cast(s64, predicted.z) - z
        let length    = Math.max(Math.abs(dx), Math.abs(dz))
        let sx        = Math.sign(dx)
        let sz        = Math.sign(dz)
        var previousX = x
        var previousZ = z
        for step in 1_s64 to Math.min(length, cast(s64, ahead))
        {
            let nextX = x + (dx * step + sx * (length / 2)) / length
            let nextZ = z + (dz * step + sz * (length / 2)) / length

            // A monotone path only exposes leading edges. On a diagonal the column
            // owns the shared corner, so the row starts inside the previous X range.
            if nextX != previousX
            {
                for row in nextZ - reach to nextZ + reach
                {
                    append(cells, nextX + sx * reach, row)
                }
            }

            if nextZ != previousZ
            {
                for column in Math.max(previousX, nextX) - reach to Math.min(previousX, nextX) + reach
                {
                    append(cells, column, nextZ + sz * reach)
                }
            }

            previousX = nextX
            previousZ = nextZ
        }

        return nearby
    }
}
