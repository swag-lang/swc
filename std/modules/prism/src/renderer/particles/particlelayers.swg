#global internal

using Core, Core.Math

struct ParticlePaneTilesPass
{
    pipeline:      PipelineHandle
    nearest, rear: GraphResource
    tiles:         GraphResource
    size:          Shading.U32x2
    sampler:       u32
}

impl IRenderPass for ParticlePaneTilesPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        commands.setPipeline(.pipeline)
        commands.setPushConstants(Shading.ParticlePaneTilesPush{.size, graph.textureDescriptor(.nearest).index,
                                                                graph.textureDescriptor(.rear).index,
                                                                graph.bufferDescriptor(.tiles).index, .sampler})
        commands.dispatch((.size.x + 63) / 64, (.size.y + 63) / 64)
    }
}

struct ParticlePaneMaskPass
{
    pipeline:     PipelineHandle
    tiles, masks: GraphResource
    constants:    Shading.ParticlePaneMaskPush
}

impl IRenderPass for ParticlePaneMaskPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        var push = .constants
        push.tiles       = graph.bufferDescriptor(.tiles).index
        push.destination = graph.bufferDescriptor(.masks).index
        commands.setPipeline(.pipeline)
        commands.setPushConstants(push)
        commands.dispatch((push.count + 63) / 64)
    }
}

impl Renderer
{
    // Classify once from the sampled pane depths, before the three capture passes. Each
    // capture keeps the original draw order and does its exact depth test on surviving ribbons.
    mtd declareParticlePaneMasks(d: *const ViewDraw, passes: *ViewPasses, draws: *const ParticleDraws, nearest, rear: GraphResource)->GraphResource fail
    {
        if draws.ribbonCount < ParticleDraws.MinPaneSegments
        {
            return {}
        }

        try .particlePipelines.preparePaneMasks(.device)
        let graph   = ref .graph
        let width   = (d.width + 7) / 8
        let height  = (d.height + 7) / 8
        let count   = cast(u32, draws.keys.count)
        let tiles   = graph.createBuffer("particle pane tiles", {size: cast(u64, width) * height * 16, usage: .Storage})
        let masks   = graph.createBuffer("particle pane masks", {size: cast(u64, count) * 4, usage: .Storage})

        let reduce = graph.addPass("particle pane tiles", .Compute)
        graph.read(reduce, nearest)
        graph.read(reduce, rear)
        graph.write(reduce, tiles)
        passes.particlePaneTiles = {.particlePipelines.paneTiles, nearest, rear, tiles, [d.width, d.height], .defaultEntry.index}
        passes.recorders.add(ref passes.particlePaneTiles)

        let classify = graph.addPass("particle pane masks", .Compute)
        graph.read(classify, tiles)
        graph.write(classify, masks)
        let projection = deref cast(*const Shading.Columns4x4, ref d.frame.viewProjection)
        let push = Shading.ParticlePaneMaskPush{projection: projection, size: [d.width, d.height], count: count, records: draws.entry}
        passes.particlePaneMasks = {.particlePipelines.paneMasks, tiles, masks, push}
        passes.recorders.add(ref passes.particlePaneMasks)
        return masks
    }
}
