#global namespace Gltf

using Core, Core.Math, Swag

impl Parser
{
    mtd importMeshes()->Array!{Mesh} fail
    {
        var result: #returntype
        for mesh, meshIndex in .document.meshes
        {
            try checkImportCancellation("glTF")
            var imported: Mesh
            imported.name    = mesh.name
            imported.weights = mesh.weights
            let wind = mesh.extensions.PRISM_mesh_wind
            imported.wind = {wind.branchBend, wind.leafFlutter}
            if not imported.wind.isValid()
            {
                fail invalidError("glTF mesh % wind needs finite nonnegative offsets", meshIndex)
            }

            for primitive, primitiveIndex in mesh.primitives
            {
                try checkImportCancellation("glTF")
                let user = Format.toString("mesh % primitive %", meshIndex, primitiveIndex)
                if primitive.mode > TriangleFanMode
                {
                    fail invalidError("glTF % has the unknown mode %", user, primitive.mode)
                }

                .hasMoreInfluences = .hasMoreInfluences or primitive.attributes.joints4 != Missing
                for target in primitive.targets
                {
                    .hasTargetColors    = .hasTargetColors or target.color0 != Missing
                    .hasTargetTexCoords = .hasTargetTexCoords or target.texCoord0 != Missing or target.texCoord1 != Missing
                }

                var converted = try .importPrimitive(primitive, user)
                if primitive.mode < TrianglesMode
                {
                    .hasMarkTargets = .hasMarkTargets or primitive.targets.count != 0
                    if not converted.indices.isEmpty()
                    {
                        imported.marks.add(MarkSet{kind: primitive.mode == PointsMode ? .Points : .Lines,
                                                   positions: #move converted.positions,
                                                   colors: #move converted.colors,
                                                   indices: #move converted.indices,
                                                   material: converted.material,
                                                   variants: #move converted.variants})
                    }
                }
                else if not converted.positions.isEmpty() or not converted.deferred.isEmpty()
                {
                    imported.primitives.add(#move converted)
                }
            }

            try .checkTargets(ref imported, cast(u32, meshIndex))
            result.add(#move imported)
        }

        return result
    }

    // Decodes a compressed primitive with its registered decoder, makes its attribute accessors
    // read the decoded arrays, and moves the decoded triangles to `indices`: they are the
    // connectivity of the primitive, with or without an index accessor. Returns false when it is not compressed or no decoder is registered: the
    // accessors' own data, if any, is then read.
    mtd decompressPrimitive(primitive: PrimitiveEntry, user: string, indices: *Array!{u32})->bool fail
    {
        let compressed = ref primitive.extensions.KHR_draco_mesh_compression
        if compressed.bufferView == Missing
        {
            return false
        }

        let selected = .dracoDecoder.type ? .dracoDecoder : DecoderRegistry.primitiveSelection("KHR_draco_mesh_compression")
        if not selected.type
        {
            return false
        }

        // The extension compresses lists and strips.
        if primitive.mode != TrianglesMode and primitive.mode != TriangleStripMode
        {
            fail invalidError("glTF % is not a triangle list or strip, which KHR_draco_mesh_compression needs", user)
        }

        let decoder = unwrap Swag.makeInterface(null, selected.type, IPrimitiveDecoder)

        if compressed.bufferView >= .document.bufferViews.count
        {
            fail invalidError("glTF % refers to missing buffer view %", user, compressed.bufferView)
        }

        // Pair each compressed attribute identifier with the accessor it fills.
        var requests:  Array!{AttributeRequest}
        var accessors: Array!{u32}
        let semantics: [16] struct {id: u32, accessor: u32} = [
            {compressed.attributes.position,  primitive.attributes.position},
            {compressed.attributes.normal,    primitive.attributes.normal},
            {compressed.attributes.tangent,   primitive.attributes.tangent},
            {compressed.attributes.texCoord0, primitive.attributes.texCoord0},
            {compressed.attributes.texCoord1, primitive.attributes.texCoord1},
            {compressed.attributes.texCoord2, primitive.attributes.texCoord2},
            {compressed.attributes.texCoord3, primitive.attributes.texCoord3},
            {compressed.attributes.color0,    primitive.attributes.color0},
            {compressed.attributes.joints0,   primitive.attributes.joints0},
            {compressed.attributes.joints1,   primitive.attributes.joints1},
            {compressed.attributes.joints2,   primitive.attributes.joints2},
            {compressed.attributes.joints3,   primitive.attributes.joints3},
            {compressed.attributes.weights0,  primitive.attributes.weights0},
            {compressed.attributes.weights1,  primitive.attributes.weights1},
            {compressed.attributes.weights2,  primitive.attributes.weights2},
            {compressed.attributes.weights3,  primitive.attributes.weights3}]
        for semantic in semantics where semantic.id != Missing and semantic.accessor != Missing
        {
            if semantic.accessor >= .document.accessors.count
            {
                fail invalidError("glTF % refers to missing accessor %", user, semantic.accessor)
            }

            let accessor = ref .document.accessors[semantic.accessor]
            requests.add({semantic.id, componentCount(accessor.kind), accessor.componentType, accessor.count})
            accessors.add(semantic.accessor)
        }

        let source = try .view(compressed.bufferView)

        // The built-in Draco decoder checks what the stream claims against the limits of the
        // import before it allocates. A registered decoder gets the requests alone.
        func run(decoder: IPrimitiveDecoder, limits: maybe *const Draco.Limits, source: [..] const u8, requests: [..] const AttributeRequest)->DecodedPrimitive fail
        {
            if limits
            {
                return try Draco.decodeRequests(source, requests, deref limits)
            }

            return try decoder.decodePrimitive(source, requests)
        }

        var limits: Draco.Limits
        let isBuiltin = selected.type == #typeof(Draco.GltfDecoder)
        if isBuiltin
        {
            limits = .dracoLimits(primitive)
        }

        var decoded = catch run(decoder, isBuiltin ? ref limits : null, source, requests.toSlice()) as e
        {
            let message = Format.toString("glTF % cannot be decompressed: % (decoder %, compatibility %)",
                                          user, Errors.message(e), selected.implementation(), selected.version)
            if e is Errors.OverflowError
            {
                fail limitError("%", message)
            }

            fail invalidError("%", message)
        }

        if decoded.attributes.count != requests.count
        {
            fail invalidError("glTF % decompresses to % attributes instead of %", user, decoded.attributes.count, requests.count)
        }

        for ref bytes, position in decoded.attributes
        {
            let request = requests[position]
            let size    = request.count * request.components * componentSize(request.componentType)
            if bytes.count != size
            {
                fail invalidError("glTF % decompresses accessor % to % instead of %", user, accessors[position], Format.byteSize(bytes.count), Format.byteSize(size))
            }

            try .countDecodedBytes(size)
            discard .keepAccessor(accessors[position], #move deref bytes)
        }

        // The decoder gives whole triangles, whatever the mode. The accessor of a list counts their
        // indices. The accessor of a strip counts the vertices of the strip, whose stitches the
        // compressed mesh may leave out: it only bounds the number of triangles.
        if primitive.indices != Missing
        {
            if primitive.indices >= .document.accessors.count
            {
                fail invalidError("glTF % refers to missing accessor %", user, primitive.indices)
            }

            let count         = .document.accessors[primitive.indices].count
            let triangleCount = decoded.indices.count / 3
            if primitive.mode == TrianglesMode and decoded.indices.count != count
            {
                fail invalidError("glTF % decompresses to % indices instead of %", user, decoded.indices.count, count)
            }

            if primitive.mode == TriangleStripMode and
               triangleCount and
               (count < 3 or triangleCount > count - 2)
            {
                fail invalidError("glTF % decompresses to % triangles, more than a strip of % vertices holds", user, triangleCount, count)
            }

        }

        try .countDecodedBytes(decoded.indices.count * #sizeof(u32))
        deref indices = #move decoded.indices
        return true
    }

    // Returns what a Draco stream of `primitive` may claim: what the options of the import and the
    // bytes left to it allow, and what its accessors declare. A mesh of at most `DracoClaimFloor`
    // points and triangles costs little to decode, and is left to the checks that compare it with
    // its accessors and count it, which say more. The caller checked that the POSITION accessor
    // exists.
    private mtd const dracoLimits(primitive: PrimitiveEntry)->Draco.Limits
    {
        var result: #returntype
        result.maxPoints = cast(u32, hostLimit(result.maxPoints, 256))
        result.maxFaces  = cast(u32, hostLimit(result.maxFaces, 64))
        result.maxBytes  = hostLimit(result.maxBytes, 1)
        let vertices = Math.min(.document.accessors[primitive.attributes.position].count, .options.maxVertices)
        result.maxPoints = cast(u32, Math.min(Math.max(vertices, DracoClaimFloor), cast(u64, result.maxPoints)))

        var faces = (.options.maxIndices - Math.min(.indexCount, .options.maxIndices)) / 3
        if primitive.indices < .document.accessors.count
        {
            // A strip of `n` vertices holds at most `n - 2` triangles.
            let count    = .document.accessors[primitive.indices].count
            let declared = primitive.mode == TriangleStripMode ? count : count / 3
            faces = Math.min(faces, declared)
        }

        result.maxFaces = cast(u32, Math.min(Math.max(faces, DracoClaimFloor), cast(u64, result.maxFaces)))

        let bytes = .decodedByteLimit(.loadedBytes)
        result.maxBytes = Math.min(bytes - Math.min(.decodedBytes, bytes), result.maxBytes)
        return result
    }

    mtd importPrimitive(primitive: PrimitiveEntry, user: string)->Primitive fail
    {
        var result: #returntype
        if primitive.material != Missing and primitive.material >= .document.materials.count
        {
            fail invalidError("glTF % refers to missing material %", user, primitive.material)
        }

        result.material = primitive.material

        let attributes = ref primitive.attributes
        if attributes.position == Missing
        {
            fail invalidError("glTF % has no POSITION attribute", user)
        }

        // Material variants, and the coordinate sets every material of the primitive reads.
        var texCoordSets = primitive.material != Missing ? .materialTexCoords[primitive.material] : 0
        let variantCount = .document.extensions.KHR_materials_variants.variants.count
        for mapping in primitive.extensions.KHR_materials_variants.mappings
        {
            if mapping.material >= .document.materials.count
            {
                fail invalidError("glTF % maps a variant to missing material %", user, mapping.material)
            }

            texCoordSets |= .materialTexCoords[mapping.material]
            for variant in mapping.variants
            {
                if variant >= variantCount
                {
                    fail invalidError("glTF % refers to missing material variant %", user, variant)
                }

                result.variants.add({variant, mapping.material})
            }
        }

        // The geometry stays in its files when it can be streamed.
        if .options.deferMeshBuffers and
           primitive.mode >= TrianglesMode and
           try .deferPrimitive(primitive, user, texCoordSets, ref result)
        {
            return result
        }

        try .importGeometry(primitive, user, texCoordSets, ref result)
        return result
    }

    // Returns the encodings `attribute` accepts, widened under `KHR_mesh_quantization`.
    mtd const attributeEncodings(attribute: VertexAttribute)->Encoding
    {
        let integers = .quantized ? Encoding.Normalized | Encoding.Integer : Encoding.None
        let signed   = .quantized ? Encoding.Snorm8 | Encoding.Snorm16 : Encoding.None
        switch attribute
        {
        case .Position:         return .Float | integers
        case .Normal, .Tangent: return .Float | signed
        case .TexCoord:         return Encoding.Float | Encoding.Unorm8 | Encoding.Unorm16 | integers
        case .Color:            return Encoding.Float | Encoding.Unorm8 | Encoding.Unorm16
        }
    }

    // Reads the vertex arrays and the indices of `primitive` into `result`, decompressing it
    // first when it is compressed. `texCoordSets` has bit `n` set when a material reads
    // coordinate set `n`.
    mtd importGeometry(primitive: PrimitiveEntry, user: string, texCoordSets: u32, result: *Primitive) fail
    {
        let attributes = ref primitive.attributes

        // Quantized attributes, under KHR_mesh_quantization, are decoded to floats.
        let positionEncodings = .attributeEncodings(.Position)

        // The declared vertices are checked against the limit before anything is built for them,
        // decompressed arrays included.
        let declared = try .accessorShape(attributes.position, user)
        if declared.isShaped(3, positionEncodings)
        {
            try .countVertices(declared.count)
        }

        let isDecompressed = try .decompressPrimitive(primitive, user, ref result.indices)

        // Vertex attributes.
        let positions = try .accessor(attributes.position, user)
        if not positions.isShaped(3, positionEncodings)
        {
            fail invalidError("glTF accessor % holds POSITION values that are not float VEC3", attributes.position)
        }

        let vertexCount = positions.count
        positions.appendVectors(ref result.positions)

        // Returns the elements of the attribute `accessor`, checked against the vertex count.
        if attributes.normal != Missing
        {
            let normals = try .vertexAccessor(attributes.normal, "NORMAL", "float VEC3", 3, .attributeEncodings(.Normal), vertexCount, user)
            normals.appendVectors(ref result.normals)
        }

        if attributes.tangent != Missing
        {
            let tangents = try .vertexAccessor(attributes.tangent, "TANGENT", "float VEC4", 4, .attributeEncodings(.Tangent), vertexCount, user)

            // Only the sign of W matters: a negative W gives -1, any other 1.
            tangents.appendVectors(ref result.tangents)
            for ref tangent in result.tangents
            {
                tangent.w = tangent.w < 0 ? -1 : 1
            }
        }

        // Set 0 is always read when present; other sets only when a material reads them.
        let texCoordEncodings = .attributeEncodings(.TexCoord)
        for set in MaxTexCoordSets
        {
            let accessor = attributes.texCoord(set)
            if accessor == Missing or (set != 0 and not (texCoordSets & (1 << set)))
            {
                continue
            }

            let name      = Format.toString("TEXCOORD_%", set)
            let texCoords = try .vertexAccessor(accessor, name, "float or normalized VEC2", 2, texCoordEncodings, vertexCount, user)
            result.texCoordSets.resize(set + 1)
            texCoords.appendVectors(ref result.texCoordSets[set])
        }

        if attributes.color0 != Missing
        {
            let colorEncodings = .attributeEncodings(.Color)
            let shape          = try .accessorShape(attributes.color0, user)
            if (shape.isShaped(3, colorEncodings) or shape.isShaped(4, colorEncodings)) and shape.count != vertexCount
            {
                fail invalidError("glTF % has % COLOR_0 values for % positions", user, shape.count, vertexCount)
            }

            let colors = try .accessor(attributes.color0, user)
            if not colors.isShaped(3, colorEncodings) and not colors.isShaped(4, colorEncodings)
            {
                fail invalidError("glTF accessor % holds COLOR_0 values that are not float or normalized VEC3 or VEC4", attributes.color0)
            }

            if colors.components == 4
            {
                colors.appendVectors(ref result.colors)
            }
            else
            {
                result.colors.reserve(vertexCount)
                for vertex in vertexCount
                {
                    result.colors.add({colors.float(vertex, 0), colors.float(vertex, 1), colors.float(vertex, 2), 1})
                }
            }
        }

        try .importDeformation(primitive, user, result)

        // Reports the first of the indices beyond the vertices.
        func checkIndices(indices: [..] const u32, source: string, vertexCount: u64, user: string) fail
        {
            for index in indices where index >= vertexCount
            {
                fail invalidError("glTF % holds the index % beyond the % vertices of %", source, index, vertexCount, user)
            }
        }

        if isDecompressed
        {
            discard try .countIndices(TrianglesMode, result.indices.count, user)
            try checkIndices(result.indices.toSlice(), "compressed data", vertexCount, user)
            return
        }

        // The vertices of the topology, in order for a primitive without an index accessor.
        if primitive.indices == Missing
        {
            discard try .countIndices(primitive.mode, vertexCount, user)
            result.indices.reserve(vertexCount)
            for vertex in vertexCount
            {
                result.indices.add(cast(u32, vertex))
            }

            result.indices = listIndices(primitive.mode, #move result.indices)
            return
        }

        func holdsIndices(data: AccessorData)->bool
        {
            return data.components == 1 and
                   (data.componentType == ComponentUnsignedByte or
                    data.componentType == ComponentUnsignedShort or
                    data.componentType == ComponentUnsignedInt)
        }

        // Without a buffer view, the elements are built from the count alone: the limit is
        // compared first. A view bounds the count, and reports one it cannot hold.
        let shape   = try .accessorShape(primitive.indices, user)
        let isBuilt = .document.accessors[primitive.indices].bufferView == Missing
        if isBuilt and holdsIndices(shape)
        {
            discard try .countIndices(primitive.mode, shape.count, user)
        }

        let indices = try .accessor(primitive.indices, user)
        if not holdsIndices(indices)
        {
            fail invalidError("glTF accessor % holds indices that are not unsigned integer scalars", primitive.indices)
        }

        if not isBuilt
        {
            discard try .countIndices(primitive.mode, indices.count, user)
        }

        let largest = indices.appendIndices(ref result.indices)

        // Some graphics APIs restart a strip, a loop or a fan at the largest value of the component
        // type. glTF forbids that value, and joining the parts it separates would add primitives.
        if primitive.mode != TrianglesMode and
           primitive.mode != PointsMode and
           largest == Swag.U32.Max >> (32 - 8 * componentSize(indices.componentType))
        {
            fail invalidError("glTF accessor % holds the primitive restart index %, which glTF does not accept", primitive.indices, largest)
        }

        if largest >= vertexCount
        {
            try checkIndices(result.indices.toSlice(), Format.toString("accessor %", primitive.indices), vertexCount, user)
        }

        result.indices = listIndices(primitive.mode, #move result.indices)
    }

    // Counts `count` vertices against the limit of the import.
    mtd countVertices(count: u64) fail
    {
        if count > .options.maxVertices or .vertexCount > .options.maxVertices - count
        {
            fail limitError("glTF scene exceeds the limit of % vertices", .options.maxVertices)
        }

        .vertexCount += count
    }

    // Returns the number of indices that a primitive of topology `mode` over `count` vertices
    // becomes as a list, counted against the limit of the import. A primitive without vertices has
    // none.
    mtd countIndices(mode: u32, count: u64, user: string)->u64 fail
    {
        if mode < TrianglesMode
        {
            if (mode == LinesMode and count % 2) or (mode != PointsMode and count == 1)
            {
                fail invalidError("glTF % has % vertices, which do not make whole lines", user, count)
            }

            // Compared before multiplying, as below.
            let limit    = .options.maxIndices
            let elements = mode == LineStripMode and count ? count - 1 : count
            let perEntry = mode == LineLoopMode or mode == LineStripMode ? 2_u64 : 1_u64
            if elements > limit / perEntry or .indexCount > limit - elements * perEntry
            {
                fail limitError("glTF scene exceeds the limit of % indices", limit)
            }

            .indexCount += elements * perEntry
            return elements * perEntry
        }

        var triangleCount: u64
        if mode == TrianglesMode
        {
            if count % 3
            {
                fail invalidError("glTF % has % indices, which is not a whole number of triangles", user, count)
            }

            triangleCount = count / 3
        }
        else if count
        {
            if count < 3
            {
                fail invalidError("glTF % has % vertices, but a triangle strip or fan needs at least 3", user, count)
            }

            triangleCount = count - 2
        }

        // Compared before multiplying: a hostile count would overflow.
        let limit = .options.maxIndices
        if triangleCount > limit / 3 or .indexCount > limit - triangleCount * 3
        {
            fail limitError("glTF scene exceeds the limit of % indices", limit)
        }

        .indexCount += triangleCount * 3
        return triangleCount * 3
    }
}

// Returns the list of points, segments or triangles that a primitive of topology `mode` makes of
// `vertices`. Triangles get the winding of the glTF specification: every second triangle of a strip swaps its last two vertices.
//
// A triangle that repeats a vertex, as those that stitch two strips do, is kept: it covers nothing,
// and the number of indices then depends on the number of vertices alone.
private func listIndices(mode: u32, vertices: #move Array!{u32})->Array!{u32}
{
    if mode == TrianglesMode or mode == PointsMode or mode == LinesMode
    {
        return #move vertices
    }

    var result: #returntype
    if mode == LineStripMode or mode == LineLoopMode
    {
        if vertices.count < 2
        {
            return result
        }

        let isClosed = mode == LineLoopMode
        result.reserve(vertices.count * 2)
        for vertex in vertices.count - (isClosed ? 0 : 1)
        {
            result.add([vertices[vertex], vertices[vertex + 1 < vertices.count ? vertex + 1 : 0]])
        }

        return result
    }

    if vertices.count < 3
    {
        return result
    }

    let triangleCount = vertices.count - 2
    result.reserve(triangleCount * 3)
    for triangle in triangleCount
    {
        if mode == TriangleFanMode
        {
            result.add([vertices[triangle + 1], vertices[triangle + 2], vertices[0]])
            continue
        }

        let swapped = triangle % 2
        result.add([vertices[triangle], vertices[triangle + 1 + swapped], vertices[triangle + 2 - swapped]])
    }

    return result
}
