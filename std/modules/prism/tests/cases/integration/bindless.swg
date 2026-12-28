#global private

using Core, Core.Math

// Push constants of the bindless shaders of these tests.
struct ExplicitConstants
{
    first:  u32     // Texture or buffer index.
    second: u32     // Sampler index, or a base value.
    third:  u32
    fourth: u32
}

// Samples the texture and the sampler its push constants index.
const SampleFragment = #run testStage("sampleCenter", """
    struct SamplePush
    {
        texture: u32
        sampler: u32
        unused:  U32x2
    }

    #[Swag.Shader.Fragment]
    func sampleCenter(push: SamplePush)->F32x4 => sampleTexture(push.texture, push.sampler, [0.5, 0.5])
    """)

// Writes the value `base` plus its invocation index into the storage buffer its push constants
// index.
const FillCompute = #run testStage("fillValues", """
    struct FillPush
    {
        values: u32
        base:   u32
        unused: U32x2
    }

    #[Swag.Shader.Compute(4)]
    func fillValues(push: FillPush)
    {
        let at = Swag.Shader.globalInvocationId().x
        writableAt!{u32}(push.values)[at] = push.base + at
    }
    """)

// Submits one side of an ownership transfer on its queue.
func submitQueueBarrier(gpu: IDevice, barrier: Barrier, queue: QueueKind, waits: [..] const SubmitTicket = [])->SubmitTicket
{
    var commands: CommandList
    commands.barrier(barrier)
    let lists: [1] *const CommandList = [ref commands]
    return expect gpu.submit(SubmitDesc{queue, lists, waits})
}

// The device reports Vulkan, its driver, and the features Prism relies on: compute, storage
// buffers, indirect commands and timestamps, with the push constant block every backend offers.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let features     = gpu.features()
    Console.printf("prism device: %, compute %\n", features.name, features.compute)
    Swag.require(Utf8.startsWith(features.name, "Vulkan"))
    Swag.require(features.compute and features.storageBuffers and features.indirect and features.timestamps)
    Swag.require(features.maxPushConstantBytes == 128 and features.maxBindlessTextures > 0)
}

// Bindless entries reach a draw through its push constants, which pick the texture and the sampler, and an indirect draw reads its arguments from a buffer.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    let redPixel:   [4] u8 = [255, 0, 0, 255]
    let greenPixel: [4] u8 = [0, 255, 0, 255]
    let red                = expect gpu.createTexture({width: 1, height: 1, format: .Rgba8, mipmaps: false}, redPixel)
    let green              = expect gpu.createTexture({width: 1, height: 1, format: .Rgba8, mipmaps: false}, greenPixel)
    let sampler            = expect gpu.createSampler({magFilter: .Nearest, minFilter: .Nearest, mipFilter: .None})
    let redEntry           = expect gpu.createTextureDescriptor(red)
    let greenEntry         = expect gpu.createTextureDescriptor(green)
    let samplerEntry       = expect gpu.createSamplerDescriptor(sampler)
    let target             = expect gpu.createTarget({width: 8, height: 8})

    let pipeline = expect gpu.createPipeline({shaders: {CoverScreenSwag, SampleFragment, name: "test.SampleFragment"},
                                              cullMode: .None,
                                              depthTest: false,
                                              pushConstantBytes: cast(u32, #sizeof(ExplicitConstants)),
                                              attachments: {color: .Rgba8, samples: 1}})

    func drawWith(gpu: IDevice, pipeline: PipelineHandle, target: TargetHandle, constants: ExplicitConstants, indirect: BufferHandle)->u32
    {
        var commands: CommandList
        commands.beginPass(target, {0, 0, 1, 1})
        commands.setPipeline(pipeline)
        commands.setPushConstants(constants)
        if indirect.isValid()
        {
            commands.drawIndirect(indirect, 0, 1)
        }
        else
        {
            commands.draw(3)
        }

        commands.endPass()
        let lists: [1] *const CommandList = [ref commands]
        let ticket = expect gpu.submit(SubmitDesc{lists: lists})
        expect gpu.wait(ticket)
        Swag.require(gpu.isComplete(ticket))
        return (expect Prism.readTarget(gpu, target)).pixelColor(4, 4).argb
    }

    Swag.require(drawWith(gpu, pipeline, target, {greenEntry.index, samplerEntry.index}, {}) == Pixel.Argb.Lime)
    Swag.require(drawWith(gpu, pipeline, target, {redEntry.index, 0}, {}) == Pixel.Argb.Red)

    // A destroyed entry is no longer drawn: its index is reused by the next one.
    gpu.destroyDescriptor(redEntry)
    let reused = expect gpu.createTextureDescriptor(green)
    Swag.require(reused.index == redEntry.index)
    gpu.destroyDescriptor(redEntry)
    let independent = expect gpu.createTextureDescriptor(red)
    defer gpu.destroyDescriptor(independent)
    Swag.require(independent.index != reused.index)
    Swag.require(drawWith(gpu, pipeline, target, {independent.index, 0}, {}) == Pixel.Argb.Red)
    Swag.require(drawWith(gpu, pipeline, target, {reused.index, samplerEntry.index}, {}) == Pixel.Argb.Lime)

    if gpu.features().indirect
    {
        let arguments: [4] u32 = [3, 1, 0, 0]
        let indirect = expect gpu.createBuffer(BufferDesc{size: 16, usage: .Indirect}, Swag.makeSlice(cast([*] const u8, ref arguments[0]), 16))
        Swag.require(drawWith(gpu, pipeline, target, {reused.index, 0}, indirect) == Pixel.Argb.Lime)
    }
}

// A compute pass fills a storage buffer through its descriptor, directly and from indirect
// arguments, a barrier makes the writes visible to a copy, and the copy reaches readback memory
// the CPU reads once the ticket completes. Timestamps increase and the counters cover both dispatches.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().compute
    {
        requireError(try gpu.createComputePipeline({shaders: {compute: FillCompute, name: "test.FillCompute"}}))
        return
    }

    let values          = expect gpu.createBuffer(BufferDesc{size: 64, usage: .Storage | .CopySource}, [])
    let readback        = expect gpu.createBuffer(BufferDesc{size: 64, usage: .CopyDest, memory: .Readback}, [])
    let groups: [3] u32 = [2, 1, 1]
    let indirect        = expect gpu.createBuffer(BufferDesc{size: 12, usage: .Indirect}, Swag.makeSlice(cast([*] const u8, ref groups[0]), 12))
    let entry           = expect gpu.createBufferDescriptor(values, 0, 0)
    let timer           = expect gpu.createQueryPool(2)
    let fill            = expect gpu.createComputePipeline({shaders: {compute: FillCompute, name: "test.FillCompute"}, pushConstantBytes: cast(u32, #sizeof(ExplicitConstants))})

    with var handover = Barrier.ofBuffer(indirect, .AnyRead, .AnyRead)
    {
        .toQueue = .Compute
    }

    let uploaded = submitQueueBarrier(gpu, handover, .Graphics)

    // Sixteen values from 100, then the first eight again from 200 through the indirect grid.
    var commands: CommandList
    commands.barrier(handover)
    var counters: QueryPoolHandle
    defer gpu.destroyQueryPool(counters)
    if gpu is IPipelineStatistics as statistics where gpu.features().pipelineStatistics
    {
        counters = expect statistics.createPipelineStatisticsPool(.Compute, 1)
        commands.setPipelineStatisticsQuery(counters, 0)
    }

    commands.resetQueries(timer, 0, 2)
    commands.writeTimestamp(timer, 0)
    commands.barrier(Barrier.ofBuffer(values, .AnyRead, .ShaderWrite))
    commands.setPipeline(fill)
    commands.setPushConstants(ExplicitConstants{entry.index, 100})
    commands.dispatch(4)
    commands.barrier(Barrier.ofBuffer(values, .ShaderWrite, .ShaderWrite))
    commands.setPushConstants(ExplicitConstants{entry.index, 200})
    commands.dispatchIndirect(indirect)
    commands.barrier(Barrier.ofBuffer(values, .ShaderWrite, .CopySource))
    commands.copyBuffer(values, 0, readback, 0, 64)
    commands.barrier(Barrier.ofBuffer(values, .CopySource, .AnyRead))
    commands.writeTimestamp(timer, 1)
    let lists: [1] *const CommandList = [ref commands]
    let ticket = expect gpu.submit(SubmitDesc{queue: .Compute, lists, waits: [uploaded]})
    expect gpu.wait(ticket)

    expect gpu.invalidateBuffer(readback, 0, 64)
    let bytes = expect gpu.mapBuffer(readback)
    for index in 16
    {
        var value: u32
        Memory.copy(ref value, bytes.buffer + index * 4, 4)
        Swag.require(value == (index < 8 ? 200 + index : 100 + index))
    }

    var times: [2] u64
    expect gpu.readTimestamps(timer, 0, times)
    Swag.require(times[1] >= times[0] and times[0] > 0)
    if gpu is IPipelineStatistics as statistics where counters.isValid()
    {
        var counts: [1] PipelineStatistics
        expect statistics.readPipelineStatistics(counters, 0, counts)
        Swag.require(counts[0].measured and counts[0].computeInvocations == 24)
        Swag.require(counts[0].inputPrimitives == 0 and counts[0].fragmentInvocations == 0)
    }

    gpu.destroyQueryPool(timer)
    gpu.destroyDescriptor(entry)
}

// A storage descriptor can expose only the aligned tail of a buffer larger than the device limit.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Offset = 256_u64
    const Limit  = 64_u64
    let device = openTestDevice({validation: true})
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let fill         = expect gpu.createComputePipeline({shaders: {compute: FillCompute, name: "test.FillCompute"},
                                                         pushConstantBytes: cast(u32, #sizeof(ExplicitConstants))})
    defer gpu.destroyPipeline(fill)
    let values = expect gpu.createBuffer(BufferDesc{size: Offset + Limit, usage: .Storage | .CopySource}, [])
    defer gpu.destroyBuffer(values)
    let readback = expect gpu.createBuffer(BufferDesc{size: 4, usage: .CopyDest, memory: .Readback}, [])
    defer gpu.destroyBuffer(readback)

    let previousLimit = gpu.features().maxStorageBufferBytes
    Gpu.Diagnostics.setStorageBufferLimit(device, Limit)
    defer Gpu.Diagnostics.setStorageBufferLimit(device, previousLimit)
    requireError(try gpu.createBufferDescriptor(values, 0, Limit + 1), Errors.BadParameterError)
    requireError(try gpu.createBufferDescriptor(values, 0, 0), Errors.BadParameterError)
    requireError(try gpu.createBufferDescriptor(values, Offset + Limit, 0), Errors.BadParameterError)
    requireError(try gpu.createBufferDescriptor(values, Offset, Swag.U64.Max), Errors.BadParameterError)
    let smaller = expect gpu.createBufferDescriptor(values, Offset, Limit - 1)
    defer gpu.destroyDescriptor(smaller)
    let exact = expect gpu.createBufferDescriptor(values, Offset, Limit)
    defer gpu.destroyDescriptor(exact)
    let tail = expect gpu.createBufferDescriptor(values, Offset, 0)
    defer gpu.destroyDescriptor(tail)

    for entry, index in [exact, tail]
    {
        let base = cast(u32, (index + 1) * 100)
        var commands: CommandList
        commands.barrier(Barrier.ofBuffer(values, .AnyRead, .ShaderWrite))
        commands.setPipeline(fill)
        commands.setPushConstants(ExplicitConstants{entry.index, base})
        commands.dispatch(4)
        commands.barrier(Barrier.ofBuffer(values, .ShaderWrite, .CopySource))
        commands.copyBuffer(values, Offset + Limit - 4, readback, 0, 4)
        commands.barrier(Barrier.ofBuffer(values, .CopySource, .AnyRead))

        let ticket = expect submitList(gpu, ref commands)
        expect gpu.wait(ticket)
        expect gpu.invalidateBuffer(readback, 0, 4)
        let bytes = expect gpu.mapBuffer(readback)
        var last: u32
        Memory.copy(ref last, bytes.buffer, 4)
        Swag.require(last == base + 15)
    }

    Swag.require(device.stats().validationMessages == 0)
}

// Bytes staged in an upload ring reach a texture through a copy, the path of streamed mips.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var frames       = FrameRing.create(2)
    var ring         = expect UploadRing.create(gpu, 1024, frames.count())
    let texture      = expect gpu.createTexture({width: 2, height: 2, format: .Rgba8, mipmaps: false}, [])

    ring.begin(expect frames.begin(gpu))
    let staged = expect ring.allocate(16)
    let texels: [16] u8 = [255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255]
    Memory.copy(staged.bytes.buffer, ref texels[0], 16)
    expect ring.flush()

    var toCopy           = Barrier.ofTexture(texture, .ShaderRead, .CopyDest)
    var toSample         = Barrier.ofTexture(texture, .CopyDest, .ShaderRead)
    var waits: Array!{SubmitTicket}
    let separateTransfer = gpu.features().transferQueue
    if separateTransfer
    {
        toCopy.toQueue     = .Transfer
        toSample.fromQueue = .Transfer
        waits.add(submitQueueBarrier(gpu, toCopy, .Graphics))
    }

    var commands: CommandList
    commands.barrier(toCopy)
    commands.copyBufferToTexture(staged.buffer, staged.offset, {texture})
    commands.barrier(toSample)
    let lists: [1] *const CommandList = [ref commands]
    let copied = expect gpu.submit(SubmitDesc{queue: .Transfer, lists, waits: waits.toSlice()})
    frames.track(copied)
    if separateTransfer
    {
        frames.track(submitQueueBarrier(gpu, toSample, .Graphics, waits: [copied]))
    }

    expect frames.waitIdle(gpu)

    // Rows are staged first row first, as the texture keeps them.
    let image = expect Prism.readTexture(gpu, {texture})
    requireTexel(image, 0, 0, {1, 0, 0, 1})
    requireTexel(image, 1, 0, {0, 1, 0, 1})
    requireTexel(image, 0, 1, {0, 0, 1, 1})
    requireTexel(image, 1, 1, {1, 1, 1, 1})
}
