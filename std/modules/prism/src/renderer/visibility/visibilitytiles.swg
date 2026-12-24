#global internal

using Core, Core.Math

// The push constants of `shaders/visibilityclassify.comp`.
struct VisibilityTileConstants
{
    target:      u32     // Visibility texture.
    texels:      u32     // Buffer table entries of the 64-bit visibility buffer, zero without software rasterization,
    chunks:      u32     // and of the draw position of each of its chunks.
    width:       u32
    height:      u32
    bucketChunk: u32     // First chunk of the buckets ([[VisibilityRaster]]).
    draws:       u32     // Buffer table entry of the draws of the visibility pass ([[VisibilityDraw]]).
    cpuDraws:    u32     // CPU draws, after which the bucket records follow.
    culled:      u32     // Buffer table entries of the culled buffer,
    blocks:      u32     // and of the bucket of each block of identifiers ([[VisibilityPass.LookupBlock]]).
    entries:     u32     // Entries of the first lists.
    buckets:     u32
    decoded:     u32     // Buffer table entries of the decoded pixels,
    masks:       u32     // of the permutation masks of the tiles,
    lists:       u32     // of the tiles of each permutation,
    arguments:   u32     // and of the indirect draw of each permutation.
    tilesPerRow: u32
    tiles:       u32
    maskWords:   u32     // Words of the mask of a tile.
    groups:      u32     // Resolve permutations.
    counters:    u32     // Buffer table entry of the counters of the classification ([[VisibilityTileCounters]]), zero for none.
}

#assert(#sizeof(VisibilityTileConstants) == 84)

// The covered pixels of the last frame that counted, as its classification found them.
struct VisibilityTileCounters
{
    resolved: u32     // Pixels a resolve shades,
    forward:  u32     // those the forward pass shades over the buffer's depth,
    rejected: u32     // and pixels whose culled identifier names no entry of its bucket.
}

// The buffers of the classification of one frame, as its passes declare them.
struct VisibilityTileFrame
{
    decoded:     GraphResource     // The surface of each pixel, decoded.
    masks:       GraphResource     // The permutations of each tile, a bit each.
    lists:       GraphResource     // The tiles of each permutation, `tiles` a permutation.
    arguments:   GraphResource     // The indirect draw of each permutation: six vertices, an instance per tile.
    width:       u32
    height:      u32
    tilesPerRow: u32
    tiles:       u32
    maskWords:   u32
    groups:      u32
}

impl VisibilityTileFrame
{
    // Reports whether the frame classifies its pixels.
    mtd const isValid()->bool => .decoded.isValid()
}

// The classification of the pixels of the visibility buffer by resolve permutation (std.prism.028),
// as Nanite classifies its tiles by material.
//
// A compute pass after the visibility pass, and after the merge of a software-rasterized frame,
// decodes the surface of each pixel once: the draw or bucket record, the draw record of its
// instance, the first index of its triangle and its permutation, which the lookups of the
// identifiers of the buckets and of the chunks of the 64-bit buffer give. It marks the
// permutation in a mask per tile of 8 by 8 pixels, then lists each tile once for each
// permutation of its mask and counts it in the indirect draw of that permutation. Each resolve
// then draws two triangles over each tile of its list instead of a triangle over the view, and
// reads the decoded surface of its pixels: a pixel is read by the resolves of the permutations of
// its tile alone, and decoded once.
struct VisibilityTiles
{
    pipelines:    [3] PipelineHandle     // `shaders/visibilityclassify.comp`: clear, classify and list.
    counting:     bool                   // Whether the frames count the pixels they classify into `counters`.
    counters:     BufferHandle           // The counters of the last frame, in memory the CPU reads.
    counterEntry: Descriptor
}

impl VisibilityTiles
{
    // Pixels of a side of a tile.
    const TileSize = 8_u32

    const DecodedBytes = 16_u64

    func tilesAlong(length: u32)->u32 => length / TileSize + cast(u32, length % TileSize != 0)

    // The full tile lists are at least as large as their masks. Check all three descriptor
    // ranges before choosing the resolve. Divide first so even a maximally sized view is safe.
    func fits(width, height: u32, groups, limit: u64)->bool
    {
        if cast(u64, width) * height > limit / DecodedBytes
        {
            return false
        }

        let tiles = cast(u64, tilesAlong(width)) * tilesAlong(height)
        return not groups or (groups <= limit / 16 and tiles <= limit / #sizeof(u32) / groups)
    }

    // Invocations of a group of the clear and the list.
    const GroupSize = 64_u32

    // Vertex stage of the resolves.
    const VertexSource = #run shaderText(#include("shaders/visibilitytiles.vert"))
    private const ClassifySource = #run shaderText(#include("shaders/visibilityclassify.comp"))

    // Returns the source of pipeline `index`: the clear, the classification, then the lists.
    func source(index: u32)->String
    {
        let modes: [3] string = ["#define VISIBILITY_TILES_CLEAR\n",
                                 "#define VISIBILITY_TILES_CLASSIFY\n",
                                 "#define VISIBILITY_TILES_LIST\n"]
        return VisibilityRaster.source(ClassifySource, modes[index])
    }

    // Returns the pipeline of `text`, a source [[VisibilityTiles.source]] returned.
    func desc(text: string)->ComputePipelineDesc
    {
        return {shaders: {glslCompute: text, name: "visibilityclassify.comp"}, pushConstantBytes: cast(u32, #sizeof(VisibilityTileConstants))}
    }

    // Starts building the pipelines on the shared task pool of `device`, when it can draw through
    // the visibility buffer, so that the first frame that does takes them built.
    func queuePipelines(device: *VulkanDevice)
        where ends any DebugDraw.Hud.groups
        where ends device
    {
        let features = device.caps
        if not features.primitiveIds or not features.storageBuffers or not features.compute
        {
            return
        }

        for index in 3
        {
            let text = source(cast(u32, index))
            device.prepareComputePipeline(desc(text))
        }
    }

    mtd adoptPipelines(device: *VulkanDevice)
    {
        for index in 3 where not .pipelines[index].isValid()
        {
            let text = source(cast(u32, index))
            .pipelines[index] = device.adoptCompute(desc(text))
            if not .pipelines[index].isValid()
            {
                return
            }
        }
    }

    mtd const ready()->bool => .pipelines[2].isValid()

    // Creates the pipelines, once.
    mtd preparePipelines(device: IDevice) fail
    {
        if .pipelines[2].isValid()
        {
            return
        }

        defer #fail .release(device)
        for index in 3
        {
            let text = source(cast(u32, index))
            .pipelines[index] = try device.createComputePipeline(desc(text))
        }
    }

    // Releases the pipelines and the counters.
    mtd release(device: IDevice)
    {
        for ref pipeline in .pipelines
        {
            device.destroyPipeline(deref pipeline)
            deref pipeline = {}
        }

        .releaseCounters(device)
    }

    // Makes the frames count the pixels their classification finds, or stop counting.
    mtd setCounting(device: IDevice, counting: bool) fail
    {
        .counting = counting
        if not counting
        {
            .releaseCounters(device)
            return
        }

        if .counters.isValid()
        {
            return
        }

        let bytes = cast(u64, #sizeof(VisibilityTileCounters))
        .counters     = try device.createBuffer({size: bytes, usage: .Storage, memory: .Readback}, [])
        .counterEntry = catch device.createBufferDescriptor(.counters, 0, 0) orelse Descriptor{}
        if not .counterEntry.isValid()
        {
            .releaseCounters(device)
            fail Swag.SystemError{"the device cannot describe the counters of the classification of the visibility buffer"}
        }
    }

    // Returns the counters of the last frame that counted, once its work is complete.
    mtd readCounters(device: IDevice)->VisibilityTileCounters fail
    {
        if not .counters.isValid()
        {
            return {}
        }

        try device.invalidateBuffer(.counters, 0, #sizeof(VisibilityTileCounters))
        let bytes = try device.mapBuffer(.counters)
        return deref cast(*const VisibilityTileCounters, bytes.buffer)
    }

    // Releases the counters.
    mtd releaseCounters(device: IDevice)
    {
        device.destroyDescriptor(.counterEntry)
        if .counters.isValid()
        {
            device.destroyBuffer(.counters)
        }

        .counters     = {}
        .counterEntry = {}
    }
}

// The compute pass that classifies the pixels of the visibility buffer ([[VisibilityTiles]]).
struct VisibilityClassifyPass
{
    renderer:  *const Renderer
    pipelines: [3] PipelineHandle
    target:    GraphResource             // The visibility texture.
    raster:    VisibilityRasterFrame     // The 64-bit buffer of a software-rasterized frame.
    frame:     VisibilityTileFrame
    counters:  u32     // Buffer table entry of the counters, when the frame counts.
}

impl IRenderPass for VisibilityClassifyPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        let draws     = ref .renderer.recordedDraws
        let culled    = ref draws.culled
        let frame     = .frame
        let color     = graph.resources[.target.id - 1].desc.colorCount == 4 ? 3_u32 : 0_u32
        var constants = VisibilityTileConstants{target: graph.colorDescriptor(.target, color).index,
                                                texels: .raster.isValid() ? graph.bufferDescriptor(.raster.texels).index : 0,
                                                chunks: draws.visibilityChunks,
                                                width: frame.width,
                                                height: frame.height,
                                                bucketChunk: .renderer.visibilityRaster.bucketChunk,
                                                draws: draws.visibilityDraws,
                                                cpuDraws: cast(u32, draws.keys.count),
                                                culled: culled.entry,
                                                blocks: draws.visibilityBlocks,
                                                entries: culled.entries,
                                                buckets: cast(u32, culled.buckets.count),
                                                decoded: graph.bufferDescriptor(frame.decoded).index,
                                                masks: graph.bufferDescriptor(frame.masks).index,
                                                lists: graph.bufferDescriptor(frame.lists).index,
                                                arguments: graph.bufferDescriptor(frame.arguments).index,
                                                tilesPerRow: frame.tilesPerRow,
                                                tiles: frame.tiles,
                                                maskWords: frame.maskWords,
                                                groups: frame.groups,
                                                counters: .counters}

        // Each step reads what the one before wrote, the counters included.
        let counters = .counters ? .renderer.visibilityTiles.counters : BufferHandle{}
        let buffers: [3] BufferHandle = [graph.buffer(frame.masks), graph.buffer(frame.arguments), counters]

        func written(commands: *CommandList, buffers: [3] BufferHandle)
        {
            for buffer in buffers where buffer.isValid()
            {
                var barrier = Barrier.ofBuffer(buffer, .ShaderWrite, .ShaderWrite)
                barrier.beforeStages = .Compute
                barrier.afterStages  = .Compute
                commands.barrier(barrier)
            }
        }

        let words = Math.max(frame.tiles * frame.maskWords, frame.groups)
        commands.setPipeline(.pipelines[0])
        commands.setPushConstants(constants)
        commands.dispatch((words + VisibilityTiles.GroupSize - 1) / VisibilityTiles.GroupSize)
        written(commands, buffers)

        commands.setPipeline(.pipelines[1])
        commands.setPushConstants(constants)
        commands.dispatch(frame.tilesPerRow, frame.tiles / frame.tilesPerRow)
        written(commands, buffers)

        commands.setPipeline(.pipelines[2])
        commands.setPushConstants(constants)
        commands.dispatch((frame.tiles + VisibilityTiles.GroupSize - 1) / VisibilityTiles.GroupSize)
    }
}

impl Renderer
{
    // Declares, once the visibility buffer `visibility` and the 64-bit buffer of `raster` hold
    // the frame's surfaces, the compute pass that classifies the pixels of a view of `width` by
    // `height` by resolve permutation; returns its buffers, none when no resolve shades.
    mtd declareVisibilityTiles(graph: *RenderGraph,
                               recorders: *Array!{IRenderPass},
                               pass: *VisibilityClassifyPass,
                               visibility: GraphResource,
                               raster: VisibilityRasterFrame,
                               culled: GraphResource,
                               width,
                               height: u32)->VisibilityTileFrame fail
        where pass.renderer keeps me
        where recorders keeps pass
        where ends graph
        where ends recorders
    {
        let groups = cast(u32, .visibilityGroups.count)
        if not groups
        {
            return {}
        }

        try .visibilityTiles.preparePipelines(.device)
        var result: VisibilityTileFrame
        result.width       = width
        result.height      = height
        result.tilesPerRow = VisibilityTiles.tilesAlong(width)
        result.tiles       = result.tilesPerRow * VisibilityTiles.tilesAlong(height)
        result.maskWords   = (groups + 31) / 32
        result.groups      = groups
        result.decoded     = graph.createBuffer("visibility decoded", {size: cast(u64, width) * height * VisibilityTiles.DecodedBytes, usage: .Storage})
        result.masks       = graph.createBuffer("visibility tile masks", {size: cast(u64, result.tiles) * result.maskWords * #sizeof(u32), usage: .Storage})
        result.lists       = graph.createBuffer("visibility tile lists", {size: cast(u64, result.tiles) * groups * #sizeof(u32), usage: .Storage})
        result.arguments   = graph.createBuffer("visibility tile draws", {size: cast(u64, groups) * 16, usage: .Storage | .Indirect})

        let counters = .visibilityTiles.counting ? .visibilityTiles.counterEntry.index : 0
        deref pass = VisibilityClassifyPass{me, .visibilityTiles.pipelines, visibility, raster, result, counters}
        let classify = graph.addPass("visibility classify", .Compute)
        graph.read(classify, visibility)
        if raster.isValid()
        {
            graph.read(classify, raster.texels)
        }

        readCulledDraws(graph, classify, culled)
        graph.write(classify, result.decoded)
        graph.write(classify, result.masks)
        graph.write(classify, result.lists)
        graph.write(classify, result.arguments)
        recorders.add(pass)
        return result
    }
}
