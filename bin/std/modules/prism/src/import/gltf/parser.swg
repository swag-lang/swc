#global namespace Gltf

using Core, Core.Math

// Decodes the `%XX` escapes of a URI reference.
private func percentDecode(uri: string)->String fail
{
    func hexValue(c: u8)->u8
    {
        switch
        {
        case c >= '0' and c <= '9': return c - '0'
        case c >= 'a' and c <= 'f': return c - 'a' + 10
        default: return c - 'A' + 10
        }
    }

    var result: #returntype
    var index = 0_u64
    while index < uri.count
    {
        if uri[index] != '%'
        {
            result += uri[index]
            index  += 1
            continue
        }

        if index + 2 >= uri.count or
           not Latin1.isHexDigit(uri[index + 1]) or
           not Latin1.isHexDigit(uri[index + 2])
        {
            fail invalidError("glTF URI \"%\" has a malformed percent escape", uri)
        }

        result += (hexValue(uri[index + 1]) << 4) | hexValue(uri[index + 2])
        index  += 3
    }

    return result
}

// Reports whether a decoded URI names a file inside the document's directory.
private func isLocalFile(path: string)->bool
{
    if path.count == 0 or path[0] == '/' or path[0] == '\\'
    {
        return false
    }

    var segmentStart = 0_u64
    for index in path.count + 1
    {
        let atEnd = index == path.count
        if not atEnd and path[index] == ':'
        {
            return false
        }

        if atEnd or path[index] == '/' or path[index] == '\\'
        {
            if path[segmentStart until index] == ".."
            {
                return false
            }

            segmentStart = index + 1
        }
    }

    return Path.isValidPathName(path)
}

// Converts a decoded glTF document into a scene, validating every reference on the way.
struct Parser
{
    document:      Document
    options:       ImportOptions
    baseDirectory: maybe string
    binaryChunk:   maybe [..] const u8
    loadedBytes:   u64     // Input bytes read so far, checked against `options.maxInputBytes`.
    storage:       Array!{Array!{u8}}        // Owned bytes of decoded data URIs and external files.
    buffers:       Array!{[..] const u8}     // Bytes of each buffer, trimmed to its declared length.
    vertexCount:   u64
    indexCount:    u64
}

impl Parser
{
    mtd run()->Scene fail
    {
        try .checkAsset()
        try .loadBuffers()
        try .checkBufferViews()

        var result: #returntype
        result.images    = try .importImages()
        result.materials = try .importMaterials()
        result.meshes    = try .importMeshes()
        try .importNodes(ref result)
        return result
    }

    mtd checkAsset() fail
    {
        let asset = ref .document.asset
        if asset.version.isEmpty()
        {
            fail invalidError("glTF asset has no version")
        }

        if not Utf8.startsWith(asset.version, "2.")
        {
            fail unsupportedError("glTF version % is not supported", asset.version)
        }

        if not asset.minVersion.isEmpty() and asset.minVersion != "2.0"
        {
            fail unsupportedError("glTF minimum version % is not supported", asset.minVersion)
        }

        for extension in .document.extensionsRequired
        {
            fail unsupportedError("glTF required extension % is not supported", extension)
        }
    }

    // Returns the bytes `uri` names: a base64 data URI or a file next to the document.
    mtd loadUri(uri: string, element: string)->[..] const u8 fail
    {
        let remaining = .options.maxInputBytes - .loadedBytes
        var bytes: Array!{u8}
        if Utf8.startsWith(uri, "data:")
        {
            let comma = Utf8.indexOf(uri, ',')
            if comma == Swag.U64.Max or not Utf8.endsWith(uri[until comma], ";base64")
            {
                fail unsupportedError("glTF % has a data URI that is not base64", element)
            }

            // Base64 reads a zero bound as no bound, and reports going past a bound as an
            // unsupported format.
            let payload = uri[comma + 1 until uri.count]
            if remaining == 0 and payload.count != 0
            {
                fail limitError("glTF input exceeds the limit of % bytes", .options.maxInputBytes)
            }

            bytes = catch Base64.decode(payload, remaining) as e
            {
                if e is Errors.UnsupportedFormatError
                {
                    fail limitError("glTF input exceeds the limit of % bytes", .options.maxInputBytes)
                }

                fail invalidError("glTF % has malformed base64 data: %", element, Errors.message(e))
            }
        }
        else
        {
            let path = try percentDecode(uri)
            if not isLocalFile(path)
            {
                fail unsupportedError("glTF % refers to \"%\", which is not a file next to the document", element, uri)
            }

            if not .baseDirectory
            {
                fail unsupportedError("glTF % refers to the external file \"%\", but the document has no directory", element, uri)
            }

            let fullName = Path.combine(.baseDirectory, path)
            bytes = catch File.readAllBytes(fullName, remaining) as e
            {
                if e is Errors.OverflowError
                {
                    fail limitError("glTF input exceeds the limit of % bytes", .options.maxInputBytes)
                }

                fail invalidError("glTF % cannot read \"%\": %", element, uri, Errors.message(e))
            }
        }

        .loadedBytes += bytes.count
        if .loadedBytes > .options.maxInputBytes
        {
            fail limitError("glTF input exceeds the limit of % bytes", .options.maxInputBytes)
        }

        .storage.add(#move bytes)
        return .storage.backPtr().toSlice()
    }

    mtd loadBuffers() fail
    {
        for buffer, index in .document.buffers
        {
            var bytes: [..] const u8
            if buffer.uri.isEmpty()
            {
                if index != 0 or not .binaryChunk
                {
                    fail invalidError("glTF buffer % has no URI and no GLB binary chunk", index)
                }

                bytes = .binaryChunk
            }
            else
            {
                bytes = try .loadUri(buffer.uri, Format.toString("buffer %", index))
            }

            if bytes.count < buffer.byteLength
            {
                fail invalidError("glTF buffer % declares % bytes but holds %", index, buffer.byteLength, bytes.count)
            }

            .buffers.add(bytes[until buffer.byteLength])
        }
    }

    mtd checkBufferViews() fail
    {
        for view, index in .document.bufferViews
        {
            if view.buffer >= .buffers.count
            {
                fail invalidError("glTF buffer view % refers to missing buffer %", index, view.buffer)
            }

            let size = .buffers[view.buffer].count
            if view.byteOffset > size or view.byteLength > size - view.byteOffset
            {
                fail invalidError("glTF buffer view % extends past the end of buffer %", index, view.buffer)
            }

            if view.byteStride and (view.byteStride < 4 or view.byteStride > 252 or view.byteStride % 4)
            {
                fail invalidError("glTF buffer view % has an invalid byte stride of %", index, view.byteStride)
            }
        }
    }

    mtd const bufferViewBytes(index: u32)->[..] const u8
    {
        let view = ref .document.bufferViews[index]
        return .buffers[view.buffer][view.byteOffset until view.byteOffset + view.byteLength]
    }

    // Validates accessor `index`, referenced by `user`, and returns its elements in place.
    mtd const accessor(index: u32, user: string)->AccessorData fail
    {
        if index >= .document.accessors.count
        {
            fail invalidError("glTF % refers to missing accessor %", user, index)
        }

        let accessor = ref .document.accessors[index]
        if accessor.sparse.count
        {
            fail unsupportedError("glTF accessor % is sparse, which is not supported", index)
        }

        if accessor.bufferView == Missing
        {
            fail unsupportedError("glTF accessor % has no buffer view, which is not supported", index)
        }

        if accessor.bufferView >= .document.bufferViews.count
        {
            fail invalidError("glTF accessor % refers to missing buffer view %", index, accessor.bufferView)
        }

        let components = componentCount(accessor.kind)
        if not components
        {
            fail invalidError("glTF accessor % has the unknown type \"%\"", index, accessor.kind)
        }

        let size = componentSize(accessor.componentType)
        if not size
        {
            fail invalidError("glTF accessor % has the unknown component type %", index, accessor.componentType)
        }

        let elementSize = cast(u64, components * size)
        let byteStride  = .document.bufferViews[accessor.bufferView].byteStride
        let stride      = byteStride ? byteStride : elementSize
        if stride < elementSize
        {
            fail invalidError("glTF accessor % has elements larger than the byte stride of buffer view %", index, accessor.bufferView)
        }

        // Each element takes at least one byte, so checking the count first keeps the end in range.
        let bytes = .bufferViewBytes(accessor.bufferView)
        if accessor.byteOffset > bytes.count or
           accessor.count > bytes.count or
           (accessor.count and accessor.byteOffset + stride * (accessor.count - 1) + elementSize > bytes.count)
        {
            fail invalidError("glTF accessor % reads past the end of buffer view %", index, accessor.bufferView)
        }

        with var result: #returntype
        {
            .bytes         = bytes[accessor.byteOffset until bytes.count]
            .stride        = stride
            .count         = accessor.count
            .components    = components
            .componentType = accessor.componentType
            .normalized    = accessor.normalized
        }

        return result
    }

    mtd importImages()->Array!{Pixel.Image} fail
    {
        var result: #returntype
        with var imageOptions: Pixel.DecodeOptions
        {
            .maxInputBytes   = me.options.maxInputBytes
            .maxPixels       = me.options.maxImagePixels
            .maxDecodedBytes = me.options.maxImageBytes
        }

        for image, index in .document.images
        {
            var bytes: [..] const u8
            if not image.uri.isEmpty()
            {
                bytes = try .loadUri(image.uri, Format.toString("image %", index))
            }
            else if image.bufferView != Missing
            {
                if image.bufferView >= .document.bufferViews.count
                {
                    fail invalidError("glTF image % refers to missing buffer view %", index, image.bufferView)
                }

                bytes = .bufferViewBytes(image.bufferView)
            }
            else
            {
                fail invalidError("glTF image % has neither a URI nor a buffer view", index)
            }

            var decoded = catch Pixel.Image.decode(bytes, imageOptions) as e
            {
                fail invalidError("glTF image % cannot be decoded: %", index, Errors.message(e))
            }

            result.add(#move decoded)
        }

        return result
    }

    // Returns the index in `Scene.images` of the image that texture `index` shows, read with
    // the coordinate set `texCoord`.
    mtd const textureImage(index, texCoord: u32, user: string)->u32 fail
    {
        if index == Missing
        {
            return NoTexture
        }

        if index >= .document.textures.count
        {
            fail invalidError("glTF % refers to missing texture %", user, index)
        }

        // A texture whose image comes from an extension, or that reads another coordinate set
        // than the one imported, is left out.
        let source = .document.textures[index].source
        if source == Missing or texCoord != 0
        {
            return NoTexture
        }

        if source >= .document.images.count
        {
            fail invalidError("glTF texture % refers to missing image %", index, source)
        }

        return source
    }

    mtd importMaterials()->Array!{Material} fail
    {
        var result: #returntype
        for material, index in .document.materials
        {
            let pbr                  = ref material.pbrMetallicRoughness
            let baseColorMap         = ref pbr.baseColorTexture
            let metallicRoughnessMap = ref pbr.metallicRoughnessTexture
            let normalMap            = ref material.normalTexture
            let occlusionMap         = ref material.occlusionTexture
            let emissiveMap          = ref material.emissiveTexture
            let user                 = Format.toString("material %", index)
            with var imported: Material
            {
                .name                     = material.name
                .metallic                 = pbr.metallicFactor
                .roughness                = pbr.roughnessFactor
                .normalScale              = normalMap.scale
                .occlusionStrength        = occlusionMap.strength
                .doubleSided              = material.doubleSided
                .baseColorTexture         = try me.textureImage(baseColorMap.index, baseColorMap.texCoord, user)
                .metallicRoughnessTexture = try me.textureImage(metallicRoughnessMap.index, metallicRoughnessMap.texCoord, user)
                .normalTexture            = try me.textureImage(normalMap.index, normalMap.texCoord, user)
                .occlusionTexture         = try me.textureImage(occlusionMap.index, occlusionMap.texCoord, user)
                .emissiveTexture          = try me.textureImage(emissiveMap.index, emissiveMap.texCoord, user)
            }

            let baseColor = pbr.baseColorFactor
            switch baseColor.count
            {
            case 0:  break
            case 4:  imported.baseColor = {baseColor[0], baseColor[1], baseColor[2], baseColor[3]}
            default: fail invalidError("glTF material % base color factor needs 4 numbers", index)
            }

            let emissive = material.emissiveFactor
            switch emissive.count
            {
            case 0:  break
            case 3:  imported.emissive = {emissive[0], emissive[1], emissive[2]}
            default: fail invalidError("glTF material % emissive factor needs 3 numbers", index)
            }

            result.add(#move imported)
        }

        return result
    }

    mtd importMeshes()->Array!{Mesh} fail
    {
        var result: #returntype
        for mesh, meshIndex in .document.meshes
        {
            var imported: Mesh
            imported.name = mesh.name
            for primitive, primitiveIndex in mesh.primitives where primitive.mode == TrianglesMode
            {
                let user      = Format.toString("mesh % primitive %", meshIndex, primitiveIndex)
                var converted = try .importPrimitive(primitive, user)
                if not converted.positions.isEmpty()
                {
                    imported.primitives.add(#move converted)
                }
            }

            result.add(#move imported)
        }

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

        // Vertex attributes.
        let positions = try .accessor(attributes.position, user)
        if positions.components != 3 or positions.componentType != ComponentFloat
        {
            fail invalidError("glTF accessor % holds POSITION values that are not float VEC3", attributes.position)
        }

        let vertexCount = positions.count
        .vertexCount += vertexCount
        if .vertexCount > .options.maxVertices
        {
            fail limitError("glTF scene exceeds the limit of % vertices", .options.maxVertices)
        }

        result.positions.reserve(vertexCount)
        for vertex in vertexCount
        {
            result.positions.add({positions.float(vertex, 0), positions.float(vertex, 1), positions.float(vertex, 2)})
        }

        if attributes.normal != Missing
        {
            let normals = try .accessor(attributes.normal, user)
            if normals.components != 3 or normals.componentType != ComponentFloat
            {
                fail invalidError("glTF accessor % holds NORMAL values that are not float VEC3", attributes.normal)
            }

            if normals.count != vertexCount
            {
                fail invalidError("glTF % has % normals for % positions", user, normals.count, vertexCount)
            }

            result.normals.reserve(vertexCount)
            for vertex in vertexCount
            {
                result.normals.add({normals.float(vertex, 0), normals.float(vertex, 1), normals.float(vertex, 2)})
            }
        }

        if attributes.tangent != Missing
        {
            let tangents = try .accessor(attributes.tangent, user)
            if tangents.components != 4 or tangents.componentType != ComponentFloat
            {
                fail invalidError("glTF accessor % holds TANGENT values that are not float VEC4", attributes.tangent)
            }

            if tangents.count != vertexCount
            {
                fail invalidError("glTF % has % tangents for % positions", user, tangents.count, vertexCount)
            }

            // Only the sign of W matters: a negative W gives -1, any other 1.
            result.tangents.reserve(vertexCount)
            for vertex in vertexCount
            {
                let sign: f32 = tangents.float(vertex, 3) < 0 ? -1 : 1
                result.tangents.add({tangents.float(vertex, 0), tangents.float(vertex, 1), tangents.float(vertex, 2), sign})
            }
        }

        if attributes.texCoord0 != Missing
        {
            let texCoords = try .accessor(attributes.texCoord0, user)
            let isFloat   = texCoords.componentType == ComponentFloat
            let isUnorm   = texCoords.normalized and
                            (texCoords.componentType == ComponentUnsignedByte or texCoords.componentType == ComponentUnsignedShort)
            if texCoords.components != 2 or not (isFloat or isUnorm)
            {
                fail invalidError("glTF accessor % holds TEXCOORD_0 values that are not float or normalized VEC2", attributes.texCoord0)
            }

            if texCoords.count != vertexCount
            {
                fail invalidError("glTF % has % texture coordinates for % positions", user, texCoords.count, vertexCount)
            }

            result.texCoords.reserve(vertexCount)
            for vertex in vertexCount
            {
                result.texCoords.add({texCoords.float(vertex, 0), texCoords.float(vertex, 1)})
            }
        }

        // Triangle indices, generated in order for a primitive without an index accessor.
        if primitive.indices == Missing
        {
            try .countIndices(vertexCount, user)
            result.indices.reserve(vertexCount)
            for vertex in vertexCount
            {
                result.indices.add(cast(u32, vertex))
            }

            return result
        }

        let indices = try .accessor(primitive.indices, user)
        let isIndex = indices.componentType == ComponentUnsignedByte or
                      indices.componentType == ComponentUnsignedShort or
                      indices.componentType == ComponentUnsignedInt
        if indices.components != 1 or not isIndex
        {
            fail invalidError("glTF accessor % holds indices that are not unsigned integer scalars", primitive.indices)
        }

        try .countIndices(indices.count, user)
        result.indices.reserve(indices.count)
        for element in indices.count
        {
            let index = indices.index(element)
            if index >= vertexCount
            {
                fail invalidError("glTF accessor % holds the index % beyond the % vertices of %", primitive.indices, index, vertexCount, user)
            }

            result.indices.add(index)
        }

        return result
    }

    mtd countIndices(count: u64, user: string) fail
    {
        if count % 3
        {
            fail invalidError("glTF % has % indices, which is not a whole number of triangles", user, count)
        }

        .indexCount += count
        if .indexCount > .options.maxIndices
        {
            fail limitError("glTF scene exceeds the limit of % indices", .options.maxIndices)
        }
    }

    // Validates the node graph and copies the nodes the selected scene reaches into `scene`.
    mtd importNodes(scene: *Scene) fail
    {
        let nodes = ref .document.nodes
        if nodes.count > .options.maxNodes
        {
            fail limitError("glTF document exceeds the limit of % nodes", .options.maxNodes)
        }

        // Every node has at most one parent.
        var parents: Array!{u32}
        parents.resize(nodes.count)
        for ref parent in parents
        {
            deref parent = Missing
        }

        for node, index in deref nodes
        {
            if node.mesh != Missing and node.mesh >= .document.meshes.count
            {
                fail invalidError("glTF node % refers to missing mesh %", index, node.mesh)
            }

            for child in node.children
            {
                if child >= nodes.count
                {
                    fail invalidError("glTF node % refers to missing child node %", index, child)
                }

                if parents[child] != Missing
                {
                    fail invalidError("glTF node % has two parents, nodes % and %", child, parents[child], index)
                }

                parents[child] = cast(u32, index)
            }
        }

        // With one parent per node, a node that no parentless node reaches lies on a cycle.
        var reached: Array!{bool}
        reached.resize(nodes.count)
        var pending: Array!{u32}
        for parent, index in parents where parent == Missing
        {
            pending.add(cast(u32, index))
        }

        while not pending.isEmpty()
        {
            let index = pending.popBack()
            reached[index] = true
            for child in nodes[index].children
            {
                pending.add(child)
            }
        }

        for isReached, index in reached where not isReached
        {
            fail invalidError("glTF node % is part of a cycle in the node hierarchy", index)
        }

        // Every scene lists distinct root nodes.
        var listed: Array!{bool}
        for entry, sceneIndex in .document.scenes
        {
            listed.clear()
            listed.resize(nodes.count)
            for root in entry.nodes
            {
                if root >= nodes.count
                {
                    fail invalidError("glTF scene % refers to missing node %", sceneIndex, root)
                }

                if parents[root] != Missing
                {
                    fail invalidError("glTF scene % lists node %, which has a parent", sceneIndex, root)
                }

                if listed[root]
                {
                    fail invalidError("glTF scene % lists node % twice", sceneIndex, root)
                }

                listed[root] = true
            }
        }

        // Select the default scene, else the first one, else every parentless node.
        var roots: Array!{u32}
        if .document.scene != Missing
        {
            if .document.scene >= .document.scenes.count
            {
                fail invalidError("glTF default scene % does not exist", .document.scene)
            }

            roots = .document.scenes[.document.scene].nodes
        }
        else if not .document.scenes.isEmpty()
        {
            roots = .document.scenes[0].nodes
        }
        else
        {
            for parent, index in parents where parent == Missing
            {
                roots.add(cast(u32, index))
            }
        }

        // Number the reached nodes in depth-first order, then copy them with renumbered children.
        var order:    Array!{u32}
        var renumber: Array!{u32}
        renumber.resize(nodes.count)
        for index in reversed(roots.count)
        {
            pending.add(roots[index])
        }

        while not pending.isEmpty()
        {
            let index = pending.popBack()
            renumber[index] = cast(u32, order.count)
            order.add(index)
            let children = ref nodes[index].children
            for position in reversed(children.count)
            {
                pending.add(children[position])
            }
        }

        scene.nodes.reserve(order.count)
        for index in order
        {
            var node = try .importNode(index)
            for ref child in node.children
            {
                deref child = renumber[deref child]
            }

            scene.nodes.add(#move node)
        }

        for root in roots
        {
            scene.roots.add(renumber[root])
        }
    }

    mtd const importNode(index: u32)->Node fail
    {
        let node = ref .document.nodes[index]
        with var result: #returntype
        {
            .name     = node.name
            .mesh     = node.mesh
            .children = node.children
        }

        // glTF stores a matrix in column-major order for column vectors. Read in order into
        // rows, it is the same transform for row vectors.
        switch node.matrix.count
        {
        case 0:
            break

        case 16:
            for value, element in node.matrix
            {
                result.matrix.m[element / 4, element % 4] = value
            }

            result.hasMatrix = true

        default:
            fail invalidError("glTF node % matrix needs 16 numbers", index)
        }

        switch node.translation.count
        {
        case 0:  break
        case 3:  result.translation = {node.translation[0], node.translation[1], node.translation[2]}
        default: fail invalidError("glTF node % translation needs 3 numbers", index)
        }

        switch node.rotation.count
        {
        case 0:  break
        case 4:  result.rotation = {node.rotation[0], node.rotation[1], node.rotation[2], node.rotation[3]}
        default: fail invalidError("glTF node % rotation needs 4 numbers", index)
        }

        switch node.scale.count
        {
        case 0:  break
        case 3:  result.scale = {node.scale[0], node.scale[1], node.scale[2]}
        default: fail invalidError("glTF node % scale needs 3 numbers", index)
        }

        return result
    }
}
