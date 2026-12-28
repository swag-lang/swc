#global public

using Core, Core.Math

internal struct TerrainAnchorField
{
    relief: [..] const f32 = []
    quads: u32
    width, amount: f32
    revision: u64
}

internal impl TerrainAnchorField
{
    mtd const offset(x, z: f32)->f32
    {
        if not (x >= 0 and z >= 0 and x <= .width and z <= .width)
        {
            return 0
        }

        let scale = cast(f32, .quads) / .width
        let gx = Math.clamp(x * scale, 0, .quads)
        let gz = Math.clamp(z * scale, 0, .quads)
        let qx = Math.min(cast(u32, gx), .quads - 1)
        let qz = Math.min(cast(u32, gz), .quads - 1)
        let u = gx - qx
        let v = gz - qz
        let stride = .quads + 1
        let a = qz * stride + qx
        let b = .relief[a + 1]
        let c = .relief[a + stride]
        // The raster mesh splits each quad along the edge between b and c.
        let height = u + v <= 1 ? .relief[a] * (1 - u - v) + b * u + c * v :
                                  .relief[a + stride + 1] * (u + v - 1) + b * (1 - v) + c * (1 - u)
        return .amount * height
    }
}

private func scatterTerrainCell(coordinate: s32, ratio: s64)->s32
{
    let cell = cast(s64, coordinate)
    return cast(s32, cell / ratio - (cell % ratio < 0 ? 1 : 0))
}

impl TerrainStreaming
{
    // Moves a registered scatter cell with the published near-field relief.
    //
    // Use [[Prism.TerrainTessellationOptions.scatterAnchors]] and cook the placements
    // with [[Prism.TerrainRegion.scatterSurface]]. The scatter streamer must share the
    // terrain's renderer, world and grid origin. Its cell size must divide the terrain's
    // finest tile width. Use this after the terrain
    // update, before showing the cell or submitting a frame. Call it for both sides
    // of a mesh-to-impostor handoff.
    //
    // This adds the rendered relief to the authored vertical placement. If the
    // finest tile has no sampled patch, it uses the authored placements. A missing
    // registration needs no update. A different grid fails with BadParameterError.
    mtd const alignScatterCell(stream: *WorldStreaming, id: u64) fail
    {
        let ratio = cast(s64, .cellSize / stream.cellSize)
        if stream.renderer != .cells.renderer or stream.world != .cells.world or .cellSize % stream.cellSize or
           stream.origin.x != cast(s64, .gridOrigin.x) * ratio or stream.origin.z != cast(s64, .gridOrigin.z) * ratio
        {
            fail Errors.BadParameterError{"terrain scatter anchors need the same grid, renderer and world"}
        }

        let found = stream.cells.tryFind(id)
        if not found
        {
            return
        }

        let cell = ref found.value
        if not cell.onGrid
        {
            fail Errors.BadParameterError{"terrain scatter anchors need a grid cell"}
        }

        let tile = WorldCell{scatterTerrainCell(cell.coordinate.x, ratio), scatterTerrainCell(cell.coordinate.z, ratio)}
        let field = .refinement.anchorField(tile, .cellSize, .options.tessellation.relief)
        let owner = .cells.mountId
        if (field.revision == cell.terrainAnchorRevision and cell.terrainAnchorOwner == owner) or
           (not field.revision and cell.terrainAnchorBase.isEmpty())
        {
            return
        }

        (unwrap stream.renderer).finishFrames()
        if cell.terrainAnchorBase.isEmpty()
        {
            cell.terrainAnchorBase.reserve(cell.placements.count)
            for ref placement in cell.placements
            {
                cell.terrainAnchorBase.add(placement.transform.m[3, 1])
            }
        }

        let world = unwrap stream.world
        let dx = cast(f32, cast(s64, cell.coordinate.x) - cast(s64, tile.x) * ratio) * stream.cellSize
        let dz = cast(f32, cast(s64, cell.coordinate.z) - cast(s64, tile.z) * ratio) * stream.cellSize
        for ref placement, index in cell.placements
        {
            let offset = field.revision ? field.offset(dx + placement.transform.m[3, 0], dz + placement.transform.m[3, 2]) : 0
            let y = cell.terrainAnchorBase[index] + offset
            if y == placement.transform.m[3, 1]
            {
                continue
            }

            placement.transform.m[3, 1] = y
            if index < cell.instances.count
            {
                let instance = cell.instances[index]
                if world.contains(instance)
                {
                    var transform = world.transforms[instance.slot]
                    transform.m[3, 1] = y
                    world.setTransform(instance, transform)
                }
            }
        }

        cell.prepared.clear()
        cell.terrainAnchorOwner = owner
        cell.terrainAnchorRevision = field.revision
        if not field.revision
        {
            cell.terrainAnchorBase.free()
        }
    }
}
