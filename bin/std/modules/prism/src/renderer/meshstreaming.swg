#global public

using Core, Core.Math

// Counters of the primitives a [[Prism.Renderer]] streams from their files
// ([[Prism.ImportOptions.deferMeshBuffers]]).
struct MeshStreamingStats
{
    public
    {
        primitives: u32                       // Primitives the renderer streams.
        resident:   u32                       // Of them, those whose geometry is on the GPU: they are drawn.
        failed:     u32                       // Those that stopped on an error: they are not drawn.
        bytes:      u64                       // Bytes of vertex streams and indices written for them.
        loader:     Streaming.LoaderStats     // Counters of the loader that reads and decodes them.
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
// its second stream and its indices, each starting on a multiple of 16 bytes.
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

// Where a streamed primitive stands.
internal enum StreamedMeshState
{
    Loading      // Its ranges are read and decoded.
    Ready        // Its streams are decoded, waiting for a frame with room in the upload budget.
    Resident     // Its streams are on the GPU.
    Paused       // Not wanted: its loads are released.
    Failed       // It could not be read or decoded.
}

// One primitive of the scene the renderer streams.
internal struct StreamedMesh
{
    primitive: u32                    // Index in `Renderer.primitives`.
    mesh:      u32                    // Index of its mesh in the scene.
    file:      PrimitiveFile          // Where its geometry is read; its address is captured by the decodes.
    request:   Streaming.Request      // The decoded streams, built from the requests of its ranges.
    priority:  f32 = 1
    state:     StreamedMeshState
}

// Reads the primitives of a scene that the importer left in their files, decodes them into
// vertex streams on loader workers, and holds them until a frame writes them (std.prism.024).
internal struct MeshStreaming
{
    loader:  Streaming.Loader
    source:  Streaming.FileSource
    meshes:  Array!{StreamedMesh}      // Never resized while a load is held: the decodes read their files in place.
    owners:  HashTable!{u64, u32}      // Streamed primitive of each held request, by request id.
    ready:   Array!{u32}               // Streamed primitives decoded and not yet written, oldest first.
    delivered: Array!{Streaming.Request}
    bytes:   u64
}

internal impl MeshStreaming
{
    func create()->*MeshStreaming
    {
        let result = Memory.new!{MeshStreaming}()
        result.source = Streaming.FileSource.create()
        result.loader = loaderOf()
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
        // Replacing the loader waits for the decodes in flight, which read the files of `meshes`.
        .loader = loaderOf()
        .meshes.clear()
        .owners.clear()
        .ready.clear()
        .bytes = 0
    }

    // Starts loading every streamed primitive, once `meshes` holds them all.
    mtd start()
    {
        for index in .meshes.count
        {
            .load(cast(u32, index))
        }
    }

    // Requests the ranges of a streamed primitive, then the decode of its streams from them.
    mtd load(index: u32)
    {
        let streamed = ref .meshes[index]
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
                                        priority: streamed.priority,
                                        key: range.key(),
                                        decode: decode}))
        }

        let file  = ref streamed.file
        let build = func|file|(context: *Streaming.DecodeContext) fail
        {
            try decodeGeometry(context, file)
        }

        streamed.request = .loader.request({priority: streamed.priority, after: ranges.toSlice(), decode: build})
        streamed.state   = .Loading
        .owners.add(streamed.request.id(), index)

        // The decode holds its ranges until it has read them.
        for request in ranges
        {
            .loader.release(request)
        }
    }

    // Releases the load of a streamed primitive.
    mtd stop(streamed: *StreamedMesh)
    {
        .owners.remove(streamed.request.id())
        .loader.release(streamed.request)
        streamed.request = {}
    }

    // Changes the priority of the primitives of mesh `mesh`: zero releases the loads of those
    // not yet resident, a positive one resumes them.
    mtd setPriority(mesh: u32, priority: f32)
    {
        for index in .meshes.count where .meshes[index].mesh == mesh
        {
            let streamed = ref .meshes[index]
            streamed.priority = priority
            switch streamed.state
            {
            case .Loading, .Ready:
                if priority <= 0
                {
                    .stop(streamed)
                    streamed.state = .Paused
                    for position in .ready.count where .ready[position] == index
                    {
                        .ready.removeAtOrdered(position)
                        break
                    }
                }
                else
                {
                    .loader.setPriority(streamed.request, priority)
                }

            case .Paused:
                if priority > 0
                {
                    .load(cast(u32, index))
                }

            default:
                break
            }
        }
    }

    mtd stats()->MeshStreamingStats
    {
        var result: #returntype
        for streamed in .meshes
        {
            result.primitives += 1
            if streamed.state == .Resident
            {
                result.resident += 1
            }

            if streamed.state == .Failed
            {
                result.failed += 1
            }
        }

        result.bytes  = .bytes
        result.loader = .loader.stats()
        return result
    }
}

// Rounds `size` up to a multiple of 16 bytes, where each part of the streamed geometry starts.
private func aligned(size: u64)->u64 => (size + 15) & ~15_u64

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
    var head: StreamedGeometry
    head.vertexCount = streams.vertices.count
    head.extraCount  = streams.extras.count
    head.indexCount  = primitive.indices.count
    head.extraSets   = streams.extraSets
    head.hasColors   = streams.hasColors
    head.flatNormals = streams.flatNormals
    head.center      = primitive.bounds().center()
    head.texelScales = [coordinateScale(primitive, 0), coordinateScale(primitive, 1)]

    let vertexBytes = streams.vertices.count * #sizeof(Vertex)
    let extraBytes  = streams.extras.count * #sizeof(f32)
    let indexBytes  = primitive.indices.count * #sizeof(u32)
    let vertexStart = aligned(#sizeof(StreamedGeometry))
    let extraStart  = aligned(vertexStart + vertexBytes)
    let indexStart  = aligned(extraStart + extraBytes)
    context.output.resize(indexStart + indexBytes)
    let output = context.output.storage()
    Memory.copy(output, ref head, #sizeof(StreamedGeometry))
    Memory.copy(output + vertexStart, streams.vertices.storage(), vertexBytes)
    Memory.copy(output + extraStart, streams.extras.storage(), extraBytes)
    Memory.copy(output + indexStart, primitive.indices.storage(), indexBytes)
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
        if let streaming = .meshStreaming
        {
            return streaming.stats()
        }

        return {}
    }

    // Sets the bytes of streamed geometry the renderer writes to the GPU per frame, at most, which
    // bounds the time a frame spends on them: primitives whose geometry does not fit are written
    // over the following frames, in the order they were decoded. The first primitive of a frame
    // is written whatever its size. The default is 64 MiB.
    mtd setMeshUploadBudget(bytes: u64)
    {
        .meshUploadBudget = bytes
    }

    // Changes how urgently the primitives of mesh `mesh` of the uploaded scene stream in, among
    // those the renderer streams: the default is one.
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
                        .meshStreaming = MeshStreaming.create()
                    }

                    .meshStreaming.meshes.add(StreamedMesh{primitive: index, mesh: cast(u32, meshIndex), file: primitive.deferred})
                }

                index += 1
            }
        }

        if let streaming = .meshStreaming
        {
            streaming.start()
        }
    }

    // Advances the primitives the renderer streams, at the start of a frame: each one whose
    // streams are decoded is written to the GPU, within the upload budget of the frame.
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
            let owner = streaming.owners.tryFind(request.id())
            if not owner
            {
                continue
            }

            let index    = owner.value
            let streamed = ref streaming.meshes[index]
            if streaming.loader.state(request) == .Ready
            {
                streamed.state = .Ready
                streaming.ready.add(index)
            }
            else
            {
                streaming.stop(streamed)
                streamed.state = .Failed
            }
        }

        var spent   = 0_u64
        var written = 0_u64
        for index in streaming.ready
        {
            let streamed = ref streaming.meshes[index]
            let data     = streaming.loader.data(streamed.request)
            if spent and spent + data.count > .meshUploadBudget
            {
                break
            }

            let geometry = try geometryOf(data)
            .primitives[streamed.primitive].center = geometry.head.center
            if .imageStreaming and streamed.primitive < .imageStreaming.texelScales.count
            {
                .imageStreaming.texelScales[streamed.primitive] = geometry.head.texelScales
            }

            try .writeGeometry(streamed.primitive, geometry.view)
            spent += data.count
            written += 1
            streaming.bytes += data.count
            streaming.stop(streamed)
            streamed.state = .Resident
        }

        streaming.ready.removeAtOrdered(0, written)
    }
}
