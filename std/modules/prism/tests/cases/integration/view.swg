#global private

using Core, Core.Math, Gpu.Vulkan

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

// Present a cold streamed scene while requests continue through the readback path. Its
// opening settles during the request stream, and never before the host presents a frame.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    func settled(view: *View)->u64
    {
        Sync.scopedLock(ref view.snapshot.mutex)
        return view.snapshot.opening[cast(u64, OpeningStage.StreamingSettled)]
    }

    let path = writeLevelsFile()
    defer catch File.delete(path.toString())
    let view = expect View.open(shaderFallbacks: false)
    defer View.close(view)
    view.setRenderSettings(frameEqualitySettings())
    var scene = texturedSquare({})
    addImageFile(ref scene, path)
    let camera = OrbitCamera{distance: 0.55, sceneRadius: 2, nearClip: 0.1}
    view.recordOpening(.Requested, Time.monotonicTicks())
    view.setScene(#move scene)
    view.recordOpening(.Imported, Time.monotonicTicks())

    var frames = 0_u32
    let draw = func|view, camera = ref camera, ref frames|()->bool
    {
        discard view.request(deref camera, 64, 64, {0, 0, 0, 1})
        var serial: u64
        let image = view.takeFrame(ref serial)
        if not image.width
        {
            return false
        }

        frames += 1
        if frames == 2
        {
            Swag.require(settled(view) == 0)
            view.setPresentedFrame(serial)
            view.recordOpening(.Presented, Time.monotonicTicks())
        }

        return frames >= 40 or settled(view) != 0
    }

    Threading.waitUntil("the requested readback frames reach opening settlement", draw)
    Swag.require(view.frameFailure().isEmpty())
    Swag.require(view.memoryReport().imageResident != 0)
    Swag.require(settled(view) != 0, "continuous frame requests did not record opening settlement")

    // Present once and stop making requests. The existing idle pump still records settlement.
    view.recordOpening(.Requested, Time.monotonicTicks())
    var next = texturedSquare({})
    addImageFile(ref next, path)
    view.setScene(#move next)
    view.recordOpening(.Imported, Time.monotonicTicks())
    let first = view.request(camera, 64, 64, {0, 0, 0, 1})
    Threading.waitUntil("the second opening has a readback", func|view, first|()->bool
    {
        var serial: u64
        let image = view.takeFrame(ref serial)
        return image.width != 0 and serial == first
    })

    Swag.require(settled(view) == 0)
    view.setPresentedFrame(first)
    view.recordOpening(.Presented, Time.monotonicTicks())
    Threading.waitUntil("the idle view records opening settlement", func|view|()->bool => settled(view) != 0)
    let idle = settled(view)
    // Memory readings belong to rendered frames. Observe the idle upload on the next one.
    discard expect view.render(camera, 64, 64, {0, 0, 0, 1})
    Swag.require(view.memoryReport().imageResident != 0 and settled(view) == idle)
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
    var serial: u64
    var frame:  Pixel.Image
    Threading.waitUntil("the view draws the second request", func|view, ref frame, ref serial|()->bool
    {
        frame = view.takeFrame(ref serial)
        return frame.width == 24
    })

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
    for _ in 4 where threads[0] == 0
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
    let device = expect Prism.openVulkanDevice({shaderFallbacks: false})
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
    for _ in 1000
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
    Threading.waitUntil("the view completes the requested frame", func|view, serial|()->bool => view.status().completedFrame >= serial)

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
        for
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

// A deferred pick reads the placements of the requested frame until its world slot is reused.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    func display(view: *View, camera: OrbitCamera, borrowed: bool, width = 48_u32, height = 36_u32)->u64
    {
        let serial = view.request(camera, width, height, {0, 0, 0, 1})
        Threading.waitUntil("the requested placement frame completes", func|view, serial, borrowed|()->bool
        {
            if borrowed
            {
                discard expect view.drawBorrowedRequest()
            }

            return view.status().completedFrame == serial
        })

        let failure = view.frameFailure()
        Swag.require(failure.isEmpty(), failure)
        return serial
    }

    func pick(view: *View, frame: u64, borrowed: bool, deferCopy = false)->ViewPick
    {
        let request = view.requestPick(24, 18, frame)
        var result: ViewPick
        if deferCopy
        {
            discard expect view.drawBorrowedRequest()
            Swag.require(not view.takePick(request, ref result), "the owner step waited for the pick copy")
        }

        Threading.waitUntil("the deferred pick completes", func|view, request, borrowed, ref result|()->bool
        {
            if borrowed
            {
                discard expect view.drawBorrowedRequest()
            }

            return view.takePick(request, ref result)
        })

        return result
    }

    let device = openTestDevice()
    defer closeTestDevice(device)
    for borrowed in [false, true]
    {
        var scene = triangleScene()
        var camera: OrbitCamera
        camera.fit(scene.bounds())
        scene.nodes[0].translation.x = -10
        scene.nodes.add(Node{mesh: 0, translation: {0, 0, -0.5}})
        scene.roots.add(1)

        var world: RenderWorld
        world.extract(ref scene)
        let front = world.instanceOf(0)
        let rear  = world.instanceOf(1)
        var handoff: WorldHandoff
        let view = borrowed ? expect View.openBorrowed(device) : expect View.open(shaderFallbacks: false)
        defer View.close(view)
        view.setRenderSettings(frameEqualitySettings())
        view.setScene(#move scene)
        world.setTransform(front, Matrix4x4.createIdentity())
        Swag.require(handoff.publish(ref world))
        view.attachWorld(ref handoff)

        let first = display(view, camera, borrowed)
        view.setPresentedFrame(first)
        if borrowed
        {
            let uncached = view.pickFrame(24, 18, first)
            Swag.require(not uncached.available and uncached.frameRequest == first)
            let gpu: IDevice = device
            expect gpu.wait(device.graphicsTicket())
        }

        Swag.require(pick(view, first, borrowed, deferCopy: borrowed).surface.instance == front)
        world.setTransform(front, Matrix4x4.createTranslation({10, 0, 0}))
        Swag.require(handoff.publish(ref world))
        let second = display(view, camera, borrowed)
        let selection = pick(view, second, borrowed).surface
        Swag.require(selection.instance == rear and world.resolveInstance(selection.reference) == rear)

        let retained = pick(view, first, borrowed)
        Swag.require(retained.frameRequest == first and retained.hit and retained.surface.instance == front,
                     "the retained pick used the moved placements")
        Swag.require(world.resolveInstance(retained.surface.reference) == front)
        view.detachWorld()
        Swag.require(pick(view, first, borrowed).surface.instance == front, "detaching changed the presented placements")
        let detached = display(view, camera, borrowed)
        let detachedSelection = pick(view, detached, borrowed).surface
        Swag.require(detachedSelection.instance == rear and detachedSelection.reference.isValid())
        Swag.require(not world.resolveInstance(detachedSelection.reference).isValid())
        let expired = pick(view, first, borrowed)
        Swag.require(expired.frameRequest == first and not expired.available and not expired.hit)

        if borrowed
        {
            // The readback belongs to the old frame even after a resize and a slot reuse.
            let request = view.requestPick(24, 18, detached)
            let gpu: IDevice = device
            expect gpu.wait(device.graphicsTicket())
            discard expect view.drawBorrowedRequest()
            let shown = view.takeBorrowedFrame()
            Swag.require(shown.serial == detached and shown.lease.isValid())
            defer Swag.require(view.releaseBorrowedFrame(shown.lease))
            var delayed: ViewPick
            Swag.require(not view.takePick(request, ref delayed))

            var edits: Threading.TaskGraph
            discard edits.addCaller(func|ref world, reference = selection.reference|(_)
            {
                let instance = world.resolveInstance(reference)
                if instance.isValid()
                {
                    world.setTransform(instance, Matrix4x4.createTranslation({10, 0, 0}))
                }
            })

            // A wrapped cull generation can match while the host handle still names the old instance.
            const GenerationPeriod = 1_u32 << (32_u32 - CullRecord.GenerationShift)
            let packedGeneration = CullRecord.of(ref world, rear.slot).flags >> CullRecord.GenerationShift
            world.remove(rear)
            world.generations[rear.slot] = rear.generation + GenerationPeriod - 1
            let recycled = world.add(0, Matrix4x4.createTranslation({0, 0, -0.5}))
            Swag.require(recycled.slot == rear.slot and recycled.generation == rear.generation + GenerationPeriod)
            Swag.require(CullRecord.of(ref world, recycled.slot).flags >> CullRecord.GenerationShift == packedGeneration)
            expect edits.run()
            Swag.require(world.transforms[recycled.slot].m[3, 0] == 0)
            Swag.require(handoff.publish(ref world))
            view.attachWorld(ref handoff)
            let resized = display(view, camera, true, width: 64, height: 48)
            Threading.waitUntil("the borrowed pick finishes across resize", func|view, request, ref delayed|()->bool
            {
                discard expect view.drawBorrowedRequest()
                return view.takePick(request, ref delayed)
            })

            Swag.require(delayed.frameRequest == detached and delayed.width == 48 and delayed.height == 36)
            Swag.require(delayed.hit and delayed.surface.instance == rear)

            let afterResize = view.requestPick(32, 24, resized)
            var replacement: ViewPick
            Threading.waitUntil("the replacement placement is picked", func|view, afterResize, ref replacement|()->bool
            {
                discard expect view.drawBorrowedRequest()
                return view.takePick(afterResize, ref replacement)
            })

            Swag.require(replacement.hit and replacement.surface.instance == recycled)
            Swag.require(world.resolveInstance(replacement.surface.reference) == recycled)
        }
    }
}

// A deferred pick uses the camera renderedView of the frame that was presented, even after the
// camera moved to the other half of a later split frame.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    func displayRenderedViews(view: *View, camera: OrbitCamera, renderedViews: [..] const RenderViewConfig)->u64
    {
        view.setRenderedViews(renderedViews)
        let serial = view.request(camera, 48, 36, {0, 0, 0, 1})
        Threading.waitUntil("the requested renderedView layout is published", func|view, serial|()->bool
        {
            return view.status().completedFrame == serial
        })

        let failure = view.frameFailure()
        Swag.require(failure.isEmpty(), failure)
        return serial
    }

    var scene = triangleScene()
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let view = expect View.open(shaderFallbacks: false)
    defer View.close(view)
    view.setRenderSettings(frameEqualitySettings())
    view.setScene(#move scene)

    let left  = Vector4{0,   0, 0.5, 1}
    let right = Vector4{0.5, 0, 0.5, 1}
    let first = displayRenderedViews(view, camera, [{left, .Camera}, {right, .Top}])
    view.setPresentedFrame(first)
    let before = view.pickFrame(12, 18, first)
    Swag.require(before.hit and before.inBounds and before.frameRequest == first)

    let second = displayRenderedViews(view, camera, [{left, .Top}, {right, .Camera}])
    let retained = view.pickFrame(12, 18, first)
    Swag.require(retained.hit and retained.inBounds and retained.frameRequest == first,
                 "the retained pick used the newer camera renderedView")
    Swag.require(retained.surface.instance == before.surface.instance and retained.surface.position == before.surface.position)

    let otherPane = view.pickFrame(12, 18, second)
    Swag.require(otherPane.available and not otherPane.inBounds and not otherPane.hit)
    Swag.require(view.pickFrame(36, 18, second).hit)

    // The notifier also retires consecutive pick copies when no new frame is requested.
    let queued = [view.requestPick(36, 18, second), view.requestPick(37, 18, second)]
    for serial in queued
    {
        var hit: ViewPick
        Threading.waitUntil("the queued renderedView pick completes", func|view, serial, ref hit|()->bool
        {
            return view.takePick(serial, ref hit)
        })

        Swag.require(hit.hit and hit.frameRequest == second)
    }

    let orthographic = displayRenderedViews(view, camera, [{left, .Top}, {right, .Front}])
    let noCamera = view.pickFrame(24, 18, orthographic)
    Swag.require(noCamera.available and not noCamera.inBounds and not noCamera.hit)
}
