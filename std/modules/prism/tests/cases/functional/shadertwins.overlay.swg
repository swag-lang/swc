#global private

using Core, Core.Math

// Draws every kind of record of the debug overlay, and the grid, over a cube.
func drawOverlay(language: ShaderLanguage, image, bare: *Pixel.Image)
{
    const Size = 96_u32
    var rig = expect GoldenRig.open(language: language)
    defer rig.close()
    var scene = expect Prism.Scene.load(testFixturePath("cube.glb"))
    expect rig.renderer.upload(ref scene)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    let camera = orbit(ref scene, 35, 25, 1.7)
    deref bare = expect rig.frame(ref world, camera, Size, Size)

    let overlay                = Memory.new!{DebugDraw.Overlay}()
    let grid                   = Memory.new!{DebugDraw.Grid}()
    let drawn:  IRenderOverlay = overlay
    let ground: IRenderOverlay = grid
    defer
    {
        drawn.release(rig.gpu)
        ground.release(rig.gpu)
        Memory.delete(overlay)
        Memory.delete(grid)
    }

    grid.set({visible: true, cellSize: 0.5, majorEvery: 4, height: -1.2})
    let frame  = overlay.begin()
    var writer = frame.writer()
    writer.line({0, 0, -2}, {0, 0, 2}, {1, 0.3, 0.8, 1}, 5, {depth: .Xray})
    writer.arrow({-2, -1, -1.8}, {1, -1, -1.8}, {0, 0.8, 1, 1}, 0.4, 2)
    writer.point({-1.8, -1.6, 1.8}, {1, 1, 1, 1}, 7, .Square)
    writer.point({-1, -1.6, 1.8}, {1, 1, 1, 1}, 7, .Disc)
    writer.point({0, -1.6, 1.8}, {1, 1, 1, 1}, 7, .Ring)
    writer.point({1, -1.6, 1.8}, {1, 1, 1, 1}, 7, .Diamond)
    writer.sphere({-1.8, 1.8, 0}, 0.6, {1, 0.2, 0.2, 1}, .Solid)
    writer.cylinder({1.8, -0.5, -1.8}, {1.8, 1.5, -1.8}, 0.4, {0.2, 1, 0.2, 1}, .Both, 1)
    writer.text({1.6, 1.6, 0}, "TOP", {size: 12, color: {1, 1, 0, 1}, background: {0, 0, 0, 0.8}, align: .Center, vertical: .Bottom})
    writer.screenText(3, 3, "SCREEN", {size: 9, color: {1, 0.5, 0.2, 1}, background: {0.1, 0.1, 0.4, 1}})
    overlay.publish()
    let overlays: [2] IRenderOverlay = [ground, drawn]
    deref image = expect rig.frame(ref world, camera, Size, Size, overlays)
}

// The debug overlay and the grid are the same in the two languages, up to one level but for a few pixels.
#test
{
    var glsl, swag, bare, swagBare: Pixel.Image
    drawOverlay(.Glsl, ref glsl, ref bare)
    drawOverlay(.Swag, ref swag, ref swagBare)
    requireDifferent(swag, swagBare, 800, "the overlay draws")
    Swag.require(largestDifference(bare, swagBare) <= 1, "the scene differs")

    // The edge of a mark falls on the last bits of its corners.
    Swag.require(largestDifference(glsl, swag) <= 6 and countDifferent(glsl, swag, 1) <= 16, "the overlay differs")
}
