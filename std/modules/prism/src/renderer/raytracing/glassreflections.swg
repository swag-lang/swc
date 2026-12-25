#global internal

using Core, Core.Math, Swag

struct GlassReflectionConstants
{
    trace:       TraceConstants
    localLights: u32
    sampleFrame: u32
    view:        u32
    motion:      u32
}

struct GlassReflectionFilter
{
    color: GraphResource
    depth: GraphResource
}

// A world-space hierarchy of point and spot lights for the positions reached by glass rays.
// The view light grid only covers the current frustum. Light indices here address the existing
// traced light table, whose directional prefix is added in the shader.
struct GlassReflectionLights
{
    inputs: Array!{TracedLight}
    data:   ElementArray
    active: bool
}

impl GlassReflectionLights
{
    mtd prepare(device: IDevice, lights: [..] const TracedLight)->u32 fail
        where ends .inputs
    {
        if not lights.count
        {
            return 0
        }

        if lights.count == .inputs.count and Memory.compare(lights.buffer, .inputs.toSlice().buffer, lights.count * #sizeof(TracedLight)) == 0
        {
            return .active ? .data.descriptor.index : 0
        }

        var boxes:   Array!{Bounds}
        var indices: Array!{u32}
        for light, index in lights
        {
            if light.kind == cast(u32, LightKind.Point) or light.kind == cast(u32, LightKind.Spot)
            {
                boxes.add(Bounds{min: light.position, max: light.position})
                indices.add(cast(u32, index))
            }
        }

        if not boxes.isEmpty()
        {
            var nodes: Array!{BvhNode}
            var order: Array!{u32}
            discard buildBvh(boxes.toSlice(), 0, ref nodes, ref order)

            // Header, three texels per node, then the original local light indices in leaf order.
            let firstIndex = 1 + nodes.count * 3
            var elements: Array!{Vector4}
            elements.resize(firstIndex + indices.count)
            elements[0].x = cast #bit (f32, cast(u32, firstIndex))
            for item, index in order
            {
                elements[firstIndex + index].x = cast #bit (f32, indices[item])
            }

            // The children follow the parent. Fill their intensity and range bounds first.
            for index in reversed(nodes.count)
            {
                let node = nodes[index]
                let at   = 1 + index * 3
                var peak:         f32
                var reachSquared: f32
                if node.count
                {
                    for offset in node.count
                    {
                        let light    = lights[indices[order[node.first + offset]]]
                        let radiance = light.radiance
                        peak = Math.max(peak, radiance.x + radiance.y + radiance.z)
                        let rangeSquared = light.range > 0 ? light.range * light.range : Swag.F32.Max
                        reachSquared = Math.max(reachSquared, rangeSquared)
                    }
                }
                else
                {
                    let left = 1 + node.first * 3
                    peak         = Math.max(elements[left + 2].x, elements[left + 5].x)
                    reachSquared = Math.max(elements[left + 2].y, elements[left + 5].y)
                }

                elements[at]     = {node.lo.x, node.lo.y, node.lo.z, cast #bit (f32, node.first)}
                elements[at + 1] = {node.hi.x, node.hi.y, node.hi.z, cast #bit (f32, node.count)}
                elements[at + 2] = {peak, reachSquared, 0, 0}
            }

            try .data.write(device, elements.toSlice())
        }

        .inputs.clear()
        .inputs.add(lights)
        .active = not boxes.isEmpty()
        return .active ? .data.descriptor.index : 0
    }
}

// Shares the mirror reflections of the foremost glass with the transparent forward pass.
struct GlassReflectionPass
{
    pipeline:  PipelineHandle
    constants: GlassReflectionConstants
    output:    GraphResource
    motion:    GraphResource
    extent:    [2] u32
    grid:      [2] u32
}

impl GlassReflectionPass
{
    private const ScreenSource = #run shaderText(#include("../screenspace/shaders/screenspace.glsl"))

    // Narrower lobes trace a mirror ray. Wider lobes use probes and the environment.
    const GlossyThreshold = 0.1_f32
    const MaxRoughness    = 0.3_f32

    // The filters in the two languages.
    const HistoryShaders = ShaderSources{glslCompute: #run shaderText(#include("shaders/glassreflections.temporal.comp")), swagCompute: #run screenShader("accumulateGlassReflections", "temporal.swg", #include("shaders/glassreflections.temporal.swg")), name: "glassreflections.temporal.comp"}
    const SpatialShaders = ShaderSources{glslCompute: #run shaderText(#include("shaders/glassreflections.spatial.comp")), swagCompute: #run screenShader("filterGlassReflections", "spatial.swg", #include("shaders/glassreflections.spatial.swg")), name: "glassreflections.spatial.comp"}

    // Returns the compute stage of the filter `sourceCode`.
    func filterSource(sourceCode: string)->String
    {
        var result = String.from("#version 450\n")
        result += #run shaderText(#include("../shaders/depthguide.glsl"))
        result += ScreenSource
        result += sourceCode
        return result
    }

    // Starts building the pipelines of both filters on the shared task pool of `device`.
    internal func preparePipelines(device: *VulkanDevice)
        where ends any DebugDraw.Hud.groups
        where ends device
    {
        let history = filterSource(HistoryShaders.glslCompute)
        let spatial = filterSource(SpatialShaders.glslCompute)
        device.prepareComputePipeline({shaders: {glslCompute: history, swagCompute: HistoryShaders.swagCompute, name: HistoryShaders.name}})
        device.prepareComputePipeline({shaders: {glslCompute: spatial, swagCompute: SpatialShaders.swagCompute, name: SpatialShaders.name}})
    }

    private func filterPipeline(device: IDevice, interactive: maybe *VulkanDevice, shaders: ShaderSources)->PipelineHandle fail
    {
        let source = filterSource(shaders.glslCompute)
        let desc   = ComputePipelineDesc{shaders: {glslCompute: source, swagCompute: shaders.swagCompute, name: shaders.name}, pushConstantBytes: ScreenDispatch.PushConstantBytes}
        return interactive ? interactive.adoptCompute(desc) : try device.createComputePipeline(desc)
    }

    // Keep the unfiltered trace drawable until both filters can run together.
    func prepareFilters(device: IDevice, interactive: maybe *VulkanDevice, history, spatial: *PipelineHandle)->bool fail
    {
        if not history.isValid()
        {
            deref history = try filterPipeline(device, interactive, HistoryShaders)
        }

        if not spatial.isValid()
        {
            deref spatial = try filterPipeline(device, interactive, SpatialShaders)
        }

        return history.isValid() and spatial.isValid()
    }

    func createSpatialPipeline(device: IDevice)->PipelineHandle fail => try filterPipeline(device, null, SpatialShaders)

    // Projects a conservative box of the glass into a grid of at most 960 by 540 cells.
    // Keep an extra cell for the forward pass's filter and use the whole view at the eye plane.
    private func coveredCells(bounds: Bounds, projection: Matrix4x4, columns, rows: u32)->[2] u32
    {
        if bounds.isEmpty()
        {
            return [0, columns | (rows << 16)]
        }

        var low  = Vector2{1, 1}
        var high = Vector2{-1, -1}
        for corner in 8
        {
            let position = Vector4{(corner & 1) ? bounds.max.x : bounds.min.x,
                                   (corner & 2) ? bounds.max.y : bounds.min.y,
                                   (corner & 4) ? bounds.max.z : bounds.min.z, 1}
            let clip = projection.transformVector(position)
            if clip.w <= 0
            {
                return [0, columns | (rows << 16)]
            }

            let x = Math.clamp(clip.x / clip.w, -1, 1)
            let y = Math.clamp(clip.y / clip.w, -1, 1)
            low  = {Math.min(low.x, x), Math.min(low.y, y)}
            high = {Math.max(high.x, x), Math.max(high.y, y)}
        }

        let left   = cast(u32, Math.max(Math.floor((low.x * 0.5 + 0.5) * columns) - 1, 0))
        let bottom = cast(u32, Math.max(Math.floor((low.y * 0.5 + 0.5) * rows) - 1, 0))
        let right  = Math.min(cast(u32, Math.ceil((high.x * 0.5 + 0.5) * columns)) + 1, columns)
        let top    = Math.min(cast(u32, Math.ceil((high.y * 0.5 + 0.5) * rows)) + 1, rows)
        return [left | (bottom << 16), right | (top << 16)]
    }

    mtd declare(graph: *RenderGraph, top: GraphResource, probes: ProbeResources, volume: u32, width, height: u32, settings: TracedReflectionSettings, bounds: Bounds, projection: Matrix4x4)
        where ends graph
    {
        let grid    = transparentSignalSize(settings.resolution, width, height)
        let columns = grid.columns
        let rows    = grid.rows
        let region  = coveredCells(bounds, projection, columns, rows)

        // Align the storage to workgroups so the pool can reuse it as the glass moves.
        let left   = (region[0] & 0xFFFF) / 8 * 8
        let bottom = (region[0] >> 16) / 8 * 8
        let right  = Math.min(((region[1] & 0xFFFF) + 7) / 8 * 8, columns)
        let topRow = Math.min(((region[1] >> 16) + 7) / 8 * 8, rows)
        .extent                        = [right - left, topRow - bottom]
        .grid                          = [left | (bottom << 16), columns | (rows << 16)]
        .output                        = graph.createTexture("glass reflections", {width: .extent[0], height: .extent[1], format: .Rgba16Float, mipmaps: false, storage: true})
        .constants.trace.passParams    = [columns, rows, volume, region[0]]
        .constants.trace.passTables[1] = cast #bit (u32, settings.distance)
        .constants.trace.passTables[2] = cast #bit (u32, Math.min(settings.maxRoughness, MaxRoughness))
        .constants.trace.passTables[3] = region[1]
        let pass = graph.addPass("glass reflections", .Compute)
        if top.isValid()
        {
            graph.read(pass, top)
        }

        if probes.irradiance.isValid()
        {
            graph.read(pass, probes.irradiance)
            graph.read(pass, probes.visibility)
            graph.read(pass, probes.data)
        }

        graph.write(pass, .output)
        if .constants.view
        {
            .motion = graph.createTexture("glass reflection motion", {width: .extent[0], height: .extent[1], format: .Rgba32Float, mipmaps: false, storage: true})
            graph.write(pass, .motion)
        }
    }

    mtd const resolveHistory(graph: *RenderGraph, pipeline: PipelineHandle, cut: GraphResource, previousOrigin: u32, previous, checkTarget: bool, dispatch: *ScreenDispatch)->{radiance, placements: GraphResource}
        where ends graph
    {
        let width      = .extent[0]
        let height     = .extent[1]
        let history    = graph.createReprojectedHistory("glass reflection history", {width: width, height: height, format: .Rgba32Float, mipmaps: false, storage: true})
        let placements = graph.createReprojectedHistory("glass reflection placements", {width: width, height: height, format: .R32Float, mipmaps: false, storage: true})
        let constants  = Shading.GlassHistoryPush{origin: .grid[0], previousOrigin: previousOrigin, checkTarget: cast(u32, checkTarget)}
        deref dispatch = ScreenDispatch.of(pipeline, constants, width, height)
        dispatch.bind(#offsetof(Shading.GlassHistoryPush.samples), .output, .Texture)
        dispatch.bind(#offsetof(Shading.GlassHistoryPush.motion), .motion, .Texture)
        dispatch.bind(#offsetof(Shading.GlassHistoryPush.destination), history.current, .Storage)
        dispatch.bind(#offsetof(Shading.GlassHistoryPush.placements), placements.current, .Storage)
        let pass = graph.addPass("glass reflection history", .Compute)
        graph.read(pass, .output)
        graph.read(pass, .motion)
        graph.write(pass, history.current)
        graph.write(pass, placements.current)
        if previous and
           graph.isHistoryValid(history.previous) and
           graph.isHistoryValid(placements.previous)
        {
            graph.read(pass, history.previous)
            graph.read(pass, placements.previous)
            dispatch.bind(#offsetof(Shading.GlassHistoryPush.previous), history.previous, .Texture)
            dispatch.bind(#offsetof(Shading.GlassHistoryPush.previousPlacements), placements.previous, .Texture)
            if cut.isValid()
            {
                graph.read(pass, cut)
                dispatch.bind(#offsetof(Shading.GlassHistoryPush.cut), cut, .Texture)
            }
        }

        return {history.current, placements.current}
    }

    mtd const resolveSpatial(graph: *RenderGraph, pipeline: PipelineHandle, samples, placements: GraphResource, dispatch: *ScreenDispatch)->GlassReflectionFilter
        where ends graph
    {
        let width  = .extent[0]
        let height = .extent[1]
        let color  = graph.createTexture("filtered glass radiance", {width: width, height: height, format: .Rgba16Float, mipmaps: false, storage: true})
        let depth  = graph.createTexture("filtered glass depth", {width: width, height: height, format: .R32Float, mipmaps: false, storage: true})
        deref dispatch = ScreenDispatch.of(pipeline, Shading.GlassSpatialPush{}, width, height)
        dispatch.bind(#offsetof(Shading.GlassSpatialPush.samples), samples, .Texture)
        dispatch.bind(#offsetof(Shading.GlassSpatialPush.placements), placements, .Texture)
        dispatch.bind(#offsetof(Shading.GlassSpatialPush.destination), color, .Storage)
        dispatch.bind(#offsetof(Shading.GlassSpatialPush.depth), depth, .Storage)
        let pass = graph.addPass("glass reflection filter", .Compute)
        graph.read(pass, samples)
        graph.read(pass, placements)
        graph.write(pass, color)
        graph.write(pass, depth)
        return {color, depth}
    }
}

impl IRenderPass for GlassReflectionPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        var constants = .constants
        constants.trace.passTables[0] = graph.storageDescriptor(.output).index
        if .motion.isValid()
        {
            constants.motion = graph.storageDescriptor(.motion).index
        }

        commands.setPipeline(.pipeline)
        commands.setPushConstants(constants)
        commands.dispatch((.extent[0] + 7) / 8, (.extent[1] + 7) / 8)
    }
}
