#global namespace Gltf

using Core, Core.Math, Swag

// Decodes the `%XX` escapes of a URI reference.
private func percentDecode(uri: string)->String fail
{
    let bytes = catch Percent.decode(uri) { fail invalidError("glTF URI \"%\" has a malformed percent escape", uri) }
    return String.from(cast(string, bytes.toSlice()))
}

// Extensions the importer reads itself, whatever decoders are registered.
private const BuiltinExtensions: [24] string = [
    "PRISM_lighting",
    "PRISM_decals",
    "PRISM_diffuse_transmission",
    "PRISM_mesh_wind",
    "KHR_materials_emissive_strength",
    "KHR_materials_ior",
    "KHR_materials_specular",
    "KHR_materials_clearcoat",
    "KHR_materials_sheen",
    "KHR_materials_transmission",
    "KHR_materials_volume",
    "KHR_materials_iridescence",
    "KHR_materials_anisotropy",
    "KHR_materials_dispersion",
    "KHR_materials_diffuse_transmission",
    "KHR_materials_unlit",
    "KHR_materials_pbrSpecularGlossiness",
    "KHR_materials_variants",
    "KHR_texture_transform",
    "KHR_lights_punctual",
    "KHR_mesh_quantization",
    "EXT_mesh_gpu_instancing",
    "KHR_node_visibility",
    "KHR_animation_pointer"]

// glTF sampler filter and wrap codes.
private const FilterNearest              = 9728_u32
private const FilterLinear               = 9729_u32
private const FilterNearestMipmapNearest = 9984_u32
private const FilterLinearMipmapNearest  = 9985_u32
private const FilterNearestMipmapLinear  = 9986_u32
private const FilterLinearMipmapLinear   = 9987_u32
private const WrapClampToEdge            = 33071_u32
private const WrapMirroredRepeat         = 33648_u32
private const WrapRepeat                 = 10497_u32

// How the image of a glTF image entry is decoded.
private enum ImageDecoding
{
    Pixel       // By [[Pixel.Image.decode]].
    Decoder     // By the registered decoder named by `imageExtensions[index]`.
    Skipped     // Not at all: only a texture extension that cannot be read names it.
}

// The bytes a document can ask the importer to produce without holding them: decompressed
// views, and accessors built from zeros. A declared count alone costs nothing to write, so it
// buys `DecodedBytesFloor` bytes, plus `DecodedBytesPerInputByte` for each byte read from the
// document and its resources: the densest meshopt stream expands that much.
const DecodedBytesFloor        = 256 * 1024 * 1024_u64
const DecodedBytesPerInputByte = 1024_u64

// Points and triangles a Draco stream may claim whatever the limits of the import.
const DracoClaimFloor = 65536_u64

// A roughness image made from the glossiness in the alpha of a document image, for the materials
// that scale it by `factor`. Its scene image follows those of the document, in order.
private struct GlossinessImage
{
    source: u32
    factor: f32
}

// Returns the bytes that `inputBytes` bytes of input justify building.
private func justifiedBytes(inputBytes: u64)->u64
{
    return inputBytes > (Swag.U64.Max - DecodedBytesFloor) / DecodedBytesPerInputByte
        ? Swag.U64.Max
        : DecodedBytesFloor + inputBytes * DecodedBytesPerInputByte
}

func copyLimitError(limit: u64)->Errors.OverflowError
{
    return limitError("glTF images, morph targets and keyframes exceed the limit of %", Format.byteSize(limit))
}

// The vertex attributes of a primitive.
enum VertexAttribute
{
    Position
    Normal
    Tangent
    TexCoord
    Color
}

// Converts a decoded glTF document into a scene, validating every reference on the way.
struct Parser
{
    document:          Document
    options:           ImportOptions
    baseDirectory:     maybe string
    mount:             maybe *const SceneImportMount
    binaryChunk:       [..] const u8 = ""     // Binary payload when the document was given in memory.
    binary:            GlbRange
    glbRead:           maybe func||(u64, [..] u8)->bool fail     // Range reader borrowed for the import.
    loadedBytes:       u64                       // Input bytes read so far, checked against `options.maxInputBytes`.
    decodedBytes:      u64                       // Bytes of decompressed views and materialized accessors.
    bufferFileSizes:   HashTable!{u32, u64}      // Size of each buffer file looked at for deferral.
    storage:           Array!{Array!{u8}}        // Owned bytes of decoded data URIs, external files and decoders.
    buffers:           Array!{#type [..] const u8}     // Bytes of each buffer, trimmed to its declared length, once loaded.
    bufferLoaded:      Array!{bool}
    views:             Array!{#type [..] const u8}     // Bytes of each buffer view, decompressed when it was compressed, once loaded.
    viewLoaded:        Array!{bool}
    accessorStorage:   Array!{u64}     // One more than the index in `storage` of an accessor built by the importer, else 0.
    accessorRead:      Array!{bool}    // Accessors whose bytes in `storage` were already handed out.
    textureImages:     Array!{u32}     // Image read by each texture, or `NoImage`.
    imageDecodings:    Array!{ImageDecoding}
    imageExtensions:   Array!{u32}     // Index in `ImageExtensionNames` of the decoder of each image, for `ImageDecoding.Decoder`.
    materialTexCoords: Array!{u32}     // Bit `n` is set when a material reads texture coordinate set `n`.
    quantized:         bool            // Whether `KHR_mesh_quantization` widens the accepted attribute encodings.
    vertexCount:       u64
    indexCount:        u64
    instanceCount:     u64
    sceneNodes:        Array!{u32}           // Index in the scene of each document node, or `Missing` when not imported.
    imageDecodes:      ImageDecodes          // Image decoding jobs, running while the rest of the document imports.
    imageFiles:        Array!{ImageFile}     // Images left undecoded with `ImportOptions.deferImageFiles`.
    texelImages:       Array!{bool}          // Images the import reads the texels of, which are never left undecoded.
    glossinessImages:  Array!{GlossinessImage}
    addedTextures:     Array!{Texture}          // Textures of `glossinessImages`, after those of the document.
    glossinessKeys:    HashTable!{u64, u32}     // Texture made from each glossiness texture and factor.
    dracoDecoder:      DecoderSelection     // Decoder chosen at import for a deferred primitive. An empty selection reads the registry.
    markTargets:       Array!{u64}          // Morph targets of each mesh made of points and lines alone, else zero.
    hasMarkTargets:    bool                 // Whether points or lines declare morph targets, which nothing moves.

    hasMoreInfluences:  bool     // Whether a primitive has joint sets beyond those read.
    hasTargetColors:    bool     // Whether a morph target offsets colors.
    hasTargetTexCoords: bool     // Whether a morph target offsets texture coordinates.
}

impl Parser
{
    mtd run(glbBytes: u64 = 0, stampImages = true)->Scene fail
    {
        if glbBytes
        {
            try .chooseAutomaticDeferral(glbBytes)
            if not .options.deferMeshBuffers and not .options.deferImageFiles
            {
                try .readEagerGlb(glbBytes)
            }
        }

        var result: #returntype
        try .checkExtensions(ref result)
        if not glbBytes
        {
            try .chooseAutomaticDeferral(.loadedBytes)
        }

        try .loadBuffers()
        try .loadBufferViews()

        .accessorStorage.resize(.document.accessors.count)
        .accessorRead.resize(.document.accessors.count)

        result.samplers = try .importSamplers()
        try .selectImageSources()
        try .startImages(stampImages)
        result.textures  = try .importTextures()
        result.materials = try .importMaterials()
        result.textures.add(.addedTextures.toSlice())
        result.lights = try .importLights()
        try .importProjections(ref result)
        result.cameras = try .importCameras()
        for variant in .document.extensions.KHR_materials_variants.variants
        {
            result.variants.add(variant.name)
        }

        result.meshes = try .importMeshes()
        if .hasMarkTargets
        {
            result.noteIgnored("morph targets of points and lines")
        }

        if .hasMoreInfluences
        {
            result.noteIgnored("glTF joint influences beyond JOINTS_3")
        }

        if .hasTargetColors
        {
            result.noteIgnored("glTF morph target colors")
        }

        if .hasTargetTexCoords
        {
            result.noteIgnored("glTF morph target texture coordinates")
        }

        result.generateTangents()     // glTF asks for MikkTSpace tangents where a file has none.
        try .importNodes(ref result)
        result.skins      = try .importSkins(ref result)
        result.animations = try .importAnimations(ref result)
        try checkImportCancellation("glTF")
        result.images = try .imageDecodes.finish(ref result.compressedImages)
        if .options.deferImageFiles
        {
            result.imageFiles = #move .imageFiles
        }

        try .addGlossinessImages(ref result)
        return result
    }

    // An eager GLB pays for the whole root, including the chunks its importer skips.
    private mtd readEagerGlb(rootBytes: u64) fail
    {
        if rootBytes > .options.maxInputBytes
        {
            fail Errors.OverflowError{"file size exceeds the byte limit"}
        }

        if .binary.size
        {
            let read = unwrap .glbRead
            var binary: Array!{u8}
            binary.resize(.binary.size)
            if not try read(.binary.offset, binary.toSlice())
            {
                fail invalidError("GLB binary chunk is truncated")
            }

            .binaryChunk = .keep(#move binary)
        }

        .loadedBytes = rootBytes
        .glbRead     = null
    }

    private mtd chooseAutomaticDeferral(rootBytes: u64) fail
    {
        if try .exceedsExternalThreshold(rootBytes)
        {
            .options.deferMeshBuffers = true
            .options.deferImageFiles  = true
        }
    }

    // Checks the external inputs before loading any buffers. The import itself still handles
    // invalid URIs and missing files, so the estimate does not change their diagnostics.
    private mtd exceedsExternalThreshold(rootBytes: u64)->bool fail
    {
        let threshold = .options.deferExternalAboveBytes
        if not threshold or
           not .baseDirectory or
           (.options.deferMeshBuffers and .options.deferImageFiles)
        {
            return false
        }

        if rootBytes > threshold
        {
            return true
        }

        func exceeds(parser: *Parser, seen: *HashSet!{String}, remaining: *u64, uri: string)->bool fail
        {
            try checkImportCancellation("glTF")
            if not uri.count or Utf8.startsWith(uri, "data:")
            {
                return false
            }

            var path = catch parser.filePath(uri, "resource") { return false }
            Path.normalize(ref path)
            if seen.contains(path)
            {
                return false
            }

            let info = catch File.info(path) { return false }
            if info.size > deref remaining
            {
                return true
            }

            discard seen.add(#move path)
            deref remaining -= info.size
            return false
        }

        var seen: HashSet!{String}
        var remaining = threshold - rootBytes
        for buffer in .document.buffers
        {
            if try exceeds(me, ref seen, ref remaining, buffer.uri)
            {
                return true
            }
        }

        for image in .document.images
        {
            if try exceeds(me, ref seen, ref remaining, image.uri)
            {
                return true
            }
        }

        return false
    }

    // Checks the version, refuses a required extension that cannot be read, and lists the
    // optional ones that are not read.
    mtd checkExtensions(scene: *Scene) fail
        where ends scene.ignoredExtensions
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

        func isRead(extension: string)->bool
        {
            return Slice.contains(BuiltinExtensions, extension) or DecoderRegistry.canRead(extension)
        }

        for extension in .document.extensionsRequired where not isRead(deref extension)
        {
            fail unsupportedError("glTF required extension % is not supported", extension)
        }

        for extension in .document.extensionsUsed where not isRead(deref extension)
        {
            scene.ignoredExtensions.add(deref extension)
        }

        for extension in .document.extensionsUsed where deref extension == "KHR_mesh_quantization"
        {
            .quantized = true
        }
    }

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

    mtd importSamplers()->Array!{Sampler} fail
    {
        func wrap(code: u32, index: u64)->TextureWrap fail
        {
            switch code
            {
            case WrapRepeat:         return .Repeat
            case WrapClampToEdge:    return .ClampToEdge
            case WrapMirroredRepeat: return .MirroredRepeat
            default:                 fail invalidError("glTF sampler % has the unknown wrap mode %", index, code)
            }
        }

        var result: #returntype
        for entry, index in .document.samplers
        {
            var sampler: Sampler
            switch entry.magFilter
            {
            case 0, FilterLinear: break
            case FilterNearest:   sampler.magFilter = .Nearest
            default: fail invalidError("glTF sampler % has the unknown magnification filter %", index, entry.magFilter)
            }

            switch entry.minFilter
            {
            case 0, FilterLinearMipmapLinear:
                break

            case FilterLinear:
                sampler.mipmapFilter = .None

            case FilterLinearMipmapNearest:
                sampler.mipmapFilter = .Nearest

            case FilterNearestMipmapLinear:
                sampler.minFilter = .Nearest

            case FilterNearest:
                sampler.minFilter    = .Nearest
                sampler.mipmapFilter = .None

            case FilterNearestMipmapNearest:
                sampler.minFilter    = .Nearest
                sampler.mipmapFilter = .Nearest

            default:
                fail invalidError("glTF sampler % has the unknown minification filter %", index, entry.minFilter)
            }

            sampler.wrapS = try wrap(entry.wrapS, index)
            sampler.wrapT = try wrap(entry.wrapT, index)
            result.add(sampler)
        }

        return result
    }

    // Chooses the image each texture reads and how each image is decoded.
    //
    // A texture extension that can be read wins over the core source, in the order of
    // `ImageExtensionNames`. Only the images textures read are decoded, and images no texture
    // names, so a fallback replaced by an extension source, or an optional format the importer
    // cannot read, never costs a decode or fails the file.
    mtd selectImageSources() fail
    {
        let images = .document.images.count
        .imageDecodings.resize(images)
        .imageExtensions.resize(images)

        var named, read: Array!{bool}
        named.resize(images)
        read.resize(images)

        // Validates that texture `texture` names an existing image `source`, and records it.
        func name(named: *Array!{bool}, texture: u64, source: u32) fail
        {
            if source >= named.count
            {
                fail invalidError("glTF texture % refers to missing image %", texture, source)
            }

            named[source] = true
        }

        for texture, index in .document.textures
        {
            var image = NoImage
            for extension, position in ImageExtensionNames
            {
                let source = sourceOf(texture.extensions, extension)
                if source == Missing
                {
                    continue
                }

                try name(ref named, index, source)
                if image != NoImage or not DecoderRegistry.canRead(extension)
                {
                    continue
                }

                image = source
                if DecoderRegistry.imageDecoder(extension)
                {
                    .imageDecodings[source]  = .Decoder
                    .imageExtensions[source] = cast(u32, position)
                }
            }

            if texture.source != Missing
            {
                try name(ref named, index, texture.source)
                if image == NoImage
                {
                    image = texture.source
                }
            }

            if image != NoImage
            {
                read[image] = true
            }

            .textureImages.add(image)
        }

        for index in images where named[index] and not read[index]
        {
            .imageDecodings[index] = .Skipped
        }

        .texelImages.resize(images)
        for material in .document.materials
        {
            let texture = material.extensions.KHR_materials_pbrSpecularGlossiness.specularGlossinessTexture.index
            if texture < .textureImages.count and .textureImages[texture] != NoImage
            {
                .texelImages[.textureImages[texture]] = true
            }
        }
    }

    // Finds the bytes of every image, then starts reading and decoding them as jobs of
    // `imageDecodes`.
    mtd startImages(stampImages: bool) fail
    {
        with var imageOptions: Pixel.DecodeOptions
        {
            .maxInputBytes   = me.options.maxInputBytes
            .maxPixels       = me.options.maxImagePixels
            .maxDecodedBytes = me.options.maxImageBytes
        }

        .imageDecodes.setup(.document.images.count, imageOptions, me.options.textureCompression)
        .imageFiles.resize(.document.images.count)
        // The image that decodes each URI and each range of a buffer: the others copy it.
        var uris:   HashTable!{string, u32}
        var ranges: HashTable!{String, u32}
        var glbModified: Time.DateTime
        if stampImages and .options.deferImageFiles and .glbRead
        {
            glbModified = (try File.info(.options.documentPath)).lastWriteTime
        }

        for image, index in .document.images
        {
            try checkImportCancellation("glTF")
            if .imageDecodings[index] == .Skipped
            {
                continue
            }

            let canDefer = .options.deferImageFiles and
                           .imageDecodings[index] != .Decoder and
                           not .texelImages[index]

            // The URI or the range the image comes from, empty for a source checked below.
            var range: String
            if image.uri.isEmpty() and image.bufferView < .document.bufferViews.count
            {
                let view = ref .document.bufferViews[image.bufferView]
                range = compressedView(view)
                    ? Format.toString("view %", image.bufferView)
                    : Format.toString("% % %", view.buffer, view.byteOffset, view.byteLength)
            }

            // An image the renderer may stream is left alone; one whose source is already
            // decoded the same way copies it, without reading it again.
            if not canDefer
            {
                var source = Missing
                if not image.uri.isEmpty()
                {
                    if let known = uris.tryFind(image.uri)
                    {
                        source = known.value
                    }
                }
                else if not range.isEmpty()
                {
                    if let known = ranges.tryFind(range)
                    {
                        source = known.value
                    }
                }

                if source != Missing and
                   .imageDecodings[source] == .imageDecodings[index] and
                   .imageExtensions[source] == .imageExtensions[index] and
                   .document.images[source].mimeType == image.mimeType
                {
                    .imageDecodes.aliases.add({index, source})
                    continue
                }
            }

            // An image file is read by its decoding job; its size counts against the input
            // limit before any job starts, unless the file is left to the renderer.
            var bytes:    [..] const u8 = ""
            var file:     String
            var fileSize: u64
            var modified: Time.DateTime
            if not .mount and not image.uri.isEmpty() and not Utf8.startsWith(image.uri, "data:")
            {
                let element = Format.toString("image %", index)
                file = try .filePath(image.uri, element)
                let info = catch File.info(file) as e
                {
                    fail invalidError("glTF % cannot read \"%\": %", element, image.uri, Errors.message(e))
                }

                fileSize = info.size
                modified = info.lastWriteTime
            }
            else if not image.uri.isEmpty()
            {
                bytes = try .loadUri(image.uri, Format.toString("image %", index))
            }
            else if image.bufferView != Missing
            {
                if image.bufferView >= .document.bufferViews.count
                {
                    fail invalidError("glTF image % refers to missing buffer view %", index, image.bufferView)
                }

                if canDefer and .glbRead
                {
                    let view = ref .document.bufferViews[image.bufferView]
                    if view.buffer == 0 and compressedView(view) == null
                    {
                        let range = .fileRange(view.buffer, view.byteOffset, view.byteLength)
                        if not range.path.isEmpty() and range.size
                        {
                            .imageFiles[index] = ImageFile{range.path, range.offset, range.size, glbModified, image.mimeType == "image/ktx2", image.name}
                            continue
                        }
                    }
                }

                bytes = try .view(image.bufferView)
            }
            else
            {
                fail invalidError("glTF image % has neither a URI nor a buffer view", index)
            }

            // A file a registered decoder does not read is left to the renderer that streams it,
            // within the budgets of its streaming: the import does not read it.
            if canDefer and not file.isEmpty()
            {
                .imageFiles[index] = ImageFile{#move file, 0, fileSize, modified, name: image.name}
                continue
            }

            if fileSize > .options.maxInputBytes - .loadedBytes
            {
                fail limitError("glTF input exceeds the limit of %", Format.byteSize(.options.maxInputBytes))
            }

            .loadedBytes += fileSize

            var decoder: maybe IImageDecoder
            if .imageDecodings[index] == .Decoder
            {
                decoder = unwrap DecoderRegistry.imageDecoder(ImageExtensionNames[.imageExtensions[index]])
            }

            .imageDecodes.assign(index, image.uri, bytes, file, fileSize, decoder, image.mimeType)
            if not image.uri.isEmpty()
            {
                uris[image.uri] = cast(u32, index)
            }
            else if not range.isEmpty()
            {
                ranges[#move range] = cast(u32, index)
            }
        }

        .imageDecodes.byteLimit = justifiedBytes(.loadedBytes)
        .imageDecodes.start()
    }

    // Returns the texture that holds the roughness for the glossiness `factor` times the alpha of the
    // texture `glossiness` refers to, or none when that one has no image.
    mtd roughnessRef(glossiness: TextureRef, factor: f32)->TextureRef
    {
        if not glossiness.isPresent() or .textureImages[glossiness.texture] == NoImage
        {
            return {}
        }

        var result = glossiness
        let key    = (cast(u64, glossiness.texture) << 32) | cast #bit(u32, factor)
        if let known = .glossinessKeys.tryFind(key)
        {
            result.texture = known.value
            return result
        }

        result.texture = cast(u32, .document.textures.count + .addedTextures.count)
        .addedTextures.add({image: cast(u32, .document.images.count + .glossinessImages.count),
                            sampler: .document.textures[glossiness.texture].sampler})
        .glossinessImages.add({.textureImages[glossiness.texture], factor})
        .glossinessKeys.add(key, result.texture)
        return result
    }

    // Makes the images of `glossinessImages`, once those of the document are decoded.
    mtd addGlossinessImages(scene: *Scene) fail
    {
        var limits: Pixel.DecodeOptions
        limits.maxPixels       = .options.maxImagePixels
        limits.maxDecodedBytes = .options.maxImageBytes

        let none:  Pixel.Image
        var bytes: u64
        for request in .glossinessImages
        {
            let metalness = ScalarSource{image: ref none, channel: .Blue}
            let roughness = ScalarSource{image: ref scene.images[request.source], channel: .Alpha, curve: {1, -request.factor}}
            var image     = packMetallicRoughness(metalness, roughness, limits)
            try checkImportCancellation("glTF")
            bytes += image.pixels.count
            if bytes > .options.maxImageBytes
            {
                fail limitError("glTF roughness images exceed the limit of %", Format.byteSize(.options.maxImageBytes))
            }

            scene.images.add(#move image)
            scene.compressedImages.add({})
            if .options.deferImageFiles
            {
                scene.imageFiles.add({})
            }
        }
    }

    // Gives `material` the diffuse color, the reflectance and the glossiness of `entry`, as a surface
    // that is not metallic. This loses nothing, unlike a guess of the metalness.
    mtd applySpecularGlossiness(entry: *const SpecularGlossinessEntry, material: *Material, user: string, sets: *u32) fail
    {
        let glossiness = Math.isFinite(entry.glossinessFactor) ? Math.saturate(entry.glossinessFactor) : 1
        let reflection = try .textureRef(entry.specularGlossinessTexture, user, sets)
        let packed     = .roughnessRef(reflection, glossiness)
        material.metallic       = 0
        material.roughness      = packed.isPresent() ? 1 : 1 - glossiness
        material.baseColor      = try vector4(entry.diffuseFactor, {1, 1, 1, 1}, user, "diffuse factor")
        material.specular.color = (try vector3(entry.specularFactor, {1, 1, 1}, user, "specular factor")) / DielectricReflectance
        material.setTexture(.BaseColor, try .textureRef(entry.diffuseTexture, user, sets))
        material.setTexture(.SpecularColor, reflection)
        material.setTexture(.MetallicRoughness, packed)
    }

    mtd importTextures()->Array!{Texture} fail
    {
        var result: #returntype
        for entry, index in .document.textures
        {
            if entry.sampler != Missing and entry.sampler >= .document.samplers.count
            {
                fail invalidError("glTF texture % refers to missing sampler %", index, entry.sampler)
            }

            result.add(Texture{name: entry.name, image: .textureImages[index], sampler: entry.sampler})
        }

        return result
    }

    // Returns the scene reference of `info`, read by `user`, and records its coordinate set.
    mtd textureRef(info: TextureInfo, user: string, texCoordSets: *u32)->TextureRef fail
    {
        var result: #returntype
        if info.index == Missing
        {
            return result
        }

        if info.index >= .document.textures.count
        {
            fail invalidError("glTF % refers to missing texture %", user, info.index)
        }

        let transform = ref info.extensions.KHR_texture_transform
        result.texture  = info.index
        result.texCoord = transform.texCoord != Missing ? transform.texCoord : info.texCoord
        if result.texCoord >= MaxTexCoordSets
        {
            fail unsupportedError("glTF % reads texture coordinate set %, beyond the % sets imported", user, result.texCoord, MaxTexCoordSets)
        }

        result.transform.offset   = try vector2(transform.offset, {0, 0}, user, "texture offset")
        result.transform.scale    = try vector2(transform.scale, {1, 1}, user, "texture scale")
        result.transform.rotation = Angle.fromRadians(transform.rotation)
        deref texCoordSets        |= 1 << result.texCoord
        return result
    }

    mtd importMaterials()->Array!{Material} fail
        where ends .materialTexCoords
    {
        var result: #returntype
        for material, index in .document.materials
        {
            let user       = Format.toString("material %", index)
            let pbr        = ref material.pbrMetallicRoughness
            let extensions = ref material.extensions
            var sets: u32
            with var imported: Material
            {
                .name              = material.name
                .metallic          = pbr.metallicFactor
                .roughness         = pbr.roughnessFactor
                .normalScale       = material.normalTexture.scale
                .occlusionStrength = material.occlusionTexture.strength
                .alphaCutoff       = material.alphaCutoff
                .doubleSided       = material.doubleSided
                .baseColor         = try vector4(pbr.baseColorFactor, {1, 1, 1, 1}, user, "base color factor")
                .emissive          = try vector3(material.emissiveFactor, {0, 0, 0}, user, "emissive factor")
                .setTexture(.BaseColor, try me.textureRef(pbr.baseColorTexture, user, ref sets))
                .setTexture(.MetallicRoughness, try me.textureRef(pbr.metallicRoughnessTexture, user, ref sets))
                .setTexture(.Normal, try me.textureRef(material.normalTexture, user, ref sets))
                .setTexture(.Occlusion, try me.textureRef(material.occlusionTexture, user, ref sets))
                .setTexture(.Emissive, try me.textureRef(material.emissiveTexture, user, ref sets))
            }

            switch material.alphaMode.toString()
            {
            case "", "OPAQUE": break
            case "MASK":       imported.alphaMode = .Mask
            case "BLEND":      imported.alphaMode = .Blend
            default:           fail invalidError("glTF material % has the unknown alpha mode \"%\"", index, material.alphaMode)
            }

            // Every extension's defaults leave the core look unchanged, so an absent extension
            // reads as one with its defaults.
            imported.unlit = extensions.KHR_materials_unlit.present
            imported.emissiveStrength = extensions.KHR_materials_emissive_strength.emissiveStrength
            imported.ior   = extensions.KHR_materials_ior.ior

            let specular = ref extensions.KHR_materials_specular
            imported.specular.factor = specular.specularFactor
            imported.specular.color  = try vector3(specular.specularColorFactor, {1, 1, 1}, user, "specular color factor")
            imported.setTexture(.Specular, try .textureRef(specular.specularTexture, user, ref sets))
            imported.setTexture(.SpecularColor, try .textureRef(specular.specularColorTexture, user, ref sets))

            let clearcoat = ref extensions.KHR_materials_clearcoat
            imported.clearcoat.factor      = clearcoat.clearcoatFactor
            imported.clearcoat.roughness   = clearcoat.clearcoatRoughnessFactor
            imported.clearcoat.normalScale = clearcoat.clearcoatNormalTexture.scale
            imported.setTexture(.Clearcoat, try .textureRef(clearcoat.clearcoatTexture, user, ref sets))
            imported.setTexture(.ClearcoatRoughness, try .textureRef(clearcoat.clearcoatRoughnessTexture, user, ref sets))
            imported.setTexture(.ClearcoatNormal, try .textureRef(clearcoat.clearcoatNormalTexture, user, ref sets))

            let sheen = ref extensions.KHR_materials_sheen
            imported.sheen.color     = try vector3(sheen.sheenColorFactor, {0, 0, 0}, user, "sheen color factor")
            imported.sheen.roughness = sheen.sheenRoughnessFactor
            imported.setTexture(.SheenColor, try .textureRef(sheen.sheenColorTexture, user, ref sets))
            imported.setTexture(.SheenRoughness, try .textureRef(sheen.sheenRoughnessTexture, user, ref sets))

            let transmission = ref extensions.KHR_materials_transmission
            imported.transmission = transmission.transmissionFactor
            imported.setTexture(.Transmission, try .textureRef(transmission.transmissionTexture, user, ref sets))

            let volume = ref extensions.KHR_materials_volume
            imported.volume.thickness           = volume.thicknessFactor
            imported.volume.attenuationDistance = volume.attenuationDistance
            imported.volume.attenuationColor    = try vector3(volume.attenuationColor, {1, 1, 1}, user, "attenuation color")
            imported.setTexture(.Thickness, try .textureRef(volume.thicknessTexture, user, ref sets))

            let iridescence = ref extensions.KHR_materials_iridescence
            imported.iridescence.factor           = iridescence.iridescenceFactor
            imported.iridescence.ior              = iridescence.iridescenceIor
            imported.iridescence.thicknessMinimum = iridescence.iridescenceThicknessMinimum
            imported.iridescence.thicknessMaximum = iridescence.iridescenceThicknessMaximum
            imported.setTexture(.Iridescence, try .textureRef(iridescence.iridescenceTexture, user, ref sets))
            imported.setTexture(.IridescenceThickness, try .textureRef(iridescence.iridescenceThicknessTexture, user, ref sets))

            let anisotropy = ref extensions.KHR_materials_anisotropy
            imported.anisotropy.strength = anisotropy.anisotropyStrength
            imported.anisotropy.rotation = Angle.fromRadians(anisotropy.anisotropyRotation)
            imported.setTexture(.Anisotropy, try .textureRef(anisotropy.anisotropyTexture, user, ref sets))

            imported.dispersion = extensions.KHR_materials_dispersion.dispersion

            let diffuse        = ref extensions.KHR_materials_diffuse_transmission
            let directionality = extensions.PRISM_diffuse_transmission.directionality
            if not (directionality >= 0 and directionality <= 1)
            {
                fail invalidError("glTF % diffuse transmission directionality is outside [0, 1]", user)
            }

            imported.diffuseTransmission.directionality = directionality
            imported.diffuseTransmission.factor         = diffuse.diffuseTransmissionFactor
            imported.diffuseTransmission.color          = try vector3(diffuse.diffuseTransmissionColorFactor, {1, 1, 1}, user, "diffuse transmission color factor")
            imported.setTexture(.DiffuseTransmission, try .textureRef(diffuse.diffuseTransmissionTexture, user, ref sets))
            imported.setTexture(.DiffuseTransmissionColor, try .textureRef(diffuse.diffuseTransmissionColorTexture, user, ref sets))

            // It replaces the metallic-roughness core, which a file only gives for other readers.
            let glossiness = ref extensions.KHR_materials_pbrSpecularGlossiness
            if glossiness.present
            {
                try .applySpecularGlossiness(glossiness, ref imported, user, ref sets)
            }

            .materialTexCoords.add(sets)
            result.add(#move imported)
        }

        return result
    }

    mtd const importProjections(scene: *Scene) fail
    {
        let lighting = ref .document.extensions.PRISM_lighting
        for index in lighting.visibleEmissionOnly
        {
            if index >= scene.materials.count
            {
                fail invalidError("glTF visible emission references missing material %", index)
            }

            scene.materials[index].visibleEmissionOnly = true
        }

        for index in lighting.frontFaceShadow
        {
            if index >= scene.materials.count or scene.materials[index].doubleSided
            {
                fail invalidError("glTF front-face shadow needs a single-sided material at index %", index)
            }

            scene.materials[index].frontFaceShadow = true
        }

        for index in lighting.shadowless
        {
            if index >= scene.materials.count
            {
                fail invalidError("glTF shadowless material index % is out of range", index)
            }

            scene.materials[index].shadowless = true
        }

        if not lighting.exposure.isEmpty() or
           not lighting.colorGain.isEmpty() or
           lighting.saturation != 1 or
           not lighting.colorPower.isEmpty() or
           not lighting.filmCurve.isEmpty() or
           not lighting.shadows.isEmpty() or
           not lighting.localContrast.isEmpty()
        {
            scene.metering = try readMetering(lighting.exposure,
                                              lighting.colorGain,
                                              lighting.colorPower,
                                              lighting.filmCurve,
                                              lighting.shadows,
                                              lighting.localContrast,
                                              lighting.saturation)
        }

        for ref volume in lighting.meteringVolumes
        {
            let lo = try vector3(volume.min, {}, "PRISM_lighting", "min")
            let hi = try vector3(volume.max, {}, "PRISM_lighting", "max")
            if volume.min.isEmpty() or
               volume.max.isEmpty() or
               lo.x > hi.x or
               lo.y > hi.y or
               lo.z > hi.z or
               not Math.isFinite(lo.x + hi.x) or
               not Math.isFinite(lo.y + hi.y) or
               not Math.isFinite(lo.z + hi.z) or
               not Math.isFinite(volume.blend) or
               volume.blend < 0
            {
                fail invalidError("glTF metering volume needs ordered bounds and a nonnegative blend distance")
            }

            let meter = try readMetering(volume.exposure,
                                         volume.colorGain,
                                         volume.colorPower,
                                         volume.filmCurve,
                                         volume.shadows,
                                         volume.localContrast,
                                         volume.saturation)
            scene.meteringVolumes.add({bounds: {lo, hi}, blend: volume.blend, metering: meter})
        }

        let fog = lighting.fog
        if not Math.isFinite(fog.density) or
           fog.density < 0 or
           not Math.isFinite(fog.baseHeight) or
           not Math.isFinite(fog.heightFalloff) or
           fog.heightFalloff < 0 or
           not Math.isFinite(fog.maxDistance) or
           fog.maxDistance <= 0 or
           not Math.isFinite(fog.albedo) or
           fog.albedo < 0 or
           fog.albedo > 1 or
           not Math.isFinite(fog.anisotropy) or
           Math.abs(fog.anisotropy) > 0.95
        {
            fail invalidError("glTF height fog has an invalid density, height, distance or scattering parameter")
        }

        scene.fog = {density: fog.density, baseHeight: fog.baseHeight, heightFalloff: fog.heightFalloff,
                     albedo: fog.albedo, anisotropy: fog.anisotropy, maxDistance: fog.maxDistance, horizon: 0, noiseStrength: 0}
        if not lighting.scattering.isEmpty() and lighting.scattering.count != scene.lights.count
        {
            fail invalidError("glTF scattering scales must match the light count")
        }

        for scale, index in lighting.scattering
        {
            if scale < 0 or not Math.isFinite(scale)
            {
                fail invalidError("glTF light % needs a nonnegative scattering scale", index)
            }

            scene.lights[index].scatteringScale = scale
        }

        if not lighting.indirect.isEmpty() and lighting.indirect.count != scene.lights.count
        {
            fail invalidError("glTF indirect scales must match the light count")
        }

        for scale, index in lighting.indirect
        {
            if scale < 0 or not Math.isFinite(scale)
            {
                fail invalidError("glTF light % needs a nonnegative indirect scale", index)
            }

            scene.lights[index].indirectScale = scale
        }

        if not lighting.sky.isEmpty()
        {
            let sky = try vector3(lighting.sky, {}, "PRISM_lighting", "sky")
            if sky.x < 0 or sky.y < 0 or sky.z < 0
            {
                fail invalidError("glTF sky radiance cannot be negative")
            }

            scene.environment = Pixel.Image.create(64, 32, .RGBF32)
            let pixels = cast([*] f32, scene.environment.pixels.storage())
            for index in 64 * 32
            {
                pixels[index * 3]     = sky.x
                pixels[index * 3 + 1] = sky.y
                pixels[index * 3 + 2] = sky.z
            }
        }

        // The punctual fallback stores on-axis candela. A rectangle emits nits over its area.
        for rectangle in lighting.rectangles
        {
            let index = rectangle.light
            if index >= scene.lights.count or scene.lights[index].kind != .Point
            {
                fail invalidError("glTF rectangle needs a distinct point light, got %", index)
            }

            let area = rectangle.width * rectangle.height
            if rectangle.width <= 0 or
               rectangle.height <= 0 or
               not Math.isFinite(area) or
               area <= 0 or
               not Math.isFinite(scene.lights[index].intensity / area)
            {
                fail invalidError("glTF rectangle % needs positive finite dimensions", index)
            }

            if not Math.isFinite(rectangle.visibleFraction) or
               rectangle.visibleFraction < 0 or
               rectangle.visibleFraction > 1
            {
                fail invalidError("glTF rectangle % needs a visible fraction between zero and one", index)
            }

            with scene.lights[index]
            {
                .kind      = .Rect
                .width     = rectangle.width
                .height    = rectangle.height
                .intensity = .intensity / area * rectangle.visibleFraction
            }
        }

        if not lighting.sourceRadii.isEmpty() and lighting.sourceRadii.count != scene.lights.count
        {
            fail invalidError("glTF source radii must match the light count")
        }

        for radius, index in lighting.sourceRadii
        {
            let kind = scene.lights[index].kind
            if not Math.isFinite(radius) or
               radius < 0 or
               (radius > 0 and kind != .Point and kind != .Spot)
            {
                fail invalidError("glTF light % needs a nonnegative radius, zero for non-punctual sources", index)
            }

            scene.lights[index].radius = radius
        }

        for entry, index in .document.extensions.PRISM_decals.decals
        {
            if entry.material >= scene.materials.count or entry.matrix.count != 16
            {
                fail invalidError("glTF decal % needs a material and a box matrix", index)
            }

            var box: Matrix4x4
            for value, element in entry.matrix
            {
                box.m[element / 4, element % 4] = value
            }

            let det = box.determinant()
            if box.m[0, 3] != 0 or
               box.m[1, 3] != 0 or
               box.m[2, 3] != 0 or
               box.m[3, 3] != 1 or
               det == 0 or
               not Math.isFinite(det)
            {
                fail invalidError("glTF decal % needs an invertible affine box", index)
            }

            if not Math.isFinite(entry.facing) or entry.facing < 0 or entry.facing > 1
            {
                fail invalidError("glTF decal % needs a facing cosine between zero and one", index)
            }

            scene.decals.add({box, entry.material, entry.facing})
        }
    }

    mtd const importLights()->Array!{Light} fail
    {
        var result: #returntype
        for entry, index in .document.extensions.KHR_lights_punctual.lights
        {
            let user = Format.toString("light %", index)
            with var light: Light
            {
                .name           = entry.name
                .color          = try vector3(entry.color, {1, 1, 1}, user, "color")
                .intensity      = entry.intensity
                .range          = entry.range
                .innerConeAngle = Angle.fromRadians(entry.spot.innerConeAngle)
                .outerConeAngle = Angle.fromRadians(entry.spot.outerConeAngle)
            }

            switch entry.kind.toString()
            {
            case "directional": light.kind = .Directional
            case "point":       light.kind = .Point
            case "spot":        light.kind = .Spot
            default:            fail invalidError("glTF light % has the unknown type \"%\"", index, entry.kind)
            }

            if entry.range < 0 or entry.intensity < 0
            {
                fail invalidError("glTF light % has a negative range or intensity", index)
            }

            result.add(#move light)
        }

        return result
    }

    mtd const importCameras()->Array!{Camera} fail
    {
        var result: #returntype
        for entry, index in .document.cameras
        {
            var camera: Camera
            camera.name = entry.name
            let meter = ref entry.extensions.PRISM_lighting
            if not Math.isFinite(meter.compensation) or Math.abs(meter.compensation) > 32
            {
                fail invalidError("glTF camera % needs exposure compensation within 32 stops", index)
            }

            camera.metering.compensation = meter.compensation
            if not meter.exposureLimits.isEmpty()
            {
                let limits = meter.exposureLimits
                if limits.count != 2 or
                   not Math.isFinite(limits[0] + limits[1]) or
                   limits[0] > limits[1] or
                   limits[0] < -32 or
                   limits[1] > 32
                {
                    fail invalidError("glTF camera % needs two ordered exposure limits within 32 stops of EV zero", index)
                }

                camera.metering.overrideRange = true
                camera.metering.minEv100      = limits[0]
                camera.metering.maxEv100      = limits[1]
            }

            switch entry.kind.toString()
            {
            case "perspective":
                let perspective = ref entry.perspective
                if perspective.yfov <= 0 or
                   perspective.yfov >= Math.ConstF32.Pi or
                   perspective.znear <= 0 or
                   (perspective.zfar != 0 and perspective.zfar <= perspective.znear) or
                   perspective.aspectRatio < 0
                {
                    fail invalidError("glTF camera % has an invalid perspective projection", index)
                }

                camera.verticalFov = Angle.fromRadians(perspective.yfov)
                camera.aspect      = perspective.aspectRatio
                camera.nearPlane   = perspective.znear
                camera.farPlane    = perspective.zfar

            case "orthographic":
                let orthographic = ref entry.orthographic
                if orthographic.xmag == 0 or
                   orthographic.ymag == 0 or
                   orthographic.znear < 0 or
                   orthographic.zfar <= orthographic.znear
                {
                    fail invalidError("glTF camera % has an invalid orthographic projection", index)
                }

                camera.kind      = .Orthographic
                camera.xMagnify  = orthographic.xmag
                camera.yMagnify  = orthographic.ymag
                camera.nearPlane = orthographic.znear
                camera.farPlane  = orthographic.zfar

            default:
                fail invalidError("glTF camera % has the unknown type \"%\"", index, entry.kind)
            }

            result.add(#move camera)
        }

        return result
    }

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

            if node.camera != Missing and node.camera >= scene.cameras.count
            {
                fail invalidError("glTF node % refers to missing camera %", index, node.camera)
            }

            let light = node.extensions.KHR_lights_punctual.light
            if light != Missing and light >= scene.lights.count
            {
                fail invalidError("glTF node % refers to missing light %", index, light)
            }

            try .checkNodeDeformation(scene, cast(u32, index))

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
        for ref number in renumber
        {
            deref number = Missing
        }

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

        .sceneNodes = #move renumber
    }

    mtd importNode(index: u32)->Node fail
    {
        let node = ref .document.nodes[index]
        with var result: #returntype
        {
            .sourceIndex = index
            .name        = node.name
            .mesh        = node.mesh
            .camera      = node.camera
            .skin        = node.skin
            .weights     = node.mesh != Missing and me.markTargets[node.mesh] ? {} : node.weights
            .light       = node.extensions.KHR_lights_punctual.light
            .visible     = node.extensions.KHR_node_visibility.visible
            .children    = node.children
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

        let user = Format.toString("node %", index)
        result.translation = try vector3(node.translation, {0, 0, 0}, user, "translation")
        result.scale       = try vector3(node.scale, {1, 1, 1}, user, "scale")
        let rotation = try vector4(node.rotation, {0, 0, 0, 1}, user, "rotation")
        result.rotation = {rotation.x, rotation.y, rotation.z, rotation.w}

        result.instances = try .importInstances(index, user)
        return result
    }

    // Reads the `EXT_mesh_gpu_instancing` placements of node `index`.
    mtd importInstances(index: u32, user: string)->Array!{Transform3} fail
    {
        var result: #returntype
        let attributes = ref .document.nodes[index].extensions.EXT_mesh_gpu_instancing.attributes
        if attributes.translation == Missing and
           attributes.rotation == Missing and
           attributes.scale == Missing
        {
            return result
        }

        if .document.nodes[index].mesh == Missing
        {
            fail invalidError("glTF % has instances but no mesh", user)
        }

        // Instance attributes are float, or integers under KHR_mesh_quantization.
        let quantizedIntegers = .quantized ? Encoding.Normalized | Encoding.Integer : Encoding.None
        let rotationEncodings = Encoding.Float | Encoding.Snorm8 | Encoding.Snorm16
        var count = Swag.U64.Max

        // Checked against the limit of the import before the elements are built.
        func read(parser: *Parser, accessor: u32, name: string, components: u32, allowed: Encoding, count: *u64, user: string)->AccessorData fail
        {
            if accessor == Missing
            {
                return AccessorData{bytes: ""}
            }

            let shape = try parser.accessorShape(accessor, user)
            if not shape.isShaped(components, allowed)
            {
                fail invalidError("glTF accessor % holds instance % values of an invalid type", accessor, name)
            }

            if deref count != Swag.U64.Max and shape.count != deref count
            {
                fail invalidError("glTF % has instance attributes of different counts", user)
            }

            let limit = parser.options.maxInstances
            if shape.count > limit or parser.instanceCount > limit - shape.count
            {
                fail limitError("glTF scene exceeds the limit of % instances", limit)
            }

            deref count = shape.count
            return try parser.accessor(accessor, user)
        }

        let translations = try read(me, attributes.translation, "TRANSLATION", 3, .Float | quantizedIntegers, ref count, user)
        let rotations    = try read(me, attributes.rotation, "ROTATION", 4, rotationEncodings, ref count, user)
        let scales       = try read(me, attributes.scale, "SCALE", 3, .Float | quantizedIntegers, ref count, user)

        .instanceCount += count

        result.reserve(count)
        for instance in count
        {
            var placement = Transform3.Identity
            if attributes.translation != Missing
            {
                placement.position = translations.vector3(instance)
            }

            if attributes.scale != Missing
            {
                placement.scale = scales.vector3(instance)
            }

            if attributes.rotation != Missing
            {
                let rotation = rotations.vector4(instance)
                placement.rotation = {rotation.x, rotation.y, rotation.z, rotation.w}
            }

            result.add(placement)
        }

        return result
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

// Returns the image that texture extension `name` gives as a source, or `Missing`.
private func sourceOf(extensions: TextureExtensions, name: string)->u32
{
    switch name
    {
    case "KHR_texture_basisu": return extensions.KHR_texture_basisu.source
    case "EXT_texture_webp":   return extensions.EXT_texture_webp.source
    case "EXT_texture_avif":   return extensions.EXT_texture_avif.source
    case "MSFT_texture_dds":   return extensions.MSFT_texture_dds.source
    default: return Missing
    }
}

// Read a vector property of `user`: `fallback` when absent, its numbers when it has the arity.
private func vector2(values: Array!{f32}, fallback: Vector2, user, property: string)->Vector2 fail
{
    switch values.count
    {
    case 0:  return fallback
    case 2:  return {values[0], values[1]}
    default: fail invalidError("glTF % % needs 2 numbers", user, property)
    }
}

private func readMetering(exposure, colorGain, colorPower, filmCurve, shadows, localContrast: Array!{f32}, saturation: f32)->AutoExposure fail
{
    let ev   = try vector3(exposure, {-4, 16, 0}, "PRISM_lighting", "exposure")
    let gain = try vector3(colorGain, {1, 1, 1}, "PRISM_lighting", "colorGain")
    if not Math.isFinite(ev.x) or
       not Math.isFinite(ev.y) or
       not Math.isFinite(ev.z) or
       ev.x > ev.y or
       ev.x - ev.z < -32 or
       ev.y - ev.z > 32
    {
        fail invalidError("glTF metering needs ordered exposure limits within 32 stops of EV zero after compensation")
    }

    if not Math.isFinite(gain.x) or
       not Math.isFinite(gain.y) or
       not Math.isFinite(gain.z) or
       gain.x <= 0 or
       gain.y <= 0 or
       gain.z <= 0
    {
        fail invalidError("glTF metering needs three positive color gains")
    }

    if not Math.isFinite(saturation) or saturation < 0
    {
        fail invalidError("glTF metering needs nonnegative saturation")
    }

    let power = try vector3(colorPower, {1, 1, 1}, "PRISM_lighting", "colorPower")
    let film  = try vector3(filmCurve, {}, "PRISM_lighting", "filmCurve")
    if power.x <= 0 or power.y <= 0 or power.z <= 0 or not Math.isFinite(power.x + power.y + power.z)
    {
        fail invalidError("glTF metering needs three positive color exponents")
    }

    if not filmCurve.isEmpty() and
       (film.x <= 0 or
        film.y < 0 or
        film.y > 0.82 or
        film.z < 0.18 or
        film.z > 1 or
        not Math.isFinite(film.x + film.y + film.z))
    {
        fail invalidError("glTF film curve needs a positive slope, toe from zero to 0.82 and shoulder from 0.18 to one")
    }

    var meter = AutoExposure{enabled: true, minEv100: ev.x, maxEv100: ev.y, compensation: ev.z, colorGain: gain,
                             colorPower: power, filmCurve: film, saturation: saturation}
    if not localContrast.isEmpty()
    {
        let local = try vector3(localContrast, {}, "PRISM_lighting", "localContrast")
        if not Math.isFinite(local.x + local.y + local.z) or
           local.x < 0 or
           local.y < 0 or
           local.z <= 0 or
           local.x > 2 or
           local.y > 2 or
           local.z > 2
        {
            fail invalidError("glTF local contrast needs three scales from zero to two and positive detail")
        }

        meter.localContrast = local
    }

    if not shadows.isEmpty()
    {
        if shadows.count != 7
        {
            fail invalidError("glTF shadow correction needs a luminance limit, three gains and three exponents")
        }

        for value in shadows
        {
            if not Math.isFinite(value) or value <= 0 or value > 65504
            {
                fail invalidError("glTF shadow correction needs positive values up to 65504")
            }
        }

        meter.shadowRange = shadows[0]
        meter.shadowGain  = {shadows[1], shadows[2], shadows[3]}
        meter.shadowPower = {shadows[4], shadows[5], shadows[6]}
    }

    return meter
}

private func vector3(values: Array!{f32}, fallback: Vector3, user, property: string)->Vector3 fail
{
    switch values.count
    {
    case 0:  return fallback
    case 3:  return {values[0], values[1], values[2]}
    default: fail invalidError("glTF % % needs 3 numbers", user, property)
    }
}

private func vector4(values: Array!{f32}, fallback: Vector4, user, property: string)->Vector4 fail
{
    switch values.count
    {
    case 0:  return fallback
    case 4:  return {values[0], values[1], values[2], values[3]}
    default: fail invalidError("glTF % % needs 4 numbers", user, property)
    }
}

private const Ktx2Identifier: [12] u8 = [0xAB, 0x4B, 0x54, 0x58, 0x20, 0x32, 0x30, 0xBB, 0x0D, 0x0A, 0x1A, 0x0A]

// Keeps the authored RGBA8 tail. Level zero already lives in Scene.images.
func texelMipTail(bytes: [..] const u8, options: Pixel.DecodeOptions)->CompressedImage
{
    if bytes.count < Ktx2Identifier.count or Memory.compare(bytes.buffer, Ktx2Identifier.buffer, Ktx2Identifier.count) != 0
    {
        return {}
    }

    let mips = catch Pixel.Ktx2Levels.parse(bytes) { return {} }
    const Rgba8Unorm = 37
    const Rgba8Srgb  = 43
    if (mips.vkFormat != Rgba8Unorm and mips.vkFormat != Rgba8Srgb) or
       mips.levelCount < 2 or
       (Math.max(mips.width, mips.height) >> (mips.levelCount - 1)) == 0
    {
        return {}
    }

    var result = CompressedImage{format: .Rgba8, width: mips.width, height: mips.height, levels: mips.levelCount}
    for level in 1 until mips.levelCount
    {
        let range = mips.range(level)
        if range.offset > bytes.count or range.size > bytes.count - range.offset
        {
            return {}
        }

        let image  = catch mips.decodeLevel(bytes, level, bytes[range.offset until range.offset + range.size], options) { return {} }
        var pixels = image.convertedSamplesTo(.RGBA8)
        pixels.flip()
        result.blocks.add(pixels.pixels.toSlice())
    }

    return result
}

// Returns the GPU blocks of the KTX2 or DDS image `bytes`: every level, largest first, first row
// at the top. Universal KTX2 textures are transcoded to `compression`; textures stored as blocks
// keep theirs. The result has no levels when `compression` is `None`, or when the image is not one
// 2D texture of a block format the device contract knows.
func blockImage(bytes: [..] const u8, compression: TextureCompression, options: Pixel.DecodeOptions)->CompressedImage
{
    const DdsIdentifier: [4] u8 = [0x44, 0x44, 0x53, 0x20]
    var result: #returntype
    if compression == .None or bytes.count < 12
    {
        return result
    }

    var name = "image.ktx2"
    if Memory.compare(bytes.buffer, DdsIdentifier.buffer, 4) == 0
    {
        name = "image.dds"
    }
    else if Memory.compare(bytes.buffer, Ktx2Identifier.buffer, 12) != 0
    {
        return result
    }

    var readOptions = options
    readOptions.transcodeTarget = transcodeTargetOf(compression)

    let reader = catch Pixel.ImageReader.decode(name, bytes, readOptions) { return {} }
    var blocks: Array!{u8}
    var format = TextureFormat.Bc7
    for frame, level in reader.info.frames
    {
        // Only the levels of one 2D image, each half the size of the one before.
        let width  = Math.max(cast(u32, reader.info.frames[0].width) >> cast(u32, level), 1)
        let height = Math.max(cast(u32, reader.info.frames[0].height) >> cast(u32, level), 1)
        if frame.level != level or
           frame.layer or
           frame.face or
           frame.depthSlice or
           cast(u32, frame.width) != width or
           cast(u32, frame.height) != height
        {
            return {}
        }

        var source      = catch reader.readCompressedTexture(cast(u32, level)) { return {} }
        let levelFormat = blockFormatOf(source.format)

        if not source.turnTopDown() or (level and levelFormat != format)
        {
            return {}
        }

        format = levelFormat
        blocks.add(source.data())
    }

    if not blocks.count
    {
        return {}
    }

    result.format = format
    result.width  = cast(u32, reader.info.frames[0].width)
    result.height = cast(u32, reader.info.frames[0].height)
    result.levels = cast(u32, reader.info.frames.count)
    result.blocks = #move blocks
    return result
}
