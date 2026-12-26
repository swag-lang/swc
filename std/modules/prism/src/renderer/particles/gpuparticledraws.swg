#global internal

using Core, Core.Math

struct GpuParticleDraws
{
    records:   GraphResource
    arguments: GraphResource
    region:    TransmissionRegion
}

impl GpuParticleDraws
{
    mtd const isValid()->bool => .records.isValid()
}

struct GpuParticleDrawPass
{
    reset:     PipelineHandle
    compact:   PipelineHandle
    measure:   PipelineHandle
    prefix:    PipelineHandle
    draws:     GpuParticleDraws
    counts:    GraphResource
    scratch:   GraphResource
    constants: Shading.GpuParticleCull
}

impl IRenderPass for GpuParticleDrawPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        var push = .constants
        commands.setPipeline(.reset)
        commands.setPushConstants(push)
        commands.dispatch(1)
        if not .draws.isValid()
        {
            return
        }

        var barrier = Barrier.ofBuffer(graph.buffer(.draws.arguments), .ShaderWrite, .ShaderWrite)
        barrier.beforeStages = .Compute
        barrier.afterStages  = .Compute
        commands.barrier(barrier)
        push.records = graph.bufferDescriptor(.draws.records).index
        let counts = graph.buffer(.counts)
        if .scratch.isValid()
        {
            push.scratch   = graph.bufferDescriptor(.scratch).index
            barrier.buffer = graph.buffer(.scratch)
            commands.setPipeline(.measure)
            commands.setPushConstants(push)
            commands.dispatchIndirect(counts, GpuParticleDispatchOffset)
            commands.barrier(barrier)

            commands.setPipeline(.prefix)
            commands.setPushConstants(push)
            commands.dispatch(1)
            commands.barrier(barrier)
        }

        commands.setPipeline(.compact)
        commands.setPushConstants(push)
        commands.dispatchIndirect(counts, GpuParticleDispatchOffset)
    }
}

func gpuParticleRegion(d: *const ViewDraw)->TransmissionRegion
{
    let system = d.request.gpuParticles
    if not system or not system.initialized
    {
        return {}
    }

    let full = TransmissionRegion.full(d.width, d.height)
    if system.bounds.isEmpty()
    {
        return full
    }

    let box    = WorldBox.from(system.bounds)
    let matrix = d.frame.viewProjection
    if CullPlanes.from(matrixOf(matrix)).classify(box) == .Outside
    {
        return {}
    }

    let projected = OccludedDrawBounds.of(box, Matrix4x4.createIdentity(), matrixOf(matrix))
    if projected.nearest <= 0 or
       not (Math.isFinite(projected.low.x) and
            Math.isFinite(projected.low.y) and
            Math.isFinite(projected.high.x) and
            Math.isFinite(projected.high.y))
    {
        return full
    }

    return TransmissionRegion.projected(projected.low, projected.high, d.width, d.height)
}

impl Renderer
{
    // One compaction per view. Every transparency layer draws the same visible list.
    mtd declareGpuParticleDraws(d: *const ViewDraw, passes: *ViewPasses, system: *const GpuParticleSystem)->GpuParticleDraws fail
    {
        let visible = not d.gpuParticleRegion.isEmpty()
        let budget  = d.request.gpuParticleCoveragePixels
        try .particlePipelines.prepareGpuDraws(.device)
        if visible and budget
        {
            try .particlePipelines.prepareGpuCoverage(.device)
        }

        let stats = ref .viewState.gpuParticleArguments
        if not stats.buffer.isValid()
        {
            deref stats = try GpuParticleBuffer.create(.device,
                                                       Shading.GpuParticleDrawWords * #sizeof(u32),
                                                       .Device,
                                                       .Storage | .Indirect | .CopySource)
        }

        let graph     = ref .graph
        let arguments = graph.importBuffer("GPU particle draw arguments and counters", stats.buffer)
        let list      = ref system.lists[system.active]
        var counts, state, records, scratch: GraphResource
        if system.initialized
        {
            counts = graph.importBuffer("GPU particle counts", list.counts.buffer)
        }

        let capacity = system.capacity
        if visible
        {
            state   = graph.importBuffer("GPU particle live list", list.records.buffer)
            records = graph.createBuffer("GPU particle draw records", {size: cast(u64, capacity) * #sizeof(Shading.ParticleRecord), usage: .Storage})
            if budget
            {
                let groups = (capacity + Shading.GpuParticleGroup - 1) / Shading.GpuParticleGroup
                let bytes  = (2 * cast(u64, capacity) + groups) * #sizeof(u32)
                scratch = graph.createBuffer("GPU particle coverage prefixes", {size: bytes, usage: .Storage})
            }
        }

        let compact = graph.addPass("Cull and compact GPU particles", .Compute)
        if counts.isValid()
        {
            graph.read(compact, counts)
        }

        if visible
        {
            graph.read(compact, state)
            graph.use(compact, counts, .IndirectArgument)
            graph.write(compact, records)
        }

        if scratch.isValid()
        {
            graph.write(compact, scratch)
        }

        graph.write(compact, arguments)

        let projection = d.frame.viewProjection
        let draw       = GpuParticleDraws{records, arguments, d.gpuParticleRegion}
        let push       = Shading.GpuParticleCull{projection: projection, size: [d.width, d.height], capacity: capacity, budget: budget,
                                                 counts: system.initialized ? list.counts.descriptor.index : 0,
                                                 state: list.records.descriptor.index, arguments: stats.descriptor.index}
        passes.gpuParticleDraw = {.particlePipelines.gpuReset, .particlePipelines.gpuCompact, .particlePipelines.gpuMeasure,
                                  .particlePipelines.gpuPrefix, draw, counts, scratch, push}
        passes.recorders.add(ref passes.gpuParticleDraw)
        .viewState.gpuParticleStatsAvailable = true
        return draw
    }
}
