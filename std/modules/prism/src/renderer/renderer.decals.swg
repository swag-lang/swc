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

// Enclose what the shader can accept from the uploaded inverse rows, including cancellation
// when a thin projector is far from the origin. Keep the grid itself on the authored bounds.
private func decalProjectionBounds(forward, inverse: Matrix4x4)->Bounds
{
    // Allow for the products and additions of a four-term f32 dot and outward rounding.
    const DotRoundoff = 0.000001_f64
    const FlushMargin = 1e-36_f64     // The dot can flush several subnormal intermediate values.
    var center:     [3] f64
    var localError: [3] f64
    for axis in 3
    {
        center[axis] = cast(f64, forward.m[3, axis])
    }

    for local in 3
    {
        var offset    = cast(f64, inverse.m[3, local])
        var magnitude = Math.abs(offset)
        for axis in 3
        {
            let term = center[axis] * cast(f64, inverse.m[axis, local])
            offset    += term
            magnitude += Math.abs(term)
        }

        localError[local] = Math.abs(offset) + DotRoundoff * magnitude + FlushMargin
    }

    // For displacement from the center, the inverse followed by the forward linear part
    // should be identity. Its residual and the dot rounding bound scale with displacement.
    var radius, gain: [3] f64
    for axis in 3
    {
        for local in 3
        {
            radius[axis] += Math.abs(cast(f64, forward.m[local, axis])) * (1 + localError[local])
        }

        for column in 3
        {
            var residual  = column == axis ? -1.0_f64 : 0.0_f64
            var magnitude = 0.0_f64
            for local in 3
            {
                let term = cast(f64, forward.m[local, axis]) * cast(f64, inverse.m[column, local])
                residual  += term
                magnitude += Math.abs(term)
            }

            gain[axis] += Math.abs(residual) + DotRoundoff * magnitude
        }
    }

    let maxGain   = Math.max(gain[0], Math.max(gain[1], gain[2]))
    let maxRadius = Math.max(radius[0], Math.max(radius[1], radius[2]))
    let limit     = cast(f64, Swag.F32.Max)
    if not (maxGain < 0.5 and maxRadius < limit * (1 - maxGain))
    {
        return {Vector3.Min, Vector3.Max}
    }

    // The largest displacement is at most the largest radius plus maxGain times itself.
    let maximum = maxRadius / (1 - maxGain)
    var lower, upper: [3] f32
    for axis in 3
    {
        let reach  = radius[axis] + gain[axis] * maximum
        let margin = DotRoundoff * (Math.abs(center[axis]) + reach) + FlushMargin
        lower[axis] = cast(f32, Math.max(-limit, center[axis] - reach - margin))
        upper[axis] = cast(f32, Math.min(limit, center[axis] + reach + margin))
    }

    return {{lower[0], lower[1], lower[2]}, {upper[0], upper[1], upper[2]}}
}

private func decalIndexRows(indices: u64)->u64
{
    const PerRow = Shading.DecalIndicesPerRow
    return (indices + PerRow - 1) / PerRow
}

internal impl Renderer
{
    mtd uploadDecals(scene: *const Scene) fail
    {
        if scene.decals.isEmpty()
        {
            return
        }

        // Cell ranges name scalar indices in the buffer, including the header and records.
        let deviceRows = .device.features().maxStorageBufferBytes / #sizeof(Vector4)
        let rowBudget  = Math.min(deviceRows, cast(u64, Swag.U32.Max / Shading.DecalIndicesPerRow))
        let fixedRows  = Shading.DecalGridHeaderRows + 4 * scene.decals.count
        if fixedRows + 1 + decalIndexRows(scene.decals.count) > rowBudget
        {
            fail Errors.BadParameterError{"the projected decals exceed the device's storage buffer limit"}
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
        for
        {
            scale = {cast(f32, nx) / Math.max(span.x, 0.001),
                     cast(f32, ny) / Math.max(span.y, 0.001),
                     cast(f32, nz) / Math.max(span.z, 0.001)}
            var references = 0_u64
            for box, index in boxes
            {
                let x0 = decalCell(box.min.x, region.min.x, scale.x, nx)
                let x1 = decalCell(box.max.x, region.min.x, scale.x, nx)
                let y0 = decalCell(box.min.y, region.min.y, scale.y, ny)
                let y1 = decalCell(box.max.y, region.min.y, scale.y, ny)
                let z0 = decalCell(box.min.z, region.min.z, scale.z, nz)
                let z1 = decalCell(box.max.z, region.min.z, scale.z, nz)
                ranges[index] = {x0, x1, y0, y1, z0, z1}
                references    += (x1 - x0 + 1) * (y1 - y0 + 1) * (z1 - z0 + 1)
            }

            // Limit the work of building the lists as well as their stored size.
            // At one cell the table fits by the minimum-size check above.
            let cells = cast(u64, nx * ny * nz)
            if cells + references <= 256 * (scene.decals.count + 1) and
               fixedRows + cells + decalIndexRows(references) <= rowBudget
            {
                break
            }

            nx = (nx + 1) / 2
            ny = (ny + 1) / 2
            nz = (nz + 1) / 2
        }

        let cellCount = nx * ny * nz
        var rows: Array!{Vector4}
        rows.resize(Shading.DecalGridHeaderRows + cellCount)
        rows[0] = {region.min.x, region.min.y, region.min.z, 0}
        rows[1] = {scale.x, scale.y, scale.z, 0}
        rows[2] = {cast(f32, nx), cast(f32, ny), cast(f32, nz), 0}
        var coverageBounds = region
        for decal in scene.decals
        {
            let inverse = decal.boxToWorld.inverted()
            coverageBounds.add(decalProjectionBounds(decal.boxToWorld, inverse))
            for axis in 3
            {
                rows.add({inverse.m[0, axis], inverse.m[1, axis], inverse.m[2, axis], inverse.m[3, axis]})
            }

            // The first inverse row measures signed depth, including the projector scale.
            let axis   = Vector3{inverse.m[0, 0], inverse.m[1, 0], inverse.m[2, 0]}
            let facing = decal.facing > 0 ? -1 / (axis.length() * decal.facing) : 0
            rows.add({cast(f32, decal.material), cast(f32, placeholder), facing, decal.coversRelief ? 1 : 0})
        }

        rows[3] = {coverageBounds.min.x, coverageBounds.min.y, coverageBounds.min.z, 0}
        rows[4] = {coverageBounds.max.x, coverageBounds.max.y, coverageBounds.max.z, 0}

        // Count first, then fill contiguous lists in paint order. This avoids
        // allocating an array per occupied cell. Pack four indices per row without padding between cells.
        var counts: Array!{u32}
        counts.resize(cellCount)
        for pass in 2
        {
            if pass == 1
            {
                var next = cast(u32, rows.count * Shading.DecalIndicesPerRow)
                for count, index in counts
                {
                    let end = next + count
                    rows[Shading.DecalGridHeaderRows + index] = {cast #bit (f32, next), cast #bit (f32, end), 0, 0}
                    counts[index] = next
                    next = end
                }

                rows.resize(decalIndexRows(next))
            }

            let indices = cast([*] u32, rows.storage())
            for cells, index in ranges
            {
                let first = Shading.DecalGridHeaderRows + cellCount + 4 * cast(u32, index)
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

                            indices[counts[cell]] = first
                            counts[cell] += 1
                        }
                    }
                }
            }
        }

        try .decalGrid.write(.device, rows.toSlice())
    }
}
