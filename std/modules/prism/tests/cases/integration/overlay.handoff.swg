#global private

using Core, Core.Math, Core.Threading, Gpu.Vulkan

private struct ReadHostBuffer
{
    source, destination: GraphResource
    size: u64
}

impl IRenderPass for ReadHostBuffer
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        commands.copyBuffer(graph.buffer(.source), 0, graph.buffer(.destination), 0, .size)
    }
}

struct HostPollingDevice
{
    using base: DeviceProxy
    timeline: Gpu.ISubmissionTicketPolling
    polls:    u32
}

impl IDevice for HostPollingDevice {}

impl Gpu.ISubmissionTicketPolling for HostPollingDevice
{
    mtd impl pollSubmissionTicket(ticket: SubmitTicket)->bool fail
    {
        .polls += 1
        return try .timeline.pollSubmissionTicket(ticket)
    }
}

// A host copy releases a buffer to graphics. The graph reads it back and returns it
// for the host to overwrite. Its wrapper exposes ticket polling. Both frames preserve the uploaded bytes.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let native: IDevice = device
    let timeline        = expect cast(Gpu.ISubmissionTicketPolling, native)
    var wrapped         = HostPollingDevice{base: {device: native}, timeline}
    let gpu:    IDevice = ref wrapped
    Swag.require(not (gpu is Gpu.ISubmissionTicketValidation))
    let values = [107_u32, 29, 0xA02355AF, 0x5237]
    let bytes = Swag.makeSlice(cast([*] const u8, ref values), #sizeof(values))
    let source = expect gpu.createBuffer({size: bytes.count, usage: .CopySource, memory: .Upload}, bytes)
    defer gpu.destroyBuffer(source)
    let input = expect gpu.createBuffer({size: bytes.count, usage: .Storage | .CopySource | .CopyDest}, [])
    defer gpu.destroyBuffer(input)
    let output = expect gpu.createBuffer({size: bytes.count, usage: .CopyDest, memory: .Readback}, [])
    defer gpu.destroyBuffer(output)

    var copy: CommandList
    copy.barrier(Barrier.ofBuffer(source, .AnyRead, .CopySource))
    copy.barrier(Barrier.ofBuffer(input, .AnyRead, .CopyDest))
    copy.copyBuffer(source, 0, input, 0, bytes.count)
    var release = Barrier.ofBuffer(input, .CopyDest, .CopyDest)
    release.fromQueue = .Transfer
    release.toQueue   = .Graphics
    copy.barrier(release)
    let lists: [1] *const CommandList = [ref copy]
    let ready = expect gpu.submit({queue: .Transfer, lists: lists})

    var graph: RenderGraph
    defer graph.release(gpu)
    graph.begin()
    var overlays: Array!{OverlayRecorder}
    var outputDraws, screenDraws: OverlayLatePasses
    var overlay = OverlayGraph{graph: ref graph, recorders: ref overlays, output: ref outputDraws, screen: ref screenDraws}
    let imported = overlay.importBufferAfter("host upload", input, ready, .CopyDest, returnToProducer: true).id
    let duplicate = overlay.importBufferAfter("same upload", input, ready, .CopyDest, returnToProducer: true).id
    Swag.require(imported.id == duplicate.id)
    let readback = graph.importBuffer("readback", output, .CopyDest)
    let pass = graph.addPass("read the host upload", .Copy)
    graph.use(pass, imported, .CopySource)
    graph.use(pass, readback, .CopyDest)
    var recorder = ReadHostBuffer{imported, readback, bytes.count}
    let recorders: [1] IRenderPass = [ref recorder]
    expect graph.execute(gpu, recorders)
    let returned = graph.tickets.back()
    Swag.require(returned.queue == .Graphics)

    let nextValues = [1013_u32, 99, 0x4423355A, 0x7233]
    let nextBytes = Swag.makeSlice(cast([*] const u8, ref nextValues), #sizeof(nextValues))
    let nextSource = expect gpu.createBuffer({size: nextBytes.count, usage: .CopySource, memory: .Upload}, nextBytes)
    defer gpu.destroyBuffer(nextSource)
    let nextOutput = expect gpu.createBuffer({size: nextBytes.count, usage: .CopyDest, memory: .Readback}, [])
    defer gpu.destroyBuffer(nextOutput)

    var acquire = release
    acquire.fromQueue = .Graphics
    acquire.toQueue   = .Transfer
    var rewrite: CommandList
    rewrite.barriers([acquire, Barrier.ofBuffer(nextSource, .AnyRead, .CopySource)])
    rewrite.copyBuffer(nextSource, 0, input, 0, nextBytes.count)
    rewrite.barrier(release)
    let updated = expect gpu.submit({queue: .Transfer, lists: [ref rewrite], waits: [returned]})

    // Two issuers can have the same point on the same kind of queue. Validating the local
    // producer must not make the foreign ticket usable on the next import.
    let foreignInput = expect gpu.createBuffer({size: bytes.count, usage: .CopySource}, [])
    defer gpu.destroyBuffer(foreignInput)
    let other = openStageDevice()
    defer CpuDevice.close(other)
    let cpu: IDevice = other
    var foreign = expect cpu.submit({queue: .Transfer, lists: []})
    while foreign.value < updated.value
    {
        foreign = expect cpu.submit({queue: .Transfer, lists: []})
    }

    Swag.require(foreign.queue == updated.queue and foreign.value == updated.value and foreign != updated)
    graph.begin()
    recorder.source = overlay.importBufferAfter("local overwrite", input, updated, .CopyDest).id
    recorder.destination = graph.importBuffer("new readback", nextOutput, .CopyDest)
    let rejected = overlay.importBufferAfter("foreign upload", foreignInput, foreign).id
    let invalid  = graph.addPass("reject a foreign producer after a local one", .Copy)
    graph.use(invalid, recorder.source, .CopySource)
    graph.use(invalid, rejected, .CopySource)
    graph.use(invalid, recorder.destination, .CopyDest)
    let beforeInvalid = device.graphicsTicket()
    wrapped.polls = 0
    requireError(try graph.execute(gpu, recorders), message: "the producer ticket of 'foreign upload' names no usable submission on this device")
    Swag.require(wrapped.polls == 2 and graph.tickets.isEmpty() and device.graphicsTicket() == beforeInvalid)

    graph.begin()
    recorder.source = overlay.importBufferAfter("host overwrite", input, updated, .CopyDest, returnToProducer: true).id
    recorder.destination = graph.importBuffer("new readback", nextOutput, .CopyDest)
    let next = graph.addPass("read the host overwrite", .Copy)
    graph.use(next, recorder.source, .CopySource)
    graph.use(next, recorder.destination, .CopyDest)
    expect graph.execute(gpu, recorders)
    expect gpu.wait(graph.tickets.back())
    expect gpu.invalidateBuffer(output, 0, bytes.count)
    expect gpu.invalidateBuffer(nextOutput, 0, nextBytes.count)
    Swag.require(Slice.equals(expect gpu.mapBuffer(output), bytes))
    Swag.require(Slice.equals(expect gpu.mapBuffer(nextOutput), nextBytes))
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

struct HostTexturePush
{
    texture, sampler, offset: u32
}

func hostTextureMips(texture, sampler: u32)->Shading.F32x4
{
    let base = Shading.sampleTexture(texture, sampler, [0.5, 0.5], 0)
    let mip  = Shading.sampleTexture(texture, sampler, [0.5, 0.5], 1)
    return [base.x, mip.y, 0, 1]
}

#[Swag.Shader.Fragment]
func sampleHostTexture(push: HostTexturePush)->Shading.F32x4 => hostTextureMips(push.texture, push.sampler)

#[Swag.Shader.Fragment]
func sampleIndirectHostTexture(push: HostTexturePush)->Shading.F32x4 => hostTextureMips(push.texture + push.offset, push.sampler)

struct SampleHostTexture
{
    texture:  TextureHandle
    sampled:  Descriptor
    ready:    SubmitTicket
    pipeline: PipelineHandle
    entries:  HostTexturePush
    indirect: bool
    scoped:   bool
}

impl IRenderOverlay for SampleHostTexture
{
    mtd impl declare(_: IDevice, _: *const OverlayContext, graph: *OverlayGraph) fail
    {
        let input = graph.importTextureAfter("host texture", .texture, .ready, .CopyDest, returnToProducer: true)
        let pass  = graph.addScreenDraw("sample host texture", me)
        graph.sample(pass, input)
        let binding = OverlayShaderBinding.forTexture(input, .sampled)
        try graph.validateShaderAccess(pass, Swag.Shader.of(Shading.coverScreen), ref .entries, [])
        if .indirect
        {
            let candidates = [binding]
            try graph.validateShaderAccess(pass, Swag.Shader.of(sampleIndirectHostTexture), ref .entries, [],
                                           indirectBindings: candidates[until .scoped ? 1 : 0])
        }
        else
        {
            try graph.validateShaderAccess(pass, Swag.Shader.of(sampleHostTexture), ref .entries, [binding])
        }
    }

    mtd impl release(_: IDevice) {}
}

impl IOverlayRecorder for SampleHostTexture
{
    mtd impl record(commands: *CommandList)
    {
        commands.setPipeline(.pipeline)
        commands.setPushConstants(.entries)
        commands.draw(3)
    }
}

// Transfer writes two mips for a graphics overlay that samples one channel from each.
// The view returns the texture for a mip overwrite. The next view samples the retained mip
// and the new one through an indirect index after its scope is accepted.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let texels: [20] u8 = [255, 0, 0, 255, 255, 0, 0, 255, 255, 0, 0, 255, 255, 0, 0, 255, 0, 255, 0, 255]
    let source = expect gpu.createBuffer({size: texels.count, usage: .CopySource, memory: .Upload}, texels)
    defer gpu.destroyBuffer(source)
    let texture = expect gpu.createTexture({width: 2, height: 2, format: .Rgba8, levels: 2}, [])
    defer gpu.destroyTexture(texture)
    let sampled = expect gpu.createTextureDescriptor(texture)
    defer gpu.destroyDescriptor(sampled)
    let sampler = expect gpu.createSampler({magFilter: .Nearest, minFilter: .Nearest, mipFilter: .Nearest})
    defer gpu.destroySampler(sampler)
    let samplerEntry = expect gpu.createSamplerDescriptor(sampler)
    defer gpu.destroyDescriptor(samplerEntry)
    let target = expect gpu.createTarget({width: 16, height: 12})
    let second = expect gpu.createTarget({width: 16, height: 12})
    defer gpu.destroyTarget(second)
    defer gpu.destroyTarget(target)
    let direct   = Swag.Shader.of(sampleHostTexture)
    let indirect = Swag.Shader.of(sampleIndirectHostTexture)
    Swag.require(direct.hasResourceInfo and not indirect.hasResourceInfo and indirect.hasResourceTableInfo)
    var desc = PipelineDesc{shaders: {Swag.Shader.of(Shading.coverScreen), direct, name: "test.sampleHostTexture"},
                            cullMode: .None, depthTest: false, depthWrite: false, pushConstantBytes: #sizeof(HostTexturePush),
                            attachments: {color: .Rgba8, samples: 1}}
    let pipeline = expect gpu.createPipeline(desc)
    defer gpu.destroyPipeline(pipeline)
    desc.shaders = {Swag.Shader.of(Shading.coverScreen), indirect, name: "test.sampleIndirectHostTexture"}
    let indirectPipeline = expect gpu.createPipeline(desc)
    defer gpu.destroyPipeline(indirectPipeline)

    var renderer = studioRenderer(gpu)
    var scene = screenCube()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())

    var toCopy = Barrier.ofTexture(texture, .CopyDest, .CopyDest)
    toCopy.toQueue = .Transfer
    var ownership: CommandList
    ownership.barrier(Barrier.ofTexture(texture, .ShaderRead, .CopyDest))
    ownership.barriers([toCopy], separate: true)
    let available = expect gpu.submit({queue: .Graphics, lists: [ref ownership]})

    var copy: CommandList
    copy.barriers([toCopy, Barrier.ofBuffer(source, .AnyRead, .CopySource)])
    copy.copyBufferToTexture(source, 0, {texture})
    copy.copyBufferToTexture(source, 16, {texture, level: 1})
    var release = Barrier.ofTexture(texture, .CopyDest, .CopyDest)
    release.fromQueue = .Transfer
    release.toQueue   = .Graphics
    copy.barrier(release)
    let lists: [1] *const CommandList = [ref copy]
    let ready = expect gpu.submit({queue: .Transfer, lists: lists, waits: [available]})

    var overlay = SampleHostTexture{texture, sampled, ready, pipeline, {sampled.index, samplerEntry.index}}
    let overlays: [1] IRenderOverlay = [ref overlay]
    var views: [1] RenderView = [{view: renderer.createView(), camera, target, settings: renderer.settings,
                                 background: {0, 0, 0, 1}, overlays}]
    var reports: [1] ViewSubmission
    expect renderer.renderViews(ref world, views, reports)
    let returned = reports[0].tickets[cast(u32, QueueKind.Graphics)]
    Swag.require(reports[0].status == .Submitted and returned.isValid())

    let blue: [4] u8 = [0, 0, 255, 255]
    let replacement = expect gpu.createBuffer({size: blue.count, usage: .CopySource, memory: .Upload}, blue)
    defer gpu.destroyBuffer(replacement)
    var rewrite: CommandList
    rewrite.barriers([toCopy, Barrier.ofBuffer(replacement, .AnyRead, .CopySource)])
    rewrite.copyBufferToTexture(replacement, 0, {texture, level: 1})
    rewrite.barrier(release)
    overlay.ready   = expect gpu.submit({queue: .Transfer, lists: [ref rewrite], waits: [returned]})
    overlay.pipeline = indirectPipeline
    overlay.entries  = {sampled.index - 1, samplerEntry.index, 1}
    overlay.indirect = true
    views[0].target  = second
    let before = device.graphicsTicket()
    let error  = Format.toString("render overlay pass 'sample host texture' shader '%' needs an indirect scope for binding 0", indirect.name)
    requireError(try renderer.renderViews(ref world, views, reports), Errors.BadParameterError, message: error)
    Swag.require(reports[0].status == .Failed and device.graphicsTicket() == before)

    overlay.scoped = true
    expect renderer.renderViews(ref world, views, reports)
    Swag.require(reports[0].status == .Submitted)

    let image = expect Prism.readTarget(gpu, target)
    let updated = expect Prism.readTarget(gpu, second)
    Swag.require(image.pixelColor(8, 6).argb == Pixel.Argb.Yellow)
    Swag.require(updated.pixelColor(8, 6).argb == Pixel.Argb.Red)
    Swag.require(device.stats().stateMismatches == 0)
    Swag.require(device.stats().validationMessages == 0)
}


var g_RealGraphSubmit: maybe PFN_vkQueueSubmit2
var g_GraphSubmitCount: u32

#[Swag.CallingConvention(.C)]
func failSecondGraphSubmit(queue: VkQueue, count: u32, infos: maybe [*] const VkSubmitInfo2, fence: VkFence)->VkResult
{
    g_GraphSubmitCount += 1
    if g_GraphSubmitCount == 2
    {
        return .VK_ERROR_OUT_OF_HOST_MEMORY
    }

    return (unwrap g_RealGraphSubmit)(queue, count, infos, fence)
}

struct HostWaitOverlay
{
    buffer: BufferHandle
    ready:  SubmitTicket
}

impl IRenderOverlay for HostWaitOverlay
{
    mtd impl declare(_: IDevice, _: *const OverlayContext, graph: *OverlayGraph) fail
    {
        let input = graph.importBufferAfter("host queue dependency", .buffer, .ready)
        let pass = graph.addScreenDraw("after the host submission", me)
        graph.use(pass, input, .StorageRead)
    }

    mtd impl release(_: IDevice) {}
}

impl IOverlayRecorder for HostWaitOverlay
{
    mtd impl record(_: *CommandList) {}
}

// The host can retire a failed view's accepted GPU work and stop after this batch.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let primary = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(primary)
    let secondary = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(secondary)
    let input = expect gpu.createBuffer({size: 16, usage: .Storage}, [])
    defer gpu.destroyBuffer(input)

    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    let scene = screenCube()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let settings = RenderSettings{neutralLighting: true, samples: 1}
    var views: [2] RenderView = [
        {view: renderer.createView(), target: primary, camera, settings},
        {view: renderer.createView(), target: secondary, camera, settings}]

    // Warm up the same view so the next native submissions belong to the frame graph.
    var prior: [1] ViewSubmission
    expect renderer.renderViews(ref world, [views[0]], prior)
    expect prior[0].waitForUses(gpu)
    Swag.require(prior[0].status == .Submitted and expect prior[0].pollReady(gpu))

    var release = Barrier.ofBuffer(input, .AnyRead, .AnyRead)
    release.fromQueue = .Transfer
    release.toQueue   = .Graphics
    var producer: CommandList
    producer.barrier(release)
    let lists: [1] *const CommandList = [ref producer]
    let ready = expect gpu.submit({queue: .Transfer, lists})
    let before = device.graphicsTicket().value
    var overlay = HostWaitOverlay{input, ready}
    let overlays: [1] IRenderOverlay = [ref overlay]
    views[0].overlays = overlays

    var reports: [2] ViewSubmission
    var graph: TaskGraph
    discard expect renderer.scheduleViews(ref graph, ref world, views, reports)
    scope
    {
        g_GraphSubmitCount = 0
        let submit = Gpu.Diagnostics.exchangeQueueSubmitEntry(device, ref failSecondGraphSubmit)
        g_RealGraphSubmit = submit
        defer discard Gpu.Diagnostics.exchangeQueueSubmitEntry(device, submit)
        requireError(try graph.run(), ResultError)
        Swag.require(g_GraphSubmitCount == 2)
    }

    let failed = ref reports[0]
    Swag.require(failed.status == .Failed and failed.serial == prior[0].serial + 1)
    let accepted = failed.tickets[cast(u32, QueueKind.Graphics)]
    Swag.require(accepted.isValid() and accepted.value > before and accepted.value == device.graphicsTicket().value)
    Swag.require(reports[1].status == .Skipped and reports[1].serial == 0)
    for ticket in reports[1].tickets
    {
        Swag.require(not ticket.isValid())
    }

    Swag.require(not (expect failed.pollReady(gpu)))
    expect failed.waitForUses(gpu)
    Swag.require(gpu.isComplete(accepted))
    Swag.require(not (expect failed.pollReady(gpu)))
    expect gpu.wait(ready)
    renderer.destroyView(views[0].view)
    renderer.destroyView(views[1].view)
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

struct ClearRetryTextures { transient, history: GraphResource }

impl IRenderPass for ClearRetryTextures
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        commands.beginTexturePass({graph.texture(.transient)}, {0.25, 0.125, 0.0625, 1})
        commands.endPass()
        commands.beginTexturePass({graph.texture(.history)}, {0.25, 0.125, 0.0625, 1})
        commands.endPass()
    }
}

struct ClearRetryDisplay { display: GraphResource }

impl IRenderPass for ClearRetryDisplay
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        commands.beginPass(graph.target(.display), {0.5, 0.25, 0.125, 1})
        commands.endPass()
    }
}

// One graphics batch has written both images when the wait-dependent batch fails. A retry
// on the same live device can draw without reusing the failed frame's planned GPU states.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let input = expect gpu.createBuffer({size: 16, usage: .Storage | .CopyDest}, [])
    defer gpu.destroyBuffer(input)
    var release = Barrier.ofBuffer(input, .AnyRead, .AnyRead)
    release.fromQueue = .Transfer
    release.toQueue   = .Graphics
    var handoff: CommandList
    handoff.barrier(release)
    let lists: [1] *const CommandList = [ref handoff]
    let ready = expect gpu.submit({queue: .Transfer, lists})
    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)
    var graph = RenderGraph{aliasing: true}
    defer graph.release(gpu)

    let desc = TextureDesc{width: 16, height: 16, format: .Rgba16Float, mipmaps: false, renderable: true}
    for attempt in 2
    {
        graph.begin()
        let shown = graph.importTarget("display", target)
        let scratch = graph.createTexture("scratch", desc)
        let history = graph.createHistory("history", desc)
        Swag.require(not graph.isHistoryValid(history.previous))
        let build = graph.addPass("build")
        graph.write(build, scratch)
        graph.write(build, history.current)
        let draw = graph.addPass("draw")
        graph.read(draw, scratch)
        graph.read(draw, history.current)
        graph.write(draw, shown)
        if attempt == 0
        {
            let buffer = graph.importBuffer("host submission", input, ready: ready)
            graph.read(draw, buffer)
        }

        var prepare = ClearRetryTextures{scratch, history.current}
        var present = ClearRetryDisplay{shown}
        let recorders: [2] IRenderPass = [ref prepare, ref present]
        if attempt == 0
        {
            let parts = expect graph.beginExecution(gpu, recorders)
            graph.recordPieces(parts, recorders)
            // Submit the initialization of newly created textures before counting graph batches.
            var flush: CommandList
            discard expect submitList(gpu, ref flush)

            g_GraphSubmitCount = 0
            let submit = Gpu.Diagnostics.exchangeQueueSubmitEntry(device, ref failSecondGraphSubmit)
            g_RealGraphSubmit = submit
            defer discard Gpu.Diagnostics.exchangeQueueSubmitEntry(device, submit)
            requireError(try graph.endExecution(gpu, recorders), ResultError)
            Swag.require(g_GraphSubmitCount == 2 and graph.submissions().count == 1)
        }
        else
        {
            expect graph.execute(gpu, recorders)
            let image = expect Prism.readTarget(gpu, target)
            Swag.require(Math.abs(cast(s32, image.pixelColor(4, 4).r) - 128) <= 1)
            Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
        }
    }
}

struct WriteImportedMip
{
    source, destination: GraphResource
}

impl IRenderPass for WriteImportedMip
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        commands.copyBufferToTexture(graph.buffer(.source), 0, graph.textureMipView(.destination))
    }
}

// The graph writes an independently owned mip while returning a different mip
// to the host transfer queue. The host can overwrite its mip and pass it back.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let texture = expect gpu.createTexture({width: 2, height: 2, format: .Rgba8, levels: 2}, [])
    defer gpu.destroyTexture(texture)
    let red: [16] u8 = [255, 0, 0, 255, 255, 0, 0, 255, 255, 0, 0, 255, 255, 0, 0, 255]
    let green: [4] u8 = [0, 255, 0, 255]
    let blue: [16] u8 = [0, 0, 255, 255, 0, 0, 255, 255, 0, 0, 255, 255, 0, 0, 255, 255]
    let initial = expect gpu.createBuffer({size: red.count, usage: .CopySource, memory: .Upload}, red)
    let independent = expect gpu.createBuffer({size: green.count, usage: .CopySource, memory: .Upload}, green)
    let replacement = expect gpu.createBuffer({size: blue.count, usage: .CopySource, memory: .Upload}, blue)
    defer gpu.destroyBuffer(initial)
    defer gpu.destroyBuffer(independent)
    defer gpu.destroyBuffer(replacement)

    var transition = Barrier.ofTexture(texture, .ShaderRead, .CopyDest)
    transition.levelCount = 1
    var toHost = transition
    toHost.before = .CopyDest
    toHost.toQueue = .Transfer
    var toGraph = toHost
    toGraph.fromQueue = .Transfer
    toGraph.toQueue = .Graphics
    var ownership: CommandList
    ownership.barrier(transition)
    ownership.barriers([toHost], separate: true)
    let available = expect gpu.submit({lists: [ref ownership]})

    var copy: CommandList
    copy.barriers([toHost, Barrier.ofBuffer(initial, .AnyRead, .CopySource)])
    copy.copyBufferToTexture(initial, 0, {texture, level: 0})
    copy.barrier(toGraph)
    let ready = expect gpu.submit({queue: .Transfer, lists: [ref copy], waits: [available]})

    var graph: RenderGraph
    defer graph.release(gpu)
    graph.begin()
    let colorSource = graph.importBuffer("green texel", independent)
    let colorMip = graph.importTextureMip("independent mip", texture, 1, .ShaderRead)
    discard graph.importTextureMip("return uploaded mip", texture, 0, .CopyDest, ready, returnToProducer: true)
    let prefix = graph.addPass("write the independent mip", .Copy)
    graph.use(prefix, colorSource, .CopySource)
    graph.use(prefix, colorMip, .CopyDest)
    var write = WriteImportedMip{colorSource, colorMip}
    expect graph.execute(gpu, [ref write])
    let returned = graph.tickets.back()
    Swag.require(returned.queue == .Graphics)

    var rewrite: CommandList
    rewrite.barriers([toHost, Barrier.ofBuffer(replacement, .AnyRead, .CopySource)])
    rewrite.copyBufferToTexture(replacement, 0, {texture, level: 0})
    rewrite.barrier(toGraph)
    let updated = expect gpu.submit({queue: .Transfer, lists: [ref rewrite], waits: [returned]})

    graph.begin()
    let rewritten = graph.importTextureMip("rewritten mip", texture, 0, .CopyDest, updated)
    let acquire = graph.addPass("acquire the host overwrite", .Barriers)
    graph.use(acquire, rewritten, .ImportState)
    var onlyBarriers: GraphBarrierPass
    expect graph.execute(gpu, [ref onlyBarriers])
    expect gpu.wait(graph.tickets.back())
    let high = expect gpu.readTextureTexels({texture, level: 0})
    let low = expect gpu.readTextureTexels({texture, level: 1})
    Swag.require(high.bytes.toSlice() == blue and low.bytes.toSlice() == green)
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}
