#global public

using Core, Core.Math

// Sets the distance and admission budgets for a terrain clipmap.
struct TerrainStreamingOptions
{
    public
    {
        regionRadius:      u8  = 1        // Coarsest regions kept on each side of the camera's region.
        refineDistance:    f32 = 1.5      // Refine within this many tile widths of the tile's bounds.
        hysteresis:        f32 = 0.5      // Extra tile widths retained after making a tile detailed.
        transitionSeconds: f32 = 0.25     // Duration of the complementary camera transition.
        maxTiles:          u32 = 256      // Maximum requested tiles, including hidden fallbacks.
        requestsPerFrame:  u32 = 16       // Maximum new tile requests in a call to update.
    }
}

// Counts terrain tile requests after an update.
struct TerrainStreamingStats
{
    public
    {
        requested:   u32     // Active requests, including hidden fallbacks and pending loads.
        newRequests: u32     // Tile requests issued in the last update.
    }
}

private enum TerrainDetail
{
    Pending
    Coarse
    Fading
    Detailed
}

private struct TerrainTree
{
    origin: WorldCell
    first:  u64
    nodes:  Array!{HlodCell}
}

// Streams nested terrain levels into the same render world as static and dynamic scene objects.
//
// Mounted regions use one aligned finest grid and one root level. The controller prioritizes
// coarse coverage and keeps parents resident through refinement. It submits terrain as regular
// Prism geometry, so the existing color, depth, shadow and traced lighting passes see the cut.
// Create, update and drop this controller on the renderer thread between frames.
#[Swag.NoCopy, Swag.Opaque]
struct TerrainStreaming
{
    cells:     WorldStreaming
    options:   TerrainStreamingOptions
    cellSize:  u32
    rootLevel: u8
    nextId:    u64 = 1
    trees:     HashTable!{u64, TerrainTree}
    requested: HashTable!{u64, TerrainDetail}
    wanted:    Array!{WorldCell}
    active:    HashSet!{u64}
    retiring:  Array!{u64}
    stats:     TerrainStreamingStats
}

impl TerrainStreaming
{
    // Creates the controller for an uploaded renderer and its extracted world.
    //
    // `origin` is the finest cell at the renderer's local origin. `rootLevel` is the level of
    // all mounted regions. The renderer and world must outlive the controller. Renderer
    // requirements follow [[Prism.WorldStreaming.create]]. Invalid budgets or grid settings
    // report `BadParameterError`.
    func create(renderer: *Renderer, world: *RenderWorld, origin: WorldCell, cellSize: u32, rootLevel: u8, options: TerrainStreamingOptions = {})->TerrainStreaming fail
        where ends renderer
    {
        let side = 2_u32 * options.regionRadius + 1
        if not cellSize or
           rootLevel > 30 or
           options.maxTiles < side * side or
           not options.requestsPerFrame or
           not Math.isFinite(options.refineDistance) or
           options.refineDistance < 1 or
           not Math.isFinite(options.hysteresis) or
           options.hysteresis < 0 or
           not Math.isFinite(options.transitionSeconds) or
           options.transitionSeconds < 0
        {
            fail Errors.BadParameterError{"invalid terrain streaming grid or budgets"}
        }

        var cells = try WorldStreaming.create(renderer, world)
        try cells.setGridOrigin(origin, cellSize)
        return {cells: #move cells, options: options, cellSize: cellSize, rootLevel: rootLevel}
    }

    // Rebases visible terrain without changing absolute coordinates or releasing any requests.
    //
    // Shift other systems and the camera to the same origin. History resets follow
    // [[Prism.WorldStreaming.setGridOrigin]].
    mtd setGridOrigin(origin: WorldCell) fail => try .cells.setGridOrigin(origin, .cellSize)

    // Registers a prepared region without reading its geometry or creating tile instances.
    //
    // This operation consumes the region on success. Use [[Prism.TerrainStreaming.mountStep]]
    // to spread the work over multiple frames.
    mtd mount(region: *TerrainRegion) fail
    {
        discard try .mountStep(region, {Swag.U32.Max, Swag.U32.Max, 0})
    }

    // Advances a regional mount and returns true when its tiles may be requested.
    //
    // Use the same controller for successive calls. The region grid must match and its origin
    // must not already be mounted. Progress and budgets follow [[Prism.WorldStreaming.mountHlodStep]].
    mtd mountStep(region: *TerrainRegion, budget: HlodMountBudget = {})->bool fail
    {
        let key   = region.origin.id()
        let count = terrainTileCount(region.level)
        if region.level != .rootLevel or
           region.region.cellSize != .cellSize or
           .trees.contains(key) or
           count > Swag.U64.Max - .nextId
        {
            fail Errors.BadParameterError{"invalid, duplicate or incompatible terrain region"}
        }

        var nodes = try .cells.mountHlodStep(ref region.region, budget)
        if nodes.isEmpty()
        {
            return false
        }

        var tree = TerrainTree{origin: region.origin, first: .nextId, nodes: #move nodes}
        .nextId += count
        discard .trees.add(key, #move tree)
        return true
    }

    // Reserves renderer catalog space for `count` terrain tiles before mounting regions.
    //
    // Each tile owns one mesh and primitive. Errors follow [[Prism.WorldStreaming.reserveHlod]].
    mtd reserveTiles(count: u32) fail => try .cells.reserveHlod(count, count)

    // Updates requests and LOD selection around the camera's absolute finest cell.
    //
    // Call once between renders. Start with coarse coverage, then finer groups as their
    // resources become drawable. Release regions outside the coarse window. Use an elapsed time
    // at least as large as the configured transition duration to make a cut immediate.
    // Invalid time reports `BadParameterError` without changing the resident set.
    mtd update(focus: WorldCell, elapsedSeconds: f32)->TerrainStreamingStats fail
    {
        if not Math.isFinite(elapsedSeconds) or elapsedSeconds < 0
        {
            fail Errors.BadParameterError{"terrain frame time must be finite and nonnegative"}
        }

        .stats.newRequests = 0
        let width  = 1_s64 << .rootLevel
        let center = WorldCell{focus.x >> .rootLevel, focus.z >> .rootLevel}
        discard center.plan(center, ref .wanted, radius: .options.regionRadius, ahead: 0)

        // Clip the coarse coordinates before expanding them back into the finest grid.
        var kept: u64
        for tile in .wanted
        {
            let x = cast(s64, tile.x) * width
            let z = cast(s64, tile.z) * width
            if x >= Swag.S32.Min and x <= Swag.S32.Max and z >= Swag.S32.Min and z <= Swag.S32.Max
            {
                .wanted[kept] = {cast(s32, x), cast(s32, z)}
                kept += 1
            }
        }

        .wanted.resize(kept)

        let radius = cast(s64, .options.regionRadius)
        .retiring.clear()
        for key in .active
        {
            let tree = unwrap .trees.tryFind(key)
            let dx   = cast(s64, tree.value.origin.x >> .rootLevel) - center.x
            let dz   = cast(s64, tree.value.origin.z >> .rootLevel) - center.z
            if Math.abs(dx) > radius or Math.abs(dz) > radius
            {
                .retiring.add(key)
            }
        }

        for key in .retiring
        {
            let tree = unwrap .trees.tryFind(key)
            .removeTile(tree.value.first, .rootLevel)
            discard .active.remove(key)
        }

        // Admit the roots before any new details. A retained parent can then cover a group
        // even when a burst of streaming saturates the frame or residency budget.
        for tile in .wanted
        {
            let key = tile.id()
            if let found = .trees.tryFind(key)
            {
                let tree = ref found.value
                if try .request(tree.first, tree.nodes[0].placements[0].mesh, tile)
                {
                    discard .active.add(key)
                }
            }
        }

        for tile in .wanted
        {
            if let found = .trees.tryFind(tile.id())
            {
                let tree = ref found.value
                if let root = .requested.tryFind(tree.first)
                {
                    if root.value == .Pending
                    {
                        if not .cells.isReady(tree.first, .SecondaryTextureFallbacks)
                        {
                            continue
                        }

                        .cells.setVisible(tree.first, true)
                        root.value = .Coarse
                    }

                    discard try .advance(tree, 0, tile, .rootLevel, focus, elapsedSeconds, true)
                }
            }
        }

        .stats.requested = cast(u32, .requested.count)
        return .stats
    }

    // Returns the number of active and newly issued requests from the last update.
    mtd const streamingStats()->TerrainStreamingStats => .stats

    // Releases every tile and resets the selection. Mounted indexes remain reusable.
    mtd clear()
    {
        .cells.clear()
        .requested.clear()
        .active.clear()
        .stats = {}
    }

    private mtd request(id: u64, mesh: u32, origin: WorldCell)->bool fail
    {
        if .requested.contains(id)
        {
            return true
        }

        if .stats.newRequests >= .options.requestsPerFrame or .requested.count >= .options.maxTiles
        {
            return false
        }

        let placement: [1] StreamCellPlacement = [{mesh, Matrix4x4.createIdentity()}]
        try .cells.registerCell(id, placement, true, origin)
        discard .requested.add(id, TerrainDetail.Pending)
        .stats.newRequests += 1
        return true
    }

    private mtd removeTile(id: u64, level: u8)
    {
        if not .requested.contains(id)
        {
            return
        }

        if level
        {
            let stride = terrainTileCount(level - 1)
            for quadrant in 4
            {
                .removeTile(id + 1 + quadrant * stride, level - 1)
            }
        }

        .cells.remove(id)
        discard .requested.remove(id)
    }

    private mtd wantsChildren(origin: WorldCell, level: u8, focus: WorldCell, detail: TerrainDetail)->bool
    {
        let width = 1_s64 << level
        let dx    = cast(s64, focus.x) - cast(s64, origin.x)
        let dz    = cast(s64, focus.z) - cast(s64, origin.z)
        let x     = Math.max(-dx, dx - width + 1)
        let z     = Math.max(-dz, dz - width + 1)
        let extra = detail == .Coarse ? 0 : .options.hysteresis
        return cast(f64, Math.max(x, z)) < cast(f64, width) * (cast(f64, .options.refineDistance) + cast(f64, extra))
    }

    // Returns true when this subtree has collapsed to the tile itself. A parent and its
    // grandchildren never fade together, so all passes can use one consistent hierarchy cut.
    private mtd advance(tree: *const TerrainTree, index: u64, origin: WorldCell, level: u8, focus: WorldCell, elapsed: f32, refine: bool)->bool fail
    {
        if not level
        {
            return true
        }

        let id     = tree.first + index
        let detail = (unwrap .requested.tryFind(id)).value
        let finer  = refine and .wantsChildren(origin, level, focus, detail)
        let stride = terrainTileCount(level - 1)
        var children: [4] u64
        for quadrant in 4
        {
            children[quadrant] = id + 1 + quadrant * stride
        }

        if detail == .Detailed
        {
            let middle         = terrainChildOrigin(origin, level, 3)
            let dx             = cast(s64, focus.x) - middle.x
            let dz             = cast(s64, focus.z) - middle.z
            let nearest        = (dx >= 0 ? 1_u32 : 0_u32) | (dz >= 0 ? 2_u32 : 0_u32)
            let axis           = Math.abs(dx) <= Math.abs(dz) ? 1_u32 : 2_u32
            let order: [4] u32 = [nearest, nearest ^ axis, nearest ^ (axis ^ 3), nearest ^ 3]
            var collapsed      = true
            for quadrant in order
            {
                let child = children[quadrant] - tree.first
                let done  = try .advance(tree, child, terrainChildOrigin(origin, level, quadrant), level - 1, focus, elapsed, finer)
                collapsed = collapsed and done
            }

            if finer or not collapsed
            {
                return false
            }
        }

        if finer
        {
            var missing = 0_u32
            for child in children where not .requested.contains(child)
            {
                missing += 1
            }

            let reserve = .wanted.count - .active.count
            if .requested.count + missing + reserve > .options.maxTiles
            {
                return true
            }

            for quadrant in 4_u32
            {
                let child = children[quadrant]
                if not try .request(child, tree.nodes[child - tree.first].placements[0].mesh, terrainChildOrigin(origin, level, quadrant))
                {
                    return true
                }
            }

            for child in children where not .cells.terrainReady(child)
            {
                return true
            }

            let done = .cells.advanceDetail(id, children, true, elapsed, .options.transitionSeconds)
            (unwrap .requested.tryFind(id)).value = done ? .Detailed : .Fading
            if done
            {
                for child in children
                {
                    (unwrap .requested.tryFind(child)).value = .Coarse
                }
            }

            return false
        }

        if detail != .Coarse
        {
            if not .cells.terrainReady(id)
            {
                return false
            }

            (unwrap .requested.tryFind(id)).value = .Fading
            if not .cells.advanceDetail(id, children, false, elapsed, .options.transitionSeconds)
            {
                return false
            }

            (unwrap .requested.tryFind(id)).value = .Coarse
        }

        for child in children
        {
            .removeTile(child, level - 1)
        }

        return true
    }
}

private impl WorldStreaming
{
    // Check traced coverage as well as draw readiness before switching a resident group.
    mtd const terrainReady(id: u64)->bool
    {
        if not .isReady(id, .SecondaryTextureFallbacks)
        {
            return false
        }

        let renderer = unwrap .renderer
        if not renderer.rayScene.uploaded
        {
            return true
        }

        if let streaming = renderer.meshStreaming
        {
            let cell = unwrap .cells.tryFind(id)
            for mesh in cell.value.meshes
            {
                for index in renderer.streamedPrimitivesOf(mesh) where index != MeshStreaming.NotStreamed
                {
                    let streamed = ref streaming.meshes[index]
                    if streamed.proxyBound >= 0 and
                       (not renderer.rayScene.spans[streamed.primitive].streamed or
                        renderer.rayScene.pendingUpload or
                        renderer.rayStructures.pendingProxies)
                    {
                        return false
                    }
                }
            }
        }

        return true
    }
}
