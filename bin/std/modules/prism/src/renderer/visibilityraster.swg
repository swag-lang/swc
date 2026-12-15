#global internal

using Core, Core.Math

// The push constants of `shaders/visibilityraster.comp`.
struct VisibilityRasterConstants
{
    frameRecord: u32     // Buffer table entries of the frame record,
    drawTable:   u32     // of the draw records,
    draws:       u32     // of the draws of the visibility pass ([[VisibilityDraw]]),
    chunks:      u32     // of the draw position of each chunk,
    work:        u32     // of the chunks the software rasterization classifies,
    texels:      u32     // of the 64-bit visibility buffer,
    tail:        u32     // and of the hardware tail.
    target:      u32     // Visibility texture of the visibility pass, for the merge.
    depth:       u32     // Its depth.
    width:       u32
    height:      u32
    workCount:   u32     // Chunks in `work`.
    rowGroups:   u32     // Groups of one row of the dispatch.
    smallPixels: u32     // Pixel centers a rasterized triangle's box may hold.
    culledIds:   u32     // First identifier of the instances culled on the GPU, for the merge ([[VisibilityPass]]).
    unused:      u32
}

#assert(#sizeof(VisibilityRasterConstants) == 64)

// The push constants of the hardware tail, `shaders/visibilitytail.vert`.
struct VisibilityTailConstants
{
    frameRecord: u32
    drawTable:   u32
    draws:       u32
    chunks:      u32
    tail:        u32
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
    texels: GraphResource     // The 64-bit visibility buffer, one texel per pixel.
    tail:   GraphResource     // The hardware tail: draw arguments, then a triangle per entry.
    width:  u32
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
// ([[VisibilityDepthPass]]) and which the resolve reads instead of the visibility texture.
//
// The instances culled on the GPU ([[GpuCulling]]) keep the hardware: the visibility pass draws
// their buckets, in both phases of occlusion, and the merge marks the pixels where they are
// nearest with the last payload, for which the resolve reads the visibility texture. Their small
// triangles are not rasterized in software, and the depth pyramid of occlusion reduces the depth
// of the hardware alone, which leaves out the software triangles: farther, it hides less, never
// more.
//
// The rasterization matches a Vulkan rasterizer: the same transform without fused multiplies,
// positions snapped to 8 bits of subpixel precision, pixel centers, the top-left rule. Depth
// interpolates the depth of the corners linearly over the screen, which may differ from the
// hardware's own plane evaluation in its last bits.
struct VisibilityRaster
{
    active:       bool                   // Whether the current frame rasterizes in software.
    chunks:       ElementArray           // Draw position of each chunk of the frame.
    work:         ElementArray           // Chunks the software rasterization classifies.
    chunkWords:   Array!{u32}            // Staging of `chunks`.
    workWords:    Array!{u32}            // Staging of `work`.
    tailCapacity: u64                    // Triangles of the chunks of `work`.
    smallPixels:  u32 = SmallPixels      // Pixel centers a software triangle's box may hold.
    pipelines:    [3] PipelineHandle     // `shaders/visibilityraster.comp`: clear, draw and merge.
    tail:         PipelineHandle         // The hardware tail.
    depth:        PipelineHandle         // The depth of the buffer into the scene color.
}

// The passes of the software rasterization of a view, which its recorders read.
struct VisibilityRasterPasses
{
    raster: VisibilityRasterPass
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

    private const RasterSource       = #include("shaders/visibilityraster.comp")
    private const TailVertexSource   = #include("shaders/visibilitytail.vert")
    private const TailFragmentSource = #include("shaders/visibilitytail.frag")
    private const DepthSource        = #include("shaders/visibilitydepth.frag")
    const DrawsSource                = #include("shaders/visibilitydraws.glsl")
    private const FullScreenSource   = #include("shaders/fullscreen.vert")

    // Returns `body` after the version line and `extensions`, then the declarations of the draws.
    func source(body: string, extensions: string = "")->String
    {
        var result = String.from("#version 450\n")
        result += extensions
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
        .tailCapacity = 0
    }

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

    // Copies the chunk table and the work list to the GPU, or turns the frame back to the
    // hardware when its chunks do not fit in a payload.
    mtd write(device: IDevice) fail
    {
        if not .active
        {
            return
        }

        if .chunkWords.count > MaxChunks or .workWords.isEmpty()
        {
            .active = false
            return
        }

        func upload(array: *ElementArray, device: IDevice, words: *Array!{u32}) fail
        {
            while words.count % 4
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

    // Creates the pipelines, once.
    mtd preparePipelines(device: IDevice) fail
    {
        if .depth.isValid()
        {
            return
        }

        defer #fail .release(device)
        let modes: [3] string = ["#define VISIBILITY_RASTER_CLEAR\n",
                                 "#define VISIBILITY_RASTER_DRAW\n",
                                 "#define VISIBILITY_RASTER_MERGE\n"]
        for mode, index in modes
        {
            var extensions: String
            if index == 1
            {
                extensions += "#extension GL_EXT_shader_explicit_arithmetic_types_int64 : require\n"
                extensions += "#extension GL_EXT_shader_atomic_int64 : require\n"
            }

            extensions += mode
            let text = source(cast(string, RasterSource), extensions)
            let desc = ComputePipelineDesc{shaders: {glslCompute: text},
                                           pushConstantBytes: cast(u32, #sizeof(VisibilityRasterConstants))}
            .pipelines[index] = try device.createComputePipeline(desc)
        }

        // The tail draws both faces, as its fragments decide, into the visibility texture.
        let tailVertex   = source(cast(string, TailVertexSource))
        let tailFragment = source(cast(string, TailFragmentSource))
        .tail = try device.createPipeline({shaders: {tailVertex, tailFragment},
                                           cullMode: .None,
                                           attachments: {color: VisibilityPass.Format, samples: 1},
                                           pushConstantBytes: cast(u32, #sizeof(VisibilityTailConstants))})

        let depthFragment = source(cast(string, DepthSource))
        .depth = try device.createPipeline({shaders: {cast(string, FullScreenSource), depthFragment},
                                            cullMode: .None,
                                            depthCompare: .Always,
                                            colorWrite: false,
                                            attachments: {color: .Rgba16Float, samples: 1},
                                            pushConstantBytes: cast(u32, #sizeof(VisibilityDepthConstants))})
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
    constants: VisibilityRasterConstants
}

impl IRenderPass for VisibilityRasterPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        var constants = .constants
        constants.frameRecord = graph.writeRecord(commands, .frame)
        constants.texels      = graph.bufferDescriptor(.texels).index
        constants.tail        = graph.bufferDescriptor(.tail).index

        let pixelCount = constants.width * constants.height
        let pixels     = dispatchGroups((pixelCount + VisibilityRaster.GroupSize - 1) / VisibilityRaster.GroupSize)
        constants.rowGroups = pixels.x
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

        let chunks = dispatchGroups(constants.workCount)
        constants.rowGroups = chunks.x
        commands.setPipeline(.pipelines[1])
        commands.setPushConstants(constants)
        commands.dispatch(chunks.x, chunks.y)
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
    let draws = ref renderer.recordedDraws
    commands.setPipeline(renderer.visibilityRaster.tail)
    commands.setPushConstants(VisibilityTailConstants{frameRecord,
                                                      draws.constants.drawTable,
                                                      draws.visibilityDraws,
                                                      draws.visibilityChunks,
                                                      graph.bufferDescriptor(tail).index})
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
        let tailBytes  = (4 + raster.tailCapacity) * #sizeof(u32)
        result.texels = graph.createBuffer("visibility texels", {size: texelBytes, usage: .Storage})
        result.tail   = graph.createBuffer("visibility tail", {size: tailBytes, usage: .Storage | .Indirect})

        with ref passes.raster
        {
            .pipelines = [raster.pipelines[0], raster.pipelines[1]]
            .frame     = frame
            .texels    = result.texels
            .tail      = result.tail
            .constants = {drawTable: me.drawTable().buffer.descriptor.index,
                          draws: me.visibilityDraws.descriptor.index,
                          chunks: raster.chunks.descriptor.index,
                          work: raster.work.descriptor.index,
                          width: width,
                          height: height,
                          workCount: cast(u32, raster.workWords.count),
                          smallPixels: raster.smallPixels}
        }

        let pass = graph.addPass("visibility raster", .Compute)
        graph.write(pass, result.texels)
        graph.write(pass, result.tail)
        recorders.add(ref passes.raster)
        return result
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
