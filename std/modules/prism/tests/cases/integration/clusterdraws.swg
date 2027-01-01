#global private

using Core, Core.Math

// Returns a renderer of the uploaded `scene` that streams its meshes from the packs it cooks into
// `directory`, culls on the GPU when `gpuCulling` is set, draws its opaque surfaces through the
// visibility buffer when `visibility` is set, and draws without the screen-space passes or
// shadows, with a linear output.
func clusterRenderer(gpu: IDevice, scene: *const Scene, directory: string, gpuCulling: bool, levelError: f32, visibility = false, deferMaterialPipelines = false)->Renderer
{
    var result = expect Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0}, deferMaterialPipelines: deferMaterialPipelines})
    result.settings.toneMapper       = .Clamp
    result.settings.solarSky.enabled = false
    result.settings.shadows.enabled  = false
    result.settings.gpuCulling       = gpuCulling
    result.settings.visibilityBuffer = visibility
    result.settings.samples          = visibility ? 1 : result.settings.samples
    expect result.upload(scene)
    result.setMeshLevelError(levelError)
    result.setMeshLevelFade(0)
    return result
}

// Draws the waves streamed cluster by cluster through `camera` until `done` holds and a settled
// run of frames loads and releases no cluster, then `settle` more frames, and returns the last
// frame.
func drawClusters(gpu: IDevice, renderer: *Renderer, world: *const RenderWorld, camera: OrbitCamera, target: TargetHandle, settle: u32, done: func(*Renderer)->bool)->Pixel.Image
{
    drawClustersUntil(renderer, world, camera, target, done)
    for _ in settle
    {
        expect renderer.render(world, camera, target, {0, 0, 0, 1})
    }

    return expect Prism.readTarget(gpu, target)
}

// Flattening an axis perpendicular to a plane leaves its triangles and their shading intact.
// Exercise indexed draws and a streamed cluster cut, including mesh tasks where supported.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let target       = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    let camera    = OrbitCamera{target: {0, 0, 0}, distance: 1.5, sceneRadius: 2, pitch: Angle.fromDegrees(75)}
    let clear     = Vector4{0, 0, 0, 1}
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path = writeWavesDocument(ref files, 144, 0)

    for paged in [false, true]
    {
        if paged and not gpu.features().indirectCount
        {
            reportSkippedCase()
            continue
        }

        let scene = expect Scene.load(path.toString(), {deferMeshBuffers: paged})
        var world: RenderWorld
        world.extract(ref scene)
        let instance = world.instanceOf(0)
        var renderer = clusterRenderer(gpu, ref scene, directory.toString(), paged, 0)
        renderer.settings.meshShaders = paged and gpu.features().meshShaders
        renderer.viewState.gpuCulling.cut.cameraGates = false
        if paged
        {
            discard drawClusters(gpu, ref renderer, ref world, camera, target, 4, func(renderer: *Renderer)->bool => renderer.viewState.gpuCulling.buckets.count > 0)
        }
        else
        {
            // Eager geometry also publishes the coarse level asynchronously.
            // Compare the two transforms after the requested detail settles.
            drawClustersUntil(ref renderer, ref world, camera, target, func(renderer: *Renderer)->bool =>
                renderer.primitives[0].indexCount != 0)
        }

        expect renderer.render(ref world, camera, target, clear)
        let expected = expect Prism.readTarget(gpu, target)
        Swag.require(coveredPixels(expected) > 0)
        world.setTransform(instance, Matrix4x4.createScale({1, 0, 1}))
        expect renderer.render(ref world, camera, target, clear)
        let planar = expect Prism.readTarget(gpu, target)
        Swag.require(planar.pixels.toSlice() == expected.pixels.toSlice(), "collapsing the perpendicular axis changed a plane")
        if paged
        {
            Swag.require(cameraCutDraws(gpu, ref renderer).clusters > 0, "the GPU cut did not draw the singular placement")
        }

        world.setTransform(instance, Matrix4x4.createScale({0, 0, 0}))
        expect renderer.render(ref world, camera, target, clear)
        let point = expect Prism.readTarget(gpu, target)
        Swag.require(coveredPixels(point) == 0, "a fully collapsed placement drew pixels")
    }

    Swag.require(device.stats().validationMessages == 0)
}

// A warm pack can already draw its CPU-selected pages while the first classic level is
// still merging. Exercise the camera, picking and the shadow passes in that interval.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let target       = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    let clear     = Vector4{0, 0, 0, 1}
    let camera    = OrbitCamera{target: {0, 0, 0}, distance: 1.5, sceneRadius: 2, pitch: Angle.fromDegrees(60)}
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 144, 0.06)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)
    discard world.addLight({kind: .Directional, intensity: 2},
                           Matrix4x4.createLookAt({0, 0, 0}, {0.4, -1, 0.2}, {0, 1, 0}).inverted())

    var renderer = clusterRenderer(gpu, ref scene, directory.toString(), false, 1)
    let expected = drawClusters(gpu, ref renderer, ref world, camera, target, 4, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().drawnRegions > 0 and
                                                                                                                    renderer.primitives[0].indexCount != 0)
    Swag.require(coveredPixels(expected) > 0)
    let hit = expect renderer.pickPixel(ref world, camera, 96, 96, 48, 48)
    Swag.require(hit.isValid(), "the settled cut has no surface at the pick pixel")

    // Keep the resident pages and suspend conventional residency at its pre-merge state.
    let streaming = unwrap renderer.meshStreaming
    let mesh      = ref streaming.meshes[streaming.byPrimitive[0]]
    renderer.releaseLevels(0)
    mesh.resident = cast(u32, mesh.levels.count)
    mesh.stage    = .Whole
    expect renderer.render(ref world, camera, target, clear)
    let early = expect Prism.readTarget(gpu, target)
    Swag.require(renderer.primitives[0].indexCount == 0)
    Swag.require(renderer.meshStreamingStats().drawnRegions > 0, "camera dropped the resident CPU cut")
    Swag.require(early.pixels.toSlice() == expected.pixels.toSlice(), "early pages changed camera coverage or shading")
    let earlyHit = expect renderer.pickPixel(ref world, camera, 96, 96, 48, 48)
    Swag.require(earlyHit.instance == hit.instance and earlyHit.depth == hit.depth, "picking dropped the resident CPU cut")

    renderer.settings.shadows.enabled = true
    renderer.setMeshShadowLevelError(1)
    for _ in 3
    {
        expect renderer.render(ref world, camera, target, clear)
    }

    Swag.require(renderer.primitives[0].indexCount == 0)
    Swag.require(renderer.meshStreamingStats().shadowTriangles > 0, "shadow views dropped all resident page casters")
    Swag.require(device.stats().validationMessages == 0)
}

// Both windings share a Vulkan pipeline. Holding its publication must keep
// a classic draw for each placement, then restore both paged draws together.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let target       = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    let clear     = Vector4{0, 0, 0, 1}
    let camera    = OrbitCamera{target: {1, 0, 0}, distance: 0.25, sceneRadius: 2, pitch: Angle.fromDegrees(75)}
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 144, 0)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)
    let mirror = Matrix4x4.createScale({-1, 1, 1}).multiplied(Matrix4x4.createTranslation({2, 0, 0}))
    discard world.add(0, mirror)

    for route in 3
    {
        let onGpu = route != 0
        if onGpu and not gpu.features().indirectCount
        {
            reportSkippedCase()
            continue
        }

        var renderer = clusterRenderer(gpu, ref scene, directory.toString(), onGpu, 0, deferMaterialPipelines: true)
        renderer.settings.meshShaders  = false
        renderer.settings.gpuOcclusion = false
        device.waitForShaderCooks()
        device.publishCompletedPipelines()
        discard drawClusters(gpu, ref renderer, ref world, camera, target, 4, func(renderer: *Renderer)->bool => renderer.primitives[0].indexCount != 0 and
                                                                                                                 (renderer.meshStreamingStats().drawnRegions > 0 or renderer.viewState.gpuCulling.seeded))

        // The clusters may settle before the materials they draw with are cooked.
        device.waitForShaderCooks()
        device.publishCompletedPipelines()
        expect renderer.render(ref world, camera, target, clear)
        let expected = expect Prism.readTarget(gpu, target)
        let covered  = coveredPixels(expected)
        Swag.require(covered > 0)
        if onGpu
        {
            Swag.require(cameraDrawsOf(ref renderer, 0) == 0 and cameraCutDraws(gpu, ref renderer).clusters > 0)
        }

        let primitive = ref renderer.primitives[0]
        discard expect renderer.pipelineFor(primitive, .Opaque, false, false)
        discard expect renderer.pipelineFor(primitive, .Depth, false, false)
        let paged = expect renderer.pipelineFor(primitive, .Depth, false, false, paged: true)
        device.waitForShaderCooks()
        device.publishCompletedPipelines()
        renderer.finishFrames()
        if route == 2
        {
            // With no seed snapshot, the normal camera list queues its cuts on the GPU.
            for ref slot in renderer.frameSlots
            {
                slot.seeds.count = 0
            }
        }

        let handle    = renderer.pipelines.handle(paged)
        let reflected = expect renderer.pipelineFor(primitive, .Depth, true, false, paged: true)
        Swag.require(reflected != paged and renderer.pipelines.canonicalIndex(reflected) == paged)
        scope
        {
            Swag.require(expect renderer.materialPipelineReady(paged, ref renderer.pipelines))
            let layout = expect Gpu.Diagnostics.withholdPipelineLayout(device, handle)
            defer expect Gpu.Diagnostics.restorePipelineLayout(device, handle, layout)

            let before = device.stats()
            expect renderer.render(ref world, camera, target, clear)
            let fallback = expect Prism.readTarget(gpu, target)
            let frame    = ref renderer.frameSlots[renderer.frameSlot]
            var classic: [2] u32
            for key in frame.keys
            {
                let row   = key & Renderer.DrawIndexMask
                let level = frame.pipelines[row].level
                Swag.require(level == NoLevel or not renderer.meshLevels[level].packed)
                classic[world.mirrored[frame.items[row].instance] ? 1 : 0] += 1
            }

            Swag.require(classic[0] == 1 and classic[1] == 1)
            if onGpu
            {
                Swag.require(cameraCutDraws(gpu, ref renderer).clusters == 0)
            }
            else
            {
                Swag.require(renderer.meshStreamingStats().drawnRegions == 0)
            }

            Swag.require(coveredPixels(fallback) == covered, "the pending paged pipeline changed coverage")
            let after = device.stats()
            Swag.require(after.blockingCompiles == before.blockingCompiles and after.awaitedPipelines == before.awaitedPipelines)
        }

        expect renderer.render(ref world, camera, target, clear)
        let recovered = expect Prism.readTarget(gpu, target)
        Swag.require(recovered.pixels.toSlice() == expected.pixels.toSlice())
        if onGpu
        {
            Swag.require(cameraDrawsOf(ref renderer, 0) == 0 and cameraCutDraws(gpu, ref renderer).clusters > 0)
        }
        else
        {
            Swag.require(renderer.meshStreamingStats().drawnRegions > 0)
        }
    }
}

// The camera's clusters cut on the GPU and drawn by indirect draws from the page pool cover the
// same pixels as those the CPU cuts and draws one by one, from up close at full detail and from
// afar, where the cut mixes levels and the GPU decides against the classic level from the
// indices it counted in earlier frames. The clusters stream from the demand the GPU's cut reads
// back, which the CPU no longer measures.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().indirectCount
    {
        Console.printf("cluster draws: no indirect draws with a count, nothing to compare\n")
        return
    }

    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 144, 0.025)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)

    let cameras: [2] OrbitCamera = [{target: {0, 0, 0}, distance: 0.12, sceneRadius: 2, pitch: Angle.fromDegrees(75)},
                                    {target: {0, 0, 0}, distance: 1.5, sceneRadius: 2, pitch: Angle.fromDegrees(40)}]
    let errors: [2] f32 = [0, 1]
    var drawn           = 0_u64
    var resident        = 0_u64
    var measured        = 0_u64
    for camera, index in cameras
    {
        var cpu      = clusterRenderer(gpu, ref scene, directory.toString(), false, errors[index])
        let expected = drawClusters(gpu, ref cpu, ref world, camera, target, 4, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().drawnRegions > 0)
        let regions  = cpu.meshStreamingStats().drawnRegions
        Swag.require(regions > 0, "the CPU draws no cluster: the test shows nothing")

        var onGpu   = clusterRenderer(gpu, ref scene, directory.toString(), true, errors[index])
        let image   = drawClusters(gpu, ref onGpu, ref world, camera, target, 4, func(renderer: *Renderer)->bool => renderer.viewState.gpuCulling.buckets.count > 0)
        let culling = ref onGpu.viewState.gpuCulling
        Swag.require(culling.clusters and culling.buckets.count > 0, "the GPU cuts no cluster")
        Swag.require(onGpu.meshStreamingStats().drawnRegions == 0, "the CPU still draws clusters")
        Swag.require(culling.demanding.count > 0, "the CPU still measures the clusters the GPU cuts")
        Swag.require(culling.seeded and culling.cut.constants.viewCount == 0, "the CPU still queues the camera's view of the cut")
        Swag.require(image.pixels.toSlice() == expected.pixels.toSlice(), "the clusters the GPU draws differ from those the CPU draws")
        drawn    += regions
        resident += onGpu.meshStreamingStats().residentRegions
        measured += cpu.meshStreamingStats().residentRegions
    }

    Console.printf("cluster draws: % clusters drawn by the CPU, the same pixels from the GPU's cut; % clusters resident from the GPU's demand, % from the CPU's\n", drawn, resident, measured)
}

// Returns how many pixels of `a` and `b` differ, and the largest difference of one channel.
func pixelDifference(a, b: Pixel.Image)->struct {pixels: u32, largest: s32}
{
    var result: #returntype
    for y in a.height
    {
        for x in a.width
        {
            let left  = a.pixelColor(x, y)
            let right = b.pixelColor(x, y)
            let red   = Math.abs(cast(s32, left.r) - right.r)
            let green = Math.abs(cast(s32, left.g) - right.g)
            let blue  = Math.abs(cast(s32, left.b) - right.b)
            let most  = Math.max(red, Math.max(green, blue))
            if most
            {
                result.pixels  += 1
                result.largest = Math.max(result.largest, most)
            }
        }
    }

    return result
}

// Through the visibility buffer, the clusters the GPU cuts are drawn into the buffer and resolved
// there, from up close and from afar: the frame matches the one whose clusters the CPU cuts and
// draws one by one through the same buffer, and the forward frame of the GPU's cut. With their
// small triangles rasterized in compute, the cut's clusters leave the visibility pass for the
// software rasterization and its hardware tail, and the frame stays the same.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().indirectCount or not gpu.features().primitiveIds
    {
        Console.printf("cluster draws through the visibility buffer: no indirect draws with a count or primitive identifiers\n")
        return
    }

    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 144, 0.025)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)

    let cameras: [2] OrbitCamera = [{target: {0, 0, 0}, distance: 0.12, sceneRadius: 2, pitch: Angle.fromDegrees(75)},
                                    {target: {0, 0, 0}, distance: 1.5, sceneRadius: 2, pitch: Angle.fromDegrees(40)}]
    let errors: [2] f32 = [0, 1]
    let gpuCut = func(renderer: *Renderer)->bool => renderer.viewState.gpuCulling.buckets.count > 0
    for camera, index in cameras
    {
        var cpu      = clusterRenderer(gpu, ref scene, directory.toString(), false, errors[index], true)
        let expected = drawClusters(gpu, ref cpu, ref world, camera, target, 4, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().drawnRegions > 0)
        Swag.require(cpu.meshStreamingStats().drawnRegions > 0, "the CPU draws no cluster: the test shows nothing")

        var forward = clusterRenderer(gpu, ref scene, directory.toString(), true, errors[index])
        forward.settings.samples = 1
        let shaded = drawClusters(gpu, ref forward, ref world, camera, target, 4, gpuCut)

        var onGpu   = clusterRenderer(gpu, ref scene, directory.toString(), true, errors[index], true)
        let image   = drawClusters(gpu, ref onGpu, ref world, camera, target, 4, gpuCut)
        let culling = ref onGpu.viewState.gpuCulling
        Swag.require(culling.clusters and culling.buckets.count > 0, "the GPU cuts no cluster through the visibility buffer")
        Swag.require(livePasses(ref onGpu, "visibility") == 1 and livePasses(ref onGpu, "depth prepass") == 0)
        let last = culling.buckets.back()
        Swag.require(culling.entries == last.entry + last.capacity, "the visibility identifiers do not cover the last cluster bucket")
        for bucket in culling.buckets where bucket.level == NoLevel
        {
            Swag.require(bucket.resolve != PipelineCache.Missing, "a bucket of clusters is not resolved")
        }

        let againstCpu     = pixelDifference(expected, image)
        let againstForward = pixelDifference(shaded, image)
        Console.printf("cluster draws through the visibility buffer, camera %: % pixels differ from the CPU's cut by at most % codes, % from the forward frame by at most %\n",
                       index,
                       againstCpu.pixels,
                       againstCpu.largest,
                       againstForward.pixels,
                       againstForward.largest)
        Swag.require(againstCpu.largest <= 4 and againstCpu.pixels * 200 <= 96 * 96)
        Swag.require(againstForward.largest <= 4 and againstForward.pixels * 200 <= 96 * 96)

        let features = gpu.features()
        if features.maxColorImages >= 4 and ScreenSpaceLighting.supports(features)
        {
            // Exercise the indexed page stream, including draws starting partway through a page.
            onGpu.settings.meshShaders         = false
            onGpu.settings.screenSpace.enabled = true
            onGpu.settings.visibilityBuffer    = false
            let reference = drawClusters(gpu, ref onGpu, ref world, camera, target, 4, gpuCut)
            onGpu.settings.visibilityBuffer = true
            let joint = drawClusters(gpu, ref onGpu, ref world, camera, target, 4, gpuCut)
            Swag.require(onGpu.visibilityInGBuffer and livePasses(ref onGpu, "visibility") == 0)
            Swag.require(livePasses(ref onGpu, "visibility classify") == 1)
            let difference = pixelDifference(reference, joint)
            Swag.require(difference.largest <= 4 and difference.pixels * 200 <= 96 * 96)
        }

        if not features.fragmentInt64Atomics or not features.compute
        {
            continue
        }

        var software = clusterRenderer(gpu, ref scene, directory.toString(), true, errors[index], true)
        software.settings.softwareRaster = true
        let rasterized = drawClusters(gpu, ref software, ref world, camera, target, 4, gpuCut)
        let cut        = ref software.viewState.gpuCulling
        var computed   = 0_u64
        var clusters   = 0_u64
        for bucket in cut.buckets where bucket.level == NoLevel
        {
            clusters += 1
            computed += bucket.software ? 1 : 0
        }

        let againstHardware = pixelDifference(image, rasterized)
        Console.printf("cluster draws rasterized in compute, camera %: % of % buckets of clusters in compute, % pixels differ from the hardware buffer by at most % codes\n",
                       index,
                       computed,
                       clusters,
                       againstHardware.pixels,
                       againstHardware.largest)
        Swag.require(cut.clusters and computed > 0 and computed == clusters)
        Swag.require(livePasses(ref software, "visibility raster") == 1 and livePasses(ref software, "visibility merge") == 1)
        Swag.require(againstHardware.pixels == 0)
    }
}

// Returns the camera draws of `renderer`'s last frame that draw primitive `primitive`.
func cameraDrawsOf(renderer: *const Renderer, primitive: u32)->u64
{
    let frame  = ref renderer.frameSlots[renderer.frameSlot]
    var result = 0_u64
    for key in frame.keys where frame.items[key & Renderer.DrawIndexMask].primitive == primitive
    {
        result += 1
    }

    return result
}

// A grid of instances of a deep hierarchy, seen from afar, is cut on the GPU from the instances
// its culling keeps (std.prism.098): no camera draw of the streamed primitive reaches the CPU, the
// CPU queues no view of the cut, and the frame matches the one whose clusters the CPU cuts and
// draws instance by instance. The traversal of each view visits only the groups it refines and
// the groups below them, a small share of the groups of every instance in view.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().indirectCount
    {
        Console.printf("seeded cluster cut: no indirect draws with a count, nothing to compare\n")
        return
    }

    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 144, 0.025)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)

    // 12 rows and columns of instances 3 units apart, none over the first one.
    for row in 12
    {
        for column in 12
        {
            let x = cast(f32, column) * 3 - 16.5
            let z = cast(f32, row) * 3 - 16.5
            discard world.add(0, Matrix4x4.createTranslation({x, 0, z}))
        }
    }

    let camera   = OrbitCamera{target: {0, 0, 0}, distance: 24, sceneRadius: 40, pitch: Angle.fromDegrees(35)}
    var cpu      = clusterRenderer(gpu, ref scene, directory.toString(), false, 1)
    let expected = drawClusters(gpu, ref cpu, ref world, camera, target, 4, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().drawnRegions > 0)
    let regions  = cpu.meshStreamingStats().drawnRegions
    Swag.require(regions > 0, "the CPU draws no cluster: the test shows nothing")

    var onGpu   = clusterRenderer(gpu, ref scene, directory.toString(), true, 1)
    let image   = drawClusters(gpu, ref onGpu, ref world, camera, target, 4, func(renderer: *Renderer)->bool => renderer.viewState.gpuCulling.buckets.count > 0)
    let culling = ref onGpu.viewState.gpuCulling
    Swag.require(culling.clusters and culling.seeded and culling.buckets.count > 0, "the instance culling seeds no view of the cut")
    Swag.require(culling.cut.constants.viewCount == 0, "the CPU queues views of the cut")
    Swag.require(cameraDrawsOf(ref onGpu, 0) == 0, "camera draws of the seeded primitive reach the CPU")
    Swag.require(image.pixels.toSlice() == expected.pixels.toSlice(), "the clusters the seeded views draw differ from those the CPU draws")

    let streaming = unwrap onGpu.meshStreaming
    let groups    = streaming.meshes[streaming.byPrimitive[0]].clusters.groups.count
    let total     = groups * world.instanceCount()
    Console.printf("seeded cluster cut: % instances of % groups, % groups visited, % clusters the CPU draws\n", world.instanceCount(), groups, culling.cut.visited, regions)
    Swag.require(culling.cut.visited >= world.instanceCount() / 2, "the views of the instances in view visit no group")
    Swag.require(culling.cut.visited * 8 < total, "the traversal visits the groups of the hierarchies rather than those the views refine")
}

// If only the first cut fits in a storage binding, the seeded placements
// still draw all their visible geometry in that phase.
#[Swag.TestTag("integration.renderer.vulkan.clusterbudget")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().indirectCount or not gpu.features().storageTextures or not gpu.features().sampledDepth
    {
        reportSkippedCase()
        return
    }

    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 144, 0.025)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)
    for row in 12
    {
        for column in 12
        {
            let x = cast(f32, column) * 3 - 16.5
            let z = cast(f32, row) * 3 - 16.5
            discard world.add(0, Matrix4x4.createTranslation({x, 0, z}))
        }
    }

    let camera = OrbitCamera{target: {0, 0, 0}, distance: 24, sceneRadius: 40, pitch: Angle.fromDegrees(35)}
    var renderer = clusterRenderer(gpu, ref scene, directory.toString(), true, 1)
    renderer.settings.samples      = 1
    renderer.settings.gpuOcclusion = false
    drawClustersUntil(ref renderer, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.viewState.gpuCulling.buckets.count > 0)
    let culling = ref renderer.viewState.gpuCulling
    culling.cut.cameraGates = false
    renderer.settings.gpuOcclusion = true
    for _ in 4
    {
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    }

    let expected = expect Prism.readTarget(gpu, target)
    Swag.require(culling.clusters and culling.seeded and culling.occludes)
    Swag.require(coveredPixels(expected) > 0)
    let twoPhase = cast(u64, culling.cut.constants.testBase)
    let previousLimit = gpu.features().maxStorageBufferBytes
    let reducedLimit = (twoPhase - 1) * #sizeof(u32)
    Swag.require(reducedLimit < previousLimit)
    Gpu.Diagnostics.setStorageBufferLimit(device, reducedLimit)
    defer Gpu.Diagnostics.setStorageBufferLimit(device, previousLimit)

    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let single = expect Prism.readTarget(gpu, target)
    Swag.require(culling.clusters and culling.seeded and not culling.occludes)
    Swag.require(livePasses(ref renderer, "cluster occlusion") == 0)
    Swag.require(single.pixels.toSlice() == expected.pixels.toSlice())
    Console.printf("cluster occlusion budget: % bytes permit one phase, covering % pixels\n", reducedLimit, coveredPixels(single))

    Gpu.Diagnostics.setStorageBufferLimit(device, previousLimit)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let restored = expect Prism.readTarget(gpu, target)
    Swag.require(culling.occludes and livePasses(ref renderer, "cluster occlusion") == 1)
    Swag.require(restored.pixels.toSlice() == expected.pixels.toSlice())
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

// Occupied pool chunks with no page of this primitive need table entries but
// no indirect draws. Adding many of them leaves the seeded camera cut intact.
#[Swag.TestTag("integration.renderer.vulkan.clusterchunks")]
#test
{
    const OtherChunks = 16_u32
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().indirectCount
    {
        reportSkippedCase()
        return
    }

    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 144, 0.025)
    var scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    let world = clusterGrid(ref scene)

    let camera = OrbitCamera{target: {0, 0, 0}, distance: 24, sceneRadius: 40, pitch: Angle.fromDegrees(35)}
    var renderer = clusterRenderer(gpu, ref scene, directory.toString(), true, 1)
    renderer.settings.gpuOcclusion = false
    drawClustersUntil(ref renderer, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.viewState.gpuCulling.buckets.count > 0)
    let culling = ref renderer.viewState.gpuCulling
    culling.cut.cameraGates = false
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let expected = expect Prism.readTarget(gpu, target)
    Swag.require(culling.clusters and culling.seeded and coveredPixels(expected) > 0)
    let before = culling.cut.frames[culling.cut.current].used
    let active = culling.buckets.count
    let first  = renderer.clusterPages.chunks.count
    Swag.require(active > 0)

    // Model chunks held by other meshes, which the camera has no way to draw.
    for _ in OtherChunks
    {
        let buffer     = expect gpu.createBuffer({size: 64, usage: .Storage | .Index}, [])
        let descriptor = expect gpu.createBufferDescriptor(buffer, 0, 0)
        renderer.clusterPages.chunks.add({words: buffer, storage: descriptor, pages: 1})
    }

    let previousLimit = gpu.features().maxStorageBufferBytes
    Gpu.Diagnostics.setStorageBufferLimit(device, Math.min(previousLimit, 1024_u64 * 1024))
    defer Gpu.Diagnostics.setStorageBufferLimit(device, previousLimit)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let image = expect Prism.readTarget(gpu, target)
    let after = culling.cut.frames[culling.cut.current].used
    Console.printf("cluster chunks: % camera buckets in % pool chunks, % to % bytes with % foreign chunks\n",
                   culling.buckets.count, first, before * #sizeof(u32), after * #sizeof(u32), OtherChunks)
    Swag.require(culling.buckets.count == active)
    Swag.require(after == before + OtherChunks * (1 + GpuClusterCut.MeshTaskWords))
    Swag.require(image.pixels.toSlice() == expected.pixels.toSlice())
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

// A box of six dense faces whose back faces are culled, cut on the GPU from its instance's seeds:
// a narrow field keeps the finest visible cut cheaper than the full flat faces. The normal
// cones reject the back-facing clusters
// and the frame matches the one whose clusters the CPU cuts and draws one by one, every cluster
// in view drawn.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().indirectCount
    {
        Console.printf("cluster cones: no indirect draws with a count, nothing to compare\n")
        return
    }

    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let faces: [6] DocumentFace = [{{1, 0, 0}, {0, 0, 1}, {0, 1, 0}, 0},
                                   {{-1, 0, 0}, {0, 1, 0}, {0, 0, 1}, 0},
                                   {{0, 1, 0}, {1, 0, 0}, {0, 0, 1}, 0},
                                   {{0, -1, 0}, {0, 0, 1}, {1, 0, 0}, 0},
                                   {{0, 0, 1}, {0, 1, 0}, {1, 0, 0}, 0},
                                   {{0, 0, -1}, {1, 0, 0}, {0, 1, 0}, 0}]
    let materials: [1] string = ["{\"pbrMetallicRoughness\": {\"baseColorFactor\": [0.8, 0.6, 0.4, 1], \"metallicFactor\": 0, \"roughnessFactor\": 1}}"]
    let path  = writeFacesDocument(ref files, faces, 32, materials)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world:     RenderWorld
    world.extract(ref scene)

    let camera = OrbitCamera{target: {0, 0, 0}, distance: 5, sceneRadius: 3, verticalFov: Angle.fromDegrees(8)}
    var cpu    = clusterRenderer(gpu, ref scene, directory.toString(), false, 0)
    cpu.settings.meshShaders = false
    let expected = drawClusters(gpu, ref cpu, ref world, camera, target, 4, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().drawnRegions > 0)
    Swag.require(cpu.meshStreamingStats().drawnRegions > 0, "the CPU draws no cluster: the test shows nothing")

    var onGpu = clusterRenderer(gpu, ref scene, directory.toString(), true, 0)
    onGpu.settings.meshShaders = false
    // Test the cones independently of earlier depth rejection.
    onGpu.settings.gpuOcclusion = false
    let image   = drawClusters(gpu, ref onGpu, ref world, camera, target, 4, func(renderer: *Renderer)->bool => renderer.viewState.gpuCulling.buckets.count > 0)
    let culling = ref onGpu.viewState.gpuCulling
    let draws = cameraCutDraws(gpu, ref onGpu)
    Console.printf("cluster cones: % clusters in view facing away from the camera left out, % drawn by the CPU\n", draws.faced, cpu.meshStreamingStats().drawnRegions)
    Swag.require(culling.clusters and culling.seeded, "the instance culling seeds no view of the cut")
    Swag.require(draws.faced >= 3, "the back-facing clusters in view are drawn")
    Swag.require(image.pixels.toSlice() == expected.pixels.toSlice(), "the clusters the cones leave out show")
}

// Draws `views` of `world` in batches until the streaming of `renderer` stays settled.
func settleViews(renderer: *Renderer, world: *RenderWorld, views: [..] const RenderView)
{
    var idle = 0_u32
    let draw = func|renderer, world, views = ref views, ref idle|()->bool
    {
        expect renderer.renderViews(world, deref views)
        idle = renderer.isStreamingSettled() ? idle + 1 : 0
        return idle >= renderer.frames.count() + 4
    }

    Threading.waitUntil("the streamed primitives of the views settle", draw)
}

// Two views of a grid of instances drawn in one batch (std.prism.098): the instance culling of
// each view seeds the views of its cut, from the seeds the batch decides once, so the CPU queues
// no view of the cut, and each view draws the pixels the CPU draws for its camera alone.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().indirectCount
    {
        Console.printf("seeded multi-view cut: no indirect draws with a count, nothing to compare\n")
        return
    }

    let first  = expect gpu.createTarget({width: 96, height: 96})
    let second = expect gpu.createTarget({width: 96, height: 96})
    defer
    {
        gpu.destroyTarget(second)
        gpu.destroyTarget(first)
    }

    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 144, 0.025)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)
    for row in 12
    {
        for column in 12
        {
            let x = cast(f32, column) * 3 - 16.5
            let z = cast(f32, row) * 3 - 16.5
            discard world.add(0, Matrix4x4.createTranslation({x, 0, z}))
        }
    }

    let cameras: [2] OrbitCamera = [{target: {0, 0, 0}, distance: 24, sceneRadius: 40, pitch: Angle.fromDegrees(35)},
                                    {target: {6, 0, -6}, distance: 12, sceneRadius: 40, yaw: Angle.fromDegrees(120), pitch: Angle.fromDegrees(50)}]
    let targets:  [2] TargetHandle = [first, second]
    var expected: [2] Pixel.Image
    for camera, index in cameras
    {
        var cpu = clusterRenderer(gpu, ref scene, directory.toString(), false, 1)
        expected[index] = drawClusters(gpu, ref cpu, ref world, camera, targets[index], 4, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().drawnRegions > 0)
        Swag.require(cpu.meshStreamingStats().drawnRegions > 0, "the CPU draws no cluster: the test shows nothing")
    }

    var onGpu = clusterRenderer(gpu, ref scene, directory.toString(), true, 1)
    let views: [2] RenderView = [{view: onGpu.createView(), camera: cameras[0], target: first, settings: onGpu.settings, background: {0, 0, 0, 1}},
                                 {view: onGpu.createView(), camera: cameras[1], target: second, settings: onGpu.settings, background: {0, 0, 0, 1}}]
    defer
    {
        onGpu.destroyView(views[1].view)
        onGpu.destroyView(views[0].view)
    }

    // The batch draws until a settled run of frames loads and releases no cluster: the demand of
    // the GPU's cut comes back a few frames late.
    let wait = func|onGpu = ref onGpu, world = ref world, views = ref views|()->bool
    {
        let before = onGpu.meshStreamingStats()
        settleViews(onGpu, world, deref views)
        settleViews(onGpu, world, deref views)
        let after = onGpu.meshStreamingStats()
        return after.loadedRegions == before.loadedRegions and after.releasedRegions == before.releasedRegions
    }

    Threading.waitUntil("a settled batch of views loads and releases no cluster", wait)
    var visited = 0_u32
    for view, index in views
    {
        let culling = ref (unwrap onGpu.stateOf(view.view)).gpuCulling
        Swag.require(culling.clusters and culling.seeded, "the instance culling of a view seeds no view of the cut")
        Swag.require(culling.cut.constants.viewCount == 0, "the CPU queues views of the cut")
        let image = expect Prism.readTarget(gpu, targets[index])
        Swag.require(image.pixels.toSlice() == expected[index].pixels.toSlice(), "a view of the batch draws other clusters than the CPU for its camera")
        visited += culling.cut.visited
    }

    Console.printf("seeded multi-view cut: 2 views of % instances, % groups visited, the same pixels as the CPU for each camera\n", world.instanceCount(), visited)
}

// A full classic mesh can be resident while a moving camera still waits for
// the pages of a different part of the same surface.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().indirectCount
    {
        reportSkippedCase()
        return
    }

    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 144, 0.025)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var renderer = clusterRenderer(gpu, ref scene, directory.toString(), true, 0)
    var camera   = OrbitCamera{target: {-0.6, 0, 0}, distance: 0.12, sceneRadius: 2, pitch: Angle.fromDegrees(75)}
    let ready    = func(r: *Renderer)->bool => r.viewState.gpuCulling.seeded and r.viewState.gpuCulling.buckets.count > 0
    discard drawClusters(gpu, ref renderer, ref world, camera, target, 4, ready)
    let before = cameraCutDraws(gpu, ref renderer)
    Swag.require(before.clusters > 0 and before.classic == 0)

    camera.target.x = 0.6
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let first   = expect Prism.readTarget(gpu, target)
    let waiting = cameraCutDraws(gpu, ref renderer)
    Swag.require(waiting.classic == 0 and waiting.clusters > 0, "missing detail must draw resident ancestors")

    let settled = drawClusters(gpu, ref renderer, ref world, camera, target, 4, ready)
    let after   = cameraCutDraws(gpu, ref renderer)
    Swag.require(after.clusters > waiting.clusters and after.classic == 0, "the resident cut did not refine")
    Swag.require(coveredPixels(first) > 0 and coveredPixels(settled) > 0)
}

// Returns a world of `scene` with 144 more instances of its first mesh in 12 rows and columns 3
// units apart, none over the first one.
func clusterGrid(scene: *Scene)->RenderWorld
{
    var result: RenderWorld
    result.extract(scene)
    for row in 12
    {
        for column in 12
        {
            let x = cast(f32, column) * 3 - 16.5
            let z = cast(f32, row) * 3 - 16.5
            discard result.add(0, Matrix4x4.createTranslation({x, 0, z}))
        }
    }

    return result
}

// Returns the seeds and the words of the camera's values the current frame of `renderer` holds.
func cameraRooms(renderer: *const Renderer)->struct {seeds: u64, words: u64}
{
    let cut = ref renderer.viewState.gpuCulling.cut
    return {cut.frames[cut.current].seedCapacity, cut.frames[cut.current].poolWords}
}

// Returns how many pixels of `image` are not black.
func coveredPixels(image: Pixel.Image)->u32
{
    var result = 0_u32
    for y in image.height
    {
        for x in image.width
        {
            let color = image.pixelColor(x, y)
            if color.r or color.g or color.b
            {
                result += 1
            }
        }
    }

    return result
}

// The camera's seeded instances of a grid seen from afar decide on the GPU between their clusters
// and their classic level (std.prism.098), as the shadow casters do: the instances whose classic
// level is cheaper draw it from the cut's classic buckets, no code of the CPU measures, cuts or
// queues a camera draw of the streamed primitive in a frame, and the frame matches the one whose
// clusters and classic levels the CPU decides instance by instance.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().indirectCount
    {
        Console.printf("gated camera cut: no indirect draws with a count, nothing to compare\n")
        return
    }

    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 144, 0.025)
    var scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world = clusterGrid(ref scene)

    let camera   = OrbitCamera{target: {0, 0, 0}, distance: 24, sceneRadius: 60, pitch: Angle.fromDegrees(35)}
    var cpu      = clusterRenderer(gpu, ref scene, directory.toString(), false, 1)
    let expected = drawClusters(gpu, ref cpu, ref world, camera, target, 4, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().drawnRegions > 0)

    var onGpu  = clusterRenderer(gpu, ref scene, directory.toString(), true, 1)
    let image  = drawClusters(gpu, ref onGpu, ref world, camera, target, 4, func(renderer: *Renderer)->bool => renderer.viewState.gpuCulling.buckets.count > 0)
    let before = onGpu.viewState.gpuCulling.cpuClusterDraws
    for _ in 4
    {
        expect onGpu.render(ref world, camera, target, {0, 0, 0, 1})
    }

    let draws = cameraCutDraws(gpu, ref onGpu)
    Swag.require(onGpu.viewState.gpuCulling.clusters and
                 onGpu.viewState.gpuCulling.seeded and
                 onGpu.viewState.gpuCulling.cut.constants.viewCount == 0,
                 "the instance culling seeds no view of the cut")
    Swag.require(cameraDrawsOf(ref onGpu, 0) == 0, "camera draws of the seeded primitive reach the CPU")
    Swag.require(onGpu.viewState.gpuCulling.cpuClusterDraws == before, "the CPU measures, cuts or queues camera draws of the streamed primitive")
    Swag.require(draws.clusters > 0 and draws.classic == 0 and onGpu.viewState.gpuCulling.classicCameras == 0, "a seeded instance left the hierarchy")
    Swag.require(onGpu.viewState.gpuCulling.overflowCameras == 0 and onGpu.viewState.gpuCulling.overflowSeeds == 0, "a settled frame still lacks room for the camera's clusters")
    Swag.require(image.pixels.toSlice() == expected.pixels.toSlice(), "the gated camera views draw other pixels than the CPU's")
    Console.printf("gated camera cut: % instances, % clusters and % classic instances drawn by the GPU's cut, % CPU cluster draws over 4 frames against % on the CPU, the same pixels as the CPU's\n",
                   world.instanceCount(),
                   draws.clusters,
                   draws.classic,
                   onGpu.viewState.gpuCulling.cpuClusterDraws - before,
                   cpu.viewState.gpuCulling.cpuClusterDraws)
}

// A rejected residency upload leaves the camera's excluded instances to their classic draws.
// The next successful upload may seed them again.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().indirectCount
    {
        reportSkippedCase()
        return
    }

    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path   = writeWavesDocument(ref files, 144, 0.025)
    var scene  = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world  = clusterGrid(ref scene)
    let camera = OrbitCamera{target: {0, 0, 0}, distance: 24, sceneRadius: 60, pitch: Angle.fromDegrees(35)}

    var renderer = clusterRenderer(gpu, ref scene, directory.toString(), true, 1)
    renderer.settings.gpuOcclusion = false
    let image   = drawClusters(gpu, ref renderer, ref world, camera, target, 4, func(renderer: *Renderer)->bool => renderer.viewState.gpuCulling.seeded and renderer.primitives[0].indexCount != 0)
    let covered = coveredPixels(image)
    Swag.require(covered > 0 and cameraDrawsOf(ref renderer, 0) == 0, "the camera must draw from its seed list")

    let buffer = renderer.clusterTables.residency.buffer
    scope
    {
        // Reject the write without submitting an invalid command to Gpu.Vulkan. Its old descriptor
        // is still live, as it would be after a failed transfer.
        renderer.clusterTables.residency.buffer = {}
        defer renderer.clusterTables.residency.buffer = buffer
        renderer.clusterTables.markResidencyUpload(renderer.meshStreaming!.byPrimitive[0])
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    }

    let fallback = expect Prism.readTarget(gpu, target)
    Swag.require(not renderer.viewState.gpuCulling.seeded and not renderer.clusterTables.dirty.isEmpty())
    Swag.require(cameraDrawsOf(ref renderer, 0) > 0 and renderer.meshStreamingStats().drawnRegions == 0,
                 "the camera did not restore the seeded instances as classic draws")
    Swag.require(coveredPixels(fallback) * 10 >= covered * 9, "a rejected residency upload hides visible instances")

    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let recovered = expect Prism.readTarget(gpu, target)
    Swag.require(renderer.viewState.gpuCulling.seeded and renderer.clusterTables.dirty.isEmpty())
    Swag.require(recovered.pixels.toSlice() == image.pixels.toSlice(), "retrying the upload changes the recovered cut")

    // A failed classic level can arrive while only the cluster root is drawable.
    let streaming = unwrap renderer.meshStreaming
    let meshIndex = streaming.byPrimitive[0]
    let oldPack   = streaming.meshes[meshIndex].pack
    renderer.releaseLevels(0)
    streaming.meshes[meshIndex].resident = cast(u32, streaming.meshes[meshIndex].levels.count)
    streaming.levelsFailed(meshIndex)
    Swag.require(renderer.primitives[0].indexCount == 0 and renderer.seedsClusterCut(0))
    Swag.require(streaming.hasDrawableBase(meshIndex, ref renderer.clusterTables),
                 "classic repair concealed a resident GPU root")
    Swag.require(streaming.meshes[meshIndex].stage == .Whole and streaming.meshes[meshIndex].pack == oldPack)

    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let repairing = expect Prism.readTarget(gpu, target)
    Swag.require(renderer.viewState.gpuCulling.seeded)
    Swag.require(coveredPixels(repairing) * 10 >= covered * 9, "a repair frame lost the cluster cut")

    drawMeshesUntil(ref renderer, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.primitives[0].indexCount > 0)
    Swag.require(streaming.meshes[meshIndex].pack and streaming.meshes[meshIndex].pack != oldPack,
                 "classic repair did not reopen the replacement pack")
    Swag.require(renderer.seedsClusterCut(0) and device.stats().validationMessages == 0)
}

// Leaving a classic upload pending must report a missing base wherever the current
// view cannot draw the resident root, even if another view draws that same mesh.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    func measure(gpu: IDevice, renderer: *Renderer, world: *const RenderWorld, views: [..] const RenderView)->u32
    {
        // Let the GPU demand readback replace the sample from the previous view batch.
        for _ in 2 * renderer.frames.count() + 3
        {
            expect renderer.renderViews(world, views)
            for view in views
            {
                discard expect Prism.readTarget(gpu, view.target)
            }
        }

        let memory = renderer.memoryReport()
        Swag.require(memory.meshVisible == 1)
        return memory.meshMissing
    }

    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().indirectCount
    {
        reportSkippedCase()
        return
    }

    let gpuTarget = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(gpuTarget)
    let cpuTarget = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(cpuTarget)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 144, 0.06)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)
    let crop = OrbitCamera{target: {0, 0, 0}, distance: 0.12, sceneRadius: 2, pitch: Angle.fromDegrees(75)}
    var full: OrbitCamera
    full.fit(scene.bounds())
    full.pitch = crop.pitch
    full.distance *= 1.3

    var renderer = clusterRenderer(gpu, ref scene, directory.toString(), true, 0, deferMaterialPipelines: true)
    renderer.settings.gpuOcclusion = false
    renderer.settings.mode = .Neutral
    discard drawClusters(gpu, ref renderer, ref world, crop, gpuTarget, 4,
                         func(r: *Renderer)->bool => r.seedsClusterCut(0) and r.primitives[0].indexCount != 0)
    device.waitForShaderCooks()
    device.publishCompletedPipelines()
    let primitive = ref renderer.primitives[0]
    let paged = expect renderer.pipelineFor(primitive, .Depth, false, false, paged: true)
    Swag.require(expect renderer.materialPipelineReady(paged, ref renderer.pipelines))

    let streaming = unwrap renderer.meshStreaming
    let mesh = ref streaming.meshes[streaming.byPrimitive[0]]
    renderer.setMeshPriority(0, 0)
    renderer.releaseLevels(0)
    mesh.resident = cast(u32, mesh.levels.count)
    Swag.require(primitive.indexCount == 0 and renderer.seedsClusterCut(0))

    var cpuSettings = renderer.settings
    cpuSettings.gpuCulling = false
    var views: [2] RenderView = [
        {view: renderer.createView(), camera: crop, target: gpuTarget, settings: renderer.settings},
        {view: renderer.createView(), camera: full, target: cpuTarget, settings: cpuSettings}]
    Swag.require(measure(gpu, ref renderer, ref world, views[0 until 1]) == 0)
    Swag.require(coveredPixels(expect Prism.readTarget(gpu, gpuTarget)) > 0)

    Swag.require(measure(gpu, ref renderer, ref world, views) == 0,
                 "the full CPU view should draw the resident root without a classic level")
    Swag.require(coveredPixels(expect Prism.readTarget(gpu, gpuTarget)) > 0)
    Swag.require(coveredPixels(expect Prism.readTarget(gpu, cpuTarget)) > 0)

    // The CPU can draw the same pages when its camera needs a smaller part of the mesh.
    views[1].camera = crop
    Swag.require(measure(gpu, ref renderer, ref world, views[1 to]) == 0)
    Swag.require(coveredPixels(expect Prism.readTarget(gpu, cpuTarget)) > 0)

    let handle = renderer.pipelines.handle(paged)
    scope
    {
        let layout = expect Gpu.Diagnostics.withholdPipelineLayout(device, handle)
        defer expect Gpu.Diagnostics.restorePipelineLayout(device, handle, layout)
        Swag.require(measure(gpu, ref renderer, ref world, views[0 until 1]) == 1,
                     "the root counts as drawable while its paged pipeline is pending")
        Swag.require(coveredPixels(expect Prism.readTarget(gpu, gpuTarget)) == 0)
    }

    Swag.require(measure(gpu, ref renderer, ref world, views[0 until 1]) == 0)
    Swag.require(coveredPixels(expect Prism.readTarget(gpu, gpuTarget)) > 0)
    Swag.require(primitive.indexCount == 0 and device.stats().validationMessages == 0)
}

// Through the visibility buffer, the camera's seeded instances of the grid decide on the GPU
// between their clusters and their classic level too (std.prism.098): the classic buckets enter
// the buffer as the CPU's draws of a level do, and the resolve shades them, from the storage
// entries of the level and the first index of their records, as it shades the clusters: the
// forward pass shades no pixel. No code of the CPU measures, cuts or queues a camera draw over
// several frames, and the frame matches the one whose clusters and classic levels the CPU decides
// through the same buffer, and the forward frame of the GPU's gates. With the small triangles
// rasterized in compute, the classic buckets leave the visibility pass for the compute pass too,
// and the frame stays the same.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().indirectCount or not gpu.features().primitiveIds
    {
        Console.printf("gated camera cut through the visibility buffer: no indirect draws with a count or primitive identifiers\n")
        return
    }

    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 144, 0.025)
    var scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world = clusterGrid(ref scene)

    let camera   = OrbitCamera{target: {0, 0, 0}, distance: 24, sceneRadius: 60, pitch: Angle.fromDegrees(35)}
    let gpuCut   = func(renderer: *Renderer)->bool => renderer.viewState.gpuCulling.buckets.count > 0
    var cpu      = clusterRenderer(gpu, ref scene, directory.toString(), false, 1, true)
    let expected = drawClusters(gpu, ref cpu, ref world, camera, target, 4, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().drawnRegions > 0)

    var forward = clusterRenderer(gpu, ref scene, directory.toString(), true, 1)
    forward.settings.samples = 1
    let shaded = drawClusters(gpu, ref forward, ref world, camera, target, 4, gpuCut)

    // The software rasterization, when the device has it, then the hardware visibility pass.
    let features = gpu.features()
    for software in [false, true]
    {
        if software and (not features.fragmentInt64Atomics or not features.compute)
        {
            continue
        }

        var onGpu = clusterRenderer(gpu, ref scene, directory.toString(), true, 1, true)
        onGpu.settings.softwareRaster = software
        expect onGpu.visibilityTiles.setCounting(gpu, true)
        discard drawClusters(gpu, ref onGpu, ref world, camera, target, 4, gpuCut)
        let before = onGpu.viewState.gpuCulling.cpuClusterDraws
        for _ in 4
        {
            expect onGpu.render(ref world, camera, target, {0, 0, 0, 1})
        }

        let image   = expect Prism.readTarget(gpu, target)
        let draws   = cameraCutDraws(gpu, ref onGpu)
        let pixels  = expect onGpu.visibilityTiles.readCounters(gpu)
        let culling = ref onGpu.viewState.gpuCulling
        var classic, computed, classicComputed = 0_u64
        for bucket in culling.buckets
        {
            Swag.require(bucket.visibility != PipelineCache.Missing, "a bucket of the cut does not enter the visibility buffer")
            Swag.require(bucket.resolve != PipelineCache.Missing, "a bucket of the cut keeps the forward shading")
            if bucket.level != NoLevel
            {
                classic         += 1
                classicComputed += bucket.software ? 1 : 0
                Swag.require(bucket.software == software, "a classic bucket stays in the hardware visibility pass")
            }
            else if bucket.software
            {
                computed += 1
            }
        }

        Swag.require(livePasses(ref onGpu, "visibility") == 1 and livePasses(ref onGpu, "depth prepass") == 0, "the frame does not draw through the visibility buffer")
        Swag.require(culling.clusters and culling.seeded and culling.cut.constants.viewCount == 0, "the instance culling seeds no view of the cut")
        Swag.require(cameraDrawsOf(ref onGpu, 0) == 0, "camera draws of the seeded primitive reach the CPU")
        Swag.require(culling.cpuClusterDraws == before, "the CPU measures, cuts or queues camera draws of the streamed primitive")
        Swag.require(draws.clusters > 0 and draws.classic == 0 and culling.classicCameras == 0, "a seeded instance left the hierarchy")
        Swag.require(culling.overflowCameras == 0 and culling.overflowSeeds == 0, "a settled frame still lacks room for the camera's clusters")
        Swag.require(not software or computed > 0, "no bucket of clusters is rasterized in compute")
        Swag.require(pixels.rejected == 0, "the visibility buffer contains a culled identifier outside its bucket")
        Swag.require(pixels.resolved > 0 and pixels.forward == 0, "the forward pass still shades pixels of the visibility buffer")

        let againstCpu     = pixelDifference(expected, image)
        let againstForward = pixelDifference(shaded, image)
        Console.printf("gated camera cut through the visibility buffer%: % clusters and % classic instances drawn by the GPU's cut, % of % buckets of clusters and % of % classic buckets in compute, % pixels resolved and % forward-shaded, % CPU cluster draws over 4 frames against % on the CPU, % pixels differ from the CPU's cut by at most % codes, % from the forward frame by at most %\n",
                       software ? " rasterized in compute" : "",
                       draws.clusters,
                       draws.classic,
                       computed,
                       culling.buckets.count - classic,
                       classicComputed,
                       classic,
                       pixels.resolved,
                       pixels.forward,
                       culling.cpuClusterDraws - before,
                       cpu.viewState.gpuCulling.cpuClusterDraws,
                       againstCpu.pixels,
                       againstCpu.largest,
                       againstForward.pixels,
                       againstForward.largest)
        Swag.require(againstCpu.pixels == 0, "the gated camera views draw other pixels than the CPU's through the visibility buffer")
        Swag.require(againstForward.pixels == 0, "the gated camera views draw other pixels than the forward frame")
    }
}

// The seeds of the camera's instances, the room of their cluster buckets and the words of their
// values come from what earlier frames asked for once every seeded primitive is gated (std.prism.098).
// With room for one seed, one cluster draw and one value, the instances short of it draw their
// finest resident classic level, so the frame keeps nearly every pixel it covers; the frames that
// read it back grow the room, and the renderer settles on the CPU's pixels. The room of the
// cluster buckets shrinks from every cluster of every instance to what the views ask for, and when
// the camera turns to a corner of the grid, the seeds and values shrink too.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().indirectCount
    {
        Console.printf("camera cut room: no indirect draws with a count, nothing to compare\n")
        return
    }

    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 144, 0.025)
    var scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world = clusterGrid(ref scene)

    let near     = OrbitCamera{target: {0, 0, 0}, distance: 24, sceneRadius: 60, pitch: Angle.fromDegrees(35)}
    var cpu      = clusterRenderer(gpu, ref scene, directory.toString(), false, 1)
    let expected = drawClusters(gpu, ref cpu, ref world, near, target, 4, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().drawnRegions > 0)

    var onGpu = clusterRenderer(gpu, ref scene, directory.toString(), true, 1)
    discard drawClusters(gpu, ref onGpu, ref world, near, target, 4, func(renderer: *Renderer)->bool => renderer.viewState.gpuCulling.buckets.count > 0)
    Swag.require(onGpu.viewState.gpuCulling.seedRoom.measured() and
                 onGpu.viewState.gpuCulling.cameraPool.measured() and
                 onGpu.viewState.gpuCulling.cameraRooms.count > 0,
                 "the rooms of the camera's views were not measured")

    // Frames that find room for one seed, one cluster and one value, each read back.
    var seeds, cameras = 0_u32
    for _ in 16
    {
        onGpu.viewState.gpuCulling.seedRoom.room      = 1
        onGpu.viewState.gpuCulling.cameraPool.room    = 1
        onGpu.viewState.gpuCulling.cameraRoom(0).room = 1
        expect onGpu.render(ref world, near, target, {0, 0, 0, 1})
        seeds   = Math.max(seeds, onGpu.viewState.gpuCulling.overflowSeeds)
        cameras = Math.max(cameras, onGpu.viewState.gpuCulling.overflowCameras)
    }

    let short   = expect Prism.readTarget(gpu, target)
    let covered = coveredPixels(expected)
    let kept    = coveredPixels(short)
    Swag.require(seeds > 0 and onGpu.viewState.gpuCulling.overflows > 0, "no frame lacked room: the test shows nothing")
    Swag.require(kept * 10 >= covered * 9, "the instances short of room go missing")

    // Each room only learns what it lacks once the one before it is large enough, a few frames later each time.
    let image = drawClusters(gpu, ref onGpu, ref world, near, target, 12,
                             func(renderer: *Renderer)->bool => renderer.viewState.gpuCulling.buckets.count > 0 and
                                                                renderer.viewState.gpuCulling.overflowSeeds == 0 and
                                                                renderer.viewState.gpuCulling.overflowCameras == 0)
    Swag.require(onGpu.viewState.gpuCulling.overflowSeeds == 0 and onGpu.viewState.gpuCulling.overflowCameras == 0, "the room of the camera's views does not grow to what they ask for")
    Swag.require(image.pixels.toSlice() == expected.pixels.toSlice(), "the instances once short of room draw other pixels than the CPU's")

    // Over a corner of the grid, the views ask for far less: the rooms shrink after a few frames,
    // as the room of the cluster buckets already shrank from every cluster of every instance.
    let streaming = unwrap onGpu.meshStreaming
    let clusters  = cast(u64, streaming.meshes[streaming.byPrimitive[0]].clusters.clusters.count)
    let seedRoom  = onGpu.viewState.gpuCulling.seedRoom.room
    let poolRoom  = onGpu.viewState.gpuCulling.cameraPool.room
    let grid      = cameraRooms(ref onGpu)
    let room      = onGpu.viewState.gpuCulling.cameraRoom(0).room
    let corner    = OrbitCamera{target: {16.5, 0, 16.5}, distance: 6, sceneRadius: 60, pitch: Angle.fromDegrees(35)}
    for _ in 24
    {
        expect onGpu.render(ref world, corner, target, {0, 0, 0, 1})
    }

    let afar = cameraRooms(ref onGpu)
    Console.printf("camera cut room: room for 1 seed left % instances without one and % gated views short of clusters, % of % pixels kept; then % seeds, % cluster draws of % instances of % clusters and % words of values over the grid, % seeds and % words over a corner\n",
                   seeds,
                   cameras,
                   kept,
                   covered,
                   grid.seeds,
                   room,
                   world.instanceCount(),
                   clusters,
                   grid.words,
                   afar.seeds,
                   afar.words)
    Swag.require(onGpu.viewState.gpuCulling.overflowSeeds == 0 and onGpu.viewState.gpuCulling.overflowCameras == 0, "the rooms shrink below what the views ask for")
    Swag.require(room < world.instanceCount() * clusters, "the room of the cluster buckets does not shrink from every cluster of every instance")
    Swag.require(onGpu.viewState.gpuCulling.seedRoom.room < seedRoom and onGpu.viewState.gpuCulling.cameraPool.room < poolRoom, "the rooms of the camera's views do not shrink with what they ask for")
}

// Through the visibility buffer, the seeds and the camera's values are bounded by what earlier
// frames asked for, as in the forward path (std.prism.098). With room for one seed, one cluster
// draw and one value, the instances short of it draw their finest resident classic level into the
// buffer, so the frame keeps every pixel it covers; the frames that read it back grow the room
// and the renderer settles on the pixels of the CPU's cut through the same buffer. Over a corner
// of the grid, the seeds and the values shrink well below the room of every instance slot.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().indirectCount or not gpu.features().primitiveIds
    {
        Console.printf("camera cut room through the visibility buffer: no indirect draws with a count or primitive identifiers\n")
        return
    }

    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 144, 0.025)
    var scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world = clusterGrid(ref scene)

    let near     = OrbitCamera{target: {0, 0, 0}, distance: 24, sceneRadius: 60, pitch: Angle.fromDegrees(35)}
    let gpuCut   = func(renderer: *Renderer)->bool => renderer.viewState.gpuCulling.buckets.count > 0
    var cpu      = clusterRenderer(gpu, ref scene, directory.toString(), false, 1, true)
    let expected = drawClusters(gpu, ref cpu, ref world, near, target, 4, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().drawnRegions > 0)

    var onGpu = clusterRenderer(gpu, ref scene, directory.toString(), true, 1, true)
    discard drawClusters(gpu, ref onGpu, ref world, near, target, 4, gpuCut)
    Swag.require(livePasses(ref onGpu, "visibility") == 1, "the frame does not draw through the visibility buffer")
    Swag.require(onGpu.viewState.gpuCulling.seedRoom.measured() and onGpu.viewState.gpuCulling.cameraPool.measured(), "the rooms of the camera's views were not measured")

    // Frames that find room for one seed, one cluster and one value, each read back.
    var seeds, cameras = 0_u32
    for _ in 16
    {
        onGpu.viewState.gpuCulling.seedRoom.room      = 1
        onGpu.viewState.gpuCulling.cameraPool.room    = 1
        onGpu.viewState.gpuCulling.cameraRoom(0).room = 1
        expect onGpu.render(ref world, near, target, {0, 0, 0, 1})
        seeds   = Math.max(seeds, onGpu.viewState.gpuCulling.overflowSeeds)
        cameras = Math.max(cameras, onGpu.viewState.gpuCulling.overflowCameras)
    }

    let short   = expect Prism.readTarget(gpu, target)
    let covered = coveredPixels(expected)
    let kept    = coveredPixels(short)
    Swag.require(livePasses(ref onGpu, "visibility") == 1, "a frame short of room leaves the visibility buffer")
    Swag.require(seeds > 0 and onGpu.viewState.gpuCulling.overflows > 0, "no frame lacked room: the test shows nothing")
    Swag.require(kept >= covered, "the instances short of room lose pixels through the visibility buffer")

    let image = drawClusters(gpu, ref onGpu, ref world, near, target, 12, gpuCut)
    Swag.require(onGpu.viewState.gpuCulling.overflowSeeds == 0 and onGpu.viewState.gpuCulling.overflowCameras == 0, "the room of the camera's views does not grow to what they ask for")
    let settled = pixelDifference(expected, image)
    let grid    = cameraRooms(ref onGpu)

    // Over a corner of the grid, the seeds and values shrink after a few frames.
    let corner = OrbitCamera{target: {16.5, 0, 16.5}, distance: 6, sceneRadius: 60, pitch: Angle.fromDegrees(35)}
    for _ in 24
    {
        expect onGpu.render(ref world, corner, target, {0, 0, 0, 1})
    }

    let cut  = ref onGpu.viewState.gpuCulling.cut
    let last = ref cut.frames[cut.current]
    Console.printf("camera cut room through the visibility buffer: room for 1 seed left % instances without one and % gated views short of clusters, % of % pixels kept; then % pixels differ from the CPU's cut, % seeds and % words of values over the grid, % of % seeds and % of % words over a corner\n",
                   seeds,
                   cameras,
                   kept,
                   covered,
                   settled.pixels,
                   grid.seeds,
                   grid.words,
                   last.seedCapacity,
                   last.seedsFull,
                   last.poolWords,
                   last.poolFull)
    Swag.require(settled.pixels == 0, "the instances once short of room draw other pixels than the CPU's through the visibility buffer")
    Swag.require(livePasses(ref onGpu, "visibility") == 1, "the frame over the corner leaves the visibility buffer")
    Swag.require(onGpu.viewState.gpuCulling.overflowSeeds == 0 and onGpu.viewState.gpuCulling.overflowCameras == 0, "the rooms shrink below what the views ask for")
    Swag.require(last.seedCapacity < last.seedsFull and last.poolWords < last.poolFull, "the seeds and values of a visibility-buffer frame are sized for every instance slot")
}

// A seeded primitive whose camera views cannot be gated, here one whose classic levels are no
// longer resident, keeps room for every instance that places it, and only it (std.prism.098):
// the seeds and the values of the gated primitive beside it stay bounded by what earlier frames
// asked for, in a frame drawn through the visibility buffer. With room for one gated seed, one
// cluster draw and one value, the gated instances draw their classic level while every instance
// of the other one still finds a seed and values, so the frame keeps every pixel it covers.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().indirectCount or not gpu.features().primitiveIds
    {
        Console.printf("ungated camera cut: no indirect draws with a count or primitive identifiers\n")
        return
    }

    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 144, 0.025, primitives: 2)
    var scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world = clusterGrid(ref scene)

    let camera = OrbitCamera{target: {0, 0, 0}, distance: 24, sceneRadius: 60, pitch: Angle.fromDegrees(35)}
    let gpuCut = func(renderer: *Renderer)->bool => renderer.viewState.gpuCulling.buckets.count > 0
    var onGpu  = clusterRenderer(gpu, ref scene, directory.toString(), true, 1, true)
    discard drawClusters(gpu, ref onGpu, ref world, camera, target, 4, gpuCut)
    let gated   = onGpu.meshFirst[0]
    let ungated = gated + 1
    Swag.require(onGpu.meshFirst[1] == gated + 2, "the waves are not two primitives of one mesh")
    Swag.require(onGpu.viewState.gpuCulling.seeds[gated].gates[1] != Shading.CutNone and
                 onGpu.viewState.gpuCulling.seeds[ungated].gates[1] != Shading.CutNone,
                 "the camera views of the waves are not gated")

    // The classic levels of the second primitive leave the GPU: its camera views lose their gate.
    onGpu.releaseLevels(ungated)
    for _ in 12
    {
        expect onGpu.render(ref world, camera, target, {0, 0, 0, 1})
    }

    let settled = expect Prism.readTarget(gpu, target)
    let culling = ref onGpu.viewState.gpuCulling
    Swag.require(culling.seeds[ungated].mesh != Shading.CutNone and culling.seeds[ungated].gates[1] == Shading.CutNone,
                 "the second primitive is not seeded without a gate")
    Swag.require(culling.seeds[gated].gates[1] != Shading.CutNone, "the first primitive loses its gate")
    Swag.require(culling.seedRoom.measured() and culling.cameraPool.measured(), "the rooms of the gated views were not measured")

    // Frames that find room for one gated seed, one cluster and one value, each read back.
    var seeds = 0_u32
    for _ in 16
    {
        onGpu.viewState.gpuCulling.seedRoom.room          = 1
        onGpu.viewState.gpuCulling.cameraPool.room        = 1
        onGpu.viewState.gpuCulling.cameraRoom(gated).room = 1
        expect onGpu.render(ref world, camera, target, {0, 0, 0, 1})
        seeds = Math.max(seeds, onGpu.viewState.gpuCulling.overflowSeeds)
    }

    let short   = expect Prism.readTarget(gpu, target)
    let covered = coveredPixels(settled)
    let kept    = coveredPixels(short)
    let cut     = ref onGpu.viewState.gpuCulling.cut
    let last    = ref cut.frames[cut.current]
    let slots   = cast(u64, world.instanceCount())
    Console.printf("ungated camera cut: % gated instances without a seed, % of % pixels kept; % gated seeds of % beside % for the ungated primitive, % gated words of values of % among %\n",
                   seeds,
                   kept,
                   covered,
                   last.gatedSeeds,
                   last.seedsFull,
                   last.seedCapacity - last.gatedSeeds,
                   last.gatedPool,
                   last.poolFull,
                   last.poolWords)
    Swag.require(livePasses(ref onGpu, "visibility") == 1, "the frame does not draw through the visibility buffer")
    Swag.require(seeds > 0, "no gated instance lacked a seed: the test shows nothing")
    Swag.require(last.gatedSeeds < last.seedsFull and last.seedCapacity - last.gatedSeeds == slots, "the seeds of the gated primitive are not bounded apart from the other's")
    Swag.require(last.gatedPool < last.poolFull and last.poolWords > last.gatedPool, "the values of the gated primitive are not bounded apart from the other's")
    Swag.require(kept >= covered, "instances short of room lose pixels")
}

// A frame of streamed clusters cut on the GPU and drawn through the visibility buffer, with its
// small triangles rasterized in compute when `software` is set, and what the rasterization did
// with its clusters.
struct RasterizedClusters
{
    image:    Pixel.Image
    counters: VisibilityRasterCounters
    clusters: u64     // Clusters the last cut drew.
}

// Draws the clusters of `scene`, cooked into `directory`, cut on the GPU within one pixel of
// error through `camera` into `target`, through the visibility buffer, with their small triangles
// rasterized in compute when `software` is set and through the mesh stages when `meshShaders` is.
func rasterizeClusters(gpu: IDevice, scene: *const Scene, directory: string, world: *const RenderWorld, camera: OrbitCamera, target: TargetHandle, software, meshShaders: bool)->RasterizedClusters
{
    var renderer = clusterRenderer(gpu, scene, directory, true, 1, true)
    renderer.settings.softwareRaster = software
    renderer.settings.meshShaders    = meshShaders
    expect renderer.visibilityRaster.setCounting(gpu, true)

    var result: #returntype
    result.image    = drawClusters(gpu, ref renderer, world, camera, target, 4, func(renderer: *Renderer)->bool => renderer.viewState.gpuCulling.buckets.count > 0)
    result.counters = expect renderer.visibilityRaster.readCounters(gpu)
    result.clusters = cameraCutDraws(gpu, ref renderer).clusters
    let culling = ref renderer.viewState.gpuCulling
    Swag.require(culling.clusters and culling.buckets.count > 0, "the GPU cuts no cluster")
    for bucket in culling.buckets
    {
        Swag.require(bucket.resolve != PipelineCache.Missing, "a bucket of clusters is not resolved")
        Swag.require(bucket.software == software, "a bucket of clusters is not rasterized in compute")
    }

    return result
}

// Prints what the rasterization of `frame` did with the clusters of one kind, `bin`, against
// the frame `reference` of the hardware visibility buffer.
func printClusterBin(name: string, frame: RasterizedClusters, bin: VisibilityRasterBin, reference: Pixel.Image)
{
    let difference = pixelDifference(reference, frame.image)
    Console.printf("%: % clusters cut, % in compute and % to the hardware, % of them through the mesh stages; % triangles and % pixels in compute; % clipped, % of hardware clusters and % wide triangles in the tail; % pixels differ from the hardware buffer\n",
                   name,
                   frame.clusters,
                   bin.computeClusters,
                   bin.hardwareClusters,
                   bin.meshClusters,
                   bin.computeTriangles,
                   bin.computePixels,
                   bin.clippedTriangles,
                   bin.clusterTriangles,
                   bin.wideTriangles,
                   difference.pixels)
}

// The streamed clusters of a rippled square seen at a grazing angle, cut on the GPU, each choose
// one raster whole: a cluster of 192 triangles spans three chunks of 64, which one group
// classifies together, so that the near clusters of large triangles go to the hardware and the far
// ones of small triangles to the compute pass, whatever their chunks. With mesh shaders, the clusters sent to the hardware are drawn whole by the mesh
// stages, their clipped triangles included, and the tail of the vertex stage takes only the
// clipped triangles of the clusters rasterized in compute. The pixels stay those of the hardware
// visibility buffer either way.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let features     = gpu.features()
    if not features.indirectCount or
       not features.primitiveIds or
       not features.fragmentInt64Atomics or
       not features.compute
    {
        Console.printf("clusters rasterized whole: no software rasterization of the cut's clusters\n")
        return
    }

    let target = expect gpu.createTarget({width: 128, height: 96})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 144, 0.025)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)

    let camera   = OrbitCamera{target: {0, 0, 0.55}, distance: 0.45, sceneRadius: 2, pitch: Angle.fromDegrees(18)}
    let hardware = rasterizeClusters(gpu, ref scene, directory.toString(), ref world, camera, target, false, false)
    for meshShaders in [false, true]
    {
        if meshShaders and not features.meshShaders
        {
            reportSkippedCase()
            continue
        }

        let frame = rasterizeClusters(gpu, ref scene, directory.toString(), ref world, camera, target, true, meshShaders)
        let bin   = frame.counters.opaque
        printClusterBin(meshShaders ? "clusters rasterized whole, mesh stages" : "clusters rasterized whole", frame, bin, hardware.image)
        Swag.require(pixelDifference(hardware.image, frame.image).pixels == 0, "the clusters rasterized whole draw other pixels than the hardware buffer")
        Swag.require(bin.computeClusters > 0 and bin.hardwareClusters > 0, "the clusters do not split between both rasters")
        Swag.require(bin.computeClusters + bin.hardwareClusters <= frame.clusters, "a raster takes part of a cluster")
        Swag.require(not frame.counters.masked.computeClusters and not frame.counters.masked.hardwareClusters)
        if meshShaders
        {
            Swag.require(bin.meshClusters == bin.hardwareClusters and not bin.clusterTriangles, "a cluster sent to the hardware joins the tail of the vertex stage")

            Gpu.Diagnostics.setMeshTaskGroups(device, 1)
            let bounded = rasterizeClusters(gpu, ref scene, directory.toString(), ref world, camera, target, true, true)
            Gpu.Diagnostics.setMeshTaskGroups(device, features.maxMeshTaskGroups)
            Swag.require(not bounded.counters.opaque.meshClusters and bounded.counters.opaque.clusterTriangles > 0,
                         "oversized clusters did not use the indexed visibility path")
            Swag.require(pixelDifference(hardware.image, bounded.image).pixels == 0, "bounding the visibility tail changes coverage")
        }
        else
        {
            Swag.require(not bin.meshClusters and bin.clusterTriangles > 0, "no cluster sent to the hardware joins the tail")
        }
    }
}

// A masked and textured mesh streamed as clusters, cut on the GPU and drawn through the visibility
// buffer: its small triangles are rasterized in compute, which tests the alpha of its checker at
// each pixel center from the coordinates of the cluster pages, and the frame draws the same pixels
// as the hardware visibility pass through nearest texels, but where a pixel center falls within
// the last bits of the interpolation of a texel's edge (none of 5,592 on lavapipe; the cards of
// `visibilityraster.swg` see 2 of 8,651 on Intel Arc). Filtered, the alpha crosses the cutoff over
// the width of a filtering step, where the coordinates the compute pass interpolates and those of
// the hardware may fall on either side: on lavapipe, 4 of the 5,592 covered pixels differ
// ([[VisibilityRaster]] records why the interpolations differ).
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let features     = gpu.features()
    if not features.indirectCount or
       not features.primitiveIds or
       not features.fragmentInt64Atomics or
       not features.compute
    {
        Console.printf("masked clusters rasterized in compute: no software rasterization of the cut's clusters\n")
        return
    }

    let target = expect gpu.createTarget({width: 128, height: 96})
    defer gpu.destroyTarget(target)
    let camera = OrbitCamera{target: {0, 0, 0.3}, distance: 0.9, sceneRadius: 2, pitch: Angle.fromDegrees(30)}
    for filtered in [false, true]
    {
        var files     = documentFiles()
        let directory = cookDirectory()
        defer catch Directory.delete(directory, true)
        let path  = writeMaskedWavesDocument(ref files, 144, 0.025, filtered)
        let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
        var world: RenderWorld
        world.extract(ref scene)

        let hardware   = rasterizeClusters(gpu, ref scene, directory.toString(), ref world, camera, target, false, false)
        let frame      = rasterizeClusters(gpu, ref scene, directory.toString(), ref world, camera, target, true, false)
        let bin        = frame.counters.masked
        let difference = pixelDifference(hardware.image, frame.image)
        let covered    = coveredPixels(hardware.image)
        printClusterBin(filtered ? "masked clusters rasterized in compute, filtered" : "masked clusters rasterized in compute", frame, bin, hardware.image)
        Console.printf("masked clusters rasterized in compute%: % covered pixels, % tail triangles\n",
                       filtered ? ", filtered" : "",
                       covered,
                       bin.clippedTriangles + bin.clusterTriangles + bin.wideTriangles)
        Swag.require(covered > 2000, "the masked clusters cover too few pixels: the test shows nothing")
        Swag.require(bin.computeClusters > 0 and bin.computePixels > 1000, "no masked cluster is rasterized in compute")
        Swag.require(not frame.counters.opaque.computeClusters and not frame.counters.opaque.hardwareClusters)
        if filtered
        {
            Swag.require(difference.pixels * 200 <= covered, "the filtered masked clusters differ on more than their checker's edges")
        }
        else
        {
            Swag.require(difference.pixels * 1000 <= covered, "the masked clusters rasterized in compute draw other pixels than the hardware buffer")
        }
    }
}

// A last frame whose cut is seeded on the GPU can discover pages that no CPU draw
// requested. After its work completes, only streaming service should be needed.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    if Swag.jit()
    {
        return
    }

    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().indirectCount
    {
        return
    }

    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var files = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path = writeWavesDocument(ref files, 144, 0.025)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)
    let other = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(other)
    for borrowed in [false, true]
    {
        var renderer = clusterRenderer(gpu, ref scene, directory.toString(), true, 1)
        let far = OrbitCamera{target: {0, 0, 0}, distance: 1.5, sceneRadius: 2, pitch: Angle.fromDegrees(40)}
        let seeded = func|renderer = ref renderer, world = ref world, far = ref far, target|()->bool
        {
            expect renderer.render(world, deref far, target, {})
            return renderer.viewState.gpuCulling.seeded and renderer.viewState.gpuCulling.buckets.count > 0
        }

        Threading.waitUntil("the distant view seeds its cluster cut", seeded)
        for _ in 4
        {
            discard seeded()
        }

        renderer.setMeshLevelError(0)
        var near = far
        near.distance = 0.12
        near.pitch = Angle.fromDegrees(75)
        var state = ref renderer.viewState
        var nearView, farView: RenderViewHandle
        defer
        {
            if borrowed
            {
                renderer.destroyView(farView)
                renderer.destroyView(nearView)
            }
        }

        if borrowed
        {
            nearView = renderer.createView()
            farView  = renderer.createView()
            let views: [2] RenderView = [{view: nearView, camera: near, target: target, settings: renderer.settings},
                                         {view: farView, camera: far, target: other, settings: renderer.settings}]
            expect renderer.renderViews(ref world, views)
            state = unwrap renderer.stateOf(nearView)
        }
        else
        {
            expect renderer.render(ref world, near, target, {0, 0, 0, 1})
        }

        renderer.finishFrames()
        expect renderer.frames.waitIdle(gpu)

        let stream = unwrap renderer.meshStreaming
        let culling = ref state.gpuCulling
        let cut = ref culling.cut
        let frame = ref cut.frames[cut.current]
        let words = expect cut.feedback(gpu, cut.current)
        let first = GpuClusterCut.HeaderWords + frame.feedbackViews + frame.feedbackCasters
        Swag.require(culling.seeded and frame.feedbackDemand != 0 and words.count == first + frame.feedbackDemand)
        Swag.require(stream.meshes.count == 1 and frame.feedbackDemand == stream.meshes[0].clusters.clusters.count)
        let clusters = stream.meshes[0].clusters.clusters.toSlice()
        var missing: Array!{u32}
        for cluster, index in clusters where words[first + index] and not cluster.resident and not cluster.isWanted(stream.plans) and not cluster.request.isValid()
        {
            missing.add(cast(u32, index))
        }

        Swag.require(not missing.isEmpty(), "the last GPU cut must discover demand that the renderer has not seen yet")
        let stopped = func|renderer = ref renderer|()->bool => not (expect renderer.serviceStreaming())
        Threading.waitUntil("the last cut's pages publish and streaming becomes idle", stopped)
        for index in missing
        {
            Swag.require(clusters[index].resident, "a page first measured by the last GPU cut never arrived")
        }

        Swag.require(not (expect renderer.serviceStreaming()) and renderer.isStreamingSettled())
    }
}

// A last GPU-seeded view needs a finer classic fallback than the earlier view did.
// The instance readback must feed classic residency without another draw.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    if Swag.jit()
    {
        return
    }

    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().indirectCount
    {
        return
    }

    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var files = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path = writeWavesDocument(ref files, 144, 0.025)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)
    let other = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(other)
    for borrowed in [false, true]
    {
        var renderer = clusterRenderer(gpu, ref scene, directory.toString(), true, 1)
        let far = OrbitCamera{target: {0, 0, 0}, distance: 1.5, sceneRadius: 2, pitch: Angle.fromDegrees(40)}
        let seeded = func|renderer = ref renderer, world = ref world, far = ref far, target|()->bool
        {
            expect renderer.render(world, deref far, target, {})
            return renderer.viewState.gpuCulling.seeded and renderer.viewState.gpuCulling.buckets.count > 0
        }

        Threading.waitUntil("the distant view seeds its cluster cut", seeded)
        for _ in 4
        {
            discard seeded()
        }

        var near = far
        near.distance = 0.12
        near.pitch = Angle.fromDegrees(75)
        var state = ref renderer.viewState
        var nearView, farView: RenderViewHandle
        defer
        {
            if borrowed
            {
                renderer.destroyView(farView)
                renderer.destroyView(nearView)
            }
        }

        if borrowed
        {
            nearView = renderer.createView()
            farView  = renderer.createView()
            var cpuSettings = renderer.settings
            cpuSettings.gpuCulling = false
            let views: [2] RenderView = [{view: nearView, camera: near, target: target, settings: renderer.settings},
                                         {view: farView, camera: far, target: other, settings: cpuSettings}]
            expect renderer.renderViews(ref world, views)
            state = unwrap renderer.stateOf(nearView)
        }
        else
        {
            expect renderer.render(ref world, near, target, {})
        }

        renderer.finishFrames()
        expect renderer.frames.waitIdle(gpu)

        let culling = ref state.gpuCulling
        Swag.require(culling.seeded and culling.instanced)
        let buffer = ref culling.buffers[culling.current]
        Swag.require(buffer.meshDemand and buffer.demandPrimitives == 1)
        expect buffer.sampleDemand(gpu)
        let measured = buffer.samples[0]

        let streaming = unwrap renderer.meshStreaming
        let mesh = ref streaming.meshes[0]
        var demand = MeshPlanEntry{seen: true, scale: measured.scale}
        var levels: Array!{MeshPlanLevel}
        for level in mesh.levels
        {
            levels.add({level.bytes, level.error})
        }

        demand.levels = levels.toSlice()
        let wanted = wantedMeshLevel!{MeshPlanEntry}(ref demand, streaming.levelError, streaming.shadowError)
        Swag.require(wanted < mesh.resident, "the final GPU sample must need finer classic geometry")
        let idle = func|renderer = ref renderer|()->bool => not (expect renderer.serviceStreaming())
        Threading.waitUntil("the last seeded view's geometry settles without another draw", idle)
        Swag.require(mesh.resident > wanted and mesh.seen, "the final cluster sample requested matching classic detail")
        Swag.require(not (expect renderer.serviceStreaming()) and renderer.isStreamingSettled())
        if borrowed
        {
            let planner = unwrap streaming.planner
            Swag.require(planner.cameraDemand.count == 1 and planner.cameraDemand[0].coverage > 0)
            let cpu = planner.cameraDemand[0]
            Swag.require(mesh.coverage == Math.min(cpu.coverage + measured.coverage * 0.5, 1),
                         "the CPU-only view must contribute once alongside the latest GPU sample")
            Swag.require(mesh.scale == cpu.scale)
        }
    }
}
#[Swag.TestTag("integration.renderer.vulkan.clusterlimit")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().indirectCount or not gpu.features().storageTextures or not gpu.features().sampledDepth
    {
        reportSkippedCase()
        return
    }

    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 144, 0.025)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)
    discard world.addLight({kind: .Directional, intensity: 2},
                           Matrix4x4.createLookAt({0, 0, 0}, {0.4, -1, 0.2}, {0, 1, 0}).inverted())
    for row in 12
    {
        for column in 12
        {
            let x = cast(f32, column) * 3 - 16.5
            let z = cast(f32, row) * 3 - 16.5
            discard world.add(0, Matrix4x4.createTranslation({x, 0, z}))
        }
    }

    let camera = OrbitCamera{target: {0, 0, 0}, distance: 24, sceneRadius: 40, pitch: Angle.fromDegrees(35)}
    var renderer = clusterRenderer(gpu, ref scene, directory.toString(), true, 1)
    renderer.settings.samples      = 1
    renderer.settings.gpuOcclusion = false
    drawClustersUntil(ref renderer, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.viewState.gpuCulling.buckets.count > 0)
    let culling = ref renderer.viewState.gpuCulling
    culling.cut.cameraGates = false
    let previousLimit = gpu.features().maxStorageBufferBytes
    defer Gpu.Diagnostics.setStorageBufferLimit(device, previousLimit)

    // Black shadowed geometry still counts as covered.
    let clear = Vector4{1, 0, 1, 1}
    func coverage(image: Pixel.Image)->u32
    {
        let background = image.pixelColor(0, 0)
        var covered = 0_u32
        for y in image.height
        {
            for x in image.width
            {
                covered += cast(u32, image.pixelColor(x, y) != background)
            }
        }

        return covered
    }

    for shadows in [false, true]
    {
        renderer.settings.shadows.enabled = shadows
        renderer.settings.shadows.atlasSize = 512
        renderer.settings.shadows.cascadeSize = 128
        renderer.settings.shadows.cascadeCount = 2
        renderer.setMeshShadowLevelError(1)
        if shadows
        {
            // Keep the resident pages while the classic buffers are absent.
            let streaming = unwrap renderer.meshStreaming
            let mesh = ref streaming.meshes[streaming.byPrimitive[0]]
            renderer.releaseLevels(0)
            mesh.resident = cast(u32, mesh.levels.count)
            mesh.stage = .Whole
        }

        expect renderer.render(ref world, camera, target, clear)
        Swag.require(culling.clusters and culling.seeded and not culling.occludes)
        Swag.require(not shadows or renderer.shadows.viewCount > 0, "the caster scenario needs a shadow view")
        let expected = expect Prism.readTarget(gpu, target)
        let mandatory = culling.cut.frames[culling.cut.current].used
        Swag.require(mandatory > 1 and coverage(expected) > 0)

        var fallback: Pixel.Image
        for trailing in [false, true] where not shadows or not trailing
        {
            // At the exact cut size the additional instance lists still need space.
            let words = trailing ? mandatory : mandatory - 1
            let reducedLimit = words * #sizeof(u32)
            Swag.require(reducedLimit < previousLimit)
            let cuts = culling.cut.frameCount
            Gpu.Diagnostics.setStorageBufferLimit(device, reducedLimit)
            expect renderer.render(ref world, camera, target, clear)
            fallback = expect Prism.readTarget(gpu, target)
            Console.printf("cluster range % bytes, shadows %, CPU fallback covers % of % pixels\n",
                           reducedLimit, shadows, coverage(fallback), coverage(expected))
            Swag.require(culling.cut.frameCount == cuts + cast(u32, trailing))
            if trailing
            {
                Swag.require(culling.cut.frames[culling.cut.current].feedbackDemand == 0)
            }

            Swag.require(not culling.clusters and not culling.instanced and not culling.cutDeclared)
            Swag.require(renderer.meshStreamingStats().drawnRegions > 0)
            Swag.require(coverage(fallback) == coverage(expected))
            if shadows
            {
                Swag.require(renderer.primitives[0].indexCount == 0)
                Swag.require(renderer.meshStreamingStats().shadowTriangles > 0, "the fallback lost the resident page casters")
            }
            else
            {
                Swag.require(fallback.pixels.toSlice() == expected.pixels.toSlice())
            }
        }

        Gpu.Diagnostics.setStorageBufferLimit(device, previousLimit)
        expect renderer.render(ref world, camera, target, clear)
        Swag.require(culling.clusters and culling.seeded)
        if shadows
        {
            // Compare with a CPU cut that keeps the same resident pages.
            renderer.settings.gpuCulling = false
            renderer.shadows.dropsViews = true
            culling.forceResidentClusters = true
            defer culling.forceResidentClusters = false
            expect renderer.render(ref world, camera, target, clear)
            let cpu = expect Prism.readTarget(gpu, target)
            Swag.require(fallback.pixels.toSlice() == cpu.pixels.toSlice())
        }
    }

    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}
