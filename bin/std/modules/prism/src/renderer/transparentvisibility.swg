#global internal

using Core.Math

// Shares a bounded grid of indirect visibility samples among the alpha-blended draws.
struct TransparentVisibilityPass
{
    pipeline:  PipelineHandle
    constants: TraceConstants
    output:    GraphResource
}

impl TransparentVisibilityPass
{
    private const Source = #include("shaders/transparentvisibility.comp")

    func createPipeline(device: IDevice)->PipelineHandle fail
    {
        var source = String.from("#version 450\n")
        source += cast(string, RayScene.ShaderSource)
        source += cast(string, Source)
        return try device.createComputePipeline({shaders: {glslCompute: source},
                                                 pushConstantBytes: cast(u32, #sizeof(TraceConstants))})
    }

    mtd declare(graph: *RenderGraph, top: GraphResource, width, height: u32, region: TransmissionRegion,
                resolution: ScreenSpaceResolution, reach: f32, frame: u32, proxyGuard: bool)->GraphResource
    {
        // Full screen-space AO uses half resolution here; the reduced presets use quarter
        // resolution. The cap keeps the ray budget independent of transparent overdraw.
        let requested = resolution == .Full ? 2_u32 : 4_u32
        let scale     = Math.max(requested, Math.max((width + 319) / 320, (height + 179) / 180))
        let columns   = (width + scale - 1) / scale
        let rows      = (height + scale - 1) / scale
        .output = graph.createTexture("transparent indirect visibility",
                                      {width: columns, height: rows, format: .Rg16Float, storage: true})
        // Keep the grid aligned to the full view. The extra texel in the scaled region
        // includes the neighboring samples read by the forward pass at each edge.
        let cells = region.downsampled(width, height, columns, rows)
        .constants.passParams    = [columns, rows, frame, proxyGuard ? 1 : 0]
        .constants.passTables[1] = cast #bit (u32, reach)
        .constants.passTables[2] = cells.left | (cells.top << 16)
        .constants.passTables[3] = cells.right | (cells.bottom << 16)
        let pass = graph.addPass("transparent indirect visibility", .Compute)
        graph.read(pass, top)
        graph.write(pass, .output)
        return .output
    }
}

impl IRenderPass for TransparentVisibilityPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        var constants = .constants
        constants.passTables[0] = graph.storageDescriptor(.output).index
        commands.setPipeline(.pipeline)
        commands.setPushConstants(constants)
        commands.dispatch((constants.passParams[0] + 7) / 8, (constants.passParams[1] + 7) / 8)
    }
}
