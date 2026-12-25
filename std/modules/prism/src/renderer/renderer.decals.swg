#global private

using Core, Core.Math

// A cell holds indices into the projections, in the order the scene paints them.
// Bounds use XZ only. The shader checks all three local axes against the exact box.
const DecalSide = 16_u32

struct DecalCell
{
    indices: Array!{u32}
}

private func decalCell(value, origin, scale: f32)->u32
{
    return cast(u32, Math.clamp((value - origin) * scale, 0, cast(f32, DecalSide - 1)))
}

internal impl Renderer
{
    mtd uploadDecals(scene: *const Scene) fail
    {
        if scene.decals.isEmpty()
        {
            return
        }

        let cube = Bounds{{-1, -1, -1}, {1, 1, 1}}
        var region: Bounds
        let placeholder = .imagePlaceholders[cast(u32, TexturePlaceholder.ColorWhite)].entry.index
        for decal in scene.decals
        {
            if decal.material >= scene.materials.count or decal.boxToWorld.determinant() == 0
            {
                fail Errors.BadParameterError{"A projected decal needs a material and an invertible box"}
            }

            region.add(cube.transformed(decal.boxToWorld))
        }

        let span = region.size()
        let sx = cast(f32, DecalSide) / Math.max(span.x, 0.001)
        let sz = cast(f32, DecalSide) / Math.max(span.z, 0.001)
        var cells: [DecalSide * DecalSide] DecalCell
        var rows: Array!{Vector4}
        rows.resize(1 + cells.count)
        rows[0] = {region.min.x, region.min.z, sx, sz}
        for decal in scene.decals
        {
            let box = cube.transformed(decal.boxToWorld)
            let x0  = decalCell(box.min.x, region.min.x, sx)
            let x1  = decalCell(box.max.x, region.min.x, sx)
            let z0  = decalCell(box.min.z, region.min.z, sz)
            let z1  = decalCell(box.max.z, region.min.z, sz)
            for z in z0 until z1 + 1
            {
                for x in x0 until x1 + 1
                {
                    cells[z * DecalSide + x].indices.add(cast(u32, rows.count))
                }
            }

            let inverse = decal.boxToWorld.inverted()
            for axis in 3
            {
                rows.add({inverse.m[0, axis], inverse.m[1, axis], inverse.m[2, axis], inverse.m[3, axis]})
            }

            // The first inverse row measures signed depth, including the projector scale.
            let axis = Vector3{inverse.m[0, 0], inverse.m[1, 0], inverse.m[2, 0]}
            let facing = decal.facing > 0 ? -1 / (axis.length() * decal.facing) : 0
            rows.add({cast(f32, decal.material), cast(f32, placeholder), facing, 0})
        }

        // Keep offsets and indices as integers even for tables beyond float precision.
        for cell, index in cells
        {
            let at = rows.count
            rows.resize(at + cell.indices.count)
            rows[1 + index] = {cast #bit (f32, cast(u32, at)), cast #bit (f32, cast(u32, rows.count)), 0, 0}
            for offset, item in cell.indices
            {
                rows[at + item] = {cast #bit (f32, offset), 0, 0, 0}
            }
        }

        try .decalGrid.write(.device, rows.toSlice())
    }
}
