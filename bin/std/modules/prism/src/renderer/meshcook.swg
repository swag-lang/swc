using Core, Core.Math, Assets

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
// The pack is a result of the cooker `prism-mesh` in the cook cache of the renderer
// ([[Assets.Cook.Cache]], std.assets.001): its key hashes the content of the ranges, how they are
// decoded, and the build. A cook is plain data, captured by the decode that cooks; the cache
// belongs to the renderer, which outlives the decodes.
struct MeshCook
{
    enabled: bool         // Whether the primitive is cooked into a pack.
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
    levels: Array!{Array!{u8}}          // Encoded geometry of each level.
    infos:  Array!{CookedMeshLevel}     // Description of each level.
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

    // Largest error of a collapse, as a share of the radius of the primitive's box.
    const MaxRelativeError = 0.5_f32

    // Returns the cooker of the mesh packs.
    func cooker()->Cook.Cooker => cookerOf("prism-mesh")

    // Returns the recipe of the cook of the primitive stored as `file`: the content of its ranges
    // and how they are decoded, not where they lie.
    func recipe(file: *const PrimitiveFile)->Cook.Recipe
    {
        var result = Cook.Recipe.create(cooker())
        for range in file.ranges
        {
            result.addInput(range.path, range.offset, range.size)
            let numbers: [3] u64 = [range.encoding.byteStride, range.encoding.count, range.encoding.byteLength]
            result.addParameter("encoding", Swag.makeSlice(cast([*] const u8, ref numbers), #sizeof(numbers)))
            result.addParameter("mode", range.encoding.mode.toSlice())
            result.addParameter("filter", range.encoding.filter.toSlice())
        }

        result.addNumber("recipe", file.recipe.identity(0))
        result.addNumber("vertices", file.vertexCount)
        result.addNumber("indices", file.indexCount)
        result.addParameter("bounds", Swag.makeSlice(cast([*] const u8, ref file.bounds), #sizeof(Bounds)))
        let build = buildIdentity()
        result.addParameter("build", build.toSlice())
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

    // Cooks the levels of `primitive`: level zero as imported, then coarser ones while the
    // simplification halves the triangles within the error allowed.
    func cook(primitive: *const Primitive)->CookedMesh
    {
        var result: #returntype
        let streams     = GeometryStreams.build(primitive)
        let head        = geometryHead(primitive, streams)
        let extraStride = streams.vertices.count ? streams.extras.count / streams.vertices.count : 0
        var level0: Array!{u8}
        encodeGeometry(ref level0, head, streams.view(primitive.indices.toSlice()))
        result.levels.add(#move level0)
        let originalCount = primitive.indices.count
        result.infos.add(CookedMeshLevel{result.levels[0].count, cast(u32, originalCount), 0})
        if originalCount / 6 < MinTriangles
        {
            return result
        }

        // Vertices that differ in nothing are one vertex for the simplifier, so that only true
        // seams lock it.
        let welded = weldedIndices(streams, primitive.indices.toSlice(), extraStride)
        var positions: Array!{Vector3}
        positions.resize(streams.vertices.count)
        for vertex, index in streams.vertices
        {
            positions[index] = vertex.position
        }

        let maxError   = primitive.bounds().radius() * MaxRelativeError
        var simplifier = MeshSimplifier.create(positions.toSlice(), welded.toSlice())
        var previous   = originalCount
        while result.levels.count < MaxLevels
        {
            let target = previous / 6 * 3
            if target < MinTriangles * 3
            {
                break
            }

            let reachedTarget = simplifier.reduce(target, maxError)
            let indices       = simplifier.triangles()
            if cast(f32, indices.count) > cast(f32, previous) * LevelShare or indices.count < MinTriangles * 3
            {
                break
            }

            var level: Array!{u8}
            encodeLevel(ref level, head, streams, extraStride, indices)
            result.infos.add(CookedMeshLevel{level.count, cast(u32, indices.count), simplifier.error()})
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

    // Publishes `cooked` as the pack of the cook in `cache`; failures are ignored, as the next run
    // cooks the primitive again.
    mtd const write(cooked: CookedMesh, cache: *Cook.Cache)
    {
        var parts: Array!{[..] const u8}
        for index in cooked.levels.count
        {
            parts.add(cooked.levels[cooked.levels.count - 1 - index].toSlice())
        }

        let descriptor = descriptorOf(cooked)
        var writer     = Streaming.Pack.Writer.create(cooker().producer(), .key.value64())
        writer.add(cast(u32, CookedSection.MeshBuffers), Resource, parts.toSlice(), descriptor.toSlice())
        let bytes = writer.finish()
        cache.publish(cooker(), .key, bytes.toSlice())
    }
}

// Returns the head of the streamed geometry of `primitive`, built as `streams`.
func geometryHead(primitive: *const Primitive, streams: GeometryStreams)->StreamedGeometry
{
    var result: #returntype
    result.vertexCount = streams.vertices.count
    result.extraCount  = streams.extras.count
    result.indexCount  = primitive.indices.count
    result.extraSets   = streams.extraSets
    result.hasColors   = streams.hasColors
    result.flatNormals = streams.flatNormals
    result.center      = primitive.bounds().center()
    result.texelScales = [coordinateScale(primitive, 0), coordinateScale(primitive, 1)]
    return result
}

// Returns `indices` where each vertex is replaced by the first vertex of `streams` equal to it in
// every attribute.
func weldedIndices(streams: GeometryStreams, indices: [..] const u32, extraStride: u64)->Array!{u32}
{
    let count = streams.vertices.count
    var first: HashTable!{u64, u32}
    var remap: Array!{u32}
    first.reserve(count * 2)
    remap.resize(count)
    for vertex in count
    {
        let attributes = Swag.makeSlice(cast([*] const u8, ref streams.vertices[vertex]), #sizeof(Vertex))
        var hash       = Hash.xxHash64(attributes)
        if extraStride
        {
            let extras = Swag.makeSlice(cast([*] const u8, ref streams.extras[vertex * extraStride]), extraStride * #sizeof(f32))
            hash = Hash.xxHash64(extras, hash)
        }

        remap[vertex] = cast(u32, vertex)
        if let found = first.tryFind(hash)
        {
            let other = found.value
            if sameVertex(streams, other, cast(u32, vertex), extraStride)
            {
                remap[vertex] = other
            }

            continue
        }

        first.add(hash, cast(u32, vertex))
    }

    var result: #returntype
    result.resize(indices.count)
    for index, position in indices
    {
        result[position] = remap[index]
    }

    return result
}

// Reports whether vertices `a` and `b` of `streams` hold the same bytes in both streams.
func sameVertex(streams: GeometryStreams, a, b: u32, extraStride: u64)->bool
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
func encodeLevel(output: *Array!{u8}, source: StreamedGeometry, streams: GeometryStreams, extraStride: u64, indices: [..] const u32)
{
    var remap: Array!{u32}
    remap.resize(streams.vertices.count)
    for vertex in remap.count
    {
        remap[vertex] = Swag.U32.Max
    }

    var vertices:     Array!{Vertex}
    var extras:       Array!{f32}
    var levelIndices: Array!{u32}
    levelIndices.resize(indices.count)
    for index, position in indices
    {
        if remap[index] == Swag.U32.Max
        {
            remap[index] = cast(u32, vertices.count)
            vertices.add(streams.vertices[index])
            if extraStride
            {
                extras.add(streams.extras.toSlice()[index * extraStride until (index + 1) * extraStride])
            }
        }

        levelIndices[position] = remap[index]
    }

    var head = source
    head.vertexCount = vertices.count
    head.extraCount  = extras.count
    head.indexCount  = indices.count
    var view: GeometryView
    view.vertices    = vertices.toSlice()
    view.extras      = extras.toSlice()
    view.indices     = levelIndices.toSlice()
    view.extraSets   = streams.extraSets
    view.hasColors   = streams.hasColors
    view.flatNormals = streams.flatNormals
    encodeGeometry(output, head, view)
}

// Decodes a deferred primitive from its ranges, cooks its levels, publishes them as the pack of
// `cook` in `cache` when it has a key, and delivers them all: a cooked descriptor, then each
// level, coarsest first, each starting on a multiple of 16 bytes.
func decodeCookedMesh(context: *Streaming.DecodeContext, file: *const PrimitiveFile, cook: MeshCook, cache: *Cook.Cache) fail
{
    var ranges: Array!{[..] const u8}
    for index in context.dependencyCount()
    {
        ranges.add(context.dependency(index))
    }

    let primitive = try file.decode(ranges.toSlice())
    let cooked    = MeshCook.cook(ref primitive)
    if cook.enabled and not cook.key.isEmpty() and not context.isCancelled()
    {
        cook.write(cooked, cache)
    }

    let descriptor = MeshCook.descriptorOf(cooked)
    context.output.add(descriptor.toSlice())
    for index in cooked.levels.count
    {
        context.output.resize(aligned(context.output.count))
        context.output.add(cooked.levels[cooked.levels.count - 1 - index].toSlice())
    }
}

// Returns the levels a cooking decode delivered in `data`, coarsest first, and their parts.
func cookedLevelsOf(data: [..] const u8)->{levels: [..] const CookedMeshLevel, parts: Array!{[..] const u8}} fail
{
    var head: CookedMeshDescriptor
    if data.count < #sizeof(CookedMeshDescriptor)
    {
        fail Errors.InvalidFormatError{"a cooked primitive delivered no levels"}
    }

    Memory.copy(ref head, data.buffer, #sizeof(CookedMeshDescriptor))
    let size = #sizeof(CookedMeshDescriptor) + cast(u64, head.levels) * #sizeof(CookedMeshLevel)
    if size > data.count
    {
        fail Errors.InvalidFormatError{"a cooked primitive delivered a cut descriptor"}
    }

    let levels = MeshCook.levelsOf(data[0 until size])
    if levels.count == 0
    {
        fail Errors.InvalidFormatError{"a cooked primitive delivered an invalid descriptor"}
    }

    var parts: Array!{[..] const u8}
    var offset = size
    for level in levels
    {
        offset = aligned(offset)
        if offset + level.bytes > data.count
        {
            fail Errors.InvalidFormatError{"a cooked primitive delivered fewer levels than it declares"}
        }

        parts.add(data[offset until offset + level.bytes])
        offset += level.bytes
    }

    var result: #returntype
    result.levels = levels
    result.parts  = #move parts
    return result
}
