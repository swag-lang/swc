#global internal

using Core.Math, Core

// Full-resolution exit paths for smooth, visible volumes in a bounded part of the view.
struct GlassRefractionPass
{
    const MaxRoughness = Shading.RefractionRoughness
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
    // The pass in Swag, on a device without ray queries, then with them.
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

    // Returns the compute stage of the pass.
    func source()->String
    {
        var result = String.from("#version 450\n#define TRACE_GLASS_REFRACTION\n")
        result.appendFormat("#define GLASS_REFRACTION_ROUGHNESS %\n", cast #bit (u32, MaxRoughness))
        result += #run shaderText(#include("../shaders/depthguide.glsl"))
        result += RayScene.ShaderSource
        result += #run shaderText(#include("shaders/glassrefraction.comp"))
        return result
    }

    // Returns the pipeline of the pass, of which `source` is the whole GLSL.
    func pipelineDesc(source: string, hasTop: bool)->ComputePipelineDesc
    {
        return {shaders: {glslCompute: source, swagCompute: SwagSources[hasTop ? 1 : 0], name: "glassrefraction.comp"}, pushConstantBytes: cast(u32, #sizeof(TraceConstants))}
    }

    mtd declare(graph: *RenderGraph, top: GraphResource, width, height: u32)
        where ends graph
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
