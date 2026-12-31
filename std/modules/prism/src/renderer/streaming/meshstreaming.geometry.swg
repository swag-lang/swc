#global public

using Core, Core.Math, Swag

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

internal impl GeometryView
{
    mtd const streams()->[3] [..] const u8
    {
        return [Swag.makeSlice(cast([*] const u8, .vertices.buffer), .vertices.count * #sizeof(Vertex)),
                Swag.makeSlice(cast([*] const u8, .extras.buffer), .extras.count * #sizeof(f32)),
                Swag.makeSlice(cast([*] const u8, .indices.buffer), .indices.count * #sizeof(u32))]
    }

    mtd const byteCount()->u64 => .vertices.count * #sizeof(Vertex) + .extras.count * #sizeof(f32) + .indices.count * #sizeof(u32)

    // Bounds of the vertices actually delivered to the GPU.
    mtd const drawBounds()->WorldBox
    {
        var bounds: Bounds
        for vertex in .vertices
        {
            bounds.add(vertex.position)
        }

        return WorldBox.from(bounds)
    }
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
        where result from me or indices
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

// Requests the selected groups' pages, then the decode that joins those pages into a classic level.
internal func requestMeshCut(loader: *Streaming.Loader, pack: *Streaming.Pack.Source,
                             groups: [..] const MeshClusterGroup, clusters: [..] const MeshCluster,
                             threshold, priority: f32, asset: string, prepareBounds = false)->Streaming.Request
    where ends loader
{
    var drawn: Array!{u32}
    ClusterLevel.clustersOf(groups, clusters, threshold, ref drawn)
    var reads: Array!{Streaming.Request}
    reads.reserve(drawn.count)
    for cluster in drawn
    {
        reads.add(requestMeshCluster(loader, pack, ref clusters[cluster], priority, asset))
    }

    let distant = prepareBounds and groups.count and drawn.count and drawn.count == groups[groups.count - 1].childCount and
                  drawn[0] == groups[groups.count - 1].firstChild
    let merge = func|distant|(context: *Streaming.DecodeContext) fail
    {
        var parts: Array!{#type [..] const u8}
        parts.reserve(context.dependencyCount())
        for part in context.dependencyCount()
        {
            parts.add(context.dependency(part))
        }

        try ClusterLevel.merge(ref context.output, parts.toSlice(), distant)
    }

    let result = loader.request({priority: priority, after: reads.toSlice(), decode: merge, profileAsset: asset,
                                 profileType: .Mesh, meshBounds: prepareBounds ? .Geometry : .None})

    // The merge holds the clusters until it has read them.
    for request in reads
    {
        loader.release(request)
    }

    return result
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
// With a local vertex map the indices already address that map. Gather both
// streams directly into the final allocation in first-use order.
internal func encodeGeometry(output: *Array!{u8}, head: StreamedGeometry, view: GeometryView, vertexOf: [..] const u32 = [])
{
    var counted = head
    let stride  = vertexOf.count ? view.extras.count / view.vertices.count : 0
    counted.vertexCount = vertexOf.count ? vertexOf.count : view.vertices.count
    counted.extraCount  = vertexOf.count ? vertexOf.count * stride : view.extras.count
    counted.indexCount  = view.indices.count
    counted.padding     = 0
    counted.tailPadding = 0

    let base        = output.count
    let vertexBytes = counted.vertexCount * #sizeof(Vertex)
    let extraBytes  = counted.extraCount * #sizeof(f32)
    let indexBytes  = view.indices.count * #sizeof(u32)
    let vertexStart = aligned(#sizeof(StreamedGeometry))
    let extraStart  = aligned(vertexStart + vertexBytes)
    let indexStart  = aligned(extraStart + extraBytes)
    let size        = indexStart + indexBytes
    if size >= 65536 and size <= Swag.U32.Max
    {
        // The streams overwrite the entire record except its alignment gaps.
        let start = output.emplaceAddress(cast(u32, size))
        Memory.set(start + vertexStart + vertexBytes, 0, extraStart - vertexStart - vertexBytes)
        Memory.set(start + extraStart + extraBytes, 0, indexStart - extraStart - extraBytes)
    }
    else
    {
        output.resize(base + size)
    }

    let bytes = output.storage() + base
    Memory.copy(bytes, ref counted, #sizeof(StreamedGeometry))
    if vertexOf.count
    {
        let strideBytes = stride * #sizeof(f32)
        for vertex, local in vertexOf
        {
            Memory.copy(bytes + vertexStart + local * #sizeof(Vertex), ref view.vertices[vertex], #sizeof(Vertex))
            if stride
            {
                Memory.copy(bytes + extraStart + local * strideBytes, ref view.extras[vertex * stride], strideBytes)
            }
        }
    }
    else
    {
        Memory.copy(bytes + vertexStart, view.vertices.buffer, vertexBytes)
        Memory.copy(bytes + extraStart, view.extras.buffer, extraBytes)
    }

    Memory.copy(bytes + indexStart, view.indices.buffer, indexBytes)
}

// Builds the vertex streams of a deferred primitive from the decoded bytes of its ranges, the
// dependencies of the decode in the order of the file's ranges.
internal func decodeGeometry(context: *Streaming.DecodeContext, file: *const PrimitiveFile) fail
{
    var ranges: Array!{#type [..] const u8}
    ranges.reserve(context.dependencyCount())
    for index in context.dependencyCount()
    {
        ranges.add(context.dependency(index))
    }

    var head: StreamedGeometry
    var streams: GeometryStreams
    var indices: Array!{u32}
    scope
    {
        var primitive = try file.decodeRanges(ranges.toSlice(), context.cancellationFlag())
        ranges.clear()
        context.releaseSourceRanges()
        if context.isCancelled()
        {
            return
        }

        streams = GeometryStreams.build(ref primitive)
        head    = geometryHead(ref primitive, streams)
        indices = #move primitive.indices
    }

    encodeGeometry(ref context.output, head, streams.view(indices.toSlice()))
}

// Returns the streams the decode of a streamed primitive delivered in `data`, and their head.
internal func geometryOf(data: [..] const u8)->struct {head: StreamedGeometry, view: GeometryView} fail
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

// Prepares one box per delivered vertex stream, in the same order as the cooked levels.
internal func deliveryDrawBounds(bytes: [..] const u8, input: Streaming.MeshBoundsInput)->Array!{WorldBox} fail
{
    var result: #returntype
    if input == .Cooked
    {
        let cooked = try cookedLevelsOf(bytes)
        result.reserve(cooked.parts.count)
        for part in cooked.parts
        {
            result.add((try geometryOf(part)).view.drawBounds())
        }
    }
    else
    {
        result.add((try geometryOf(bytes)).view.drawBounds())
    }

    return result
}
