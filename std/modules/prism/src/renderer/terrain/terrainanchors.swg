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

private struct TerrainScatterSurface
{
    field, child, relief: TerrainAnchorField
    origin, childOrigin: WorldCell
    share: f32
    stamp: [4] u64
}

private func scatterTerrainCell(coordinate: s32, ratio: s64)->s32
{
    let cell = cast(s64, coordinate)
    return cast(s32, cell / ratio - (cell % ratio < 0 ? 1 : 0))
}

impl TerrainStreaming
{
    private mtd const scatterLattice(tile: u64, width: f64)->TerrainAnchorField
    {
        let found = .cells.cells.tryFind(tile)
        if not found
        {
            return {}
        }

        let renderer = unwrap .cells.renderer
        let streaming = unwrap renderer.meshStreaming
        let mesh = found.value.placements[0].mesh
        let entry = ref streaming.meshes[renderer.streamedPrimitivesOf(mesh)[0]]
        return {entry.scatterAnchorHeights.toSlice(), entry.scatterAnchorQuads, cast(f32, width), 1}
    }

    private mtd const scatterSurfaceAt(cell: WorldCell)->TerrainScatterSurface
    {
        let relief = .refinement.anchorField(cell, .cellSize, .options.tessellation.relief)
        let authored = TerrainScatterSurface{relief: relief, origin: cell, stamp: [0, 0, 0, relief.revision]}
        if not .options.coarseScatterAnchors
        {
            return authored
        }

        var level = .rootLevel
        let mask = cast #bit (s32, ~((1_u32 << level) - 1))
        var origin = WorldCell{cell.x & mask, cell.z & mask}
        let found = .trees.tryFind(origin.id())
        if not found or not .active.contains(origin.id())
        {
            return authored
        }

        let first = found.value.first
        var index: u64
        while level
        {
            let tile = first + index
            let quadrant = terrainQuadrant(cell, level)
            let childIndex = index + 1 + quadrant * terrainTileCount(level - 1)
            let child = first + childIndex
            let childOrigin = terrainChildOrigin(origin, level, quadrant)
            let parentVisible = .cells.isVisible(tile)
            let childVisible = .cells.isVisible(child)
            let morph = .morph.find(tile)
            // A published geomorph has only the child geometry visible. A
            // dither fade has both endpoints visible throughout the handoff.
            let morphing = childVisible and morph != Swag.U64.Max and .morph.groups[morph].published
            let fade = .cells.fades.tryFind(tile)
            let fading = parentVisible and childVisible and fade
            if parentVisible or morphing
            {
                let width = cast(f64, .cellSize) * (1_u32 << level)
                let field = .scatterLattice(tile, width)
                if not field.relief.count
                {
                    return authored
                }

                if morphing or fading
                {
                    let childGrid = .scatterLattice(child, width * 0.5)
                    if childGrid.relief.count
                    {
                        let share = morphing ? terrainMorphWeight(.morph.groups[morph].share) : fade!.value.share
                        return {field, child: childGrid, origin: origin, childOrigin: childOrigin, share: share,
                                stamp: [tile, child, cast #bit (u32, share), 0]}
                    }
                }

                let detail = .refinement.anchorField(origin, width, .options.tessellation.relief)
                return {field, relief: detail, origin: origin, stamp: [tile, 0, 0, detail.revision]}
            }

            if not childVisible and not .requested.contains(child)
            {
                return authored
            }

            index = childIndex
            origin = childOrigin
            level -= 1
        }

        return authored
    }

    // Moves a registered scatter cell with the published near-field relief.
    //
    // Use [[Prism.TerrainTessellationOptions.scatterAnchors]] and cook the placements
    // with [[Prism.TerrainRegion.scatterSurface]]. The scatter streamer must share the
    // terrain's renderer, world and grid origin. Its cell size must divide the terrain's
    // finest tile width. Use this after the terrain
    // update, before showing the cell or submitting a frame. Call it for both sides
    // of a mesh-to-impostor handoff.
    //
    // By default this adds the rendered relief to the authored vertical placement.
    // [[Prism.TerrainStreamingOptions.coarseScatterAnchors]] also follows the drawn coarse
    // surface and its transitions. In that mode the placement origin must lie on the
    // cooked terrain, since the coarse surface supplies its vertical position. A missing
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
        let surface = .scatterSurfaceAt(tile)
        let owner = .cells.mountId
        let grounded = surface.stamp != [0_u64, 0, 0, 0]
        if (surface.stamp == cell.terrainAnchorStamp and cell.terrainAnchorOwner == owner) or
           (not grounded and cell.terrainAnchorBase.isEmpty())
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
        let dx = cast(f32, cast(s64, cell.coordinate.x) - cast(s64, surface.origin.x) * ratio) * stream.cellSize
        let dz = cast(f32, cast(s64, cell.coordinate.z) - cast(s64, surface.origin.z) * ratio) * stream.cellSize
        let childX = cast(f32, cast(s64, surface.origin.x) - surface.childOrigin.x) * .cellSize
        let childZ = cast(f32, cast(s64, surface.origin.z) - surface.childOrigin.z) * .cellSize
        for ref placement, index in cell.placements
        {
            let x = dx + placement.transform.m[3, 0]
            let z = dz + placement.transform.m[3, 2]
            var y = surface.field.relief.count ? surface.field.offset(x, z) : cell.terrainAnchorBase[index]
            if surface.child.relief.count
            {
                y = Math.lerp(y, surface.child.offset(x + childX, z + childZ), surface.share)
            }

            if surface.relief.revision
            {
                y += surface.relief.offset(x, z)
            }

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
        cell.terrainAnchorStamp = surface.stamp
        if not grounded
        {
            cell.terrainAnchorBase.free()
        }
    }
}
