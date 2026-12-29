#global internal

using Core.Math, Core

// Full-resolution exit paths for smooth, visible volumes in a bounded part of the view.
struct GlassRefractionPass
{
    const MaxRoughness = Shading.RefractionRoughness
    const PixelBudget  = 40960_u32

    pipeline:    PipelineHandle
    constants:   Shading.GlassRefractionPush
    output:      GraphResource
    region:      TransmissionRegion
    paneDepth:   GraphResource
    opaqueDepth: GraphResource
    nearest:     f32
    sampler:     Descriptor
}

impl GlassRefractionPass
{
    // The pass, on a device without ray queries, then with them.
    private const SwagSources: [2] string = [#run shaderOf(.None), #run shaderOf(.Top)]

    private func shaderOf(mode: Shading.TraceMode)->string
    {
        let files = [SwagCommon, SwagScreenSpace, RayScene.SwagRays, RayScene.SwagSurface, RayScene.SwagLights, swagFile("glassrefraction.swg", #include("shaders/glassrefraction.swg"))]
        return kept(swagStage("traceGlassRefraction", files, [cast(u64, mode | .Solid)]))
    }

    func workPixels(region: TransmissionRegion)->u64
    {
        let groupsX = (region.right - region.left + 7) / 8
        let groupsY = (region.bottom - region.top + 7) / 8
        return cast(u64, groupsX) * groupsY * 64
    }

    // Returns the pipeline of the pass.
    func pipelineDesc(hasTop: bool)->ComputePipelineDesc
    {
        return {shaders: {compute: SwagSources[hasTop ? 1 : 0], name: "glassrefraction.comp"}, pushConstantBytes: cast(u32, #sizeof(Shading.GlassRefractionPush))}
    }

    mtd declare(graph: *RenderGraph, top: GraphResource, width, height: u32, viewTextures: [..] const GraphResource = [])
        where ends graph
    {
        let spanX = .region.right - .region.left
        let spanY = .region.bottom - .region.top
        .output            = graph.createTexture("glass refraction", {width: spanX, height: spanY, format: .Rgba16Float, storage: true})
        .constants.size    = [width, height]
        .constants.origin  = .region.left | (.region.top << 16)
        .constants.nearest = .nearest
        let pass = graph.addPass("glass refraction", .Compute)
        readViewTextures(graph, pass, viewTextures)
        if top.isValid()
        {
            graph.read(pass, top)
        }

        if .paneDepth.isValid()
        {
            graph.read(pass, .paneDepth)
        }

        if .opaqueDepth.isValid()
        {
            graph.use(pass, .opaqueDepth, .DepthRead)
        }

        graph.write(pass, .output)
    }
}

impl IRenderPass for GlassRefractionPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        var constants = .constants
        constants.destination = graph.storageDescriptor(.output).index
        if .opaqueDepth.isValid()
        {
            constants.depth = graph.depthDescriptor(.opaqueDepth).index
        }

        constants.sampler = .sampler.index
        if .paneDepth.isValid()
        {
            constants.pane = graph.textureDescriptor(.paneDepth).index
        }

        commands.setPipeline(.pipeline)
        commands.setPushConstants(constants)
        commands.dispatch((.region.right - .region.left + 7) / 8, (.region.bottom - .region.top + 7) / 8)
    }
}
