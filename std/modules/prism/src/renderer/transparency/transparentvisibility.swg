#global internal

using Core.Math, Core

// Shares a bounded grid of indirect visibility samples among the alpha-blended draws.
struct TransparentVisibilityPass
{
    pipeline:  PipelineHandle
    constants: Shading.TransparentVisibilityPush
    output:    GraphResource
}

impl TransparentVisibilityPass
{
    private func traceSwag(mode: Shading.TransparentVisibilityMode)->string
    {
        let files = [SwagCommon, SwagScreenSpace, RayScene.SwagRays, RayScene.SwagSurface, SwagTransparentEmission, swagFile("transparentvisibility.swg", #include("shaders/transparentvisibility.swg"))]
        return kept(swagStage("traceTransparentVisibility", files, [cast(u64, Shading.TraceMode.TopOnly), cast(u64, mode)]))
    }

    private func filterSwag()->string
    {
        return kept(swagStage("filterTransparentVisibility", [SwagCommon, SwagTransparentEmission, swagFile("transparentvisibility.filter.swg", #include("shaders/transparentvisibility.filter.swg"))]))
    }

    const Modes = cast(u32, Shading.TransparentVisibilityMode.Emissive) + 1

    // Only lit blended surfaces can take the metallic branch of the visibility shader.
    func modeOf(scene: *const RayScene)->Shading.TransparentVisibilityMode
    {
        if not scene.metallicBlendMaterials
        {
            return .Diffuse
        }

        return scene.frame.counts.x ? .Emissive : .Metallic
    }

    func pipelineDesc(mode: Shading.TransparentVisibilityMode)->ComputePipelineDesc
    {
        const Diffuse  = #run traceSwag(.Diffuse)
        const Metallic = #run traceSwag(.Metallic)
        const Emissive = #run traceSwag(.Emissive)
        var result: ComputePipelineDesc
        result.pushConstantBytes = cast(u32, #sizeof(Shading.TransparentVisibilityPush))
        switch mode
        {
        case .Diffuse:  result.shaders = {compute: Diffuse, name: "transparentvisibility.diffuse.comp"}
        case .Metallic: result.shaders = {compute: Metallic, name: "transparentvisibility.metallic.comp"}
        case .Emissive: result.shaders = {compute: Emissive, name: "transparentvisibility.comp"}
        }

        return result
    }

    func filterDesc()->ComputePipelineDesc
    {
        const Swag = #run filterSwag()
        return {shaders: {compute: Swag, name: "transparentvisibility.filter.comp"},
                pushConstantBytes: ScreenDispatch.PushConstantBytes}
    }

    mtd declare(graph: *RenderGraph, top: GraphResource, width, height: u32, region: TransmissionRegion, resolution: ScreenSpaceResolution, reach: f32, frame: u32, proxyGuard, temporal: bool, viewTextures: [..] const GraphResource = [])
        where ends graph
    {
        // Full screen-space AO uses half resolution here; the reduced presets use quarter
        // resolution. The cap keeps the ray budget independent of transparent overdraw.
        let grid    = transparentSignalSize(resolution, width, height)
        let columns = grid.columns
        let rows    = grid.rows
        .output = graph.createTexture("transparent visibility samples",
                                      {width: 2 * columns, height: rows, format: .Rgba32Float, storage: true})

        // Keep the grid aligned to the full view. The extra texel in the scaled region
        // includes the neighboring samples read by the forward pass at each edge.
        let cells = region.downsampled(width, height, columns, rows)
        let flags = (proxyGuard ? Shading.VisibilityGuarded : 0) | (temporal ? Shading.VisibilityTemporal : 0)
        .constants.size  = [columns, rows]
        .constants.frame = frame
        .constants.flags = flags
        .constants.reach = reach
        .constants.low   = cells.left | (cells.top << 16)
        .constants.high  = cells.right | (cells.bottom << 16)
        let pass = graph.addPass("transparent indirect visibility", .Compute)
        readViewTextures(graph, pass, viewTextures)
        graph.read(pass, top)
        graph.write(pass, .output)
    }

    mtd filter(graph: *RenderGraph, pipeline: PipelineHandle, constants: Shading.TransparentFilterPush, temporal, previous: bool, dispatch: *ScreenDispatch)->GraphResource
        where ends graph
    {
        let width  = .constants.size.x
        let height = .constants.size.y
        let desc   = TextureDesc{width, height, format: .Rgba32Float, storage: true}
        deref dispatch = ScreenDispatch.of(pipeline, constants, width, height)
        dispatch.bind(#offsetof(Shading.TransparentFilterPush.source), .output, .Texture)
        let pass = graph.addPass("transparent visibility filter", .Compute)
        graph.read(pass, .output)

        var output: GraphResource
        if temporal
        {
            let history    = graph.createReprojectedHistory("transparent visibility history", desc)
            let placements = graph.createReprojectedHistory("transparent visibility placements",
                                                            {width, height, format: .Rg32Float, storage: true})
            output = history.current
            graph.write(pass, placements.current)
            dispatch.bind(#offsetof(Shading.TransparentFilterPush.placements), placements.current, .Storage)
            if previous and
               graph.isHistoryValid(history.previous) and
               graph.isHistoryValid(placements.previous)
            {
                graph.read(pass, history.previous)
                graph.read(pass, placements.previous)
                dispatch.bind(#offsetof(Shading.TransparentFilterPush.previous), history.previous, .Texture)
                dispatch.bind(#offsetof(Shading.TransparentFilterPush.previousPlacements), placements.previous, .Texture)
            }
        }
        else
        {
            output = graph.createTexture("transparent visibility filtered", desc)
        }

        dispatch.bind(#offsetof(Shading.TransparentFilterPush.destination), output, .Storage)
        graph.write(pass, output)
        return output
    }
}

impl IRenderPass for TransparentVisibilityPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        var constants = .constants
        constants.destination = graph.storageDescriptor(.output).index
        commands.setPipeline(.pipeline)
        commands.setPushConstants(constants)
        commands.dispatch((constants.size.x + 7) / 8, (constants.size.y + 7) / 8)
    }
}
