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

// Returns the settings of the views of these tests, which compare frames: the reference level,
// whose frames do not depend on the ones before.
func frameEqualitySettings()->Prism.RenderSettings
{
    var result: #returntype
    result.setQuality(.Reference)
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
    var serial:    u64
    var frame:     Pixel.Image
    var frameWait: Time.Stopwatch
    frameWait.start()
    while frameWait.elapsedMilliseconds() < 60_000
    {
        frame = view.takeFrame(ref serial)
        if frame.width == 24
        {
            break
        }

        Threading.Thread.sleep(5_ms)
    }

    Swag.require(serial == second)
    Swag.require(frame.width == 24 and frame.height == 12)
    Swag.require(view.takeFrame(ref serial).width == 0 and serial == 0)
    Swag.require(frame.pixelColor(12, 6).argb == Pixel.Argb.Blue)

    let tiny = expect view.render(camera, 0, 0, {0, 0, 0, 1})
    Swag.require(tiny.width == 1 and tiny.height == 1)
}

// A new scene and a new environment are extracted, uploaded and baked by the first jobs of the
// frame that draws them: the upload and the bake on the device thread, which submits the frame,
// the extraction beside them on another thread. The view gets them with the request while its
// renderer opens, so that one frame takes them all.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let view = expect Prism.View.start(shaderFallbacks: false)
    defer Prism.View.close(view)
    view.setRenderSettings(frameEqualitySettings())
    view.setProfiling(true)

    var scene = triangleScene()
    var camera: Prism.OrbitCamera
    camera.fit(scene.bounds())
    view.setScene(#move scene)
    view.setEnvironment(Prism.Environment.studioImage())
    let frame = expect view.render(camera, 40, 30, {0, 0, 0, 1})
    Swag.require(frame.pixelColor(20, 15).argb != Pixel.Argb.Black)

    // The measures of a frame come back with a later one.
    var threads: [4] u64     // Of the upload, the bake, the extraction and the submission.
    for 4 where threads[0] == 0
    {
        for job in view.frameStats().jobs where not job.parent
        {
            switch job.name
            {
            case "upload":      threads[0] = job.thread
            case "environment": threads[1] = job.thread
            case "extract":     threads[2] = job.thread
            case "submit":      threads[3] = job.thread
            default:            break
            }
        }

        discard expect view.render(camera, 40, 30, {0, 0, 0, 1})
    }

    Swag.require(threads[0] != 0 and threads[1] != 0 and threads[2] != 0)
    Swag.require(threads[0] == threads[3] and threads[1] == threads[3] and threads[2] != threads[3])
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

    var scene = expect Prism.Scene.load(testFixturePath("skin-eight-influences-animated.gltf"))
    var camera: Prism.OrbitCamera
    camera.yaw = Angle.fromDegrees(90)
    camera.fit(scene.bounds())
    view.setScene(#move scene)
    let rest = expect view.render(camera, 64, 64, {0, 0, 0, 1})

    let players: [1] Prism.AnimationPlayer = [{clip: 0, time: 0.4}]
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
    settings.background       = .Environment
    settings.toneMapper       = .Clamp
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
    var renderer = expect Renderer.create(gpu, {quality: .Reference})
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

// Returns a scene of `count` squares side by side along X, facing the default camera.
func squareRow(count: u32)->Prism.Scene
{
    var result:    #returntype
    var primitive: Prism.Primitive
    let corners:   [4] Vector3 = [{-0.4, -0.4, 0}, {0.4, -0.4, 0}, {0.4, 0.4, 0}, {-0.4, 0.4, 0}]
    let indices:   [6] u32     = [0, 1, 2, 0, 2, 3]
    primitive.positions.add(corners)
    primitive.indices.add(indices)
    var mesh: Prism.Mesh
    mesh.primitives.add(#move primitive)
    result.meshes.add(#move mesh)
    for index in count
    {
        result.nodes.add(Prism.Node{mesh: 0, translation: {cast(f32, index) - (count - 1) * 0.5, 0, 0}})
        result.roots.add(index)
    }

    return result
}

// Squares the scene thread moves, and how far one of its frames moves them from the camera.
const RowSquares = 4_u32
const RowStep    = 0.02

// What the thread that changes the scene shares with the test: nothing but the hand-off.
struct MovingRow
{
    source:  RenderWorld
    handoff: WorldHandoff
    handles: Array!{InstanceHandle}
    frames:  u32
    done:    u32     // Raised atomically once the last frame was handed over.
}

// Moves every square to the depth of the frame, then publishes the frame without waiting for the
// view, at a pace that lets frames of the view fall between publications.
func moveRow(thread: *const Threading.Thread)
{
    let row = cast(*MovingRow, unwrap thread.userParam)
    for frame in 1 to row.frames
    {
        let z = -cast(f32, frame) * RowStep
        for handle, index in row.handles
        {
            row.source.setTransform(handle, Matrix4x4.createTranslation({cast(f32, index) - (RowSquares - 1) * 0.5, 0, z}))
        }

        discard row.handoff.publish(ref row.source)
        if frame % 4 == 0
        {
            Threading.Thread.sleep(1_ms)
        }
    }

    while not row.handoff.publish(ref row.source)
    {
        Threading.Thread.yield()
    }

    Swag.atomicStore(ref row.done, 1_u32)
}

// Requests a frame with its picking snapshot and returns the depth of the squares it shows
// along the middle row, after requiring that every square shows and that they all stand at one
// depth: the frame drew one state of the scene as a whole.
func rowDepth(view: *View, camera: OrbitCamera)->f32
{
    const Width  = 64_u32
    const Height = 16_u32
    let serial = view.request(camera, Width, Height, {0, 0, 0, 1}, true)
    var waiting: Time.Stopwatch
    waiting.restart()
    while view.status().completedFrame < serial
    {
        Swag.require(waiting.elapsedMilliseconds() < 60_000)
        Threading.Thread.sleep(1_ms)
    }

    let failure = view.frameFailure()
    Swag.require(failure.isEmpty(), failure)
    let picking = view.takePickingFrame(serial)
    Swag.require(picking.size().width == Width)

    var shown: [RowSquares] bool
    var result = 0_f32
    var hits   = 0_u32
    for x in Width
    {
        let pick = picking.sample(x, Height / 2, serial, serial)
        if not pick.hit
        {
            continue
        }

        let depth = pick.surface.position.z
        Swag.require(hits == 0 or Math.abs(depth - result) < 0.002, Format.toString("a frame shows squares at % and %", result, depth))
        Swag.require(pick.surface.instance.slot < RowSquares)
        shown[pick.surface.instance.slot] = true
        result = depth
        hits   += 1
    }

    for square in shown
    {
        Swag.require(square)
    }

    return result
}

// A scene whose squares move every frame on a thread of the program reaches the view through a
// hand-off, without a lock between that thread and the renderer: each frame shows one frame of
// the scene as a whole, never an earlier one than the frame before, and the last frame shows the
// last state handed over. Detaching goes back to the scene's own world and reattaching resumes;
// once detached, the hand-off can be released while the view keeps rendering. Repeated, so that
// the scene thread, the view's thread and the workers of its frame graph interleave every way.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Runs   = 6
    const Frames = 100_u32

    let view = expect View.open(shaderFallbacks: false)
    defer View.close(view)
    view.setRenderSettings(frameEqualitySettings())
    var scene = squareRow(RowSquares)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    var authored = squareRow(RowSquares)
    view.setScene(#move scene)
    Swag.require(Math.abs(rowDepth(view, camera)) < 0.002)

    var received = 0_u64
    for run in Runs
    {
        let row = Memory.new!{MovingRow}()
        row.frames = Frames
        row.source.extract(ref authored)
        for node in authored.nodes.count
        {
            row.handles.add(row.source.instanceOf(cast(u32, node)))
        }

        // The rest pose goes first, so the first frame already has a world to draw.
        Swag.require(row.handoff.publish(ref row.source))
        view.attachWorld(ref row.handoff)
        var thread: Threading.Thread
        expect thread.init(ref moveRow, row)
        expect thread.start()

        var seen   = 1_f32
        var frames = 0_u32
        while true
        {
            let finished = Swag.atomicLoad(ref row.done) != 0
            let depth    = rowDepth(view, camera)
            Swag.require(depth <= seen + 0.002, Format.toString("a frame at % follows one at %", depth, seen))
            seen   = depth
            frames += 1

            // The scene's own world shows while the hand-off is detached; it resumes when attached.
            if frames == 2
            {
                view.detachWorld()
                Swag.require(Math.abs(rowDepth(view, camera)) < 0.002)
                view.attachWorld(ref row.handoff)
            }

            if finished
            {
                break
            }
        }

        thread.wait()
        Swag.require(Math.abs(seen + cast(f32, Frames) * RowStep) < 0.002, Format.toString("run %: the last frame shows %", run, seen))
        let status = view.status()
        Swag.require(status.worldHandoffs > received)
        received = status.worldHandoffs

        view.detachWorld()
        Memory.delete(row)
        Swag.require(Math.abs(rowDepth(view, camera)) < 0.002)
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
    var textures:  [View.SharedFrameSlots] Pixel.Texture
    var displayed: u32
    var held:      u32
    defer
    {
        if displayed
        {
            expect gpu.releaseExternalImage(textures[displayed - 1])
        }

        if held
        {
            expect gpu.releaseExternalImage(textures[held - 1])
        }

        for ref texture in textures
        {
            gpu.removeTexture(texture)
        }
    }

    var imports = 0_u32
    for index in 10
    {
        let width  = index < 4 ? 64_u32 : 48_u32
        let color  = index % 2 ? Vector4{1, 0, 0, 1} : Vector4{0, 0, 1, 1}
        let serial = view.request(camera, width, 48, color)
        var frame:   SharedViewFrame
        var waiting: Time.Stopwatch
        waiting.restart()
        while waiting.elapsedMilliseconds() < 60_000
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

        Swag.require(frame.slot and frame.slot != displayed and frame.slot != held and frame.serial == serial)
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
        if index == 8
        {
            // Hold a ready replacement while OpenGL still owns the displayed image.
            // The final request must use a third slot without reclaiming either.
            held = frame.slot
            continue
        }

        if held
        {
            expect gpu.releaseExternalImage(textures[held - 1])
            view.releaseSharedFrame(held)
            held = 0
        }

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

    Swag.require(imports == 5)
}
