#global internal

struct GpuParticleDraws
{
    records:   GraphResource
    arguments: GraphResource
}

impl GpuParticleDraws
{
    mtd const isValid()->bool => .arguments.isValid()
}

struct GpuParticleDrawPass
{
    reset:     PipelineHandle
    compact:   PipelineHandle
    draws:     GpuParticleDraws
    counts:    GraphResource
    constants: Shading.GpuParticleCull
}

impl IRenderPass for GpuParticleDrawPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        var push = .constants
        push.records   = graph.bufferDescriptor(.draws.records).index
        push.arguments = graph.bufferDescriptor(.draws.arguments).index
        commands.setPipeline(.reset)
        commands.setPushConstants(push)
        commands.dispatch(1)

        var barrier = Barrier.ofBuffer(graph.buffer(.draws.arguments), .ShaderWrite, .ShaderWrite)
        barrier.beforeStages = .Compute
        barrier.afterStages = .Compute
        commands.barrier(barrier)

        commands.setPipeline(.compact)
        commands.setPushConstants(push)
        commands.dispatchIndirect(graph.buffer(.counts), GpuParticleDispatchOffset)
    }
}

impl Renderer
{
    // One compaction per view. Every transparency layer draws the same visible list.
    mtd declareGpuParticleDraws(d: *const ViewDraw, passes: *ViewPasses, system: *const GpuParticleSystem)->GpuParticleDraws fail
    {
        try .particlePipelines.prepareGpuDraws(.device)
        let graph     = ref .graph
        let capacity  = system.capacity
        let output    = graph.createBuffer("GPU particle draw records", {size: cast(u64, capacity) * #sizeof(ParticleRecord), usage: .Storage})
        let arguments = graph.createBuffer("GPU particle draw arguments", {size: 4 * #sizeof(u32), usage: .Storage | .Indirect})
        let draws     = GpuParticleDraws{output, arguments}
        let list      = ref system.lists[system.active]
        let state     = graph.importBuffer("GPU particle live list", list.records.buffer)
        let counts    = graph.importBuffer("GPU particle counts", list.counts.buffer)
        let compact   = graph.addPass("Cull and compact GPU particles", .Compute)
        graph.read(compact, state)
        graph.read(compact, counts)
        graph.use(compact, counts, .IndirectArgument)
        graph.write(compact, output)
        graph.write(compact, arguments)

        let projection = deref cast(*const Shading.Columns4x4, ref d.frame.viewProjection)
        passes.gpuParticleDraw = {.particlePipelines.gpuReset, .particlePipelines.gpuCompact, draws, counts,
                                  {projection: projection, state: list.records.descriptor.index, counts: list.counts.descriptor.index}}
        passes.recorders.add(ref passes.gpuParticleDraw)
        return draws
    }
}
