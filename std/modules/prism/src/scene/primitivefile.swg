#global public

using Core, Core.Math

// One byte range of a file that the geometry of a deferred primitive is read from
// ([[Prism.PrimitiveFile]]).
//
// A range is read as stored, then decoded by [[Prism.GeometryRange.decode]] when
// [[Prism.GeometryRange.isEncoded]] says so, such as a buffer view compressed with meshopt.
// Primitives that read the same data name equal ranges, whose [[Prism.GeometryRange.key]] is
// equal, so that a loader reads and decodes them once.
struct GeometryRange
{
    public
    {
        path:   String     // File holding the range.
        offset: u64        // First byte of the range in the file.
        size:   u64        // Bytes of the range, as stored.
    }

    encoding: Gltf.ViewEncoding
}

impl GeometryRange
{
    // Returns whether the bytes read must go through [[Prism.GeometryRange.decode]] before the
    // primitive reads them.
    mtd const isEncoded()->bool => .encoding.decoder.type != null

    // Decodes the bytes read from an encoded range into the bytes the primitive reads.
    //
    // Safe to call from any thread. Fails when `bytes` are malformed.
    mtd const decode(bytes: [..] const u8)->Array!{u8} fail => try .encoding.decode(bytes)

    // Returns an identity of the data the range delivers, equal for equal ranges, never zero.
    mtd const key()->u64
    {
        var description: Array!{u8}
        description.add(.path.toSlice())
        let numbers: [5] u64 = [.offset, .size, .encoding.byteStride, .encoding.count, .encoding.byteLength]
        description.add(Swag.makeSlice(cast([*] const u8, ref numbers), #sizeof(numbers)))
        description.add(.encoding.mode.toSlice())
        description.add(.encoding.filter.toSlice())
        let result = .encoding.decoder.identity(Hash.xxHash64(description.toSlice()))
        return result ? result : 1
    }
}

// Where the geometry of a primitive the importer left in its files is read, for a renderer that
// streams it ([[Prism.ImportOptions.deferMeshBuffers]]).
//
// The primitive keeps its material and its variants; its vertex arrays stay empty, and `bounds`,
// read from the file, stands for the box of its positions. [[Prism.PrimitiveFile.decode]] builds
// the arrays from the bytes of `ranges`, as the importer would have.
struct PrimitiveFile
{
    public
    {
        bounds:      Bounds     // Box of the positions in the node's local space.
        vertexCount: u64        // Vertices the decoded primitive holds, before any split of generated tangents; an estimate with an external decoder.
        indexCount:  u64        // Triangle indices the decoded primitive holds; an estimate with an external decoder.
        ranges:      Array!{GeometryRange}     // Byte ranges read to build it; empty when the primitive is not deferred.
    }

    recipe:     Gltf.PrimitiveRecipe
    decoder:    PrimitiveDecoder     // Empty for the geometry of glTF and HLOD files.
    hlod:       bool
    terrain:    bool     // A terrain page owns its detail level and may be compressed.
    hlodFlags:  u32      // Streams present, also with an external decoder.
    hlodSets:   u32      // Coordinate sets, also with an external decoder.
    hlodDigest: u64
}

impl PrimitiveFile
{
    // Writes the static triangle streams of `primitive` to a new file and returns
    // the descriptor for streaming them. The material and its variants stay with
    // the caller. If the geometry has no tangents, use [[Prism.Scene.generateTangents]]
    // after assigning materials to request them at decode time.
    //
    // The caller keeps `path` available until the last reader closes, then removes
    // it. Fails for incomplete streams, skinning, morphs, invalid indices or an
    // existing destination. The file is temporary storage for this build.
    func saveStatic(path: string, primitive: *const Primitive)->PrimitiveFile fail
    {
        let count = primitive.positions.count
        if not count or count > Swag.U32.Max or not primitive.indices.count or
           primitive.indices.count % 3 or primitive.texCoordSets.count > 29 or
           primitive.targets.count or primitive.influences.count or not primitive.deferred.isEmpty() or
           (primitive.normals.count and primitive.normals.count != count) or
           (primitive.tangents.count and primitive.tangents.count != count) or
           (primitive.colors.count and primitive.colors.count != count)
        {
            fail Errors.BadParameterError{"invalid static triangle streams"}
        }

        for ref set in primitive.texCoordSets where set.count and set.count != count
        {
            fail Errors.BadParameterError{"invalid static texture coordinates"}
        }

        for index in primitive.indices where index >= count
        {
            fail Errors.BadParameterError{"static triangle index exceeds its vertex range"}
        }

        var bytes: Array!{u8}
        let part = try appendHlodPart(primitive, 0, ref bytes)
        var result = PrimitiveFile{bounds: part.bounds, vertexCount: count, indexCount: part.indices,
                                   hlod: true, hlodFlags: part.flags, hlodSets: part.sets, hlodDigest: part.digest}
        result.ranges.add({path: String.from(path), size: bytes.count})
        try File.writeAllBytesAtomic(path, bytes.toSlice(), replace: false)
        return #move result
    }

    // Describes geometry that `decoder` builds from `ranges`, which stay in their source files.
    //
    // `layout` states exactly the streams the decoder delivers. `bounds` holds every position and
    // may be larger. The counts size the memory of the cook and choose how the geometry is
    // cooked, so estimates are enough when the exact ones would need the whole source.
    // Fails for empty ranges, counts or bounds, and for more texture coordinate sets
    // than [[Prism.PrimitiveDecoder.MaxTexCoordSets]].
    func external(decoder: PrimitiveDecoder, ranges: #move Array!{GeometryRange}, layout: PrimitiveLayout, bounds: Bounds, vertexCount, indexCount: u64)->PrimitiveFile fail
    {
        if decoder.isEmpty() or
           ranges.isEmpty() or
           bounds.isEmpty() or
           not bounds.min.isFinite() or
           not bounds.max.isFinite() or
           not vertexCount or
           not indexCount or
           layout.texCoordSets > PrimitiveDecoder.MaxTexCoordSets
        {
            fail Errors.BadParameterError{"invalid external primitive description"}
        }

        for range in ranges where not range.size
        {
            fail Errors.BadParameterError{"empty external primitive range"}
        }

        var flags = 0_u32
        flags |= layout.hasNormals ? 1 : 0
        flags |= layout.hasTangents ? 2 : 0
        flags |= layout.hasColors ? 4 : 0
        flags |= ((1_u32 << layout.texCoordSets) - 1) << 3
        return {bounds: bounds, vertexCount: vertexCount, indexCount: indexCount, ranges: #move ranges,
                decoder: decoder, hlodFlags: flags, hlodSets: layout.texCoordSets}
    }

    // Returns whether the deferred primitive stores texture coordinate set
    // `set`, without reading its geometry. An empty descriptor has no sets.
    mtd const hasTexCoords(set: u32)->bool
    {
        if .isEmpty()
        {
            return false
        }

        if .flagsStreams()
        {
            return set < .hlodSets and (.hlodFlags & (8_u32 << set)) != 0
        }

        return set < 4 and .recipe.primitive.attributes.texCoord(set) != Gltf.Missing and
               (.recipe.texCoordSets & (1_u32 << set)) != 0
    }

    // Returns whether the primitive is not deferred.
    mtd const isEmpty()->bool => .ranges.isEmpty()

    // Builds the primitive from the bytes of its ranges, given in the order of `ranges`, each
    // decoded by [[Prism.GeometryRange.decode]] when it is encoded.
    //
    // The result holds the vertex arrays and the indices, and the tangents the importer would have
    // generated; its material is left to the deferred primitive. Safe to call from any thread.
    // Fails when the bytes do not hold the geometry the file describes.
    mtd const decode(ranges: [..] const ([..] const u8))->Primitive fail => try .decodeRanges(ranges, null)

    internal mtd const decodeRanges(ranges: [..] const ([..] const u8), cancelled: maybe *const Swag.AtomicFlag)->Primitive fail
    {
        if .flagsStreams()
        {
            var result = .hlod ? try .decodeHlod(ranges) : try .decodeExternal(ranges, cancelled)
            if .recipe.tangentSet != Gltf.Missing and result.tangents.isEmpty()
            {
                // Decode jobs already share the available worker threads.
                discard result.makeTangents(.recipe.tangentSet, 1)
            }

            return #move result
        }

        return try .recipe.decode(ranges)
    }

    // Decodes a temporary clustered surface from the single range of a primitive whose
    // importer implements [[Prism.IPrimitivePreviewDecoder]]. Each axis of its box is
    // divided into `side` cells. The total cell count must fit in a 16-bit index.
    // Fails if `cancelled` is raised, the input is unsupported, the geometry is invalid
    // or its stream layout differs from the source.
    mtd const decodePreview(source: [..] const u8, side: u32, cancelled: maybe *const Swag.AtomicFlag = null)->Primitive fail
    {
        if .decoder.isEmpty() or .ranges.count != 1 or source.count != .ranges[0].size or
           side < 2 or side > Swag.U16.Max or cast(u64, side) * side * side > Swag.U16.Max
        {
            fail Errors.BadParameterError{"invalid external mesh preview request"}
        }

        let decoder = Swag.makeInterface(null, unwrap .decoder.selection.type, IPrimitivePreviewDecoder)
        if not decoder
        {
            fail Errors.UnsupportedFormatError{"the primitive decoder has no reduced decode"}
        }

        if cancelled and cancelled.isRaised()
        {
            fail Swag.SystemError{"the coarse geometry read was cancelled"}
        }

        var result = try decoder.decodePrimitivePreview(source, .decoder.parameters.toSlice(), .bounds, side, cancelled)
        let cells = cast(u64, side) * side * side
        if result.positions.count > cells or result.indices.count > 12 * cells
        {
            fail Errors.InvalidFormatError{"invalid mesh preview size"}
        }

        try .validateExternal(ref result)
        if .generatesTangents()
        {
            discard result.makeTangents(.recipe.tangentSet, 1)
        }

        return #move result
    }
}

internal impl PrimitiveFile
{
    // Returns whether `hlodFlags` and `hlodSets` state the vertex streams, rather than a glTF recipe.
    mtd const flagsStreams()->bool => .hlod or not .decoder.isEmpty()

    // Checks that an external decoder delivers the streams its description promised: the renderer
    // has already chosen its shaders from them.
    mtd const decodeExternal(ranges: [..] const ([..] const u8), cancelled: maybe *const Swag.AtomicFlag)->Primitive fail
    {
        var result = try .decoder.decode(ranges, cancelled)
        try .validateExternal(ref result)
        return #move result
    }

    private mtd const validateExternal(result: *const Primitive) fail
    {
        let count = result.positions.count
        if not count or
           count > Swag.U32.Max or
           result.indices.isEmpty() or
           result.indices.count % 3 or
           result.texCoordSets.count != .hlodSets or
           result.normals.count != (.hlodFlags & 1 ? count : 0) or
           result.tangents.count != (.hlodFlags & 2 ? count : 0) or
           result.colors.count != (.hlodFlags & 4 ? count : 0)
        {
            fail Errors.InvalidFormatError{"an external decoder delivered other vertex streams than described"}
        }

        for ref set in result.texCoordSets where set.count != count
        {
            fail Errors.InvalidFormatError{"an external decoder delivered incomplete texture coordinates"}
        }

        for index in result.indices where index >= count
        {
            fail Errors.InvalidFormatError{"an external decoder delivered an index beyond its vertices"}
        }
    }

    // Reports whether decode can split vertices while making tangents.
    mtd const generatesTangents()->bool
        => .recipe.tangentSet != Gltf.Missing and (not .flagsStreams() or (.hlodFlags & 2) == 0)

    // The vertex layout is known before any range or cooked page arrives. Coordinate sets
    // after the first form a contiguous stream, as the decoded primitive packs them.
    mtd const streamLayout()->struct {extraSets: u32, hasColors: bool, flatNormals: bool}
    {
        var extraSets = 0_u32
        if .flagsStreams()
        {
            while extraSets < 3 and extraSets + 1 < .hlodSets and (.hlodFlags & (16_u32 << extraSets))
            {
                extraSets += 1
            }

            return {extraSets, (.hlodFlags & 4) != 0, (.hlodFlags & 1) == 0}
        }

        let attributes = ref .recipe.primitive.attributes
        while extraSets < 3 and
              attributes.texCoord(extraSets + 1) != Gltf.Missing and
              (.recipe.texCoordSets & (2_u32 << extraSets))
        {
            extraSets += 1
        }

        return {extraSets, attributes.color0 != Gltf.Missing, attributes.normal == Gltf.Missing}
    }

    mtd const decodeIdentity(seed: u64)->u64
    {
        if .flagsStreams()
        {
            let layout: [4] u64 = [0x31444F4C484D5350, .hlodFlags, .hlodSets, .hlodDigest]
            let key = Hash.xxHash64(Swag.makeSlice(cast([*] const u8, layout.buffer), #sizeof(layout)), .decoder.isEmpty() ? seed : .decoder.identity(seed))
            if .generatesTangents()
            {
                let set: [1] u64 = [.recipe.tangentSet]
                return Hash.xxHash64(Swag.makeSlice(cast([*] const u8, set.buffer), #sizeof(set)), key)
            }

            return key
        }

        return .recipe.identity(seed)
    }

    // Returns a hash of the geometry the file describes, from `seed`: its ranges, as places in
    // files and encodings, and how they are decoded. The contents of the files are not read.
    mtd const identity(seed: u64)->u64
    {
        var result = .decodeIdentity(seed)
        for range in .ranges
        {
            let key: [1] u64 = [range.key()]
            result = Hash.xxHash64(Swag.makeSlice(cast([*] const u8, key.buffer), #sizeof(key)), result)
        }

        let counts: [2] u64 = [.vertexCount, .indexCount]
        result = Hash.xxHash64(Swag.makeSlice(cast([*] const u8, counts.buffer), #sizeof(counts)), result)
        return Hash.xxHash64(Swag.makeSlice(cast([*] const u8, ref .bounds), #sizeof(Bounds)), result)
    }
}
