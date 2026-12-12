#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

const DebugSize = 64_u32

// Returns the pixel where `point` shows from `camera` in a square image of side DebugSize.
func pixelOf(camera: OrbitCamera, point: Vector3)->(s32, s32)
{
    let viewProjection = camera.viewMatrix().multiplied(camera.projectionMatrix(1))
    let ndc = viewProjection.transformPoint(point)
    return (cast(s32, (ndc.x + 1) * 0.5 * DebugSize), cast(s32, (1 - ndc.y) * 0.5 * DebugSize))
}

// A scene of one triangle out of view, so that the overlay alone covers the image.
func outOfView()->Scene
{
    var result:    #returntype
    let corners:   [3] Vector3 = [{40, 40, 40}, {41, 40, 40}, {40, 41, 40}]
    var primitive: Primitive
    primitive.positions.add(corners)
    let indices: [3] u32 = [0, 1, 2]
    primitive.indices.add(indices)
    var mesh: Mesh
    mesh.primitives.add(#move primitive)
    result.meshes.add(#move mesh)
    result.nodes.add(Node{mesh: 0})
    result.roots.add(0)
    return result
}

// A red unlit box above the grid plane, wide enough to cover the view ray at the origin.
func gridOcclusionScene()->Scene
{
    var result: #returntype
    var primitive: Primitive
    for corner in 8
    {
        primitive.positions.add({(corner & 1) ? 4 : -4,
                                 (corner & 2) ? 1.5 : 1,
                                 (corner & 4) ? 4 : -4})
    }

    let faces: [36] u32 = [0, 2, 3, 0, 3, 1, 4, 5, 7, 4, 7, 6, 0, 1, 5, 0, 5, 4,
                           2, 6, 7, 2, 7, 3, 0, 4, 6, 0, 6, 2, 1, 3, 7, 1, 7, 5]
    primitive.indices.add(faces)
    primitive.material = 0
    var mesh: Mesh
    mesh.primitives.add(#move primitive)
    result.meshes.add(#move mesh)
    result.materials.add(Material{baseColor: {1, 0, 0, 1}, unlit: true})
    result.nodes.add(Node{mesh: 0})
    result.roots.add(0)
    return result
}

// The grid's analytic plane intersection reaches the ground at both sides of the view, and its
// depth writes keep a nearer scene surface in front of it.
#[Swag.TestTag("integration.renderer.vulkan.grid")]
#test
{
    let device = expect VulkanDevice.open({validation: false})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device

    var scene    = gridOcclusionScene()
    var renderer = expect Renderer.create(gpu)
    renderer.settings.toneMapper = .Clamp
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: DebugSize, height: DebugSize})
    defer gpu.destroyTarget(target)

    var camera: OrbitCamera
    camera.pitch       = Angle.fromDegrees(30)
    camera.distance    = 16
    camera.sceneRadius = 20

    let grid = Memory.new!{DebugDraw.Grid}()
    let drawn: IRenderOverlay = grid
    defer
    {
        drawn.release(gpu)
        Memory.delete(grid)
    }

    var settings: DebugDraw.GridSettings
    settings.visible  = true
    settings.cellSize = 0.25
    settings.axisXColor = {0, 1, 0, 1}
    settings.axisZColor = {0, 0, 1, 1}
    grid.set(settings)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let beforeGrid = expect gpu.readTarget(target)
    let overlays: [1] IRenderOverlay = [drawn]
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    let image = expect gpu.readTarget(target)

    let (centerX, centerY) = pixelOf(camera, {0, 0, 0})
    let before = beforeGrid.pixelColor(centerX, centerY)
    let after  = image.pixelColor(centerX, centerY)
    Swag.require(Math.abs(cast(s32, before.r) - after.r) <= 1 and
                 Math.abs(cast(s32, before.g) - after.g) <= 1 and
                 Math.abs(cast(s32, before.b) - after.b) <= 1,
                 "the grid draws through the nearer triangle")

    for x in [-6.0_f32, 6.0_f32]
    {
        let (pixelX, pixelY) = pixelOf(camera, {x, 0, 0})
        Swag.require(pixelX >= 0 and pixelX < cast(s32, DebugSize) and pixelY >= 0 and pixelY < cast(s32, DebugSize),
                     "the test axis point must be inside the camera frustum")
        let axis = image.pixelColor(pixelX, pixelY)
        Swag.require(axis.g > 20 and axis.r < 15 and axis.b < 15,
                     "the infinite grid axis is clipped before reaching the visible ground")
    }

    var labels: DebugDraw.Overlay
    let labelOverlay: IRenderOverlay = ref labels
    defer labelOverlay.release(gpu)
    let (labelX, labelY) = pixelOf(camera, {-6, 0, 0})
    let labelFrame = labels.begin()
    var labelWriter = labelFrame.writer()
    labelWriter.screenText(cast(f32, labelX - 1), cast(f32, labelY - 1), "I", {background: {0.25, 0, 0.5, 1}})
    labels.publish()

    let labeled: [2] IRenderOverlay = [labelOverlay, drawn]
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, labeled)
    let withLabel = expect gpu.readTarget(target)
    let box = withLabel.pixelColor(labelX, labelY)
    Swag.require(Math.abs(cast(s32, box.r) - 64) <= 1 and box.g == 0 and Math.abs(cast(s32, box.b) - 128) <= 1,
                 "the screen label background is not composed over the grid in display color")

    // At this zoom, the ground point is still inside the camera frustum but beyond its finite
    // far plane. The infinite grid must remain visible there, while scene geometry stays depth
    // tested as above.
    camera.distance    = 200
    camera.sceneRadius = 1
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    let zoomedOut = expect gpu.readTarget(target)
    let (farX, farY) = pixelOf(camera, {50, 0, 0})
    Swag.require(farX >= 0 and farX < cast(s32, DebugSize) and farY >= 0 and farY < cast(s32, DebugSize),
                 "the far-plane test point must be inside the camera frustum")
    var farAxis = Pixel.Color{}
    for offsetY in 5
    {
        for offsetX in 5
        {
            let x = Math.clamp(farX + cast(s32, offsetX) - 2, 0, cast(s32, DebugSize) - 1)
            let y = Math.clamp(farY + cast(s32, offsetY) - 2, 0, cast(s32, DebugSize) - 1)
            let pixel = zoomedOut.pixelColor(x, y)
            if pixel.g > farAxis.g
            {
                farAxis = pixel
            }
        }
    }
    Swag.require(farAxis.g > 20 and farAxis.r < 15 and farAxis.b < 15,
                 "the infinite grid is clipped by the finite far plane")
}

// The debug overlay draws a solid shape from the shape buffer and a line from its records over
// the scene, through the buffer table and push constants of the device, on black elsewhere.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    var scene    = outOfView()
    var renderer = expect Renderer.create(gpu)
    renderer.settings.screenSpace.enabled = false
    renderer.settings.toneMapper = .Clamp
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: DebugSize, height: DebugSize})
    defer gpu.destroyTarget(target)

    var camera: OrbitCamera
    camera.distance    = 8
    camera.sceneRadius = 10

    let overlay = Memory.new!{DebugDraw.Overlay}()
    let drawn: IRenderOverlay = overlay
    defer
    {
        drawn.release(gpu)
        Memory.delete(overlay)
    }

    let frame  = overlay.begin()
    var writer = frame.writer()
    writer.shape(DebugDraw.Shape.Box, Matrix4x4.createScale({0.5, 0.5, 0.5}), {1, 0, 0, 1}, .Solid)
    writer.line({-3, 2, 0}, {3, 2, 0}, {0, 1, 0, 1}, 3)
    overlay.publish()

    let overlays: [1] IRenderOverlay = [drawn]
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    let image = expect gpu.readTarget(target)

    let (boxX, boxY) = pixelOf(camera, {0, 0, 0})
    let box = image.pixelColor(boxX, boxY)
    Swag.require(box.r > 60 and box.g < 8 and box.b < 8, "the solid box is not drawn")

    let (lineX, lineY) = pixelOf(camera, {1.5, 2, 0})
    let line = image.pixelColor(lineX, lineY)
    Swag.require(line.g > 60 and line.r < 8 and line.b < 8, "the line is not drawn")

    let corner = image.pixelColor(2, cast(s32, DebugSize) - 3)
    Swag.require(corner.r == 0 and corner.g == 0 and corner.b == 0)
}

// A batch uploads once to device memory and draws in every frame until hidden.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    var scene    = outOfView()
    var renderer = expect Renderer.create(gpu)
    renderer.settings.screenSpace.enabled = false
    renderer.settings.toneMapper = .Clamp
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: DebugSize, height: DebugSize})
    defer gpu.destroyTarget(target)

    var camera: OrbitCamera
    camera.distance    = 8
    camera.sceneRadius = 10

    let overlay = Memory.new!{DebugDraw.Overlay}()
    let drawn: IRenderOverlay = overlay
    defer
    {
        drawn.release(gpu)
        Memory.delete(overlay)
    }

    var frame: DebugDraw.Frame
    frame.reset({})
    var writer = frame.writer()
    writer.line({-3, -2, 0}, {3, -2, 0}, {0, 0, 1, 1}, 3)
    let batch = overlay.addBatch(ref frame)

    let overlays: [1] IRenderOverlay = [drawn]
    let (lineX, lineY) = pixelOf(camera, {1.5, -2, 0})
    for 2
    {
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
        let line = (expect gpu.readTarget(target)).pixelColor(lineX, lineY)
        Swag.require(line.b > 60 and line.r < 8 and line.g < 8, "the batch is not drawn")
    }

    overlay.showBatch(batch, false)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    let hidden = (expect gpu.readTarget(target)).pixelColor(lineX, lineY)
    Swag.require(hidden.b == 0, "a hidden batch is drawn")
}

// Culling keeps what reaches into the view from outside it: a sphere whose center is out of
// view, and a point whose anchor is past the left edge but whose size reaches in; the image is
// the same with culling and without.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    var scene    = outOfView()
    var renderer = expect Renderer.create(gpu)
    renderer.settings.screenSpace.enabled = false
    renderer.settings.toneMapper = .Clamp
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: DebugSize, height: DebugSize})
    defer gpu.destroyTarget(target)

    var camera: OrbitCamera
    camera.distance    = 8
    camera.sceneRadius = 10

    let overlay = Memory.new!{DebugDraw.Overlay}()
    let drawn: IRenderOverlay = overlay
    defer
    {
        drawn.release(gpu)
        Memory.delete(overlay)
    }

    // Where a point of the plane Z = 0 lands, in pixels: linear along X on a row.
    let viewProjection = camera.viewMatrix().multiplied(camera.projectionMatrix(1))
    func column(viewProjection: Matrix4x4, x: f32)->f32 => (viewProjection.transformPoint({x, -1, 0}).x + 1) * 0.5 * cast(f32, DebugSize)
    let origin = column(viewProjection, 0)
    let unit   = column(viewProjection, 1) - origin
    let left   = (-6 - origin) / unit
    Swag.require(column(viewProjection, 20) > cast(f32, DebugSize) + 4, "the sphere's center is in view")

    let frame  = overlay.begin()
    var writer = frame.writer()
    writer.sphere({20, 1.5, 0}, 19, {1, 0, 1, 1}, .Solid)
    writer.point({left, -1, 0}, {0, 1, 1, 1}, 24)
    overlay.publish()

    let overlays: [1] IRenderOverlay = [drawn]
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    let culled = expect gpu.readTarget(target)
    let (sphereX, sphereY) = pixelOf(camera, {1.5, 1.5, 0})
    let sphere = culled.pixelColor(sphereX, sphereY)
    Swag.require(sphere.r > 60 and sphere.b > 60 and sphere.g < 8, "a sphere reaching into the view is culled")
    let (_, pointY) = pixelOf(camera, {0, -1, 0})
    let point       = culled.pixelColor(2, pointY)
    Swag.require(point.g > 60 and point.b > 60 and point.r < 8, "a point reaching into the view is culled")

    overlay.setCulling(false)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    let full = expect gpu.readTarget(target)
    for y in DebugSize
    {
        for x in DebugSize
        {
            let a = culled.pixelColor(cast(s32, x), cast(s32, y))
            let b = full.pixelColor(cast(s32, x), cast(s32, y))
            Swag.require(a.r == b.r and a.g == b.g and a.b == b.b, "culling changes the image")
        }
    }
}
