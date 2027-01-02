#global #[Swag.StrictSafety]
#global private

using Core, Core.Math, Gpu.Vulkan

const Size = 96_u32

// Draws `overlay` over `world` and returns the image, after requiring a second frame to repeat it.
func overlaid(rig: *GoldenRig, world: *const Prism.RenderWorld, camera: Prism.OrbitCamera, overlay: *DebugDraw.Overlay)->Pixel.Image
{
    let overlays: [1] IRenderOverlay = [overlay]
    return expect rig.twice(world, camera, Size, Size, overlays)
}

// Records the golden `name` of `image` after requiring that the overlay changed `plain`, the same
// scene without it: the debug draw is not inert.
func record(image, plain: *Pixel.Image, least: u32, name: string)
{
    requireDifferent(deref image, deref plain, least, name)
    goldenCheck(image, Format.toString("cpu/debug/%", name))
}

// The debug overlay over the cube: lines and points, solid and wire shapes, the depth modes, text,
// the ground grid and a batch moved and hidden. Each image differs from the bare scene.
#[Swag.TestTag("golden")]
#test
{
    var rig = expect GoldenRig.open()
    defer rig.close()
    var scene = expect Prism.Scene.load(testFixturePath("cube.glb"))
    expect rig.renderer.upload(ref scene)
    settleUploadedImages(rig.renderer)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    let camera = orbit(ref scene, 35, 25, 1.7)
    var plain  = expect rig.twice(ref world, camera, Size, Size)

    let overlay = Memory.new!{DebugDraw.Overlay}()
    let drawn: IRenderOverlay = overlay
    defer
    {
        drawn.release(rig.gpu)
        Memory.delete(overlay)
    }

    // Lines, a polyline, an arrow, crosses and the four shapes of a point.
    var frame  = overlay.begin()
    var writer = frame.writer()
    writer.line({-2, -1, 1.5}, {2, -1, 1.5}, {0, 1, 0, 1}, 2)
    let zigzag: [5] Vector3 = [{-2, 1.5, -1}, {-1, 2, -1}, {0, 1.5, -1}, {1, 2, -1}, {2, 1.5, -1}]
    writer.lines(zigzag, {1, 1, 0, 1}, 1)
    writer.arrow({-2, -1, -1.8}, {1, -1, -1.8}, {0, 0.8, 1, 1}, 0.4, 2)
    writer.cross({1.8, 0, 1.8}, 0.4, {1, 0.5, 0, 1}, 2)
    writer.point({-1.8, -1.6, 1.8}, {1, 1, 1, 1}, 7, .Square)
    writer.point({-1, -1.6, 1.8}, {1, 1, 1, 1}, 7, .Disc)
    writer.point({0, -1.6, 1.8}, {1, 1, 1, 1}, 7, .Ring)
    writer.point({1, -1.6, 1.8}, {1, 1, 1, 1}, 7, .Diamond)
    overlay.publish()
    var lines = overlaid(ref rig, ref world, camera, overlay)
    record(ref lines, ref plain, 100, "lines")

    // Wire, solid and both-mode shapes, and axes.
    frame  = overlay.begin()
    writer = frame.writer()
    writer.sphere({-1.8, 1.8, 0}, 0.6, {1, 0.2, 0.2, 1}, .Solid)
    writer.cylinder({1.8, -0.5, -1.8}, {1.8, 1.5, -1.8}, 0.4, {0.2, 1, 0.2, 1}, .Both, 1)
    writer.cone({0, -1.8, 1.8}, {0, -0.6, 1.8}, 0.5, {0.3, 0.3, 1, 1}, .Solid)
    writer.capsule({-1.8, -1.8, -1.8}, {-1.8, -0.6, -1.8}, 0.3, {1, 0.8, 0.2, 1}, .Wire, 1)
    writer.disc({0, 2.2, 0}, {0, 1, 0}, 0.8, {0.8, 0.2, 0.9, 1}, .Both, 1)
    writer.box(Bounds{min: {-1.2, -1.2, -1.2}, max: {1.2, 1.2, 1.2}}, {1, 1, 1, 1}, .Wire, 1)
    writer.axes(Matrix4x4.createTranslation({1.6, -1.6, 1.6}), 0.6, 2)
    overlay.publish()
    var shapes = overlaid(ref rig, ref world, camera, overlay)
    record(ref shapes, ref plain, 150, "shapes")

    // A bar crossing the cube tested against its depth, seen through it, and over it.
    var depths: Array!{Pixel.Image}
    for mode in [DebugDraw.DepthMode.Test, .Xray, .Front]
    {
        frame  = overlay.begin()
        writer = frame.writer()
        writer.line({0, 0, -2}, {0, 0, 2}, {1, 0.3, 0.8, 1}, 5, {depth: mode})
        overlay.publish()
        depths.add(overlaid(ref rig, ref world, camera, overlay))
    }

    requireDifferent(depths[0], depths[1], 5, "xray shows the hidden part of the line")
    requireDifferent(depths[1], depths[2], 5, "front draws the line at full strength")
    requireDifferent(depths[0], depths[2], 10, "front draws over the cube")
    record(ref depths[0], ref plain, 10, "depth-test")
    record(ref depths[1], ref plain, 10, "depth-xray")
    record(ref depths[2], ref plain, 10, "depth-front")

    // World text that faces the view, in each alignment, and text placed in pixels.
    frame  = overlay.begin()
    writer = frame.writer()
    writer.text({1.6, 1.6, 0}, "TOP", {size: 12, color: {1, 1, 0, 1}, background: {0, 0, 0, 0.8}, align: .Center, vertical: .Bottom})
    writer.text({1.8, -0.5, 1.8}, "RIGHT\nEDGE", {size: 10, align: .Right, vertical: .Middle, face: .Bold})
    writer.text({-1.8, 1.6, 0}, "Ital", {size: 12, color: {0.4, 1, 0.4, 1}, face: .Italic})
    writer.screenText(3, 3, "SCREEN", {size: 9, color: {1, 0.5, 0.2, 1}, background: {0.1, 0.1, 0.4, 1}})
    writer.screenText(3, 80, "0123456789", {size: 10})
    overlay.publish()
    var text = overlaid(ref rig, ref world, camera, overlay)
    record(ref text, ref plain, 200, "text")

    // A batch uploaded once, moved, then hidden: hidden, the frame is the bare scene again.
    var batchFrame: DebugDraw.Frame
    batchFrame.reset({})
    var batchWriter = batchFrame.writer()
    batchWriter.box(Bounds{min: {-0.3, -0.3, -0.3}, max: {0.3, 0.3, 0.3}}, {1, 0.4, 0.1, 1}, .Solid)
    batchWriter.line({-0.6, 0, 0}, {0.6, 0, 0}, {1, 1, 1, 1}, 2)
    overlay.clear()
    let batch = overlay.addBatch(ref batchFrame)
    overlay.placeBatch(batch, Matrix4x4.createTranslation({0, 2.2, 0}))
    var placed = overlaid(ref rig, ref world, camera, overlay)
    record(ref placed, ref plain, 30, "batch")
    overlay.placeBatch(batch, Matrix4x4.createTranslation({1.7, 1.7, 1.7}))
    let moved = overlaid(ref rig, ref world, camera, overlay)
    requireDifferent(placed, moved, 30, "the batch moves")
    overlay.showBatch(batch, false)
    let hidden = overlaid(ref rig, ref world, camera, overlay)
    Swag.require(countDifferent(hidden, plain) == 0, "a hidden batch is drawn")

    // The edges of the cube alone: without its surfaces, those at the back show too.
    let primitive = ref scene.meshes[0].primitives[0]
    let edges     = overlay.registerShape(primitive.positions.toSlice(), primitive.indices.toSlice())
    let lit       = rig.renderer.settings
    frame  = overlay.begin()
    writer = frame.writer()
    writer.shape(edges, Matrix4x4.createIdentity(), {0.85, 0.85, 0.85, 1}, .Wire, 1)
    overlay.publish()
    let over = overlaid(ref rig, ref world, camera, overlay)
    rig.renderer.settings = lit.inMode(.Overlays)
    var empty = expect rig.twice(ref world, camera, Size, Size)
    var alone = overlaid(ref rig, ref world, camera, overlay)
    rig.renderer.settings = lit
    requireDifferent(over, alone, 100, "the surfaces are hidden")
    record(ref alone, ref empty, 100, "wireframe-only")

    // The infinite grid under the cube, with its axes and major lines.
    let grid = Memory.new!{DebugDraw.Grid}()
    let gridDrawn: IRenderOverlay = grid
    defer
    {
        gridDrawn.release(rig.gpu)
        Memory.delete(grid)
    }

    var settings: DebugDraw.GridSettings
    settings.visible    = true
    settings.cellSize   = 0.5
    settings.majorEvery = 4
    settings.height     = -1.2
    grid.set(settings)
    let gridOverlays: [1] IRenderOverlay = [gridDrawn]
    var gridImage = expect rig.twice(ref world, camera, Size, Size, gridOverlays)
    record(ref gridImage, ref plain, 300, "grid")
}
