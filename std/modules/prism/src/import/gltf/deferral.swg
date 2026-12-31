#global namespace Gltf

using Core, Core.Math

// Largest gap between two byte ranges of one deferred primitive that are read as one range:
// reading the gap costs less than one more request.
const RangeMergeGap = 64 * 1024_u64

// How a compressed buffer view is decoded: the decoder the import chose and the parameters of
// the view. A plain view has no decoder.
struct ViewEncoding
{
    decoder:    DecoderSelection     // An `IBufferViewDecoder`; empty for a plain view.
    view:       u64     // Index of the view in the document, for errors.
    byteStride: u64     // Bytes per element of the decoded view.
    count:      u64     // Elements of the decoded view.
    byteLength: u64     // Bytes of the view, kept from the decoded ones.
    mode:       String
    filter:     String
}

impl ViewEncoding
{
    // Returns how buffer view `index`, `view`, is decoded: by the decoder registered for the first
    // compression extension it carries that one reads.
    func of(index: u32, view: *const BufferViewEntry)->ViewEncoding
    {
        var result: #returntype
        result.view       = index
        result.byteLength = view.byteLength
        for name in BufferViewExtensionNames
        {
            let compressed = name == "EXT_meshopt_compression" ? ref view.extensions.EXT_meshopt_compression : ref view.extensions.KHR_meshopt_compression
            if compressed.buffer == Missing
            {
                continue
            }

            let decoder = DecoderRegistry.bufferViewSelection(name)
            if not decoder.type
            {
                continue
            }

            result.decoder    = decoder
            result.byteStride = compressed.byteStride
            result.count      = compressed.count
            result.mode       = compressed.mode
            result.filter     = compressed.filter
            break
        }

        return result
    }

    // Decodes `source`, the stored bytes of the view, and returns the bytes of the view.
    mtd const decode(source: [..] const u8)->Array!{u8} fail
    {
        let decoder = unwrap Swag.makeInterface(null, unwrap .decoder.type, IBufferViewDecoder)
        with var parameters: CompressedView
        {
            parameters.byteStride = me.byteStride
            parameters.count      = me.count
            .mode       = me.mode
            .filter     = me.filter
        }

        var result = catch decoder.decodeView(source, parameters) as e
        {
            fail invalidError("glTF buffer view % cannot be decompressed: % (decoder %, compatibility %)",
                              .view, Errors.message(e), .decoder.implementation(), .decoder.version)
        }

        let size = .byteStride * .count
        if result.count != size or size < .byteLength
        {
            fail invalidError("glTF buffer view % decompresses to % instead of %", .view, Format.byteSize(result.count), Format.byteSize(size))
        }

        result.resize(.byteLength)
        return result
    }
}

// Returns the compressed form of `view` that a registered decoder reads, or null.
func compressedView(view: *const BufferViewEntry)->maybe *const CompressedViewEntry
{
    for name in BufferViewExtensionNames
    {
        let compressed = name == "EXT_meshopt_compression" ? ref view.extensions.EXT_meshopt_compression : ref view.extensions.KHR_meshopt_compression
        if compressed.buffer != Missing and DecoderRegistry.bufferViewSelection(name).type != null
        {
            return compressed
        }
    }

    return null
}

// What the decode of a deferred primitive reads: the primitive entry, the accessors and the
// buffer views it reads, renumbered from zero, and where each view lies in the ranges read.
struct PrimitiveRecipe
{
    primitive:    PrimitiveEntry
    accessors:    Array!{AccessorEntry}
    views:        Array!{BufferViewEntry}
    viewRanges:   Array!{u32}       // Index in `PrimitiveFile.ranges` of the range holding each view.
    viewOffsets:  Array!{u64}       // Offset of each view in the decoded bytes of its range.
    texCoordSets: u32               // Bit `n` set when a material reads coordinate set `n`.
    quantized:    bool              // Whether `KHR_mesh_quantization` widens the accepted encodings.
    tangentSet:   u32 = Missing     // Coordinate set of the tangents generated when the file has none; `Missing` for none.
    dracoDecoder: DecoderSelection      // Decoder of a Draco primitive, chosen at import.
    maxBytes:     u64               // Bytes the decoded arrays may take, the import's input limit.
    user:         String            // Names the primitive in errors.
}

impl PrimitiveRecipe
{
    // Builds the primitive from `ranges`, the decoded bytes of the ranges of its file, as the
    // importer builds a primitive it reads.
    mtd const decode(ranges: [..] const ([..] const u8))->Primitive fail
    {
        // The import counted the vertices and the indices against its own limits.
        var parser: Parser
        parser.options.maxVertices   = Swag.U64.Max
        parser.options.maxIndices    = Swag.U64.Max
        parser.document.accessors    = .accessors
        parser.document.bufferViews  = .views
        parser.options.maxInputBytes = .maxBytes
        parser.quantized             = .quantized
        parser.dracoDecoder          = .dracoDecoder
        parser.accessorStorage.resize(.accessors.count)
        parser.accessorRead.resize(.accessors.count)
        for range in ranges
        {
            parser.loadedBytes += range.count
        }

        for view, index in .views
        {
            let range  = .viewRanges[index]
            let offset = .viewOffsets[index]
            if range >= ranges.count or
               offset > ranges[range].count or
               view.byteLength > ranges[range].count - offset
            {
                fail invalidError("glTF % reads past the bytes read for it", .user)
            }

            parser.views.add(ranges[range][offset until offset + view.byteLength])
            parser.viewLoaded.add(true)
        }

        var result: #returntype
        try parser.importGeometry(.primitive, .user, .texCoordSets, ref result)
        if .tangentSet != Missing and result.tangents.count != result.positions.count
        {
            result.tangents.clear()

            // Streaming decodes primitives side by side in background tasks: each keeps to its thread.
            discard result.makeTangents(.tangentSet, 1)
        }

        return result
    }

    // Returns a hash of what the recipe builds from its ranges, from `seed`: two recipes of equal
    // identity read equal ranges into the same primitive.
    mtd const identity(seed: u64)->u64
    {
        var numbers: Array!{u64}
        numbers.add(cast(u64, .primitive.indices))
        numbers.add(cast(u64, .primitive.mode))
        numbers.add(cast(u64, .texCoordSets))
        numbers.add(.quantized ? 1_u64 : 0)
        numbers.add(cast(u64, .tangentSet))
        numbers.add(.dracoDecoder.type ? 1_u64 : 0)
        for accessor in .accessors
        {
            numbers.add(cast(u64, accessor.bufferView))
            numbers.add(accessor.byteOffset)
            numbers.add(cast(u64, accessor.componentType))
            numbers.add(accessor.normalized ? 1_u64 : 0)
            numbers.add(accessor.count)
            numbers.add(accessor.sparse.count)
        }

        for view in .views
        {
            numbers.add(view.byteOffset)
            numbers.add(view.byteLength)
            numbers.add(view.byteStride)
        }

        for range, index in .viewRanges
        {
            numbers.add(cast(u64, range))
            numbers.add(.viewOffsets[index])
        }

        var result = Hash.xxHash64(Swag.makeSlice(cast([*] const u8, numbers.storage()), numbers.count * #sizeof(u64)), seed)
        result = Hash.xxHash64(Swag.makeSlice(cast([*] const u8, ref .primitive.attributes), #sizeof(Attributes)), result)
        let draco = ref .primitive.extensions.KHR_draco_mesh_compression
        result = Hash.xxHash64(Swag.makeSlice(cast([*] const u8, ref draco.attributes), #sizeof(Attributes)), result)
        for accessor in .accessors
        {
            result = Hash.xxHash64(accessor.kind.toSlice(), result)
        }

        return .dracoDecoder.identity(result)
    }
}

// One byte range a deferred primitive reads, before the ranges of one file are merged, and
// where it lies once they are.
private struct RangePiece
{
    range:  GeometryRange
    merged: u32     // Index in `PrimitiveFile.ranges` of the range that holds the piece.
    offset: u64     // Offset of the piece in that range.
}

// Returns the box that the `min` and `max` of a POSITION accessor give, normalized as its
// components are.
private func positionBounds(accessor: *const AccessorEntry)->Bounds
{
    func bound(value: f32, componentType: u32, normalized: bool)->f32
    {
        if not normalized
        {
            return value
        }

        switch componentType
        {
        case ComponentUnsignedByte:  return value / 255
        case ComponentUnsignedShort: return value / 65535
        case ComponentByte:          return Math.max(value / 127, -1)
        case ComponentShort:         return Math.max(value / 32767, -1)
        default: return value
        }
    }

    let kind       = accessor.componentType
    let normalized = accessor.normalized
    var result: #returntype
    result.add({bound(accessor.min[0], kind, normalized), bound(accessor.min[1], kind, normalized), bound(accessor.min[2], kind, normalized)})
    result.add({bound(accessor.max[0], kind, normalized), bound(accessor.max[1], kind, normalized), bound(accessor.max[2], kind, normalized)})
    return result
}

// Where a deferred primitive reads it: the parts of its geometry and the pieces of files they
// come from, as `Parser.deferPrimitive` collects them.
private struct Deferral
{
    recipe:      PrimitiveRecipe
    pieces:      Array!{RangePiece}    // One piece per recipe view before merging.
    // Position, normal, tangent, color, indices, and one accessor per coordinate set.
    accessorIds: [MaxTexCoordSets + 5] u32    // Document accessor IDs in recipe order.
}

// Marks an accessor or a view that cannot be deferred.
private const Rejected = Swag.U32.Max - 1

impl Parser
{
    // Leaves the geometry of `primitive` in its files when it can be streamed: records in
    // `result.deferred` the ranges it reads and how they become its arrays, counts its vertices
    // and indices against the limits, and returns true. Returns false, changing nothing, for a
    // primitive the importer must read now: deformed, with a sparse accessor, a buffer that is
    // not a file, positions without their box, or a compressed strip or primitive without indices. Anything malformed that
    // the document alone shows is also left to the reading path, which reports it.
    mtd deferPrimitive(primitive: PrimitiveEntry, user: string, texCoordSets: u32, result: *Primitive)->bool fail
        where ends result.deferred.ranges
    {
        // Skinning and morphing take their data at upload.
        if primitive.targets.count
        {
            return false
        }

        for set in MaxInfluenceSets
        {
            let influence = primitive.attributes.influences(set)
            if influence.joints != Missing or influence.weights != Missing
            {
                return false
            }
        }

        let attributes = ref primitive.attributes
        if attributes.position >= .document.accessors.count
        {
            return false
        }

        let positions = ref .document.accessors[attributes.position]
        if positions.min.count != 3 or positions.max.count != 3 or not positions.count
        {
            return false
        }

        // Streaming decodes what reading would: accessors the reading path refuses are left to it.
        let compressed = ref primitive.extensions.KHR_draco_mesh_compression
        let draco      = compressed.bufferView != Missing ? DecoderRegistry.primitiveSelection("KHR_draco_mesh_compression") : DecoderSelection{}
        let isDraco    = draco.type != null
        if not .agreesWithReading(primitive, texCoordSets, isDraco)
        {
            return false
        }

        var deferral: Deferral
        let recipe = ref deferral.recipe
        recipe.primitive.mode = primitive.mode

        // A Draco primitive reads its compressed view; its attributes come from the decoder.
        if isDraco
        {
            // Only the decoded bytes tell how many triangles a compressed strip has, or a
            // compressed primitive without an index accessor.
            if primitive.mode != TrianglesMode or primitive.indices == Missing
            {
                return false
            }

            let view = .deferView(compressed.bufferView, 0, Swag.U64.Max, ref deferral)
            if view == Rejected
            {
                return false
            }

            recipe.dracoDecoder = draco
            recipe.primitive.extensions.KHR_draco_mesh_compression.bufferView = view
            recipe.primitive.extensions.KHR_draco_mesh_compression.attributes = compressed.attributes
        }

        // Every accessor the geometry reads, as `importGeometry` reads them; an attribute the
        // Draco decoder fills reads no view.
        let decoded = ref compressed.attributes
        let target  = ref recipe.primitive.attributes
        target.position  = .deferAccessor(attributes.position, isDraco and decoded.position != Missing, ref deferral)
        target.normal    = .deferAccessor(attributes.normal, isDraco and decoded.normal != Missing, ref deferral)
        target.tangent   = .deferAccessor(attributes.tangent, isDraco and decoded.tangent != Missing, ref deferral)
        target.color0    = .deferAccessor(attributes.color0, isDraco and decoded.color0 != Missing, ref deferral)
        target.texCoord0 = .deferAccessor(attributes.texCoord0, isDraco and decoded.texCoord0 != Missing, ref deferral)
        for set in 1 until MaxTexCoordSets where texCoordSets & (1 << set)
        {
            let accessor = .deferAccessor(attributes.texCoord(set), isDraco and decoded.texCoord(set) != Missing, ref deferral)
            switch set
            {
            case 1:  target.texCoord1 = accessor
            case 2:  target.texCoord2 = accessor
            default: target.texCoord3 = accessor
            }
        }

        recipe.primitive.indices = .deferAccessor(primitive.indices, isDraco, ref deferral)
        let used: [9] u32 = [target.position, target.normal, target.tangent, target.color0, target.texCoord0, target.texCoord1, target.texCoord2, target.texCoord3, recipe.primitive.indices]
        if Slice.contains(used, Rejected)
        {
            return false
        }

        // The limits count the geometry now, as if it were read.
        let vertexCount  = positions.count
        let elementCount = primitive.indices < .document.accessors.count ? .document.accessors[primitive.indices].count : vertexCount
        try .countVertices(vertexCount)
        let indexCount = try .countIndices(primitive.mode, elementCount, user)

        let file = ref result.deferred
        file.bounds      = positionBounds(positions)
        file.vertexCount = vertexCount
        file.indexCount  = indexCount

        mergePieces(ref deferral, ref result.deferred.ranges)
        recipe.texCoordSets    = texCoordSets
        recipe.quantized       = .quantized
        recipe.maxBytes        = .options.maxInputBytes
        recipe.user            = user
        result.deferred.recipe = #move deferral.recipe
        return true
    }

    // Reports whether the types, the counts and the extents of the accessors of `primitive` are
    // those the reading path accepts. Only its values are left to check.
    private mtd const agreesWithReading(primitive: PrimitiveEntry, texCoordSets: u32, isDraco: bool)->bool
    {
        let attributes  = ref primitive.attributes
        let decoded     = ref primitive.extensions.KHR_draco_mesh_compression.attributes
        let vertexCount = .document.accessors[attributes.position].count

        func agrees(parser: *const Parser, index: u32, components: u32, allowed: Encoding, count: u64, fromDraco: bool)->bool
        {
            if index == Missing
            {
                return true
            }

            if index >= parser.document.accessors.count
            {
                return false
            }

            let accessor = ref parser.document.accessors[index]
            let shape    = AccessorData{bytes: "", components: componentCount(accessor.kind), componentType: accessor.componentType, normalized: accessor.normalized}
            let size     = cast(u64, shape.components * componentSize(shape.componentType))
            if not size or accessor.count != count or not shape.isShaped(components, allowed)
            {
                return false
            }

            if fromDraco
            {
                return true
            }

            if accessor.bufferView >= parser.document.bufferViews.count
            {
                return false
            }

            // Each element takes at least one byte, so checking the count first keeps the end in range.
            let view   = ref parser.document.bufferViews[accessor.bufferView]
            let stride = view.byteStride ? view.byteStride : size
            return stride >= size and
                   accessor.byteOffset <= view.byteLength and
                   count <= view.byteLength and
                   (not count or accessor.byteOffset + stride * (count - 1) + size <= view.byteLength)
        }

        if not agrees(me, attributes.position, 3, .attributeEncodings(.Position), vertexCount, isDraco and decoded.position != Missing) or
           not agrees(me, attributes.normal, 3, .attributeEncodings(.Normal), vertexCount, isDraco and decoded.normal != Missing) or
           not agrees(me, attributes.tangent, 4, .attributeEncodings(.Tangent), vertexCount, isDraco and decoded.tangent != Missing)
        {
            return false
        }

        for set in MaxTexCoordSets where set == 0 or (texCoordSets & (1 << set)) != 0
        {
            if not agrees(me, attributes.texCoord(set), 2, .attributeEncodings(.TexCoord), vertexCount, isDraco and decoded.texCoord(set) != Missing)
            {
                return false
            }
        }

        let colors    = .attributeEncodings(.Color)
        let fromDraco = isDraco and decoded.color0 != Missing
        if not agrees(me, attributes.color0, 3, colors, vertexCount, fromDraco) and
           not agrees(me, attributes.color0, 4, colors, vertexCount, fromDraco)
        {
            return false
        }

        // A Draco primitive gives its own indices.
        if isDraco or primitive.indices == Missing
        {
            return true
        }

        if primitive.indices >= .document.accessors.count
        {
            return false
        }

        let count = .document.accessors[primitive.indices].count
        return agrees(me, primitive.indices, 1, .Uint8 | .Uint16 | .Uint32 | .Unorm8 | .Unorm16, count, false)
    }

    // Records accessor `index` in the recipe and returns its index there: `Missing` for none,
    // `Rejected` when it cannot be deferred. `fromDraco` says the Draco decoder fills it.
    mtd deferAccessor(index: u32, fromDraco: bool, deferral: *Deferral)->u32
        where ends deferral.recipe.accessors
    {
        if index == Missing
        {
            return Missing
        }

        if index >= .document.accessors.count
        {
            return Rejected
        }

        let next = cast(u32, deferral.recipe.accessors.count)
        for mapped in next where deferral.accessorIds[mapped] == index
        {
            return mapped
        }

        var accessor = .document.accessors[index]
        let size     = cast(u64, componentCount(accessor.kind) * componentSize(accessor.componentType))
        if not size or accessor.sparse.count
        {
            return Rejected
        }

        if fromDraco
        {
            // Nothing checks the count before the primitive is streamed: the compressed view, the
            // first of the recipe, must justify it.
            if accessor.count > .decodedByteLimit(deferral.recipe.views[0].byteLength) / size
            {
                return Rejected
            }

            accessor.bufferView = Missing
        }
        else
        {
            if accessor.bufferView >= .document.bufferViews.count or not accessor.count
            {
                return Rejected
            }

            // Each element takes at least one byte, so checking the count first keeps the span in range.
            let source = ref .document.bufferViews[accessor.bufferView]
            if accessor.count > source.byteLength
            {
                return Rejected
            }

            // A plain view is reduced to the bytes of this accessor.
            let stride = source.byteStride ? source.byteStride : size
            if accessor.count - 1 > source.byteLength / stride
            {
                return Rejected
            }

            let span   = stride * (accessor.count - 1) + size
            let view   = .deferView(accessor.bufferView, accessor.byteOffset, span, deferral)
            if view == Rejected
            {
                return Rejected
            }

            if not compressedView(source)
            {
                accessor.byteOffset = 0
            }

            accessor.bufferView = view
        }

        deferral.recipe.accessors.add(accessor)
        deferral.accessorIds[next] = index
        return next
    }

    // Records the bytes an accessor reads in buffer view `index`, `span` bytes from `byteOffset`
    // (`Swag.U64.Max` for the whole view), as a view of the recipe, and returns its index there,
    // or `Rejected`. A compressed view is read and decoded whole, once per primitive.
    mtd deferView(index: u32, byteOffset, span: u64, deferral: *Deferral)->u32
    {
        if index >= .document.bufferViews.count
        {
            return Rejected
        }

        let view       = ref .document.bufferViews[index]
        let recipe     = ref deferral.recipe
        let compressed = compressedView(view)
        var range: GeometryRange
        var length     = view.byteLength
        if compressed
        {
            for ref piece, mapped in deferral.pieces where piece.range.isEncoded() and piece.range.encoding.view == index
            {
                return cast(u32, mapped)
            }

            // The view is decompressed when it is streamed: its declared size is checked now.
            if compressed.count and compressed.byteStride > Swag.U64.Max / compressed.count
            {
                return Rejected
            }

            let decoded = compressed.byteStride * compressed.count
            if decoded > .decodedByteLimit(compressed.byteLength) or view.byteLength > decoded
            {
                return Rejected
            }

            range = .fileRange(compressed.buffer, compressed.byteOffset, compressed.byteLength)
            range.encoding = ViewEncoding.of(index, view)
        }
        else
        {
            if span != Swag.U64.Max
            {
                length = span
            }

            if byteOffset > view.byteLength or
               length > view.byteLength - byteOffset or
               view.byteOffset > Swag.U64.Max - byteOffset
            {
                return Rejected
            }

            range = .fileRange(view.buffer, view.byteOffset + byteOffset, length)
        }

        if range.path.isEmpty()
        {
            return Rejected
        }

        recipe.views.add(BufferViewEntry{byteLength: length, byteStride: view.byteStride})
        deferral.pieces.add(RangePiece{range: #move range})
        recipe.viewRanges.add(cast(u32, deferral.pieces.count - 1))
        recipe.viewOffsets.add(0)
        return cast(u32, recipe.views.count - 1)
    }

    // Returns where `length` bytes at `offset` of buffer `index` lie in a file, or a range
    // without a path when the buffer is not in a file the loader reads: a data URI, or the
    // binary chunk of a document given in memory.
    mtd fileRange(index: u32, offset, length: u64)->GeometryRange
    {
        var result: #returntype
        if index >= .document.buffers.count
        {
            return result
        }

        let buffer = ref .document.buffers[index]
        if offset > buffer.byteLength or length > buffer.byteLength - offset
        {
            return result
        }

        if buffer.uri.isEmpty()
        {
            if index == 0 and .binary.offset and .options.documentPath.count
            {
                result.path   = .options.documentPath
                result.offset = .binary.offset + offset
                result.size   = length
            }

            return result
        }

        if Utf8.startsWith(buffer.uri, "data:")
        {
            return result
        }

        // A buffer file shorter than declared is not streamed: the reading path reports it.
        let path = catch .filePath(buffer.uri, Format.toString("buffer %", index)) { return result }
        var held: u64
        if let known = .bufferFileSizes.tryFind(index)
        {
            held = known.value
        }
        else
        {
            let info = catch File.info(path) { return result }
            held = info.size
            .bufferFileSizes[index] = held
        }

        if buffer.byteLength > held
        {
            return result
        }

        result.path   = #move path
        result.offset = offset
        result.size   = length
        return result
    }
}

// Moves the pieces of a deferral into `ranges`, reading nearby plain pieces of one file as one
// range, and points the views of the recipe into them.
private func mergePieces(deferral: *Deferral, ranges: *Array!{GeometryRange})
{
    let pieces = ref deferral.pieces
    var order: Array!{u32}
    for index in pieces.count
    {
        order.add(cast(u32, index))
    }

    order.sort(func|pieces|(a, b: u32)->s32
    {
        let x = ref pieces[a].range
        let y = ref pieces[b].range
        if x.path != y.path
        {
            return Utf8.compare(x.path, y.path)
        }

        return x.offset <=> y.offset
    })

    for index in order
    {
        let piece = ref pieces[index]
        if ranges.count
        {
            let last = ranges.backPtr()
            let end  = last.offset + last.size
            if not last.isEncoded() and
               not piece.range.isEncoded() and
               last.path == piece.range.path and
               piece.range.offset <= end + RangeMergeGap
            {
                piece.merged = cast(u32, ranges.count - 1)
                piece.offset = piece.range.offset - last.offset
                last.size    = Math.max(end, piece.range.offset + piece.range.size) - last.offset
                continue
            }
        }

        piece.merged = cast(u32, ranges.count)
        ranges.add(piece.range)
    }

    let recipe = ref deferral.recipe
    for view in recipe.viewRanges.count
    {
        let piece = ref pieces[recipe.viewRanges[view]]
        recipe.viewRanges[view]  = piece.merged
        recipe.viewOffsets[view] += piece.offset
    }
}
