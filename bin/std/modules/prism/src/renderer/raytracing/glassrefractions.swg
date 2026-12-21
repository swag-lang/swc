#global internal

using Core.Math

// Full-resolution exit paths for smooth, visible volumes in a bounded part of the view.
struct GlassRefractionPass
{
    const MaxRoughness = 0.08_f32
    const PixelBudget  = 40960_u32

    pipeline:    PipelineHandle
    constants:   TraceConstants
    output:      GraphResource
    region:      TransmissionRegion
    paneDepth:   GraphResource
    opaqueDepth: GraphResource
    nearest:     f32
    sampler:     Descriptor
}

impl GlassRefractionPass
{
    func workPixels(region: TransmissionRegion)->u64
    {
        let groupsX = (region.right - region.left + 7) / 8
        let groupsY = (region.bottom - region.top + 7) / 8
        return cast(u64, groupsX) * groupsY * 64
    }

    // Returns the compute stage of the pass.
    func source()->String
    {
        var result = String.from("#version 450\n#define TRACE_GLASS_REFRACTION\n")
        result.appendFormat("#define GLASS_REFRACTION_ROUGHNESS %\n", cast #bit (u32, MaxRoughness))
        result += cast(string, #include("../shaders/depthguide.glsl"))
        result += cast(string, RayScene.ShaderSource)
        result += cast(string, #include("shaders/glassrefraction.comp"))
        return result
    }

    func createPipeline(device: IDevice)->PipelineHandle fail
    {
        let source = GlassRefractionPass.source()
        return try device.createComputePipeline({shaders: {glslCompute: source, name: "glassrefraction.comp"}, pushConstantBytes: cast(u32, #sizeof(TraceConstants))})
    }

    mtd declare(graph: *RenderGraph, top: GraphResource, width, height: u32)
    {
        let spanX = .region.right - .region.left
        let spanY = .region.bottom - .region.top
        .output = graph.createTexture("glass refraction", {width: spanX, height: spanY, format: .Rgba16Float, storage: true})
        .constants.passParams = [width, height, .region.left | (.region.top << 16), cast #bit (u32, .nearest)]
        let pass = graph.addPass("glass refraction", .Compute)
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
        constants.passTables[0] = graph.storageDescriptor(.output).index
        if .opaqueDepth.isValid()
        {
            constants.passTables[1] = graph.depthDescriptor(.opaqueDepth).index
        }

        constants.passTables[3] = .sampler.index
        if .paneDepth.isValid()
        {
            constants.passTables[2] = graph.textureDescriptor(.paneDepth).index
        }

        commands.setPipeline(.pipeline)
        commands.setPushConstants(constants)
        commands.dispatch((.region.right - .region.left + 7) / 8, (.region.bottom - .region.top + 7) / 8)
    }
}
