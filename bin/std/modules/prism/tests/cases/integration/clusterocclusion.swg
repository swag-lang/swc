#global private

using Core, Core.Math

// How a renderer of the test draws: with the screen-space passes, through the mesh stages, or
// through the visibility buffer, with its small triangles rasterized in compute when `software`
// is set.
struct Variant
{
    screenSpace: bool
    meshShaders: bool
    visibility:  bool
    software:    bool
}

// Returns a renderer of the uploaded `scene` that streams its meshes from the packs it cooks into
// `directory` and cuts their clusters on the GPU, in two phases against the depth pyramid when
// `occlusion` is set, without shadows, with a linear output, drawn as `variant` says,
// single-sampled where the variant's occlusion needs it.
func clusterOcclusionRenderer(gpu: IDevice, scene: *const Scene, directory: string, occlusion: bool, variant: Variant)->Renderer
{
    var result = expect Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
    result.settings.toneMapper          = .Clamp
    result.settings.screenSpace.enabled = variant.screenSpace
    result.settings.solarSky.enabled    = false
    result.settings.shadows.enabled     = false
    result.settings.gpuCulling          = true
    result.settings.gpuOcclusion        = occlusion
    result.settings.meshShaders         = variant.meshShaders
    result.settings.visibilityBuffer    = variant.visibility
    result.settings.softwareRaster      = variant.software
    if variant.screenSpace or variant.visibility
    {
        result.settings.samples = 1
    }

    expect result.upload(scene)
    result.setMeshLevelError(1)
    result.setMeshLevelFade(0)
    return result
}

// Draws `world` through `camera` until the GPU cuts clusters and a settled run of frames loads
// and releases no cluster, then two more frames, and returns the last frame.
func drawSettledClusters(gpu: IDevice, renderer: *Renderer, world: *const RenderWorld, camera: OrbitCamera, target: TargetHandle)->Pixel.Image
{
    let cuts = func(renderer: *Renderer)->bool => renderer.viewState.gpuCulling.buckets.count > 0
    for 100
    {
        drawMeshesUntil(renderer, world, camera, target, cuts)
        let before = renderer.meshStreamingStats()
        drawMeshesUntil(renderer, world, camera, target, cuts)
        let after = renderer.meshStreamingStats()
        if after.loadedRegions == before.loadedRegions and after.releasedRegions == before.releasedRegions
        {
            break
        }
    }

    for 2
    {
        expect renderer.render(world, camera, target, {0, 0, 0, 1})
    }

    return expect gpu.readTarget(target)
}

// What the last cut of a renderer drew, read back from its cut buffer: the draws of the first
// lists, which end up holding every cluster drawn, those of the second lists, which the second
// phase added, those of the classic levels its gates chose, and the clusters the cut listed for
// the second phase to test; then the groups its traversal visited, those it left hidden and those
// the second phase descended again; then the gated views that hid groups and that the bounds of
// their hidden groups decided, those they left undecided, and the hidden groups those descended.
struct CutDraws
{
    drawn:     u64
    second:    u64
    classic:   u64
    tested:    u64
    visited:   u64
    hidden:    u64
    revived:   u64
    decided:   u64
    undecided: u64
    descended: u64
}

func readCutDraws(gpu: IDevice, renderer: *Renderer)->CutDraws
{
    let culling  = ref renderer.viewState.gpuCulling
    let cut      = ref culling.cut
    let output   = cut.output()
    let size     = cut.frames[cut.current].outputCapacity * #sizeof(u32)
    let readback = expect gpu.createBuffer(BufferDesc{size: size, usage: .CopyDest, memory: .Readback}, [])
    defer gpu.destroyBuffer(readback)

    var commands: CommandList
    commands.barrier(Barrier.ofBuffer(output, .AnyRead, .CopySource))
    commands.copyBuffer(output, 0, readback, 0, size)
    commands.barrier(Barrier.ofBuffer(output, .CopySource, .AnyRead))
    let ticket = expect submitList(gpu, ref commands)
    expect gpu.wait(ticket)
    expect gpu.invalidateBuffer(readback, 0, size)
    let bytes = expect gpu.mapBuffer(readback)
    let words = cast([*] const u32, bytes.buffer)

    var result: #returntype
    result.tested  = words[1]
    result.visited = words[GpuClusterCut.VisitedWord]
    result.hidden  = words[GpuClusterCut.HiddenWord]
    result.revived = words[GpuClusterCut.RevivedWord]
    let block = cast(u64, cut.constants.seedBase)
    result.decided   = words[block + GpuClusterCut.BoundDecidedWord]
    result.undecided = words[block + GpuClusterCut.UndecidedWord]
    result.descended = words[block + GpuClusterCut.DescendedWord]
    for bucket in culling.buckets
    {
        if bucket.level != NoLevel
        {
            result.classic += words[bucket.count]
            continue
        }

        result.drawn += words[bucket.count]
        if culling.occludes
        {
            result.second += words[bucket.secondCount]
        }
    }

    return result
}

// The cut of streamed clusters on the GPU tests the clusters in view against the depth pyramid of
// the clusters visible the frame before, and draws in a second phase those it finds visible that
// the first phase did not draw. A sheet of waves under another, which hides it from above, has
// clusters rejected, with the same pixels as the cut without occlusion; the test is conservative,
// so a large coarse cluster whose rectangle reaches past the other sheet's depth stays. Once the
// sheet moves above the other, its clusters, hidden the frame before, are drawn by the second phase
// of the frame that uncovers them, with the same pixels again. In the forward path, the
// screen-space path, through the mesh stages and through the visibility buffer, drawn by the
// hardware or with the clusters of both lists of its buckets rasterized in compute, where the
// frames must also match those of the hardware buffer byte for byte.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().indirectCount
    {
        Console.printf("cluster occlusion: no indirect draws with a count, nothing to compare\n")
        return
    }

    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 288, 0.025)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})

    // Keep both sheets on the clustered path under the perspective
    // error bound. A whole-mesh fallback has no hidden clusters to test.
    let camera = OrbitCamera{target: {0, 0, 0}, distance: 1.15, sceneRadius: 2, pitch: Angle.fromDegrees(75)}

    let variants: [5] Variant = [{false, false, false, false}, {true, false, false, false}, {false, true, false, false}, {false, false, true, false}, {false, false, true, true}]
    let features = gpu.features()
    var hardware, hardwareMoved: Pixel.Image
    for variant in variants
    {
        if (variant.meshShaders and not features.meshShaders) or
           (variant.visibility and not features.primitiveIds) or
           (variant.software and not (features.fragmentInt64Atomics and features.compute))
        {
            continue
        }

        let label = Format.toString("screen space %, mesh shaders %, visibility buffer %, software raster %", variant.screenSpace, variant.meshShaders, variant.visibility, variant.software)
        var world: RenderWorld
        world.extract(ref scene)
        let under = world.add(0, Matrix4x4.createTranslation({0, -0.3, 0}))

        // The clusters alone are tested here; the test below hides groups.
        var plain     = clusterOcclusionRenderer(gpu, ref scene, directory.toString(), false, variant)
        var occluding = clusterOcclusionRenderer(gpu, ref scene, directory.toString(), true, variant)
        occluding.viewState.gpuCulling.cut.groupOcclusion = false
        let expected = drawSettledClusters(gpu, ref plain, ref world, camera, target)
        let all      = readCutDraws(gpu, ref plain)
        let image    = drawSettledClusters(gpu, ref occluding, ref world, camera, target)
        let kept     = readCutDraws(gpu, ref occluding)
        Swag.require(occluding.viewState.gpuCulling.clusters and occluding.viewState.gpuCulling.occludes, label)
        Swag.require(occluding.visibilityFrame == variant.visibility, label)
        Swag.require(image.pixels.toSlice() == expected.pixels.toSlice(), Format.toString("%: occlusion changes the pixels of the hidden sheet's scene", label))
        Swag.require(all.classic == 0, "the hidden sheet must exercise cluster occlusion")
        Swag.require(kept.drawn < all.drawn, Format.toString("%: occlusion rejects no cluster of the hidden sheet", label))
        Swag.require(kept.tested >= all.drawn, Format.toString("%: the second phase tests fewer clusters than are in view", label))
        Swag.require(kept.second == 0, Format.toString("%: a settled view draws clusters in the second phase", label))

        // The hidden sheet moves above the other: its clusters, hidden the frame before, show.
        world.setTransform(under, Matrix4x4.createTranslation({0, 0.2, 0}))
        expect plain.render(ref world, camera, target, {0, 0, 0, 1})
        let movedExpected = expect gpu.readTarget(target)
        let movedAll      = readCutDraws(gpu, ref plain)
        expect occluding.render(ref world, camera, target, {0, 0, 0, 1})
        let moved     = expect gpu.readTarget(target)
        let uncovered = readCutDraws(gpu, ref occluding)
        Swag.require(moved.pixels.toSlice() == movedExpected.pixels.toSlice(), Format.toString("%: the clusters the move uncovers are missing", label))
        Swag.require(uncovered.second > 0, Format.toString("%: the second phase draws none of the clusters the move uncovers", label))

        // The software rasterization draws the buckets' clusters, and both frames match the
        // hardware visibility buffer's. The classic levels the camera's gates choose stay in the
        // hardware visibility pass.
        if variant.visibility and not variant.software
        {
            hardware      = image
            hardwareMoved = moved
        }
        else if variant.software
        {
            var computed, clusters = 0_u64
            for bucket in occluding.viewState.gpuCulling.buckets where bucket.level == NoLevel
            {
                clusters += 1
                computed += bucket.software and bucket.secondSoftware ? 1 : 0
            }

            Swag.require(computed > 0 and computed == clusters, Format.toString("%: a list of a bucket of clusters keeps the hardware", label))
            Swag.require(livePasses(ref occluding, "visibility raster") == 1, label)
            Swag.require(livePasses(ref occluding, "visibility raster, second phase") == 1, label)
            Swag.require(image.pixels.toSlice() == hardware.pixels.toSlice(), Format.toString("%: the frame differs from the hardware buffer's", label))
            Swag.require(moved.pixels.toSlice() == hardwareMoved.pixels.toSlice(), Format.toString("%: the moved frame differs from the hardware buffer's", label))
            Console.printf("cluster occlusion: %: % of % buckets of clusters rasterized in compute\n", label, computed, clusters)
        }

        Console.printf("cluster occlusion: %: % of % clusters in view drawn with the sheet hidden, % tested; after the move % of %, % of them by the second phase\n",
                       label,
                       kept.drawn,
                       all.drawn,
                       kept.tested,
                       uncovered.drawn,
                       movedAll.drawn,
                       uncovered.second)
    }
}

// The traversal of the cut tests the reach of its groups against the depth pyramid too, so that a
// hidden hierarchy stops its descent (std.prism.135): under a wide sheet that hides it, the waves'
// traversal visits only its root, against all of its refined groups when only its clusters are
// tested, and the pixels are those of the cut without occlusion. Once the wide sheet moves away,
// the groups the first phase left hidden show against the pyramid of the frame that uncovers
// them, which descends them and draws their clusters in its second phase. Hidden groups ask for
// no pages, so the uncovered waves may not all be resident on that frame: once their streaming
// settles, the pixels are those of the cut without occlusion again. The camera's views of these waves are gated, in every path, between their clusters and
// their classic level: the bounds of the indices below the hidden root settle the gate, which
// makes the choice of the cut without occlusion, and the waves are measured again with their
// camera views always drawing clusters.
#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().indirectCount
    {
        Console.printf("group occlusion: no indirect draws with a count, nothing to compare\n")
        return
    }

    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 288, 0.025)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})

    // At this distance the projected error keeps both sheets on the clustered path.
    let camera = OrbitCamera{target: {0, 0, 0}, distance: 1.15, sceneRadius: 2, pitch: Angle.fromDegrees(85)}
    let away   = Matrix4x4.createTranslation({100, 0, 0})
    let cover  = Matrix4x4.createTRS({0, 0.4, 0}, Quaternion.Identity, {4, 1, 4})

    // The bounds of the indices decide a gated view without descending its hidden root, unless they
    // hold the limit its classic level sets. Where that limit falls varies with the hierarchy, which
    // varies with how the build that cooks it rounds: take an error at which the bounds decide.
    var levelError      = 0_f32
    let errors: [6] f32 = [0.25, 0.2, 0.3, 0.15, 0.4, 0.1]
    for error in errors
    {
        var world: RenderWorld
        world.extract(ref scene)
        discard world.add(0, cover)
        var probe = clusterOcclusionRenderer(gpu, ref scene, directory.toString(), true, {})
        probe.setMeshLevelError(error)
        discard drawSettledClusters(gpu, ref probe, ref world, camera, target)
        if readCutDraws(gpu, ref probe).decided == 1
        {
            levelError = error
            break
        }
    }

    Swag.require(levelError > 0, "the bounds decide the hidden waves at no error")
    let variants: [4] Variant = [{false, false, false, false}, {true, false, false, false}, {false, false, true, false}, {false, false, true, true}]
    let features = gpu.features()
    for run in variants.count * 2
    {
        let variant = variants[run % variants.count]
        let gated   = run < variants.count
        if (variant.visibility and not features.primitiveIds) or
           (variant.software and not (features.fragmentInt64Atomics and features.compute))
        {
            continue
        }

        let label    = Format.toString("screen space %, visibility buffer %, software raster %, camera gates %", variant.screenSpace, variant.visibility, variant.software, gated)
        var plain    = clusterOcclusionRenderer(gpu, ref scene, directory.toString(), false, variant)
        var clusters = clusterOcclusionRenderer(gpu, ref scene, directory.toString(), true, variant)
        var groups   = clusterOcclusionRenderer(gpu, ref scene, directory.toString(), true, variant)
        clusters.viewState.gpuCulling.cut.groupOcclusion = false
        plain.viewState.gpuCulling.cut.cameraGates       = gated
        clusters.viewState.gpuCulling.cut.cameraGates    = gated
        groups.viewState.gpuCulling.cut.cameraGates      = gated
        plain.setMeshLevelError(levelError)
        clusters.setMeshLevelError(levelError)
        groups.setMeshLevelError(levelError)

        // The groups the wide sheet visits alone, then with the waves under it.
        var world: RenderWorld
        world.extract(ref scene)
        let waves = world.instancesOf(0)[0]
        let wide  = world.add(0, cover)
        world.setTransform(waves, away)
        discard drawSettledClusters(gpu, ref groups, ref world, camera, target)
        let alone = readCutDraws(gpu, ref groups)
        world.setTransform(waves, Matrix4x4.createIdentity())

        let expected   = drawSettledClusters(gpu, ref plain, ref world, camera, target)
        let unoccluded = readCutDraws(gpu, ref plain)
        let tested     = drawSettledClusters(gpu, ref clusters, ref world, camera, target)
        let full       = readCutDraws(gpu, ref clusters)
        let image      = drawSettledClusters(gpu, ref groups, ref world, camera, target)
        let kept       = readCutDraws(gpu, ref groups)
        Swag.require(tested.pixels.toSlice() == expected.pixels.toSlice(), Format.toString("%: the occlusion of clusters changes the pixels", label))
        Swag.require(image.pixels.toSlice() == expected.pixels.toSlice(), Format.toString("%: the occlusion of groups changes the pixels", label))
        Swag.require(full.hidden == 0 and full.visited > alone.visited + 1, label)
        Swag.require(kept.visited == alone.visited + 1, Format.toString("%: the hidden waves visit more than their root", label))
        Swag.require(kept.hidden == 1 and kept.second == 0 and kept.drawn <= full.drawn, label)
        Swag.require(kept.classic == unoccluded.classic and full.classic == unoccluded.classic, Format.toString("%: the gates choose otherwise", label))
        Swag.require(not gated or (kept.decided == 1 and kept.undecided == 0), Format.toString("%: the bounds leave the hidden waves undecided", label))

        // The wide sheet moves away: the groups left hidden show.
        world.setTransform(wide, away)
        expect groups.render(ref world, camera, target, {0, 0, 0, 1})
        let uncovered = readCutDraws(gpu, ref groups)
        Swag.require(uncovered.revived > 0 and uncovered.second > 0, Format.toString("%: the second phase descends none of the groups the move uncovers", label))
        let movedExpected = drawSettledClusters(gpu, ref plain, ref world, camera, target)
        let moved         = drawSettledClusters(gpu, ref groups, ref world, camera, target)
        Swag.require(moved.pixels.toSlice() == movedExpected.pixels.toSlice(), Format.toString("%: the clusters of the groups the move uncovers are missing", label))

        Console.printf("group occlusion: %: the hidden waves visit % groups with the groups tested, % with the clusters alone, % left hidden; % groups visited in all, against %; once uncovered, % groups descended again and % clusters drawn by the second phase\n",
                       label,
                       kept.visited - alone.visited,
                       full.visited - alone.visited,
                       kept.hidden,
                       kept.visited,
                       full.visited,
                       uncovered.revived,
                       uncovered.second)
    }
}

// Gated views hide their groups exactly (std.prism.135): under the wide sheet, six waves of
// different scales and depths, cut with four errors, choose between their clusters and their
// classic level as the cut without occlusion does. Each hidden root adds bounds of the indices
// its descent would draw, which settle most gates; a gate they leave undecided descends its hidden
// groups before it decides. The classic draws, the pixels, and once the sheet moves away the
// pixels again, are those of the cut without occlusion.
#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().indirectCount
    {
        Console.printf("gated group occlusion: no indirect draws with a count, nothing to compare\n")
        return
    }

    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path   = writeWavesDocument(ref files, 288, 0.025)
    let scene  = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    let camera = OrbitCamera{target: {0, 0, 0}, distance: 1.5, sceneRadius: 2, pitch: Angle.fromDegrees(85)}
    let away   = Matrix4x4.createTranslation({100, 0, 0})
    let cover  = Matrix4x4.createTRS({0, 0.4, 0}, Quaternion.Identity, {4, 1, 4})

    // Include relief at two additional scales. The perspective bounds
    // should settle some gates even when the shallow waves are ambiguous.
    let places: [6] Matrix4x4 = [Matrix4x4.createIdentity(),
                                 Matrix4x4.createTRS({0.2, -0.4, 0.1}, Quaternion.Identity, {0.5, 1, 0.5}),
                                 Matrix4x4.createTRS({-0.2, -0.8, -0.1}, Quaternion.Identity, {0.25, 1, 0.25}),
                                 Matrix4x4.createTRS({0, -1.2, 0}, Quaternion.Identity, {2, 1, 2}),
                                 Matrix4x4.createTRS({0, -0.5, 0}, Quaternion.Identity, {0.4, 4, 0.4}),
                                 Matrix4x4.createTRS({0, -0.9, 0}, Quaternion.Identity, {0.4, 16, 0.4})]

    var decided, undecided, classic, hidden = 0_u64
    let errors: [4] f32 = [0.25, 1, 4, 16]
    for error in errors
    {
        var plain  = clusterOcclusionRenderer(gpu, ref scene, directory.toString(), false, {})
        var groups = clusterOcclusionRenderer(gpu, ref scene, directory.toString(), true, {})
        plain.setMeshLevelError(error)
        groups.setMeshLevelError(error)

        var world: RenderWorld
        world.extract(ref scene)
        world.setTransform(world.instancesOf(0)[0], places[0])
        for place in places[1 until places.count]
        {
            discard world.add(0, place)
        }

        let wide       = world.add(0, cover)
        let expected   = drawSettledClusters(gpu, ref plain, ref world, camera, target)
        let unoccluded = readCutDraws(gpu, ref plain)
        let image      = drawSettledClusters(gpu, ref groups, ref world, camera, target)
        let kept       = readCutDraws(gpu, ref groups)
        let label      = Format.toString("error %", error)
        Swag.require(image.pixels.toSlice() == expected.pixels.toSlice(), Format.toString("%: hiding gated groups changes the pixels", label))
        Swag.require(kept.classic == unoccluded.classic, Format.toString("%: the gates choose otherwise", label))
        Swag.require(kept.decided + kept.undecided >= kept.hidden and kept.descended >= kept.undecided, label)

        // An error that leaves no group to hide visits what the plain cut does.
        Swag.require(kept.hidden ? kept.visited < unoccluded.visited : kept.visited == unoccluded.visited, Format.toString("%: hiding gated groups visits as many", label))
        hidden    += kept.hidden != 0 ? 1 : 0
        decided   += kept.decided
        undecided += kept.undecided
        classic   += kept.classic

        // The wide sheet moves away: what the hidden groups held shows.
        world.setTransform(wide, away)
        expect plain.render(ref world, camera, target, {0, 0, 0, 1})
        let movedExpected = expect gpu.readTarget(target)
        let movedPlain    = readCutDraws(gpu, ref plain)
        expect groups.render(ref world, camera, target, {0, 0, 0, 1})
        let moved     = expect gpu.readTarget(target)
        let uncovered = readCutDraws(gpu, ref groups)
        Swag.require(moved.pixels.toSlice() == movedExpected.pixels.toSlice(), Format.toString("%: the move uncovers fewer pixels", label))
        Swag.require(uncovered.classic == movedPlain.classic, Format.toString("%: the gates of the uncovered waves choose otherwise", label))

        Console.printf("gated group occlusion: %: % groups visited against %, % classic draws of %, % views decided by the bounds of their hidden groups, % undecided that descended % hidden groups; uncovered, % groups descended again and % clusters drawn by the second phase\n",
                       label,
                       kept.visited,
                       unoccluded.visited,
                       kept.classic,
                       unoccluded.classic,
                       kept.decided,
                       kept.undecided,
                       kept.descended,
                       uncovered.revived,
                       uncovered.second)
    }

    Swag.require(hidden > 1 and decided > 0 and undecided > 0 and classic > 0, "the waves cover neither both choices nor both ways of deciding")
}
