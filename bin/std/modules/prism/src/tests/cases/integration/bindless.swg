#global if #command == Swag.CompilerCommand.Test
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

const FullScreenVertex = """
    #version 450
    void main()
    {
        vec2 corner = vec2((gl_VertexIndex << 1) & 2, gl_VertexIndex & 2);
        gl_Position = vec4(corner * 2.0 - 1.0, 0.0, 1.0);
    }
    """

// Samples the texture and the sampler its push constants index.
const SampleFragment = """
    #version 450
    PRISM_PUSH_CONSTANTS { uint textureIndex; uint samplerIndex; uint unused0; uint unused1; };
    layout(location = 0) out vec4 fragment;
    void main() { fragment = texture(prismTexture2D(image, textureIndex, samplerIndex), vec2(0.5)); }
    """

// Writes the value `base` plus its invocation index into the storage buffer its push constants
// index.
const FillCompute = """
    #version 450
    layout(local_size_x = 4) in;
    PRISM_PUSH_CONSTANTS { uint valuesIndex; uint base; uint unused0; uint unused1; };
    PRISM_BUFFER(Values) { uint values[]; } PRISM_BUFFER_INSTANCE(buffers);
    void main() { prismBuffer(buffers, valuesIndex).values[gl_GlobalInvocationID.x] = base + gl_GlobalInvocationID.x; }
    """

// Submits one side of an ownership transfer on its queue.
func submitQueueBarrier(gpu: IDevice, barrier: Barrier, queue: QueueKind, waits: [..] const SubmitTicket = [])->SubmitTicket
{
    var commands: CommandList
    commands.declareExplicit()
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

    let pipeline = expect gpu.createPipeline({shaders: {FullScreenVertex, SampleFragment},
                                              cullMode: .None,
                                              depthTest: false,
                                              pushConstantBytes: cast(u32, #sizeof(ExplicitConstants)),
                                              attachments: {color: .Rgba8, samples: 1}})

    func drawWith(gpu: IDevice, pipeline: PipelineHandle, target: TargetHandle, constants: ExplicitConstants, indirect: BufferHandle)->u32
    {
        var commands: CommandList
        commands.declareExplicit()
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
        return (expect gpu.readTarget(target)).pixelColor(4, 4).argb
    }

    Swag.require(drawWith(gpu, pipeline, target, {greenEntry.index, samplerEntry.index}, {}) == Pixel.Argb.Lime)
    Swag.require(drawWith(gpu, pipeline, target, {redEntry.index, 0}, {}) == Pixel.Argb.Red)

    // A destroyed entry is no longer drawn: its index is reused by the next one.
    gpu.destroyDescriptor(redEntry)
    let reused = expect gpu.createTextureDescriptor(green)
    Swag.require(reused.index == redEntry.index)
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
        var error: Swag.Error
        discard catch gpu.createComputePipeline({shaders: {glslCompute: FillCompute}}) into error
        Swag.require(error.value() != null)
        return
    }

    let values          = expect gpu.createBuffer(BufferDesc{size: 64, usage: .Storage | .CopySource}, [])
    let readback        = expect gpu.createBuffer(BufferDesc{size: 64, usage: .CopyDest, memory: .Readback}, [])
    let groups: [3] u32 = [2, 1, 1]
    let indirect        = expect gpu.createBuffer(BufferDesc{size: 12, usage: .Indirect}, Swag.makeSlice(cast([*] const u8, ref groups[0]), 12))
    let entry           = expect gpu.createBufferDescriptor(values, 0, 0)
    let timer           = expect gpu.createQueryPool(2)
    let fill            = expect gpu.createComputePipeline({shaders: {glslCompute: FillCompute}, pushConstantBytes: cast(u32, #sizeof(ExplicitConstants))})

    with var handover = Barrier.ofBuffer(indirect, .AnyRead, .AnyRead)
    {
        .toQueue = .Compute
    }

    let uploaded = submitQueueBarrier(gpu, handover, .Graphics)

    // Sixteen values from 100, then the first eight again from 200 through the indirect grid.
    var commands: CommandList
    commands.declareExplicit()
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
    commands.declareExplicit()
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
    let image = expect gpu.readTexture({texture})
    requireTexel(image, 0, 0, {1, 0, 0, 1})
    requireTexel(image, 1, 0, {0, 1, 0, 1})
    requireTexel(image, 0, 1, {0, 0, 1, 1})
    requireTexel(image, 1, 1, {1, 1, 1, 1})
}
