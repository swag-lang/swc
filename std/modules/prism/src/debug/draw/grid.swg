#global public
#global namespace DebugDraw

using Core, Core.Math

private const PlaceGridSwag = #run swagShader("placeGrid", "grid.swg", #include("shaders/grid.swg"))
private const PaintGridSwag = #run swagShader("paintGrid", "grid.swg", #include("shaders/grid.swg"))

/*
How the reference grid of a viewer looks.

The grid lies on the infinite horizontal plane at `height`. Each screen pixel ray is intersected
with the plane, so the grid has no finite line count or world-space reach. Minor lines follow
`cellSize`, `majorEvery` selects major intervals, and the two world axes have their own colors.
The shader blends between levels as lines crowd together and fades at the horizon. The grid
extends beyond the scene's near and far planes, while nearer objects still cover it.
*/
struct GridSettings
{
    public
    {
        visible:    bool                                // Whether the grid is drawn.
        cellSize:   f32     = 1                         // Distance between minor lines, in scene units.
        majorEvery: u32     = 10                        // Minor cells along the side of a major cell.
        height:     f32     = 0                         // Height of the plane.
        minorColor: Vector4 = {0.5, 0.5, 0.5, 0.35}     // Display color of the minor lines, opacity in W.
        majorColor: Vector4 = {0.6, 0.6, 0.6, 0.7}      // Display color of the major lines, opacity in W.
        axisXColor: Vector4 = {0.85, 0.3, 0.3, 0.9}     // Display color of the line along X.
        axisZColor: Vector4 = {0.3, 0.45, 0.9, 0.9}     // Display color of the line along Z.
    }
}

impl GridSettings
{
    // Smallest distance between minor lines.
    const MinCellSize: f32 = 0.0001

    // Returns the settings with a usable cell size and major spacing.
    mtd const sanitized()->GridSettings
    {
        var result = deref me
        result.cellSize   = Math.max(Math.abs(.cellSize), MinCellSize)
        result.majorEvery = Math.max(.majorEvery, 2)
        return result
    }
}

// Records the ground strips into the scene pass.
private struct GridRecorder
{
    pipeline: PipelineHandle
    entry:    u32     // Buffer table entry of the frame's [[Shading.GridConstants]].
}

internal impl IOverlayRecorder for GridRecorder
{
    mtd impl record(commands: *CommandList)
    {
        commands.setPipeline(.pipeline)
        commands.setPushConstants(Shading.GridPush{.entry})
        commands.draw(18)
    }
}

// The buffer of the grid constants of one frame slot.
private struct GridSlot
{
    buffer: BufferHandle
    bytes:  [..] u8 = []
    entry:  Descriptor
}

/*
Draws the infinite reference grid of [[Prism.DebugDraw.GridSettings]] against the scene depth.
The vertex shader covers the visible ground with three strips, and the fragment shader filters
the lines. The owner changes the settings with `set` from any thread; a hidden grid declares no pass.
*/
#[Swag.NoCopy]
struct Grid
{
    mutex:    Swag.Mutex
    settings: GridSettings
    pipeline: PipelineHandle
    uniforms: Shading.GridConstants
    drawer:   GridRecorder
    slots:    [FrameRing.MaxFramesInFlight] GridSlot     // Constants of each frame slot, which the GPU is done with when the slot comes back.
}

private impl Grid
{
    // Unprojects a clip coordinate at infinity into a ray per unit of view depth.
    func infiniteRay(inverse: Matrix4x4, x, y: f32)->Vector3
    {
        let at = inverse.transformVector({x, y, 1, 1})
        return {at.x, at.y, at.z}
    }

    // Replaces the rays of the uniforms by the ground points themselves, which move linearly over
    // the screen of an orthographic view, as their depth does. Returns false for a horizontal view.
    mtd followParallelRays(context: *const OverlayContext, planeHeight: f32)->bool
    {
        let inverse = context.inverseViewProjection
        let start   = inverse.transformPoint({0, 0, -1})
        let forward = (inverse.transformPoint({0, 0, 1}) - start).normalized()
        if Math.abs(forward.y) < 1e-4
        {
            return false
        }

        // A point of the near plane at screen Y `y` meets the ground after `first + step * y`.
        let stepX = inverse.transformPoint({1, 0, -1}) - start
        let stepY = inverse.transformPoint({0, 1, -1}) - start
        let first = (planeHeight + context.eye.y - start.y) / forward.y
        let step  = -stepY.y / forward.y
        let range = context.farPlane - context.nearPlane
        let slope = Math.abs(step) < 1e-7 ? 1e-7 : step
        let from  = Math.clamp((-context.nearPlane - first) / slope, -1, 1)
        let near  = Math.clamp(-first / slope, -1, 1)
        let far   = Math.clamp((range - first) / slope, -1, 1)
        .uniforms.rayCenter    = [start.x + forward.x * first, 0, start.z + forward.z * first, 0]
        .uniforms.rayStepX     = [stepX.x, 0, stepX.z, 0]
        .uniforms.rayStepY     = [stepY.x + forward.x * step, 0, stepY.z + forward.z * step, 0]
        .uniforms.stripEdges   = [from, near, far, slope > 0 ? 1 : -1]
        .uniforms.projection.x = first / range
        .uniforms.projection.y = step / range
        .uniforms.projection.w = Math.abs(forward.y)
        return true
    }
}

impl Grid
{
    // Changes what the next frames draw.
    mtd set(settings: GridSettings)
    {
        Sync.scopedLock(ref .mutex)
        .settings = settings
    }

    // Returns what the next frames draw.
    mtd get()->GridSettings
    {
        Sync.scopedLock(ref .mutex)
        return .settings
    }
}

impl IRenderOverlay for Grid
{
    mtd impl declare(device: IDevice, context: *const OverlayContext, graph: *OverlayGraph) fail
    {
        let settings = .get()
        if not settings.visible
        {
            return
        }

        if not .pipeline.isValid()
        {
            .pipeline = try device.createPipeline({shaders: {vertex: PlaceGridSwag, fragment: PaintGridSwag, name: "grid.frag"},
                                                   cullMode: .None,
                                                   depthTest: true,
                                                   depthWrite: false,
                                                   depthCompare: .LessEqual,
                                                   blend: .Alpha,
                                                   attachments: context.sceneAttachments,
                                                   pushConstantBytes: cast(u32, #sizeof(Shading.GridPush))})
        }

        let valid        = settings.sanitized()
        let planeHeight  = valid.height - context.eye.y
        let orthographic = context.isOrthographic()
        if Math.abs(planeHeight) < 1e-7 and not orthographic
        {
            return
        }

        // Orbit cameras have no roll. A ground ray's Y component depends on the
        // viewport row alone, so the horizon and both depth limits cut horizontal strips.
        let inverse      = context.inverseViewProjection
        let infinite     = context.hasInfiniteFarPlane()
        let center       = infinite ? infiniteRay(inverse, 0, 0) : inverse.transformPoint({0, 0, 1})
        let rayCenter    = infinite ? center : (center - context.eye) / context.farPlane
        let rayStepX     = infinite ? infiniteRay(inverse, 1, 0) - center : (inverse.transformPoint({1, 0, 1}) - center) / context.farPlane
        let rayStepY     = infinite ? infiniteRay(inverse, 0, 1) - center : (inverse.transformPoint({0, 1, 1}) - center) / context.farPlane
        let towardGround = (planeHeight < 0) == (rayStepY.y < 0) ? 1_f32 : -1_f32
        let slope        = Math.abs(rayStepY.y) < 1e-7 ? (rayStepY.y < 0 ? -1e-7 : 1e-7) : rayStepY.y
        let horizon      = Math.clamp(-rayCenter.y / slope, -1, 1)
        let farEdge      = infinite ? horizon : Math.clamp((planeHeight / context.farPlane - rayCenter.y) / slope, -1, 1)
        let nearEdge     = Math.clamp((planeHeight / context.nearPlane - rayCenter.y) / slope, -1, 1)
        if horizon == towardGround and not orthographic
        {
            return
        }

        let majorInterval = cast(f32, valid.majorEvery)
        let logInterval   = Math.log2(majorInterval)
        let depthScale    = infinite ? 1 : context.farPlane / (context.farPlane - context.nearPlane)
        .uniforms.camera     = [context.eye.x, context.eye.y, context.eye.z, planeHeight]
        .uniforms.rayCenter  = [rayCenter.x, rayCenter.y, rayCenter.z, 0]
        .uniforms.rayStepX   = [rayStepX.x, 0, rayStepX.z, 0]
        .uniforms.rayStepY   = [rayStepY.x, slope, rayStepY.z, 0]
        .uniforms.stripEdges = [horizon, farEdge, nearEdge, towardGround]
        .uniforms.grid       = [valid.cellSize, majorInterval, context.exposure, logInterval]
        .uniforms.projection = [depthScale, -context.nearPlane * depthScale, 1 / logInterval, 0]
        if orthographic and not .followParallelRays(context, planeHeight)
        {
            return
        }

        .uniforms.minorColor = vectorOf(valid.minorColor)
        .uniforms.majorColor = vectorOf(valid.majorColor)
        .uniforms.axisXColor = vectorOf(valid.axisXColor)
        .uniforms.axisZColor = vectorOf(valid.axisZColor)
        let slot = ref .slots[context.frameSlot]
        if not slot.buffer.isValid()
        {
            slot.buffer = try device.createBuffer(BufferDesc{size: #sizeof(Shading.GridConstants), usage: .Storage, memory: .Upload}, [])
            slot.bytes  = try device.mapBuffer(slot.buffer)
            slot.entry  = try device.createBufferDescriptor(slot.buffer, 0, #sizeof(Shading.GridConstants))
        }

        Memory.copy(slot.bytes.buffer, ref .uniforms, #sizeof(Shading.GridConstants))
        try device.flushBuffer(slot.buffer, 0, #sizeof(Shading.GridConstants))
        .drawer.pipeline = .pipeline
        .drawer.entry    = slot.entry.index
        discard graph.addDraw("infinite grid", ref .drawer)
    }

    mtd impl release(device: IDevice)
    {
        if .pipeline.isValid()
        {
            device.destroyPipeline(.pipeline)
            .pipeline = {}
        }

        for ref slot in .slots where slot.buffer.isValid()
        {
            device.destroyDescriptor(slot.entry)
            device.destroyBuffer(slot.buffer)
            deref slot = {}
        }
    }
}
