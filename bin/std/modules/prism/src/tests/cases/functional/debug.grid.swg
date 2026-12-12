#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Settings that would draw nothing sensible are brought back to a usable grid.
#test
{
    var settings: DebugDraw.GridSettings
    settings.cellSize   = 0
    settings.majorEvery = 0
    let valid = settings.sanitized()
    Swag.require(valid.cellSize > 0)
    Swag.require(valid.majorEvery == 2)

    settings.cellSize   = -0.5
    settings.majorEvery = 5
    Swag.require(settings.sanitized().cellSize == 0.5)
    Swag.require(settings.sanitized().majorEvery == 5)
}

// Returns what the camera of the grid tests sees, 800 by 600 pixels.
func gridContext(height: f32)->OverlayContext
{
    var camera: OrbitCamera
    camera.pitch    = Angle.fromDegrees(30)
    camera.distance = height * 2
    camera.sceneRadius = height * 2
    var result: OverlayContext
    result.viewProjection        = camera.viewMatrix().multiplied(camera.projectionMatrix(800.0 / 600.0))
    result.inverseViewProjection = result.viewProjection.inverted()
    result.eye                   = camera.position()
    result.nearPlane             = camera.depthRange().nearPlane
    result.width                 = 800
    result.height                = 600
    result.exposure              = 1
    return result
}

// Writes the grid of `settings` seen from `context` into `frame`, and returns its line count.
func gridLines(settings: DebugDraw.GridSettings, context: *const OverlayContext, frame: *DebugDraw.Frame)->u64
{
    frame.reset({})
    var writer = frame.writer()
    DebugDraw.writeGrid(ref writer, settings, context)
    return frame.recordCount()
}

// Returns the nearest non-axis grid line to the world origin.
func nearestGridLine(frame: *const DebugDraw.Frame)->f32
{
    var result = 1e30_f32
    for i in frame.blockCount()
    {
        let block = frame.block(i)
        for j in block.used
        {
            let record = block.records[j]
            if record.a.x == record.b.x
            {
                let offset = Math.abs(record.a.x)
                if offset > 1e-4
                {
                    result = Math.min(result, offset)
                }
            }

            if record.a.z == record.b.z
            {
                let offset = Math.abs(record.a.z)
                if offset > 1e-4
                {
                    result = Math.min(result, offset)
                }
            }
        }
    }

    return result
}

// The grid writes lines on its plane, the finer levels fading out nearer than the coarser ones,
// a hidden grid writes nothing, and a higher camera reaches farther.
#test
{
    var settings: DebugDraw.GridSettings
    settings.visible = true
    settings.height  = -1
    var frame: DebugDraw.Frame
    let near  = gridContext(5)
    let count = gridLines(settings, ref near, ref frame)
    Swag.require(count > 100 and count < 20000 and frame.droppedCount() == 0)

    var fades: Array!{f32}
    for i in frame.blockCount()
    {
        let block = frame.block(i)
        Swag.require(block.kind == .Line and block.style.depth == .Test and block.style.fadeDistance > 0)
        for j in block.used
        {
            let record = block.records[j]
            Swag.require(record.a.y == -1 and record.b.y == -1)
        }

        fades.addOnce(block.style.fadeDistance)
    }

    // The minor lines crowd and fade out first; the coarser levels and the axes reach the fade of
    // the whole grid, sixty heights away.
    Swag.require(fades.count >= 2)
    for fade in fades
    {
        Swag.require(fade <= (near.eye.y + 1) * DebugDraw.GridFadeHeights + 1e-3)
    }

    var grid: DebugDraw.Grid
    grid.set(settings)
    Swag.require(grid.get().height == -1)
    settings.visible = false
    grid.set(settings)
    frame.reset({})
    var writer = frame.writer()
    let emitter: DebugDraw.IEmitter = ref grid
    emitter.emit(ref near, ref writer)
    Swag.require(frame.recordCount() == 0)

    settings.visible = true
    let high = gridContext(200)
    var farFrame: DebugDraw.Frame
    discard gridLines(settings, ref high, ref farFrame)
    var reach, farReach: f32
    discard gridLines(settings, ref near, ref frame)
    Swag.require(nearestGridLine(ref farFrame) > nearestGridLine(ref frame))
    for i in frame.blockCount()
    {
        reach = Math.max(reach, frame.block(i).style.fadeDistance)
    }

    for i in farFrame.blockCount()
    {
        farReach = Math.max(farReach, farFrame.block(i).style.fadeDistance)
    }

    Swag.require(farReach > reach)
}
