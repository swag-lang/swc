#global private

using Core, Core.Math

const VirtualFeedbackStage = #run testStage("collectVirtualFeedback", """
    struct FeedbackTestPush
    {
        buffer: u32
    }

    #[Swag.Shader.Compute(64)]
    func collectVirtualFeedback(push: FeedbackTestPush)
    {
        let i = Swag.Shader.globalInvocationId().x
        recordVirtualPage(push.buffer, i + 1000, 1)
        if i < 64
        {
            recordVirtualPage(push.buffer, 1 + (i & 3), 0)
        }
    }
    """, files: [swagFile("virtualtexturefeedback.swg", #include("../../../src/renderer/streaming/shaders/virtualtexturefeedback.swg"))])

func writeFeedback(gpu: IDevice, pipeline: PipelineHandle, slot: *Streaming.VirtualTextureFeedbackSlot)
{
    var commands: CommandList
    commands.barrier(Barrier.ofBuffer(slot.output, .AnyRead, .ShaderWrite))
    commands.setPipeline(pipeline)
    commands.setPushConstants(slot.descriptor.index)
    commands.dispatch(32)
    commands.barrier(Barrier.ofBuffer(slot.output, .ShaderWrite, .CopySource))
    commands.copyBuffer(slot.output, 0, slot.readback, 0, Streaming.VirtualTextureFeedbackSlot.Bytes)
    commands.barrier(Barrier.ofBuffer(slot.output, .CopySource, .AnyRead))
    let lists: [1] *const CommandList = [ref commands]
    let ticket = expect gpu.submit({lists: lists})
    slot.submit([ticket], published: true)
    expect gpu.wait(ticket)
}

func exerciseVirtualPageFeedback(gpu: IDevice)
{
    let pipeline = expect gpu.createComputePipeline({shaders: {compute: VirtualFeedbackStage, name: "test.virtualTextureFeedback"},
                                                     pushConstantBytes: 4})
    defer gpu.destroyPipeline(pipeline)
    var first, second: Streaming.VirtualTextureFeedback
    defer first.release(gpu)
    defer second.release(gpu)

    let primary = unwrap (expect first.capture(gpu, 1))
    let auxiliary = unwrap (expect second.capture(gpu, 1))
    writeFeedback(gpu, pipeline, primary)
    writeFeedback(gpu, pipeline, auxiliary)
    // The second view moved before its buffer became visible to the consumer.
    second.reset()

    var expected, discarded: Streaming.VirtualTextureFeedbackBatch
    expect first.poll(gpu, 1, ref expected)
    expect second.poll(gpu, 1, ref discarded)
    Swag.require(discarded.pages.isEmpty())
    Swag.require(discarded.dropped[0] == 0 and discarded.dropped[1] == 0)
    var main = 0_u32
    var indirect = 0_u32
    var ids: HashSet!{u32}
    for page in expected.pages
    {
        Swag.require(not ids.contains(page.page))
        ids.add(page.page)
        if page.partition == 0
        {
            Swag.require(page.page >= 1 and page.page <= 4 and page.hits == 16)
            main += 1
        }
        else
        {
            Swag.require(page.page >= 1000 and page.page < 3048 and page.hits == 1)
            indirect += 1
        }
    }

    Swag.require(main == 4 and expected.dropped[0] == 0)
    Swag.require(indirect <= Shading.VirtualFeedbackCapacity)
    Swag.require(indirect + expected.dropped[1] == 2048)

    let stale = unwrap (expect second.capture(gpu, 1))
    writeFeedback(gpu, pipeline, stale)
    // A changed mount must invalidate the old identifiers even when the view did not move.
    expect second.poll(gpu, 2, ref discarded)
    Swag.require(discarded.pages.isEmpty())
}

#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    exerciseVirtualPageFeedback(device)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    exerciseVirtualPageFeedback(device)
}

func renderFeedbackViews(gpu: IDevice, renderer: *Renderer, world: *const RenderWorld, views: [..] const RenderView)
{
    var submissions: [2] ViewSubmission
    expect renderer.renderViews(world, views, submissions)
    for submission in submissions
    {
        Swag.require(submission.status == .Submitted)
        for ticket in submission.tickets
        {
            expect gpu.wait(ticket)
        }
    }
}

func exerciseFeedbackViews(gpu: IDevice, automatic = false)
{
    if not gpu.features().fragmentStores
    {
        return
    }

    var scene = texturedSquares(2, {})
    for ref texture in scene.textures
    {
        texture.image = NoImage
    }

    for square in 2
    {
        for ref uv in scene.meshes[square].primitives[0].texCoordSets[0]
        {
            deref uv = {square == 0 ? 0.25 : 0.75, 0.5}
        }
    }

    var image = Pixel.Image.create(256, 8, .RGBA8)
    image.fill(Pixel.Color.fromRgb(255, 96, 20))
    var files = documentFiles()
    let path = files.write("virtual-view-pages.swagpack", [])
    expect Cook.VirtualTexture.cook(path.toString(), ref image, {usage: .Color})

    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    expect renderer.upload(ref scene)
    expect renderer.bindVirtualBaseColor(0, path.toString(), capacity: 9, budget: 4 * 1024 * 1024)
    expect renderer.bindVirtualBaseColor(1, path.toString(), capacity: 9, budget: 4 * 1024 * 1024)
    var world: RenderWorld
    world.extract(ref scene)
    var views: [2] RenderView
    defer
    {
        for view in views
        {
            renderer.destroyView(view.view)
            gpu.destroyTarget(view.target)
        }
    }

    for ref view, i in views
    {
        var camera: OrbitCamera
        camera.fit(squareBounds(cast(u32, i)))
        deref view = {view: renderer.createView(), camera,
                      target: expect gpu.createTarget({width: 48, height: 48}), settings: renderer.settings}
    }

    views[0].settings.virtualTextureStreaming = automatic
    renderFeedbackViews(gpu, ref renderer, ref world, views)
    if automatic
    {
        let left = (unwrap renderer.virtualTextureMounts.tryFind(0)).value
        let right = (unwrap renderer.virtualTextureMounts.tryFind(1)).value
        // The first view cuts to the other square before its old feedback can start a read.
        views[0].camera = views[1].camera
        let deadline = Time.monotonicMilliseconds() + 3000
        while Time.monotonicMilliseconds() < deadline and not right.atlas.isResident({0, 1, 0})
        {
            renderFeedbackViews(gpu, ref renderer, ref world, views)
            if not right.atlas.isResident({0, 1, 0})
            {
                Threading.Thread.sleep(1_ms)
            }
        }

        Swag.require(right.atlas.isResident({0, 1, 0}) and not left.atlas.isResident({0, 0, 0}))
        let manual = expect renderer.takeVirtualBaseColorFeedback(views[1].view)
        Swag.require(manual.requests.count == 1 and manual.requests[0].material == 1)
        return
    }

    for view, i in views
    {
        let feedback = expect renderer.takeVirtualBaseColorFeedback(view.view)
        Swag.require(feedback.requests.count == 1 and feedback.cameraOverflow == 0)
        let request = feedback.requests[0]
        Swag.require(request.material == i and request.page.mip == 0 and request.page.x == i)
    }

    renderFeedbackViews(gpu, ref renderer, ref world, views)
    expect renderer.resetView(views[1].view)
    let first = expect renderer.takeVirtualBaseColorFeedback(views[0].view)
    let cut = expect renderer.takeVirtualBaseColorFeedback(views[1].view)
    Swag.require(first.requests.count == 1 and first.requests[0].material == 0)
    Swag.require(cut.requests.isEmpty())

    renderFeedbackViews(gpu, ref renderer, ref world, views)
    renderer.unbindVirtualBaseColor(0)
    let stale = expect renderer.takeVirtualBaseColorFeedback(views[0].view)
    Swag.require(stale.requests.isEmpty())
}

#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    exerciseFeedbackViews(device)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    exerciseFeedbackViews(device)
}

// Batched admission applies a view's cut before it takes feedback and respects manual views.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    exerciseFeedbackViews(device, automatic: true)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    exerciseFeedbackViews(device, automatic: true)
}

func exerciseMaskedShadowFeedback(gpu: IDevice, virtual = false)
{
    if not gpu.features().fragmentStores
    {
        return
    }

    var scene = texturedSquare({})
    scene.textures[0].image = NoImage
    scene.materials[0].alphaMode = .Mask
    scene.materials[0].unlit = false
    scene.materials[0].doubleSided = true
    for ref uv in scene.meshes[0].primitives[0].texCoordSets[0]
    {
        deref uv = {0.25, 0.5}
    }

    var image = Pixel.Image.create(256, 8, .RGBA8)
    image.fill(Pixel.Color.fromRgb(255, 96, 20))
    var files = documentFiles()
    let path = files.write("virtual-shadow-pages.swagpack", [])
    expect Cook.VirtualTexture.cook(path.toString(), ref image, {usage: .Color})

    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    renderer.settings.shadows.enabled = true
    renderer.settings.shadows.atlasSize = 512
    renderer.settings.shadows.cascadeSize = 256
    renderer.settings.shadows.cascadeCount = 1
    renderer.settings.shadows.virtual.enabled = virtual
    renderer.settings.shadows.virtual.poolSize = 1024
    if virtual and not VirtualShadowMaps.supports(renderer.settings.shadows, 1, gpu.features())
    {
        return
    }

    expect renderer.upload(ref scene)
    expect renderer.bindVirtualBaseColor(0, path.toString(), capacity: 9, budget: 4 * 1024 * 1024)
    var world: RenderWorld
    world.extract(ref scene)
    let sun = Matrix4x4.createLookAt({0, 0, 3}, {0, 0, 0}, {0, 1, 0}).inverted()
    discard world.addLight({kind: .Directional, intensity: 2}, sun)
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(scene.bounds())

    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    discard expect gpu.readTargetTexels(target)
    let feedback = expect renderer.takeVirtualBaseColorFeedback()
    var cameraSamples, shadowSamples: u64
    for request in feedback.requests
    {
        Swag.require(request.material == 0 and request.page.mip == 0 and request.page.x == 0)
        if request.offscreen
        {
            shadowSamples += request.samples
        }
        else
        {
            cameraSamples += request.samples
        }
    }

    Swag.require(cameraSamples > 0 and shadowSamples > 0,
        Format.toString("virtual shadow mode %, camera samples %, shadow samples %", virtual, cameraSamples, shadowSamples))
    Console.printf("Virtual texture feedback with virtual shadows %: % camera, % shadow samples\n",
                   virtual, cameraSamples, shadowSamples)
}

// Masked shadow casters use their own partition even when the camera also needs the same page.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    exerciseMaskedShadowFeedback(device)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    exerciseMaskedShadowFeedback(device)
    exerciseMaskedShadowFeedback(device, virtual: true)
}

// Offscreen demand has its own admission limit and losing one view leaves the other view's reads alive.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    var scene = texturedSquare({})
    scene.textures[0].image = NoImage
    var image = Pixel.Image.create(1024, 512, .RGBA8)
    image.fill(Pixel.Color.fromRgb(255, 96, 20))
    var files = documentFiles()
    let path = files.write("virtual-demand-admission.swagpack", [])
    expect Cook.VirtualTexture.cook(path.toString(), ref image, {usage: .Color})
    var renderer = expect Renderer.create(device, {quality: .Reference})
    expect renderer.upload(ref scene)
    expect renderer.bindVirtualBaseColor(0, path.toString(), capacity: 12, budget: 4 * 1024 * 1024)
    let cut = renderer.createView()
    let live = renderer.createView()
    // Manual dispatch leaves all admissions queued until the test decides when to read them.
    let loader = Memory.new!{Streaming.Loader}()
    deref loader = Streaming.Loader.create({manual: true, stagingBudget: 8 * 1024 * 1024})
    renderer.virtualTextureLoader = loader
    renderer.virtualTextureReads  = 32

    var demands: Array!{VirtualBaseColorDemand}
    for i in 8_u32
    {
        demands.add({0, {1, i % 4, i / 4}, 10000, true})
    }

    for x in 3_u32
    {
        demands.add({0, {0, x, 0}, 16, false})
    }

    var first: VirtualBaseColorStreaming
    expect renderer.requestVirtualTextureLoads(loader, cut, 0, demands.toSlice(), ref first)
    Swag.require(first.requested == 5)
    Swag.require(renderer.virtualTextureLoads[0].demand.page.mip == 0)
    Swag.require(renderer.virtualTextureLoads[3].demand.offscreen and renderer.virtualTextureLoads[4].demand.offscreen)

    demands.clear()
    for i in 32_u32
    {
        demands.add({0, {0, i % 8, i / 8}, 64 - i, false})
    }

    var second: VirtualBaseColorStreaming
    expect renderer.requestVirtualTextureLoads(loader, live, 0, demands.toSlice(), ref second)
    Swag.require(second.requested == 27 and renderer.virtualTextureLoads.count == 32)
    expect renderer.resetView(cut)
    var published: VirtualBaseColorStreaming
    expect renderer.publishVirtualTextureLoads(loader, ref published)
    Swag.require(published.published == 0 and renderer.virtualTextureLoads.count == 27)
    for load in renderer.virtualTextureLoads
    {
        Swag.require(load.view.generation == live.generation)
        loader.waitFor(load.request)
    }

    expect renderer.publishVirtualTextureLoads(loader, ref published)
    Swag.require(published.published == 4 and renderer.virtualTextureLoads.count == 23)
    let mount = (unwrap renderer.virtualTextureMounts.tryFind(0)).value
    for x in 4_u32
    {
        Swag.require(mount.atlas.isResident({0, x, 0}))
    }

    renderer.unbindVirtualBaseColor(0)
    Swag.require(renderer.virtualTextureLoads.isEmpty() and not renderer.virtualTextureLoader)
}
