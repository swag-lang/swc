#global public
#global namespace DebugDraw

using Core, Core.Math

private const GridVertexShader   = #include("shaders/grid.vert")
private const GridFragmentShader = #include("shaders/grid.frag")

/*
How the reference grid of a viewer looks.

The grid lies on the infinite horizontal plane at `height`. Each screen pixel ray is intersected
with the plane, so the grid has no finite line count or world-space reach. Minor lines follow
`cellSize`, `majorEvery` selects major intervals, and the two world axes have their own colors.
The shader chooses a coarser level as lines crowd together and fades at the horizon. Scene depth
clips the grid behind nearer objects.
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

// Per-frame data consumed by the fullscreen grid shader, in std140 field order.
private struct GridUniforms
{
    inverseViewProjection: Matrix4x4
    viewProjection:        Matrix4x4
    camera:                Vector4
    grid:                  Vector4
    viewport:              Vector4
    minorColor:            Vector4
    majorColor:            Vector4
    axisXColor:            Vector4
    axisZColor:            Vector4
}

// Records the grid's fullscreen triangle into the scene pass.
private struct GridRecorder
{
    pipeline: PipelineHandle
    uniforms: GridUniforms
}

internal impl IOverlayRecorder for GridRecorder
{
    mtd impl record(commands: *CommandList)
    {
        commands.setPipeline(.pipeline)
        commands.setUniforms(0, .uniforms)
        commands.draw(3)
    }
}

/*
Draws the infinite reference grid of [[Prism.DebugDraw.GridSettings]] as a fullscreen shader pass,
tested against the scene depth. No line geometry is generated or uploaded. The owner changes the
settings with `set` from any thread; a hidden grid declares no pass.
*/
#[Swag.NoCopy]
struct Grid
{
    mutex:    Swag.Mutex
    settings: GridSettings
    pipeline: PipelineHandle
    uniforms: GridUniforms
    drawer:   GridRecorder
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
            .pipeline = try device.createPipeline({shaders: {cast(string, GridVertexShader), cast(string, GridFragmentShader)},
                                                   cullMode: .None,
                                                   depthTest: true,
                                                   depthWrite: false,
                                                   depthCompare: .LessEqual,
                                                   blend: .Alpha,
                                                   uniformBlocks: ["Grid"],
                                                   pushConstantBytes: 0})
        }

        let valid = settings.sanitized()
        .uniforms.inverseViewProjection = context.inverseViewProjection
        .uniforms.viewProjection        = context.viewProjection
        .uniforms.camera                = {context.eye.x, context.eye.y, context.eye.z, valid.height}
        .uniforms.grid                  = {valid.cellSize, cast(f32, valid.majorEvery), context.exposure, cast(f32, context.width)}
        .uniforms.viewport               = {cast(f32, context.width), cast(f32, context.height), 1 / Math.max(context.exposure, 1e-6), 0}
        .uniforms.minorColor             = valid.minorColor
        .uniforms.majorColor             = valid.majorColor
        .uniforms.axisXColor             = valid.axisXColor
        .uniforms.axisZColor             = valid.axisZColor
        .drawer.pipeline                = .pipeline
        .drawer.uniforms                = .uniforms
        discard graph.addDraw("infinite grid", ref .drawer)
    }

    mtd impl release(device: IDevice)
    {
        if .pipeline.isValid()
        {
            device.destroyPipeline(.pipeline)
            .pipeline = {}
        }
    }

}
