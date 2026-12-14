#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

const DebugSize = 64_u32

// The modes and log panels use the display inset even when the scene renders smaller.
#[Swag.TestTag("integration.renderer.vulkan.hud")]
#test
{
    const sizes: [?] {width, height: u32, scale, density: f32} = [
        {640, 180, 1, 1}, {344, 148, 0.5, 1}, {568, 156, 0.85, 1.5}, {480, 212, 0.67, 2}]

    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var renderer     = expect Renderer.create(gpu)
    renderer.settings.screenSpace.enabled = false
    renderer.settings.toneMapper = .Clamp
    var scene = outOfView()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera

    var hud:     DebugDraw.Hud
    var overlay: DebugDraw.Overlay
    let drawn:   IRenderOverlay = ref overlay
    defer drawn.release(gpu)
    overlay.addEmitter(ref hud)
    hud.set(.TopLeft, "lighting", "Neutral lighting", DebugDraw.Hud.Forever)
    let runs: [2] DebugDraw.HudRun = [{String.from("Using ")}, {String.from("fallback"), .Bold}]
    hud.post(.BottomRight, DebugDraw.HudMessage{category: "Material", runs: runs, icon: .Warning}, DebugDraw.Hud.Forever)
    let overlays: [1] IRenderOverlay = [drawn]
    let style = DebugDraw.HudStyle{ink: {1, 0, 0, 1}, veil: {1, 1, 1, 1}}
    for dimensions in sizes
    {
        let scaledStyle = style.scaled(dimensions.density)
        hud.setStyle(scaledStyle)
        renderer.settings.resolution.maxScale = dimensions.scale
        let target = expect gpu.createTarget({width: dimensions.width, height: dimensions.height})
        defer gpu.destroyTarget(target)

        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        let before = expect gpu.readTarget(target)
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
        let image  = expect gpu.readTarget(target)
        let inset  = cast(s32, scaledStyle.margin)
        let right  = image.width - inset - 1
        let bottom = image.height - inset - 1
        var reachesLeft, reachesTop, reachesRight, reachesBottom, hasText, hasIcon: bool
        for y in image.height
        {
            for x in image.width
            {
                let (px, py) = (cast(s32, x), cast(s32, y))
                let color    = image.pixelColor(px, py)
                if color.argb == before.pixelColor(px, py).argb
                {
                    continue
                }

                Swag.require(px >= inset and py >= inset and px <= right and py <= bottom)
                reachesLeft   = reachesLeft or px == inset
                reachesTop    = reachesTop or py == inset
                reachesRight  = reachesRight or px == right
                reachesBottom = reachesBottom or py == bottom
                hasText       = hasText or cast(s32, color.r) - color.g > 48
                hasIcon       = hasIcon or cast(s32, color.r) - color.g > 25 and cast(s32, color.g) - color.b > 30
            }
        }

        Swag.require(reachesLeft and reachesTop and reachesRight and reachesBottom and hasText and hasIcon,
                     Format.toString("HUD at % x % with render scale %", dimensions.width, dimensions.height, dimensions.scale))
    }
}

// Returns the pixel where `point` shows from `camera` in a square image of side DebugSize.
func pixelOf(camera: OrbitCamera, point: Vector3)->(s32, s32)
{
    let viewProjection = camera.viewMatrix().multiplied(camera.projectionMatrix(1))
    let ndc = viewProjection.transformPoint(point)
    return (cast(s32, (ndc.x + 1) * 0.5 * DebugSize), cast(s32, (1 - ndc.y) * 0.5 * DebugSize))
}

// Finds the green axis near a projected point, allowing for subpixel coverage.
func hasGridAxis(image: Pixel.Image, x, y: s32)->bool
{
    for row in 3
    {
        for column in 3
        {
            let px    = Math.clamp(x + cast(s32, column) - 1, 0, image.width - 1)
            let py    = Math.clamp(y + cast(s32, row) - 1, 0, image.height - 1)
            let pixel = image.pixelColor(px, py)
            if cast(s32, pixel.g) - Math.max(pixel.r, pixel.b) > 20
            {
                return true
            }
        }
    }

    return false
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
    var result:    #returntype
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
    let device = expect VulkanDevice.open({validation: false, shaderFallbacks: false})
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
    settings.visible    = true
    settings.cellSize   = 0.25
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
        Swag.require(pixelX >= 0 and
                     pixelX < cast(s32, DebugSize) and
                     pixelY >= 0 and
                     pixelY < cast(s32, DebugSize),
                     "the test axis point must be inside the camera frustum")
        Swag.require(hasGridAxis(image, pixelX, pixelY),
                     "the infinite grid axis is clipped before reaching the visible ground")
    }

    var labels:       DebugDraw.Overlay
    let labelOverlay: IRenderOverlay = ref labels
    defer labelOverlay.release(gpu)
    let (labelX, labelY) = pixelOf(camera, {-6, 0, 0})
    let labelFrame       = labels.begin()
    var labelWriter      = labelFrame.writer()
    labelWriter.screenText(cast(f32, labelX - 1), cast(f32, labelY - 1), "I", {background: {0.25, 0, 0.5, 1}})
    labels.publish()

    let labeled: [2] IRenderOverlay = [labelOverlay, drawn]
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, labeled)
    let withLabel = expect gpu.readTarget(target)
    let box       = withLabel.pixelColor(labelX, labelY)
    Swag.require(Math.abs(cast(s32, box.r) - 64) <= 1 and box.g == 0 and Math.abs(cast(s32, box.b) - 128) <= 1,
                 "the screen label background is not composed over the grid in display color")

    // At this zoom, both points project into the viewport. One is nearer than
    // the scene's near plane and the other is beyond its far plane.
    camera.distance    = 200
    camera.sceneRadius = 1
    camera.yaw         = Angle.fromDegrees(90)
    for pitch in [-30.0_f32, 30.0_f32]
    {
        camera.pitch = Angle.fromDegrees(pitch)
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
        let zoomedOut = expect gpu.readTarget(target)
        for point in [-50.0_f32, 50.0_f32]
        {
            let (x, y) = pixelOf(camera, {point, 0, 0})
            Swag.require(x >= 0 and x < cast(s32, DebugSize) and y >= 0 and y < cast(s32, DebugSize),
                         "the test point must project into the viewport")
            Swag.require(hasGridAxis(zoomedOut, x, y), "the infinite grid is clipped by a scene depth plane")
        }
    }
}

// A small dolly across the old six-pixel threshold keeps the grid density continuous.
#[Swag.TestTag("integration.renderer.vulkan.grid")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var scene        = outOfView()
    var renderer     = expect Renderer.create(gpu)
    renderer.settings.screenSpace.enabled = false
    renderer.settings.toneMapper = .Clamp
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: DebugSize, height: DebugSize})
    defer gpu.destroyTarget(target)

    var grid:    DebugDraw.Grid
    let overlay: IRenderOverlay = ref grid
    defer overlay.release(gpu)
    grid.set({visible: true, majorEvery: 10, axisXColor: {}, axisZColor: {}})
    let overlays: [1] IRenderOverlay = [overlay]

    // At near-vertical pitch a unit cell spans six pixels at this camera distance.
    var camera   = OrbitCamera{pitch: Angle.fromDegrees(89), sceneRadius: 20}
    let boundary = cast(f32, DebugSize) / (12 * Math.tan(camera.verticalFov.radians * 0.5))
    camera.distance = boundary * 0.98
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    let closer = expect gpu.readTarget(target)
    camera.distance = boundary * 1.02
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    let farther = expect gpu.readTarget(target)

    // Count visible grid pixels in the middle, away from the least uniform perspective.
    var nearMarks, farMarks: u32
    for row in 32
    {
        for column in 32
        {
            let x = cast(s32, column) + 16
            let y = cast(s32, row) + 16
            nearMarks += closer.pixelColor(x, y).r >= 20 ? 1 : 0
            farMarks  += farther.pixelColor(x, y).r >= 20 ? 1 : 0
        }
    }

    Swag.require(nearMarks > 50 and farMarks > 50, "the grid disappears across the zoom transition")
    let delta = Math.abs(cast(s32, nearMarks) - cast(s32, farMarks))
    Swag.require(delta < 100, "minor grid lines change abruptly during a small dolly")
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

    // This segment stays horizontal on screen while its depth changes by a factor of eight.
    writer.line({-2, -2, 0}, {0.25, -0.25, 7}, {0, 0, 1, 1}, 3)
    overlay.publish()

    // The pipelines state the scene color they draw into, so that none is specialized when drawn.
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let misses = device.stats().variantMisses
    let overlays: [1] IRenderOverlay = [drawn]
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    Swag.require(device.stats().variantMisses == misses, "a debug pipeline is specialized at its first draw")
    let image = expect gpu.readTarget(target)

    let (boxX, boxY) = pixelOf(camera, {0, 0, 0})
    let box = image.pixelColor(boxX, boxY)
    Swag.require(box.r > 60 and box.g < 8 and box.b < 8, "the solid box is not drawn")

    let (lineX, lineY) = pixelOf(camera, {1.5, 2, 0})
    let line = image.pixelColor(lineX, lineY)
    Swag.require(line.g > 60 and line.r < 8 and line.b < 8, "the line is not drawn")

    let (centerX, centerY) = pixelOf(camera, {0, -2, 0})
    Swag.require(image.pixelColor(centerX, centerY).b > 180, "the line loses coverage as its depth changes")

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

// A batch placed by a transform draws where it moved, its records untouched, and the culling
// tests the moved bounds: blocks written out of view draw once moved into it, and the
// shapes of the batch move with its lines.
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

    // Enough blocks for the overlay to cull them on the GPU, all far below the view.
    var frame: DebugDraw.Frame
    frame.reset({})
    var writer = frame.writer()
    for 8 * DebugDraw.BlockRecords
    {
        writer.line({-3, -40, 0}, {3, -40, 0}, {0, 0, 1, 1}, 3)
    }

    writer.shape(DebugDraw.Shape.Box, Matrix4x4.createScale({0.5, 0.5, 0.5}).multiplied(Matrix4x4.createTranslation({0, -38, 0})), {1, 0, 0, 1}, .Solid)
    let batch = overlay.addBatch(ref frame)

    let overlays: [1] IRenderOverlay = [drawn]
    let (lowX, lowY)   = pixelOf(camera, {1.5, -2, 0})
    let (highX, highY) = pixelOf(camera, {1.5, 2, 0})
    let (boxX, boxY)   = pixelOf(camera, {0, 0, 0})
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    let unplaced = expect gpu.readTarget(target)
    Swag.require(unplaced.pixelColor(lowX, lowY).b == 0 and unplaced.pixelColor(boxX, boxY).r == 0, "a batch out of view is drawn")

    overlay.placeBatch(batch, Matrix4x4.createTranslation({0, 38, 0}))
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    let placed = expect gpu.readTarget(target)
    let line   = placed.pixelColor(lowX, lowY)
    let box    = placed.pixelColor(boxX, boxY)
    Swag.require(line.b > 60 and line.r < 8 and line.g < 8, "the lines of a placed batch are not drawn where it moved")
    Swag.require(box.r > 60 and box.g < 8 and box.b < 8, "the shapes of a placed batch are not drawn where it moved")

    overlay.placeBatch(batch, Matrix4x4.createTranslation({0, 42, 0}))
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    let moved = expect gpu.readTarget(target)
    Swag.require(moved.pixelColor(lowX, lowY).b == 0 and moved.pixelColor(highX, highY).b > 60, "a batch moved again stays where it was")
}

// Small text anchored in the scene keeps its coverage while the camera moves by fractions of a
// pixel: the anchor lands on a pixel corner, so the glyphs move by whole pixels and sample the
// atlas alike in every frame.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Steps = 12_u32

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

    let overlay = Memory.new!{DebugDraw.Overlay}()
    let drawn: IRenderOverlay = overlay
    defer
    {
        drawn.release(gpu)
        Memory.delete(overlay)
    }

    let overlays: [1] IRenderOverlay = [drawn]
    for size in [5.0_f32, 7.0_f32, 9.0_f32]
    {
        let frame  = overlay.begin()
        var writer = frame.writer()
        writer.text({0, 0, 0}, "Mw#8@", {size: size, align: .Center, vertical: .Middle})
        overlay.publish()

        // A quarter of a pixel at the target for each step, three pixels in all.
        var camera  = OrbitCamera{distance: 8, sceneRadius: 10}
        let pixel   = 2 * camera.distance * Math.tan(camera.verticalFov.radians * 0.5) / cast(f32, DebugSize)
        var lowest  = Swag.F64.Max
        var highest = 0.0_f64
        for step in Steps
        {
            camera.target = {cast(f32, step) * pixel * 0.25, cast(f32, step) * pixel * 0.1, 0}
            expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
            let image = expect gpu.readTarget(target)
            var total = 0.0_f64
            for y in image.height
            {
                for x in image.width
                {
                    let color = image.pixelColor(cast(s32, x), cast(s32, y))
                    total += cast(f64, cast(u32, color.r) + color.g + color.b)
                }
            }

            lowest  = Math.min(lowest, total)
            highest = Math.max(highest, total)
        }

        Console.printf("debug text of % px under sub-pixel camera motion: coverage from % to %, % percent apart\n", size, lowest, highest, (highest - lowest) / highest * 100)
        Swag.require(lowest > 0 and (highest - lowest) <= highest * 0.02, "small text changes its coverage as the camera moves")
    }
}
