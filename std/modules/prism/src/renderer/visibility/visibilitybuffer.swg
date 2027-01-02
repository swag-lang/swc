#global internal

using Core, Core.Math

alias VisibilityDraw = Shading.VisibilityDraw

#assert(#sizeof(VisibilityDraw) == 5 * #sizeof(Vector4))

// The storage entries of the vertex streams and indices of one primitive, through which a
// resolve fetches the triangles it shades. They are made on first use and follow the buffers
// they were made for.
struct VisibilityStorage
{
    buffers:  BufferHandle     // The first vertex stream they were made for.
    vertices: Descriptor
    indices:  Descriptor
    extras:   Descriptor
}

impl VisibilityStorage
{
    // Makes the entries follow the vertex streams `vertices` and `extras` and the indices
    // `indices`, and reports whether they do.
    mtd follow(device: IDevice, vertices, indices, extras: BufferHandle)->bool
    {
        if .buffers.isValid() and .buffers.id == vertices.id
        {
            return true
        }

        .release(device)
        .vertices = catch device.createBufferDescriptor(vertices, 0, 0) orelse Descriptor{}
        .indices  = catch device.createBufferDescriptor(indices, 0, 0) orelse Descriptor{}
        if extras.isValid()
        {
            .extras = catch device.createBufferDescriptor(extras, 0, 0) orelse Descriptor{}
        }

        if not .vertices.isValid() or
           not .indices.isValid() or
           (extras.isValid() and not .extras.isValid())
        {
            .release(device)
            return false
        }

        .buffers = vertices
        return true
    }

    // Releases the entries.
    mtd release(device: IDevice)
    {
        device.destroyDescriptor(.vertices)
        device.destroyDescriptor(.indices)
        device.destroyDescriptor(.extras)
        deref me = {}
    }
}

// Draws the depth, the draw and the triangle of each opaque and masked draw into the visibility
// buffer (std.prism.028), in place of the depth prepass.
//
// Every opaque draw of the frame enters it, the deformed ones and the levels of detail included,
// so that its depth is the depth of the opaque scene. A pixel stores an identifier plus one,
// shifted over the bit of the face seen, then the triangle of the draw (`Swag.Shader.primitiveIndex()`); zero
// marks a pixel no draw covers. Masked draws test their alpha as in the prepass. The draws the
// resolve cannot shade keep their forward shading, which tests this depth for equality as it
// would the prepass's.
//
// The identifiers name the CPU draws by their position in the frame's opaque draws, then the
// instances culled on the GPU ([[GpuCulling]]) by the position of their entry in the lists of the
// culled buffer, past the CPU draws: the first lists, then the second lists of occlusion, which
// repeat their layout. The resolve finds the bucket of an entry among the bucket records that
// follow the CPU draws in [[VisibilityDraw]], by their first entries, and its instance in the
// list. A frame whose clusters the GPU cuts ([[GpuClusterCut]]) names them in the same way: each
// bucket of clusters owns as many identifiers as draws it may hold, and the identifier of a draw
// names its instance slot and the arguments that give its first index in the chunk of the page
// pool, from which the resolve fetches its triangle. With 31 bits of identifier, a frame names
// `MaxIds` CPU draws and entries; the culling filter keeps the entries of both lists within
// `MaxCulledIds` before the camera culls ([[Renderer.cullFilter]]), and a frame whose CPU draws
// and entries or clusters overflow the rest leaves the visibility buffer
// ([[Renderer.leaveVisibilityBuffer]]). A triangle of a draw takes the 32 bits of its own word.
//
// When the frame culls in two phases, the pass draws the CPU draws and the first lists, the
// pyramid of the second phase reduces its depth, and a `second` pass draws the second lists.
struct VisibilityPass
{
    renderer: *const Renderer
    world:    *const RenderWorld
    frame:    Shading.FrameConstants
    target:   GraphResource     // The visibility buffer and its depth.
    tail:     GraphResource     // The hardware tail of a software-rasterized frame ([[VisibilityRaster]]).
    second:   bool     // Whether it draws the second lists of the buckets alone.
}

impl VisibilityPass
{
    // Format of the visibility buffer.
    const Format = TextureFormat.Rg32Uint

    // Identifiers a texel names: the CPU draws and the entries of the lists.
    const MaxIds = (1_u64 << 31) - 1

    // Entries of both lists of the buckets that the identifiers name at most.
    const MaxCulledIds = 1_u64 << 30

    // Identifiers past the CPU draws of one block of the lookup from an identifier to its bucket.
    const LookupBlock = 64_u64

    // Returns the description of the visibility buffer of a view of `width` by `height` pixels.
    func targetDesc(width, height: u32)->TargetDesc => {width: width, height: height, format: Format, sampled: true, sampledDepth: true}

    // Returns the items of the pass: its draws, the hardware tail of a software-rasterized frame,
    // then the buckets of the instances culled on the GPU; the buckets alone for the `second` pass.
    mtd const itemCount()->u32
    {
        let buckets = cast(u32, .renderer.gpuCulling.buckets.count)
        return .second ? buckets : cast(u32, .renderer.drawKeys.count) + (.tail.isValid() ? 1 : 0) + buckets
    }
}

impl IRenderPass for VisibilityPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, items: GraphItems)
    {
        let draws = ref .renderer.recordedDraws
        if .second
        {
            commands.resumePass(graph.target(.target))
            let record = graph.writeRecord(commands, .frame)
            recordCulledDraws(.renderer, secondItems(draws, items), .Visibility, commands, record, second: true)

            // The tail of the second lists the software rasterization drew follows the buckets.
            if .tail.isValid() and items.first + items.count >= draws.culled.buckets.count
            {
                recordVisibilityTail(.renderer, graph, commands, record, .tail, second: true)
            }

            commands.endPass()
            return
        }

        commands.beginPass(graph.target(.target), {0, 0, 0, 0})
        let record = graph.writeRecord(commands, .frame)
        let keys   = cast(u32, draws.keys.count)
        let end    = items.first + items.count
        let first  = Math.min(items.first, keys)
        recordDraws(.renderer, .world, draws.keys[first until Math.min(end, keys)], .Visibility, commands, record, first)

        // The tail follows the CPU draws, whose triangles it draws, then come the buckets.
        let tail = .tail.isValid() ? 1_u32 : 0_u32
        if tail and items.first <= keys and end > keys
        {
            recordVisibilityTail(.renderer, graph, commands, record, .tail, second: false)
        }

        let drawn   = keys + tail
        let buckets = draws.culled.buckets
        let count   = cast(u32, buckets.count)
        let start   = Math.min(Math.max(items.first, drawn) - drawn, count)
        let stop    = Math.min(Math.max(end, drawn) - drawn, count)
        recordCulledDraws(.renderer, buckets[start until stop], .Visibility, commands, record)
        commands.endPass()
    }
}

// Shades the pixels of the visibility buffer whose draws a resolve shades, inside the forward
// pass, over the same scene color.
//
// Each resolve permutation of the frame draws, with one indirect draw, the tiles the
// classification found it in, and shades the pixels of those tiles that the classification
// decoded for it ([[VisibilityTiles]]).
func recordVisibilityResolve(renderer: *const Renderer,
                             graph: *const RenderGraph,
                             commands: *CommandList,
                             frameRecord: u32,
                             tiles: VisibilityTileFrame,
                             materialBuffer: GraphResource,
                             surface: GraphResource = {},
                             splitLights: [..] const PipelineHandle = [])
    where ends commands.commands
{
    if not tiles.isValid()
    {
        return
    }

    let draws     = ref renderer.recordedDraws
    var constants = Shading.VisibilityResolvePush{forward: draws.constants}
    constants.forward.frame = frameRecord
    constants.visibility    = [graph.bufferDescriptor(tiles.decoded).index, draws.visibilityDraws, 0, 0]
    constants.tiles         = [graph.bufferDescriptor(tiles.lists).index, tiles.tiles, tiles.tilesPerRow, tiles.packedBits]
    constants.size          = [tiles.width, tiles.height, 0, 0]
    if surface.isValid()
    {
        constants.size[3] = graph.bufferDescriptor(surface).index
    }
    if materialBuffer.isValid()
    {
        constants.visibility[3] = graph.colorDescriptor(materialBuffer, 0).index
        constants.size[2]       = renderer.screenSpace.nearest.index
    }

    let arguments = graph.buffer(tiles.arguments)
    var sharedLight: PipelineHandle
    for pipeline, group in draws.visibilityGroups
    {
        constants.visibility[2] = cast(u32, group + 1)
        if group < splitLights.count and splitLights[group].isValid()
        {
            Swag.assert(not sharedLight.isValid() or sharedLight.id == splitLights[group].id, "one view shares its lighting variant")
            sharedLight = splitLights[group]
            continue
        }

        Swag.require(not renderer.pipelines.key(pipeline).storedSurface, "a stored surface needs its shared lighting pass")
        renderer.pipelines.bind(commands, pipeline)
        commands.setPushConstants(constants)
        commands.drawIndirect(arguments, cast(u64, group) * 16, 1)
    }

    if sharedLight.isValid()
    {
        Swag.assert(tiles.lightingGroup != 0, "recorded surfaces have a shared tile list")
        constants.visibility[2] = tiles.lightingGroup
        commands.setPipeline(sharedLight)
        commands.setPushConstants(constants)
        commands.drawIndirect(arguments, cast(u64, tiles.lightingGroup - 1) * 16, 1)
    }
}

// Records the materials of the selected visibility permutations into the surface buffer.
struct VisibilitySurfacePass
{
    renderer:       *const Renderer
    frame:          Shading.FrameConstants
    target:         GraphResource     // The scene color, left as it is, or the G-buffer whose material images the pass fills.
    materialBuffer: GraphResource
    surface:        GraphResource     // None when every material of the view lights itself.
    tiles:          VisibilityTileFrame
    pipelines:      [..] const PipelineHandle = []
}

impl IRenderPass for VisibilitySurfacePass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        let draws = ref .renderer.recordedDraws
        let frame = ForwardPass.shadingRecord(.renderer, .frame)
        var constants = Shading.VisibilityResolvePush{forward: draws.constants}
        constants.forward.frame = graph.writeRecord(commands, frame)
        constants.visibility = [graph.bufferDescriptor(.tiles.decoded).index, draws.visibilityDraws, 0, 0]
        constants.tiles = [graph.bufferDescriptor(.tiles.lists).index, .tiles.tiles, .tiles.tilesPerRow, .tiles.packedBits]
        constants.size = [.tiles.width, .tiles.height, 0, 0]
        if .surface.isValid()
        {
            constants.size[3] = graph.bufferDescriptor(.surface).index
            Swag.require(constants.size.w != 0, "the visibility surface buffer has a descriptor")
        }

        if .materialBuffer.isValid()
        {
            constants.visibility[3] = graph.colorDescriptor(.materialBuffer, 0).index
            constants.size[2] = .renderer.screenSpace.nearest.index
        }

        commands.resumePass(graph.target(.target))
        for pipeline, group in .pipelines where pipeline.isValid()
        {
            constants.visibility[2] = cast(u32, group + 1)
            commands.setPipeline(pipeline)
            commands.setPushConstants(constants)
            commands.drawIndirect(graph.buffer(.tiles.arguments), group * 16, 1)
        }
        commands.endPass()
    }
}

impl Renderer
{
    // Reports whether the frames of the current settings may draw their opaque surfaces through
    // the visibility buffer.
    mtd const supportsVisibilityBuffer()->bool => .visibilityBufferFor(ref .settings)

    // Reports whether frames of `settings` draw their opaque surfaces through the visibility
    // buffer: a single-sampled scene color, on a device whose fragment stages read the triangle
    // they cover, whose shaders read buffers and whose points can cover a tile.
    mtd const visibilityBufferFor(settings: *const RenderSettings)->bool
    {
        let features = .device.features()
        return settings.visibilityBuffer and
               settings.samples <= 1 and
               features.primitiveIds and
               features.storageBuffers and
               features.maxPointSize >= cast(f32, VisibilityTiles.TileSize)
    }

    // Returns the storage entries of the buffers a draw of `gpu` reads: those of the primitive,
    // or those of its level of detail `level`, making them when the buffers changed; null when
    // the device cannot make them or the level is a packed cluster page, which the resolve reads
    // from its chunk of the page pool.
    mtd visibilityStorage(gpu: *GpuPrimitive, level = NoLevel)->maybe *const VisibilityStorage
        where result from me or gpu
    {
        if level == NoLevel
        {
            let storage = ref gpu.visibility
            return storage.follow(.device, gpu.vertices, gpu.indices, gpu.extras) ? storage : null
        }

        let entry = ref .meshLevels[level]
        if entry.packed
        {
            return null
        }

        let storage = ref entry.visibility
        return storage.follow(.device, entry.vertices, entry.indices, entry.extras) ? storage : null
    }

    // Writes what the resolve reads of each opaque draw of the frame, by position in `drawKeys`,
    // then of each bucket of the instances culled on the GPU, and lists the resolve permutations
    // the frame draws. A software-rasterized frame also lays out the chunks of the draws
    // ([[VisibilityRaster]]): one per 64 triangles of a draw the resolve shades, one for any other
    // draw, then those of the instances or clusters of the buckets it rasterizes.
    mtd writeVisibilityDraws(screenSpace: bool, width, height: u32) fail
    {
        .visibilityRecords.clear()
        .visibilityGroups.clear()
        let range = .device.features().maxStorageBufferBytes
        .visibilityRaster.beginFrame(not .visibilityInGBuffer and
                                     .softwareRasterFor(ref .settings) and
                                     cast(u64, width) * height <= range / #sizeof(u64))

        // Returns what the resolve `resolve` reads of a draw of `gpu`, of the buffers of its level
        // of detail `level` when it draws one, in the permutations of the frame.
        func resolved(renderer: *Renderer, gpu: *GpuPrimitive, level: u32, resolve: u32)->VisibilityDraw
        {
            var group = Slice.findLinear(renderer.visibilityGroups.toSlice(), resolve)
            if group == Swag.U64.Max
            {
                group = renderer.visibilityGroups.count
                renderer.visibilityGroups.add(resolve)
            }

            var storage    = gpu.visibility
            var indexCount = gpu.indexCount
            var firstIndex = 0_u32
            if level != NoLevel
            {
                let entry = ref renderer.meshLevels[level]
                storage    = entry.visibility
                indexCount = entry.indexCount
                firstIndex = entry.firstIndex
            }

            var result = VisibilityDraw{material: gpu.material,
                                        vertices: storage.vertices.index,
                                        indices: storage.indices.index,
                                        extras: storage.extras.index,
                                        extraStride: gpu.extraStride / cast(u32, #sizeof(f32)),
                                        group: cast(u32, group + 1),
                                        triangles: indexCount / 3,
                                        firstIndex: firstIndex}

            let shader = renderer.pipelines.key(resolve)
            if shader.storedSurface
            {
                result.flags |= VisibilityDraw.StoredSurface
                if shader.textureMask() & (1_u32 << cast(u32, TextureSlot.Normal))
                {
                    result.flags |= VisibilityDraw.NormalMap
                }
            }
            if shader.has(ShaderKey.MirroredBit)
            {
                result.flags |= VisibilityDraw.Mirrored
            }

            if shader.has(ShaderKey.DoubleSidedBit)
            {
                result.flags |= VisibilityDraw.DoubleSided
            }

            if shader.alphaMode() == .Mask
            {
                result.flags |= VisibilityDraw.Masked
            }

            return result
        }

        for key, position in .drawKeys
        {
            let index  = key & DrawIndexMask
            let item   = .drawItems[index]
            let state  = ref .drawPipelines[index]
            var draw: VisibilityDraw
            var chunks = 1_u32
            if state.resolve != PipelineCache.Missing
            {
                draw          = resolved(me, ref .primitives[item.primitive], state.level, state.resolve)
                draw.instance = item.instance
                chunks        = (draw.triangles + VisibilityRaster.ChunkTriangles - 1) / VisibilityRaster.ChunkTriangles
            }

            if .visibilityRaster.active
            {
                state.software = state.software and .visibilityRaster.fitsTail(draw.triangles)
                let masked = (draw.flags & VisibilityDraw.Masked) != 0
                draw.firstChunk = .visibilityRaster.addChunks(cast(u32, position), chunks, draw.triangles, state.software, masked)
            }

            .visibilityRecords.add(draw)
        }

        // A bucket of clusters decodes them from the words of its chunk of the page pool, at the
        // corner address the arguments of each draw give as their vertex offset.
        let culling = ref .gpuCulling
        for ref bucket in culling.buckets
        {
            var draw: VisibilityDraw
            if bucket.resolve != PipelineCache.Missing
            {
                draw = resolved(me, ref .primitives[bucket.primitive], bucket.level, bucket.resolve)
                if bucket.chunk != ClusterPagePool.NoChunk
                {
                    draw.vertices    = .clusterPages.chunks[bucket.chunk].storage.index
                    draw.indices     = 0
                    draw.extras      = 0
                    draw.extraStride = 0
                    draw.commands    = bucket.arguments
                }
            }

            draw.instance   = bucket.position
            draw.firstEntry = bucket.entry
            draw.capacity   = bucket.capacity
            draw.secondList = bucket.secondPosition

            // The first list of a bucket the resolve shades is rasterized in software, its large
            // triangles through the hardware tail, as the triangles of a CPU draw. A bucket of
            // clusters or of a classic level counts its draws in a word of its own, one draw an
            // entry; a bucket of instances counts them in the instances of its one draw.
            if .visibilityRaster.active and
               bucket.resolve != PipelineCache.Missing and
               VisibilityRaster.rasterizes(.pipelines.key(bucket.resolve))
            {
                let clusters = bucket.chunk != ClusterPagePool.NoChunk
                let classic  = bucket.seededClassic
                if clusters
                {
                    draw.triangles = cast(u32, MeshPageCook.ClusterTriangles)
                }

                // The visibility pass draws the second lists of occlusion in the forward path; the
                // G-buffer draws them in the screen-space path. A classic level draws in the
                // first phase alone.
                let second = culling.occludes and not screenSpace and not classic
                let chunks = (draw.triangles + VisibilityRaster.ChunkTriangles - 1) / VisibilityRaster.ChunkTriangles
                let first  = .visibilityRaster.addBucketChunks(bucket.capacity, chunks, clusters, second)
                if first != Swag.U32.Max
                {
                    draw.firstChunk = first
                    draw.live       = clusters or classic ? bucket.count : bucket.arguments + 1
                    draw.flags      |= VisibilityDraw.Software
                    bucket.software = true
                    if second
                    {
                        draw.secondLive       = clusters ? bucket.secondCount : bucket.secondArguments + 1
                        draw.secondList       = clusters ? bucket.secondArguments : bucket.secondPosition
                        draw.flags            |= VisibilityDraw.Second
                        bucket.secondSoftware = true
                    }

                    // A cluster that the software rasterization sends to the hardware whole draws
                    // through the mesh stages, when the bucket has them, rather than the tail of
                    // the vertex stage.
                    if clusters and bucket.meshVisibility != PipelineCache.Missing
                    {
                        draw.meshTail = .visibilityRaster.addMeshTail(bucket.capacity)
                    }
                }
            }

            if .visibilityRaster.active and not bucket.software
            {
                draw.firstChunk = .visibilityRaster.nextChunk()
            }

            .visibilityRaster.meshTails.add(draw.meshTail)
            .visibilityRecords.add(draw)
        }

        // The bucket of the first identifier of each block, from which the resolve looks for the
        // bucket of an identifier among the few that start in its block.
        let buckets = culling.buckets.toSlice()
        let blocks  = ref .visibilityBlockWords
        blocks.clear()
        if buckets.count
        {
            let last  = buckets[buckets.count - 1]
            let limit = cast(u64, last.entry) + last.capacity
            var owner = 0_u64
            for block in (limit + VisibilityPass.LookupBlock - 1) / VisibilityPass.LookupBlock
            {
                let first = block * VisibilityPass.LookupBlock
                while owner + 1 < buckets.count and buckets[owner + 1].entry <= first
                {
                    owner += 1
                }

                blocks.add(cast(u32, owner))
            }
        }

        while blocks.count % 4 or blocks.isEmpty()
        {
            blocks.add(0)
        }

        let lightingGroup = .visibilityLightingGroup()
        let groups = .visibilityGroups.count + (lightingGroup != 0 ? 1_u64 : 0_u64)
        if groups > Swag.U32.Max or
           not VisibilityTiles.layout(width, height, cast(u32, groups), .visibilityRecords.count, range).bytes or
           .visibilityRecords.count > range / #sizeof(VisibilityDraw) or
           blocks.count > range / #sizeof(u32)
        {
            try .leaveVisibilityBuffer()
            return
        }

        let elements = Swag.makeSlice(cast([*] const Vector4, cast(*void, .visibilityRecords.toSlice().buffer)), .visibilityRecords.count * 5)
        try .visibilityDraws.write(.device, elements)
        try .visibilityBlocks.write(.device, Swag.makeSlice(cast([*] const Vector4, cast(*void, blocks.toSlice().buffer)), blocks.count / 4))
        try .visibilityRaster.write(.device, cast(u32, buckets.count))
        if not .visibilityRaster.active
        {
            for ref bucket in culling.buckets
            {
                bucket.software       = false
                bucket.secondSoftware = false
            }
        }
    }

    // The last tile list is shared by the recorded materials, when at least one uses them.
    mtd const visibilityLightingGroup()->u64
    {
        for pipeline in .visibilityGroups where .pipelines.key(pipeline).storedSurface
        {
            return .visibilityGroups.count + 1
        }
        return 0
    }

    // Returns the G-buffer pipeline that writes the material of a draw of `primitive` by `gbuffer`.
    private mtd wholeGBuffer(primitive, gbuffer: u32)->u32 fail
    {
        let key = .pipelines.key(gbuffer)
        return try .unrecordedGBuffer(ref .primitives[primitive], {gbuffer: gbuffer}, true, key.has(ShaderKey.MirroredBit), false, false, key.has(ShaderKey.PagedBit))
    }

    // Turns the current frame back to the depth prepass and the forward shading of every opaque
    // draw, once its draws are prepared ([[VisibilityPass.MaxIds]]).
    mtd leaveVisibilityBuffer() fail
    {
        // No resolve fills the G-buffer any more.
        for ref bucket in .gpuCulling.buckets where bucket.gbuffer != PipelineCache.Missing
        {
            let whole = try .wholeGBuffer(bucket.primitive, bucket.gbuffer)
            if whole != bucket.gbuffer
            {
                bucket.gbuffer     = whole
                bucket.meshGBuffer = bucket.meshGBuffer != PipelineCache.Missing ? try .meshPipelineFor(whole) : PipelineCache.Missing
            }
        }

        for ref state, index in .drawPipelines where state.gbuffer != PipelineCache.Missing
        {
            let whole = try .wholeGBuffer(.drawItems[index].primitive, state.gbuffer)
            if whole != state.gbuffer
            {
                state.gbuffer     = whole
                state.meshGBuffer = state.meshGBuffer != PipelineCache.Missing ? try .meshPipelineFor(whole) : PipelineCache.Missing
            }
        }

        .visibilityFrame         = false
        .drawsVisibility         = false
        .shadesForward           = true
        .visibilityRaster.active = false
        for ref bucket in .gpuCulling.buckets
        {
            bucket.visibility     = PipelineCache.Missing
            bucket.resolve        = PipelineCache.Missing
            bucket.software       = false
            bucket.secondSoftware = false
        }

        for ref state in .drawPipelines
        {
            state.resolve  = PipelineCache.Missing
            state.software = false
        }
    }
}
