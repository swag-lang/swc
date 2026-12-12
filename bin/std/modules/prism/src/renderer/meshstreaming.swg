#global public

using Core, Core.Math, Assets

// Counters of the primitives a [[Prism.Renderer]] streams from their files
// ([[Prism.ImportOptions.deferMeshBuffers]]).
struct MeshStreamingStats
{
    public
    {
        primitives:     u32                       // Primitives the renderer streams.
        resident:       u32                       // Of them, those with geometry on the GPU: they are drawn.
        failed:         u32                       // Those that stopped on an error: they are not drawn.
        cooked:         u32                       // Those streamed by level of detail, from a cooked pack or cooked in this run.
        levels:         u32                       // Levels of detail of the cooked primitives, resident or not.
        residentLevels: u32                       // Of them, those on the GPU.
        bytes:          u64                       // Bytes of vertex streams and indices written for them since the upload.
        residentBytes:  u64                       // Bytes of vertex streams and indices they hold on the GPU now.
        drawnTriangles: u64                       // Triangles the camera's draws of the last frame held, every primitive included.
        loader:         Streaming.LoaderStats     // Counters of the loader that reads and decodes them.
    }
}

// The vertex streams of a primitive, as the renderer writes them: the first stream, the second
// one with further coordinate sets and colors, and the indices.
internal struct GeometryView
{
    vertices:    [..] const Vertex = []
    extras:      [..] const f32    = []
    indices:     [..] const u32    = []
    extraSets:   u32               // Coordinate sets after the first in `extras`.
    hasColors:   bool              // Whether `extras` holds a color per vertex.
    flatNormals: bool              // Whether the primitive has no normals of its own, and is shaded flat.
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
    extraCount:  u64         // Floats of the second stream.
    indexCount:  u64
    extraSets:   u32
    hasColors:   bool
    flatNormals: bool
    center:      Vector3     // Center of the box of the positions.
    texelScales: [2] f32     // Texture units per local unit of the first two coordinate sets, for the image demand.
}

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
    Header     // The index of its cooked pack is read.
    Whole      // Its ranges are read and decoded whole, and cooked when it has a cook.
    Levels     // Its levels of detail are read from its pack, as the frames need them.
    Resident   // Its geometry, or every level it cooked, is on the GPU: nothing more loads.
    Paused     // Not wanted: its loads are released.
    Failed     // It could not be read or decoded.
}

// One level of detail of a streamed primitive.
internal struct StreamedMeshLevel
{
    part:       Streaming.Pack.Range     // Where its part lies in the resource of the pack.
    error:      f32                     // How far its surface may lie from level zero, in local units.
    indexCount: u32
    request:    Streaming.Request       // Its load, while it is requested and not resident.
    priority:   f32                     // Priority its load was last given.
    ready:      bool                    // Whether its load delivered it and it waits for a frame.
}

// One primitive of the scene the renderer streams.
internal struct StreamedMesh
{
    primitive: u32                                // Index in `Renderer.primitives`.
    mesh:      u32                                // Index of its mesh in the scene.
    file:      PrimitiveFile                      // Where its geometry is read; its address is captured by the decodes.
    cook:      MeshCook                           // How it is cooked into a pack of levels of detail.
    cookPath:  String                             // File of its pack, once a lookup found it.
    looking:   bool                               // Whether `head` is the lookup of its pack.
    stage:     StreamedMeshStage
    head:      Streaming.Request                  // The first bytes of its pack, while they are read.
    request:   Streaming.Request                  // Its whole geometry, decoded or cooked.
    pack:      maybe *Streaming.Pack.Source        // The pack its levels are read from.
    levels:    Array!{StreamedMeshLevel}          // Levels of detail, finest first, once known.
    resident:  u32                                // Finest level on the GPU, those coarser all are; `levels.count` for none.
    whole:     bool                               // Whether its whole geometry is on the GPU, without levels.
    priority:  f32 = 1                            // Its caller's priority; zero pauses it.
    requested: f32                                // Priority its whole load or header was last given.
    scale:     f32                                // Screen pixels one local unit covers at the nearest point of its draws in the last frame.
    coverage:  f32                                // Share of the screen the boxes of its draws covered.
    seen:      bool                               // Whether a draw of the last frame showed it.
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
    loader:      Streaming.Loader
    source:      Streaming.FileSource
    cache:       maybe *Cook.Cache             // Where primitives are cooked; null for none. Borrowed from the renderer.
    onDemand:    bool                          // Whether a primitive missing from the cache is cooked, or read whole without cooking.
    meshes:      Array!{StreamedMesh}          // Never resized while a load is held: the decodes read their files in place.
    owners:      HashTable!{u64, u32}          // Streamed primitive of each held request, by request id.
    ready:       Array!{MeshDelivery}          // Deliveries not yet written, oldest first.
    delivered:   Array!{Streaming.Request}
    byPrimitive: Array!{u32}                   // Streamed primitive of each renderer primitive, `NotStreamed` for the others.
    bytes:       u64                           // Bytes of geometry written since the upload.
    wholeBytes:  u64                           // Bytes of the buffers of the primitives written whole, without levels.
    levelError:  f32 = 1                       // Screen pixels a level's error may cover where it is drawn.
}

internal impl MeshStreaming
{
    // Level of a delivery of a primitive's whole geometry.
    const Whole = Swag.U32.Max

    // Marks a renderer primitive that does not stream.
    const NotStreamed = Swag.U32.Max

    // Urgency of the first data of a primitive: the index of its pack, its coarsest level, or its
    // whole geometry, above every finer level.
    const CoarsePriority = 64_f32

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
        .bytes      = 0
        .wholeBytes = 0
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
            streamed.cook = MeshCook{enabled: .cache != null}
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
        streamed.head = (unwrap .cache).requestLookup(ref .loader, ref .source, MeshCook.recipe(ref streamed.file), streamed.requested)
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
            let cook  = streamed.cook
            let cache = unwrap .cache
            build = func|file, cook, cache|(context: *Streaming.DecodeContext) fail
            {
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

        var kept = 0_u64
        for delivery in .ready where delivery.mesh != index
        {
            .ready[kept] = deref delivery
            kept += 1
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
        if pack.producer != MeshCook.cooker().producer() or pack.key != streamed.cook.key.value64() or resource == Streaming.Pack.NoResource or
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

            parsed.add(StreamedMeshLevel{part: range, error: level.error, indexCount: level.indexCount})
        }

        // Resident levels of an earlier pack of another shape are replaced, not kept.
        if parsed.count != streamed.levels.count
        {
            streamed.resident = cast(u32, parsed.count)
        }

        streamed.levels = #move parsed
        streamed.pack   = Memory.new!{Streaming.Pack.Source}()
        streamed.pack.open(pack, streamed.cookPath, ref .source)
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
    // finer one is needed as much as the error of the level above it covers pixels on screen.
    mtd const levelPriority(streamed: *const StreamedMesh, level: u32)->f32
    {
        let coarsest = cast(u32, streamed.levels.count - 1)
        if level >= coarsest
        {
            return .coarsePriority(streamed)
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

        let pixels = streamed.levels[level + 1].error * streamed.scale
        return Math.log2(Math.max(pixels, MinMeasure)) + caller
    }

    // Returns the coarsest level of a primitive whose error covers at most `levelError` pixels
    // where the last frame drew it: the finest level it needs.
    mtd const wantedLevel(streamed: *const StreamedMesh)->u32
    {
        var level = cast(u32, streamed.levels.count - 1)
        while level and streamed.levels[level].error * streamed.scale > .levelError
        {
            level -= 1
        }

        return level
    }

    // Requests the levels a primitive needs and does not hold, coarsest first, at the priorities
    // of its current need; releases those it no longer needs.
    mtd updateLevels(index: u32)
    {
        let streamed = ref .meshes[index]
        if streamed.stage != .Levels or streamed.levels.isEmpty()
        {
            return
        }

        let wanted = .wantedLevel(streamed)
        for number in streamed.levels.count
        {
            let level    = cast(u32, number)
            let slot     = ref streamed.levels[level]
            let resident = level >= streamed.resident
            if resident or slot.ready
            {
                continue
            }

            if level < wanted
            {
                .forget(slot.request)
                slot.request = {}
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
            case .Levels:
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
                result.cooked += 1
                result.levels += cast(u32, streamed.levels.count)
                result.residentLevels += cast(u32, streamed.levels.count) - streamed.resident
            }
        }

        result.bytes  = .bytes
        result.loader = .loader.stats()
        return result
    }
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
    let head        = result.head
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
        result.drawnTriangles = .drawnTriangles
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
}

internal impl Renderer
{
    // Starts streaming the primitives the importer left in their files: called by `upload` once
    // every primitive is listed, so that each streamed one has its index.
    mtd startMeshStreaming(scene: *const Scene)
    {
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
                    }

                    .meshStreaming.meshes.add(StreamedMesh{primitive: index, mesh: cast(u32, meshIndex), file: primitive.deferred})
                }

                index += 1
            }
        }

        if let streaming = .meshStreaming
        {
            streaming.levelError = .meshLevelError
            streaming.start(.primitives.count)
        }
    }

    // Measures, for each streamed primitive a draw of the frame shows, the screen pixels one of
    // its local units covers at the nearest point of its box, and the share of the screen its
    // boxes cover: the next frame requests its levels and orders its loads by them.
    mtd measureMeshDemand(world: *const RenderWorld, pixels: f32, screenArea: f32)
    {
        let streaming = .meshStreaming
        if not streaming
        {
            return
        }

        for ref streamed in streaming.meshes
        {
            streamed.scale    = 0
            streamed.coverage = 0
            streamed.seen     = false
        }

        for item in .drawItems where item.primitive < streaming.byPrimitive.count
        {
            let index = streaming.byPrimitive[item.primitive]
            if index == MeshStreaming.NotStreamed
            {
                continue
            }

            let view = .screenMeasure(world, item.instance, item.primitive, pixels, screenArea)
            if not view.seen
            {
                continue
            }

            let streamed = ref streaming.meshes[index]
            streamed.scale    = Math.max(streamed.scale, view.scale)
            streamed.coverage = Math.min(streamed.coverage + Math.max(view.coverage, MeshStreaming.MinMeasure), 1)
            streamed.seen     = true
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

    // Returns the entry of `meshLevels` that a draw of primitive `primitive` by instance
    // `instance` uses, or `NoLevel` for a primitive without levels: the coarsest resident level
    // whose error covers at most the pixels the settings allow, else the finest resident one.
    mtd const drawLevel(world: *const RenderWorld, instance, primitive: u32)->u32
    {
        let gpu = ref .primitives[primitive]
        if not gpu.levelCount
        {
            return NoLevel
        }

        var level    = gpu.levelResident
        let coarsest = gpu.levelCount - 1
        if level < coarsest and .lodPixels > 0
        {
            let scale = .screenMeasure(world, instance, primitive, .lodPixels, 1).scale
            while level < coarsest and .meshLevels[gpu.levelFirst + level + 1].error * scale <= .meshLevelError
            {
                level += 1
            }
        }

        return gpu.levelFirst + level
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

    // Releases the buffers of level entry `slot`.
    mtd releaseLevel(slot: *GpuMeshLevel)
    {
        .device.destroyBuffer(slot.vertices)
        .device.destroyBuffer(slot.extras)
        .device.destroyBuffer(slot.indices)
        .meshLevelBytes -= slot.bytes
        slot.vertices = {}
        slot.extras   = {}
        slot.indices  = {}
        slot.bytes    = 0
    }

    // Releases the levels of primitive `primitive`; it draws nothing until a level arrives again.
    mtd releaseLevels(primitive: u32)
    {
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
            streaming.wholeBytes += geometry.view.vertices.count * #sizeof(Vertex) +
                                    geometry.view.extras.count * #sizeof(f32) +
                                    geometry.view.indices.count * #sizeof(u32)
            streamed.whole = true
            streamed.stage = .Resident
        }
        else
        {
            // A cook delivers every level: they replace the resident ones.
            let cooked = try cookedLevelsOf(data)
            var levels: Array!{StreamedMeshLevel}
            for part in cooked.levels.count
            {
                let level = cooked.levels[cooked.levels.count - 1 - part]
                levels.add(StreamedMeshLevel{error: level.error, indexCount: level.indexCount})
            }

            .releaseLevels(streamed.primitive)
            streamed.levels   = #move levels
            streamed.resident = cast(u32, streamed.levels.count)
            for part in cooked.levels.count
            {
                let level = cast(u32, cooked.levels.count - 1 - part)
                try .writeLevel(streamed, level, cooked.parts[part], streamed.levels[level].error)
            }

            streamed.stage = .Resident
        }

        streaming.forget(streamed.request)
        streamed.request = {}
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

        streaming.followDemand()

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
                request = streamed.levels[delivery.level].request
                waits   = delivery.level + 1 != streamed.resident and delivery.level + 1 != streamed.levels.count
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
    }
}
