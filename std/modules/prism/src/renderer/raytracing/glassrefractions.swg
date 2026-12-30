#global internal

using Core.Math, Core

// Full-resolution exit paths for smooth, visible volumes in a bounded part of the view.
struct GlassRefractionPass
{
    const MaxRoughness   = Shading.RefractionRoughness
    const PixelBudget    = Shading.GlassExitPixelBudget
    const FadePixels     = Shading.GlassExitFadePixels
    const MaxBoundsCount = 64

    pipeline:    PipelineHandle
    constants:   Shading.GlassRefractionPush
    outputs:     [2] GraphResource
    regions:     [2] TransmissionRegion
    paneDepth:   GraphResource
    opaqueDepth: GraphResource
    nearest:     f32
    sampler:     Descriptor
}

impl GlassRefractionPass
{
    // The pass, on a device without ray queries, then with them.
    private const SwagSources: [2] StageSource = [#run shaderOf(.None), #run shaderOf(.Top)]

    private func shaderOf(mode: Shading.TraceMode)->StageSource
    {
        let files = [SwagCommon, SwagScreenSpace, RayScene.SwagRays, RayScene.SwagSurface, RayScene.SwagLights, swagFile("glassrefraction.swg", #include("shaders/glassrefraction.swg"))]
        return stageOf("traceGlassRefraction", files, [cast(u64, mode | .Solid)])
    }

    func workPixels(region: TransmissionRegion)->u64
    {
        let groupsX = (region.right - region.left + 7) / 8
        let groupsY = (region.bottom - region.top + 7) / 8
        return cast(u64, groupsX) * groupsY * 64
    }

    // Split only when the enclosing rectangle would reduce exit strength. Either axis can
    // separate a pair of projected groups. A gap never cuts a draw's bounds.
    func chooseRegions(bounds: [..] TransmissionRegion, combined: TransmissionRegion)->[2] TransmissionRegion
    {
        var regions: [2] TransmissionRegion = [combined, {}]
        var work = workPixels(combined)
        if work > PixelBudget - FadePixels and bounds.count > 1
        {
            splitAlong(bounds, false, ref regions, ref work)
            splitAlong(bounds, true, ref regions, ref work)
        }

        return work < PixelBudget ? regions : [TransmissionRegion{}, {}]
    }

    private func splitAlong(bounds: [..] TransmissionRegion, vertical: bool, best: *[2] TransmissionRegion, work: *u64)
    {
        Slice.sort(bounds, func|vertical|(a, b) => vertical ? a.top <=> b.top : a.left <=> b.left)
        var suffix: [MaxBoundsCount] TransmissionRegion
        var right:  TransmissionRegion
        for offset in bounds.count - 1
        {
            let index = bounds.count - 1 - offset
            right         = right.united(bounds[index])
            suffix[index] = right
        }

        var left: TransmissionRegion
        for index in 1 until bounds.count
        {
            left  = left.united(bounds[index - 1])
            right = suffix[index]
            let separate = vertical ? left.bottom <= right.top : left.right <= right.left
            if separate
            {
                let pixels = workPixels(left) + workPixels(right)
                if pixels < deref work
                {
                    deref best = [left, right]
                    deref work = pixels
                }
            }
        }
    }

    // Returns the pipeline of the pass.
    func pipelineDesc(hasTop: bool)->ComputePipelineDesc
    {
        return {shaders: {compute: SwagSources[hasTop ? 1 : 0], name: "glassrefraction.comp"}, pushConstantBytes: cast(u32, #sizeof(Shading.GlassRefractionPush))}
    }

    mtd declare(graph: *RenderGraph, top: GraphResource, width, height: u32, viewTextures: [..] const GraphResource = [])
        where ends graph
    {
        .constants.size    = [width, height]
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

        for region, index in .regions where not region.isEmpty()
        {
            let spanX = region.right - region.left
            let spanY = region.bottom - region.top
            .outputs[index] = graph.createTexture("glass refraction", {width: spanX, height: spanY, format: .Rgba16Float, storage: true})
            graph.write(pass, .outputs[index])
        }
    }
}

impl IRenderPass for GlassRefractionPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        var constants = .constants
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
        for region, index in .regions where not region.isEmpty()
        {
            constants.destination = graph.storageDescriptor(.outputs[index]).index
            constants.origin      = region.left | (region.top << 16)
            commands.setPushConstants(constants)
            commands.dispatch((region.right - region.left + 7) / 8, (region.bottom - region.top + 7) / 8)
        }
    }
}
