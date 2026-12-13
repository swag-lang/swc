#global internal

using Core.Math

// Shares the mirror reflections of the foremost glass with the transparent forward pass.
struct GlassReflectionPass
{
    pipeline:  PipelineHandle
    constants: TraceConstants
    output:    GraphResource
    extent:    [2] u32
    grid:      [2] u32
}

impl GlassReflectionPass
{
    // At higher roughness the lobe needs more than a single mirror sample.
    const MirrorRoughness = 0.1_f32

    // Projects a conservative box of the glass into a grid of at most 320 by 180 cells.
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
            low   = {Math.min(low.x, x), Math.min(low.y, y)}
            high  = {Math.max(high.x, x), Math.max(high.y, y)}
        }

        let left   = cast(u32, Math.max(Math.floor((low.x * 0.5 + 0.5) * columns) - 1, 0))
        let bottom = cast(u32, Math.max(Math.floor((low.y * 0.5 + 0.5) * rows) - 1, 0))
        let right  = Math.min(cast(u32, Math.ceil((high.x * 0.5 + 0.5) * columns)) + 1, columns)
        let top    = Math.min(cast(u32, Math.ceil((high.y * 0.5 + 0.5) * rows)) + 1, rows)
        return [left | (bottom << 16), right | (top << 16)]
    }

    mtd declare(graph: *RenderGraph, top: GraphResource, probes: ProbeResources, volume: u32,
                width, height: u32, settings: TracedReflectionSettings, bounds: Bounds, projection: Matrix4x4)->GraphResource
    {
        let requested = settings.resolution == .Full ? 2_u32 : 4_u32
        let scale     = Math.max(requested, Math.max((width + 319) / 320, (height + 179) / 180))
        let columns   = (width + scale - 1) / scale
        let rows      = (height + scale - 1) / scale
        let region    = coveredCells(bounds, projection, columns, rows)

        // Align the storage to workgroups so the pool can reuse it as the glass moves.
        let left   = (region[0] & 0xffff) / 8 * 8
        let bottom = (region[0] >> 16) / 8 * 8
        let right  = Math.min(((region[1] & 0xffff) + 7) / 8 * 8, columns)
        let topRow = Math.min(((region[1] >> 16) + 7) / 8 * 8, rows)
        .extent = [right - left, topRow - bottom]
        .grid = [left | (bottom << 16), columns | (rows << 16)]
        .output = graph.createTexture("glass reflections", {width: .extent[0], height: .extent[1], format: .Rgba16Float, storage: true})
        .constants.passParams    = [columns, rows, volume, region[0]]
        .constants.passTables[1] = cast #bit (u32, settings.distance)
        .constants.passTables[2] = cast #bit (u32, Math.min(settings.maxRoughness, MirrorRoughness))
        .constants.passTables[3] = region[1]
        let pass = graph.addPass("glass reflections", .Compute)
        graph.read(pass, top)
        if probes.irradiance.isValid()
        {
            graph.read(pass, probes.irradiance)
            graph.read(pass, probes.visibility)
            graph.read(pass, probes.data)
        }

        graph.write(pass, .output)
        return .output
    }
}

impl IRenderPass for GlassReflectionPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        var constants = .constants
        constants.passTables[0] = graph.storageDescriptor(.output).index
        commands.setPipeline(.pipeline)
        commands.setPushConstants(constants)
        commands.dispatch((.extent[0] + 7) / 8, (.extent[1] + 7) / 8)
    }
}
