#global public

using Core, Core.Math

// Near-field GPU subdivision of terrain tiles in the visible cut.
struct TerrainTessellationOptions
{
    public
    {
        radius:      f32 = 48      // Radius in meters around the view, measured from each tile's box.
        relief:      f32 = 0.12    // Maximum added elevation in meters. Zero disables refinement.
        seconds:     f32 = 0.3     // Duration of the geometric blend when a patch enters or leaves.
        subdivisions: u8 = 2      // Maximum dyadic subdivisions per side. One caps the density at factor two.
        maxPatches:  u8 = 4         // Maximum simultaneously allocated patches. Zero disables refinement.
    }
}

internal const TerrainTessellationShaders = ShaderSources{
    compute: #run stageOf("tessellateTerrain", [SwagSurface, swagFile("terraintessellation.swg", #include("shaders/terraintessellation.swg"))]),
    name: "terraintessellation.comp"}

internal const TerrainDetailShaders = ShaderSources{
    compute: #run stageOf("bakeTerrainDetail", [SwagSurface, swagFile("terraintessellation.swg", #include("shaders/terraintessellation.swg"))]),
    name: "terraintessellation.detail.comp"}

private const PaintStride = 4_u64 * #sizeof(f32)
private const TerrainPatchPixels = 0.5_f64
private const TerrainDensePixels = 2.0_f64
private const TerrainPatchHysteresis = 0.15_f64

private func terrainReliefWeight(blend: f32)->f32 => blend * blend * (3 - 2 * blend)

private struct TerrainPatchRequest
{
    tile:      u64
    primitive: u32
    origin:    WorldCell
    priority:  f64
    distance:  f64
    factor:    u32
    quads:     u32
    width:     f64
    bounds:    Bounds
}

private struct TerrainPatchLayout
{
    vertexCount, indexCount: u32
    vertices, colors, indices, heights: u64
}

private impl TerrainPatchLayout
{
    func of(quads, factor: u32)->TerrainPatchLayout
    {
        let dense = quads * factor
        let grid = (dense + 1) * (dense + 1)
        let vertexCount = grid + (quads + 1) * 4
        let indexCount = 6 * (dense * dense + quads * 4)
        let heightBytes = cast(u64, grid) * #sizeof(f32)
        return {vertexCount, indexCount, cast(u64, vertexCount) * #sizeof(Vertex), cast(u64, vertexCount) * PaintStride,
                cast(u64, indexCount) * #sizeof(u32), heightBytes}
    }

    mtd const bytes(includeIndices: bool)->u64 => 2 * .vertices + .colors + 2 * .heights + (includeIndices ? .indices : 0)

    mtd const fits(limit, budget, used: u64, includeIndices: bool)->bool
    {
        return .vertices <= limit and .colors <= limit and .indices <= limit and .heights <= limit and
               used < budget and .bytes(includeIndices) <= budget - used
    }
}

private struct TerrainPatchTopology
{
    quads, factor: u32
    indices: BufferHandle
    entry: Descriptor
    bytes: u64
    users: u32
    built, queued: bool
}

private struct TerrainPatch
{
    request:      TerrainPatchRequest
    base:         GeometryBuffers
    baseCount:    u32
    baseBox:      WorldBox
    baseOccluder: OccluderSurface
    positions:    [2] BufferHandle
    colors:       BufferHandle
    heights:      BufferHandle
    anchorReadback: BufferHandle
    anchors:      Array!{f32}
    anchorBytes:  u64
    anchorRevision: u64
    anchorsQueued: bool
    materialHeight: bool
    input:        Descriptor
    paint:        Descriptor
    outputs:      [2] Descriptor
    weights:      Descriptor
    topology:     u64
    heightEntry:  Descriptor
    vertexCount:  u32
    indexCount:   u32
    bytes:        u64
    blend:        f32
    pendingBlend: f32
    drawn:        u32
    visible:      bool
    queued:       bool

    heightRevisions:        [4] u64
    pendingHeightRevisions: [4] u64
}

private impl TerrainPatch
{
    func create(device: IDevice, gpu: *const GpuPrimitive, request: TerrainPatchRequest, layout: TerrainPatchLayout, topology: u64, materialHeight: bool)->TerrainPatch fail
    {
        let baseSide  = request.quads + 1
        let baseCount = baseSide * baseSide + baseSide * 4
        var result    = TerrainPatch{request,
                                     base: {vertices: gpu.vertices, extras: gpu.extras, indices: gpu.indices},
                                     baseCount: gpu.indexCount, baseBox: gpu.drawBounds, baseOccluder: gpu.occluder,
                                     topology: topology, vertexCount: layout.vertexCount, indexCount: layout.indexCount, bytes: layout.bytes(false),
                                     anchorBytes: layout.heights, materialHeight: materialHeight}
        defer #fail result.release(device)

        let vertices = layout.vertices
        let colors   = layout.colors
        result.input = try device.createBufferDescriptor(gpu.vertices, 0, cast(u64, baseCount) * #sizeof(Vertex))
        result.paint = try device.createBufferDescriptor(gpu.extras, 0, cast(u64, baseCount) * PaintStride)
        for slot in 2
        {
            result.positions[slot] = try device.createBuffer({size: vertices, usage: .Vertex | .Storage}, [])
            result.outputs[slot]   = try device.createBufferDescriptor(result.positions[slot], 0, vertices)
        }

        result.colors   = try device.createBuffer({size: colors, usage: .Vertex | .Storage}, [])
        result.weights  = try device.createBufferDescriptor(result.colors, 0, colors)
        result.heights  = try device.createBuffer({size: layout.heights, usage: .Storage | .CopySource}, [])
        result.heightEntry = try device.createBufferDescriptor(result.heights, 0, layout.heights)
        result.anchorReadback = try device.createBuffer({size: layout.heights, usage: .CopyDest, memory: .Readback}, [])

        return result
    }

    mtd release(device: IDevice)
    {
        device.destroyDescriptor(.input)
        device.destroyDescriptor(.paint)
        device.destroyDescriptor(.weights)
        device.destroyDescriptor(.heightEntry)
        for index in 2
        {
            device.destroyDescriptor(.outputs[index])
            device.destroyBuffer(.positions[index])
        }

        device.destroyBuffer(.colors)
        device.destroyBuffer(.heights)
        device.destroyBuffer(.anchorReadback)
    }

    // The material cache keeps raw heights for shading. Scatter uses the displaced
    // triangles, so apply the shader's geometry fade to the downloaded border rings.
    mtd fadeAnchorEdges()
    {
        let factor = .request.factor
        let end = .request.quads * factor
        let side = end + 1
        for near in Math.min(factor, end / 2 + 1)
        {
            let far = end - near
            let quarter = cast(f32, near * 4 / factor)
            let weight = terrainReliefWeight(Math.clamp((quarter - 1) / 3, 0, 1))
            if near == far
            {
                .anchors[near * side + near] *= weight
                break
            }

            for x in near until far + 1
            {
                .anchors[near * side + x] *= weight
                .anchors[far * side + x]  *= weight
            }

            for z in near + 1 until far
            {
                .anchors[z * side + near] *= weight
                .anchors[z * side + far]  *= weight
            }
        }
    }

    mtd record(commands: *CommandList, pipeline, detailPipeline: PipelineHandle, relief, blend: f32, materialTable, material: u32, bakeHeight: bool, build: maybe *const TerrainPatchTopology)
    {
        let factor = .request.factor
        let output = .drawn ^ 1
        let vertex = .positions[output]
        let origin = .request.origin
        let seed   = (cast #bit (u32, origin.x)) ^ cast(u32, (cast(u64, cast #bit (u32, origin.z)) * 0x9E3779B9_u64) & Swag.U32.Max)
        let eased  = terrainReliefWeight(blend)
        let push   = Shading.TerrainTessellationPush{
            .input.index, .paint.index, .outputs[output].index, .weights.index, build ? build.entry.index : 0,
            .request.quads, factor, seed, cast(u32, not .visible),
            relief * eased, cast(f32, .request.width / (.request.quads * factor)),
            .heightEntry.index, .materialHeight ? materialTable : 0, material}
        commands.barrier(Barrier.ofBuffer(vertex, .AnyRead, .ShaderWrite))
        if build
        {
            commands.barrier(Barrier.ofBuffer(build.indices, .AnyRead, .ShaderWrite))
        }

        if not .visible
        {
            commands.barrier(Barrier.ofBuffer(.colors, .AnyRead, .ShaderWrite))
        }

        if bakeHeight
        {
            let side = .request.quads * factor + 1
            commands.barrier(Barrier.ofBuffer(.heights, .AnyRead, .ShaderWrite))
            commands.setPipeline(detailPipeline)
            commands.setPushConstants(push)
            commands.dispatch((side * side + 63) / 64)
            commands.barrier(Barrier.ofBuffer(.heights, .ShaderWrite, .CopySource))
            commands.copyBuffer(.heights, 0, .anchorReadback, 0, .anchorBytes)
            commands.barrier(Barrier.ofBuffer(.heights, .CopySource, .AnyRead))
            .anchorsQueued = true
        }

        commands.setPipeline(pipeline)
        commands.setPushConstants(push)
        let items = build ? Math.max(.vertexCount, .indexCount / 6) : .vertexCount
        commands.dispatch((items + 63) / 64)

        commands.barrier(Barrier.ofBuffer(vertex, .ShaderWrite, .AnyRead))
        if build
        {
            commands.barrier(Barrier.ofBuffer(build.indices, .ShaderWrite, .AnyRead))
        }

        if not .visible
        {
            commands.barrier(Barrier.ofBuffer(.colors, .ShaderWrite, .AnyRead))
        }

        .pendingBlend = blend
        .queued       = true
    }
}

private func terrainHeightRevisions(renderer: *const Renderer, material: u32)->[4] u64
{
    var revisions: [4] u64
    let layers = renderer.materialTable[material].terrainLayers
    for layer, index in layers where layer
    {
        revisions[index] = renderer.materials[layer - 1].heightRevision
    }

    return revisions
}

private func terrainHeightTableReady(renderer: *const Renderer, material: u32)->bool
{
    let slot = renderer.drawTableSlot
    let dirty = ref renderer.materialsDirty[slot]
    if dirty.whole or not renderer.materialBuffers[slot].descriptor.isValid()
    {
        return false
    }

    let layers = renderer.materialTable[material].terrainLayers
    for index in dirty.indices
    {
        if index == material
        {
            return false
        }

        for layer in layers where layer and layer - 1 == index
        {
            return false
        }
    }

    return true
}

private struct TerrainPatchRetirement
{
    patch: TerrainPatch
    tickets: [3] SubmitTicket
}

private func terrainFrameTickets(renderer: *const Renderer)->[3] SubmitTicket
{
    var waits: [3] SubmitTicket
    for ticket in renderer.frames.tickets
    {
        let queue = cast(u32, ticket.queue)
        if ticket.value > waits[queue].value
        {
            waits[queue] = ticket
        }
    }

    return waits
}

private func terrainTicketsComplete(device: IDevice, tickets: [3] SubmitTicket)->bool
{
    for ticket in tickets where ticket.isValid() and not device.isComplete(ticket)
    {
        return false
    }

    return true
}

internal struct TerrainRefinement
{
    wanted:   Array!{TerrainPatchRequest}
    patches:  Array!{TerrainPatch}
    retired:  Array!{TerrainPatchRetirement}
    topologies: Array!{TerrainPatchTopology}
    pipeline: PipelineHandle
    detailPipeline: PipelineHandle
    ticket:   SubmitTicket

    heightChanges: u64
    topologyBuilds, topologyBytes: u64
    anchorClock: u64
}

internal impl TerrainRefinement
{
    // Both stages use the same push layout. The same descriptions name the prepared jobs.
    func pipelineDesc(shaders: ShaderSources)->ComputePipelineDesc
        => {shaders: shaders, pushConstantBytes: #sizeof(Shading.TerrainTessellationPush)}

    // Start the optional refinement while the terrain still draws its coarse coverage.
    func queuePipelines(device: Gpu.IPipelinePreparation)
    {
        device.prepareCompute(pipelineDesc(TerrainTessellationShaders))
        device.prepareCompute(pipelineDesc(TerrainDetailShaders))
    }

    // Checks the two descriptions at a frame boundary without adopting either result.
    mtd const pipelinePreparationPending(renderer: *Renderer)->bool
    {
        if renderer.pipelineAdoption
        {
            if renderer.device is Gpu.IPipelineReadiness as readiness
            {
                let stages = [pipelineDesc(TerrainTessellationShaders), pipelineDesc(TerrainDetailShaders)]
                let handles = [.pipeline, .detailPipeline]
                var pending = false
                for desc, index in stages where not handles[index].isValid()
                {
                    pending = readiness.computePipelineStatus(desc) == .Pending or pending
                }
                return pending
            }
        }

        return false
    }

    // A view that adopts background work keeps drawing the coarse terrain until both
    // stages are ready. Devices without readiness reporting retain synchronous creation.
    mtd prepare(renderer: *Renderer)->bool fail
    {
        if .pipeline.isValid() and .detailPipeline.isValid()
        {
            return true
        }

        let device = renderer.device
        defer #fail
        {
            if .pipeline.isValid()
            {
                device.destroyPipeline(.pipeline)
            }
            if .detailPipeline.isValid()
            {
                device.destroyPipeline(.detailPipeline)
            }
            .pipeline = {}
            .detailPipeline = {}
        }

        let stages = [pipelineDesc(TerrainTessellationShaders), pipelineDesc(TerrainDetailShaders)]
        let handles = [ref .pipeline, ref .detailPipeline]
        if let adoption = renderer.pipelineAdoption
        {
            if device is Gpu.IPipelineReadiness as readiness
            {
                for desc, index in stages where not handles[index].isValid()
                {
                    let status = readiness.computePipelineStatus(desc)
                    if status == .Failed or status == .Unavailable
                    {
                        deref handles[index] = try device.createComputePipeline(desc)
                    }
                    else if status == .Ready
                    {
                        deref handles[index] = adoption.adoptComputePipeline(desc)
                    }
                }

                return .pipeline.isValid() and .detailPipeline.isValid()
            }
        }

        for desc, index in stages where not handles[index].isValid()
        {
            deref handles[index] = try device.createComputePipeline(desc)
        }
        return true
    }

    private mtd const patchAt(tile: u64)->maybe *const TerrainPatch
    {
        for ref patch in .patches where patch.request.tile == tile
        {
            return patch
        }

        return null
    }

    mtd const has(tile: u64)->bool => .patchAt(tile) != null

    mtd const reliefAt(tile: u64, relief: f32)->f32
    {
        let patch = .patchAt(tile)
        return patch and patch.visible ? relief * terrainReliefWeight(patch.blend) : 0
    }

    private mtd const topologyAt(quads, factor: u32)->u64
    {
        for ref topology, index in .topologies where topology.users and topology.quads == quads and topology.factor == factor
        {
            return index
        }

        return Swag.U64.Max
    }

    private mtd acquireTopology(renderer: *Renderer, index: u64, quads, factor: u32, bytes: u64)->u64 fail
    {
        if index != Swag.U64.Max
        {
            .topologies[index].users += 1
            return index
        }

        let device = renderer.device
        let indices = try device.createBuffer({size: bytes, usage: .Index | .Storage}, [])
        defer #fail device.destroyBuffer(indices)
        let entry = try device.createBufferDescriptor(indices, 0, bytes)
        let topology = TerrainPatchTopology{quads, factor, indices, entry, bytes, users: 1}
        renderer.meshStreaming!.wholeBytes += bytes
        for ref free, slot in .topologies where not free.users
        {
            deref free = topology
            return slot
        }

        let slot = .topologies.count
        .topologies.add(topology)
        return slot
    }

    private mtd releaseTopology(renderer: *Renderer, index: u64)
    {
        let topology = ref .topologies[index]
        topology.users -= 1
        if not topology.users
        {
            renderer.meshStreaming!.wholeBytes -= topology.bytes
            renderer.device.destroyDescriptor(topology.entry)
            renderer.device.destroyBuffer(topology.indices)
            deref topology = {}
        }
    }

    mtd const sample(stats: *TerrainStreamingStats)
    {
        stats.refinedBytes = 0
        stats.refinedPatches = 0
        stats.refinedTriangles = 0
        stats.refinementTopologyBuilds = .topologyBuilds
        stats.refinementTopologyBytes = .topologyBytes
        for patch in .patches
        {
            stats.refinedBytes += patch.bytes
            if patch.visible
            {
                stats.refinedTriangles += patch.indexCount / 3
                if patch.blend > 0
                {
                    stats.refinedPatches += 1
                }
            }
        }

        for retired in .retired
        {
            stats.refinedBytes += retired.patch.bytes
        }

        for topology in .topologies
        {
            stats.refinedBytes += topology.bytes
        }
    }

    mtd const anchorField(cell: WorldCell, width: f64, relief: f32)->TerrainAnchorField
    {
        for ref patch in .patches where patch.visible and patch.blend > 0 and not patch.anchors.isEmpty() and
                                        patch.request.origin == cell and patch.request.width == width
        {
            return {patch.anchors.toSlice(), patch.request.quads * patch.request.factor, cast(f32, width),
                    relief * terrainReliefWeight(patch.blend), patch.anchorRevision}
        }

        return {}
    }

    mtd begin(cells: *WorldStreaming, relief: f32) fail
    {
        .wanted.clear()
        if not .retired.isEmpty()
        {
            .collectRetired(unwrap cells.renderer, false)
        }

        if not .ticket.isValid()
        {
            return
        }

        let renderer = unwrap cells.renderer
        if not renderer.device.isComplete(.ticket)
        {
            return
        }

        renderer.finishFrames()
        for ref patch in .patches where patch.anchorsQueued
        {
            try renderer.device.invalidateBuffer(patch.anchorReadback, 0, patch.anchorBytes)
            let bytes = try renderer.device.mapBuffer(patch.anchorReadback)
            patch.anchors.clear()
            patch.anchors.add(Swag.makeSlice(cast([*] const f32, bytes.buffer), patch.anchorBytes / #sizeof(f32)))
            if patch.materialHeight
            {
                patch.fadeAnchorEdges()
            }
        }

        .ticket = {}
        for ref patch in .patches where patch.queued
        {
            let gpu = ref renderer.primitives[patch.request.primitive]
            patch.queued          = false
            patch.anchorsQueued   = false
            if not patch.anchors.isEmpty()
            {
                .anchorClock += 1
                patch.anchorRevision = .anchorClock
            }

            patch.drawn          ^= 1
            patch.blend           = patch.pendingBlend
            patch.heightRevisions = patch.pendingHeightRevisions
            patch.visible         = true
            gpu.visibility.release(renderer.device)
            gpu.vertices     = patch.positions[patch.drawn]
            gpu.extras       = patch.colors
            gpu.indices      = .topologies[patch.topology].indices
            gpu.indexCount   = patch.indexCount
            gpu.occluder     = {}
            var bounds       = patch.request.bounds
            bounds.max.y    += relief
            gpu.drawBounds   = WorldBox.from(bounds)
            terrainGeometryChanged(cells, patch.request.tile, bounds)
        }
    }

    mtd consider(cells: *const WorldStreaming, tile: u64, mesh: u32, origin, gridOrigin: WorldCell, view: *const TerrainLodView, cellSize: u32, width: f64, options: TerrainTessellationOptions)
    {
        let renderer  = unwrap cells.renderer
        let streaming = renderer.meshStreaming
        if not streaming
        {
            return
        }

        let entries = renderer.streamedPrimitivesOf(mesh)
        if entries.count != 1 or entries[0] == MeshStreaming.NotStreamed
        {
            return
        }

        let streamed = ref streaming.meshes[entries[0]]
        let file     = streamed.file
        let gpu      = ref renderer.primitives[streamed.primitive]
        if not file or not file.terrain or not streamed.whole or gpu.extraStride != PaintStride
        {
            return
        }

        let quads = terrainGridQuads(file)
        if not quads
        {
            return
        }

        let eye      = view.eye
        let x        = cast(f64, cast(s64, origin.x) - gridOrigin.x) * cellSize - eye.x
        let z        = cast(f64, cast(s64, origin.z) - gridOrigin.z) * cellSize - eye.z
        let dx       = Math.max(0, Math.max(x, -x - width))
        let dz       = Math.max(0, Math.max(z, -z - width))
        let dy       = Math.max(0, Math.max(cast(f64, file.bounds.min.y) - eye.y, cast(f64, eye.y) - file.bounds.max.y))
        let distance = dx * dx + dy * dy + dz * dz
        // Keep a patch across small camera moves at the radius or the allocation cutoff.
        let active = .patchAt(tile)
        let limit = cast(f64, options.radius) * (active ? 1 + TerrainPatchHysteresis : 1)
        if distance >= limit * limit
        {
            return
        }

        let depth = view.orthographic ? 1.0_f64 : Math.max(Math.sqrt(distance), cast(f64, cellSize) * 0.01)
        let pixels = cast(f64, options.relief) * view.pixelScale / depth
        let minimum = TerrainPatchPixels * (active ? 1 - TerrainPatchHysteresis : 1)
        if pixels < minimum
        {
            return
        }

        let densityThreshold = active ? (active.request.factor == 4 ? 1 - TerrainPatchHysteresis : 1 + TerrainPatchHysteresis) : 1
        let factor = options.subdivisions == 2 and pixels >= TerrainDensePixels * densityThreshold ? 4_u32 : 2_u32
        // The cooked height span gives a coarse slope estimate without reading terrain samples.
        let slope = Math.min(1, (cast(f64, file.bounds.max.y) - file.bounds.min.y) / width)
        let score = pixels * (1 + slope)
        let priority = active ? -score / 0.81 : -score
        .wanted.add({tile, streamed.primitive, origin, priority, distance, factor, quads, width, file.bounds})
    }

    private mtd const requestOf(tile: u64)->maybe *const TerrainPatchRequest
    {
        for ref request in .wanted where request.tile == tile
        {
            return request
        }

        return null
    }

    private mtd const settled(maxPatches: u64)->bool
    {
        // A retiring patch owns its slot until the last GPU reader completes.
        if .wanted.count != .patches.count and .patches.count + .retired.count < maxPatches
        {
            return false
        }

        for ref patch in .patches
        {
            let request = .requestOf(patch.request.tile)
            if not patch.visible or patch.blend < 1 or not request or request.factor != patch.request.factor
            {
                return false
            }
        }

        return true
    }

    // A dense new patch can fall back to factor two. Both the preflight and allocation
    // use the same test, including whether the topology is already paid for.
    private mtd const fittingFactor(request: *const TerrainPatchRequest, limit, budget, used: u64)->u32
    {
        var factor = request.factor
        for
        {
            let layout = TerrainPatchLayout.of(request.quads, factor)
            let topology = .topologyAt(request.quads, factor)
            if layout.fits(limit, budget, used, topology == Swag.U64.Max)
            {
                return factor
            }

            if factor != 4
            {
                return 0
            }

            factor = 2
        }
    }

    // Counts the replacement only after the old buffers and their exclusive topology retire.
    // Zero means the requested upgrade cannot fit.
    private mtd const residentAfterUpgrade(request: *const TerrainPatchRequest, active: *const TerrainPatch, limit, budget, used: u64)->u64
    {
        let layout = TerrainPatchLayout.of(request.quads, request.factor)
        let buildTopology = .topologyAt(request.quads, request.factor) == Swag.U64.Max
        let previous = ref .topologies[active.topology]
        let current = active.bytes + (previous.users == 1 ? previous.bytes : 0)
        let remaining = used - current
        return layout.fits(limit, budget, remaining, buildTopology) ? remaining + layout.bytes(buildTopology) : 0
    }

    private mtd const hasPatchWork(maxPatches, limit, budget, used: u64)->bool
    {
        for ref patch in .patches
        {
            let request = .requestOf(patch.request.tile)
            if not patch.visible or patch.blend < 1 or not request or request.factor < patch.request.factor
            {
                return true
            }

            if request.factor > patch.request.factor and .residentAfterUpgrade(request, patch, limit, budget, used)
            {
                return true
            }
        }

        if .patches.count + .retired.count < maxPatches
        {
            for ref request in .wanted where not .patchAt(request.tile)
            {
                if .fittingFactor(request, limit, budget, used)
                {
                    return true
                }
            }
        }

        return false
    }

    mtd update(cells: *WorldStreaming, options: TerrainTessellationOptions, elapsed: f32) fail
    {
        if .ticket.isValid() or (.wanted.isEmpty() and .patches.isEmpty())
        {
            return
        }

        func closer(a, b: TerrainPatchRequest)->s32
        {
            if a.priority != b.priority
            {
                return a.priority < b.priority ? -1 : 1
            }

            return a.distance == b.distance ? a.tile <=> b.tile : (a.distance < b.distance ? -1 : 1)
        }

        .wanted.sort(ref closer)
        .wanted.resize(Math.min(.wanted.count, options.maxPatches))
        let renderer = unwrap cells.renderer
        let device = renderer.device
        let limit = device.features().maxStorageBufferBytes
        let heightsCurrent = .patches.isEmpty() or renderer.terrainHeightChanges.load() == .heightChanges
        if heightsCurrent and .settled(options.maxPatches)
        {
            return
        }

        // Reject new patches and upgrades that cannot fit while the frame is still recording.
        // Use fresh counters after joining if the sample admits a request.
        if heightsCurrent
        {
            let memory = renderer.pendingMeshMemory()
            if memory.resident != Swag.U64.Max and not .hasPatchWork(options.maxPatches, limit, memory.budget, memory.resident)
            {
                return
            }
        }

        renderer.finishFrames()
        if .pipelinePreparationPending(renderer)
        {
            return
        }
        let heightChanges = renderer.terrainHeightChanges.load()
        let materialTable = renderer.materialBuffers[renderer.drawTableSlot].descriptor.index
        let budget = renderer.meshMemoryBudget
        var used   = renderer.meshResidentBytes()
        for ref request in .wanted
        {
            let active = .patchAt(request.tile)
            if active and request.factor <= active.request.factor
            {
                continue
            }

            let primitive = ref renderer.primitives[request.primitive]
            let materialHeight = renderer.materialTable[primitive.material].terrainLayers[0] != 0
            if active
            {
                // Reserve the additional bytes in priority order.
                let next = .residentAfterUpgrade(request, active, limit, budget, used)
                if next
                {
                    used = next
                }
                else
                {
                    request.factor = active.request.factor
                }

                continue
            }

            if .patches.count + .retired.count >= options.maxPatches or (materialHeight and not materialTable)
            {
                continue
            }

            let factor = .fittingFactor(request, limit, budget, used)
            if not factor
            {
                continue
            }

            request.factor = factor
            let layout = TerrainPatchLayout.of(request.quads, factor)
            let topology = .topologyAt(request.quads, factor)
            if not (try .prepare(renderer))
            {
                return
            }
            let index = try .acquireTopology(renderer, topology, request.quads, factor, layout.indices)
            defer #fail .releaseTopology(renderer, index)
            var patch = try TerrainPatch.create(device, primitive, deref request, layout, index, materialHeight)
            used += layout.bytes(topology == Swag.U64.Max)
            renderer.meshStreaming!.wholeBytes += patch.bytes
            .patches.add(#move patch)
        }

        if .patches.isEmpty()
        {
            return
        }

        var commands: CommandList
        let step = Math.min(elapsed / options.seconds, 0.25)
        var recorded = false
        var pendingHeightChange = false

        // A failed submission changes no drawable buffers. Retry the same transitions.
        defer #fail
        {
            for ref patch in .patches
            {
                patch.queued = false
                patch.anchorsQueued = false
            }

            for ref topology in .topologies
            {
                topology.queued = false
            }
        }

        var remaining = .patches.count
        while remaining
        {
            remaining -= 1
            let patch = ref .patches[remaining]

            let request = .requestOf(patch.request.tile)
            let wanted  = request and request.factor == patch.request.factor
            if not wanted and patch.blend == 0
            {
                .removeAt(cells, remaining)
                continue
            }

            let material = renderer.primitives[patch.request.primitive].material
            var revisions: [4] u64
            var changedHeight = false
            if wanted and patch.materialHeight
            {
                revisions = terrainHeightRevisions(renderer, material)
                changedHeight = patch.visible and revisions != patch.heightRevisions
            }

            // Fade to the original surface before replacing the detail samples. The next
            // blend starts on that same surface, even if several mip levels arrived together.
            let bakeHeight = not patch.visible or (changedHeight and patch.blend == 0)
            if bakeHeight and patch.materialHeight and not terrainHeightTableReady(renderer, material)
            {
                pendingHeightChange = true
                continue
            }

            pendingHeightChange = pendingHeightChange or changedHeight
            let rising = wanted and not changedHeight
            let next = patch.visible ? Math.clamp(patch.blend + (rising ? step : -step), 0.0_f32, 1.0_f32) : 0
            if not patch.visible or bakeHeight or next != patch.blend
            {
                let topology = ref .topologies[patch.topology]
                let build = not topology.built and not topology.queued
                patch.record(ref commands, .pipeline, .detailPipeline, options.relief, next, materialTable, material, bakeHeight,
                             build ? topology : null)
                topology.queued = topology.queued or build
                patch.pendingHeightRevisions = bakeHeight ? revisions : patch.heightRevisions
                recorded = true
            }
        }

        if recorded
        {
            // The spare buffer can have been drawn by an earlier graphics or compute
            // pass. Wait on those queues on-device, then publish only completed work.
            let lists: [1] *const CommandList = [ref commands]
            .ticket = try device.submit({lists: lists, waits: terrainFrameTickets(renderer)})
            renderer.frames.track(.ticket)
            for ref topology in .topologies where topology.queued
            {
                topology.queued = false
                topology.built = true
                .topologyBuilds += 1
                .topologyBytes += topology.bytes
            }
        }

        if not pendingHeightChange
        {
            .heightChanges = heightChanges
        }
    }

    mtd remove(cells: *WorldStreaming, tile: u64)
    {
        for patch, index in .patches where patch.request.tile == tile
        {
            (unwrap cells.renderer).finishFrames()
            .removeAt(cells, index)
            return
        }
    }

    mtd clear(cells: *WorldStreaming)
    {
        if not .patches.isEmpty()
        {
            (unwrap cells.renderer).finishFrames()
            while not .patches.isEmpty()
            {
                .removeAt(cells, .patches.count - 1)
            }
        }

        if not .retired.isEmpty()
        {
            .collectRetired(unwrap cells.renderer, true)
        }

        .ticket = {}
        .wanted.clear()
        .topologies.clear()
        .topologyBuilds = 0
        .topologyBytes = 0
    }

    mtd release(cells: *WorldStreaming)
    {
        .clear(cells)
        if .pipeline.isValid() or .detailPipeline.isValid()
        {
            let device = (unwrap cells.renderer).device
            if .pipeline.isValid()
            {
                device.destroyPipeline(.pipeline)
                .pipeline = {}
            }
            if .detailPipeline.isValid()
            {
                device.destroyPipeline(.detailPipeline)
                .detailPipeline = {}
            }
        }
    }

    private mtd removeAt(cells: *WorldStreaming, index: u64)
    {
        let renderer = unwrap cells.renderer
        let patch    = ref .patches[index]
        if patch.visible
        {
            let gpu = ref renderer.primitives[patch.request.primitive]
            gpu.visibility.release(renderer.device)
            gpu.vertices   = patch.base.vertices
            gpu.extras     = patch.base.extras
            gpu.indices    = patch.base.indices
            gpu.indexCount = patch.baseCount
            gpu.drawBounds = patch.baseBox
            gpu.occluder   = patch.baseOccluder
            terrainGeometryChanged(cells, patch.request.tile, patch.request.bounds)
        }

        let tickets = terrainFrameTickets(renderer)
        if terrainTicketsComplete(renderer.device, tickets)
        {
            renderer.meshStreaming!.wholeBytes -= patch.bytes
            patch.release(renderer.device)
            .releaseTopology(renderer, patch.topology)
        }
        else
        {
            .retired.add({deref patch, tickets})
        }

        .patches.removeAt(index)
    }

    private mtd collectRetired(renderer: *Renderer, wait: bool)
    {
        let device = renderer.device
        var joined = false
        var remaining = .retired.count
        while remaining
        {
            remaining -= 1
            let retired = ref .retired[remaining]
            if wait
            {
                for ticket in retired.tickets where ticket.isValid()
                {
                    catch device.wait(ticket)
                }
            }
            else if not terrainTicketsComplete(device, retired.tickets)
            {
                continue
            }

            if not joined
            {
                renderer.finishFrames()
                joined = true
            }

            renderer.meshStreaming!.wholeBytes -= retired.patch.bytes
            retired.patch.release(device)
            .releaseTopology(renderer, retired.patch.topology)
            .retired.removeAt(remaining)
        }
    }
}

internal func terrainGeometryChanged(cells: *WorldStreaming, tile: u64, bounds: Bounds)
{
    let renderer = unwrap cells.renderer
    let world    = unwrap cells.world
    renderer.dropRetainedShadows = true
    if let found = cells.cells.tryFind(tile)
    {
        for instance in found.value.instances where world.contains(instance)
        {
            world.setLocalBounds(instance, bounds)
            world.noteMotion(instance.slot)
            world.logChange(instance.slot)
        }
    }
}

#assert(#sizeof(Vertex) == 3 * #sizeof(Shading.F32x4))
#assert(#sizeof(Shading.TerrainTessellationPush) == 56)
