#global private

using Core.Math, Core

// Renders a camera feed into a sampled target, displays it on an emissive screen, and
// composes the screen and a second camera into distinct rectangles of one display target.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var renderer     = expect Renderer.create(gpu, {quality: .Reference})

    var scene = texturedSquares(2, {})
    scene.materials[0] = lambertian({}, {1, 1, 1})
    scene.materials[1] = Material{unlit: true, baseColor: {0.7, 0.02, 0.02, 1}}
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)

    let feed    = expect gpu.createTarget({width: 16, height: 16, sampled: true})
    let left    = expect gpu.createTarget({width: 32, height: 24, sampled: true})
    let right   = expect gpu.createTarget({width: 32, height: 24, sampled: true})
    let display = expect gpu.createTarget({width: 70, height: 28})
    defer
    {
        gpu.destroyTarget(display)
        gpu.destroyTarget(right)
        gpu.destroyTarget(left)
        gpu.destroyTarget(feed)
    }

    var first, second: OrbitCamera
    first.fit(squareBounds(0))
    second.fit(squareBounds(1))
    var remote = second
    remote.target.x += 1000
    let texture: [1] ViewTexture = [{material: 0, slot: .Emissive, target: feed}]
    let settings = RenderSettings{environmentIntensity: 0, toneMapper: .Clamp, samples: 1}
    let views:   [3] RenderView  = [
        {view: renderer.createView(), camera: remote, target: feed, settings: settings, background: {0.08, 0.65, 0.15, 1}},
        {view: renderer.createView(), camera: first, target: left, settings: settings, textures: texture},
        {view: renderer.createView(), camera: second, target: right, settings: settings}]
    let layout: [2] ViewComposition = [
        {source: left,  region: {2, 2, 32, 24}},
        {source: right, region: {36, 2, 32, 24}}]
    for _ in 2
    {
        expect renderer.renderViews(ref world, views)
        expect renderer.composeViews(display, layout, {0, 0, 1, 1})
    }

    let image   = expect Prism.readTarget(gpu, display)
    let monitor = image.pixelColor(18, 14)
    let player  = image.pixelColor(52, 14)
    Swag.require(Math.abs(cast(s32, monitor.g) - 166) <= 2 and monitor.r < 25 and monitor.b < 45)
    Swag.require(player.r > 200 and player.g < 50 and player.b < 50)
    Swag.require(image.pixelColor(35, 14).b == 255 and image.pixelColor(35, 14).g == 0)
    Swag.require(device.stats().stateMismatches == 0)
}

// A host batch can retry a rejected feedback loop using a completed previous output.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    let scene = screenCube()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let settings = cpuRenderSettings()
    var previous, destination: [3] TargetHandle
    defer for target in previous where target.isValid()
    {
        gpu.destroyTarget(target)
    }
    defer for target in destination where target.isValid()
    {
        gpu.destroyTarget(target)
    }

    for index in previous.count
    {
        previous[index]    = expect gpu.createTarget({width: 16, height: 16, sampled: true})
        destination[index] = expect gpu.createTarget({width: 24, height: 16, sampled: true})
    }

    let initialMiddle: [1] ViewTexture = [{material: 0, target: previous[0]}]
    let initialRoot:   [1] ViewTexture = [{material: 0, target: previous[1]}]
    let currentMiddle: [1] ViewTexture = [{material: 0, target: destination[0]}]
    let currentRoot:   [1] ViewTexture = [{material: 0, target: destination[1]}]
    let currentLoop:   [1] ViewTexture = [{material: 0, target: destination[2]}]
    let feedback:      [1] ViewTexture = [{material: 0, target: previous[2]}]
    var views: [3] RenderView = [
        {view: renderer.createView(), target: previous[0], camera: camera, settings: settings},
        {view: renderer.createView(), target: previous[1], camera: camera, settings: settings, textures: initialMiddle},
        {view: renderer.createView(), target: previous[2], camera: camera, settings: settings, textures: initialRoot}]
    var reports: [3] ViewSubmission
    expect renderer.renderViews(ref world, views, reports)
    for report, index in reports
    {
        Swag.require(report.status == .Submitted and report.serial == index + 1)
        expect report.waitForUses(gpu)
    }

    let before = device.graphicsTicket()
    let draws  = device.stats().draws
    for ref view, index in views
    {
        view.target = destination[index]
    }
    views[0].textures = currentLoop
    views[1].textures = currentMiddle
    views[2].textures = currentRoot
    var graph: Threading.TaskGraph
    discard expect renderer.scheduleViews(ref graph, ref world, views, reports)
    requireError(try graph.run(), Errors.BadParameterError, message: "view 1 reads the output of view 3 before it is produced")
    Swag.require(device.graphicsTicket() == before and device.stats().draws == draws)
    for report in reports
    {
        Swag.require(report.status == .Skipped and report.serial == 0)
        for ticket in report.tickets
        {
            Swag.require(not ticket.isValid())
        }
    }

    graph.reset()
    views[0].textures = feedback
    discard expect renderer.scheduleViews(ref graph, ref world, views, reports)
    expect graph.run()
    let graphics = cast(u32, QueueKind.Graphics)
    var last = before.value
    for report, index in reports
    {
        Swag.require(report.status == .Submitted and report.serial == views.count + index + 1)
        let ticket = report.tickets[graphics]
        Swag.require(ticket.value > last)
        last = ticket.value
        expect report.waitForUses(gpu)
        Swag.require(expect report.pollReady(gpu))
    }
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

// Draws and picks through a rolled, off-axis camera before and after a viewport resize.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    const Width = 65_u32
    const WideWidth = 255_u32
    const Height = 95_u32
    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    var scene = screenCube()
    scene.materials[0] = Material{unlit: true, baseColor: {1, 0, 0, 1}}
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let portrait = expect gpu.createTarget({width: Width, height: Height})
    defer gpu.destroyTarget(portrait)
    let wide = expect gpu.createTarget({width: WideWidth, height: Height})
    defer gpu.destroyTarget(wide)
    let view = renderer.createView()
    defer renderer.destroyView(view)
    renderer.settings.samples = 1
    renderer.settings.screenSpace.enabled = true
    renderer.settings.screenSpace.temporal.jitter = true
    for far in [80.0_f32, 0]
    {
        expect renderer.resetView(view)
        let authored = Camera{verticalFov: Angle.fromDegrees(52), aspect: 1.5, nearPlane: 0.1, farPlane: far, xShift: 0.4, yShift: -0.3}
        let host = RenderCamera{view: Matrix4x4.createLookAt({0, 0, 4}, {}, {1, 0, 0}),
                                projection: authored.projectionMatrix(1), effectsDistance: 2}
        var settings = renderer.settings
        if far == 0
        {
            settings.volumetricFog = {enabled: true, density: 0.02, ambient: 0, maxDistance: 3, horizon: 10, slices: 16}
        }

        for viewport, index in [portrait, wide]
        {
            let target = deref viewport
            let width = index ? WideWidth : Width
            let requests: [1] RenderView = [{view: view, target: target, explicitCamera: ref host, settings: settings}]
            for _ in 2
            {
                expect renderer.renderViews(ref world, requests)
            }

            let frame = ref renderer.cameraFrames[0]
            Swag.require(frame.usesGBuffer() and not frame.jitter.isZero() and (unwrap renderer.stateOf(view)).temporal.valid)
            let projection = frame.outputProjection
            requireMatrix(projection, host.view.multiplied(host.projection), 0)
            let optical = projection.transformPoint({0, 0, 0.5})
            let x = cast(u32, (1 + optical.x) * width * 0.5)
            let y = cast(u32, (1 - optical.y) * Height * 0.5)
            let image = expect Prism.readTarget(gpu, target)
            let color = image.pixelColor(cast(s32, x), cast(s32, y))
            let opposite = image.pixelColor(cast(s32, x), cast(s32, Height - y - 1))
            Swag.require(color.r > 80 and opposite.r < 20)

            let picking = expect renderer.renderPicking(ref world, host, target, {})
            let hit = picking.hit(x, y)
            Swag.require(hit.isValid() and world.contains(hit.instance) and Math.abs(hit.position.z - 0.5) < 1e-4)
            let picked = projection.transformPoint(hit.position)
            Swag.require(Math.abs((1 + picked.x) * width * 0.5 - (x + 0.5)) < 0.25 and
                         Math.abs((1 - picked.y) * Height * 0.5 - (y + 0.5)) < 0.25)
        }
    }

    Swag.require(device.stats().stateMismatches == 0)
}

// A resident scene can adopt the GPU culling passes independently of streamed assets.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let features     = gpu.features()
    if not Renderer.supportsInstanceCulling(features) or
       not features.storageTextures or
       not features.sampledDepth or
       not Swag.workerCount()
    {
        return
    }

    var renderer = expect Renderer.create(gpu, {quality: .Reference, deferMaterialPipelines: true})
    var scene    = texturedSquares(1, {})
    scene.materials[0] = Material{unlit: true, baseColor: {0.8, 0.3, 0.1, 1}}
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    Swag.require(not renderer.hasStreamingDemand() and not renderer.hasTracedStreamingWork())

    let first  = expect gpu.createTarget({width: 64, height: 48})
    let second = expect gpu.createTarget({width: 64, height: 48})
    defer gpu.destroyTarget(first)
    defer gpu.destroyTarget(second)
    var camera: OrbitCamera
    camera.fit(squareBounds(0))
    var settings = RenderSettings{toneMapper: .Clamp, samples: 1}
    settings.shadows.enabled     = false
    settings.screenSpace.enabled = false
    settings.gpuCulling          = false
    settings.gpuOcclusion        = false
    var views: [2] RenderView = [
        {view: renderer.createView(), camera: camera, target: first,  settings: settings},
        {view: renderer.createView(), camera: camera, target: second, settings: settings}]

    Renderer.prepareVisibilityPipelines(device, device.features())
    for _ in 3
    {
        expect renderer.renderViews(ref world, views)
        device.waitForShaderCooks()
        device.publishCompletedPipelines()
    }

    let baseline = expect Prism.readTarget(gpu, first)
    Swag.require(baseline.pixelColor(32, 24).r > 100)
    for ref view in views
    {
        view.settings.gpuCulling = true
    }

    for _ in 3
    {
        expect renderer.renderViews(ref world, views)
        device.waitForShaderCooks()
        device.publishCompletedPipelines()
    }

    for view in views
    {
        Swag.require((unwrap renderer.stateOf(view.view)).gpuCulling.instanced)
        let image = expect Prism.readTarget(gpu, view.target)
        Swag.require(image.pixels.toSlice() == baseline.pixels.toSlice())
    }

    let pyramid = Gpu.Diagnostics.findBuiltCompute(device, "hzb.comp")

    settings.gpuCulling   = true
    settings.gpuOcclusion = true
    renderer.settings     = settings
    let pending = pyramid
    scope
    {
        // Leave the completed build queued while the frame adopts other prepared work.
        let lanes = device.pipelineConcurrency()
        device.setPipelineConcurrency(0)
        Gpu.Diagnostics.setComputeStarted(device, pending, false)
        defer
        {
            Gpu.Diagnostics.setComputeStarted(device, pending, true)
            device.setPipelineConcurrency(lanes)
        }

        expect renderer.render(ref world, camera, first, {})
        Swag.require(renderer.gpuCulling.instanced and not renderer.gpuCulling.occludes)
        let image = expect Prism.readTarget(gpu, first)
        Swag.require(image.pixels.toSlice() == baseline.pixels.toSlice())
    }

    let before = device.stats()
    expect renderer.render(ref world, camera, first, {})
    Swag.require(renderer.gpuCulling.instanced and renderer.gpuCulling.occludes)
    let image = expect Prism.readTarget(gpu, first)
    Swag.require(image.pixels.toSlice() == baseline.pixels.toSlice())
    let after = device.stats()
    Swag.require(after.blockingCompiles == before.blockingCompiles and after.awaitedPipelines == before.awaitedPipelines)
}

// A freshly rendered target used as a masked material's base color must transition for the
// compute rasterizer, in both phases, even when the visibility pass is its first graphics reader.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let features     = gpu.features()
    if not features.primitiveIds or
       not features.fragmentInt64Atomics or
       not features.sampledDepth or
       not features.storageTextures or
       not features.indirectCount
    {
        return
    }

    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    var files    = documentFiles()
    let path     = writeMaskedWavesDocument(ref files, 32, 0.02, false)
    var scene    = expect Scene.load(path.toString())
    scene.materials[0].unlit = true
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)

    let feed = expect gpu.createTarget({width: 32, height: 32, sampled: true})
    defer gpu.destroyTarget(feed)
    let output = expect gpu.createTarget({width: 96, height: 64})
    defer gpu.destroyTarget(output)

    var camera: OrbitCamera
    camera.fit(scene.bounds())
    camera.pitch = Angle.fromDegrees(75)
    var remote = camera
    remote.target.x += 1000

    let texture: [1] ViewTexture = [{material: 0, slot: .BaseColor, target: feed}]
    var settings = RenderSettings{toneMapper: .Clamp, samples: 1, visibilityBuffer: true, gpuCulling: true, gpuOcclusion: true}
    settings.shadows.enabled     = false
    settings.screenSpace.enabled = false
    var views: [2] RenderView = [
        {view: renderer.createView(), camera: remote, target: feed,   settings: settings, background: {0.25, 0.65, 0.15, 1}},
        {view: renderer.createView(), camera: camera, target: output, settings: settings, textures: texture}]

    expect renderer.renderViews(ref world, views)
    let hardware = expect Prism.readTarget(gpu, output)
    Swag.require(hardware.pixelColor(48, 32).g > 0)

    views[1].settings.softwareRaster = true
    expect renderer.renderViews(ref world, views)
    let software = expect Prism.readTarget(gpu, output)
    Swag.require(software.pixels.toSlice() == hardware.pixels.toSlice())

    var phases = 0_u32
    for pass in renderer.graph.passes where pass.live and
                                            (pass.name == "visibility raster" or pass.name == "visibility raster, second phase")
    {
        var samples = false
        for access in renderer.graph.accesses[pass.firstAccess until pass.firstAccess + pass.accessCount]
        {
            samples = samples or (access.usage == .Sampled and renderer.graph.resources[access.resource].name == "view texture")
        }

        Swag.require(samples, "the compute raster does not declare its view texture")
        phases += 1
    }

    Swag.require(phases == 2, "both phases must use the compute raster")
    Swag.require(device.stats().validationMessages == 0)
}

// A second view adds reflection variants without taking ownership of the first
// view's pipelines or borrowing its view buffer. Destroying the first keeps both paths live.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    var scene    = texturedSquares(1, {})
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 64, height: 48})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(squareBounds(0))
    var settings = RenderSettings{samples: 1}
    settings.screenSpace.enabled = true
    settings.screenSpace.occlusion.enabled   = true
    settings.screenSpace.reflections.enabled = false
    var request: [1] RenderView = [{view: renderer.createView(), camera: camera, target: target, settings: settings}]
    let first = request[0].view
    expect renderer.renderViews(ref world, request)
    let hzb = renderer.screenSpace.hzbPipeline.id
    let ao  = renderer.screenSpace.gtaoPipeline.id
    Swag.require(hzb != 0 and ao != 0)
    request[0].view = renderer.createView()
    request[0].settings.screenSpace.reflections.enabled = true
    expect renderer.renderViews(ref world, request)
    let trace = renderer.screenSpace.tracePipelines[0].id
    Swag.require(trace != 0 and renderer.screenSpace.hzbPipeline.id == hzb)
    renderer.destroyView(first)
    expect renderer.renderViews(ref world, request)
    Swag.require(renderer.screenSpace.gtaoPipeline.id == ao and renderer.screenSpace.tracePipelines[0].id == trace)
    Swag.require(device.stats().stateMismatches == 0)
}

// Presents two views from one device, retaining both original targets while one view resizes.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let left = expect View.openBorrowed(device)
    defer View.close(left)
    let right = expect View.openBorrowed(device)
    defer View.close(right)
    var camera: OrbitCamera
    for view in [left, right]
    {
        var scene = screenCube()
        camera.fit(scene.bounds())
        var settings = cpuRenderSettings()
        settings.headlight = 1
        settings.shadows.enabled = false
        view.setRenderSettings(settings)
        view.setScene(#move scene)
    }

    func draw(view: *View, device: *VulkanDevice, camera: OrbitCamera, width, height: u32)->BorrowedViewFrame
    {
        let gpu: IDevice = device
        let serial = view.request(camera, width, height, {0, 0, 0, 1})
        Swag.require(expect view.drawBorrowedRequest(), view.frameFailure())
        expect gpu.wait(device.graphicsTicket())
        discard expect view.drawBorrowedRequest()
        let result = view.takeBorrowedFrame()
        Swag.require(result.lease.isValid() and result.serial == serial)
        return result
    }

    let oldLeft = draw(left, device, camera, 48, 32)
    defer discard left.releaseBorrowedFrame(oldLeft.lease)
    let oldRight = draw(right, device, camera, 48, 32)
    defer discard right.releaseBorrowedFrame(oldRight.lease)
    Swag.require(not right.releaseBorrowedFrame(oldLeft.lease))
    Swag.require(not left.releaseBorrowedFrame(oldRight.lease))

    let resized = draw(left, device, camera, 64, 40)
    defer discard left.releaseBorrowedFrame(resized.lease)
    Swag.require(resized.target.id != oldLeft.target.id and resized.target.id != oldRight.target.id)
    Swag.require((expect gpu.targetDesc(oldLeft.target)).width == 48)
    Swag.require((expect gpu.targetDesc(oldRight.target)).width == 48)
    Swag.require((expect gpu.targetDesc(resized.target)).width == 64)
    Swag.require(left.releaseBorrowedFrame(oldLeft.lease))
    Swag.require(right.releaseBorrowedFrame(oldRight.lease))
    Swag.require(left.releaseBorrowedFrame(resized.lease))
}

// A paused simulation can present a view with adapting exposure beside a frozen view.
#[Swag.TestTag("integration.renderer.vulkan.timing")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not PostProcess.isSupported(gpu) or not ScreenSpaceLighting.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    var scene = texturedSquares(1, {})
    scene.materials[0] = {baseColor: {0, 0, 0, 1}, emissive: {0.5, 0.5, 0.5}, visibleEmissionOnly: true}
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)

    let camera = OrbitCamera{distance: 1.5, sceneRadius: 2}
    var settings = cpuRenderSettings()
    settings.exposure = {1}
    settings.environmentIntensity = 0
    settings.autoExposure = {enabled: true, localStrength: 0, adaptationSpeed: 2}
    settings.volumetricFog = {enabled: true, density: 0.1, wind: {2, 0, 0}, temporalBlend: 1, slices: 16}
    let first  = expect gpu.createTarget({width: 32, height: 32})
    let second = expect gpu.createTarget({width: 32, height: 32})
    defer gpu.destroyTarget(second)
    defer gpu.destroyTarget(first)
    var moving: RenderViewTiming
    let stopped: RenderViewTiming = {}
    var views: [2] RenderView = [
        {view: renderer.createView(), camera, target: first, settings, timing: ref moving},
        {view: renderer.createView(), camera, target: second, settings, timing: ref stopped}]
    expect renderer.renderViews(ref world, views)

    let adapted = unwrap renderer.stateOf(views[0].view)
    let frozen  = unwrap renderer.stateOf(views[1].view)
    let before  = readFloats(gpu, adapted.post.exposure, 0, 4)[0]
    Swag.require(Math.abs(before - readFloats(gpu, frozen.post.exposure, 0, 4)[0]) < 0.001)
    Swag.require(adapted.screenSpace.fogClock.isRunning() and frozen.screenSpace.fogClock.isRunning())

    moving.displaySeconds = 0.25
    views[0].settings.autoExposure.compensation = 1
    views[1].settings.autoExposure.compensation = 1
    expect renderer.renderViews(ref world, views)
    let changed = readFloats(gpu, adapted.post.exposure, 0, 4)[0]
    let same    = readFloats(gpu, frozen.post.exposure, 0, 4)[0]
    Swag.require(Math.abs(changed - (before - (1 - Math.exp(-0.5_f32)))) < 0.002)
    Swag.require(same == before)
    Swag.require(adapted.screenSpace.fogDrift.x == 0 and frozen.screenSpace.fogDrift.x == 0)
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}


// Clears one bank of a view-sized history so it participates in real GPU use and retirement.
struct HistoryResizePass { image: GraphResource }

impl IRenderPass for HistoryResizePass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        commands.beginTexturePass({graph.texture(.image)}, {0.25, 0.125, 0.0625, 1})
        commands.endPass()
    }
}

func drawResizeHistory(gpu: IDevice, graph: *RenderGraph, width, height: u32)
{
    graph.begin()
    let history = graph.createHistory("view history", {width, height, format: .Rgba16Float, mipmaps: false, renderable: true})
    graph.write(graph.addPass("history"), history.current)
    var clear = HistoryResizePass{history.current}
    let recorders: [1] IRenderPass = [ref clear]
    expect graph.execute(gpu, recorders)
    for ticket in graph.submissions()
    {
        expect gpu.wait(ticket)
    }
}

// Resizing one view while another keeps its 4K history releases the previous banks as soon
// as their work completes. Measure the live Vulkan allocation rather than graph estimates.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if device.maxTextureDimension() < 3840
    {
        reportSkippedCase()
        return
    }

    var first, second: RenderGraph
    defer first.release(gpu)
    defer second.release(gpu)
    drawResizeHistory(gpu, ref first, 3840, 2160)
    drawResizeHistory(gpu, ref second, 3840, 2160)
    let before = device.stats().usedBytes
    drawResizeHistory(gpu, ref first, 2049, 1153)
    let after = device.stats().usedBytes
    const Saved = (3840_u64 * 2160 - 2049_u64 * 1153) * 2 * #sizeof(u64)

    // Each of the two images of a history rounds its rows, its columns and its place.
    const Alignment = 2 * 2 * 1024 * 1024
    Swag.require(after + Saved <= before + Alignment,
                 Format.toString("resizing a completed history used % bytes, from % before resize", after, before))
    drawResizeHistory(gpu, ref second, 3840, 2160)
    Swag.require(device.stats().usedBytes <= after + Alignment)
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}


// The budget covers one pair of history images. Repeated resizes reclaim the idle banks
// before allocating replacements.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Budget = 160_u64 * 1024 * 1024
    let device = openTestDevice({validation: true, memoryBudget: Budget})
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var graph: RenderGraph
    defer graph.release(gpu)
    drawResizeHistory(gpu, ref graph, 3840, 2160)
    let before = device.stats()

    for _ in 3
    {
        drawResizeHistory(gpu, ref graph, 2049, 1153)
        Swag.require(device.stats().allocatedBytes < before.allocatedBytes)
        drawResizeHistory(gpu, ref graph, 3840, 2160)
    }

    let after = device.stats()
    Swag.require(after.budgetDenials == before.budgetDenials)
    Swag.require(after.peakAllocatedBytes == before.peakAllocatedBytes)
    Swag.require(after.stateMismatches == 0 and after.validationMessages == 0)
}
