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
        vertexCount: u64        // Vertices the decoded primitive holds, before any split of generated tangents.
        indexCount:  u64        // Triangle indices the decoded primitive holds.
        ranges:      Array!{GeometryRange}     // Byte ranges read to build it; empty when the primitive is not deferred.
    }

    recipe:     Gltf.PrimitiveRecipe
    hlod:       bool
    terrain:    bool     // A terrain page owns its detail level and may be compressed.
    hlodFlags:  u32
    hlodSets:   u32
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

    // Returns whether the deferred primitive stores texture coordinate set
    // `set`, without reading its geometry. An empty descriptor has no sets.
    mtd const hasTexCoords(set: u32)->bool
    {
        if .isEmpty()
        {
            return false
        }

        if .hlod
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
    mtd const decode(ranges: [..] const ([..] const u8))->Primitive fail
    {
        if .hlod
        {
            var result = try .decodeHlod(ranges)
            if .recipe.tangentSet != Gltf.Missing and result.tangents.isEmpty()
            {
                // Decode jobs already share the available worker threads.
                discard result.makeTangents(.recipe.tangentSet, 1)
            }

            return #move result
        }

        return try .recipe.decode(ranges)
    }
}

internal impl PrimitiveFile
{
    // Reports whether decode can split vertices while making tangents.
    mtd const generatesTangents()->bool
        => .recipe.tangentSet != Gltf.Missing and (not .hlod or (.hlodFlags & 2) == 0)

    // The vertex layout is known before any range or cooked page arrives. Coordinate sets
    // after the first form a contiguous stream, as the decoded primitive packs them.
    mtd const streamLayout()->struct {extraSets: u32, hasColors: bool, flatNormals: bool}
    {
        var extraSets = 0_u32
        if .hlod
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
        if .hlod
        {
            let layout: [4] u64 = [0x31444F4C484D5350, .hlodFlags, .hlodSets, .hlodDigest]
            let key = Hash.xxHash64(Swag.makeSlice(cast([*] const u8, layout.buffer), #sizeof(layout)), seed)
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
