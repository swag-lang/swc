#global private

using Core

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

// A host copy releases a buffer to graphics. The graph reads it back and returns it
// for the host to overwrite. Both frames use queue waits and preserve the uploaded bytes.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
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

    let other = openStageDevice()
    defer CpuDevice.close(other)
    let cpu: IDevice = other
    let foreign = expect cpu.submit({queue: .Transfer, lists: []})
    graph.begin()
    recorder.source = overlay.importBufferAfter("foreign upload", input, foreign).id
    recorder.destination = graph.importBuffer("readback", output, .CopyDest)
    let invalid = graph.addPass("reject a foreign ticket", .Copy)
    graph.use(invalid, recorder.source, .CopySource)
    graph.use(invalid, recorder.destination, .CopyDest)
    requireError(try graph.execute(gpu, recorders), message: "the producer ticket of 'foreign upload' names no usable submission on this device")
    Swag.require(graph.tickets.isEmpty())
}

const HostTextureFragment = #run testStage("sampleHostTexture", """
    struct HostTexturePush
    {
        texture, sampler: u32
    }

    #[Swag.Shader.Fragment]
    func sampleHostTexture(push: HostTexturePush)->F32x4
    {
        let base = sampleTexture(push.texture, push.sampler, [0.5, 0.5], 0)
        let mip  = sampleTexture(push.texture, push.sampler, [0.5, 0.5], 1)
        return [base.x, mip.y, 0, 1]
    }
    """)

struct SampleHostTexture
{
    texture:  TextureHandle
    ready:    SubmitTicket
    pipeline: PipelineHandle
    entries:  [2] u32
}

impl IRenderOverlay for SampleHostTexture
{
    mtd impl declare(_: IDevice, _: *const OverlayContext, graph: *OverlayGraph) fail
    {
        let input = graph.importTextureAfter("host texture", .texture, .ready, .CopyDest, returnToProducer: true)
        let pass  = graph.addScreenDraw("sample host texture", me)
        graph.sample(pass, input)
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
// The view returns the texture for a mip overwrite, and the next view samples the retained mip
// together with the new one. Both views submit before either target is read back.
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
    let pipeline = expect gpu.createPipeline({shaders: {CoverScreenSwag, HostTextureFragment, name: "test.sampleHostTexture"},
                                              cullMode: .None, depthTest: false, depthWrite: false, pushConstantBytes: 8,
                                              attachments: {color: .Rgba8, samples: 1}})
    defer gpu.destroyPipeline(pipeline)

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

    var overlay = SampleHostTexture{texture, ready, pipeline, [sampled.index, samplerEntry.index]}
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
    overlay.ready = expect gpu.submit({queue: .Transfer, lists: [ref rewrite], waits: [returned]})
    views[0].target = second
    expect renderer.renderViews(ref world, views, reports)
    Swag.require(reports[0].status == .Submitted)

    let image = expect Prism.readTarget(gpu, target)
    let updated = expect Prism.readTarget(gpu, second)
    Swag.require(image.pixelColor(8, 6).argb == Pixel.Argb.Yellow)
    Swag.require(updated.pixelColor(8, 6).argb == Pixel.Argb.Red)
    Swag.require(device.stats().stateMismatches == 0)
    Swag.require(device.stats().validationMessages == 0)
}
