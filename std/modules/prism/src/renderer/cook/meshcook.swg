using Core, Core.Math

// How the geometry of a streamed primitive is cooked once into a pack of levels of detail, so
// that later runs stream it coarsest first (std.prism.024).
//
// The pack holds one resource of the mesh buffers section: its parts are the levels, coarsest
// first, each the vertex streams and indices of one level as the renderer writes them (a
// [[StreamedGeometry]] head, then the streams); its descriptor gives the number of levels and,
// for each, its bytes, its indices and its error ([[CookedMeshDescriptor]]). Level zero is the
// primitive as imported; each coarser level holds about half the triangles of the previous one,
// simplified by [[Prism.MeshSimplifier]] with seams and borders locked.
//
// A paged primitive, dense, static and opaque, cooks a cluster hierarchy instead
// ([[MeshPageCook]]): its pack holds the hierarchy alone, and its levels of detail are fixed cuts
// of it, read from the clusters they draw ([[ClusterLevel]], std.prism.097).
//
// The pack is a result of the cooker `prism-mesh` in the cook cache of the renderer
// ([[Prism.Cook.Cache]], std.assets.001): its key hashes the content of the ranges, how they are
// decoded, and the build. A cook is plain data, captured by the decode that cooks; the cache
// belongs to the renderer, which outlives the decodes.
struct MeshCook
{
    enabled: bool         // Whether the primitive is cooked into a pack.
    paged:   bool         // Whether the pack holds a cluster hierarchy, streamed by cluster, rather than levels.
    rawPages: bool        // Whether its cluster pages are stored ready for upload.
    key:     Cook.Key     // Key of the pack, once the lookup computed it.
}

// Head of the descriptor of a cooked mesh, followed by one [[CookedMeshLevel]] per level,
// coarsest first as the parts.
struct CookedMeshDescriptor
{
    levels:   u32
    reserved: u32
}

// One level of a cooked mesh, as its descriptor lists it.
struct CookedMeshLevel
{
    bytes:      u64     // Bytes of its part.
    indexCount: u32     // Triangle indices it draws.
    error:      f32     // How far its surface may lie from level zero, in the primitive's local units.
}

// The levels of a primitive cooked in memory, finest first.
struct CookedMesh
{
    levels: Array!{Array!{u8}}          // Encoded geometry, or just the coarsest cut of a published hierarchy.
    infos:  Array!{CookedMeshLevel}     // Describes every level. Cuts still in pages carry the size of their pages.
}

private enum CookedMeshDeliveryFlag: u8
{
    Complete
    Paged
    PagedBase
}

impl MeshCook
{
    // Name of the resource of a cooked mesh in its pack.
    const Resource = "mesh"

    // Most levels of a primitive, level zero included.
    const MaxLevels = 8_u32

    // A coarser level is kept only when it holds at most this share of the triangles of the
    // previous one, and when it holds at least `MinTriangles`.
    const LevelShare   = 0.85_f32
    const MinTriangles = 16_u64

    // Whether the first simplification could have enough triangles for a lower level.
    func canSimplify(indexCount: u64)->bool => indexCount / 6 >= MinTriangles

    // Largest error of a collapse, as a share of the radius of the primitive's box.
    const MaxRelativeError = 0.5_f32

    // Vertices of the source whose distance to a level's surface is measured, evenly spread.
    const MeasuredSamples = 512_u64

    // Returns the cooker of the mesh packs.
    func cooker()->Cook.Cooker => cookerOf("prism-mesh")

    // Returns the recipe of the cook of the primitive stored as `file`: the content of its ranges
    // and how they are decoded, not where they lie.
    func recipe(file: *const PrimitiveFile, paged: bool, rawPages = false)->Cook.Recipe
    {
        var result = Cook.Recipe.create(cooker())
        for range in file.ranges
        {
            result.addInput(range.path, range.offset, range.size)
            let numbers: [3] u64 = [range.encoding.byteStride, range.encoding.count, range.encoding.byteLength]
            result.addParameter("encoding", Swag.makeSlice(cast([*] const u8, ref numbers), #sizeof(numbers)))
            result.addParameter("mode", range.encoding.mode.toSlice())
            result.addParameter("filter", range.encoding.filter.toSlice())
            range.encoding.decoder.addTo(ref result, "buffer view decoder")
        }

        // The pack of a paged primitive holds its cluster hierarchy alone (std.prism.097), its
        // clusters as packed pages (std.prism.099). The numbers change with the layout of the
        // hierarchy, so that a pack of an older layout cooks again.
        if paged
        {
            result.addNumber("regions", 7)
            result.addNumber("layout", MeshPageCook.LayoutVersion)
            if rawPages
            {
                result.addNumber("raw mesh pages", 1)
            }
        }

        if file.streamLayout().extraSets >= 2
        {
            result.addNumber("texel density sets", 4)
        }

        result.addNumber("simplifier", MeshSimplifier.CookVersion)
        result.addNumber("recipe", file.decodeIdentity(0))
        file.recipe.dracoDecoder.addTo(ref result, "primitive decoder")
        file.decoder.addTo(ref result)
        result.addNumber("vertices", file.vertexCount)
        result.addNumber("indices", file.indexCount)
        result.addParameter("bounds", Swag.makeSlice(cast([*] const u8, ref file.bounds), #sizeof(Bounds)))
        let build = buildIdentity()
        result.addParameter("build", build.toSlice())
        result.addParameter("geometry code generation", geometryCookCodegen())
        return result
    }

    // Returns the levels a valid descriptor lists, coarsest first; empty when `descriptor` is not
    // one this cook writes.
    func levelsOf(descriptor: [..] const u8)->[..] const CookedMeshLevel
    {
        if descriptor.count < #sizeof(CookedMeshDescriptor)
        {
            return []
        }

        var head: CookedMeshDescriptor
        Memory.copy(ref head, descriptor.buffer, #sizeof(CookedMeshDescriptor))
        let expected = #sizeof(CookedMeshDescriptor) + cast(u64, head.levels) * #sizeof(CookedMeshLevel)
        if head.levels == 0 or
           head.levels > MaxLevels or
           head.reserved != 0 or
           descriptor.count != expected
        {
            return []
        }

        let levels = cast([*] const CookedMeshLevel, descriptor.buffer + #sizeof(CookedMeshDescriptor))
        return Swag.makeSlice(levels, head.levels)
    }

    // Returns the descriptor of `cooked`, its levels coarsest first.
    func descriptorOf(cooked: CookedMesh)->Array!{u8}
    {
        var result: #returntype
        let head = CookedMeshDescriptor{cast(u32, cooked.infos.count), 0}
        result.add(Swag.makeSlice(cast([*] const u8, ref head), #sizeof(CookedMeshDescriptor)))
        for index in cooked.infos.count
        {
            let level = cooked.infos[cooked.infos.count - 1 - index]
            result.add(Swag.makeSlice(cast([*] const u8, ref level), #sizeof(CookedMeshLevel)))
        }

        return result
    }

    // Vertices to reserve memory for, with those that generated tangents can split. Nothing bounds
    // the splits of a glTF primitive below its corners. An external decoder describes
    // geometry with estimates, where the seams of a dense mesh are a small share: half again
    // covers them, and counting every corner would refuse large meshes that fit.
    private func reservedVertices(file: *const PrimitiveFile)->u64
    {
        if not file.generatesTangents()
        {
            return file.vertexCount
        }

        let split = file.decoder.isEmpty() ? file.indexCount : Math.min(file.vertexCount / 2, file.indexCount)
        return Cook.addWorkingBytes(file.vertexCount, split, 1)
    }

    // Source ranges only overlap the decode phase. Account for staging alignment
    // and both the stored and the inflated forms of encoded views.
    internal func decodeBytes(file: *const PrimitiveFile)->u64
    {
        let indices = Math.max(file.indexCount, file.vertexCount)
        let splits  = file.generatesTangents()
        let vertices = reservedVertices(file)
        var codec = file.recipe.dracoDecoder.type != null
        var bytes = 8 * 1024 * 1024_u64
        for range in file.ranges
        {
            if range.size > Swag.U64.Max / 2
            {
                return Swag.U64.Max
            }

            let staged = Streaming.StagingArena.classOf(Math.max(range.size, 1))
            bytes = Cook.addWorkingBytes(bytes, Streaming.StagingArena.capacityOf(staged), 1)
            if range.isEncoded()
            {
                codec = true
                bytes = Cook.addWorkingBytes(bytes, range.encoding.byteLength, 1)
                bytes = Cook.addWorkingBytes(bytes, range.encoding.count, Math.max(range.encoding.byteStride, 1))
            }
        }

        // Allow both decoded attributes and packed vertices during conversion,
        // with up to three further UV sets and a color. A codec keeps the more
        // conservative workspace for temporary data. Tangents weld the corners and link
        // the faces: a scanned cliff of 7.4 million triangles takes 60 bytes per corner
        // with them, vertices included.
        const PackedVertexBytes = #sizeof(Vertex) + 10 * #sizeof(f32)
        let perVertex = codec ? 320 : 2 * PackedVertexBytes
        let perIndex  = codec ? 48 : splits ? 36 : 2 * #sizeof(u32)
        let built     = Cook.addWorkingBytes(Cook.addWorkingBytes(bytes, vertices, perVertex), indices, perIndex)
        if file.decoder.isEmpty()
        {
            return built
        }

        // An external decoder frees its workspace before the tangents and the packing start.
        bytes = Cook.addWorkingBytes(bytes, file.decoder.workingBytes, 1)
        bytes = Cook.addWorkingBytes(Cook.addWorkingBytes(bytes, file.vertexCount, PackedVertexBytes), file.indexCount, #sizeof(u32))
        return Math.max(built, bytes)
    }

    // Decoding and building the hierarchy share one reservation. Its size must
    // cover either phase because the cook releases the source ranges before
    // starting the simplifier.
    internal func workingBytes(file: *const PrimitiveFile, paged: bool)->u64
    {
        let indices  = Math.max(file.indexCount, file.vertexCount)
        let vertices = reservedVertices(file)
        if paged
        {
            // The decoded geometry stays in memory while the hierarchy is built from it.
            const DecodedVertexBytes = #sizeof(Vertex) + 10 * #sizeof(f32)
            let decoded = Cook.addWorkingBytes(Cook.addWorkingBytes(0, vertices, DecodedVertexBytes), indices, 2 * #sizeof(u32))
            return Math.max(decodeBytes(file), Cook.addWorkingBytes(decoded, hierarchyBytes(vertices, indices), 1))
        }

        let bytes = Cook.addWorkingBytes(8 * 1024 * 1024, vertices, 320)
        return Math.max(decodeBytes(file), Cook.addWorkingBytes(bytes, indices, 48))
    }

    // Returns the memory that a cluster hierarchy takes on top of the geometry it is built from,
    // its encoded pages and their pack included.
    //
    // The foliage and the cliffs of a scanned forest peak between 27 and 58 bytes per index with
    // both, vertices included; the ones with the most vertices per triangle need the most.
    internal func hierarchyBytes(vertices, indices: u64)->u64
    {
        let bytes = Cook.addWorkingBytes(8 * 1024 * 1024, vertices, 64)
        return Cook.addWorkingBytes(bytes, indices, 48)
    }

    // Cooks the levels of `primitive`: level zero as imported, then coarser ones while the
    // simplification halves the triangles within the error allowed.
    func cook(primitive: *const Primitive)->CookedMesh => cook(primitive, null)

    internal func cook(primitive: *const Primitive, context: maybe *const Streaming.DecodeContext)->CookedMesh
    {
        let streams = GeometryStreams.build(primitive)
        let head    = geometryHead(primitive, streams)
        let radius  = primitive.bounds().radius()
        return cookLevels(head, streams, primitive.indices.toSlice(), radius, [], context)
    }

    // Cooks `primitive` as [[cook]] does, but releases what its streams already hold first:
    // only its indices are read afterwards, and a dense source need not sit beside its levels.
    internal func cookConsuming(primitive: *Primitive, context: maybe *const Streaming.DecodeContext)->CookedMesh
    {
        let streams = GeometryStreams.build(primitive)
        let head    = geometryHead(primitive, streams)
        let radius  = primitive.bounds().radius()
        releaseAttributes(primitive)
        primitive.positions.free()
        return cookLevels(head, streams, primitive.indices.toSlice(), radius, [], context)
    }

    // Cooks an already prepared set of streams, keeping the positions marked by `locked` fixed.
    func cookLevels(head: StreamedGeometry, streams: GeometryStreams, sourceIndices: [..] const u32, radius: f32, locked: [..] const bool)->CookedMesh
        => cookLevels(head, streams, sourceIndices, radius, locked, null)

    private func cookLevels(head: StreamedGeometry, streams: GeometryStreams, sourceIndices: [..] const u32, radius: f32, locked: [..] const bool, context: maybe *const Streaming.DecodeContext)->CookedMesh
    {
        if context and context.isCancelled()
        {
            return {}
        }

        var result: #returntype
        var level0: Array!{u8}
        encodeGeometry(ref level0, head, streams.view(sourceIndices))
        result.levels.add(#move level0)
        let originalCount = sourceIndices.count
        result.infos.add(CookedMeshLevel{result.levels[0].count, cast(u32, originalCount), 0})
        if not canSimplify(originalCount)
        {
            return result
        }

        var positions: Array!{Vector3}
        positions.resize(streams.vertices.count)
        for vertex, index in streams.vertices
        {
            positions[index] = vertex.position
        }

        let maxError   = radius * MaxRelativeError
        var simplifier = weldedSimplifier(positions.toSlice(), streams.view(sourceIndices), locked)
        var previous   = originalCount
        while result.levels.count < MaxLevels
        {
            if context and context.isCancelled()
            {
                return {}
            }

            let target = previous / 6 * 3
            if target < MinTriangles * 3
            {
                break
            }

            var reachedTarget = simplifier.reduce(target, maxError)
            if not reachedTarget and simplifier.isAggregate()
            {
                // Pieces that are all border, as leaves, only reduce by moving it.
                simplifier.relax()
                reachedTarget = simplifier.reduce(target, maxError)
            }

            let indices       = simplifier.triangles()
            if cast(f32, indices.count) > cast(f32, previous) * LevelShare or indices.count < MinTriangles * 3
            {
                break
            }

            // The quadric error is a mean distance to the planes a vertex absorbed: it can fall short
            // of how far the surface strayed. The level reports the larger of it and how far the
            // vertices of the source lie from its surface, never less than the level before, and is
            // dropped when that goes beyond what a cook may cost.
            let sourcePoints = positions.toSlice()
            let strayed      = sampledDeviation(sourcePoints, sourcePoints, indices, MeasuredSamples)
            let error        = Math.max(Math.max(simplifier.error(), strayed), result.infos[result.infos.count - 1].error)
            if error > maxError
            {
                break
            }

            var level: Array!{u8}
            encodeLevel(ref level, head, streams, indices)
            result.infos.add(CookedMeshLevel{level.count, cast(u32, indices.count), error})
            result.levels.add(#move level)
            previous = indices.count

            // A partial reduction can still produce a useful level. It already exhausted the
            // allowed collapses, so the next level would retry the same unsuccessful pass.
            if not reachedTarget
            {
                break
            }
        }

        return result
    }

    // Publishes the pack of the cook in `cache`: the cluster hierarchy `dag` alone when it has
    // one, whose cuts are the levels of detail ([[ClusterLevel]]), else the levels of `cooked`.
    // Returns whether a pack with a hierarchy is in the cache; failures are ignored, as the next
    // run cooks the primitive again.
    mtd const write(cooked: CookedMesh, dag: CookedClusterDag, cache: *Cook.Cache)->bool
    {
        var writer = .packWriter(cooked, dag)
        let bytes  = writer.finish()
        cache.publish(cooker(), .key, bytes.toSlice())
        return not dag.groups.isEmpty() and File.exists(cache.localPath(cooker(), .key).toString())
    }

    mtd const enqueuePack(cooked: CookedMesh, dag: CookedClusterDag, cache: *Cook.Cache, context: *Streaming.DecodeContext)
        where ends cache
    {
        if context.isCancelled()
        {
            return
        }

        var writer = .packWriter(cooked, dag)
        if not context.isCancelled()
        {
            context.publication = cache.enqueuePublication(cooker(), .key, ref writer, context)
        }
    }

    private mtd const packWriter(cooked: CookedMesh, dag: CookedClusterDag)->Streaming.Pack.Writer
    {
        var writer = Streaming.Pack.Writer.create(cooker().producer(), .key.value64())
        if not dag.groups.isEmpty()
        {
            MeshPageCook.writeDag(ref writer, dag)
        }
        else
        {
            var parts: Array!{#type [..] const u8}
            for index in cooked.levels.count
            {
                parts.add(cooked.levels[cooked.levels.count - 1 - index].toSlice())
            }

            let descriptor = descriptorOf(cooked)
            writer.addBorrowed(cast(u32, CookedSection.MeshBuffers), Resource, parts.toSlice(), descriptor.toSlice())
        }

        return #move writer
    }
}

// Returns the head of the streamed geometry of `primitive`, built as `streams`.
func geometryHead(primitive: *const Primitive, streams: GeometryStreams)->StreamedGeometry
    => geometryHead(streams.view(primitive.indices.toSlice()), primitive.bounds().center(), coordinateScales(primitive))

func geometryHead(geometry: GeometryView, center: Vector3, texelScales: [4] f32)->StreamedGeometry
    => {vertexCount: geometry.vertices.count, extraCount: geometry.extras.count, indexCount: geometry.indices.count,
        extraSets: geometry.extraSets, hasColors: geometry.hasColors, flatNormals: geometry.flatNormals,
        center, texelScales}

// Only vertices sharing a position can match in every attribute. Reuse
// the simplifier's position groups and skip welding on unique geometry.
// For page groups, vertexOf maps the local positions back to the source.
func weldedSimplifier(positions: [..] const Vector3, streams: GeometryView, locked: [..] const bool, vertexOf: [..] const u32 = [])->MeshSimplifier
    where result from positions
{
    var mesh   = MeshSimplifier.withPositions(positions)
    let stride = streams.vertices.count ? streams.extras.count / streams.vertices.count : 0
    var remap:     Array!{u32}
    var alternate: Array!{u32}
    const MaxAlternates = 7_u32
    for first, vertex in mesh.canonical where first != vertex
    {
        let a     = vertexOf.count ? vertexOf[first] : first
        let b     = vertexOf.count ? vertexOf[vertex] : cast(u32, vertex)
        var match = first
        if not sameVertex(streams, a, b, stride)
        {
            if mesh.wedges[first] == vertex
            {
                continue
            }

            // Link distinct attribute sets through their local vertex IDs.
            // Only noncanonical vertices enter the list, so zero is its end.
            if alternate.isEmpty()
            {
                alternate.resize(positions.count)
            }

            match = alternate[first]
            var checked = 0_u32
            while match and checked < MaxAlternates
            {
                let other = vertexOf.count ? vertexOf[match] : match
                if sameVertex(streams, other, b, stride)
                {
                    break
                }

                match   = alternate[match]
                checked += 1
            }

            if not match
            {
                alternate[vertex] = alternate[first]
                alternate[first]  = cast(u32, vertex)
                continue
            }

            // Bound comparisons on vertices with many distinct attributes.
            if checked == MaxAlternates
            {
                remap = attributeRemap(streams, vertexOf, stride)
                break
            }
        }

        if remap.isEmpty()
        {
            remap.resize(positions.count)
        }

        remap[vertex] = match + 1
    }

    if remap.isEmpty()
    {
        mesh.initTriangles(streams.indices, locked)
    }
    else
    {
        var welded: Array!{u32}
        welded.resize(streams.indices.count)
        for index, at in streams.indices
        {
            welded[at] = remap[index] ? remap[index] - 1 : index
        }

        mesh.initTriangles(welded.toSlice(), locked)
    }

    return mesh
}

// A zero entry keeps the source vertex. Other entries point at the first
// byte-identical local vertex, plus one so that vertex zero is representable.
func attributeRemap(streams: GeometryView, vertexOf: [..] const u32, extraStride: u64)->Array!{u32}
{
    let count = vertexOf.count ? vertexOf.count : streams.vertices.count
    var first: HashTable!{u64, u32}
    var remap: Array!{u32}
    first.reserve(count * 2)
    remap.resize(count)
    for vertex in count
    {
        let source     = vertexOf.count ? vertexOf[vertex] : cast(u32, vertex)
        let attributes = Swag.makeSlice(cast([*] const u8, ref streams.vertices[source]), #sizeof(Vertex))
        var hash       = Hash.xxHash64(attributes)
        if extraStride
        {
            let extras = Swag.makeSlice(cast([*] const u8, ref streams.extras[source * extraStride]), extraStride * #sizeof(f32))
            hash = Hash.xxHash64(extras, hash)
        }

        let found = first.findOrAdd(hash)
        if not found.value
        {
            found.value = cast(u32, vertex + 1)
        }
        else
        {
            let firstIndex = found.value - 1
            let previous   = vertexOf.count ? vertexOf[firstIndex] : firstIndex
            if sameVertex(streams, previous, source, extraStride)
            {
                remap[vertex] = found.value
            }
        }
    }

    return remap
}

// Reports whether vertices `a` and `b` of `streams` hold the same bytes in both streams.
func sameVertex(streams: GeometryView, a, b: u32, extraStride: u64)->bool
{
    if Memory.compare(ref streams.vertices[a], ref streams.vertices[b], #sizeof(Vertex)) != 0
    {
        return false
    }

    if not extraStride
    {
        return true
    }

    let bytes = extraStride * #sizeof(f32)
    return Memory.compare(ref streams.extras[a * extraStride], ref streams.extras[b * extraStride], bytes) == 0
}

// Encodes the level drawn by `indices` over `streams`: only the vertices it uses, in the order it
// first uses them.
func encodeLevel(output: *Array!{u8}, source: StreamedGeometry, streams: GeometryStreams, indices: [..] const u32)
{
    var remap, vertexOf, levelIndices: Array!{u32}
    remap.resize(streams.vertices.count)
    levelIndices.resize(indices.count)
    for index, position in indices
    {
        if not remap[index]
        {
            vertexOf.add(index)
            remap[index] = cast(u32, vertexOf.count)
        }

        levelIndices[position] = remap[index] - 1
    }

    encodeGeometry(output, source, streams.view(levelIndices.toSlice()), vertexOf.toSlice())
}

// Decodes a deferred primitive from its ranges, cooks its levels, publishes them as the pack of
// `cook` in `cache` when it has a key, and delivers them all: a cooked descriptor, then each
// level, coarsest first, each starting on a multiple of 16 bytes. A paged primitive cooks its
// cluster hierarchy, whose cuts are its levels, and publishes the hierarchy alone.
// Returns false when abandoned or when a usable source's hierarchy could not be cooked.
func decodeCookedMesh(context: *Streaming.DecodeContext, file: *const PrimitiveFile, cook: MeshCook, cache: *Cook.Cache, encodedDigests = false)->bool fail
    where ends cache
{
    if Swag.jit()
    {
        fail Errors.UnsupportedFormatError{"asynchronous mesh cooking is unavailable during compile-time execution"}
    }

    if context.isCancelled()
    {
        return false
    }

    let cacheable = cook.enabled and not cook.key.isEmpty()
    var ranges:  Array!{#type [..] const u8}
    var digests: Array!{Hash.Md5.Digest}
    for index in context.dependencyCount()
    {
        let bytes   = context.dependency(index)
        let encoded = file.ranges[index].isEncoded()
        if encoded and encodedDigests
        {
            // The range decode preserves the digest of the stored bytes after its decoded data.
            let end = bytes.count - #sizeof(Hash.Md5.Digest)
            var digest: Hash.Md5.Digest
            Memory.copy(digest.buffer, bytes.buffer + end, #sizeof(Hash.Md5.Digest))
            digests.add(digest)
            ranges.add(bytes[0 until end])
        }
        else
        {
            if cacheable and not encoded
            {
                digests.add(Hash.Md5.compute(bytes))
            }

            ranges.add(bytes)
        }
    }

    var primitive = try file.decodeRanges(ranges.toSlice(), context.cancellationFlag())
    let publish = cacheable and
                  digests.count == ranges.count and
                  MeshCook.recipe(file, cook.paged, cook.rawPages).sourceKey(digests.toSlice(), []) == cook.key
    ranges.clear()
    context.releaseSourceRanges()
    if context.isCancelled()
    {
        return false
    }

    context.sourceChanged = cacheable and not publish
    if cook.paged and MeshPageCook.supports(ref primitive)
    {
        return decodePagedMesh(context, ref primitive, cook, cache, publish)
    }

    var cooked = MeshCook.cookConsuming(ref primitive, context)
    if context.isCancelled()
    {
        return false
    }

    // The pack copies the levels first: the delivery then takes each one as it goes.
    if publish
    {
        cook.enqueuePack(cooked, {}, cache, context)
    }

    appendCookedMesh(ref context.output, cooked, false, ref cooked.levels)
    return true
}

private func decodePagedMesh(context: *Streaming.DecodeContext, primitive: *Primitive, cook: MeshCook, cache: *Cook.Cache, publish: bool)->bool
{
    let streams = GeometryStreams.build(primitive)
    let head    = geometryHead(primitive, streams)

    // The partitioner still needs positions and indices. The other attributes
    // are already interleaved into the vertex streams used to write the pages.
    releaseAttributes(primitive)
    let view = streams.view(primitive.indices.toSlice())
    let dag  = MeshPageCook.build(primitive, head, view, context, uploadReady: publish and cook.rawPages)
    primitive.positions.free()
    if context.isCancelled()
    {
        return false
    }

    let baseOnly  = publish and cache.canReopenPublication()
    var cooked: CookedMesh
    var complete  = cookMeshHierarchy(ref cooked, dag, head, view, context, baseOnly: baseOnly)
    var pagedPack = false
    if complete and publish and not context.isCancelled()
    {
        cook.enqueuePack(cooked, dag, cache, context)
        let state = context.publication.state()
        // A failed publication still delivers the coarse cut. The renderer keeps it
        // drawable and can rebuild finer cuts from the source as the view needs them.
        pagedPack = baseOnly and state != .Unqueued
        if baseOnly and not pagedPack and not context.isCancelled()
        {
            complete = cookMeshHierarchy(ref cooked, dag, head, view, context)
        }
    }

    if context.isCancelled()
    {
        return false
    }

    appendCookedMesh(ref context.output, cooked, pagedPack, ref cooked.levels)
    return complete
}

// Releases the attributes of a decoded primitive once its vertex streams interleave them.
private func releaseAttributes(primitive: *Primitive)
{
    primitive.normals.free()
    primitive.tangents.free()
    primitive.texCoordSets.free()
    primitive.colors.free()
}

// Preserve the decoded source as a single lossless level when a cluster
// page cannot be merged. Never publish that result under a hierarchy key.
func cookMeshHierarchy(cooked: *CookedMesh, dag: CookedClusterDag, head: StreamedGeometry, view: GeometryView, context: maybe *const Streaming.DecodeContext = null, baseOnly = false)->bool
    where ends cooked.levels
{
    deref cooked = catch ClusterLevel.cook(dag, context, baseOnly) orelse CookedMesh{}
    if context and context.isCancelled()
    {
        return false
    }

    if not cooked.levels.isEmpty()
    {
        return true
    }

    var source: Array!{u8}
    encodeGeometry(ref source, head, view)
    cooked.infos.add(CookedMeshLevel{source.count, cast(u32, view.indices.count), 0})
    cooked.levels.add(#move source)
    return false
}

// Reserve the complete in-memory delivery before copying the coarsest level.
// Otherwise the largest levels can each force a copy of all previous ones.
// `spent`, the levels of `cooked` when nothing reads them afterwards, are each released once copied.
func appendCookedMesh(output: *Array!{u8}, cooked: CookedMesh, pagedPack: bool, spent: maybe *Array!{Array!{u8}} = null)
{
    let descriptor = MeshCook.descriptorOf(cooked)
    var end        = output.count + descriptor.count
    for index in cooked.levels.count
    {
        end = aligned(end) + cooked.levels[cooked.levels.count - 1 - index].count
    }

    output.reserve(end + 1)
    output.add(descriptor.toSlice())
    for index in cooked.levels.count
    {
        output.resize(aligned(output.count))
        appendCookedBytes(output, cooked.levels[cooked.levels.count - 1 - index].toSlice())
        if spent
        {
            spent[cooked.levels.count - 1 - index].free()
        }
    }

    // The footer describes delivery shape. The loader carries the separate write receipt.
    let baseOnly = cooked.levels.count < cooked.infos.count
    Swag.assert(not baseOnly or (pagedPack and cooked.levels.count == 1))
    let flag = baseOnly ? CookedMeshDeliveryFlag.PagedBase :
               pagedPack ? CookedMeshDeliveryFlag.Paged : CookedMeshDeliveryFlag.Complete
    output.add(cast(u8, flag))
}

// Returns the levels a cooking decode delivered in `data`, coarsest first, and their parts.
func cookedLevelsOf(data: [..] const u8)->struct {levels: [..] const CookedMeshLevel, parts: Array!{#type [..] const u8}, pagedPack: bool} fail
{
    var head: CookedMeshDescriptor
    if data.count <= #sizeof(CookedMeshDescriptor)
    {
        fail Errors.InvalidFormatError{"a cooked primitive delivered no levels"}
    }

    Memory.copy(ref head, data.buffer, #sizeof(CookedMeshDescriptor))
    let size = #sizeof(CookedMeshDescriptor) + cast(u64, head.levels) * #sizeof(CookedMeshLevel)
    let end  = data.count - 1
    if size > end
    {
        fail Errors.InvalidFormatError{"a cooked primitive delivered a cut descriptor"}
    }

    let levels = MeshCook.levelsOf(data[0 until size])
    if levels.count == 0
    {
        fail Errors.InvalidFormatError{"a cooked primitive delivered an invalid descriptor"}
    }

    let flag = data[end]
    if flag > cast(u8, CookedMeshDeliveryFlag.PagedBase)
    {
        fail Errors.InvalidFormatError{"a cooked primitive delivered an invalid descriptor"}
    }

    let partCount = flag == cast(u8, CookedMeshDeliveryFlag.PagedBase) ? 1 : levels.count
    var parts: Array!{#type [..] const u8}
    var offset    = size
    for level in levels[0 until partCount]
    {
        offset = aligned(offset)
        if offset > end or level.bytes > end - offset
        {
            fail Errors.InvalidFormatError{"a cooked primitive delivered fewer levels than it declares"}
        }

        parts.add(data[offset until offset + level.bytes])
        offset += level.bytes
    }

    if offset != end
    {
        fail Errors.InvalidFormatError{"a cooked primitive delivered an invalid descriptor"}
    }

    var result: #returntype
    result.levels    = levels
    result.parts     = #move parts
    result.pagedPack = flag != cast(u8, CookedMeshDeliveryFlag.Complete)
    return result
}

// The finest level often accounts for most of the bytes delivered.
// Copy disjoint ranges of a large level after reserving the entire chain.
internal func appendCookedBytes(output: *Array!{u8}, bytes: [..] const u8)
{
    const Run = 256_u64 * 1024
    if bytes.count < 4 * Run or bytes.count > Swag.U32.Max
    {
        output.add(bytes)
        return
    }

    let target = output.emplaceAddress(cast(u32, bytes.count))
    parallel for |bytes, target| run in (bytes.count + Run - 1) / Run
    {
        let first = run * Run
        Memory.copy(target + first, bytes.buffer + first, Math.min(Run, bytes.count - first))
    }
}
