#global internal

using Core, Core.Math

const TerrainMorphShaders = ShaderSources{
    compute: #run stageOf("morphTerrain", [SwagCommon, swagFile("terrainmorph.swg", #include("shaders/terrainmorph.swg"))]),
    name: "terrainmorph.comp"}

private const MorphPaintStride = 4_u64 * #sizeof(f32)
private const MaxTerrainMorphGroups = 8

func terrainMorphWeight(share: f32)->f32 => share * share * (3 - 2 * share)

enum TerrainMorphAdmission
{
    Unsupported
    Waiting
    Started
}

private struct TerrainMorphGrid
{
    primitive: u32
    quads:     u32
    bounds:    Bounds
}

private struct TerrainMorphSource
{
    vertices, paint: Descriptor
}

private impl TerrainMorphSource
{
    func of(device: IDevice, buffers: GeometryBuffers, count: u32)->TerrainMorphSource fail
    {
        var result: TerrainMorphSource
        defer #fail result.release(device)
        result.vertices = try device.createBufferDescriptor(buffers.vertices, 0, cast(u64, count) * #sizeof(Vertex))
        result.paint    = try device.createBufferDescriptor(buffers.extras, 0, cast(u64, count) * MorphPaintStride)
        return result
    }

    mtd release(device: IDevice)
    {
        device.destroyDescriptor(.vertices)
        device.destroyDescriptor(.paint)
    }
}

private struct TerrainMorphChild
{
    grid:         TerrainMorphGrid
    base:         GeometryBuffers
    baseOccluder: OccluderSurface
    source:       TerrainMorphSource
    outputs:      [2] GeometryBuffers
    entries:      [2] TerrainMorphSource
}

private impl TerrainMorphChild
{
    mtd release(device: IDevice)
    {
        .source.release(device)
        for slot in 2
        {
            .entries[slot].release(device)
            .outputs[slot].release(device)
        }
    }
}

struct TerrainMorphGroup
{
    parent:      u64
    children:    [4] u64
    fine:        bool
    published:   bool
    share:       f32
    drawn:       u32
    pending:     f32
    queued:      bool
    bytes:       u64
    quads:       u32
    parentBounds: Bounds
    source:      TerrainMorphSource
    targets:     [4] TerrainMorphChild
}

private impl TerrainMorphGroup
{
    mtd release(device: IDevice)
    {
        .source.release(device)
        for ref target in .targets
        {
            target.release(device)
        }
    }

    mtd record(commands: *CommandList, next: f32)
    {
        let slot  = .drawn ^ 1
        let side  = .quads + 1
        let count = side * (side + 4)
        let share = terrainMorphWeight(next)
        for ref target, quadrant in .targets
        {
            let output = ref target.outputs[slot]
            let entry  = ref target.entries[slot]
            let push = Shading.TerrainMorphPush{.source.vertices.index, .source.paint.index,
                target.source.vertices.index, target.source.paint.index, entry.vertices.index,
                entry.paint.index, .quads, cast(u32, quadrant), share}

            commands.barrier(Barrier.ofBuffer(output.vertices, .AnyRead, .ShaderWrite))
            commands.barrier(Barrier.ofBuffer(output.extras, .AnyRead, .ShaderWrite))
            commands.setPushConstants(push)
            commands.dispatch((count + 63) / 64)
            commands.barrier(Barrier.ofBuffer(output.vertices, .ShaderWrite, .AnyRead))
            commands.barrier(Barrier.ofBuffer(output.extras, .ShaderWrite, .AnyRead))
        }

        .pending = next
        .queued  = true
    }
}

struct TerrainMorph
{
    groups:   Array!{TerrainMorphGroup}
    pipeline: PipelineHandle
    ticket:   SubmitTicket
    deferred: bool
    checked:  bool
}

impl TerrainMorph
{
    func pipelineDesc()->ComputePipelineDesc
        => {shaders: TerrainMorphShaders, pushConstantBytes: #sizeof(Shading.TerrainMorphPush)}

    func create(renderer: *Renderer)->TerrainMorph fail
    {
        let device = renderer.device
        if renderer.pipelineAdoption and device is Gpu.IPipelineReadiness
        {
            if not renderer.hasFrameInFlight()
            {
                if device is Gpu.IPipelinePreparation as preparation
                {
                    preparation.prepareCompute(pipelineDesc())
                }
            }
            return {deferred: true}
        }

        return {pipeline: try device.createComputePipeline(pipelineDesc())}
    }

    // Called at a frame boundary. A pending pipeline leaves the current cut in place.
    mtd prepare(renderer: *Renderer)->bool fail
    {
        if .pipeline.isValid()
        {
            return true
        }
        if not .deferred or .checked
        {
            return false
        }

        .checked = true
        let device = renderer.device
        let readiness = catch cast(Gpu.IPipelineReadiness, device) { return false }
        let adoption = unwrap renderer.pipelineAdoption
        let desc = pipelineDesc()
        let status = readiness.computePipelineStatus(desc)
        if status == .Failed or status == .Unavailable
        {
            .pipeline = try device.createComputePipeline(desc)
        }
        else if status == .Ready
        {
            .pipeline = adoption.adoptComputePipeline(desc)
        }
        return .pipeline.isValid()
    }

    mtd const find(parent: u64)->u64
    {
        for ref group, index in .groups where group.parent == parent
        {
            return index
        }

        return Swag.U64.Max
    }

    private func gridOf(renderer: *const Renderer, mesh: u32)->TerrainMorphGrid
    {
        let meshes = renderer.streamedPrimitivesOf(mesh)
        if meshes.count != 1 or meshes[0] == MeshStreaming.NotStreamed
        {
            return {}
        }

        let entry = ref renderer.meshStreaming!.meshes[meshes[0]]
        let file  = entry.file
        let gpu   = ref renderer.primitives[entry.primitive]
        if not file or not file.terrain or not entry.whole or gpu.extraStride != MorphPaintStride
        {
            return {}
        }

        return {entry.primitive, terrainGridQuads(file), file.bounds}
    }

    mtd start(cells: *WorldStreaming, parent: u64, parentMesh: u32, childMeshes: [4] u32,
              ids: [4] u64, fine: bool)->TerrainMorphAdmission fail
    {
        if not .pipeline.isValid()
        {
            return .Unsupported
        }

        if .groups.count >= MaxTerrainMorphGroups
        {
            return .Waiting
        }

        let renderer = unwrap cells.renderer
        let grid     = gridOf(renderer, parentMesh)
        if not grid.quads or grid.quads & 1
        {
            return .Unsupported
        }

        var group = TerrainMorphGroup{parent, ids, fine, share: fine ? 0 : 1,
                                       quads: grid.quads, parentBounds: grid.bounds}
        for mesh, quadrant in childMeshes
        {
            group.targets[quadrant].grid = gridOf(renderer, mesh)
            if group.targets[quadrant].grid.quads != grid.quads
            {
                return .Unsupported
            }
        }

        let side      = grid.quads + 1
        let count     = side * (side + 4)
        let vertices  = cast(u64, count) * #sizeof(Vertex)
        let paint     = cast(u64, count) * MorphPaintStride
        group.bytes   = 2 * 4 * (vertices + paint)
        let used      = renderer.meshResidentBytes()
        let budget    = renderer.meshMemoryBudget
        let device    = renderer.device
        let limit     = device.features().maxStorageBufferBytes
        if vertices > limit or paint > limit or used >= budget or group.bytes > budget - used
        {
            return .Waiting
        }

        renderer.finishFrames()
        defer #fail group.release(device)

        let parentGpu = ref renderer.primitives[grid.primitive]
        group.source = try TerrainMorphSource.of(device, {vertices: parentGpu.vertices, extras: parentGpu.extras}, count)
        let usage = BufferUsage.Vertex | .Storage
        for ref target in group.targets
        {
            let gpu = ref renderer.primitives[target.grid.primitive]
            target.base = {vertices: gpu.vertices, extras: gpu.extras}
            target.baseOccluder = gpu.occluder
            target.source = try TerrainMorphSource.of(device, target.base, count)
            for slot in 2
            {
                let output = ref target.outputs[slot]
                output.vertices = try device.createBuffer({size: vertices, usage}, [])
                output.extras   = try device.createBuffer({size: paint, usage}, [])
                target.entries[slot] = try TerrainMorphSource.of(device, deref output, count)
            }
        }

        renderer.meshStreaming!.wholeBytes += group.bytes
        .groups.add(#move group)
        return .Started
    }

    mtd begin(cells: *WorldStreaming)
    {
        .checked = false
        if not .ticket.isValid()
        {
            return
        }

        let renderer = unwrap cells.renderer
        let device = renderer.device
        if not device.isComplete(.ticket)
        {
            return
        }

        renderer.finishFrames()
        .ticket = {}
        for ref group in .groups where group.queued
        {
            group.queued    = false
            group.published = true
            group.share     = group.pending
            group.drawn    ^= 1
            for ref target in group.targets
            {
                let gpu = ref renderer.primitives[target.grid.primitive]
                let out = ref target.outputs[group.drawn]
                gpu.visibility.release(device)
                gpu.vertices   = out.vertices
                gpu.extras     = out.extras
                gpu.occluder   = {}
                gpu.drawBounds = WorldBox.from(morphBounds(group.parentBounds, target.grid.bounds))
            }

            .refreshBounds(cells, group)
        }
    }

    private func morphBounds(parent, child: Bounds)->Bounds
    {
        var bounds = child
        bounds.min.y = Math.min(parent.min.y, child.min.y)
        bounds.max.y = Math.max(parent.max.y, child.max.y)
        return bounds
    }

    mtd refreshBounds(cells: *WorldStreaming, group: *const TerrainMorphGroup)
    {
        for ref target, quadrant in group.targets
        {
            terrainGeometryChanged(cells, group.children[quadrant], morphBounds(group.parentBounds, target.grid.bounds))
        }
    }

    mtd update(cells: *WorldStreaming, seconds, elapsed: f32) fail
    {
        if .ticket.isValid() or .groups.isEmpty()
        {
            return
        }

        let renderer = unwrap cells.renderer
        var commands: CommandList
        let step = Math.min(elapsed / seconds, 0.25)
        var recorded = false
        defer #fail
        {
            for ref group in .groups
            {
                group.queued = false
            }
        }

        for ref group in .groups
        {
            // Publish the exact parent-shaped cut before advancing the first split frame.
            let initial = group.fine and not group.published and group.share == 0
            let ready = not group.fine or not cells.isVisible(group.parent)
            let next  = Math.clamp(group.share + (group.fine ? step : -step), 0_f32, 1_f32)
            if initial or (ready and next != group.share)
            {
                if not recorded
                {
                    renderer.finishFrames()
                    commands.setPipeline(.pipeline)
                    recorded = true
                }

                group.record(ref commands, initial ? 0 : next)
            }
        }

        if recorded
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

            let lists: [1] *const CommandList = [ref commands]
            .ticket = try renderer.device.submit({lists: lists, waits: waits})
            renderer.frames.track(.ticket)
        }
    }

    mtd remove(cells: *WorldStreaming, index: u64)
    {
        let renderer = unwrap cells.renderer
        renderer.finishFrames()
        let device = renderer.device
        let group  = ref .groups[index]
        for ref target, quadrant in group.targets where group.published
        {
            let gpu = ref renderer.primitives[target.grid.primitive]
            gpu.visibility.release(device)
            gpu.vertices   = target.base.vertices
            gpu.extras     = target.base.extras
            gpu.drawBounds = WorldBox.from(target.grid.bounds)
            gpu.occluder   = target.baseOccluder
            terrainGeometryChanged(cells, group.children[quadrant], target.grid.bounds)
        }

        renderer.meshStreaming!.wholeBytes -= group.bytes
        group.release(device)
        .groups.removeAt(index)
    }

    mtd clear(cells: *WorldStreaming)
    {
        while not .groups.isEmpty()
        {
            .remove(cells, .groups.count - 1)
        }

        .ticket = {}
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
}

#assert(#sizeof(Shading.TerrainMorphPush) == 36)
