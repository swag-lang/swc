#global public
#global namespace DebugDraw

using Core, Core.Math

/*
How the reference grid of a viewer looks.

The grid lies on the horizontal plane at `height` and reaches the horizon. Minor lines are
`cellSize` apart, and every `majorEvery` cells a major line is drawn. Lines fade out where they
would crowd closer than a few pixels apart, so the coarser lines carry on alone into the distance
and at a wide zoom. The line along X, where Z is zero, and the line along Z, where X is zero, are
drawn in their axis colors.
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

// Constants of the grid shaders, in std140 layout.
#[Swag.NoDoc]
struct GridUniforms
{
    viewProjection:        Matrix4x4
    inverseViewProjection: Matrix4x4
    eye:                   Vector4     // Camera position, fade distance in W.
    plane:                 Vector4     // Height, cell size, cells per major cell, exposure.
    minorColor:            Vector4
    majorColor:            Vector4
    axisXColor:            Vector4
    axisZColor:            Vector4
}

/*
Draws the reference grid of [[Prism.DebugDraw.GridSettings]] as an overlay of a frame.

One triangle covers the target. Its fragments find the ground plane behind them, blend over the
scene with premultiplied alpha, and write no depth. The owner changes the settings with `set`
from any thread while a view draws the overlay on its own; a hidden grid records nothing.
*/
#[Swag.NoCopy]
struct GridOverlay
{
    mutex:    Swag.Mutex
    settings: GridSettings
    pipeline: PipelineHandle
}

impl GridOverlay
{
    private const VertexShader   = #include("shaders/grid.vert")
    private const FragmentShader = #include("shaders/grid.frag")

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

impl IRenderOverlay for GridOverlay
{
    mtd impl prepare(device: IDevice) fail
    {
        if .pipeline.isValid()
        {
            return
        }

        let blocks: [1] string = ["Grid"]
        let desc = PipelineDesc{shaders: {cast(string, VertexShader), cast(string, FragmentShader)},
                                uniformBlocks: blocks,
                                cullMode: .None,
                                depthWrite: false,
                                blend: .Alpha}
        .pipeline = try device.createPipeline(desc)
    }

    mtd impl record(context: *const OverlayContext, commands: *CommandList)
    {
        let settings = .get()
        if not settings.visible or not .pipeline.isValid()
        {
            return
        }

        // The grid colors are meant as they are seen, so they skip the exposure of the scene.
        commands.setPipeline(.pipeline)
        commands.setUniforms(0, gridUniforms(settings, context.viewProjection, context.eye))
        commands.draw(3)
    }

    mtd impl release(device: IDevice)
    {
        device.destroyPipeline(.pipeline)
        .pipeline = {}
    }
}

// Distance at which the grid has faded out, in heights of the camera above the plane.
const GridFadeHeights: f32 = 60

// Fills the grid constants for one frame.
//
// `exposure` is the scale the scene color is pre-exposed by; the grid divides it out so its
// colors reach the display as given.
func gridUniforms(settings: GridSettings, viewProjection: Matrix4x4, eye: Vector3, exposure: f32 = 1)->GridUniforms
{
    let valid  = settings.sanitized()
    let major  = valid.cellSize * cast(f32, valid.majorEvery)
    let height = Math.abs(eye.y - valid.height)
    let fade   = Math.max(height * GridFadeHeights, major * 4)

    var result: #returntype
    result.viewProjection        = viewProjection
    result.inverseViewProjection = viewProjection.inverted()
    result.eye                   = {eye.x, eye.y, eye.z, fade}
    result.plane                 = {valid.height, valid.cellSize, cast(f32, valid.majorEvery), exposure}
    result.minorColor            = valid.minorColor
    result.majorColor            = valid.majorColor
    result.axisXColor            = valid.axisXColor
    result.axisZColor            = valid.axisZColor
    return result
}
