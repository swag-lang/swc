#global private

using Core, Core.Math

struct DecalRange
{
    x0, x1, y0, y1, z0, z1: u32
}

private func decalCell(value, origin, scale: f32, count: u32)->u32
{
    return cast(u32, Math.clamp((value - origin) * scale, 0, cast(f32, count - 1)))
}

private func decalResolution(span, average: f32)->u32
{
    return cast(u32, Math.clamp(Math.ceil(4 * span / Math.max(average, 0.001)), 1, 64))
}

internal impl Renderer
{
    mtd uploadDecals(scene: *const Scene) fail
    {
        if scene.decals.isEmpty()
        {
            return
        }

        let cube        = Bounds{{-1, -1, -1}, {1, 1, 1}}
        var region: Bounds
        var total:  Vector3
        var boxes:  Array!{Bounds}
        let placeholder = .imagePlaceholders[cast(u32, TexturePlaceholder.ColorWhite)].entry.index
        for decal in scene.decals
        {
            if decal.material >= scene.materials.count or decal.boxToWorld.determinant() == 0
            {
                fail Errors.BadParameterError{"A projected decal needs a material and an invertible box"}
            }

            let box = cube.transformed(decal.boxToWorld)
            boxes.add(box)
            total += box.size()
            region.add(box)
        }

        let span = region.size()

        // Aim for four cells across a typical projector on each axis. A
        // small number of large projectors can span many more cells.
        let average = total / cast(f32, scene.decals.count)
        var nx      = decalResolution(span.x, average.x)
        var ny      = decalResolution(span.y, average.y)
        var nz      = decalResolution(span.z, average.z)
        var ranges: Array!{DecalRange}
        ranges.resize(boxes.count)
        var scale: Vector3
        while true
        {
            scale = {cast(f32, nx) / Math.max(span.x, 0.001),
                     cast(f32, ny) / Math.max(span.y, 0.001),
                     cast(f32, nz) / Math.max(span.z, 0.001)}
            var entries = cast(u64, nx * ny * nz)
            for box, index in boxes
            {
                let x0 = decalCell(box.min.x, region.min.x, scale.x, nx)
                let x1 = decalCell(box.max.x, region.min.x, scale.x, nx)
                let y0 = decalCell(box.min.y, region.min.y, scale.y, ny)
                let y1 = decalCell(box.max.y, region.min.y, scale.y, ny)
                let z0 = decalCell(box.min.z, region.min.z, scale.z, nz)
                let z1 = decalCell(box.max.z, region.min.z, scale.z, nz)
                ranges[index] = {x0, x1, y0, y1, z0, z1}
                entries       += (x1 - x0 + 1) * (y1 - y0 + 1) * (z1 - z0 + 1)
            }

            // Bound storage by the worst case of a 16 by 16 grid. Coarsening
            // increases the candidate count without dropping any projection.
            if entries <= 256 * (scene.decals.count + 1)
            {
                break
            }

            nx = (nx + 1) / 2
            ny = (ny + 1) / 2
            nz = (nz + 1) / 2
        }

        let cellCount = nx * ny * nz
        var rows: Array!{Vector4}
        rows.resize(3 + cellCount)
        rows[0] = {region.min.x, region.min.y, region.min.z, 0}
        rows[1] = {scale.x, scale.y, scale.z, 0}
        rows[2] = {cast(f32, nx), cast(f32, ny), cast(f32, nz), 0}
        for decal in scene.decals
        {
            let inverse = decal.boxToWorld.inverted()
            for axis in 3
            {
                rows.add({inverse.m[0, axis], inverse.m[1, axis], inverse.m[2, axis], inverse.m[3, axis]})
            }

            // The first inverse row measures signed depth, including the projector scale.
            let axis   = Vector3{inverse.m[0, 0], inverse.m[1, 0], inverse.m[2, 0]}
            let facing = decal.facing > 0 ? -1 / (axis.length() * decal.facing) : 0
            rows.add({cast(f32, decal.material), cast(f32, placeholder), facing, 0})
        }

        // Count first, then fill contiguous lists in paint order. This avoids
        // allocating an array per occupied cell. Keep offsets as integer bits.
        var counts: Array!{u32}
        counts.resize(cellCount)
        for pass in 2
        {
            if pass == 1
            {
                var next = cast(u32, rows.count)
                for count, index in counts
                {
                    let end = next + count
                    rows[3 + index] = {cast #bit (f32, next), cast #bit (f32, end), 0, 0}
                    counts[index]   = next
                    next = end
                }

                rows.resize(next)
            }

            for cells, index in ranges
            {
                let first = 3 + cellCount + 4 * cast(u32, index)
                for z in cells.z0 until cells.z1 + 1
                {
                    for y in cells.y0 until cells.y1 + 1
                    {
                        for x in cells.x0 until cells.x1 + 1
                        {
                            let cell = (z * ny + y) * nx + x
                            if pass == 0
                            {
                                counts[cell] += 1
                                continue
                            }

                            let at = counts[cell]
                            rows[at]     = {cast #bit (f32, first), 0, 0, 0}
                            counts[cell] += 1
                        }
                    }
                }
            }
        }

        try .decalGrid.write(.device, rows.toSlice())
    }
}
