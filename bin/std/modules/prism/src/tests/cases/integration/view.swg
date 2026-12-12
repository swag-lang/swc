#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Returns a scene of one triangle facing the default camera, filling the middle of a frame.
func triangleScene()->Prism.Scene
{
    var result:    #returntype
    var primitive: Prism.Primitive
    let corners:   [3] Vector3 = [{-1, -1, 0}, {1, -1, 0}, {0, 1, 0}]
    let triangle:  [3] u32     = [0, 1, 2]
    primitive.positions.add(corners)
    primitive.indices.add(triangle)
    var mesh: Prism.Mesh
    mesh.primitives.add(#move primitive)
    result.meshes.add(#move mesh)
    result.nodes.add(Prism.Node{mesh: 0})
    result.roots.add(0)
    return result
}

// Returns the settings of the views of these tests, which compare frames: without the
// screen-space passes, whose histories make each frame depend on the ones before.
func frameEqualitySettings()->Prism.RenderSettings
{
    var result: #returntype
    result.screenSpace.enabled = false
    return result
}

// A view renders on its own thread and returns frames of the requested size.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let view = expect Prism.View.open()
    defer Prism.View.close(view)
    view.setRenderSettings(frameEqualitySettings())

    var scene = triangleScene()
    var camera: Prism.OrbitCamera
    camera.fit(scene.bounds())
    view.setScene(#move scene)

    let frame = expect view.render(camera, 40, 30, {0, 0, 0, 1})
    Swag.require(frame.width == 40 and frame.height == 30)
    Swag.require(frame.pixelColor(20, 15).argb != Pixel.Argb.Black)
    Swag.require(frame.pixelColor(1, 1).argb == Pixel.Argb.Black)
    Swag.require(view.takeFrame().width == 0)
}

// Requests return at once with increasing serials, and only the frame of the latest one is
// collected. A view without a scene shows its background, and an empty size is one pixel.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let view = expect Prism.View.open()
    defer Prism.View.close(view)
    view.setRenderSettings(frameEqualitySettings())

    var camera: Prism.OrbitCamera
    let first  = view.request(camera, 16, 16, {1, 0, 0, 1})
    let second = view.request(camera, 24, 12, {0, 0, 1, 1})
    Swag.require(second == first + 1)

    // The first request may already be drawn: wait for the frame of the second.
    var frame: Pixel.Image
    for 1000
    {
        frame = view.takeFrame()
        if frame.width == 24
        {
            break
        }

        Threading.Thread.sleep(5_ms)
    }

    Swag.require(frame.width == 24 and frame.height == 12)
    Swag.require(frame.pixelColor(12, 6).argb == Pixel.Argb.Blue)

    let tiny = expect view.render(camera, 0, 0, {0, 0, 0, 1})
    Swag.require(tiny.width == 1 and tiny.height == 1)
}

// A frame the device cannot allocate fails alone: the next frame renders normally.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let view = expect Prism.View.open()
    defer Prism.View.close(view)
    view.setRenderSettings(frameEqualitySettings())

    var scene = triangleScene()
    var camera: Prism.OrbitCamera
    camera.fit(scene.bounds())
    view.setScene(#move scene)
    discard expect view.render(camera, 40, 30, {0, 0, 0, 1})

    var error: Swag.Error
    discard catch view.render(camera, 1000000, 1, {0, 0, 0, 1}) into error
    Swag.require(Utf8.startsWith(Errors.message(error.value()), "cannot render the scene: "))

    let frame = expect view.render(camera, 40, 30, {0, 0, 0, 1})
    Swag.require(frame.width == 40 and frame.pixelColor(20, 15).argb != Pixel.Argb.Black)
}

// Counts the pixels whose colors differ between two frames of the same size.
func differentPixels(a, b: Pixel.Image)->u32
{
    var result = 0_u32
    for y in a.height
    {
        for x in a.width where a.pixelColor(x, y).argb != b.pixelColor(x, y).argb
        {
            result += 1
        }
    }

    return result
}

// Players set on a view pose the scene of the following frames, and an empty list brings back
// the rest pose.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let view = expect Prism.View.open()
    defer Prism.View.close(view)
    view.setRenderSettings(frameEqualitySettings())

    var scene = expect Prism.Scene.load(testFixturePath("khronos/fox.glb"))
    var camera: Prism.OrbitCamera
    camera.yaw = Angle.fromDegrees(90)
    camera.fit(scene.bounds())
    view.setScene(#move scene)
    let rest = expect view.render(camera, 64, 64, {0, 0, 0, 1})

    let players: [1] Prism.AnimationPlayer = [{clip: 2, time: 0.4}]
    view.setAnimation(players)
    let posed = expect view.render(camera, 64, 64, {0, 0, 0, 1})
    Swag.require(differentPixels(rest, posed) > 50)

    view.setAnimation([])
    let back = expect view.render(camera, 64, 64, {0, 0, 0, 1})
    Swag.require(differentPixels(rest, back) == 0)
}

// A panorama set on a view lights and shows in the following frames, and an empty image brings
// back the studio.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let view = expect Prism.View.open()
    defer Prism.View.close(view)
    var settings = frameEqualitySettings()
    settings.background = .Environment
    settings.toneMapper = .Clamp
    view.setRenderSettings(settings)

    var camera: Prism.OrbitCamera
    let studio = expect view.render(camera, 16, 16, {0, 0, 0, 1})

    // `Image.create` leaves the pixels uninitialized: every channel is written.
    var red = Pixel.Image.create(32, 16, .RGBF32)
    let texels = cast([*] f32, red.pixels.storage())
    for index in 32 * 16
    {
        texels[index * 3]     = 0.5
        texels[index * 3 + 1] = 0
        texels[index * 3 + 2] = 0
    }

    view.setEnvironment(#move red)
    let lit   = expect view.render(camera, 16, 16, {0, 0, 0, 1})
    let color = lit.pixelColor(8, 8)
    Swag.require(color.r > 100 and color.g < 8 and color.b < 8)

    view.setEnvironment({})
    let back = expect view.render(camera, 16, 16, {0, 0, 0, 1})
    Swag.require(differentPixels(studio, back) == 0)
}

// Reusing the renderer for many frames keeps the screen-space descriptor tables bounded.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    // The local Vulkan SDK may omit the optional Khronos validation layer. This long-run test
    // checks bounded descriptor reuse directly and does not rely on validation messages.
    let device = expect VulkanDevice.open()
    defer VulkanDevice.close(device)
    let gpu: IDevice = device

    var scene = triangleScene()
    var renderer = expect Renderer.create(gpu)
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 32, height: 24})
    defer gpu.destroyTarget(target)

    let overlay = Memory.new!{DebugDraw.Overlay}()
    let grid = Memory.new!{DebugDraw.Grid}()
    let drawn: IRenderOverlay = overlay
    let drawnGrid: IRenderOverlay = grid
    defer
    {
        drawn.release(gpu)
        drawnGrid.release(gpu)
        Memory.delete(overlay)
        Memory.delete(grid)
    }
    var settings: DebugDraw.GridSettings
    settings.visible = true
    grid.set(settings)
    let frame = overlay.begin()
    var writer = frame.writer()
    writer.line({-1, 0, 0}, {1, 0, 0}, {1, 0, 0, 1}, 2)
    overlay.publish()
    let overlays: [2] IRenderOverlay = [drawn, drawnGrid]

    var camera: OrbitCamera
    camera.fit(scene.bounds())
    for 1000
    {
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    }
}
