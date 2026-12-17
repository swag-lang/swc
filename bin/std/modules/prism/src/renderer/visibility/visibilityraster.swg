#global internal

using Core, Core.Math

// The push constants of `shaders/visibilityraster.comp`.
struct VisibilityRasterConstants
{
    frameRecord:    u32     // Buffer table entries of the frame record,
    drawTable:      u32     // of the draw records,
    draws:          u32     // of the draws of the visibility pass ([[VisibilityDraw]]),
    chunks:         u32     // of the draw position of each chunk,
    work:           u32     // of the chunks the software rasterization classifies,
    texels:         u32     // of the 64-bit visibility buffer,
    tail:           u32     // and of the hardware tail.
    target:         u32     // Visibility texture of the visibility pass, for the merge.
    depth:          u32     // Its depth.
    width:          u32
    height:         u32
    workCount:      u32     // Chunks in `work`.
    rowGroups:      u32     // Groups of one row of the dispatch.
    smallPixels:    u32     // Pixel centers a rasterized triangle's box may hold.
    culledIds:      u32     // First identifier of the instances culled on the GPU, the CPU draws, after which come the bucket records ([[VisibilityPass]]).
    culled:         u32     // Buffer table entries of the culled buffer,
    dispatch:       u32     // and of the arguments of the dispatch of the buckets.
    buckets:        u32     // Bucket records.
    tailCapacity:   u32     // Triangles the hardware tail holds, after which the first chunk of each bucket follows.
    bucketDispatch: u32     // Whether the dispatch rasterizes the chunks of the buckets' first lists (1) or second lists (2).
}

#assert(#sizeof(VisibilityRasterConstants) == 80)

// The push constants of the hardware tail, `shaders/visibilitytail.vert`.
struct VisibilityTailConstants
{
    frameRecord: u32
    drawTable:   u32
    draws:       u32
    chunks:      u32
    tail:        u32
    culledIds:   u32     // CPU draws, after which come the bucket records.
    culled:      u32     // Buffer table entry of the culled buffer.
    buckets:     u32     // Bucket records.
    bucketChunk: u32     // First chunk of the buckets.
    entries:     u32     // Entries of the first lists, which the identifiers of the second lists of instances follow.
}

// The push constants of `shaders/visibilitydepth.frag`.
struct VisibilityDepthConstants
{
    texels: u32
    width:  u32
}

// The buffers of the software rasterization of one frame, as its passes declare them.
struct VisibilityRasterFrame
{
    texels:   GraphResource     // The 64-bit visibility buffer, one texel per pixel.
    tail:     GraphResource     // The hardware tail: draw arguments, a triangle per entry, then the first chunk of each bucket in the dispatch of the buckets.
    dispatch: GraphResource     // The arguments of the dispatch of the buckets.
    width:    u32
}

impl VisibilityRasterFrame
{
    // Reports whether the frame rasterizes in software.
    mtd const isValid()->bool => .texels.isValid()
}

// Software rasterization of the small triangles of the visibility buffer (std.prism.028), as
// Nanite rasterizes its small clusters in compute.
//
// With [[Prism.RenderSettings.softwareRaster]], a frame through the visibility buffer keeps a
// 64-bit texel per pixel in a storage buffer: the depth of the nearest surface, a 32-bit float,
// in the high word, its payload in the low word, so that the smallest texel is the nearest
// surface and a 64-bit atomic minimum keeps it. Depth ties keep the smaller payload, which orders
// the draws and their triangles as a hardware depth test keeps the first drawn. The payload names
// a chunk of 64 triangles of one draw in 25 bits, the triangle in the chunk in 6 bits, and the
// face seen in one: a frame holds up to 2^25 - 1 chunks, almost 2^31 triangles. A table gives the
// draw of each chunk; a draw the resolve shades has a chunk per 64 triangles, any other draw one
// chunk. The last payload names the surface of the visibility texture instead.
//
// The draws the resolve shades that are opaque, neither masked nor deformed nor drawn at a level
// of detail, leave the visibility pass. A compute pass empties the buffer, then classifies their
// triangles, one invocation each ([[VisibilityRasterPass]]): it drops what lies past a plane of
// the view, the back faces of a single-sided draw and what covers no pixel center, rasterizes the
// small triangles with 64-bit atomics, and appends the others, and those with a corner outside the
// view or past the near plane, to a list that the visibility pass draws through the hardware with
// one indirect draw, the hardware tail, after its own draws. Masked draws keep the hardware: their
// coverage needs their material's alpha. A compute pass then merges what the visibility pass drew
// into the buffer ([[VisibilityMergePass]]), whose depth goes to the scene color
// ([[VisibilityDepthPass]]) and which the classification of the pixels reads instead of the
// visibility texture ([[VisibilityTiles]]).
//
// The first lists of the buckets of instances culled ([[GpuCulling]]) or clusters cut on the GPU
// that the resolve shades and that are not masked are rasterized the same way, out of the
// visibility pass. Their chunks follow those of the CPU draws: each bucket takes the chunks of
// the most instances or clusters its first list holds, those of an instance or cluster together.
// The pass that empties the buffer counts the chunks of the instances and clusters the lists hold
// and writes the arguments of an indirect dispatch of one group per chunk, which follows the
// dispatch of the CPU draws. A frame takes the chunks of buckets up to `MaxBucketTriangles`
// triangles, the room of their tail; the other buckets keep the hardware. The large triangles of
// the buckets join the tail, which names them by their identifiers ([[VisibilityPass]]).
//
// With occlusion in the forward path, the second lists are rasterized the same way, after the
// second phase culled, by a second pass of its own dispatch and tail, which the second phase of
// the visibility pass draws. The instances of a second list take chunks after those of the first
// list, named by the identifiers of the second lists; a cluster of a second list, which the second
// phase also appends to the first list, takes the chunks of its place there.
//
// The visibility pass draws the buckets kept on the hardware, and the merge marks the pixels
// where they or the tails' triangles of buckets are nearest with the last payload, for which the
// classification reads the visibility texture. The depth pyramid of occlusion takes at each pixel
// the nearer of the hardware's depth and the 64-bit buffer's, which the visibility raster pass
// wrote before the first phase.
//
// The rasterization matches a Vulkan rasterizer: the same transform without fused multiplies,
// positions snapped to 8 bits of subpixel precision, pixel centers, the top-left rule. Depth
// interpolates the depth of the corners linearly over the screen, which may differ from the
// hardware's own plane evaluation in its last bits.
struct VisibilityRaster
{
    active:             bool                   // Whether the current frame rasterizes in software.
    chunks:             ElementArray           // Draw position of each chunk of the frame.
    work:               ElementArray           // Chunks the software rasterization classifies.
    chunkWords:         Array!{u32}            // Staging of `chunks`.
    workWords:          Array!{u32}            // Staging of `work`.
    tailCapacity:       u64                    // Triangles of the chunks of `work` and of the first lists of the buckets.
    secondTailCapacity: u64                    // Triangles of the second lists of the buckets.
    bucketChunkCount:   u64                    // Chunks of the buckets.
    bucketTail:         u64                    // Triangles of the tails of the buckets.
    bucketChunk:        u32                    // First chunk of the buckets, after those of the CPU draws.
    buckets:            u32                    // Bucket records of the frame.
    smallPixels:        u32 = SmallPixels      // Pixel centers a software triangle's box may hold.
    pipelines:          [3] PipelineHandle     // `shaders/visibilityraster.comp`: clear, draw and merge.
    tail:               PipelineHandle         // The hardware tail.
    depth:              PipelineHandle         // The depth of the buffer into the scene color.
}

// The passes of the software rasterization of a view, which its recorders read.
struct VisibilityRasterPasses
{
    raster: VisibilityRasterPass
    second: VisibilityRasterPass     // The second lists of occlusion.
    merge:  VisibilityMergePass
    depth:  VisibilityDepthPass
}

impl VisibilityRaster
{
    // Triangles of a chunk.
    const ChunkTriangles = 64_u32

    // Pixel centers the box of a triangle rasterized in software holds at most by default.
    const SmallPixels = 32_u32

    // Chunks the payload of a texel can name: the last names the surfaces the visibility texture
    // holds, those of the instances culled on the GPU.
    const MaxChunks = (1_u64 << 25) - 1

    // Invocations of a group of the compute passes.
    const GroupSize = 64_u32

    // Groups of one row of a dispatch, below the 65,535 every device takes.
    const RowGroups = 32768_u32

    // Triangles the chunks of the buckets of a frame hold at most, which bounds their tail.
    const MaxBucketTriangles = 1_u64 << 22

    private const RasterSource       = #include("shaders/visibilityraster.comp")
    private const TailVertexSource   = #include("shaders/visibilitytail.vert")
    private const TailFragmentSource = #include("shaders/visibilitytail.frag")
    private const DepthSource        = #include("shaders/visibilitydepth.frag")
    const DrawsSource                = #include("shaders/visibilitydraws.glsl")
    private const FullScreenSource   = #include("../shaders/fullscreen.vert")

    // Returns `body` after the version line and `extensions`, then the declarations of the draws.
    func source(body: string, extensions: string = "")->String
    {
        var result = String.from("#version 450\n")
        result += extensions
        result += cast(string, ClusterPagePool.Source)
        result += cast(string, DrawsSource)
        result += body
        return result
    }

    // Starts the frame: no chunk yet.
    mtd beginFrame(active: bool)
    {
        .active = active
        .chunkWords.clear()
        .workWords.clear()
        .tailCapacity       = 0
        .secondTailCapacity = 0
        .bucketChunkCount   = 0
        .bucketTail         = 0
        .bucketChunk        = 0
        .buckets            = 0
    }

    // Adds the chunks of a bucket of `capacity` instances or clusters a list, of `chunks` chunks
    // each, after those of the CPU draws, and the room of the tail of its second list when
    // `second` is set; returns its first chunk, or `Swag.U32.Max` when the frame has no room for
    // them. A cluster of a second list takes the chunks of its place in the first list; the
    // instances of a second list take chunks after those of the first.
    mtd addBucketChunks(capacity, chunks: u32, clusters, second: bool)->u32
    {
        let listChunks = cast(u64, capacity) * chunks
        let count      = second and not clusters ? listChunks * 2 : listChunks
        let tail       = listChunks * ChunkTriangles
        let first      = .chunkWords.count + .bucketChunkCount
        if not count or
           first + count > MaxChunks or
           .bucketTriangles() + tail * (second ? 2 : 1) > MaxBucketTriangles
        {
            return Swag.U32.Max
        }

        .bucketChunkCount += count
        .bucketTail       += tail
        .tailCapacity     += tail
        if second
        {
            .bucketTail         += tail
            .secondTailCapacity += tail
        }

        return cast(u32, first)
    }

    // Returns the triangles the tails of the buckets hold so far.
    mtd const bucketTriangles()->u64 => .bucketTail

    // Returns the chunk after those of the CPU draws and the buckets laid out so far.
    mtd const nextChunk()->u32 => cast(u32, .chunkWords.count + .bucketChunkCount)

    // Adds `count` chunks of the draw at `position` of the visibility pass, of `triangles`
    // triangles, which the software rasterization classifies when `software` is set; returns its
    // first chunk.
    mtd addChunks(position: u32, count: u32, triangles: u32, software: bool)->u32
    {
        let first = cast(u32, .chunkWords.count)
        for count
        {
            .chunkWords.add(position)
        }

        if software
        {
            for chunk in count
            {
                .workWords.add(first + chunk)
            }

            .tailCapacity += triangles
        }

        return first
    }

    // Copies the chunk table and the work list to the GPU for a frame of `buckets` bucket records,
    // or turns the frame back to the hardware when its chunks do not fit in a payload.
    mtd write(device: IDevice, buckets: u32) fail
    {
        if not .active
        {
            return
        }

        if .chunkWords.count > MaxChunks or (.workWords.isEmpty() and not .bucketChunkCount)
        {
            .active = false
            return
        }

        .bucketChunk = cast(u32, .chunkWords.count)
        .buckets     = buckets

        func upload(array: *ElementArray, device: IDevice, words: *Array!{u32}) fail
        {
            while words.count % 4 or words.isEmpty()
            {
                words.add(0)
            }

            let elements = Swag.makeSlice(cast([*] const Vector4, cast(*void, words.toSlice().buffer)), words.count / 4)
            try array.write(device, elements)
        }

        let workCount = .workWords.count
        try upload(ref .chunks, device, ref .chunkWords)
        try upload(ref .work, device, ref .workWords)
        .workWords.resize(workCount)
    }

    // Returns the source of compute pipeline `index`: the clear, the rasterization, then the merge.
    func computeSource(index: u32)->String
    {
        let modes: [3] string = ["#define VISIBILITY_RASTER_CLEAR\n",
                                 "#define VISIBILITY_RASTER_DRAW\n",
                                 "#define VISIBILITY_RASTER_MERGE\n"]
        var extensions: String
        if index == 1
        {
            extensions += "#extension GL_EXT_shader_explicit_arithmetic_types_int64 : require\n"
            extensions += "#extension GL_EXT_shader_atomic_int64 : require\n"
        }

        extensions += modes[index]
        return source(cast(string, RasterSource), extensions)
    }

    // Returns the compute pipeline of `text`, a source [[VisibilityRaster.computeSource]] returned.
    func computeDesc(text: string)->ComputePipelineDesc
    {
        return {shaders: {glslCompute: text}, pushConstantBytes: cast(u32, #sizeof(VisibilityRasterConstants))}
    }

    // Returns the pipeline of the tail, which draws both faces, as its fragments decide, into the
    // visibility texture, from the stages `vertex` and `fragment` of the tail.
    func tailDesc(vertex, fragment: string)->PipelineDesc
    {
        return {shaders: {vertex, fragment},
                cullMode: .None,
                attachments: {color: VisibilityPass.Format, samples: 1},
                pushConstantBytes: cast(u32, #sizeof(VisibilityTailConstants))}
    }

    // Returns the pipeline that writes the depth of the 64-bit buffer, from its fragment stage.
    func depthDesc(fragment: string)->PipelineDesc
    {
        return {shaders: {cast(string, FullScreenSource), fragment},
                cullMode: .None,
                depthCompare: .Always,
                colorWrite: false,
                attachments: {color: .Rgba16Float, samples: 1},
                pushConstantBytes: cast(u32, #sizeof(VisibilityDepthConstants))}
    }

    // Starts building the pipelines on the shared task pool of `device`, when it can rasterize in
    // software, so that the first frame that does takes them built.
    func queuePipelines(device: *VulkanDevice)
    {
        let features = device.caps
        if not features.primitiveIds or
           not features.storageBuffers or
           not features.compute or
           not features.indirect or
           not features.fragmentInt64Atomics
        {
            return
        }

        for index in 3
        {
            let text = computeSource(cast(u32, index))
            device.prepareComputePipeline(computeDesc(text))
        }

        let tailVertex   = source(cast(string, TailVertexSource))
        let tailFragment = source(cast(string, TailFragmentSource))
        device.preparePipeline(tailDesc(tailVertex, tailFragment))
        let depthFragment = source(cast(string, DepthSource))
        device.preparePipeline(depthDesc(depthFragment))
    }

    // Creates the pipelines, once.
    mtd preparePipelines(device: IDevice) fail
    {
        if .depth.isValid()
        {
            return
        }

        defer #fail .release(device)
        for index in 3
        {
            let text = computeSource(cast(u32, index))
            .pipelines[index] = try device.createComputePipeline(computeDesc(text))
        }

        let tailVertex   = source(cast(string, TailVertexSource))
        let tailFragment = source(cast(string, TailFragmentSource))
        .tail = try device.createPipeline(tailDesc(tailVertex, tailFragment))
        let depthFragment = source(cast(string, DepthSource))
        .depth = try device.createPipeline(depthDesc(depthFragment))
    }

    // Releases the pipelines and the tables.
    mtd release(device: IDevice)
    {
        for ref pipeline in .pipelines
        {
            device.destroyPipeline(deref pipeline)
            deref pipeline = {}
        }

        device.destroyPipeline(.tail)
        device.destroyPipeline(.depth)
        .tail  = {}
        .depth = {}
        .chunks.release(device)
        .work.release(device)
    }
}

// Returns the groups of a dispatch of `groups` groups, in rows of [[VisibilityRaster.RowGroups]].
private func dispatchGroups(groups: u32)->{x: u32, y: u32}
{
    let x = Math.max(Math.min(groups, VisibilityRaster.RowGroups), 1)
    return {x, (groups + x - 1) / x}
}

// The compute pass that empties the 64-bit visibility buffer and the hardware tail, then
// classifies and rasterizes the triangles of the software-rasterized draws ([[VisibilityRaster]]).
struct VisibilityRasterPass
{
    pipelines: [2] PipelineHandle     // The clear, then the rasterization.
    frame:     FrameRecord
    texels:    GraphResource
    tail:      GraphResource
    dispatch:  GraphResource
    constants: VisibilityRasterConstants
    second:    bool     // Whether it rasterizes the second lists of the buckets alone, into its own tail.
}

impl IRenderPass for VisibilityRasterPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        var constants = .constants
        constants.frameRecord = graph.writeRecord(commands, .frame)
        constants.texels      = graph.bufferDescriptor(.texels).index
        constants.tail        = graph.bufferDescriptor(.tail).index
        constants.dispatch    = graph.bufferDescriptor(.dispatch).index

        // The second lists need their tail and dispatch laid out, the buffer being already drawn.
        let pixelCount = constants.width * constants.height
        var pixels     = dispatchGroups((pixelCount + VisibilityRaster.GroupSize - 1) / VisibilityRaster.GroupSize)
        if .second
        {
            pixels.x = 1
            pixels.y = 1
        }

        constants.rowGroups      = pixels.x
        constants.bucketDispatch = .second ? 2 : 0
        commands.setPipeline(.pipelines[0])
        commands.setPushConstants(constants)
        commands.dispatch(pixels.x, pixels.y)

        let buffers: [2] BufferHandle = [graph.buffer(.texels), graph.buffer(.tail)]
        for buffer in buffers
        {
            var barrier = Barrier.ofBuffer(buffer, .ShaderWrite, .ShaderWrite)
            barrier.beforeStages = .Compute
            barrier.afterStages  = .Compute
            commands.barrier(barrier)
        }

        let dispatch = graph.buffer(.dispatch)
        var indirect = Barrier.ofBuffer(dispatch, .ShaderWrite, .IndirectArgument)
        indirect.beforeStages = .Compute
        commands.barrier(indirect)

        commands.setPipeline(.pipelines[1])
        if not .second
        {
            let chunks = dispatchGroups(constants.workCount)
            constants.rowGroups      = chunks.x
            constants.bucketDispatch = 0
            commands.setPushConstants(constants)
            commands.dispatch(chunks.x, chunks.y)
        }

        // Then the chunks of the instances and clusters of the software buckets, as many as the
        // clear counted.
        if constants.buckets
        {
            constants.bucketDispatch = .second ? 2 : 1
            commands.setPushConstants(constants)
            commands.dispatchIndirect(dispatch, 0)
        }

        // The graph holds the dispatch arguments as written by this pass: give them back in that
        // state, so that the next barrier of the graph starts from it.
        var written = Barrier.ofBuffer(dispatch, .IndirectArgument, .ShaderWrite)
        written.afterStages = .Compute
        commands.barrier(written)
    }
}

// The compute pass that brings the surfaces the visibility pass drew into the 64-bit visibility
// buffer where they lie nearer than the rasterized ones ([[VisibilityRaster]]).
struct VisibilityMergePass
{
    pipeline:  PipelineHandle
    target:    GraphResource     // The visibility texture and its depth.
    texels:    GraphResource
    constants: VisibilityRasterConstants
}

impl IRenderPass for VisibilityMergePass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        var constants = .constants
        constants.target = graph.textureDescriptor(.target).index
        constants.depth  = graph.depthDescriptor(.target).index
        constants.texels = graph.bufferDescriptor(.texels).index
        commands.setPipeline(.pipeline)
        commands.setPushConstants(constants)
        let rowGroups = (constants.width + VisibilityRaster.GroupSize - 1) / VisibilityRaster.GroupSize
        commands.dispatch(rowGroups, constants.height)
    }
}

// Writes the depth of the 64-bit visibility buffer into the depth image of a single-sampled
// scene color, in place of the depth copy of the visibility texture ([[VisibilityRaster]]).
struct VisibilityDepthPass
{
    pipeline: PipelineHandle
    texels:   GraphResource
    width:    u32
    color:    GraphResource     // Scene color whose depth it writes, which it clears.
}

impl IRenderPass for VisibilityDepthPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        commands.beginPass(graph.target(.color), {0, 0, 0, 0})
        commands.setPipeline(.pipeline)
        commands.setPushConstants(VisibilityDepthConstants{graph.bufferDescriptor(.texels).index, .width})
        commands.draw(3)
        commands.endPass()
    }
}

// Records the hardware tail of the frame into the visibility pass: one indirect draw of the
// triangles the software rasterization left to the hardware.
func recordVisibilityTail(renderer: *const Renderer,
                          graph: *const RenderGraph,
                          commands: *CommandList,
                          frameRecord: u32,
                          tail: GraphResource)
{
    let draws  = ref renderer.recordedDraws
    let raster = ref renderer.visibilityRaster
    commands.setPipeline(raster.tail)
    commands.setPushConstants(VisibilityTailConstants{frameRecord,
                                                      draws.constants.drawTable,
                                                      draws.visibilityDraws,
                                                      draws.visibilityChunks,
                                                      graph.bufferDescriptor(tail).index,
                                                      cast(u32, draws.keys.count),
                                                      draws.culled.entry,
                                                      raster.buckets,
                                                      raster.bucketChunk,
                                                      draws.culled.entries})
    commands.drawIndirect(graph.buffer(tail), 0, 1)
}

impl Renderer
{
    // Reports whether frames of `settings` through the visibility buffer rasterize their small
    // triangles in software: compute, indirect draws and 64-bit buffer atomics.
    mtd const softwareRasterFor(settings: *const RenderSettings)->bool
    {
        let features = .device.features()
        return settings.softwareRaster and
               .visibilityBufferFor(settings) and
               features.compute and
               features.indirect and
               features.fragmentInt64Atomics and
               features.maxPushConstantBytes >= #sizeof(VisibilityResolveConstants)
    }

    // Declares, before the visibility pass, the compute pass that empties the 64-bit buffer and
    // rasterizes the small triangles of a frame of `width` by `height` pixels; returns the buffers
    // of the frame, none when the frame does not rasterize in software.
    mtd declareVisibilityRaster(graph: *RenderGraph,
                                recorders: *Array!{IRenderPass},
                                passes: *VisibilityRasterPasses,
                                frame: FrameRecord,
                                culled: GraphResource,
                                width,
                                height: u32)->VisibilityRasterFrame fail
    {
        let raster = ref .visibilityRaster
        if not raster.active
        {
            return {}
        }

        try raster.preparePipelines(.device)
        var result: VisibilityRasterFrame
        result.width = width
        let texelBytes = cast(u64, width) * height * #sizeof(u64)
        let tailBytes  = (4 + raster.tailCapacity + raster.buckets + 1) * #sizeof(u32)
        result.texels   = graph.createBuffer("visibility texels", {size: texelBytes, usage: .Storage})
        result.tail     = graph.createBuffer("visibility tail", {size: tailBytes, usage: .Storage | .Indirect})
        result.dispatch = graph.createBuffer("visibility raster dispatch", {size: 4 * #sizeof(u32), usage: .Storage | .Indirect})

        with ref passes.raster
        {
            .pipelines = [raster.pipelines[0], raster.pipelines[1]]
            .frame     = frame
            .texels    = result.texels
            .tail      = result.tail
            .dispatch  = result.dispatch
            .constants = {drawTable: me.drawTable().buffer.descriptor.index,
                          draws: me.visibilityDraws.descriptor.index,
                          chunks: raster.chunks.descriptor.index,
                          work: raster.work.descriptor.index,
                          width: width,
                          height: height,
                          workCount: cast(u32, raster.workWords.count),
                          smallPixels: raster.smallPixels,
                          culledIds: cast(u32, me.drawKeys.count),
                          culled: raster.buckets ? me.gpuCulling.captured().entry : 0,
                          buckets: raster.buckets,
                          tailCapacity: cast(u32, raster.tailCapacity)}
        }

        let pass = graph.addPass("visibility raster", .Compute)
        readCulledDraws(graph, pass, culled)
        graph.write(pass, result.texels)
        graph.write(pass, result.tail)
        graph.write(pass, result.dispatch)
        recorders.add(ref passes.raster)
        return result
    }

    // Declares, after the second phase of occlusion culled, the compute pass that rasterizes the
    // second lists of the software buckets into the 64-bit buffer of `raster`; returns their
    // hardware tail, which the second phase of the visibility pass draws, none when the frame
    // rasterizes no second list.
    mtd declareVisibilitySecondRaster(graph: *RenderGraph,
                                      recorders: *Array!{IRenderPass},
                                      passes: *VisibilityRasterPasses,
                                      culled: GraphResource,
                                      raster: VisibilityRasterFrame)->GraphResource fail
    {
        let software = ref .visibilityRaster
        if not raster.isValid() or not software.secondTailCapacity
        {
            return {}
        }

        let tailBytes = (4 + software.secondTailCapacity + software.buckets + 1) * #sizeof(u32)
        let tail      = graph.createBuffer("visibility tail, second phase", {size: tailBytes, usage: .Storage | .Indirect})
        let dispatch  = graph.createBuffer("visibility raster dispatch, second phase", {size: 4 * #sizeof(u32), usage: .Storage | .Indirect})
        passes.second          = passes.raster
        passes.second.second   = true
        passes.second.tail     = tail
        passes.second.dispatch = dispatch
        passes.second.constants.tailCapacity = cast(u32, software.secondTailCapacity)

        let pass = graph.addPass("visibility raster, second phase", .Compute)
        readCulledDraws(graph, pass, culled)
        graph.read(pass, raster.texels)
        graph.write(pass, raster.texels)
        graph.write(pass, tail)
        graph.write(pass, dispatch)
        recorders.add(ref passes.second)
        return tail
    }

    // Declares, after the visibility pass that drew into `target`, the compute pass that merges
    // its surfaces into the 64-bit buffer of `raster`.
    mtd declareVisibilityMerge(graph: *RenderGraph,
                               recorders: *Array!{IRenderPass},
                               passes: *VisibilityRasterPasses,
                               target: GraphResource,
                               raster: VisibilityRasterFrame)
    {
        with ref passes.merge
        {
            .pipeline  = me.visibilityRaster.pipelines[2]
            .target    = target
            .texels    = raster.texels
            .constants = {draws: me.visibilityDraws.descriptor.index,
                          width: raster.width,
                          height: passes.raster.constants.height,
                          culledIds: cast(u32, me.drawKeys.count)}
        }

        let pass = graph.addPass("visibility merge", .Compute)
        graph.read(pass, target)
        graph.use(pass, target, .DepthRead)
        graph.write(pass, raster.texels)
        recorders.add(ref passes.merge)
    }

    // Declares the pass that writes the depth of the 64-bit buffer of `raster` into `sceneColor`,
    // in place of a depth prepass; returns the recorder to add.
    mtd declareVisibilityDepth(graph: *RenderGraph,
                               passes: *VisibilityRasterPasses,
                               raster: VisibilityRasterFrame,
                               sceneColor: GraphResource)->*VisibilityDepthPass
    {
        passes.depth = VisibilityDepthPass{.visibilityRaster.depth, raster.texels, raster.width, sceneColor}
        let pass = graph.addPass("depth copy")
        graph.read(pass, raster.texels)
        graph.write(pass, sceneColor)
        return ref passes.depth
    }
}

// Declares that the visibility pass `pass` draws the hardware tail of `raster`, when the frame
// rasterizes in software.
func readVisibilityTail(graph: *RenderGraph, pass: GraphPass, raster: VisibilityRasterFrame)
{
    if raster.isValid()
    {
        graph.use(pass, raster.tail, .IndirectArgument)
        graph.read(pass, raster.tail)
    }
}
