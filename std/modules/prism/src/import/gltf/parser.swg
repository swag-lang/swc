#global namespace Gltf

using Core, Core.Math, Swag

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
func justifiedBytes(inputBytes: u64)->u64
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
}
