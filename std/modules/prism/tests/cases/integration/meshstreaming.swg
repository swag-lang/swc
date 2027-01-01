#global private

using Core, Core.Math, Gpu.Vulkan

// Draws `count` frames of the uploaded `scene` seen through `camera` into `target`, and reads
// the last one.
func drawFrames(gpu: Prism.IDevice, renderer: *Prism.Renderer, scene: *const Prism.Scene, camera: Prism.OrbitCamera, target: Prism.TargetHandle, count: u32)->Pixel.Image
{
    var world: Prism.RenderWorld
    world.extract(scene)
    return drawFrames(gpu, renderer, ref world, camera, target, count)
}

// Draws consecutive frames of the same world, preserving the view's history.
func drawFrames(gpu: Prism.IDevice, renderer: *Prism.Renderer, world: *const Prism.RenderWorld, camera: Prism.OrbitCamera, target: Prism.TargetHandle, count: u32)->Pixel.Image
{
    for _ in count
    {
        expect renderer.render(world, camera, target, {0, 0, 0, 1})
    }

    return expect Prism.readTarget(gpu, target)
}

// Requires every pixel of `image` to be black: nothing but the background was drawn.
func requireBackground(image: Pixel.Image)
{
    for y in image.height
    {
        for x in image.width
        {
            let pixel = image.pixelColor(x, y)
            Swag.require(pixel.r == 0 and pixel.g == 0 and pixel.b == 0, "a primitive not resident was drawn")
        }
    }
}

// Requires two frames to hold the same pixels.
func requireSameFrame(a, b: Pixel.Image)
{
    Swag.require(a.width == b.width and a.height == b.height and a.pixelFormat == b.pixelFormat)
    Swag.require(a.pixels.toSlice() == b.pixels.toSlice(), "the streamed frame differs from the synchronous one")
}

// Even when every maintenance phase exceeds the frame allowance, a
// visible mesh must get its first upload without a separate frame.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    if Swag.jit()
    {
        return
    }

    let device = openTestDevice()
    defer closeTestDevice(device)
    var renderer = expect Prism.Renderer.create(device, {quality: .Reference})
    var scene    = expect Prism.Scene.load(testFixturePath("cube.glb"), {deferMeshBuffers: true})
    expect renderer.upload(ref scene)
    let meshes = unwrap renderer.meshStreaming
    meshes.meshes[0].seen = true
    Swag.require(meshes.missing == 0)
    let expired = Prism.StreamingFrameBudget.start(true, 33)
    Threading.Thread.sleep(5_ms)
    Swag.require(not expired.hasRoom())

    // The budget is spent for good: what arrives must still be admitted.
    Threading.waitUntil("an expired budget admits the first primitive", func|renderer = ref renderer, meshes, expired = ref expired|()->bool
    {
        expect renderer.admitStreaming(null, meshes, false, true, deref expired)
        return renderer.meshStreamingStats().resident > 0
    })
}

// Queue the next request while its predecessor still owns the frame slot.
// No idle service or synchronous frame can publish this delivery.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    if Swag.jit()
    {
        return
    }

    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu:      Prism.IDevice = device
    var executor: Swag.Executor
    executor.start()
    defer executor.close()
    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    renderer.deviceThread = ref executor
    var scene = expect Prism.Scene.load(testFixturePath("cube.glb"), {deferMeshBuffers: true})
    expect renderer.upload(ref scene)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    var camera: Prism.OrbitCamera
    camera.fit(scene.bounds())
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    let prepare   = func||(_: Threading.TaskJob) fail {}
    let completed = func||(failure: maybe any) { Swag.require(not failure) }
    let request   = Prism.RenderView{camera: camera, target: target, settings: renderer.settings, background: {0, 0, 1, 1}}
    expect renderer.renderPrepared(ref world, prepare, request, completed, prepareScene: prepare)
    for _ in 20
    {
        Swag.require(renderer.hasFrameInFlight())
        expect renderer.renderPrepared(ref world, prepare, request, completed)
    }

    // The delivery of a slow loader arrives after the queued frames: more of them publish it.
    Threading.waitUntil("a queued frame publishes the delivery", func|renderer = ref renderer, world = ref world, request = ref request|()->bool
    {
        expect renderer.renderPrepared(world, func||(_: Threading.TaskJob) fail {}, deref request, func||(failure: maybe any) { Swag.require(not failure) })
        return renderer.meshStreamingStats().resident > 0
    })

    renderer.finishFrames()
    let image = expect Prism.readTarget(gpu, target)
    Swag.require(image.pixelColor(32, 32).r != image.pixelColor(0, 0).r)
}

// A scene whose primitives stream from their files draws none of them while they are paused,
// gains at most one per frame under a budget of one byte, and once all are resident draws the
// frame of the same scene read at import, pixel for pixel: a local GLB and generated meshopt
// buffer views decoded on loader workers.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    renderer.settings.toneMapper = .Clamp
    renderer.setMeshUploadBudget(1)
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)

    var files = documentFiles()
    let paths: [2] String = [testFixturePath("cube.glb"), writeMeshoptCube(ref files)]
    for path in paths
    {
        var plain    = expect Prism.Scene.load(path.toString())
        var deferred = expect Prism.Scene.load(path.toString(), {deferMeshBuffers: true})
        var camera: Prism.OrbitCamera
        camera.fit(plain.bounds())

        var primitiveCount = 0_u32
        for mesh in plain.meshes
        {
            primitiveCount += cast(u32, mesh.primitives.count)
        }

        expect renderer.upload(ref deferred)
        var stats = renderer.meshStreamingStats()
        Swag.require(stats.primitives == primitiveCount and stats.resident == 0)

        // Paused, the primitives are not drawn, whatever their loads had reached.
        for mesh in deferred.meshes.count
        {
            renderer.setMeshPriority(cast(u32, mesh), 0)
        }

        requireBackground(drawFrames(gpu, ref renderer, ref deferred, camera, target, 2))
        Swag.require(renderer.meshStreamingStats().resident == 0)
        for mesh in deferred.meshes.count
        {
            renderer.setMeshPriority(cast(u32, mesh), 1)
        }

        // One primitive a frame arrives under the budget, until all are resident.
        var resident = 0_u32
        let arrives  = func|gpu = ref gpu, renderer = ref renderer, deferred = ref deferred, camera = ref camera, target, ref resident|()->bool
        {
            discard drawFrames(deref gpu, renderer, deferred, deref camera, target, 1)
            let now = renderer.meshStreamingStats()
            Swag.require(now.failed == 0 and now.resident <= resident + 1)
            resident = now.resident
            return resident == now.primitives
        }

        Threading.waitUntil("the streamed primitives arrive", arrives)
        stats = renderer.meshStreamingStats()
        Swag.require(stats.loader.stagingBytes == 0 and stats.bytes > 0)
        let streamed = drawFrames(gpu, ref renderer, ref deferred, camera, target, 2)

        expect renderer.upload(ref plain)
        Swag.require(renderer.meshStreamingStats().primitives == 0)
        requireSameFrame(streamed, drawFrames(gpu, ref renderer, ref plain, camera, target, 2))
    }
}

// Moves the positions and normals of the primitives of `scene` to those the pages of their
// cluster hierarchies decode to (std.prism.099): positions on the grid of the hierarchy, normals
// through their octahedral encoding. A synchronous upload of the scene then draws the surface the
// pack of a dense primitive stores.
func quantizeAsPages(scene: *Prism.Scene)
{
    for ref mesh in scene.meshes
    {
        for ref primitive in mesh.primitives
        {
            let streams = GeometryStreams.build(primitive)
            let dag     = MeshPageCook.build(primitive, geometryHead(primitive, streams), streams.view(primitive.indices.toSlice()))
            Swag.require(not dag.clusters.isEmpty())
            for ref position in primitive.positions
            {
                deref position = dag.grid.position(deref position)
            }

            for ref normal in primitive.normals
            {
                let encoded = ClusterPage.octahedral(deref normal, ClusterPage.NormalBits)
                deref normal = ClusterPage.fromOctahedral(encoded.u, encoded.v, ClusterPage.NormalBits)
            }
        }
    }
}

// A primitive cooked into levels of detail draws the same frame as the synchronous upload once
// no error is allowed, whether the renderer cooked it in this run or streams it from its pack:
// from afar the warm renderer reads and draws a coarse level, then reads the finer ones the
// closer view needs, level zero last. A generated sphere exercises the level transitions. Its
// pack holds a cluster hierarchy, whose pages quantize the surface: the synchronous upload draws
// the same quantized surface.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)

    var files = documentFiles()
    let paths: [1] String = [writeSpheresDocument(ref files, 1, 4)]
    for path in paths
    {
        let directory = cookDirectory()
        defer catch Directory.delete(directory, true)
        var plain    = expect Prism.Scene.load(path.toString())
        var deferred = expect Prism.Scene.load(path.toString(), {deferMeshBuffers: true})
        var near: Prism.OrbitCamera
        near.fit(plain.bounds())
        var far = near
        far.distance    *= 200
        far.sceneRadius *= 200
        quantizeAsPages(ref plain)

        var reference = expect Prism.Renderer.create(gpu, {quality: .Reference})
        reference.settings.toneMapper = .Clamp
        expect reference.upload(ref plain)
        let expected = drawFrames(gpu, ref reference, ref plain, near, target, 2)

        var world: Prism.RenderWorld
        world.extract(ref deferred)
        for run in 2
        {
            var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
            renderer.settings.toneMapper = .Clamp

            // A level that arrives would otherwise fade in over the compared frames.
            renderer.setMeshLevelFade(0)
            expect renderer.upload(ref deferred)
            drawMeshesUntil(ref renderer, ref world, far, target, func(renderer: *Prism.Renderer)->bool => renderer.meshStreamingStats().resident == 1)
            var stats = renderer.meshStreamingStats()
            Swag.require(stats.cooked == 1 and stats.levels > 1 and stats.failed == 0)
            if run == 1
            {
                // The warm renderer holds the coarse levels alone from afar.
                Swag.require(stats.residentLevels < stats.levels and stats.drawnTriangles < cast(u64, deferred.meshes[0].primitives[0].deferred.indexCount / 3))
            }

            renderer.setMeshLevelError(0)
            renderer.setMeshShadowLevelError(0)
            drawMeshesUntil(ref renderer, ref world, near, target, ref finestMeshReady)
            requireSameFrame(drawFrames(gpu, ref renderer, ref deferred, near, target, 2), expected)
        }
    }
}

// Reports whether two images hold the same color at `x`, `y`.
func samePixel(a, b: Pixel.Image, x, y: s32)->bool
{
    let p = a.pixelColor(x, y)
    let q = b.pixelColor(x, y)
    return p.r == q.r and p.g == q.g and p.b == q.b and p.a == q.a
}

// Returns a renderer of the uploaded `scene` that cooks into `directory` and draws without the
// screen-space passes, with a linear output.
func streamingRenderer(gpu: Prism.IDevice, scene: *const Prism.Scene, directory: string)->Prism.Renderer
{
    var result = expect Prism.Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
    result.settings.toneMapper       = .Clamp
    result.settings.solarSky.enabled = false
    result.settings.solarSky.enabled = false
    expect result.upload(scene)
    return result
}

// A change of level crossfades over four frames: in the middle, each pixel comes from one level
// or the other through the screen dither, both levels present; at the end, the frame is the
// frame of the new level drawn alone, without a crossfade.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)

    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeSpheresDocument(ref files, 1, 4)
    var scene = expect Prism.Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: Prism.RenderWorld
    world.extract(ref scene)
    var camera: Prism.OrbitCamera
    camera.fit(scene.bounds())

    // Level zero, every level resident.
    var renderer = streamingRenderer(gpu, ref scene, directory.toString())
    // Exercise the classic-level fallback: a usable cluster hierarchy draws its pages directly.
    drawMeshesUntil(ref renderer, ref world, camera, target, func(renderer: *Prism.Renderer)->bool => renderer.meshStreamingStats().resident == 1)
    (unwrap renderer.meshStreaming).meshes[0].clustersFailed = true
    renderer.setMeshLevelFade(4, .Frames)
    renderer.setMeshLevelError(0)
    drawMeshesUntil(ref renderer, ref world, camera, target, func(renderer: *Prism.Renderer)->bool => renderer.meshStreamingStats().residentLevels == renderer.meshStreamingStats().levels)
    let fine = drawFrames(gpu, ref renderer, ref world, camera, target, 1)

    // Toward the coarsest level: a quarter, a half, three quarters, then the coarsest alone.
    renderer.setMeshLevelError(1e6)
    discard drawFrames(gpu, ref renderer, ref world, camera, target, 1)
    let middle = drawFrames(gpu, ref renderer, ref world, camera, target, 1)
    var stats  = renderer.meshStreamingStats()
    Swag.require(stats.fading == 1, "the change of level did not crossfade")

    // Reverse the same half-fade without advancing it. The two levels must keep their pixels.
    Swag.require(renderer.levelFades.transitions.count == 1)
    var key = 0_u64
    for instancePrimitive, _ in renderer.levelFades.transitions
    {
        key = instancePrimitive
    }

    let transition = ref (unwrap renderer.levelFades.transitions.tryFind(key)).value
    let original   = deref transition
    swap(ref transition.shown, ref transition.target)
    transition.progress = 1 - transition.progress
    transition.frame    = renderer.levelFades.frame + 1
    requireSameFrame(middle, drawFrames(gpu, ref renderer, ref world, camera, target, 1))
    deref transition = original
    transition.frame = renderer.levelFades.frame

    discard drawFrames(gpu, ref renderer, ref world, camera, target, 1)
    let coarse = drawFrames(gpu, ref renderer, ref world, camera, target, 1)
    Swag.require(renderer.meshStreamingStats().fading == 0)

    var alone = streamingRenderer(gpu, ref scene, directory.toString())
    alone.setMeshLevelFade(0)
    alone.setMeshLevelError(1e6)
    drawMeshesUntil(ref alone, ref world, camera, target, func(_: *Prism.Renderer)->bool => true)
    requireSameFrame(coarse, drawFrames(gpu, ref alone, ref world, camera, target, 1))

    // Where the levels differ, the middle frame shows one of them at each pixel, each about half.
    var fromFine   = 0_u32
    var fromCoarse = 0_u32
    for y in 64
    {
        for x in 64
        {
            if samePixel(fine, coarse, x, y)
            {
                continue
            }

            let isFine   = samePixel(middle, fine, x, y)
            let isCoarse = samePixel(middle, coarse, x, y)
            Swag.require(isFine or isCoarse, "a pixel of the crossfade comes from neither level")
            fromFine   += isFine ? 1 : 0
            fromCoarse += isCoarse ? 1 : 0
        }
    }

    let differing = fromFine + fromCoarse
    Swag.require(differing > 20, "the levels draw the same frame")
    Swag.require(fromFine * 4 > differing and fromCoarse * 4 > differing, "the dither does not share the pixels between the levels")
}

// Under a memory budget that holds the levels of one sphere beside the coarsest levels of all
// three, the geometry stays within it while the camera moves from sphere to sphere and back:
// the levels or clusters of the spheres left behind are evicted, those of the sphere in view
// read again, and the frame back at the first sphere is the frame of a renderer without a
// budget.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)

    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeSpheresDocument(ref files, 3, 4)
    var scene = expect Prism.Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: Prism.RenderWorld
    world.extract(ref scene)

    // The camera close to sphere `index`; the others stay out of its view.
    func cameraAt(index: u32)->Prism.OrbitCamera
    {
        var result: Prism.OrbitCamera
        result.target      = {cast(f32, index) * SphereSpacing, 0, 0}
        result.distance    = 2.5
        result.sceneRadius = 2
        return result
    }

    // Without a budget: every level of every sphere, read and cooked once.
    var free = streamingRenderer(gpu, ref scene, directory.toString())
    free.setMeshLevelError(0)
    for index in 3
    {
        drawMeshesUntil(ref free, ref world, cameraAt(cast(u32, index)), target, func(_: *Prism.Renderer)->bool => true)
    }

    let streaming = unwrap free.meshStreaming
    var coarsest  = 0_u64
    var finer     = 0_u64
    for streamed in streaming.meshes
    {
        coarsest += streamed.levels.back().bytes
    }

    // This fixture budgets the page pool for one sphere's detail. The classic cuts now
    // report the size of their decoded buffers, which is larger than the packed pages.
    let dag = ref streaming.meshes[0].clusters
    let cuts = ClusterLevel.levelsOf(dag.groups.toSlice(), dag.clusters.toSlice())
    for level in cuts.count - 1
    {
        finer += cuts[level].bytes
    }

    free.setMeshLevelError(1)
    drawMeshesUntil(ref free, ref world, cameraAt(0), target, func(renderer: *Prism.Renderer)->bool => renderer.meshStreamingStats().pendingRegions == 0)
    let expected = drawFrames(gpu, ref free, ref scene, cameraAt(0), target, 1)

    let budget   = coarsest + finer + finer / 4
    var renderer = streamingRenderer(gpu, ref scene, directory.toString())
    renderer.setMeshMemoryBudget(budget)
    renderer.setMeshLevelFade(2, .Frames)
    let visits: [4] u32 = [0, 1, 2, 0]
    for index in visits
    {
        let camera = cameraAt(index)
        var idle   = 0_u32
        let draw   = func|renderer = ref renderer, world = ref world, camera = ref camera, target, budget, ref idle|()->bool
        {
            expect renderer.render(world, deref camera, target, {0, 0, 0, 1})
            let stats = renderer.meshStreamingStats()
            Swag.require(stats.residentBytes <= budget, "the streamed geometry passed its memory budget")
            let quiet = stats.pendingRegions == 0 and stats.resident == 3 and renderer.isStreamingSettled()
            idle = quiet ? idle + 1 : 0
            return idle >= renderer.frames.count() + 2
        }

        Threading.waitUntil("mesh streaming settles after moving the camera", draw)
    }

    // The spheres are dense enough to draw cuts of their cluster hierarchies close by: the
    // budget then drops clusters of the spheres left behind rather than levels (std.prism.097).
    let stats = renderer.meshStreamingStats()
    Console.printf("mesh budget: % levels evicted, % clusters released, % clusters drawn\n", stats.evicted, stats.releasedRegions, stats.drawnRegions)
    Swag.require(stats.evicted + stats.releasedRegions > 0, "nothing was evicted under the budget")
    Swag.require(stats.failed == 0)
    requireSameFrame(drawFrames(gpu, ref renderer, ref scene, cameraAt(0), target, 1), expected)
}

// Returns the pixels of `image` darker than those of `reference` by more than `step` codes in
// red, among those of a frame of `size` by `size`.
func darkerPixels(image, reference: Pixel.Image, size: u32, step: u8)->u32
{
    var result = 0_u32
    for y in size
    {
        for x in size
        {
            let a = cast(s32, image.pixelColor(cast(s32, x), cast(s32, y)).r)
            let b = cast(s32, reference.pixelColor(cast(s32, x), cast(s32, y)).r)
            result += a + step < b ? 1 : 0
        }
    }

    return result
}

// A rippled ground lit by a sun casts the shadow of its waves on itself. Casters drawn at the
// coarsest level, whose flattened surface lies above the valleys of the finest one, move away
// from the light by the error of that level: the ground drawn at level zero is not darker than
// with casters at level zero. Without that offset, the coarse casters shadow its valleys.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Size = 128_u32
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    let target = expect gpu.createTarget({width: Size, height: Size})
    defer gpu.destroyTarget(target)

    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 48, 0.06)
    var scene = expect Prism.Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: Prism.RenderWorld
    world.extract(ref scene)
    discard world.addLight({kind: .Directional, intensity: 2}, Matrix4x4.createLookAt({0, 0, 0}, {0.4, -1, 0.2}, {0, 1, 0}).inverted())
    var camera: Prism.OrbitCamera
    camera.distance    = 2.4
    camera.sceneRadius = 2
    camera.orbit(Angle.fromDegrees(20), Angle.fromDegrees(60))

    func frame(renderer: *Prism.Renderer, world: *const Prism.RenderWorld, camera: Prism.OrbitCamera, target: Prism.TargetHandle, gpu: Prism.IDevice)->Pixel.Image
    {
        for _ in 2
        {
            expect renderer.render(world, camera, target, {0, 0, 0, 1})
        }

        return expect Prism.readTarget(gpu, target)
    }

    var renderer = streamingRenderer(gpu, ref scene, directory.toString())
    renderer.settings.environmentIntensity = 0
    // Caster offsets apply to classic levels; paged clusters draw their own cut instead.
    drawMeshesUntil(ref renderer, ref world, camera, target, func(renderer: *Prism.Renderer)->bool => renderer.meshStreamingStats().resident == 1)
    (unwrap renderer.meshStreaming).meshes[0].clustersFailed = true
    renderer.setMeshLevelError(0)
    renderer.setMeshShadowLevelError(0)
    drawMeshesUntil(ref renderer, ref world, camera, target, func(renderer: *Prism.Renderer)->bool => renderer.meshStreamingStats().residentLevels == renderer.meshStreamingStats().levels)
    let fine   = frame(ref renderer, ref world, camera, target, gpu)
    let levels = renderer.meshStreamingStats().levels
    Swag.require(levels > 2, "the waves were not cooked into levels")

    renderer.setMeshShadowLevelError(1e6)
    let coarse = frame(ref renderer, ref world, camera, target, gpu)
    renderer.casterOffsets = false
    let unbiased = frame(ref renderer, ref world, camera, target, gpu)

    let acne     = darkerPixels(unbiased, fine, Size, 12)
    let remained = darkerPixels(coarse, fine, Size, 12)
    Console.printf("waves: % levels, % pixels darker without the offset, % with it\n", levels, acne, remained)
    Swag.require(acne > Size * Size / 50, "coarse casters without an offset do not shadow the ground: the test shows nothing")
    Swag.require(remained * 10 < acne, "coarse casters shadow the finer ground they stand for")
}

// Full detail from a subset of a dense primitive's pages covers the same pixels as the whole
// primitive at full detail, including where clusters of different pages and levels meet.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let target       = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path   = writeWavesDocument(ref files, 144, 0.025)
    let camera = OrbitCamera{target: {0, 0, 0}, distance: 0.12, sceneRadius: 2, pitch: Angle.fromDegrees(75)}

    let plain     = expect Scene.load(path.toString())
    var reference = streamingRenderer(gpu, ref plain, directory.toString())
    reference.settings.shadows.enabled = false
    var referenceWorld: RenderWorld
    referenceWorld.extract(ref plain)
    drawMeshesUntil(ref reference, ref referenceWorld, camera, target, func(renderer: *Renderer)->bool => not renderer.drawItems.isEmpty())
    let expected = drawFrames(gpu, ref reference, ref referenceWorld, camera, target, 1)

    let deferred = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref deferred)
    var renderer = streamingRenderer(gpu, ref deferred, directory.toString())
    renderer.settings.shadows.enabled = false
    renderer.setMeshLevelError(0)
    renderer.setMeshLevelFade(0)
    drawMeshesUntil(ref renderer, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().drawnRegions > 0)

    let stats = renderer.meshStreamingStats()
    Swag.require(stats.drawnTriangles > 0 and stats.drawnTriangles < plain.meshes[0].primitives[0].indices.count / 12)
    requireSameFrame(drawFrames(gpu, ref renderer, ref deferred, camera, target, 1), expected)
}

// A settled mesh replans its classic levels for a new cap without drawing another frame.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var files = documentFiles()
    let path = writeSpheresDocument(ref files, 1, 3)
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let scene = expect Prism.Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: Prism.RenderWorld
    world.extract(ref scene)
    var camera: Prism.OrbitCamera
    camera.fit(scene.bounds())
    var renderer = streamingRenderer(gpu, ref scene, directory.toString())
    renderer.setMeshLevelFade(0)
    renderer.setMeshLevelError(0)
    drawMeshesUntil(ref renderer, ref world, camera, target, func(renderer: *Prism.Renderer)->bool
    {
        let stats = renderer.meshStreamingStats()
        return stats.levels > 1 and stats.residentLevels == stats.levels
    })

    renderer.finishFrames()
    let quiet = func|renderer = ref renderer|()->bool => not (expect renderer.serviceStreaming())
    Threading.waitUntil("all geometry levels settle", quiet)
    let fine = renderer.meshStreamingStats()
    renderer.setMeshMemoryBudget(1)
    Swag.require(expect renderer.serviceStreaming(), "the new mesh budget was ignored while idle")
    Threading.waitUntil("optional classic levels retire without another draw", quiet)
    let reduced = renderer.meshStreamingStats()
    Swag.require(reduced.resident == 1 and reduced.residentLevels < fine.residentLevels)
    Swag.require(reduced.evicted > fine.evicted)

    renderer.setMeshMemoryBudget(fine.memoryBudget)
    Swag.require(expect renderer.serviceStreaming())
    Threading.waitUntil("the full geometry returns without another draw", quiet)
    Swag.require(renderer.meshStreamingStats().residentLevels == fine.residentLevels,
                 "a reopened mesh pack must replan detail without another draw")
    Swag.require(renderer.isStreamingSettled())
}

// A warm classic cut can occupy more GPU bytes than its packed pages. Reject it in the
// residency plan after learning its cost, then allow it once those decoded bytes fit.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    if Swag.jit()
    {
        return
    }

    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    var files = documentFiles()
    let path = writeSpheresDocument(ref files, 1, 4)
    let scene = expect Prism.Scene.load(path.toString(), {deferMeshBuffers: true})
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    func settle(renderer: *Prism.Renderer)
    {
        Threading.waitUntil("the classic geometry settles", func|renderer|()->bool => not (expect renderer.serviceStreaming()))
    }

    scope
    {
        var cold = streamingRenderer(gpu, ref scene, directory.toString())
        settle(ref cold)
        Swag.require(cold.meshStreamingStats().resident == 1)
        cold.cookCache!.waitPublications()
    }

    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, cook: {directory: directory.toString(), racyWindow: 0}})
    expect renderer.upload(ref scene)
    renderer.setMeshStreamingActive(0, true)
    settle(ref renderer)
    let streaming = unwrap renderer.meshStreaming
    let mesh = ref streaming.meshes[0]
    Swag.require(mesh.pack and mesh.cuts and mesh.levels.count >= 2)
    let tail = cast(u32, mesh.levels.count - 1)
    Swag.require(mesh.resident == tail and mesh.proxy == tail)
    let level = ref mesh.levels[tail - 1]
    let packed = level.bytes
    var decoded: u64
    scope
    {
        let sample = streaming.requestCut(mesh, level.threshold, 1)
        defer streaming.loader.release(sample)
        streaming.loader.waitFor(sample)
        let geometry = expect geometryOf(streaming.loader.data(sample))
        decoded = geometry.view.byteCount()
    }

    Swag.require(packed < decoded, "the fixture needs a cut that expands on decode")
    Console.printf("classic cut: % packed bytes, % decoded GPU bytes\n", packed, decoded)
    let base = renderer.meshStreamingStats().residentBytes
    mesh.seen = true
    mesh.scale = 4096
    renderer.setMeshLevelError(0)
    renderer.setMeshMemoryBudget(base + packed + (decoded - packed) / 2)
    let costSeen = func|renderer = ref renderer, level|()->bool
    {
        let pending = expect renderer.serviceStreaming()
        return level.ready or not pending
    }

    Threading.waitUntil("a warm classic cut is decoded", costSeen)
    Swag.require(level.bytes == decoded, "the classic cut kept its packed cost after decoding")
    settle(ref renderer)
    Swag.require(mesh.resident == tail and mesh.target == tail and not level.request.isValid())
    Swag.require(renderer.isStreamingSettled())

    // The plan sets a quarter of the free bytes aside for the clusters of this mesh.
    renderer.setMeshMemoryBudget((base + decoded) * 4 / 3)
    settle(ref renderer)
    Swag.require(mesh.resident == tail - 1)
    Swag.require(renderer.meshStreamingStats().residentBytes == base + decoded)
}
