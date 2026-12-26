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
        subdivisions: u8 = 2      // One or two dyadic subdivisions per side.
        maxPatches:  u8            // Maximum simultaneously allocated patches. Zero disables refinement.
    }
}

internal const TerrainTessellationShaders = ShaderSources{
    glslCompute: #run shaderText(#include("shaders/terraintessellation.comp")),
    swagCompute: #run swagShader("tessellateTerrain", "terraintessellation.swg", #include("shaders/terraintessellation.swg")),
    name: "terraintessellation.comp"}

private const PaintStride = 4_u64 * #sizeof(f32)

private struct TerrainPatchRequest
{
    tile:      u64
    primitive: u32
    origin:    WorldCell
    distance:  f64
    quads:     u32
    width:     f64
    bounds:    Bounds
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
    indices:      BufferHandle
    input:        Descriptor
    paint:        Descriptor
    outputs:      [2] Descriptor
    weights:      Descriptor
    topology:     Descriptor
    vertexCount:  u32
    indexCount:   u32
    bytes:        u64
    blend:        f32
    pendingBlend: f32
    drawn:        u32
    visible:      bool
    queued:       bool
}

private impl TerrainPatch
{
    func create(device: IDevice, gpu: *const GpuPrimitive, request: TerrainPatchRequest, factor: u32)->TerrainPatch fail
    {
        let dense     = request.quads * factor
        let side      = dense + 1
        let baseSide  = request.quads + 1
        let baseCount = baseSide * baseSide + baseSide * 4
        var result = TerrainPatch{request,
                                  base: {vertices: gpu.vertices, extras: gpu.extras, indices: gpu.indices},
                                  baseCount: gpu.indexCount, baseBox: gpu.drawBounds, baseOccluder: gpu.occluder,
                                  vertexCount: side * side + baseSide * 4, indexCount: 6 * (dense * dense + request.quads * 4)}
        defer #fail result.release(device)

        let vertices = cast(u64, result.vertexCount) * #sizeof(Vertex)
        let colors   = cast(u64, result.vertexCount) * PaintStride
        let indices  = cast(u64, result.indexCount) * #sizeof(u32)
        result.bytes = 2 * vertices + colors + indices
        result.input = try device.createBufferDescriptor(gpu.vertices, 0, cast(u64, baseCount) * #sizeof(Vertex))
        result.paint = try device.createBufferDescriptor(gpu.extras, 0, cast(u64, baseCount) * PaintStride)
        for slot in 2
        {
            result.positions[slot] = try device.createBuffer({size: vertices, usage: .Vertex | .Storage}, [])
            result.outputs[slot]   = try device.createBufferDescriptor(result.positions[slot], 0, vertices)
        }

        result.colors   = try device.createBuffer({size: colors, usage: .Vertex | .Storage}, [])
        result.indices  = try device.createBuffer({size: indices, usage: .Index | .Storage}, [])
        result.weights  = try device.createBufferDescriptor(result.colors, 0, colors)
        result.topology = try device.createBufferDescriptor(result.indices, 0, indices)
        return result
    }

    mtd release(device: IDevice)
    {
        device.destroyDescriptor(.input)
        device.destroyDescriptor(.paint)
        device.destroyDescriptor(.weights)
        device.destroyDescriptor(.topology)
        for index in 2
        {
            device.destroyDescriptor(.outputs[index])
            device.destroyBuffer(.positions[index])
        }

        device.destroyBuffer(.colors)
        device.destroyBuffer(.indices)
    }

    mtd record(commands: *CommandList, factor: u32, relief, blend: f32)
    {
        let output = .drawn ^ 1
        let vertex = .positions[output]
        let origin = .request.origin
        let seed   = (cast #bit (u32, origin.x)) ^ cast(u32, (cast(u64, cast #bit (u32, origin.z)) * 0x9E3779B9_u64) & Swag.U32.Max)
        let eased  = blend * blend * (3 - 2 * blend)
        let push   = Shading.TerrainTessellationPush{
            .input.index, .paint.index, .outputs[output].index, .weights.index, .topology.index,
            .request.quads, factor, seed, cast(u32, not .visible),
            relief * eased, cast(f32, .request.width / (.request.quads * factor))}
        commands.barrier(Barrier.ofBuffer(vertex, .AnyRead, .ShaderWrite))
        if not .visible
        {
            commands.barrier(Barrier.ofBuffer(.indices, .AnyRead, .ShaderWrite))
            commands.barrier(Barrier.ofBuffer(.colors, .AnyRead, .ShaderWrite))
        }

        commands.setPushConstants(push)
        let items = not .visible ? Math.max(.vertexCount, .indexCount / 6) : .vertexCount
        commands.dispatch((items + 63) / 64)

        commands.barrier(Barrier.ofBuffer(vertex, .ShaderWrite, .AnyRead))
        if not .visible
        {
            commands.barrier(Barrier.ofBuffer(.indices, .ShaderWrite, .AnyRead))
            commands.barrier(Barrier.ofBuffer(.colors, .ShaderWrite, .AnyRead))
        }

        .pendingBlend = blend
        .queued       = true
    }
}

internal struct TerrainRefinement
{
    wanted:   Array!{TerrainPatchRequest}
    patches:  Array!{TerrainPatch}
    pipeline: PipelineHandle
    ticket:   SubmitTicket
}

internal impl TerrainRefinement
{
    func create(device: IDevice)->TerrainRefinement fail
    {
        let pipeline = try device.createComputePipeline({shaders: TerrainTessellationShaders,
                                                         pushConstantBytes: #sizeof(Shading.TerrainTessellationPush)})
        return {pipeline: pipeline}
    }

    mtd const has(tile: u64)->bool
    {
        for patch in .patches where patch.request.tile == tile
        {
            return true
        }

        return false
    }

    mtd const detailedCount()->u32
    {
        var count: u32
        for patch in .patches where patch.visible and patch.blend > 0
        {
            count += 1
        }

        return count
    }

    mtd begin(cells: *WorldStreaming, relief: f32)
    {
        .wanted.clear()
        if .patches.isEmpty() and not .ticket.isValid()
        {
            return
        }

        let renderer = unwrap cells.renderer
        renderer.finishFrames()
        if not renderer.device.isComplete(.ticket)
        {
            return
        }

        .ticket = {}
        for ref patch in .patches where patch.queued
        {
            let gpu = ref renderer.primitives[patch.request.primitive]
            patch.queued     = false
            patch.drawn      ^= 1
            patch.blend      = patch.pendingBlend
            patch.visible    = true
            gpu.visibility.release(renderer.device)
            gpu.vertices     = patch.positions[patch.drawn]
            gpu.extras       = patch.colors
            gpu.indices      = patch.indices
            gpu.indexCount   = patch.indexCount
            gpu.occluder     = {}
            var bounds       = patch.request.bounds
            bounds.max.y    += relief
            gpu.drawBounds   = WorldBox.from(bounds)
            .changed(cells, patch.request.tile, bounds)
        }
    }

    mtd consider(cells: *const WorldStreaming, tile: u64, mesh: u32, origin, gridOrigin: WorldCell, eye: Vector3, cellSize: u32, width: f64, radius: f32)
    {
        let renderer = unwrap cells.renderer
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
        let file = streamed.file
        let gpu  = ref renderer.primitives[streamed.primitive]
        if not file or not file.terrain or not streamed.whole or gpu.extraStride != PaintStride
        {
            return
        }

        // A cooked tile has a square surface plus four strips of skirts. Derive
        // its lattice width from the stored counts so existing packs remain usable.
        let side = cast(u32, Math.sqrt(cast(f64, file.vertexCount) + 4)) - 2
        if side < 3 or side > TerrainMaxQuads + 1 or cast(u64, side) * (side + 4) != file.vertexCount
        {
            return
        }

        let quads = side - 1
        if file.indexCount != 6 * cast(u64, quads) * (quads + 4)
        {
            return
        }

        let x    = cast(f64, cast(s64, origin.x) - gridOrigin.x) * cellSize - eye.x
        let z    = cast(f64, cast(s64, origin.z) - gridOrigin.z) * cellSize - eye.z
        let dx   = Math.max(0, Math.max(x, -x - width))
        let dz   = Math.max(0, Math.max(z, -z - width))
        let dy   = Math.max(0, Math.max(cast(f64, file.bounds.min.y) - eye.y, cast(f64, eye.y) - file.bounds.max.y))
        let distance = dx * dx + dy * dy + dz * dz
        if distance < cast(f64, radius) * radius
        {
            .wanted.add({tile, streamed.primitive, origin, distance, quads, width, file.bounds})
        }
    }

    mtd update(cells: *WorldStreaming, options: TerrainTessellationOptions, elapsed: f32) fail
    {
        if .ticket.isValid() or (.wanted.isEmpty() and .patches.isEmpty())
        {
            return
        }

        func closer(a, b: TerrainPatchRequest)->s32
        {
            return a.distance == b.distance ? a.tile <=> b.tile : (a.distance < b.distance ? -1 : 1)
        }

        .wanted.sort(ref closer)
        .wanted.resize(Math.min(.wanted.count, options.maxPatches))

        let renderer = unwrap cells.renderer
        renderer.finishFrames()
        let device = renderer.device
        let factor = 1_u32 << options.subdivisions
        for request in .wanted where .patches.count < options.maxPatches and not .has(request.tile)
        {
            let dense = request.quads * factor
            let count = cast(u64, dense + 1) * (dense + 1) + cast(u64, request.quads + 1) * 4
            let vertices = count * #sizeof(Vertex)
            let colors   = count * PaintStride
            let indices  = 6 * cast(u64, dense * dense + request.quads * 4) * #sizeof(u32)
            let limit    = device.features().maxStorageBufferBytes
            let used     = renderer.meshResidentBytes()
            let budget   = renderer.meshMemoryBudget
            if vertices > limit or colors > limit or indices > limit or
               used >= budget or 2 * vertices + colors + indices > budget - used
            {
                continue
            }

            var patch = try TerrainPatch.create(device, ref renderer.primitives[request.primitive], request, factor)
            renderer.meshStreaming!.wholeBytes += patch.bytes
            .patches.add(#move patch)
        }

        if .patches.isEmpty()
        {
            return
        }

        var commands: CommandList
        commands.setPipeline(.pipeline)
        let step = Math.min(elapsed / options.seconds, 0.25)
        var recorded = false
        // A failed submission changes no drawable buffers. Retry the same transitions.
        defer #fail
        {
            for ref patch in .patches
            {
                patch.queued = false
            }
        }

        var remaining = .patches.count
        while remaining
        {
            remaining -= 1
            let patch = ref .patches[remaining]
            func keeps(requests: [..] const TerrainPatchRequest, tile: u64)->bool
            {
                for request in requests where request.tile == tile
                {
                    return true
                }

                return false
            }

            let wanted = keeps(.wanted.toSlice(), patch.request.tile)
            if not wanted and patch.blend == 0
            {
                .removeAt(cells, remaining)
                continue
            }

            let next = patch.visible ? Math.clamp(patch.blend + (wanted ? step : -step), 0.0_f32, 1.0_f32) : 0
            if not patch.visible or next != patch.blend
            {
                patch.record(ref commands, factor, options.relief, next)
                recorded = true
            }
        }

        if recorded
        {
            // The spare buffer can have been drawn by an earlier graphics or compute
            // pass. Wait on those queues on-device, then publish only completed work.
            var waits: [3] SubmitTicket
            for ticket in renderer.frames.tickets
            {
                let queue = cast(u32, ticket.queue)
                if ticket.value > waits[queue].value
                {
                    waits[queue] = ticket
                }
            }

            let lists: [1] *const CommandList = [ref commands]
            .ticket = try device.submit({lists: lists, waits: waits})
            renderer.frames.track(.ticket)
        }
    }

    mtd remove(cells: *WorldStreaming, tile: u64)
    {
        for patch, index in .patches where patch.request.tile == tile
        {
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

        .ticket = {}
        .wanted.clear()
    }

    mtd release(cells: *WorldStreaming)
    {
        .clear(cells)
        if .pipeline.isValid()
        {
            (unwrap cells.renderer).device.destroyPipeline(.pipeline)
            .pipeline = {}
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
            .changed(cells, patch.request.tile, patch.request.bounds)
        }

        renderer.meshStreaming!.wholeBytes -= patch.bytes
        patch.release(renderer.device)
        .patches.removeAt(index)
    }

    private mtd changed(cells: *WorldStreaming, tile: u64, bounds: Bounds)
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
}

#assert(#sizeof(Vertex) == 3 * #sizeof(Shading.F32x4))
#assert(#sizeof(Shading.TerrainTessellationPush) == 44)
