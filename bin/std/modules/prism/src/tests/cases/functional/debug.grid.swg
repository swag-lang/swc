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

// Settings are sanitized, can be changed through the shared handle, and implement the render
// overlay contract used by the viewer's fullscreen ray-plane grid.
#test
{
    var settings: DebugDraw.GridSettings
    settings.visible = true
    settings.height  = -1
    var grid: DebugDraw.Grid
    grid.set(settings)
    Swag.require(grid.get().height == -1)
    Swag.require(grid.get().visible)
}
