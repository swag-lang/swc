#global internal

using Core.Math

struct TransparentVisibilityFilterConstants
{
    clipToPrevious:     Matrix4x4
    source:             u32
    destination:        u32
    previous:           u32
    previousPlacements: u32
    placements:         u32
    depthScale:         f32
    depthOffset:        f32
    reach:              f32
}

// Shares a bounded grid of indirect visibility samples among the alpha-blended draws.
struct TransparentVisibilityPass
{
    pipeline:  PipelineHandle
    constants: TraceConstants
    output:    GraphResource
}

impl TransparentVisibilityPass
{
    private const Source       = #include("shaders/transparentvisibility.comp")
    const RaySource            = #include("shaders/transparentvisibility.rays.glsl")
    const EmissionSource       = #include("shaders/transparentemission.glsl")
    private const ScreenSource = #include("../screenspace/shaders/screenspace.glsl")
    private const FilterSource = #include("shaders/transparentvisibility.filter.comp")

    // Returns the compute stage of the visibility trace.
    func traceSource()->String
    {
        var result = String.from("#version 450\n")
        result += cast(string, RayScene.ShaderSource)
        result += cast(string, ScreenSource)
        result += cast(string, RaySource)
        result += cast(string, EmissionSource)
        result += cast(string, Source)
        return result
    }

    // Returns the compute stage of the visibility filter.
    func filterSource()->String
    {
        var result = String.from("#version 450\n")
        result += cast(string, EmissionSource)
        result += cast(string, FilterSource)
        return result
    }

    func createPipeline(device: IDevice)->PipelineHandle fail
    {
        let source = TransparentVisibilityPass.traceSource()
        return try device.createComputePipeline({shaders: {glslCompute: source, name: "transparentvisibility.comp"},
                                                 pushConstantBytes: cast(u32, #sizeof(TraceConstants))})
    }

    func createFilterPipeline(device: IDevice)->PipelineHandle fail
    {
        let source = TransparentVisibilityPass.filterSource()
        return try device.createComputePipeline({shaders: {glslCompute: source, name: "transparentvisibility.filter.comp"},
                                                 pushConstantBytes: ScreenDispatch.PushConstantBytes})
    }

    mtd declare(graph: *RenderGraph, top: GraphResource, width, height: u32, region: TransmissionRegion, resolution: ScreenSpaceResolution, reach: f32, frame: u32, proxyGuard, temporal: bool)
    {
        // Full screen-space AO uses half resolution here; the reduced presets use quarter
        // resolution. The cap keeps the ray budget independent of transparent overdraw.
        let requested = resolution == .Full ? 2_u32 : 4_u32
        let scale     = Math.max(requested, Math.max((width + 319) / 320, (height + 179) / 180))
        let columns   = (width + scale - 1) / scale
        let rows      = (height + scale - 1) / scale
        .output = graph.createTexture("transparent visibility samples",
                                      {width: 2 * columns, height: rows, format: .Rgba32Float, storage: true})

        // Keep the grid aligned to the full view. The extra texel in the scaled region
        // includes the neighboring samples read by the forward pass at each edge.
        let cells = region.downsampled(width, height, columns, rows)
        let flags = (proxyGuard ? 1_u32 : 0) | (temporal ? 2_u32 : 0)
        .constants.passParams    = [columns, rows, frame, flags]
        .constants.passTables[1] = cast #bit (u32, reach)
        .constants.passTables[2] = cells.left | (cells.top << 16)
        .constants.passTables[3] = cells.right | (cells.bottom << 16)
        let pass = graph.addPass("transparent indirect visibility", .Compute)
        graph.read(pass, top)
        graph.write(pass, .output)
    }

    mtd filter(graph: *RenderGraph, pipeline: PipelineHandle, constants: TransparentVisibilityFilterConstants, temporal, previous: bool, dispatch: *ScreenDispatch)->GraphResource
    {
        let width  = .constants.passParams[0]
        let height = .constants.passParams[1]
        let desc   = TextureDesc{width, height, format: .Rgba32Float, storage: true}
        deref dispatch = ScreenDispatch.of(pipeline, constants, width, height)
        dispatch.bind(#offsetof(TransparentVisibilityFilterConstants.source), .output, .Texture)
        let pass = graph.addPass("transparent visibility filter", .Compute)
        graph.read(pass, .output)

        var output: GraphResource
        if temporal
        {
            let history    = graph.createHistory("transparent visibility history", desc)
            let placements = graph.createHistory("transparent visibility placements",
                                                 {width, height, format: .Rg32Float, storage: true})
            output = history.current
            graph.write(pass, placements.current)
            dispatch.bind(#offsetof(TransparentVisibilityFilterConstants.placements), placements.current, .Storage)
            if previous and
               graph.isHistoryValid(history.previous) and
               graph.isHistoryValid(placements.previous)
            {
                graph.read(pass, history.previous)
                graph.read(pass, placements.previous)
                dispatch.bind(#offsetof(TransparentVisibilityFilterConstants.previous), history.previous, .Texture)
                dispatch.bind(#offsetof(TransparentVisibilityFilterConstants.previousPlacements), placements.previous, .Texture)
            }
        }
        else
        {
            output = graph.createTexture("transparent visibility filtered", desc)
        }

        dispatch.bind(#offsetof(TransparentVisibilityFilterConstants.destination), output, .Storage)
        graph.write(pass, output)
        return output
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
