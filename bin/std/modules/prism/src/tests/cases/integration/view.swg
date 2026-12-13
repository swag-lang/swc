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

// A caller can close a starting view or hand it a scene and requests before its renderer opens.
#[Swag.TestTag("integration.renderer.vulkan.startup")]
#test
{
    Prism.View.close(expect Prism.View.start())

    let view = expect Prism.View.start(shaderFallbacks: false)
    defer Prism.View.close(view)
    var scene = triangleScene()
    var camera: Prism.OrbitCamera
    camera.fit(scene.bounds())
    view.setRenderSettings(frameEqualitySettings())
    view.setScene(#move scene)
    view.request(camera, 20, 15, {0, 0, 0, 1})

    let frame = expect view.render(camera, 40, 30, {0, 0, 0, 1})
    Swag.require(frame.width == 40 and frame.height == 30)
    Swag.require(frame.pixelColor(20, 15).argb != Pixel.Argb.Black)
    Swag.require(view.frameFailure().isEmpty())
    Swag.require(view.takeActivity().has(.Upload))
}

// A view renders on its own thread and returns frames of the requested size.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let view = expect Prism.View.open(shaderFallbacks: false)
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
    Swag.require(view.takeActivity().has(.Upload))
    Swag.require(view.takeActivity() == .None)
}

// Requests return at once with increasing serials, and only the frame of the latest one is
// collected. A view without a scene shows its background, and an empty size is one pixel.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let view = expect Prism.View.open(shaderFallbacks: false)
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
    let view = expect Prism.View.open(shaderFallbacks: false)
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
    let view = expect Prism.View.open(shaderFallbacks: false)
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
    let view = expect Prism.View.open(shaderFallbacks: false)
    defer Prism.View.close(view)
    var settings = frameEqualitySettings()
    settings.background = .Environment
    settings.toneMapper = .Clamp
    settings.solarSky.enabled = false
    view.setRenderSettings(settings)

    var camera: Prism.OrbitCamera
    let studio = expect view.render(camera, 16, 16, {0, 0, 0, 1})

    // `Image.create` leaves the pixels uninitialized: every channel is written.
    var red    = Pixel.Image.create(32, 16, .RGBF32)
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
    let device = expect VulkanDevice.open({shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device

    var scene    = triangleScene()
    var renderer = expect Renderer.create(gpu)
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 32, height: 24})
    defer gpu.destroyTarget(target)

    let overlay                   = Memory.new!{DebugDraw.Overlay}()
    let grid                      = Memory.new!{DebugDraw.Grid}()
    let drawn:     IRenderOverlay = overlay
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
    let frame  = overlay.begin()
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

// Exercises buffer reuse and resize through real Vulkan and OpenGL contexts. The readback is
// an assertion on what OpenGL drew, after the frame has already crossed APIs on the GPU.
#[Swag.TestTag("integration.renderer.vulkan.sharing")]
#test
{
    let view = expect View.open(sharedFrames: true, shaderFallbacks: false)
    defer View.close(view)
    view.setRenderSettings(frameEqualitySettings())
    var scene = triangleScene()
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    view.setScene(#move scene)

    var window = expect Env.createWindow({identifier: "prism-sharing-test", title: "Prism sharing test", width: 64, height: 48})
    expect window.showOffScreen()
    var renderer: Pixel.RenderOgl
    let gpu:      Pixel.IRenderer = ref renderer
    var context = expect gpu.createContext(window.nativeRenderHandle(), 64, 48)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()
    var shown = gpu.createRenderTarget(64, 48)
    defer gpu.deleteRenderTarget(ref shown)
    var textures:  [2] Pixel.Texture
    var displayed: u32
    defer
    {
        if displayed
        {
            expect gpu.releaseExternalImage(textures[displayed - 1])
        }

        for ref texture in textures
        {
            gpu.removeTexture(texture)
        }
    }

    var imports = 0_u32
    for index in 8
    {
        let width = index < 4 ? 64_u32 : 48_u32
        let color = index % 2 ? Vector4{1, 0, 0, 1} : Vector4{0, 0, 1, 1}
        view.request(camera, width, 48, color)
        var frame:   SharedViewFrame
        var waiting: Time.Stopwatch
        waiting.restart()
        while waiting.elapsedMilliseconds() < 15000
        {
            frame = view.takeSharedFrame()
            if frame.slot
            {
                break
            }

            let failure = view.frameFailure()
            Swag.require(failure.isEmpty(), failure)
            if view.takeFrame().width
            {
                Console.printf("Vulkan external images unavailable\n")
                Swag.require(Env.variable("SWAG_TEST_REQUIRE_GPU_SHARING") != "1")
                return
            }

            Threading.Thread.sleep(1_ms)
        }

        Swag.require(frame.slot and frame.slot != displayed)
        let texture = ref textures[frame.slot - 1]
        if frame.image.memoryHandle
        {
            gpu.removeTexture(texture)
            catch
            {
                deref texture = try gpu.importExternalImage(frame.image)
            } as error
            {
                Console.printf("%\n", Errors.message(error))
                Swag.require(Env.variable("SWAG_TEST_REQUIRE_GPU_SHARING") != "1")
                return
            }

            imports += 1
        }

        expect gpu.acquireExternalImage(deref texture, hold: true)
        if displayed
        {
            expect gpu.releaseExternalImage(textures[displayed - 1])
            view.releaseSharedFrame(displayed)
        }

        displayed = frame.slot

        // Repaint twice while the image remains held. The upper and lower parts of the
        // triangle differ, so this also detects a flipped exchange.
        for 2
        {
            var painter = Pixel.Painter.create(gpu)
            painter.begin()
            painter.bindRenderTarget(ref shown)
            painter.setColorMaskFull()
            painter.clear(Pixel.Argb.Black)
            painter.drawTexture(0, 0, 64, 48, deref texture)
            painter.unbindRenderTarget()
            painter.end()
            expect gpu.draw(ref painter)
            let image      = gpu.readRenderTarget(ref shown, 0, 0, 64, 48)
            let background = index % 2 ? Pixel.Argb.Red : Pixel.Argb.Blue
            let corner     = image.pixelColor(1, 1)
            Swag.require(corner.argb == background, Format.toString("shared frame %: corner % % % %", index, corner.r, corner.g, corner.b, corner.a))
            Swag.require(image.pixelColor(32, 24).argb != background)
            var upper, lower: u32
            for y in 24
            {
                for x in 64
                {
                    if image.pixelColor(x, y).argb != background
                    {
                        upper += 1
                    }

                    if image.pixelColor(x, y + 24).argb != background
                    {
                        lower += 1
                    }
                }
            }

            Swag.require(upper > 0 and lower > upper)
        }
    }

    Swag.require(imports == 4)
}
