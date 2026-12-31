#global namespace Gltf

using Core, Core.Math, Swag

// Decodes the `%XX` escapes of a URI reference.
private func percentDecode(uri: string)->String fail
{
    let bytes = catch Percent.decode(uri) { fail invalidError("glTF URI \"%\" has a malformed percent escape", uri) }
    return String.from(cast(string, bytes.toSlice()))
}

impl Parser
{
    // Returns the full name of the file next to the document that `uri`, read by `element`, names.
    mtd filePath(uri: string, element: string)->String fail
    {
        let decoded = try percentDecode(uri)
        var path: String
        if not Path.resolveContained(ref path, decoded.toString()) or path.isEmpty()
        {
            fail unsupportedError("glTF % refers to \"%\", which is not a file next to the document", element, uri)
        }

        if not .baseDirectory
        {
            fail unsupportedError("glTF % refers to the external file \"%\", but the document has no directory", element, uri)
        }

        return Path.combine(.baseDirectory, path.toString())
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
                fail limitError("glTF input exceeds the limit of %", Format.byteSize(.options.maxInputBytes))
            }

            bytes = catch Base64.decode(payload, remaining) as e
            {
                if e is Errors.UnsupportedFormatError
                {
                    fail limitError("glTF input exceeds the limit of %", Format.byteSize(.options.maxInputBytes))
                }

                fail invalidError("glTF % has malformed base64 data: %", element, Errors.message(e))
            }
        }
        else if let mount = .mount
        {
            let decoded = try percentDecode(uri)
            var relative: String
            if not Path.resolveContained(ref relative, decoded.toString(), mount.directory) or relative.isEmpty()
            {
                fail unsupportedError("glTF % refers to \"%\", which leaves the mounted project", element, uri)
            }

            try checkImportCancellation("glTF")
            bytes = catch mount.read(relative.toString(), remaining) as e
            {
                try checkImportCancellation("glTF")
                try mount.checkRevision()
                if e is ImportSourceChangedError or e is ImportCancelledError
                {
                    fail e
                }

                if e is Errors.OverflowError
                {
                    fail limitError("glTF input exceeds the limit of %", Format.byteSize(.options.maxInputBytes))
                }

                fail invalidError("glTF % cannot read \"%\": %", element, uri, Errors.message(e))
            }

            try checkImportCancellation("glTF")
        }
        else
        {
            let fullName = try .filePath(uri, element)
            bytes = catch File.readAllBytes(fullName, remaining) as e
            {
                if e is Errors.OverflowError
                {
                    fail limitError("glTF input exceeds the limit of %", Format.byteSize(.options.maxInputBytes))
                }

                fail invalidError("glTF % cannot read \"%\": %", element, uri, Errors.message(e))
            }
        }

        .loadedBytes += bytes.count
        if .loadedBytes > .options.maxInputBytes
        {
            fail limitError("glTF input exceeds the limit of %", Format.byteSize(.options.maxInputBytes))
        }

        .storage.add(#move bytes)
        return .storage.backPtr().toSlice()
    }

    // Returns the bytes that `inputBytes` bytes of input may expand to: what
    // [[Prism.ImportOptions.maxInputBytes]] allows, and never more than the input justifies.
    mtd const decodedByteLimit(inputBytes: u64)->u64
    {
        return Math.min(.options.maxInputBytes, justifiedBytes(inputBytes))
    }

    // Counts `count` bytes that the scene holds for an image, a morph target or keyframes. The
    // bytes read justify their total, whatever `maxInputBytes` is: images decode to far more
    // than they weigh.
    mtd countCopiedBytes(count: u64) fail
    {
        let limit = justifiedBytes(.loadedBytes)
        if not .imageDecodes.total.charge(count, limit)
        {
            fail copyLimitError(limit)
        }
    }

    // Counts `count` bytes produced by the importer or a decoder against [[decodedByteLimit]], so
    // a small file cannot request unbounded memory.
    mtd countDecodedBytes(count: u64) fail
    {
        let limit = .decodedByteLimit(.loadedBytes)
        if count > limit or .decodedBytes > limit - count
        {
            fail limitError("glTF decoded data exceeds the limit of %", Format.byteSize(limit))
        }

        .decodedBytes += count
    }

    // Keeps `bytes` alive as long as the parser, and returns them.
    mtd keep(bytes: #move Array!{u8})->[..] const u8
        where ends .storage
    {
        .storage.add(#move bytes)
        return .storage.backPtr().toSlice()
    }

    // Keeps `bytes` as the tightly packed elements of accessor `index`, and returns them.
    mtd keepAccessor(index: u32, bytes: #move Array!{u8})->[..] const u8
        where ends .storage
    {
        .accessorStorage[index] = .storage.count + 1
        return .keep(#move bytes)
    }

    // Loads every buffer, unless primitives may be left in their files: buffers are then loaded
    // when something the importer reads needs them.
    mtd loadBuffers() fail
        where ends .bufferLoaded
        where ends .buffers
    {
        for _ in .document.buffers.count
        {
            .buffers.add("")
        }

        .bufferLoaded.resize(.document.buffers.count)
        if .binary.offset and
           .document.buffers.count and
           .document.buffers[0].uri.isEmpty() and
           .document.buffers[0].byteLength > .binary.size
        {
            fail invalidError("glTF buffer % declares % but holds %", 0, Format.byteSize(.document.buffers[0].byteLength), Format.byteSize(.binary.size))
        }

        if .options.deferMeshBuffers or .glbRead
        {
            return
        }

        for index in .document.buffers.count
        {
            discard try .buffer(cast(u32, index))
        }
    }

    // Returns the bytes of buffer `index`, loading them the first time.
    mtd buffer(index: u32)->[..] const u8 fail
    {
        if .bufferLoaded[index]
        {
            return .buffers[index]
        }

        try checkImportCancellation("glTF")

        // A meshopt fallback buffer may have no data: only compressed views refer to it.
        let buffer     = ref .document.buffers[index]
        let isFallback = buffer.extensions.EXT_meshopt_compression.fallback or buffer.extensions.KHR_meshopt_compression.fallback
        var bytes: [..] const u8 = ""
        if buffer.uri.isEmpty()
        {
            if isFallback
            {
                .bufferLoaded[index] = true
                return ""
            }

            if index != 0 or not .binary.offset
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
            fail invalidError("glTF buffer % declares % but holds %", index, Format.byteSize(buffer.byteLength), Format.byteSize(bytes.count))
        }

        .buffers[index]      = bytes[until buffer.byteLength]
        .bufferLoaded[index] = true
        return .buffers[index]
    }

    // Returns `byteLength` bytes at `byteOffset` of buffer `buffer`, read by buffer view `view`.
    mtd bufferRange(buffer: u32, byteOffset, byteLength: u64, view: u64)->[..] const u8 fail
    {
        if buffer >= .buffers.count
        {
            fail invalidError("glTF buffer view % refers to missing buffer %", view, buffer)
        }

        if let read = .glbRead
        {
            if buffer == 0 and .document.buffers[0].uri.isEmpty() and .binary.offset
            {
                let size = .document.buffers[0].byteLength
                if byteOffset > size or byteLength > size - byteOffset
                {
                    fail invalidError("glTF buffer view % extends past the end of buffer %", view, buffer)
                }

                if byteLength > .options.maxInputBytes - .loadedBytes
                {
                    fail limitError("glTF input exceeds the limit of %", Format.byteSize(.options.maxInputBytes))
                }

                var bytes: Array!{u8}
                bytes.resize(byteLength)
                if not try read(.binary.offset + byteOffset, bytes.toSlice())
                {
                    fail invalidError("GLB buffer view % is truncated", view)
                }

                .loadedBytes += byteLength
                return .keep(#move bytes)
            }
        }

        let bytes = try .buffer(buffer)
        if byteOffset > bytes.count or byteLength > bytes.count - byteOffset
        {
            fail invalidError("glTF buffer view % extends past the end of buffer %", view, buffer)
        }

        return bytes[byteOffset until byteOffset + byteLength]
    }

    // Validates every buffer view, and loads it unless primitives may be left in their files:
    // views are then loaded when something the importer reads needs them.
    mtd loadBufferViews() fail
        where ends .viewLoaded
        where ends .views
    {
        for view, index in .document.bufferViews
        {
            if view.byteStride and (view.byteStride < 4 or view.byteStride > 252 or view.byteStride % 4)
            {
                fail invalidError("glTF buffer view % has an invalid byte stride of %", index, view.byteStride)
            }
        }

        for _ in .document.bufferViews.count
        {
            .views.add("")
        }

        .viewLoaded.resize(.document.bufferViews.count)
        if .options.deferMeshBuffers or .glbRead
        {
            return
        }

        for index in .document.bufferViews.count
        {
            discard try .view(cast(u32, index))
        }
    }

    // Returns the bytes of buffer view `index`, below the view count, loading them the first
    // time: decompressed by a registered decoder when it is compressed.
    mtd view(index: u32)->[..] const u8 fail
    {
        if .viewLoaded[index]
        {
            return .views[index]
        }

        let view = ref .document.bufferViews[index]
        var bytes: [..] const u8 = ""
        if let compressed = compressedView(view)
        {
            let source = try .bufferRange(compressed.buffer, compressed.byteOffset, compressed.byteLength, index)
            if compressed.count and compressed.byteStride > Swag.U64.Max / compressed.count
            {
                fail limitError("glTF buffer view % decompresses beyond the limit of %", index, Format.byteSize(.options.maxInputBytes))
            }

            try .countDecodedBytes(compressed.byteStride * compressed.count)
            var decoded = try ViewEncoding.of(index, view).decode(source)
            bytes = .keep(#move decoded)
        }
        else
        {
            bytes = try .bufferRange(view.buffer, view.byteOffset, view.byteLength, index)
        }

        .views[index]      = bytes
        .viewLoaded[index] = true
        return bytes
    }

    // Validates the type of accessor `index`, referenced by `user`, and returns what it declares,
    // without its elements: a caller checks the count against its limits before asking for them.
    mtd const accessorShape(index: u32, user: string)->AccessorData fail
    {
        if index >= .document.accessors.count
        {
            fail invalidError("glTF % refers to missing accessor %", user, index)
        }

        let accessor   = ref .document.accessors[index]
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

        with var result = AccessorData{bytes: ""}
        {
            .count         = accessor.count
            .components    = components
            .componentType = accessor.componentType
            .normalized    = accessor.normalized
            .stride        = cast(u64, components * size)
        }

        return result
    }

    // Validates accessor `index`, referenced by `user`, and returns its elements.
    //
    // An accessor with a buffer view and no sparse substitution is read in place. Any other one
    // is built once, tightly packed: from zeros or its buffer view, then with its sparse values.
    mtd accessor(index: u32, user: string)->AccessorData fail
    {
        var result      = try .accessorShape(index, user)
        let accessor    = ref .document.accessors[index]
        let elementSize = result.stride
        if .accessorStorage[index]
        {
            result.bytes = .storage[.accessorStorage[index] - 1].toSlice()

            // Elements that no buffer view backs are copied again by each use.
            if accessor.bufferView == Missing
            {
                if .accessorRead[index]
                {
                    try .countDecodedBytes(result.bytes.count)
                }

                .accessorRead[index] = true
            }

            return result
        }

        if accessor.bufferView != Missing
        {
            if accessor.bufferView >= .document.bufferViews.count
            {
                fail invalidError("glTF accessor % refers to missing buffer view %", index, accessor.bufferView)
            }

            let byteStride = .document.bufferViews[accessor.bufferView].byteStride
            let stride     = byteStride ? byteStride : elementSize
            if stride < elementSize
            {
                fail invalidError("glTF accessor % has elements larger than the byte stride of buffer view %", index, accessor.bufferView)
            }

            // Each element takes at least one byte, so checking the count first keeps the end in range.
            let bytes = try .view(accessor.bufferView)
            if accessor.byteOffset > bytes.count or
               accessor.count > bytes.count or
               (accessor.count and accessor.byteOffset + stride * (accessor.count - 1) + elementSize > bytes.count)
            {
                fail invalidError("glTF accessor % reads past the end of buffer view %", index, accessor.bufferView)
            }

            result.bytes  = bytes[accessor.byteOffset until bytes.count]
            result.stride = stride
            if not accessor.sparse.count
            {
                return result
            }
        }

        // Build the elements: a packed copy of the buffer view, or zeros without one.
        if accessor.count > Swag.U64.Max / elementSize
        {
            fail limitError("glTF decoded data exceeds the limit of %", Format.byteSize(.decodedByteLimit(.loadedBytes)))
        }

        try .countDecodedBytes(accessor.count * elementSize)
        var built: Array!{u8}
        built.resize(accessor.count * elementSize)
        if accessor.bufferView != Missing
        {
            for element in accessor.count
            {
                Memory.copy(built.storage() + element * elementSize, result.bytes.buffer + element * result.stride, elementSize)
            }
        }

        if accessor.sparse.count
        {
            try .substitute(index, ref built, elementSize)
        }

        result.bytes  = .keepAccessor(index, #move built)
        result.stride = elementSize
        .accessorRead[index] = true
        return result
    }

    // Writes the sparse values of accessor `index` over its packed elements `built`.
    mtd substitute(index: u32, built: *Array!{u8}, elementSize: u64) fail
    {
        let accessor = ref .document.accessors[index]
        let sparse   = ref accessor.sparse
        if sparse.count > accessor.count
        {
            fail invalidError("glTF accessor % has % sparse values for % elements", index, sparse.count, accessor.count)
        }

        let indexSize = componentSize(sparse.indices.componentType)
        let isIndex   = sparse.indices.componentType == ComponentUnsignedByte or
                        sparse.indices.componentType == ComponentUnsignedShort or
                        sparse.indices.componentType == ComponentUnsignedInt
        if not isIndex
        {
            fail invalidError("glTF accessor % has sparse indices that are not unsigned integers", index)
        }

        func sparseRange(parser: *Parser, view: u32, byteOffset, byteLength: u64, accessor: u32)->[..] const u8 fail
        {
            if view >= parser.document.bufferViews.count
            {
                fail invalidError("glTF accessor % has sparse data in missing buffer view %", accessor, view)
            }

            let bytes = try parser.view(view)
            if byteOffset > bytes.count or byteLength > bytes.count - byteOffset
            {
                fail invalidError("glTF accessor % reads sparse data past the end of buffer view %", accessor, view)
            }

            return bytes[byteOffset until byteOffset + byteLength]
        }

        let indices = try sparseRange(me, sparse.indices.bufferView, sparse.indices.byteOffset, sparse.count * indexSize, index)
        let values  = try sparseRange(me, sparse.values.bufferView, sparse.values.byteOffset, sparse.count * elementSize, index)
        let reader  = AccessorData{bytes: indices, stride: indexSize, count: sparse.count, components: 1, componentType: sparse.indices.componentType}

        // Indices strictly increase, so each element is substituted at most once.
        var previous: u64
        for position in sparse.count
        {
            let element = cast(u64, reader.index(position))
            if element >= accessor.count or (position and element <= previous)
            {
                fail invalidError("glTF accessor % has the sparse index % out of order or range", index, element)
            }

            Memory.copy(built.storage() + element * elementSize, values.buffer + position * elementSize, elementSize)
            previous = element
        }
    }
}
