#global internal

using Core, Core.Math, Core.Math.Geometry, Prism

private const TileWidth        = 1_u32 << FinestLevel
private const TileCells        = TileWidth * TileWidth
private const TileMeters       = cast(f32, TileWidth * CellSize)
private const ForegroundLead   = 2
private const FadeSeconds      = 0.12_f32
private const AngleFadeSeconds = 0.16_f32
private const ViewRefreshDot   = 0.9781476_f32     // Twelve degrees between directions at the tile center.
private const TileBorder       = 6_f32
private const EnterDistance    = 130_f32
private const RetainDistance   = 156_f32

private struct ForestTile
{
    source:                        [TileCells] Array!{StreamCellPlacement}
    requests:                      [TileCells] Streaming.Request
    placements:                    Array!{HorizonPlacement}
    shownViews, nextViews:         Array!{u32}
    origin:                        WorldCell
    offset:                        Vector3
    active, retain, fading, empty: bool
    readCount:                     u32
    shown, next, wanted:           HorizonTier
    shownKey, nextKey:             u64
    direction, nextDirection, predictedEye: Vector3
}

private struct ForestCandidate
{
    tile:     u32
    distance: f32
}

struct HorizonForest
{
    reader:         WorldPackCellReader
    assets:         [PrototypeCount] HorizonAsset
    tiles:          Array!{ForestTile}
    planned:        Array!{u32}     // Active and retained tiles in catalog order.
    candidates:     Array!{ForestCandidate}
    finished:       Array!{Streaming.Request}
    firstMesh:      u32
    limit:          u32
    width:          u32
    aspect:         f32
    nextKey:        u64 = 1_u64 << 32
    displayed:      HashSet!{u32}
    promotions, retirements, refreshes, geometryEntries: u32
    placementBytes: u64
    preparedPlacements: u64
    rankVisits, ranked, viewSelections: u64
    planUs:         u64
}

impl HorizonForest
{
    mtd open(cut: *HorizonCut, pack: *const WorldPack, options: *const Options) fail
    {
        if options.horizonForest > 24 or
           options.horizonDetail.isEmpty() or
           options.horizonImpostors.isEmpty()
        {
            fail Errors.BadParameterError{"the forest replay needs up to 24 foreground tiles, a placement pack and impostors"}
        }

        .limit  = options.horizonForest
        .aspect = cast(f32, options.width) / cast(f32, options.height)
        let mount = try cut.stream.mountPack(pack)
        Swag.require(mount.meshCount == ProxyFirst + ProxyCount, "the forest replay needs the catalog with tree proxies")
        .firstMesh = mount.firstMesh
        .reader.open(pack)
        .assets = try openHorizonAssets(cut.stream, options.horizonImpostors.toString())
        .width  = cut.side / TileWidth
        .tiles.resize(.width * .width)
        for ref tile, index in .tiles
        {
            tile.origin = cut.nodeCell(cast(u32, index)).origin
            tile.offset = {cast(f32, tile.origin.x - cut.origin.x) * CellSize, 0,
                           cast(f32, tile.origin.z - cut.origin.z) * CellSize}
        }
    }

    private mtd const rangeOf(axis: f32)->struct {first, end: u32}
    {
        const Margin = TileBorder + RetainDistance
        let width = cast(f32, .width)

        // Include the tile whose right edge coincides with the lower search bound.
        let first = Math.clamp(Math.floor((axis - Margin) / TileMeters) - 1, 0, width)
        let end   = Math.clamp(Math.floor((axis + Margin) / TileMeters) + 1, 0, width)
        return {cast(u32, first), cast(u32, end)}
    }

    private mtd rank(camera: OrbitCamera)
    {
        .candidates.clear()
        let frustum = Frustum3.fromMatrix(camera.viewMatrix().multiplied(camera.projectionMatrix(.aspect)))
        let eye     = camera.position()
        let xRange  = .rangeOf(eye.x)
        let zRange  = .rangeOf(eye.z)
        .rankVisits += (xRange.end - xRange.first) * (zRange.end - zRange.first)
        for x in xRange.first until xRange.end
        {
            for z in zRange.first until zRange.end
            {
                let index = x * .width + z
                let tile  = ref .tiles[index]
                if tile.empty
                {
                    continue
                }

                let low  = tile.offset + Vector3{-TileBorder, -7, -TileBorder}
                let high = tile.offset + Vector3{TileMeters + TileBorder, 28, TileMeters + TileBorder}
                let near = Vector3{Math.clamp(eye.x, low.x, high.x), Math.clamp(eye.y, low.y, high.y),
                                   Math.clamp(eye.z, low.z, high.z)}
                let distance = Math.max(1_f32, (eye - near).length())
                let limit    = tile.shown == .Canopy ? EnterDistance : RetainDistance
                if distance <= limit and frustum.intersects({low, high})
                {
                    .candidates.add({cast(u32, index), distance})
                }
            }
        }

        .ranked += .candidates.count

        .candidates.sort(func(a, b)->s32
        {
            if a.distance != b.distance
            {
                return a.distance < b.distance ? -1 : 1
            }

            return cast(s32, a.tile) - cast(s32, b.tile)
        })
    }

    mtd plan(cut: *HorizonCut, camera, forecast: OrbitCamera) fail
    {
        var clock: Time.Stopwatch
        clock.start()
        .rankVisits, .ranked, .viewSelections = 0
        cut.clearPins()

        var active: u32
        var geometry = Swag.U32.Max
        for index in .planned
        {
            let tile = ref .tiles[index]
            tile.wanted = .Canopy
            tile.retain = false
            if tile.active
            {
                .planned[active] = index
                active += 1
                if tile.shown == .Geometry or (tile.nextKey and tile.next == .Geometry)
                {
                    geometry = index
                }
            }
        }

        .planned.resize(active)

        .rank(camera)
        for choice, index in .candidates where index < .limit
        {
            let tile = ref .tiles[choice.tile]

            // Bound the near geometry to the closest tile. The surrounding ring keeps its quads.
            let geometryLimit = tile.shown == .Geometry ? 57_f32 : 45_f32
            let slot = geometry == Swag.U32.Max or geometry == choice.tile
            tile.wanted = not index and slot and choice.distance < geometryLimit ? .Geometry : .Impostors
            tile.retain = true
            if not tile.active
            {
                .planned.add(choice.tile)
            }
        }

        // Two additional placement batches can arrive before they enter the near cut.
        .rank(forecast)
        var lead: u32
        for choice in .candidates where not .tiles[choice.tile].retain and lead < ForegroundLead
        {
            let tile = ref .tiles[choice.tile]
            tile.retain       = true
            tile.predictedEye = forecast.position() - tile.offset
            lead              += 1
            if not tile.active
            {
                .planned.add(choice.tile)
            }
        }

        // Releases and new loads share a budget. Keep the exhaustive scan's order.
        .planned.sort()
        var started: u32
        for index in .planned
        {
            let tile = ref .tiles[index]
            if tile.active and not tile.retain and not tile.shownKey and not tile.fading
            {
                .releaseTile(cut, tile)
                active -= 1
            }

            if not tile.active and tile.retain and active < .limit + ForegroundLead and started < 2
            {
                try .queue(tile)
                started += 1
                active  += 1
            }

            if tile.active and (tile.wanted != .Canopy or tile.shownKey or tile.fading)
            {
                cut.pinFine(index)
            }
        }

        .planUs = clock.elapsedMicroseconds()
    }

    private mtd queue(tile: *ForestTile) fail
    {
        tile.active = true
        for cell in TileCells
        {
            let coordinate = WorldCell{tile.origin.x + cast(s32, cell / TileWidth),
                                       tile.origin.z + cast(s32, cell % TileWidth)}
            let priority = tile.wanted == .Canopy ? 1_f32 : 2_f32
            tile.requests[cell] = try .reader.request(coordinate, priority)
            if not tile.requests[cell].isValid()
            {
                tile.readCount += 1
            }
        }

        tile.empty = tile.readCount == TileCells
    }

    private mtd releaseTile(cut: *HorizonCut, tile: *ForestTile)
    {
        for request in tile.requests where request.isValid()
        {
            .reader.cancel(request)
        }

        if tile.nextKey and tile.next != .Canopy
        {
            Swag.require(cut.stream.remove(tile.nextKey))
        }

        deref tile = {origin: tile.origin, offset: tile.offset, empty: tile.empty}
    }

    private mtd pump() fail
    {
        .finished.clear()
        .reader.pump(ref .finished)
        for index in .planned
        {
            let tile = ref .tiles[index]
            if not tile.active or tile.readCount == TileCells
            {
                continue
            }

            for ref request, cell in tile.requests where request.isValid() and Slice.contains(.finished.toSlice(), deref request)
            {
                tile.source[cell] = try .reader.take(deref request)
                .placementBytes   += tile.source[cell].count * #sizeof(StreamCellPlacement)
                deref request     = {}
                tile.readCount    += 1
            }

            if tile.readCount == TileCells
            {
                for ref source, cell in tile.source
                {
                    let offset = Matrix4x4.createTranslation({cast(f32, (cell / TileWidth) * CellSize), 0,
                                                              cast(f32, (cell % TileWidth) * CellSize)})
                    for placement in source where placement.mesh < KarstMesh or placement.mesh == UnderstoryMesh
                    {
                        let transform = placement.transform.multiplied(offset)
                        tile.placements.add({{placement.mesh, transform}, transform.inverted()})
                    }

                    deref source = {}
                }

                tile.empty = tile.placements.isEmpty()
            }
        }
    }

    private mtd prepare(cut: *HorizonCut, tile: *ForestTile, tier: HorizonTier, eye: Vector3) fail
    {
        tile.nextViews.clear()
        if tier == .Impostors
        {
            tile.nextViews.reserve(tile.placements.count)
        }

        try requestHorizonTier(cut.stream, tier, .nextKey, tile.origin, tile.placements.toSlice(), .assets, .firstMesh, eye, ref tile.nextViews)
        .viewSelections    += tile.nextViews.count
        tile.nextKey       = .nextKey
        tile.next          = tier
        tile.nextDirection = (eye - Vector3{TileMeters * 0.5, 6, TileMeters * 0.5}).normalized()
        .nextKey           += 1
    }

    private mtd sameViews(tile: *const ForestTile, eye: Vector3)->bool
    {
        Swag.assert(tile.shownViews.count == tile.placements.count)
        for ref position, index in tile.placements
        {
            let impostor = ref .assets[position.original.mesh].impostor
            .viewSelections += 1
            if tile.shownViews[index] != impostor.selectEye(eye, position.inverse)
            {
                return false
            }
        }

        return true
    }

    mtd advance(cut: *HorizonCut, counts: *CellCounts, camera: OrbitCamera) fail
    {
        var clock: Time.Stopwatch
        clock.start()
        try .pump()
        counts.readUs += clock.elapsedMicroseconds()
        let eye = camera.position()
        var queued: u32
        var activation: WorldCellActivationBudget
        for index in .planned
        {
            let tile = ref .tiles[index]
            if not tile.active or tile.empty
            {
                continue
            }

            if tile.retain and tile.wanted == .Canopy and not tile.shownKey and not tile.fading
            {
                if not tile.nextKey and queued < 2 and tile.readCount == TileCells
                {
                    try .prepare(cut, tile, .Impostors, tile.predictedEye)
                    queued         += 1
                    counts.entered += 1
                }

                continue
            }

            let canopy       = index + 1
            let local        = eye - tile.offset
            let direction    = (local - Vector3{TileMeters * 0.5, 6, TileMeters * 0.5}).normalized()
            var angleChanged = tile.shown == .Impostors and
                               tile.wanted == .Impostors and
                               not tile.nextKey and
                               tile.direction.dot(direction) < ViewRefreshDot
            if angleChanged and .sameViews(tile, local)
            {
                // A tile can rotate within its existing capture set without another fade or upload.
                tile.direction = direction
                angleChanged   = false
            }

            if tile.nextKey and not tile.fading and tile.next != tile.wanted
            {
                if tile.next != .Canopy
                {
                    Swag.require(cut.stream.remove(tile.nextKey))
                }

                tile.nextKey = 0
                tile.nextViews.clear()
            }

            if not tile.nextKey and
               (tile.shown != tile.wanted or angleChanged) and
               (tile.wanted == .Canopy or (queued < 2 and tile.readCount == TileCells))
            {
                if tile.wanted == .Canopy
                {
                    tile.nextKey = canopy
                    tile.next    = .Canopy
                }
                else
                {
                    try .prepare(cut, tile, tile.wanted, local)
                    queued         += 1
                    counts.entered += 1
                }
            }

            if tile.nextKey and tile.next != .Canopy
            {
                cut.stream.setHandoffPriority(tile.nextKey, true)
            }

            // Start the foreground reads while the regional cut is still preparing its leaf.
            // Only a leaf of the current cut can begin the handoff.
            if not cut.nodes[index].visible or not tile.nextKey or not cut.stream.isReady(tile.nextKey)
            {
                continue
            }

            // The outgoing tier stays fully visible while the incoming tile is prepared.
            if not tile.fading and tile.next != .Canopy and not cut.stream.prepareActivation(tile.nextKey, ref activation)
            {
                continue
            }

            let previous       = tile.shownKey ? tile.shownKey : canopy
            let child: [1] u64 = [tile.nextKey]
            tile.fading = true
            let angular  = tile.shown == .Impostors and tile.next == .Impostors
            let duration = angular ? AngleFadeSeconds : FadeSeconds
            if not cut.stream.advanceDetail(previous, child, true, FramePacing.FrameSeconds, duration)
            {
                continue
            }

            if tile.shownKey
            {
                Swag.require(cut.stream.remove(tile.shownKey))
                counts.left += 1
            }

            if tile.shown == .Canopy
            {
                .promotions += 1
                discard .displayed.add(cast(u32, index))
            }
            else if tile.next == .Canopy
            {
                .retirements += 1
            }
            else if tile.shown == .Impostors and tile.next == .Impostors
            {
                .refreshes += 1
            }

            if tile.next == .Geometry
            {
                .geometryEntries += 1
            }

            tile.shown     = tile.next
            tile.direction = tile.nextDirection
            tile.shownKey  = tile.shown == .Canopy ? 0 : tile.nextKey
            tile.nextKey   = 0
            tile.fading    = false
            var oldViews = #move tile.shownViews
            tile.shownViews = #move tile.nextViews
            tile.nextViews  = #move oldViews
            tile.nextViews.clear()
        }

        .preparedPlacements = WorldCellActivationBudget{}.placements - activation.placements
    }

    mtd const report(cut: *const HorizonCut, frame: u32, actual: u64)
    {
        var instances = 1_u64     // The continuous ground.
        var imps, meshes, fading, pending: u32
        for index in cut.visible
        {
            let canopy = cut.stream.isVisible(cast(u64, index) + 1)
            instances += canopy ? 1 : 0
            if index >= .tiles.count
            {
                Swag.require(canopy, "a regional canopy node has no coverage")
                continue
            }

            let tile  = ref .tiles[index]
            let shown = tile.shownKey and cut.stream.isVisible(tile.shownKey)
            let next  = tile.nextKey and tile.next != .Canopy and cut.stream.isVisible(tile.nextKey)
            Swag.require(canopy or shown or next, "a foreground tile lost its representation")
            if shown
            {
                instances += tile.placements.count
            }

            if next
            {
                instances += tile.placements.count
            }

            if (shown and tile.shown == .Impostors) or (next and tile.next == .Impostors)
            {
                imps += 1
            }

            if (shown and tile.shown == .Geometry) or (next and tile.next == .Geometry)
            {
                meshes += 1
            }

            if tile.fading
            {
                fading += 1
            }
            else if tile.wanted != tile.shown or tile.nextKey
            {
                pending += 1
            }
        }

        var loading, staged, ready, eligible: u32
        var viewBytes: u64
        for index in .planned
        {
            let tile = ref .tiles[index]
            viewBytes += (tile.shownViews.capacity + tile.nextViews.capacity) * #sizeof(u32)
            if not tile.active or tile.wanted == .Canopy
            {
                continue
            }

            if tile.readCount < TileCells
            {
                loading += 1
            }

            if tile.nextKey
            {
                staged += 1
                if cut.stream.isReady(tile.nextKey)
                {
                    ready += 1
                }
            }

            if cut.nodes[index].visible
            {
                eligible += 1
            }
        }

        Swag.require(cut.covered == cut.side * cut.side and actual == instances,
                     "the forest cut does not match the visible world")
        Swag.require(meshes <= 1, "the forest exceeded its detailed tile budget")
        Console.printf("forest_cut frame=% covered=% instances=% impostor_tiles=% geometry_tiles=% fading=% pending=% visited=% promotions=% retirements=% angular_updates=% geometry_entries=% placement_bytes=% loading=% staged=% ready=% eligible=% rank_visits=% ranked=% view_selections=% view_cache_bytes=% plan_us=% activation_placements=%\n",
                       frame,
                       cut.covered,
                       actual,
                       imps,
                       meshes,
                       fading,
                       pending,
                       .displayed.count,
                       .promotions,
                       .retirements,
                       .refreshes,
                       .geometryEntries,
                       .placementBytes,
                       loading,
                       staged,
                       ready,
                       eligible,
                       .rankVisits,
                       .ranked,
                       .viewSelections,
                       viewBytes,
                       .planUs,
                       .preparedPlacements)
    }
}

private struct ForestWaypoint
{
    x, z, height, yaw, pitch: f32
}

func forestCamera(side, leg: u32, travel: f32)->OrbitCamera
{
    let span = cast(f32, side * CellSize)
    let route: [4] ForestWaypoint = [{0.13, 0.20, 190, 217, 25},
                                     {0.37, 0.38, 53, 225, 22},
                                     {0.67, 0.61, 58, 252, 22},
                                     {0.83, 0.77, Math.max(285, span * 0.18), 282, 27}]
    let first = route[leg]
    let last  = route[leg + 1]
    let eye   = Vector3{span * Math.lerp(first.x, last.x, travel), Math.lerp(first.height, last.height, travel),
                        span * Math.lerp(first.z, last.z, travel)}
    var camera = OrbitCamera{distance: 140, yaw: Angle.fromDegrees(Math.lerp(first.yaw, last.yaw, travel)),
                             pitch: Angle.fromDegrees(Math.lerp(first.pitch, last.pitch, travel)),
                             verticalFov: Angle.fromDegrees(57), sceneRadius: span, nearClip: 1}
    camera.target = eye - camera.position()
    return camera
}
