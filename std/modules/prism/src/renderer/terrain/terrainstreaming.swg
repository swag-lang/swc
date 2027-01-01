#global public

using Core, Core.Math

// A scatter or HLOD grid that shares the render origin of a [[Prism.TerrainStreaming]].
struct TerrainOriginGrid
{
    public
    {
        stream:   *WorldStreaming     // A distinct controller of the same renderer and world.
        cellSize: u32                // Width in meters. A positive divisor of the finest terrain cell width.
    }
}

// Sets the LOD and admission budgets for a stream of terrain tiles.
struct TerrainStreamingOptions
{
    public
    {
        regionRadius:      u8  = 1        // Coarsest regions kept on each side of the camera's region.
        refineDistance:    f32 = 1.5      // Refine within this many tile widths of the tile's bounds.
        hysteresis:        f32 = 0.5      // Extra tile widths retained after making a tile detailed.
        transitionSeconds: f32            // Optional dither duration for the cell-based update, in seconds.
        maxTiles:          u32            // Maximum requested tiles, including hidden fallbacks. Zero follows the memory of the machine, with 256 at least.
        requestsPerFrame:  u32            // Maximum new tile requests in a frame. Zero follows the reads that the machine keeps in flight, 32 at least.
        pixelError:        f32 = 2        // Refinement threshold for a camera update, in pixels.
        pixelHysteresis:   f32 = 0.25     // Fraction below the pixel threshold required to coarsen.
        geomorphSeconds:   f32            // Geometric parent-child transition in seconds. Zero uses the original cut policy.
        tessellation:      TerrainTessellationOptions   // Near-field patch limits for view-based updates.
    }
}

// Counts terrain tile requests after an update.
struct TerrainStreamingStats
{
    public
    {
        requested:   u32     // Active requests, including hidden fallbacks and pending loads.
        newRequests: u32     // Tile requests issued in the last update.
        refinedPatches: u32  // Published GPU patches with nonzero geometric detail.
        morphingGroups: u32  // Sibling groups currently preparing or morphing.
        morphedSplits:  u64  // Completed geometric refinements since creation or the last clear.
        morphedMerges:  u64  // Completed geometric coarsenings since creation or the last clear.
        refinedBytes:   u64  // Allocated refinement buffers, including patches waiting for GPU retirement.
        refinedTriangles: u64 // Triangles in the currently published refinement patches.

        // Patch index buffers generated since creation or the last clear.
        refinementTopologyBuilds: u64

        // Index bytes written by patch compute submissions since creation or the last clear.
        refinementTopologyBytes: u64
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
    firstMesh: u32
    meshes: Array!{u32} // Only needed when other mounts interleave with this region.
    errors: Array!{TerrainTileError}
}

private impl TerrainTree
{
    mtd const meshAt(index: u64)->u32 => .meshes.isEmpty() ? .firstMesh + cast(u32, index) : .meshes[index]
}

internal struct TerrainLodView
{
    eye:          Vector3
    pixelScale:   f64
    orthographic: bool
    hasFrustum:   bool
    frustum:      CullPlanes
}

private struct TerrainLodCandidate
{
    region:   u64
    index:    u64
    origin:   WorldCell
    level:    u8
    nearEye:  bool
    score:    f64
}

private func compareTerrainCandidates(a, b: *const TerrainLodCandidate)->s32
{
    if a.nearEye != b.nearEye
    {
        return a.nearEye ? -1 : 1
    }
    if a.score != b.score
    {
        return a.score > b.score ? -1 : 1
    }

    return a.region == b.region ? a.index <=> b.index : a.region <=> b.region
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
    cells:      WorldStreaming
    options:    TerrainStreamingOptions
    cellSize:   u32
    gridOrigin: WorldCell
    rootLevel: u8
    nextId:    u64 = 1
    trees:     HashTable!{u64, TerrainTree}
    requested: HashTable!{u64, TerrainDetail}
    planned:   HashSet!{u64}
    viewQueue: PriorityQueue!{TerrainLodCandidate}
    wanted:    Array!{WorldCell}
    active:    HashSet!{u64}
    retiring:  Array!{u64}
    rootReserve: u32
    catalogSealed: bool
    stats:      TerrainStreamingStats
    refinement: TerrainRefinement
    morph: TerrainMorph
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
        // A tile holds a few megabytes of geometry, maps and index.
        const TileBytes = 4_u64 * 1024 * 1024
        let maxTiles     = options.maxTiles ? options.maxTiles : cast(u32, Hardware.itemShare(256, TileBytes))
        let side         = 2_u32 * options.regionRadius + 1
        let tessellation = options.tessellation
        if not cellSize or
           rootLevel > 30 or
           maxTiles < side * side or
           not Math.isFinite(options.refineDistance) or
           options.refineDistance < 1 or
           not Math.isFinite(options.hysteresis) or
           options.hysteresis < 0 or
           not Math.isFinite(options.transitionSeconds) or
           options.transitionSeconds < 0 or
           not Math.isFinite(options.geomorphSeconds) or
           options.geomorphSeconds < 0 or
           not Math.isFinite(options.pixelError) or
           options.pixelError <= 0 or
           not Math.isFinite(options.pixelHysteresis) or
           options.pixelHysteresis < 0 or
           options.pixelHysteresis >= 1 or
           not Math.isFinite(tessellation.radius) or
           tessellation.radius <= 0 or
           not Math.isFinite(tessellation.relief) or
           tessellation.relief < 0 or
           not Math.isFinite(tessellation.seconds) or
           tessellation.seconds <= 0 or
           tessellation.subdivisions < 1 or
           tessellation.subdivisions > 2
        {
            fail Errors.BadParameterError{"invalid terrain streaming grid or budgets"}
        }

        var cells = try WorldStreaming.create(renderer, world)
        try cells.setGridOrigin(origin, cellSize)
        var policy   = options
        policy.maxTiles         = maxTiles
        policy.requestsPerFrame = options.requestsPerFrame ? options.requestsPerFrame : StreamingScheduler.readsInFlight()
        let features = renderer.device.features()
        if not features.compute or not features.storageBuffers or not tessellation.relief
        {
            policy.tessellation.maxPatches = 0
        }

        if policy.tessellation.maxPatches and renderer.pipelineAdoption and not renderer.hasFrameInFlight()
        {
            if renderer.device is Gpu.IPipelinePreparation as preparation
            {
                TerrainRefinement.queuePipelines(preparation)
            }
        }

        var morph: TerrainMorph
        if policy.geomorphSeconds > 0 and features.compute and features.storageBuffers
        {
            morph = try TerrainMorph.create(renderer)
        }

        return {cells: #move cells, options: policy, cellSize: cellSize, gridOrigin: origin,
                rootLevel: rootLevel, viewQueue: PriorityQueue!{TerrainLodCandidate}.create(ref compareTerrainCandidates),
                morph: #move morph}
    }

    mtd opDrop()
    {
        .morph.release(ref .cells)
        .refinement.release(ref .cells)
    }

    // Rebases visible terrain without changing absolute coordinates or releasing any requests.
    //
    // Shift other systems and the camera to the same origin. History resets follow
    // [[Prism.WorldStreaming.setGridOrigin]], including the option to preserve exposure.
    mtd setGridOrigin(origin: WorldCell, preserveExposure = false) fail
    {
        try .cells.setGridOrigin(origin, .cellSize, preserveExposure)
        .gridOrigin = origin
    }

    // Rebases visible terrain and the given scatter or HLOD grids in one update.
    //
    // Call between frames on the renderer thread. Every grid is checked before any placements
    // or view histories change. Fails with BadParameterError for a different renderer or world,
    // a duplicate streamer, an unaligned cell width or an origin outside a grid's signed range.
    // The host can move its camera and other objects once this call succeeds.
    // Use `preserveExposure` for continuous camera views as in [[Prism.WorldStreaming.setGridOrigin]].
    mtd setGridOrigin(origin: WorldCell, grids: [..] const TerrainOriginGrid, preserveExposure = false) fail
    {
        var seen: HashSet!{*WorldStreaming}
        discard seen.add(ref .cells)
        var changes: Array!{struct {stream: *WorldStreaming, origin: WorldCell, width: u32}}
        if not .cells.matchesGridOrigin(origin, .cellSize)
        {
            changes.add({ref .cells, origin, .cellSize})
        }

        for grid in grids
        {
            if seen.contains(grid.stream)
            {
                fail Errors.BadParameterError{"each origin grid needs a distinct streamer"}
            }

            discard seen.add(grid.stream)
            let converted = try .scatterOrigin(grid.stream, origin, grid.cellSize)
            if not grid.stream.matchesGridOrigin(converted, grid.cellSize)
            {
                changes.add({grid.stream, converted, grid.cellSize})
            }
        }

        if not changes.isEmpty()
        {
            .cells.prepareGridRebase(preserveExposure)
            var moved = false
            for change in changes
            {
                moved = change.stream.applyGridOrigin(change.origin, change.width) or moved
            }

            if moved
            {
                (unwrap .cells.world).notePlacementChange(depthChanged: true)
            }
        }

        .gridOrigin = origin
    }

    // Rebases a scatter streamer to the terrain's render origin.
    //
    // Use this before registering or updating cell-local details and HLOD proxies. The two
    // controllers must share a renderer and world. `cellSize` must divide the finest terrain
    // cell width, and the converted origin must fit the scatter grid. Invalid grids fail with
    // BadParameterError. The streamer keeps its current instances and residency.
    mtd const setScatterOrigin(stream: *WorldStreaming, cellSize: u32) fail
    {
        let converted = try .scatterOrigin(stream, .gridOrigin, cellSize)
        try stream.setGridOrigin(converted, cellSize)
    }

    private mtd const scatterOrigin(stream: *const WorldStreaming, origin: WorldCell, cellSize: u32)->WorldCell fail
    {
        if not cellSize or .cellSize % cellSize or stream.renderer != .cells.renderer or stream.world != .cells.world
        {
            fail Errors.BadParameterError{"scatter needs a matching terrain world and aligned cells"}
        }

        let ratio = cast(s64, .cellSize / cellSize)
        let x = cast(s64, origin.x) * ratio
        let z = cast(s64, origin.z) * ratio
        if x < Swag.S32.Min or x > Swag.S32.Max or z < Swag.S32.Min or z > Swag.S32.Max
        {
            fail Errors.BadParameterError{"terrain origin is outside the scatter grid"}
        }

        return {cast(s32, x), cast(s32, z)}
    }

    // Reports whether a finest-grid cell is covered by drawn terrain at or below `maxLevel`.
    //
    // Query after [[Prism.TerrainStreaming.updateView]]. Level zero is the surface used by
    // [[Prism.TerrainRegion.scatterSurface]]. A distant proxy can accept a coarser level.
    // `maxError` bounds the difference in meters from the cooked finest surface, including
    // the maximum relief of any patch currently drawn there. Older indexes without errors
    // report their coarser levels only with the default bound.
    // Pending requests and hidden fallbacks do not count as coverage.
    mtd const hasCoverage(cell: WorldCell, maxLevel: u8 = 0, maxError: f32 = Swag.F32.Max)->bool
    {
        var level = .rootLevel
        let mask = cast #bit (s32, ~((1_u32 << level) - 1))
        let origin = WorldCell{cell.x & mask, cell.z & mask}
        let found = .trees.tryFind(origin.id())
        if not found or not .active.contains(origin.id())
        {
            return false
        }

        let tree = ref found.value
        var index: u64
        for
        {
            let tile = tree.first + index
            if level <= maxLevel and .cells.isVisible(tile)
            {
                let error = not level ? 0 : (index < tree.errors.count ? tree.errors[index].meters : Swag.F32.Max)
                if maxError == Swag.F32.Max or
                   cast(f64, error) + .refinement.reliefAt(tile, .options.tessellation.relief) <= maxError
                {
                    return true
                }
            }

            if not level
            {
                return false
            }

            let child = index + 1 + terrainQuadrant(cell, level) * terrainTileCount(level - 1)
            let morph = .morph.find(tree.first + index)
            if morph != Swag.U64.Max
            {
                // Both endpoint errors bound the visible surface because the child
                // triangles partition the parent triangles. A caller without a finite
                // tolerance still waits for the fine endpoint before accepting its LOD.
                let parentError = index < tree.errors.count ? tree.errors[index].meters : Swag.F32.Max
                if maxError == Swag.F32.Max or not .cells.isVisible(tree.first + child)
                {
                    return level <= maxLevel and parentError <= maxError
                }

                let childError = level == 1 ? 0 : child < tree.errors.count ? tree.errors[child].meters : Swag.F32.Max
                let weight = cast(f64, terrainMorphWeight(.morph.groups[morph].share))
                let error = (1 - weight) * parentError + weight * childError
                return level - 1 <= maxLevel and error <= maxError
            }

            index = child
            level -= 1
        }
    }

    // Registers a prepared region without reading its geometry or creating tile instances.
    //
    // This operation consumes the region on success. Use [[Prism.TerrainStreaming.mountStep]]
    // to spread the work over multiple frames. A sealed catalog rejects additional mounts.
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
        try .requireOpenCatalog()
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

        // Origins, children and placements of a complete terrain tree follow from its grid.
        // Keep only the mesh mapping and errors after the shared HLOD catalog has registered it.
        let first = nodes[0].placements[0].mesh
        var tree = TerrainTree{origin: region.origin, first: .nextId, firstMesh: first, errors: #move region.errors}
        for ref node, index in nodes where node.placements[0].mesh != cast(u64, first) + index
        {
            tree.meshes.reserve(nodes.count)
            for ref entry in nodes
            {
                tree.meshes.add(entry.placements[0].mesh)
            }

            break
        }
        .nextId += count
        discard .trees.add(key, #move tree)
        return true
    }

    // Fixes the number of registered terrain catalog slots until this controller is dropped.
    //
    // Finish the initial mounts before sealing. Continue with
    // [[Prism.TerrainStreaming.replaceRegion]] to change which regions occupy the slots.
    // The existing regions remain drawable and other asset controllers can still add assets.
    mtd sealCatalog()
    {
        .catalogSealed = true
    }

    private mtd const requireOpenCatalog() fail
    {
        if .catalogSealed
        {
            fail Errors.BadParameterError{"the terrain catalog is sealed"}
        }
    }

    // Replaces an inactive region in its existing catalog slots. The replacement must have
    // the same grid and root level and may use a different origin and terrain material.
    //
    // Mount a fixed number of regions at startup, then reuse their slots to bound catalog
    // growth along a route. Move the cut away from a region before replacing it. The call
    // returns false while its tiles, frame readers, or traced proxies are still active.
    // Retry between frames while servicing streaming. A false result leaves both regions
    // unchanged. On success the replacement is consumed. Other meshes keep their IDs.
    //
    // Fails with BadParameterError for an unknown slot, an incompatible or started region,
    // a duplicate origin or material outside the shared catalog.
    mtd replaceRegion(previous: WorldCell, region: *TerrainRegion)->bool fail
    {
        let oldKey = previous.id()
        let key = region.origin.id()
        let count = terrainTileCount(.rootLevel)
        let found = .trees.tryFind(oldKey)
        let renderer = unwrap .cells.renderer
        if not found or region.level != .rootLevel or region.region.cellSize != .cellSize or
           region.region.owner or region.region.nodes.count != count or region.region.catalog.meshes.count != count or
           region.region.requiredMaterials > renderer.defaultMaterial or (key != oldKey and .trees.contains(key)) or
           count > Swag.U64.Max - .nextId
        {
            fail Errors.BadParameterError{"invalid terrain catalogue slot or replacement"}
        }

        if .active.contains(oldKey)
        {
            return false
        }

        // A caller can retry while the last frame still reads this catalogue.
        for ref slot in renderer.frameSlots where slot.pending and not slot.jobs.isDone()
        {
            return false
        }

        let tree = ref found.value
        for ref node in region.region.nodes
        {
            let mesh = ref region.region.catalog.meshes[node.placements[0].mesh]
            if mesh.primitives.count != 1 or not mesh.primitives[0].deferred.terrain
            {
                fail Errors.BadParameterError{"replacement contains a non-terrain mesh"}
            }
        }

        renderer.finishFrames()
        for ticket in renderer.frames.tickets where ticket.isValid() and not renderer.device.isComplete(ticket)
        {
            return false
        }

        let world = unwrap .cells.world
        let streaming = unwrap renderer.meshStreaming
        var slots: HashSet!{u32}
        for index in count
        {
            let mesh = tree.meshAt(index)
            let primitive = renderer.meshFirst[mesh]
            let entry = ref streaming.meshes[streaming.byPrimitive[primitive]]
            if renderer.cellMeshRefs[mesh] or renderer.explicitMeshStreams.contains(mesh) or entry.stage != .Dormant
            {
                return false
            }

            if renderer.rayScene.uploaded and
               (renderer.rayScene.pendingUpload or renderer.rayStructures.pendingProxies or renderer.rayScene.spans[primitive].streamed)
            {
                return false
            }

            discard slots.add(mesh)
        }

        for mesh in world.meshes where slots.contains(mesh)
        {
            return false
        }

        for ref node, index in region.region.nodes
        {
            let mesh = tree.meshAt(index)
            let primitive = renderer.meshFirst[mesh]
            let part = ref region.region.catalog.meshes[node.placements[0].mesh].primitives[0]
            let bounds = WorldBox.from(part.bounds())
            world.meshBoxes[mesh] = bounds
            world.primitiveBoxes[primitive] = bounds
            renderer.replaceTerrainMesh(mesh, part)
        }

        var replacement = TerrainTree{origin: region.origin, first: .nextId, firstMesh: tree.firstMesh,
                                      meshes: #move tree.meshes, errors: #move region.errors}
        .nextId += count

        // Rehash into the same capacity and drop the evicted area immediately.
        // Deleted entries would keep error tables and eventually grow the index.
        var trees: HashTable!{u64, TerrainTree}
        trees.reserve(.trees.capacity)
        for ref existingKey, existing in .trees where deref existingKey != oldKey
        {
            discard trees.add(deref existingKey, #move deref existing)
        }

        discard trees.add(key, #move replacement)
        .trees = #move trees
        region.region.nodes.free()
        region.region.catalog.meshes.free()
        region.region.meshIds.free()
        region.region.remainingParts = 0
        renderer.dropRetainedShadows = true
        world.restartChanges()
        return true
    }

    // Reserves renderer catalog space for `count` terrain tiles before mounting regions.
    //
    // Each tile owns one mesh and primitive. Errors follow [[Prism.WorldStreaming.reserveHlod]].
    // A sealed catalog cannot reserve additional slots.
    mtd reserveTiles(count: u32) fail
    {
        try .requireOpenCatalog()
        try .cells.reserveHlod(count, count)
    }

    // Updates requests and chooses levels by distance from an absolute finest cell.
    //
    // Call once between renders. Coarse coverage appears first, followed by finer groups
    // as their resources become drawable. Regions outside the coarse window are released.
    // See [[Prism.TerrainStreaming.updateView]] for camera-dependent selection.
    mtd update(focus: WorldCell, elapsedSeconds: f32)->TerrainStreamingStats fail
    {
        return try .updateCut(focus, elapsedSeconds, null)
    }

    // Chooses terrain levels using geometric error and the camera's pixel scale.
    //
    // Pass the camera relative to the render origin and the actual viewport height in pixels.
    // A nonzero `viewportWidth` in pixels gives visible detail priority when tiles compete
    // for the budget. Coarse coverage and offscreen candidates still enter the plan.
    // The cut switches only after the replacement is ready. Set geomorphSeconds to move between surfaces.
    // When the renderer adopts pipelines prepared in the background, geomorph and near-field
    // refinement keep the current terrain until their compute pipelines are ready. A pipeline
    // creation error is reported by the update that first needs it.
    // Packs cooked without a geometric error index use the cell-distance policy.
    // Invalid view or time reports `BadParameterError` without changing requests.
    mtd updateView(camera: OrbitCamera, viewportHeight: u32, elapsedSeconds: f32, viewportWidth: u32 = 0)->TerrainStreamingStats fail
    {
        let eye          = camera.position()
        let orthographic = camera.isOrthographic()
        let halfHeight   = camera.halfHeightAt(1)
        let fov          = camera.verticalFov.radians
        if not viewportHeight or
           not eye.isFinite() or
           not Math.isFinite(halfHeight) or
           halfHeight <= 0 or
           (not orthographic and not (fov > 0 and fov < ConstF32.Pi))
        {
            fail Errors.BadParameterError{"invalid terrain view"}
        }

        let x = cast(f64, .gridOrigin.x) + Math.floor(cast(f64, eye.x) / .cellSize)
        let z = cast(f64, .gridOrigin.z) + Math.floor(cast(f64, eye.z) / .cellSize)
        if x < Swag.S32.Min or x > Swag.S32.Max or z < Swag.S32.Min or z > Swag.S32.Max
        {
            fail Errors.BadParameterError{"terrain view is outside the finest grid"}
        }

        var view = TerrainLodView{eye, pixelScale: cast(f64, viewportHeight) * 0.5 / halfHeight, orthographic}
        if viewportWidth
        {
            let depth = camera.depthRange()
            let aspect = cast(f32, viewportWidth) / viewportHeight
            if camera.distance <= 0 or camera.target == eye or
               Math.abs(camera.pitch.radians) >= ConstF32.Pi * 0.5 or
               not Math.isFinite(depth.farPlane) or depth.nearPlane <= 0 or depth.nearPlane >= depth.farPlane or
               not Math.isFinite(halfHeight * aspect)
            {
                fail Errors.BadParameterError{"terrain view needs a valid viewport projection"}
            }

            view.frustum = CullPlanes.from(camera.viewMatrix().multiplied(camera.projectionMatrix(aspect)))
            view.hasFrustum = true
        }

        return try .updateCut({cast(s32, x), cast(s32, z)}, elapsedSeconds, ref view)
    }

    private mtd updateCut(focus: WorldCell, elapsedSeconds: f32, view: maybe *const TerrainLodView)->TerrainStreamingStats fail
    {
        if not Math.isFinite(elapsedSeconds) or elapsedSeconds < 0
        {
            fail Errors.BadParameterError{"terrain frame time must be finite and nonnegative"}
        }

        .stats.newRequests = 0
        .morph.begin(ref .cells)
        if .options.tessellation.maxPatches
        {
            try .refinement.begin(ref .cells, .options.tessellation.relief)
        }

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
                if try .request(tree.first, tree.meshAt(0), tile)
                {
                    discard .active.add(key)
                }
            }
        }

        .rootReserve = 0
        for tile in .wanted where .trees.contains(tile.id()) and not .active.contains(tile.id())
        {
            .rootReserve += 1
        }

        if view
        {
            .planView(focus, view)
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

                    discard try .advance(tree, 0, tile, .rootLevel, focus, elapsedSeconds, true, view)
                }
            }
        }

        if .options.tessellation.maxPatches
        {
            try .refinement.update(ref .cells, .options.tessellation, elapsedSeconds)
            .refinement.sample(ref .stats)
        }

        try .morph.update(ref .cells, .options.geomorphSeconds, elapsedSeconds)
        .stats.morphingGroups = cast(u32, .morph.groups.count)
        .stats.requested = cast(u32, .requested.count)
        return .stats
    }

    // Returns the number of active and newly issued requests from the last update.
    mtd const streamingStats()->TerrainStreamingStats => .stats

    // Releases every tile and resets the selection. Mounted indexes remain reusable.
    mtd clear()
    {
        .morph.clear(ref .cells)
        .refinement.clear(ref .cells)
        .cells.clear()
        .requested.clear()
        .planned.clear()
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

        if .rootLevel
        {
            let renderer = unwrap .cells.renderer
            let streaming = unwrap renderer.meshStreaming
            let entry = ref streaming.meshes[renderer.streamedPrimitivesOf(mesh)[0]]
            entry.scatterAnchorQuads = terrainGridQuads(unwrap entry.file)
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

        let group = .morph.find(id)
        if group != Swag.U64.Max
        {
            .morph.remove(ref .cells, group)
        }

        if level
        {
            let stride = terrainTileCount(level - 1)
            for quadrant in 4_u32
            {
                .removeTile(id + 1 + quadrant * stride, level - 1)
            }
        }

        if .options.tessellation.maxPatches
        {
            .refinement.remove(ref .cells, id)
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

    private func terrainViewWeight(view: *const TerrainLodView, bounds: Bounds, guardMeters: f32)->f64
    {
        var box = WorldBox.from(bounds)
        if view.frustum.classify(box) != .Outside
        {
            return 1
        }

        // Keep a margin for turns. A farther offscreen tile can still earn detail by error.
        box.extent += Vector3{guardMeters, guardMeters, guardMeters}
        return view.frustum.classify(box) == .Outside ? 0.5 : 0.75
    }

    private mtd enqueueView(tree: *const TerrainTree, index: u64, origin, focus: WorldCell,
                                 level: u8, view: *const TerrainLodView)
    {
        if not level
        {
            return
        }

        let current = .requested.tryFind(tree.first + index)
        let detail = current and current.value != .Pending ? current.value : TerrainDetail.Coarse
        let region = tree.origin.id()
        if tree.errors.isEmpty()
        {
            if .wantsChildren(origin, level, focus, detail)
            {
                .viewQueue.push({region, index, origin, level, false, 1})
            }
            return
        }

        let tile  = tree.errors[index]
        let size  = cast(f64, .cellSize)
        let width = size * cast(f64, 1_u32 << level)
        let west  = cast(f64, cast(s64, origin.x) - .gridOrigin.x) * size
        let north = cast(f64, cast(s64, origin.z) - .gridOrigin.z) * size
        let x     = west - view.eye.x
        let z     = north - view.eye.z
        let dx    = Math.max(0, Math.max(x, -x - width))
        let dz    = Math.max(0, Math.max(z, -z - width))
        let dy    = Math.max(0,
                             Math.max(cast(f64, tile.minY) - tile.meters - view.eye.y,
                                      cast(f64, view.eye.y) - tile.maxY - tile.meters))
        let distance  = Math.sqrt(dx * dx + dy * dy + dz * dz)
        let retention = detail == .Coarse ? 1_f64 : 1 - cast(f64, .options.pixelHysteresis)

        // Give the fine paint lattice near the eye first claim on the budget, then
        // compare the projected errors of branches in every mounted region.
        let nearEye = distance < size / retention
        let divisor = view.orthographic ? 1 : Math.max(distance, size * 0.01)
        let error = cast(f64, tile.meters) * view.pixelScale / (retention * divisor)
        if nearEye or error > .options.pixelError
        {
            var score = nearEye ? -distance * retention : error
            if view.hasFrustum and not nearEye
            {
                let lowY = Math.max(-cast(f64, Swag.F32.Max), cast(f64, tile.minY) - tile.meters)
                let highY = Math.min(cast(f64, Swag.F32.Max), cast(f64, tile.maxY) + tile.meters)
                let bounds = Bounds{min: {cast(f32, west), cast(f32, lowY), cast(f32, north)},
                                    max: {cast(f32, west + width), cast(f32, highY), cast(f32, north + width)}}
                score *= terrainViewWeight(view, bounds, cast(f32, Math.max(size, distance * 0.125)))
            }

            .viewQueue.push({region, index, origin, level, nearEye, score})
        }
    }

    private mtd planView(focus: WorldCell, view: *const TerrainLodView)
    {
        .planned.clear()
        .viewQueue.clear()
        var tiles = cast(u64, .active.count) + .rootReserve
        for origin in .wanted
        {
            if let entry = .trees.tryFind(origin.id())
            {
                .enqueueView(ref entry.value, 0, origin, focus, .rootLevel, view)
            }
        }

        while tiles + 4 <= .options.maxTiles and not .viewQueue.isEmpty()
        {
            let item = .viewQueue.pop()
            let tree = unwrap .trees.tryFind(item.region)
            discard .planned.add(tree.value.first + item.index)
            tiles += 4
            let childLevel = item.level - 1
            let stride = terrainTileCount(childLevel)
            for quadrant in 4_u32
            {
                .enqueueView(ref tree.value, item.index + 1 + quadrant * stride,
                             terrainChildOrigin(item.origin, item.level, quadrant), focus, childLevel, view)
            }
        }
    }

    // Returns true when the subtree has collapsed to its own tile. Collapse grandchildren
    // before replacing a whole sibling group so every pass retains a complete cut.
    private mtd advance(tree: *const TerrainTree, index: u64, origin: WorldCell, level: u8, focus: WorldCell, elapsed: f32, refine: bool, view: maybe *const TerrainLodView)->bool fail
    {
        let id           = tree.first + index
        let tessellation = .options.tessellation
        var keepPatch    = refine and view and tessellation.maxPatches
        defer
        {
            if keepPatch
            {
                let current = .requested.tryFind(id)
                if current and current.value == .Coarse
                {
                    .refinement.consider(ref .cells, id, tree.meshAt(index), origin, .gridOrigin,
                                         unwrap view, .cellSize, cast(f64, .cellSize) * (1_u32 << level), tessellation)
                }
            }
        }

        // If this tile leaves the cut, let it return to its original surface first.
        if not refine and tessellation.maxPatches and .refinement.has(id)
        {
            return false
        }

        if not level
        {
            return true
        }

        let detail = (unwrap .requested.tryFind(id)).value
        let finer = refine and (view ? .planned.contains(id) : .wantsChildren(origin, level, focus, detail))
        let duration = view ? 0 : .options.transitionSeconds
        let stride   = terrainTileCount(level - 1)
        var children: [4] u64
        for quadrant in 4_u32
        {
            children[quadrant] = id + 1 + quadrant * stride
        }

        let morph = .morph.find(id)
        if morph != Swag.U64.Max
        {
            keepPatch = false
            return .advanceMorph(morph, children, level, finer)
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
                let done  = try .advance(tree, child, terrainChildOrigin(origin, level, quadrant), level - 1, focus, elapsed, finer, view)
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

            if .requested.count + missing + .rootReserve > .options.maxTiles
            {
                return true
            }

            // Keep existing relief while the children load, but avoid starting a new
            // morph that would immediately delay this parent-to-child handoff.
            keepPatch = keepPatch and .refinement.has(id)
            for quadrant in 4_u32
            {
                let child = children[quadrant]
                if not try .request(child, tree.meshAt(child - tree.first), terrainChildOrigin(origin, level, quadrant))
                {
                    return true
                }
            }

            for child in children where not .cells.terrainReady(child)
            {
                return true
            }

            keepPatch = false
            if tessellation.maxPatches and .refinement.has(id)
            {
                return false
            }

            if try .startMorph(tree, index, children, true)
            {
                return false
            }

            let done = .cells.advanceDetail(id, children, true, elapsed, duration)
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

            if try .startMorph(tree, index, children, false)
            {
                return false
            }

            (unwrap .requested.tryFind(id)).value = .Fading
            if not .cells.advanceDetail(id, children, false, elapsed, duration)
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

    private mtd startMorph(tree: *const TerrainTree, index: u64, children: [4] u64, finer: bool)->bool fail
    {
        if not .morph.pipeline.isValid()
        {
            if not .morph.deferred
            {
                return false
            }
            if .morph.checked
            {
                return true
            }
            let renderer = unwrap .cells.renderer
            renderer.finishFrames()
            if not (try .morph.prepare(renderer))
            {
                return true
            }
        }

        let id = tree.first + index
        var meshes: [4] u32
        for child, quadrant in children
        {
            meshes[quadrant] = tree.meshAt(child - tree.first)
        }

        let admission = try .morph.start(ref .cells, id, tree.meshAt(index), meshes, children, finer)
        if admission == .Started
        {
            (unwrap .requested.tryFind(id)).value = .Fading
        }

        // If the transient geometry does not fit, keep the current cut and retry.
        return admission != .Unsupported
    }

    private mtd advanceMorph(index: u64, children: [4] u64, level: u8, finer: bool)->bool
    {
        let group = ref .morph.groups[index]
        let id    = group.parent
        group.fine = finer
        if finer
        {
            if .cells.isVisible(id) and group.published
            {
                for child in children where not .cells.terrainReady(child)
                {
                    return false
                }

                if not .cells.trySetDetail(id, children, true, .SecondaryTextureFallbacks)
                {
                    return false
                }

                .morph.refreshBounds(ref .cells, group)
            }

            if group.share == 1 and not .cells.isVisible(id)
            {
                let published = group.published
                .morph.remove(ref .cells, index)
                (unwrap .requested.tryFind(id)).value = .Detailed
                for child in children
                {
                    (unwrap .requested.tryFind(child)).value = .Coarse
                }

                .stats.morphedSplits += cast(u32, published)
            }

            return false
        }

        let childrenVisible = not .cells.isVisible(id)
        if group.share > 0 or not .cells.terrainReady(id) or
           not .cells.trySetDetail(id, children, false, .SecondaryTextureFallbacks)
        {
            return false
        }

        // A reversal can cancel an unpublished split without ever drawing its children.
        .stats.morphedMerges += cast(u32, childrenVisible)
        .morph.remove(ref .cells, index)
        (unwrap .requested.tryFind(id)).value = .Coarse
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
