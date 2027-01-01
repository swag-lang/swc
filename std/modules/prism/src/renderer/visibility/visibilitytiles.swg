#global internal

using Core, Core.Math

#assert(#sizeof(Shading.VisibilityTilePush) == 92)
#assert(#sizeof(Shading.PackedVisibilityPixel) == 12)

struct VisibilityDecodeLayout
{
    bytes:      u64
    packedBits: u32    // Width of the permutation and face bits, zero for wide records.
}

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
    packedBits:  u32
    lightingGroup: u32         // One-based list of tiles containing recorded standard surfaces.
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
    pipelines:    [3] PipelineHandle     // `shaders/visibilityclassify.swg`: clear, classify and list.
    counting:     bool                   // Whether the frames count the pixels they classify into `counters`.
    counters:     BufferHandle           // The counters of the last frame, in memory the CPU reads.
    counterEntry: Descriptor
}

impl VisibilityTiles
{
    // Pixels of a side of a tile.
    const TileSize = 8_u32

    const DecodedBytes       = 16_u64
    const PackedDecodedBytes = #sizeof(Shading.PackedVisibilityPixel)

    // Checks the pixel range before the draws and their permutations are known.
    func fitsPixels(width, height: u32, limit: u64)->bool
        => cast(u64, width) * height <= limit / PackedDecodedBytes

    func tilesAlong(length: u32)->u32 => length / TileSize + cast(u32, length % TileSize != 0)

    // Returns a layout that fits the individual storage bindings. The tile lists
    // are at least as large as their masks. Divide before multiplying the sizes.
    func layout(width, height: u32, groups, records, limit: u64)->VisibilityDecodeLayout
    {
        let tiles = cast(u64, tilesAlong(width)) * tilesAlong(height)
        if groups and (groups > limit / 16 or tiles > limit / #sizeof(u32) / groups)
        {
            return {}
        }

        let pixels = cast(u64, width) * height
        if pixels <= limit / DecodedBytes
        {
            return {bytes: pixels * DecodedBytes}
        }

        // Combine the draw and permutation with the face bit while keeping the
        // instance and first index at full width. Every declared record must fit.
        let bits = cast(u32, 65 - Math.leadingZeros(groups))
        if bits >= 32 or records > (1_u64 << (32 - bits)) or pixels > limit / PackedDecodedBytes
        {
            return {}
        }

        return {bytes: pixels * PackedDecodedBytes, packedBits: bits}
    }

    // Invocations of a group of the clear and the list.
    const GroupSize = 64_u32

    // Vertex stage of the resolves, whose file has the push constants of both stages.
    const SwagFile      = #run swagFile("visibilitytiles.swg", #include("shaders/visibilitytiles.swg"))
    const PlaceTileSwag = #run stageOf("placeVisibilityTile", [SwagCommon, SwagFrame, SwagFile])

    // The clear, the classification, then the lists.
    private const SwagClassify = #run swagFile("visibilityclassify.swg", #include("shaders/visibilityclassify.swg"))
    private const ClearSwag    = #run stageOf("clearVisibilityTiles", [SwagCommon, SwagVisibilityDraws, SwagClassify])
    private const ClassifySwag = #run stageOf("classifyVisibilityTile", [SwagCommon, SwagVisibilityDraws, SwagClassify])
    private const ListSwag     = #run stageOf("listVisibilityTiles", [SwagCommon, SwagVisibilityDraws, SwagClassify])

    // Returns pipeline `index`: the clear, the classification, then the lists.
    func desc(index: u32)->ComputePipelineDesc
    {
        let swag: [3] StageSource = [ClearSwag, ClassifySwag, ListSwag]
        return {shaders: {compute: swag[index], name: "visibilityclassify.comp"}, pushConstantBytes: cast(u32, #sizeof(Shading.VisibilityTilePush))}
    }

    // Starts building the pipelines on the shared task pool of `device`, when it can draw through
    // the visibility buffer, so that the first frame that does takes them built.
    func queuePipelines(device: Gpu.IPipelinePreparation, features: DeviceFeatures)
        where ends any DebugDraw.Hud.groups
        where ends device
    {
        if not features.primitiveIds or not features.storageBuffers or not features.compute
        {
            return
        }

        for index in 3
        {
            device.prepareCompute(desc(cast(u32, index)))
        }
    }

    mtd adoptPipelines(adoption: Gpu.IPipelineAdoption)
    {
        for index in 3 where not .pipelines[index].isValid()
        {
            .pipelines[index] = adoption.adoptComputePipeline(desc(cast(u32, index)))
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
            .pipelines[index] = try device.createComputePipeline(desc(cast(u32, index)))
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
        var constants = Shading.VisibilityTilePush{target: graph.colorDescriptor(.target, color).index,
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
                                                   counters: .counters,
                                                   packedBits: frame.packedBits,
                                                   lightingGroup: frame.lightingGroup}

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
        let materials = cast(u32, .visibilityGroups.count)
        if not materials
        {
            return {}
        }

        let lightingGroup = cast(u32, .visibilityLightingGroup())
        let groups = materials + (lightingGroup != 0 ? 1_u32 : 0_u32)
        let layout = VisibilityTiles.layout(width, height, groups, .visibilityRecords.count, .device.features().maxStorageBufferBytes)
        Swag.assert(layout.bytes, "the visibility resolve selected a layout during preflight")
        try .visibilityTiles.preparePipelines(.device)
        var result: VisibilityTileFrame
        result.width       = width
        result.height      = height
        result.tilesPerRow = VisibilityTiles.tilesAlong(width)
        result.tiles       = result.tilesPerRow * VisibilityTiles.tilesAlong(height)
        result.maskWords   = (groups + 31) / 32
        result.groups      = groups
        result.lightingGroup = lightingGroup
        result.packedBits  = layout.packedBits
        result.decoded     = graph.createBuffer("visibility decoded", {size: layout.bytes, usage: .Storage})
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
