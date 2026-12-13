#global public

using Core, Core.Math, Assets

// Counters of the primitives a [[Prism.Renderer]] streams from their files
// ([[Prism.ImportOptions.deferMeshBuffers]]).
struct MeshStreamingStats
{
    public
    {
        primitives:       u32     // Primitives the renderer streams.
        resident:         u32     // Of them, those with geometry on the GPU: they are drawn.
        failed:           u32     // Those that stopped on an error: they are not drawn.
        cooked:           u32     // Those streamed by level of detail, from a cooked pack or cooked in this run.
        levels:           u32     // Levels of detail of the cooked primitives, resident or not.
        residentLevels:   u32     // Of them, those on the GPU.
        regions:          u32     // Independently streamable regions of dense cooked primitives, resident or not.
        residentRegions:  u32     // Regions with a level of detail on the GPU.
        drawnRegions:     u32     // Regional draws of the last camera, including instances.
        bytes:            u64     // Bytes of vertex streams and indices written for them since the upload.
        residentBytes:    u64     // Bytes of vertex streams and indices they hold on the GPU now.
        drawnTriangles:   u64     // Triangles the camera's draws of the last frame held, every primitive included, both levels of a crossfade.
        shadowTriangles:  u64     // Triangles the casters of every shadow view of the last frame held.
        fading:           u32     // Draws of the last frame in a crossfade between two levels: each drew twice.
        evicted:          u32     // Levels dropped since the upload because the memory budget needed their bytes.
        released:         u32     // Levels dropped since the upload because the screen no longer needed them.
        memoryBudget:     u64     // Bytes of GPU memory the streamed geometry may hold ([[Prism.Renderer.setMeshMemoryBudget]]).
        proxies:          u32     // Primitives the traced scene holds through their proxy level ([[Prism.GlobalIlluminationSettings.proxyError]]).
        stagedProxies:    u32     // Proxies resident and waiting for the next batched update of the traced scene.
        proxyBytes:       u64     // Bytes of the levels finer than the coarsest that the memory budget holds whatever the view, for the proxies.
        tracedTriangles:  u64     // Triangles the traced scene holds, every primitive included.
        tracedBytes:      u64     // Bytes of its hierarchies, vertices and triangles on the GPU.
        tracedUpdates:    u32     // Batched updates that added or removed proxies since the upload.
        tracedUpdateTime: u64     // Microseconds of CPU those updates took.
        loader:           Streaming.LoaderStats     // Counters of the loader that reads and decodes them.
    }
}

// The vertex streams of a primitive, as the renderer writes them: the first stream, the second
// one with further coordinate sets and colors, and the indices.
internal struct GeometryView
{
    vertices:    [..] const Vertex = []
    extras:      [..] const f32    = []
    indices:     [..] const u32    = []
    extraSets:   u32      // Coordinate sets after the first in `extras`.
    hasColors:   bool     // Whether `extras` holds a color per vertex.
    flatNormals: bool     // Whether the primitive has no normals of its own, and is shaded flat.
}

// The vertex streams built from a scene primitive, which own their arrays.
internal struct GeometryStreams
{
    vertices:    Array!{Vertex}
    extras:      Array!{f32}
    extraSets:   u32
    hasColors:   bool
    flatNormals: bool
}

internal impl GeometryStreams
{
    // Builds the streams of `primitive`, computing the normals it lacks.
    func build(primitive: *const Primitive)->GeometryStreams
    {
        var result: #returntype
        result.vertices = buildVertices(primitive)
        let (extras, extraSets, hasColors) = buildExtras(primitive)
        result.extras      = #move extras
        result.extraSets   = extraSets
        result.hasColors   = hasColors
        result.flatNormals = primitive.normals.count != primitive.positions.count
        return result
    }

    // Returns the streams with `indices`, for [[Prism.Renderer.writeGeometry]].
    mtd const view(indices: [..] const u32)->GeometryView
    {
        var result: #returntype
        result.vertices    = .vertices.toSlice()
        result.extras      = .extras.toSlice()
        result.indices     = indices
        result.extraSets   = .extraSets
        result.hasColors   = .hasColors
        result.flatNormals = .flatNormals
        return result
    }
}

// Head of the data the decode of a streamed primitive delivers, followed by its first stream,
// its second stream and its indices, each starting on a multiple of 16 bytes. A cooked level of
// detail is stored the same way.
internal struct StreamedGeometry
{
    vertexCount: u64
    extraCount:  u64     // Floats of the second stream.
    indexCount:  u64     // Triangle indices.
    extraSets:   u32
    hasColors:   bool
    flatNormals: bool
    padding:     u16         // Written as zero, ignored when reading older packs.
    center:      Vector3     // Center of the box of the positions.
    texelScales: [2] f32     // Units per local unit of the first two coordinate sets, for the image demand.
    tailPadding: u32
}

#assert(#sizeof(StreamedGeometry) == 56)

// The GPU copy of one level of detail of a cooked primitive.
internal struct GpuMeshLevel
{
    vertices:   BufferHandle
    extras:     BufferHandle
    indices:    BufferHandle
    indexCount: u32
    error:      f32     // How far its surface may lie from level zero, in the primitive's local units.
    bytes:      u64     // Bytes of its buffers.
}

// Where a streamed primitive stands.
internal enum StreamedMeshStage
{
    Header       // The index of its cooked pack is read.
    Whole        // Its ranges are read and decoded whole, and cooked when it has a cook.
    Levels       // Its levels of detail are read from its pack, as the frames need them.
    Resident     // Its geometry, or every level it cooked, is on the GPU: nothing more loads.
    Paused       // Not wanted: its loads are released.
    Failed       // It could not be read or decoded.
}

// One level of detail of a streamed primitive.
internal struct StreamedMeshLevel
{
    part:       Streaming.Pack.Range     // Where its part lies in the resource of the pack.
    error:      f32     // How far its surface may lie from level zero, in local units.
    indexCount: u32
    bytes:      u64      // Bytes of its geometry as delivered, at least those of its buffers.
    request:    Streaming.Request     // Its load, while it is requested and not resident.
    priority:   f32      // Priority its load was last given.
    ready:      bool     // Whether its load delivered it and it waits for a frame.
}

// One primitive of the scene the renderer streams.
internal struct StreamedMesh
{
    primitive:       u32               // Index in `Renderer.primitives`.
    mesh:            u32               // Index of its mesh in the scene.
    file:            PrimitiveFile     // Where its geometry is read; its address is captured by the decodes.
    cook:            MeshCook          // How it is cooked into a pack of levels of detail.
    cookPath:        String            // File of its pack, once a lookup found it.
    looking:         bool              // Whether `head` is the lookup of its pack.
    stage:           StreamedMeshStage
    head:            Streaming.Request                // The first bytes of its pack, while they are read.
    request:         Streaming.Request                // Its whole geometry, decoded or cooked.
    pack:            maybe *Streaming.Pack.Source     // The pack its levels are read from.
    levels:          Array!{StreamedMeshLevel}        // Levels of detail, finest first, once known.
    resident:        u32                              // Finest level on the GPU, those coarser all are; `levels.count` for none.
    whole:           bool                             // Whether its whole geometry is on the GPU, without levels.
    priority:        f32 = 1                          // Its caller's priority; zero pauses it.
    requested:       f32                              // Priority its whole load or header was last given.
    scale:           f32                              // Screen pixels one local unit covers at the nearest point of its draws in the last frame.
    shadow:          f32                              // Shadow texels one local unit covers at the nearest point of its casters in the last frame.
    coverage:        f32                              // Share of the screen the boxes of its draws covered.
    seen:            bool                             // Whether a draw or a caster of the last frame showed it.
    drawn:           u32                              // Finest level a draw or a caster of the last frame drew; `NoLevel` for none.
    target:          u32                              // Finest level the memory plan gives it.
    needed:          u32                              // Finest level the screen needs, or that a draw shows; those finer are released.
    reopen:          bool                             // Whether its pack is read again after a cook, for the levels it did not keep.
    packless:        bool                             // Whether its pack could not be found after its cook: its levels are never read again.
    proxyBound:      f32 = -1                         // Largest error, in local units, of the level the traced scene takes; negative when nothing is traced.
    regions:         Array!{MeshRegion}               // Optional spatial regions of a dense primitive.
    regionGroups:    Array!{Bounds3}                  // Consecutive groups of the spatially sorted regions.
    awaitingRegions: bool                             // A cold cook uploaded only its fallback before opening the regional pack.
    regionsFailed:   bool                             // A bad region falls back to the classic mesh.
    proxy:           u32 = NoLevel                    // Level the traced scene takes, the coarsest when nothing is traced: it and those coarser stay resident.
}

// One delivery waiting for a frame with room in the upload budget: a level of a primitive, or
// all of its geometry.
internal struct MeshDelivery
{
    mesh:  u32     // Index in `MeshStreaming.meshes`.
    level: u32     // Level delivered, or `MeshStreaming.Whole`.
}

// Reads the primitives of a scene that the importer left in their files, decodes them into
// vertex streams on loader workers, and holds them until a frame writes them (std.prism.024).
//
// With a cook cache, each primitive is cooked once into a pack of levels of detail
// ([[MeshCook]]): the first run reads and decodes its ranges, simplifies the levels on a worker,
// writes the pack and uploads every level; later runs read the index of the pack, then the
// coarsest level, then each finer level the screen asks for, as the frames measure them. Without
// one, a primitive is read and drawn whole.
internal struct MeshStreaming
{
    activity:        maybe *ViewActivityLog
    loader:          Streaming.Loader
    source:          Streaming.FileSource
    cache:           maybe *Cook.Cache        // Where primitives are cooked; null for none. Borrowed from the renderer.
    onDemand:        bool     // Whether a primitive missing from the cache is cooked, or read whole without cooking.
    meshes:          Array!{StreamedMesh}     // Never resized while a load is held: the decodes read their files in place.
    owners:          HashTable!{u64, u32}     // Streamed primitive of each held request, by request id.
    ready:           Array!{MeshDelivery}     // Deliveries not yet written, oldest first.
    delivered:       Array!{Streaming.Request}
    byPrimitive:     Array!{u32}     // Streamed primitive of each renderer primitive, `NotStreamed` for the others.
    bytes:           u64             // Bytes of geometry written since the upload.
    wholeBytes:      u64             // Bytes of the buffers of the primitives written whole, without levels.
    levelError:      f32 = 1         // Screen pixels a level's error may cover where it is drawn.
    shadowError:     f32 = 1         // Shadow texels a caster's level error may cover.
    steps:           Array!{MeshPlanStep}     // Finer levels the plan weighs, kept between frames.
    keys:            Array!{u64}     // `steps` by need, most needed first.
    evicted:         u32             // Levels dropped for the memory budget since the upload.
    released:        u32             // Levels dropped as finer than the screen needs since the upload.
    residentRegions: u32             // Spatial regions currently on the GPU.
    hasRegions:      bool            // At least one pack supplies spatial regions.
    pageDemand:      Array!{MeshRegionLoad}     // Regions touched by the views of the last batch.
    previousPages:   Array!{MeshRegionLoad}     // Regions planned for the previous batch.
    pageBudget:      u64             // Bytes the classic level plan leaves for spatial regions.
}

// One level finer than the coarsest of a primitive, as the memory plan weighs it.
internal struct MeshPlanStep
{
    need:  f32
    mesh:  u32     // Index in `MeshStreaming.meshes`.
    level: u32
}

internal impl MeshStreaming
{
    // Level of a delivery of a primitive's whole geometry.
    const Whole = Swag.U32.Max

    // Marks a renderer primitive that does not stream.
    const NotStreamed = Swag.U32.Max

    // Returns whether a traced primitive still waits for its proxy level: the traced scene then
    // batches the proxies that arrived.
    mtd proxiesComing()->bool
    {
        for streamed in .meshes where streamed.proxyBound >= 0
        {
            switch streamed.stage
            {
            case .Header, .Whole:
                return true

            case .Levels, .Resident:
                if not streamed.whole and streamed.resident > streamed.proxy
                {
                    return true
                }

            default:
                break
            }
        }

        return false
    }

    // Urgency of the first data of a primitive: the index of its pack, its coarsest level, or its
    // whole geometry, above every finer level.
    const CoarsePriority = 64_f32

    // Urgency of the levels between the coarsest one of a primitive and its proxy, below the
    // coarsest, in powers of two.
    const ProxyLag = 1_f32

    // Need of a primitive no draw of the last frame showed, and of one paused.
    const UnseenNeed = -32_f32
    const PausedNeed = -64_f32

    // Smallest coverage and error, in screen shares and pixels, that priorities tell apart.
    const MinMeasure = 1.0 / 1048576.0

    // Change of priority, in powers of two, below which a load keeps the one it was given.
    const PriorityStep = 0.25_f32

    func create(cache: maybe *Cook.Cache, onDemand: bool)->*MeshStreaming
    {
        let result = Memory.new!{MeshStreaming}()
        result.source   = Streaming.FileSource.create()
        result.loader   = loaderOf()
        result.cache    = cache
        result.onDemand = onDemand
        return result
    }

    // The loader of the primitives, many of whose ranges are small reads.
    func loaderOf()->Streaming.Loader => Streaming.Loader.create({maxReadsInFlight: 32})

    // The loader goes first: its decodes read the files of `meshes`.
    mtd opDrop()
    {
        .clear()
    }

    // Releases every request and forgets the primitives; the loads stop where they are.
    mtd clear()
    {
        // Replacing the loader waits for the decodes in flight, which read the files of `meshes`,
        // and for the reads of the packs.
        .loader = loaderOf()
        for ref streamed in .meshes where streamed.pack
        {
            Memory.delete(streamed.pack)
        }

        .meshes.clear()
        .owners.clear()
        .ready.clear()
        .byPrimitive.clear()
        .pageDemand.clear()
        .previousPages.clear()
        .bytes           = 0
        .wholeBytes      = 0
        .hasRegions      = false
        .residentRegions = 0
    }

    // Starts loading every streamed primitive, once `meshes` holds them all: the index of its
    // pack when it is cooked, its whole geometry otherwise.
    mtd start(primitiveCount: u64)
    {
        .byPrimitive.resize(primitiveCount)
        for primitive in primitiveCount
        {
            .byPrimitive[primitive] = NotStreamed
        }

        for ref streamed, index in .meshes
        {
            streamed.cook.enabled = .cache != null
            .byPrimitive[streamed.primitive] = cast(u32, index)
            .begin(cast(u32, index))
        }
    }

    // Requests what a primitive reads first.
    mtd begin(index: u32)
    {
        let streamed = ref .meshes[index]
        if streamed.pack
        {
            streamed.stage = .Levels
            .updateLevels(index)
            return
        }

        if not streamed.cook.enabled
        {
            .loadWhole(index, false)
            return
        }

        // Hashes the ranges unless the source index knows them, then finds the key in the tiers.
        streamed.stage     = .Header
        streamed.looking   = true
        streamed.requested = .coarsePriority(streamed)
        .forget(streamed.head)
        streamed.head = (unwrap .cache).requestLookup(ref .loader, ref .source, MeshCook.recipe(ref streamed.file, streamed.cook.paged), streamed.requested)
        .owners.add(streamed.head.id(), index)
    }

    // Takes the lookup of the pack of a primitive: reads the index of the pack found, or cooks
    // the primitive, or reads it whole without cooking when nothing is cooked on demand.
    mtd readLookup(index: u32)
    {
        let streamed = ref .meshes[index]
        streamed.looking = false
        let lookup = catch Cook.Lookup.decode(.loader.data(streamed.head)) orelse Cook.Lookup{}
        streamed.cook.key = lookup.key
        if lookup.isHit()
        {
            streamed.cookPath = lookup.path
            .requestHead(index, Streaming.Pack.Alignment)
            return
        }

        // A primitive just cooked keeps the levels it wrote when its pack cannot be found: it
        // does not cook again for the levels it dropped.
        if streamed.reopen
        {
            .stop(index)
            streamed.reopen   = false
            streamed.packless = true
            streamed.stage    = .Resident
            if streamed.awaitingRegions
            {
                streamed.awaitingRegions = false
                .loadWhole(index, true)
            }

            return
        }

        // A primitive read without cooking is delivered whole, without levels.
        let cooking = .onDemand and not lookup.key.isEmpty()
        streamed.cook.enabled = cooking
        .stop(index)
        .loadWhole(index, cooking)
    }

    // Requests the first `size` bytes of the pack of a primitive; the index of a mesh pack fits
    // in the first chunk boundary.
    mtd requestHead(index: u32, size: u64)
    {
        let streamed = ref .meshes[index]
        .forget(streamed.head)
        streamed.requested = .coarsePriority(streamed)
        streamed.head      = .loader.request({source: ref .source,
                                              resource: streamed.cookPath.toString(),
                                              size: size,
                                              priority: streamed.requested})
        .owners.add(streamed.head.id(), index)
    }

    // Requests the ranges of a primitive, then the decode of its streams from them; the decode
    // cooks its levels when `cooking`.
    mtd loadWhole(index: u32, cooking: bool)
    {
        let streamed = ref .meshes[index]
        streamed.requested = .coarsePriority(streamed)
        var ranges: Array!{Streaming.Request}
        for ref range in streamed.file.ranges
        {
            var decode: maybe func||(*Streaming.DecodeContext) fail
            if range.isEncoded()
            {
                decode = func|range|(context: *Streaming.DecodeContext) fail
                {
                    context.output = try range.decode(context.input)
                }
            }

            ranges.add(.loader.request({source: ref .source,
                                        resource: range.path.toString(),
                                        offset: range.offset,
                                        size: range.size,
                                        priority: streamed.requested,
                                        key: range.key(),
                                        decode: decode}))
        }

        let file = ref streamed.file
        var build: func||(*Streaming.DecodeContext) fail
        if cooking
        {
            // The cache belongs to the renderer, which waits for every decode.
            let cook     = streamed.cook
            let cache    = unwrap .cache
            let activity = .activity
            build = func|file, cook, cache, activity|(context: *Streaming.DecodeContext) fail
            {
                reportViewActivity(activity, .Meshes)
                reportViewCook(activity, .Meshes, .Started)
                defer #fail reportViewCook(activity, .Meshes, .Failed)
                defer #nofail reportViewCook(activity, .Meshes, .Finished)
                try decodeCookedMesh(context, file, cook, cache)
            }
        }
        else
        {
            build = func|file|(context: *Streaming.DecodeContext) fail
            {
                try decodeGeometry(context, file)
            }
        }

        .forget(streamed.request)
        streamed.request = .loader.request({priority: streamed.requested, after: ranges.toSlice(), decode: build})
        streamed.stage   = .Whole
        .owners.add(streamed.request.id(), index)

        // The decode holds its ranges until it has read them.
        for request in ranges
        {
            .loader.release(request)
        }
    }

    // Releases a request a primitive holds, and forgets its owner.
    mtd forget(request: Streaming.Request)
    {
        if request.isValid()
        {
            .owners.remove(request.id())
            .loader.release(request)
        }
    }

    // Releases every load of a primitive that is not resident, and its deliveries not written.
    mtd stop(index: u32)
    {
        let streamed = ref .meshes[index]
        .forget(streamed.head)
        .forget(streamed.request)
        streamed.head    = {}
        streamed.request = {}
        for ref level in streamed.levels
        {
            .forget(level.request)
            level.request = {}
            level.ready   = false
        }

        for ref region in streamed.regions
        {
            .loader.release(region.request)
            region.request   = {}
            region.requested = NoLevel
        }

        var kept = 0_u64
        for delivery in .ready where delivery.mesh != index
        {
            .ready[kept] = deref delivery
            kept         += 1
        }

        .ready.resize(kept)
    }

    // Cooks a primitive again from its ranges, when its pack is missing, is not the one it needs,
    // or a level of it could not be read.
    mtd recook(index: u32)
    {
        .stop(index)
        .loadWhole(index, true)
    }

    // Opens the pack whose index a primitive read, then requests the levels the screen needs;
    // reads more of the index when it does not fit, and cooks the primitive again when the pack is
    // not one this primitive and this build would write.
    mtd readHeader(index: u32)
    {
        let streamed = ref .meshes[index]
        let data     = .loader.data(streamed.head)
        let needed   = catch Streaming.Pack.Index.indexSize(data) orelse 0
        if needed > data.count
        {
            .requestHead(index, needed)
            return
        }

        var failure: Swag.Error
        let pack = catch Streaming.Pack.Index.parse(data) into failure orelse Streaming.Pack.Index{}
        .forget(streamed.head)
        streamed.head = {}
        if not failure.isEmpty()
        {
            .recook(index)
            return
        }

        let resource = pack.find(MeshCook.Resource)
        if pack.producer != MeshCook.cooker().producer() or
           pack.key != streamed.cook.key.value64() or
           resource == Streaming.Pack.NoResource or
           pack.resourceKind(resource) != cast(u32, CookedSection.MeshBuffers)
        {
            .recook(index)
            return
        }

        // The parts are the levels, coarsest first, each of the size its descriptor gives.
        let levels = MeshCook.levelsOf(pack.descriptor(resource))
        if levels.count == 0 or pack.partCount(resource) != levels.count
        {
            .recook(index)
            return
        }

        var parsed: Array!{StreamedMeshLevel}
        for part in levels.count
        {
            let level = levels[levels.count - 1 - part]
            let range = pack.part(resource, cast(u32, levels.count - 1 - part))
            if range.size != level.bytes or level.indexCount == 0
            {
                .recook(index)
                return
            }

            parsed.add(StreamedMeshLevel{part: range, error: level.error, indexCount: level.indexCount, bytes: range.size})
        }

        // Resident levels of an earlier pack of another shape are replaced, not kept.
        if parsed.count != streamed.levels.count
        {
            streamed.resident = cast(u32, parsed.count)
        }

        // Until the next plan, the coarsest level and the proxy are asked for, beside those resident.
        streamed.proxy  = proxyLevelOf(parsed.toSlice(), streamed.proxyBound)
        streamed.target = Math.min(streamed.resident, streamed.proxy)
        streamed.reopen = false
        streamed.levels = #move parsed
        streamed.pack   = Memory.new!{Streaming.Pack.Source}()
        streamed.pack.open(pack, streamed.cookPath, ref .source)
        if streamed.cook.paged and streamed.regions.isEmpty()
        {
            streamed.regions      = readMeshRegions(streamed.pack.packIndex(), streamed.levels[0].indexCount)
            streamed.regionGroups = meshRegionGroups(streamed.regions.toSlice())
            if not streamed.regions.isEmpty()
            {
                .hasRegions = true

                // Demand measured before the index arrived named the whole mesh. Wait
                // for this frame's view before requesting any classic detail.
                streamed.scale = 0
            }
        }

        streamed.awaitingRegions = false
        streamed.stage = .Levels
        .updateLevels(index)
    }

    // Handles the failed read of levels of a primitive: its pack is deleted and the primitive
    // cooked again; the levels it holds stay drawn until the new ones arrive.
    mtd levelsFailed(index: u32)
    {
        let streamed = ref .meshes[index]
        .stop(index)
        if let pack = streamed.pack
        {
            Memory.delete(pack)
            streamed.pack = null
        }

        streamed.regionsFailed = true
        (unwrap .cache).remove(MeshCook.cooker(), streamed.cook.key)
        .loadWhole(index, true)
    }

    // Takes a load the loader delivered: an index to read, a level or a whole geometry to write.
    mtd deliver(request: Streaming.Request)
    {
        let owner = .owners.tryFind(request.id())
        if not owner
        {
            return
        }

        let index    = owner.value
        let streamed = ref .meshes[index]
        let ready    = .loader.state(request) == .Ready
        if request == streamed.head
        {
            if streamed.looking
            {
                if ready
                {
                    .readLookup(index)
                }
                else
                {
                    // A lookup that failed has no key to publish under.
                    streamed.looking      = false
                    streamed.cook.enabled = false
                    .stop(index)
                    .loadWhole(index, false)
                }

                return
            }

            if ready
            {
                .readHeader(index)
            }
            else
            {
                .recook(index)
            }

            return
        }

        if request == streamed.request
        {
            if ready
            {
                .ready.add(MeshDelivery{index, Whole})
            }
            else
            {
                .stop(index)
                streamed.stage = .Failed
            }

            return
        }

        for ref level, number in streamed.levels where level.request == request
        {
            if not ready
            {
                .levelsFailed(index)
                return
            }

            level.ready = true
            .ready.add(MeshDelivery{index, cast(u32, number)})
            return
        }
    }

    mtd resetDemand()
    {
        for ref streamed in .meshes
        {
            streamed.scale    = 0
            streamed.shadow   = 0
            streamed.coverage = 0
            streamed.seen     = false
            streamed.drawn    = NoLevel
        }

        for load in .pageDemand
        {
            let region = ref .meshes[load.mesh].regions[load.region]
            region.wanted   = NoLevel
            region.priority = 0
        }

        var previous   = #move .previousPages
        .previousPages = #move .pageDemand
        .pageDemand    = #move previous
        .pageDemand.clear()
    }

    // Returns how much the screen needs a primitive: the log2 of the share of the screen its
    // draws covered, and of its caller's priority.
    mtd const need(streamed: *const StreamedMesh)->f32
    {
        if streamed.priority <= 0
        {
            return PausedNeed
        }

        let caller = Math.log2(streamed.priority)
        if not streamed.seen
        {
            return UnseenNeed + caller
        }

        return Math.log2(Math.max(streamed.coverage, MinMeasure)) + caller
    }

    // Urgency of the first data of a primitive.
    mtd const coarsePriority(streamed: *const StreamedMesh)->f32 => CoarsePriority + .need(streamed)

    // Urgency of level `level` of a primitive: its coarsest one comes with the first data; a
    // finer one is needed as much as the error of the level above it covers pixels on screen, or
    // texels of a shadow view, in shares of what each allows.
    mtd const levelPriority(streamed: *const StreamedMesh, level: u32)->f32
    {
        let coarsest = cast(u32, streamed.levels.count - 1)
        if level >= coarsest
        {
            return .coarsePriority(streamed)
        }

        // The levels down to the proxy come right after the coarsest one, whatever the view.
        if level >= streamed.proxy
        {
            return .coarsePriority(streamed) - ProxyLag
        }

        if streamed.priority <= 0
        {
            return PausedNeed
        }

        let caller = Math.log2(streamed.priority)
        if not streamed.seen
        {
            return UnseenNeed + caller
        }

        let error  = streamed.levels[level + 1].error
        let screen = error * streamed.scale / Math.max(.levelError, MinMeasure)
        let shadow = error * streamed.shadow / Math.max(.shadowError, MinMeasure)
        return Math.log2(Math.max(Math.max(screen, shadow), MinMeasure)) + caller
    }

    // Returns the coarsest level of a primitive whose error covers at most `levelError` pixels
    // where the last frame drew it, and at most `shadowError` texels where a shadow view drew
    // it: the finest level it needs.
    mtd const wantedLevel(streamed: *const StreamedMesh)->u32
    {
        var level = cast(u32, streamed.levels.count - 1)
        while level and (streamed.levels[level].error * streamed.scale > .levelError or streamed.levels[level].error * streamed.shadow > .shadowError)
        {
            level -= 1
        }

        return level
    }

    // Plans the finest level each primitive with levels keeps within `budget` bytes of GPU
    // memory (`target`). The bytes no plan takes back come first: the primitives drawn whole and
    // the coarsest level of each, down to its proxy level when the traced scene takes one. Then the finer levels of every primitive, most needed first, a
    // resident level counting as needed twice as much so that levels do not trade places for a
    // small change of the view: each is taken while it fits, and a primitive whose next level
    // does not fit takes no finer one. A primitive the last frame drew takes no level finer than
    // the screen needs or a draw still shows (`needed`); one it did not draw keeps its resident
    // levels as candidates, least needed of all, until their memory goes to others.
    mtd plan(budget: u64)
    {
        var fixed = .wholeBytes
        .steps.clear()
        for ref streamed, index in .meshes where streamed.levels.count
        {
            let coarsest = cast(u32, streamed.levels.count - 1)
            let proxy    = Math.min(streamed.proxy, coarsest)
            for level in proxy to coarsest
            {
                fixed += streamed.levels[level].bytes
            }

            streamed.target = proxy
            switch streamed.stage
            {
            case .Paused, .Failed: streamed.needed = streamed.resident
            default: streamed.needed = streamed.seen ? Math.min(.wantedLevel(streamed), streamed.drawn) : streamed.resident
            }

            // A primitive that can no longer read its levels keeps those it holds.
            if streamed.packless or streamed.stage == .Paused
            {
                streamed.needed = Math.max(streamed.needed, Math.min(streamed.resident, coarsest))
            }

            for step in proxy
            {
                let level = proxy - 1 - step
                if level < streamed.needed
                {
                    break
                }

                let resident = level >= streamed.resident
                let need     = .levelPriority(streamed, level) + (resident ? ResidentBonus : 0)
                .steps.add(MeshPlanStep{need, cast(u32, index), level})
            }
        }

        // Most needed first; among equals, in the order they were listed.
        .keys.clear()
        for step, index in .steps
        {
            .keys.add((cast(u64, ~orderedBits(step.need)) << 32) | index)
        }

        Slice.sort(.keys.toSlice())
        var room = budget > fixed ? budget - fixed : 0
        for key in .keys
        {
            let step     = .steps[key & 0xFFFF_FFFF]
            let streamed = ref .meshes[step.mesh]
            if step.level + 1 != streamed.target
            {
                continue
            }

            let bytes = streamed.levels[step.level].bytes
            if bytes <= room
            {
                streamed.target = step.level
                room -= bytes
            }
        }

        .pageBudget = room
    }

    // Requests the levels the plan gives a primitive and it does not hold, coarsest first, at the
    // priorities of its current need; releases the loads of those finer, delivered or not. A
    // primitive that kept only some of the levels it cooked reads its pack again for the others.
    mtd updateLevels(index: u32)
    {
        let streamed = ref .meshes[index]
        if streamed.stage == .Resident and
           streamed.levels.count and
           streamed.target < streamed.resident and
           not streamed.packless and
           not streamed.pack
        {
            streamed.reopen = true
            .begin(index)
            return
        }

        if streamed.stage != .Levels or streamed.levels.isEmpty()
        {
            return
        }

        for number in streamed.levels.count
        {
            let level    = cast(u32, number)
            let slot     = ref streamed.levels[level]
            let resident = level >= streamed.resident
            if resident
            {
                continue
            }

            if level < streamed.target
            {
                .forget(slot.request)
                slot.request = {}
                slot.ready   = false
                continue
            }

            if slot.ready
            {
                continue
            }

            let priority = .levelPriority(streamed, level)
            if not slot.request.isValid()
            {
                slot.priority = priority
                slot.request  = .loader.request({source: unwrap streamed.pack,
                                                 resource: MeshCook.Resource,
                                                 offset: slot.part.offset,
                                                 size: slot.part.size,
                                                 priority: priority})
                .owners.add(slot.request.id(), index)
            }
            else if Math.abs(priority - slot.priority) > PriorityStep
            {
                slot.priority = priority
                .loader.setPriority(slot.request, priority)
            }
        }
    }

    // Follows the demand the last frame measured: requests the levels each primitive needs, and
    // gives the first loads of the others the priority of their coverage.
    mtd followDemand()
    {
        for ref streamed, index in .meshes
        {
            switch streamed.stage
            {
            case .Levels, .Resident:
                .updateLevels(cast(u32, index))

            case .Header, .Whole:
                let priority = .coarsePriority(streamed)
                let request  = streamed.stage == .Header ? streamed.head : streamed.request
                if request.isValid() and Math.abs(priority - streamed.requested) > PriorityStep
                {
                    streamed.requested = priority
                    .loader.setPriority(request, priority)
                }

            default:
                break
            }
        }
    }

    // Changes the priority of the primitives of mesh `mesh`: zero releases the loads of those
    // not yet resident, a positive one resumes them.
    mtd setPriority(mesh: u32, priority: f32)
    {
        for index in .meshes.count where .meshes[index].mesh == mesh
        {
            let streamed = ref .meshes[index]
            streamed.priority = priority
            switch streamed.stage
            {
            case .Header, .Whole, .Levels:
                if priority <= 0
                {
                    .stop(cast(u32, index))
                    streamed.stage = .Paused
                }

            case .Paused:
                if priority > 0
                {
                    .begin(cast(u32, index))
                }

            default:
                break
            }
        }

        .followDemand()
    }

    mtd stats()->MeshStreamingStats
    {
        var result: #returntype
        for streamed in .meshes
        {
            result.primitives += 1
            result.regions    += cast(u32, streamed.regions.count)
            if streamed.whole or streamed.resident < streamed.levels.count
            {
                result.resident += 1
            }

            if streamed.stage == .Failed
            {
                result.failed += 1
            }

            if streamed.levels.count
            {
                result.cooked         += 1
                result.levels         += cast(u32, streamed.levels.count)
                result.residentLevels += cast(u32, streamed.levels.count) - streamed.resident
                let coarsest = cast(u32, streamed.levels.count - 1)
                for level in Math.min(streamed.proxy, coarsest) until coarsest
                {
                    result.proxyBytes += streamed.levels[level].bytes
                }
            }
        }

        result.residentRegions = .residentRegions
        result.bytes           = .bytes
        result.evicted         = .evicted
        result.released        = .released
        result.loader          = .loader.stats()
        return result
    }
}

// Returns the level of `levels`, finest first, that the traced scene takes for a primitive whose
// level errors may reach `bound` local units: the coarsest whose error is below it, level zero
// when none is. The coarsest level when `bound` is negative: nothing is traced.
internal func proxyLevelOf(levels: [..] const StreamedMeshLevel, bound: f32)->u32
{
    var level = cast(u32, levels.count - 1)
    if bound < 0
    {
        return level
    }

    while level and levels[level].error >= bound
    {
        level -= 1
    }

    return level
}

// Rounds `size` up to a multiple of 16 bytes, where each part of the streamed geometry starts.
internal func aligned(size: u64)->u64 => (size + 15) & ~15_u64

// Appends `view` to `output` as streamed geometry under `head`, whose counts it sets.
internal func encodeGeometry(output: *Array!{u8}, head: StreamedGeometry, view: GeometryView)
{
    var counted = head
    counted.vertexCount = view.vertices.count
    counted.extraCount  = view.extras.count
    counted.indexCount  = view.indices.count
    counted.padding     = 0
    counted.tailPadding = 0

    let base        = output.count
    let vertexBytes = view.vertices.count * #sizeof(Vertex)
    let extraBytes  = view.extras.count * #sizeof(f32)
    let indexBytes  = view.indices.count * #sizeof(u32)
    let vertexStart = aligned(#sizeof(StreamedGeometry))
    let extraStart  = aligned(vertexStart + vertexBytes)
    let indexStart  = aligned(extraStart + extraBytes)
    output.resize(base + indexStart + indexBytes)
    let bytes = output.storage() + base
    Memory.copy(bytes, ref counted, #sizeof(StreamedGeometry))
    Memory.copy(bytes + vertexStart, view.vertices.buffer, vertexBytes)
    Memory.copy(bytes + extraStart, view.extras.buffer, extraBytes)
    Memory.copy(bytes + indexStart, view.indices.buffer, indexBytes)
}

// Builds the vertex streams of a deferred primitive from the decoded bytes of its ranges, the
// dependencies of the decode in the order of the file's ranges.
internal func decodeGeometry(context: *Streaming.DecodeContext, file: *const PrimitiveFile) fail
{
    var ranges: Array!{[..] const u8}
    for index in context.dependencyCount()
    {
        ranges.add(context.dependency(index))
    }

    let primitive = try file.decode(ranges.toSlice())
    let streams   = GeometryStreams.build(ref primitive)
    encodeGeometry(ref context.output, geometryHead(ref primitive, streams), streams.view(primitive.indices.toSlice()))
}

// Returns the streams the decode of a streamed primitive delivered in `data`, and their head.
internal func geometryOf(data: [..] const u8)->{head: StreamedGeometry, view: GeometryView} fail
{
    var result: #returntype
    if data.count < #sizeof(StreamedGeometry)
    {
        fail Errors.InvalidFormatError{"a streamed primitive delivered no geometry"}
    }

    Memory.copy(ref result.head, data.buffer, #sizeof(StreamedGeometry))
    let head = result.head
    if head.vertexCount > data.count / #sizeof(Vertex) or
       head.extraCount > data.count / #sizeof(f32) or
       head.indexCount > data.count / #sizeof(u32)
    {
        fail Errors.InvalidFormatError{"a streamed primitive delivered fewer vertex or index bytes than it declares"}
    }

    let vertexStart = aligned(#sizeof(StreamedGeometry))
    let extraStart  = aligned(vertexStart + head.vertexCount * #sizeof(Vertex))
    let indexStart  = aligned(extraStart + head.extraCount * #sizeof(f32))
    if indexStart + head.indexCount * #sizeof(u32) > data.count
    {
        fail Errors.InvalidFormatError{"a streamed primitive delivered less geometry than it declares"}
    }

    result.view.vertices    = Swag.makeSlice(cast([*] const Vertex, data.buffer + vertexStart), head.vertexCount)
    result.view.extras      = Swag.makeSlice(cast([*] const f32, data.buffer + extraStart), head.extraCount)
    result.view.indices     = Swag.makeSlice(cast([*] const u32, data.buffer + indexStart), head.indexCount)
    result.view.extraSets   = head.extraSets
    result.view.hasColors   = head.hasColors
    result.view.flatNormals = head.flatNormals
    return result
}

impl Renderer
{
    // Returns the counters of the primitives the renderer streams from their files.
    mtd meshStreamingStats()->MeshStreamingStats
    {
        var result: MeshStreamingStats
        if let streaming = .meshStreaming
        {
            result = streaming.stats()
            result.residentBytes = streaming.wholeBytes
        }

        result.residentBytes += .meshLevelBytes
        if .rayScene.uploaded
        {
            let traced = .rayScene.stats()
            result.proxies          = traced.proxies
            result.stagedProxies    = traced.staged
            result.tracedTriangles  = traced.triangles
            result.tracedBytes      = traced.bytes
            result.tracedUpdates    = traced.updates
            result.tracedUpdateTime = traced.updateTime
        }

        result.drawnTriangles  = .drawnTriangles
        result.drawnRegions    = .drawnRegions
        result.shadowTriangles = .shadowTriangles
        result.fading          = .levelFades.fading
        result.memoryBudget    = .meshMemoryBudget
        return result
    }

    // Sets the bytes of streamed geometry the renderer writes to the GPU per frame, at most, which
    // bounds the time a frame spends on them: geometry that does not fit is written over the
    // following frames, in the order it was decoded. The first delivery of a frame is written
    // whatever its size. The default is 64 MiB.
    mtd setMeshUploadBudget(bytes: u64)
    {
        .meshUploadBudget = bytes
    }

    // Changes how urgently the primitives of mesh `mesh` of the uploaded scene stream in, among
    // those the renderer streams: the default is one. Their urgency also follows the share of the
    // screen they cover, measured by each frame.
    //
    // Zero means the mesh is not needed: the loads of its primitives not yet resident are
    // released, and those resident stay. A positive priority resumes them. Does nothing for a
    // mesh the renderer does not stream.
    mtd setMeshPriority(mesh: u32, priority: f32)
    {
        if let streaming = .meshStreaming
        {
            streaming.setPriority(mesh, priority)
        }
    }

    // Sets how many screen pixels the error of a level of detail may cover where a primitive is
    // drawn: each draw of a cooked primitive uses the coarsest level within it among those
    // resident, else its finest resident one, and the levels finer than the screen needs are not
    // read. Zero draws the finest level of every primitive. The default is one pixel.
    mtd setMeshLevelError(pixels: f32)
    {
        .meshLevelError = Math.max(pixels, 0)
        if let streaming = .meshStreaming
        {
            streaming.levelError = .meshLevelError
        }
    }

    // Sets how many texels of a shadow view the error of a level of detail may cover where a
    // primitive casts a shadow: each caster draws the coarsest resident level within it, chosen
    // from the size of the view's texels at the caster, so that its level follows the light and
    // the caster rather than the camera, and does not change as the camera turns. A caster
    // switches levels without a crossfade, and moves away from the light by the error of the
    // level it draws, so that a coarse caster does not shadow the finer surface it stands for.
    // Zero draws the finest resident level. The default is one texel.
    mtd setMeshShadowLevelError(texels: f32)
    {
        .meshShadowError = Math.max(texels, 0)
        if let streaming = .meshStreaming
        {
            streaming.shadowError = .meshShadowError
        }
    }

    // Sets how long a draw crossfades from one level of detail to the next, in `unit`: both
    // levels are drawn, each over its share of the pixels through the same screen dither, the
    // incoming one taking every pixel at the end. Zero switches at once. The default is a
    // quarter of a second.
    mtd setMeshLevelFade(duration: f32, unit: LevelFadeUnit = .Seconds)
    {
        .levelFades.duration = Math.max(duration, 0)
        .levelFades.unit     = unit
        for slot in .views where slot.state
        {
            slot.state.levelFades.duration = .levelFades.duration
            slot.state.levelFades.unit     = unit
        }
    }

    // Sets the hysteresis of the choice of a level of detail: a draw moves to a finer level as
    // soon as its level's error covers more pixels than [[Prism.Renderer.setMeshLevelError]]
    // allows, but to a coarser one only once that level's error covers less than `1 - share` of
    // them, so that a draw near a threshold does not switch back and forth. Clamped to 0 to 0.9;
    // the default is a quarter.
    mtd setMeshLevelHysteresis(share: f32)
    {
        .levelFades.hysteresis = Math.clamp(share, 0, 0.9)
        for slot in .views where slot.state
        {
            slot.state.levelFades.hysteresis = .levelFades.hysteresis
        }
    }

    // Sets the bytes of GPU memory the streamed geometry may hold: the primitives drawn whole
    // and the coarsest level of each primitive with levels whatever the budget, then the finer
    // levels, those the screen needs most first, a resident level counting as needed twice as
    // much. A level finer than the screen needs where the primitive is drawn is released; the
    // levels the budget no longer holds go, the least needed first, and are read again when the
    // screen needs them and the budget has room. A primitive no frame draws keeps its levels
    // until their memory goes to others. Images have a budget of their own
    // ([[Prism.Renderer.setImageMemoryBudget]]). The default is 512 MiB.
    mtd setMeshMemoryBudget(bytes: u64)
    {
        .meshMemoryBudget = bytes
    }
}

internal impl Renderer
{
    // Starts streaming the primitives the importer left in their files: called by `upload` once
    // every primitive is listed, so that each streamed one has its index. When the scene is
    // traced, each takes the proxy level whose error stays below `proxyError` world units where
    // the scene places it largest.
    mtd startMeshStreaming(scene: *const Scene, bound: f32)
    {
        // The largest scale each mesh is placed at, one for a mesh no node places.
        func meshScales(scene: *const Scene)->Array!{f32}
        {
            var result: #returntype
            result.resize(scene.meshes.count)
            let transforms = scene.worldTransforms()
            for node, index in scene.nodes where node.mesh < scene.meshes.count
            {
                var scale = largestScale(transforms[index])
                if not node.instances.isEmpty()
                {
                    var largest = 0_f32
                    for instance in node.instances
                    {
                        largest = Math.max(largest, Math.max(Math.abs(instance.scale.x), Math.max(Math.abs(instance.scale.y), Math.abs(instance.scale.z))))
                    }

                    scale *= largest
                }

                result[node.mesh] = Math.max(result[node.mesh], scale)
            }

            for ref scale in result where deref scale <= 0
            {
                deref scale = 1
            }

            return result
        }

        var scales: Array!{f32}
        var index = 0_u32
        for mesh, meshIndex in scene.meshes
        {
            for primitive in mesh.primitives
            {
                if not primitive.deferred.isEmpty()
                {
                    if not .meshStreaming
                    {
                        .meshStreaming = MeshStreaming.create(.cooking.meshes ? .cookCache : null, .cooking.onDemand)
                        .meshStreaming.activity = .activity
                    }

                    if bound >= 0 and scales.isEmpty()
                    {
                        scales = meshScales(scene)
                    }

                    let proxyBound = bound >= 0 ? bound / scales[meshIndex] : -1
                    let paged      = primitive.deferred.indexCount / 3 >= MeshPageCook.MinTriangles and
                                     not mesh.isSkinned() and
                                     not mesh.targetCount() and
                                     not .materials[.primitives[index].material].transparent
                    .meshStreaming.meshes.add(StreamedMesh{primitive: index, mesh: cast(u32, meshIndex),
                                                           file: primitive.deferred, proxyBound: proxyBound,
                                                           cook: {paged: paged}})
                }

                index += 1
            }
        }

        if let streaming = .meshStreaming
        {
            streaming.levelError  = .meshLevelError
            streaming.shadowError = .meshShadowError
            streaming.start(.primitives.count)
        }
    }

    // Measures, for each streamed primitive a draw of the frame shows, the screen pixels one of
    // its local units covers at the nearest point of its box, and the share of the screen its
    // boxes cover: the next frame requests its levels and orders its loads by them.
    mtd measureMeshDemand(world: *const RenderWorld, viewProjection: Matrix4x4, pixels: f32, screenArea: f32)
    {
        let streaming = .meshStreaming
        if not streaming
        {
            return
        }

        .meshPageDraws.clear()
        for item in .drawItems
        {
            let index = item.primitive < streaming.byPrimitive.count ? streaming.byPrimitive[item.primitive] : MeshStreaming.NotStreamed
            if index == MeshStreaming.NotStreamed
            {
                if streaming.hasRegions
                {
                    .addMeshPageDraw(deref item)
                }

                continue
            }

            let view = .screenMeasure(world, item.instance, item.primitive, pixels, screenArea)
            if not view.seen
            {
                if streaming.hasRegions
                {
                    .addMeshPageDraw(deref item)
                }

                continue
            }

            let streamed = ref streaming.meshes[index]
            streamed.coverage = Math.min(streamed.coverage + Math.max(view.coverage, MeshStreaming.MinMeasure), 1)
            streamed.seen     = true
            if not streaming.hasRegions or not .measureMeshRegions(world, deref item, viewProjection, index, view.scale)
            {
                streamed.scale = Math.max(streamed.scale, view.scale)
            }
        }

        if streaming.hasRegions
        {
            var original = #move .drawItems
            .drawItems     = #move .meshPageDraws
            .meshPageDraws = #move original
        }
    }

    // Returns, for primitive `primitive` drawn by instance `instance`, the screen pixels one
    // local unit covers at the nearest point of its box and the share of the screen its box
    // covers, for a view where a unit at a distance of one covers `pixels`; not seen when it has
    // no box.
    mtd const screenMeasure(world: *const RenderWorld, instance, primitive: u32, pixels, screenArea: f32)->{scale: f32, coverage: f32, seen: bool}
    {
        var result: #returntype
        let transform = world.transforms[instance]
        var box       = world.boxes[instance]
        if not world.isDeformed(instance)
        {
            box = world.primitiveBoxes[primitive].transformed(transform)
        }

        if box.isEmpty()
        {
            return result
        }

        let radius   = box.extent.length()
        let distance = (box.center - .lodEye).length()
        let nearest  = Math.max(distance - radius, 0.0001)
        let span     = pixels * radius / Math.max(distance, radius)
        result.scale    = pixels * largestScale(transform) / nearest
        result.coverage = Math.min(Math.ConstF32.Pi * span * span / screenArea, 1)
        result.seen     = true
        return result
    }

    // Returns the entries of `meshLevels` that the camera's draw of primitive `primitive` by
    // instance `instance` shows, `NoLevel` for a primitive without levels: the level its
    // crossfade state holds ([[LevelFades]]), and the one it fades toward. Records the finest one
    // for the plan of the next frame.
    mtd cameraLevels(world: *const RenderWorld, instance, primitive: u32)->LevelChoice
    {
        let gpu = ref .primitives[primitive]
        if not gpu.levelCount
        {
            return {level: NoLevel}
        }

        // Before the first measure, the finest resident level.
        let levels = .meshLevels.toSlice()[gpu.levelFirst until gpu.levelFirst + gpu.levelCount]
        let scale  = .lodPixels > 0 ? .screenMeasure(world, instance, primitive, .lodPixels, 1).scale : Swag.F32.Inf
        var result = .levelFades.advance((cast(u64, instance) << 32) | primitive, levels, gpu.levelResident, scale, .meshLevelError)
        .noteDrawnLevel(primitive, result.next != NoLevel ? Math.min(result.level, result.next) : result.level)
        result.level += gpu.levelFirst
        if result.next != NoLevel
        {
            result.next += gpu.levelFirst
        }

        return result
    }

    // Returns the entry of `meshLevels` a caster of primitive `primitive` by instance `instance`
    // draws in shadow view `view`, `NoLevel` for a primitive without levels, and how far it moves
    // away from the light: its level is chosen from the size of the view's texels at the caster,
    // with the rule of the camera and the error of [[Prism.Renderer.setMeshShadowLevelError]], and
    // switched rather than faded; the caster moves by the error of that level, in world units.
    mtd shadowLevel(world: *const RenderWorld, view: *const ShadowView, instance, primitive: u32)->{level: u32, offset: f32}
    {
        var result: #returntype
        result.level = NoLevel
        let gpu = ref .primitives[primitive]
        if not gpu.levelCount
        {
            return result
        }

        let measure = .shadowMeasure(world, view, instance, primitive)
        let levels  = .meshLevels.toSlice()[gpu.levelFirst until gpu.levelFirst + gpu.levelCount]
        let level   = coarsestWithin(levels, gpu.levelResident, measure.texels, .meshShadowError)
        result.level  = gpu.levelFirst + level
        result.offset = .casterOffsets ? levels[level].error * measure.worldScale : 0

        // The levels shadows ask for stream beside the camera's.
        if let streaming = .meshStreaming
        {
            if primitive < streaming.byPrimitive.count and streaming.byPrimitive[primitive] != MeshStreaming.NotStreamed
            {
                let streamed = ref streaming.meshes[streaming.byPrimitive[primitive]]
                streamed.shadow = Math.max(streamed.shadow, measure.texels)
                streamed.seen   = true
            }
        }

        .noteDrawnLevel(primitive, level)
        return result
    }

    // Returns the texels of shadow view `view` one local unit of primitive `primitive` drawn by
    // instance `instance` covers at the point of its box nearest the light, and the largest
    // scale of the instance's transform. The size of a texel depends on the light and the caster,
    // not on the camera, so the level a caster draws does not change as the camera turns.
    mtd const shadowMeasure(world: *const RenderWorld, view: *const ShadowView, instance, primitive: u32)->{texels: f32, worldScale: f32}
    {
        var result: #returntype
        let transform = world.transforms[instance]
        result.worldScale = largestScale(transform)
        var box = world.boxes[instance]
        if not world.isDeformed(instance)
        {
            box = world.primitiveBoxes[primitive].transformed(transform)
        }

        if box.isEmpty()
        {
            return result
        }

        // With row vectors, clip x, y and w grow along the first, second and fourth columns.
        let m      = view.viewProjection.m
        let alongX = Vector3{m[0, 0], m[1, 0], m[2, 0]}.length()
        let alongY = Vector3{m[0, 1], m[1, 1], m[2, 1]}.length()
        let alongW = Vector3{m[0, 3], m[1, 3], m[2, 3]}
        let center = box.center.x * alongW.x + box.center.y * alongW.y + box.center.z * alongW.z + m[3, 3]
        let w      = Math.max(center - box.extent.length() * alongW.length(), 0.0001)
        result.texels = 0.5 * cast(f32, view.tile.size) * Math.max(alongX, alongY) / w * result.worldScale
        return result
    }

    // Records that a draw or a caster of the frame drew level `level` of primitive `primitive`.
    mtd noteDrawnLevel(primitive, level: u32)
    {
        if let streaming = .meshStreaming
        {
            if primitive < streaming.byPrimitive.count and streaming.byPrimitive[primitive] != MeshStreaming.NotStreamed
            {
                let streamed = ref streaming.meshes[streaming.byPrimitive[primitive]]
                streamed.drawn = Math.min(streamed.drawn, level)
            }
        }
    }

    // Writes level `level` of a cooked primitive from the geometry delivered in `data`, among
    // `count` levels, `error` being its error; the primitive draws it from then on where the
    // screen allows.
    mtd writeLevel(streamed: *StreamedMesh, level: u32, data: [..] const u8, error: f32) fail
    {
        let count    = cast(u32, streamed.levels.count)
        let geometry = try geometryOf(data)
        let gpu      = ref .primitives[streamed.primitive]
        if gpu.levelCount != count
        {
            .releaseLevels(streamed.primitive)
            gpu.levelFirst    = cast(u32, .meshLevels.count)
            gpu.levelCount    = count
            gpu.levelResident = count
            .meshLevels.resize(.meshLevels.count + count)
        }

        let slot = ref .meshLevels[gpu.levelFirst + level]
        .releaseLevel(slot)
        let buffers = try .createGeometry(geometry.view)
        slot.vertices   = buffers.vertices
        slot.extras     = buffers.extras
        slot.indices    = buffers.indices
        slot.indexCount = cast(u32, geometry.view.indices.count)
        slot.error      = error
        slot.bytes      = buffers.bytes
        .meshLevelBytes += buffers.bytes

        // The streams of every level are alike: the first one sets the shader key.
        if not gpu.indexCount
        {
            .setStreams(gpu, geometry.view)
            gpu.center = geometry.head.center
        }

        // The proxy enters the traced scene at its next update.
        if level == streamed.proxy and streamed.proxyBound >= 0 and .rayScene.uploaded
        {
            .rayScene.stage(streamed.primitive, geometry.view, error)
        }

        if level < gpu.levelResident
        {
            gpu.levelResident = level
            gpu.indexCount    = slot.indexCount
            if .imageStreaming and streamed.primitive < .imageStreaming.texelScales.count
            {
                .imageStreaming.texelScales[streamed.primitive] = geometry.head.texelScales
            }
        }

        streamed.resident = gpu.levelResident
    }

    // Adds the staged proxy levels of the streamed primitives to the traced scene and removes the
    // primitives that left, when their batch is due ([[RayScene.update]]) or no other proxy is on
    // its way, with their bottom levels on a device with ray queries.
    mtd updateTracedScene() fail
    {
        if not .rayScene.uploaded
        {
            return
        }

        let last    = .meshStreaming and not .meshStreaming.proxiesComing()
        let changed = try .rayScene.update(.device, last)
        if not changed or not .rayStructures.isBuilt()
        {
            return
        }

        for primitive in .rayScene.left
        {
            .rayStructures.withdraw(.device, primitive)
        }

        for primitive in .rayScene.entered
        {
            try .rayStructures.enter(.device, ref .rayScene, primitive)
        }
    }

    // Releases the buffers of level entry `slot`.
    mtd releaseLevel(slot: *GpuMeshLevel)
    {
        .device.destroyBuffer(slot.vertices)
        .device.destroyBuffer(slot.extras)
        .device.destroyBuffer(slot.indices)
        .meshLevelBytes -= slot.bytes
        slot.vertices   = {}
        slot.extras     = {}
        slot.indices    = {}
        slot.bytes      = 0
    }

    // Returns the bytes of GPU memory the streamed geometry holds: the levels of detail, and the
    // primitives written whole.
    mtd const meshResidentBytes()->u64
    {
        let whole = .meshStreaming ? .meshStreaming.wholeBytes : 0
        return .meshLevelBytes + whole
    }

    // Drops the resident levels of each primitive finer than the level its plan gives it, its
    // finest ones first: those the screen no longer needs (released), and those whose memory
    // the budget gives to levels more needed (evicted). The coarsest level is never dropped.
    mtd dropMeshLevels(streaming: *MeshStreaming)
    {
        for ref streamed in streaming.meshes where streamed.levels.count and streamed.resident < streamed.target
        {
            let gpu = ref .primitives[streamed.primitive]
            if gpu.levelCount != streamed.levels.count
            {
                continue
            }

            for level in streamed.resident until streamed.target
            {
                .releaseLevel(ref .meshLevels[gpu.levelFirst + level])
                if level < streamed.needed
                {
                    streaming.released += 1
                }
                else
                {
                    streaming.evicted += 1
                }
            }

            gpu.levelResident = streamed.target
            gpu.indexCount    = .meshLevels[gpu.levelFirst + streamed.target].indexCount
            streamed.resident = streamed.target
        }
    }

    // Releases the levels of primitive `primitive`; it draws nothing until a level arrives again,
    // and leaves the traced scene at its next update.
    mtd releaseLevels(primitive: u32)
    {
        if .rayScene.uploaded and primitive < .rayScene.spans.count
        {
            .rayScene.withdraw(primitive)
        }

        let gpu = ref .primitives[primitive]
        for level in gpu.levelCount
        {
            .releaseLevel(ref .meshLevels[gpu.levelFirst + level])
        }

        gpu.levelCount    = 0
        gpu.levelResident = 0
        gpu.indexCount    = 0
    }

    // Writes what a load delivered for a streamed primitive: a level of detail, its whole
    // geometry, or every level it cooked.
    mtd writeDelivery(streaming: *MeshStreaming, delivery: MeshDelivery) fail
    {
        let streamed = ref streaming.meshes[delivery.mesh]
        if delivery.level != MeshStreaming.Whole
        {
            let slot = ref streamed.levels[delivery.level]
            try .writeLevel(streamed, delivery.level, streaming.loader.data(slot.request), slot.error)
            streaming.forget(slot.request)
            slot.request = {}
            slot.ready   = false
            return
        }

        let data = streaming.loader.data(streamed.request)
        if not streamed.cook.enabled
        {
            let geometry = try geometryOf(data)
            .primitives[streamed.primitive].center = geometry.head.center
            if .imageStreaming and streamed.primitive < .imageStreaming.texelScales.count
            {
                .imageStreaming.texelScales[streamed.primitive] = geometry.head.texelScales
            }

            try .writeGeometry(streamed.primitive, geometry.view)
            if streamed.proxyBound >= 0 and .rayScene.uploaded
            {
                .rayScene.stage(streamed.primitive, geometry.view, 0)
            }

            streaming.wholeBytes += geometry.view.vertices.count * #sizeof(Vertex) +
                                    geometry.view.extras.count * #sizeof(f32) +
                                    geometry.view.indices.count * #sizeof(u32)
            streamed.whole = true
            streamed.stage = .Resident
        }
        else
        {
            // A cook delivers every level: they replace the resident ones. The coarsest is written,
            // down to the proxy, then each finer one the screen needs while the memory budget holds
            // it; the pack the cook wrote gives the others when the screen asks for them.
            let cooked = try cookedLevelsOf(data)
            var levels: Array!{StreamedMeshLevel}
            for part in cooked.levels.count
            {
                let level = cooked.levels[cooked.levels.count - 1 - part]
                levels.add(StreamedMeshLevel{error: level.error, indexCount: level.indexCount, bytes: cooked.parts[part].count})
            }

            .releaseLevels(streamed.primitive)
            streamed.proxy           = proxyLevelOf(levels.toSlice(), streamed.proxyBound)
            streamed.levels          = #move levels
            streamed.resident        = cast(u32, streamed.levels.count)
            streamed.awaitingRegions = cooked.published and not streamed.packless
            let wanted = streaming.wantedLevel(streamed)
            for part in cooked.levels.count
            {
                let level = cast(u32, cooked.levels.count - 1 - part)
                let bytes = cooked.parts[part].count
                if level < streamed.proxy and
                   (streamed.awaitingRegions or
                    level < wanted or
                    .meshResidentBytes() + bytes > .meshMemoryBudget)
                {
                    break
                }

                try .writeLevel(streamed, level, cooked.parts[part], streamed.levels[level].error)
            }

            streamed.stage = .Resident
        }

        streaming.forget(streamed.request)
        streamed.request = {}
        if streamed.cook.enabled and streamed.cook.paged and not streamed.packless
        {
            streamed.reopen = true
            streaming.begin(delivery.mesh)
        }
    }

    // Advances the primitives the renderer streams, at the start of a frame: takes what the loads
    // delivered, requests the levels the last frame asked for, and writes the deliveries to the
    // GPU, oldest first, within the upload budget of the frame. A level is written only once the
    // coarser ones are.
    mtd pumpMeshes() fail
    {
        let streaming = .meshStreaming
        if not streaming
        {
            return
        }

        streaming.delivered.clear()
        streaming.loader.pump(ref streaming.delivered)
        for request in streaming.delivered
        {
            streaming.deliver(request)
        }

        // The plan of the memory budget, the loads it asks for, then the levels it no longer
        // gives dropped before anything is written.
        streaming.plan(.meshMemoryBudget)
        streaming.followDemand()
        .dropMeshLevels(streaming)

        var spent = 0_u64
        var kept  = 0_u64
        for position in streaming.ready.count
        {
            let delivery = streaming.ready[position]
            let streamed = ref streaming.meshes[delivery.mesh]
            var request  = streamed.request
            var waits    = false
            if delivery.level != MeshStreaming.Whole
            {
                // A level the plan no longer gives was released with its load.
                request = streamed.levels[delivery.level].request
                if not request.isValid()
                {
                    continue
                }

                waits = delivery.level + 1 != streamed.resident and delivery.level + 1 != streamed.levels.count
            }

            let bytes = streaming.loader.data(request).count
            if waits or (spent and spent + bytes > .meshUploadBudget)
            {
                streaming.ready[kept] = delivery
                kept += 1
                continue
            }

            try .writeDelivery(streaming, delivery)
            spent += bytes
            streaming.bytes += bytes
        }

        streaming.ready.resize(kept)
        if streaming.hasRegions
        {
            try .pumpMeshRegions(streaming, streaming.pageBudget, ref spent)
        }
    }
}
