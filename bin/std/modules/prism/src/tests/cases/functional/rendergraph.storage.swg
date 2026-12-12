#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// A pass that keeps the descriptors the graph gives it, and draws into a target when it has one.
struct StoragePass
{
    resource: GraphResource
    output:   GraphResource
    sampled:  Descriptor
    storage:  Descriptor
    buffer:   Descriptor
    counts:   GraphResource
}

impl IRenderPass for StoragePass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        .sampled = graph.textureDescriptor(.resource)
        .storage = graph.storageDescriptor(.resource, 0)
        if .counts.isValid()
        {
            .buffer = graph.bufferDescriptor(.counts)
        }

        if .output.isValid()
        {
            commands.resumePass(graph.target(.output))
            commands.endPass()
        }
    }
}

// Returns the barrier of `barriers` on `texture`.
func textureBarrier(barriers: [..] const Barrier, texture: TextureHandle)->Barrier
{
    for barrier in barriers where barrier.resource == .Texture and barrier.texture.id == texture.id
    {
        return barrier
    }

    Swag.require(false, "no barrier names the texture")
    return {}
}

// Returns the barrier of `barriers` on `buffer`.
func bufferBarrier(barriers: [..] const Barrier, buffer: BufferHandle)->Barrier
{
    for barrier in barriers where barrier.resource == .Buffer and barrier.buffer.id == buffer.id
    {
        return barrier
    }

    Swag.require(false, "no barrier names the buffer")
    return {}
}

// A compute pass writes a transient storage texture and a transient buffer of indirect arguments,
// and a graphics pass samples the texture and draws from the arguments. The graph creates both
// with their descriptors, discards their content at their first use, moves them from storage
// writes to the reads of the next pass, and reuses them, descriptors included, the next frame.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let display         = expect gpu.createTarget({width: 4, height: 4})
    var graph:  RenderGraph
    defer graph.release(gpu)

    var firstTexture: TextureHandle
    var firstStorage: Descriptor
    for frame in 2
    {
        graph.begin()
        let shown   = graph.importTarget("display", display)
        let ao      = graph.createTexture("ambient occlusion", {width: 4, height: 4, format: .R8, mipmaps: false, storage: true})
        let counts  = graph.createBuffer("counts", {size: 64, usage: .Storage | .Indirect})
        let compute = graph.addPass("occlusion", .Compute)
        graph.write(compute, ao)
        graph.write(compute, counts)
        let shade = graph.addPass("shade")
        graph.read(shade, ao)
        graph.use(shade, counts, .IndirectArgument)
        graph.write(shade, shown)

        var occlusion = StoragePass{resource: ao, counts: counts}
        var shading   = StoragePass{resource: ao, output: shown}
        let recorders: [2] IRenderPass = [ref occlusion, ref shading]
        expect graph.execute(gpu, recorders)
        let texture = graph.texture(ao)
        let buffer  = graph.buffer(counts)
        Swag.require(texture.isValid() and buffer.isValid())
        Swag.require(occlusion.sampled.kind == .Texture and
                     occlusion.storage.kind == .StorageTexture and
                     occlusion.storage.isValid())
        Swag.require(occlusion.buffer.kind == .Buffer and occlusion.buffer.isValid())

        // The compute pass writes both after discarding what an earlier user left, waiting for
        // the reads of the previous frame.
        let before = graph.barriersBefore(compute)
        let write  = textureBarrier(before, texture)
        Swag.require(write.before == .ShaderRead and
                     write.after == .ShaderWrite and
                     write.afterStages == .Compute and
                     write.discardContent)
        let fill = bufferBarrier(before, buffer)
        Swag.require(fill.before == (frame == 0 ? .AnyRead : .IndirectArgument) and
                     fill.after == .ShaderWrite and
                     fill.discardContent)

        // The graphics pass samples what the dispatch stored, and reads the arguments it wrote.
        let after  = graph.barriersBefore(shade)
        let sample = textureBarrier(after, texture)
        Swag.require(sample.before == .ShaderWrite and sample.after == .ShaderRead and not sample.discardContent)
        Swag.require(sample.beforeStages == .Compute and sample.afterStages == (.Vertex | .Fragment))
        let arguments = bufferBarrier(after, buffer)
        Swag.require(arguments.before == .ShaderWrite and arguments.after == .IndirectArgument)

        if frame == 0
        {
            firstTexture = texture
            firstStorage = occlusion.storage
        }
        else
        {
            Swag.require(texture.id == firstTexture.id and occlusion.storage.index == firstStorage.index)
        }
    }

    Swag.require(graph.pooledCount() == 2 and
                 device.liveEntries(.StorageTexture) == 1 and
                 device.liveEntries(.Buffer) == 1)
    graph.release(gpu)
    Swag.require(device.liveEntries(.StorageTexture) == 0 and
                 device.liveEntries(.Texture) == 0 and
                 graph.pooledCount() == 0)
}

// A transient target declared with descriptors gives each color image and its depth image a
// descriptor, and a compute pass that reads its depth finds it in `DepthRead`.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let display         = expect gpu.createTarget({width: 4, height: 4})
    var graph:  RenderGraph
    defer graph.release(gpu)

    graph.begin()
    let shown   = graph.importTarget("display", display)
    let gbuffer = graph.createTarget("gbuffer",
                                     {width: 4, height: 4, format: .Rgba16Float, colorCount: 2, extraFormats: [.Rgb10A2, .Rgba8, .Rgba8],
                                      sampled: true, sampledDepth: true},
                                     descriptors: true)
    let ao      = graph.createTexture("ambient occlusion", {width: 4, height: 4, format: .R8, mipmaps: false, storage: true})
    let prepass = graph.addPass("prepass")
    graph.write(prepass, gbuffer)
    let occlusion = graph.addPass("occlusion", .Compute)
    graph.use(occlusion, gbuffer, .DepthRead)
    graph.read(occlusion, gbuffer)
    graph.write(occlusion, ao)
    let shade = graph.addPass("shade")
    graph.read(shade, ao)
    graph.write(shade, shown)

    var draw    = StoragePass{resource: ao, output: gbuffer}
    var compute = StoragePass{resource: ao}
    var output  = StoragePass{resource: ao, output: shown}
    let recorders: [3] IRenderPass = [ref draw, ref compute, ref output]
    expect graph.execute(gpu, recorders)
    Swag.require(graph.colorDescriptor(gbuffer, 0).isValid() and graph.colorDescriptor(gbuffer, 1).isValid())
    Swag.require(graph.colorDescriptor(gbuffer, 0).index != graph.colorDescriptor(gbuffer, 1).index)
    Swag.require(graph.depthDescriptor(gbuffer).isValid() and graph.textureDescriptor(gbuffer).index == graph.colorDescriptor(gbuffer, 0).index)
    Swag.require(not graph.textureDescriptor(shown).isValid())

    var depth, color: bool
    for barrier in graph.barriersBefore(occlusion) where barrier.resource == .Target
    {
        depth = depth or (barrier.aspect == .Depth and barrier.before == .DepthWrite and barrier.after == .DepthRead)
        color = color or
                (barrier.aspect == .Color and
                 barrier.before == .ColorTarget and
                 barrier.after == .ShaderRead and
                 barrier.afterStages == .Compute)
    }

    Swag.require(depth and color)
}
