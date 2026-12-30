#global public
#global namespace Gltf

using Core

/*
Imports glTF 2.0 scenes, the built-in [[Prism.ISceneImporter]] for `.gltf`, `.glb` and
`.vrm` files.

A `.gltf` document is JSON whose buffers and images are `data:` URIs or files next to it. A `.glb`
file packs the same JSON and one binary chunk in a single container. The two are told apart by
content. A `.vrm` avatar is a `.glb` file whose avatar data is among the extensions left out.

The importer reads the default scene, else the first scene, else every root node: the node
hierarchy with its transforms, cameras, punctual lights, instances and visibility; triangle
meshes with positions, normals, tangents, vertex colors and every texture coordinate set a
material reads; materials with every ratified material extension; textures with their samplers;
and images, decoded with [[Pixel.Image.decode]]. Triangle strips and fans become triangle lists;
primitives of points or lines become mark sets. Sparse accessors are applied and quantized attributes
are decoded to floats.
With [[Prism.ImportOptions.textureCompression]] set, each KTX2 or DDS image also keeps its block
chain in [[Prism.Scene.compressedImages]]: transcoded to that format for a universal texture, as
stored for BC, ASTC and ETC2 blocks.
RGBA8 KTX2 images also keep their authored reduced levels for eager uploads.

The importer reads these extensions itself: `KHR_materials_emissive_strength`, `_ior`,
`_specular`, `_clearcoat`, `_sheen`, `_transmission`, `_volume`, `_iridescence`, `_anisotropy`,
`_dispersion`, `_diffuse_transmission`, `_unlit` and `_variants`, `KHR_texture_transform`,
`KHR_lights_punctual`, `KHR_mesh_quantization`, `EXT_mesh_gpu_instancing`, `KHR_node_visibility`,
`KHR_animation_pointer`, `KHR_materials_pbrSpecularGlossiness`, `EXT_texture_webp`, `MSFT_texture_dds`, `KHR_texture_basisu`, `KHR_meshopt_compression`,
`EXT_meshopt_compression` and `KHR_draco_mesh_compression`. Other texture formats are read
through decoders registered with [[Prism.Gltf.registerDecoder]], which also replace the built-in
ones. Any other extension the document uses is listed in [[Prism.Scene.ignoredExtensions]], as are
joint sets beyond the fourth, the colors and texture coordinates of morph targets, and the morph
targets of points and lines.

The optional mesh extension `PRISM_mesh_wind` sets `branchBend` and `leafFlutter`, in mesh
units, for [[Prism.Mesh.wind]]. Both default to zero and must be finite and nonnegative.

The optional material extension `PRISM_diffuse_transmission.directionality` sets
[[Prism.DiffuseTransmissionParameters.directionality]] for `KHR_materials_diffuse_transmission`.
Files without it use Lambertian diffuse transmission. It has no effect on a material whose diffuse
transmission factor is zero.

Two optional Prism extensions live on the document. `PRISM_lighting.sky` is a constant linear
RGB radiance in nits. Each entry in `PRISM_lighting.rectangles` names a punctual point
`light` and its full `width` and `height` in meters. The point intensity is the on-axis
candela of the rectangle, which faces local -Z. Other readers keep the point fallback.
The optional `visibleFraction` scales the rectangle's radiance by the share of its emitting
area left uncovered by a fixed housing inside the shadow map's near plane. It ranges from
zero to one and defaults to one. Leave it at one for occlusion resolved by the renderer.
For automatic exposure, `exposure` gives minimum EV100, maximum EV100 and compensation in
stops (defaults to [-4, 16, 0]). Compensated limits must lie between -32 and 32 EV100.
`colorGain` gives three positive linear RGB multipliers (defaults to white). Either field
sets scene metering, as does a nonnegative `saturation` other than one. The view adds
its compensation and multiplies its gains and saturation. Each entry in `meteringVolumes`
supplies the same settings inside its world-space `min` and `max` corners. Optional
`blend` extends the transition outside the box in meters. Later entries take precedence.
Optional `colorPower` gives three positive exponents applied before gain and saturation. Optional `shadows` supplies a positive luminance limit, three RGB gains and
three positive exponents for dark colors, fading to the main correction at the limit.
Optional `localContrast` gives shadow, highlight and detail contrast about middle
gray when local exposure is enabled. Scales run from zero to two with positive detail.
Optional `filmCurve` replaces the neutral tone curve with a logarithmic film
response anchored at middle gray. It takes slope (positive), toe (0 to 0.82) and
shoulder (0.18 to 1). Explicit choices of other tone mappers take precedence.
On a camera, `PRISM_lighting.compensation` adds exposure in stops after scene volumes
and `exposureLimits` replaces their minimum and maximum EV100. Manual exposure ignores both.
The `visibleEmissionOnly` material indices mark fixture surfaces whose light is supplied
separately. Their emission stays visible to cameras and reflections. The `shadowless`
indices mark materials that transmit direct light regardless of camera opacity.
The `frontFaceShadow` indices restrict single-sided materials to faces oriented toward the light for shadows.
The optional `sourceRadii` array gives the emitting sphere radius in meters for each
point or spot light in file order. Zero keeps a punctual source and is required for
rectangles and directional lights.
The optional `indirect` array supplies a nonnegative bounce multiplier per light in file order.
The `scattering` array does the same for volumetric scattering. The optional `fog` object
sets `density`, `baseHeight`, `heightFalloff`, `albedo`, `anisotropy` and `maxDistance` in
the units of [[Prism.VolumetricFogSettings]]. The view controls fog quality and enablement.

`PRISM_decals.decals` lists [[Prism.Decal]] projections in paint order. Each has a
`material` index and a column-major affine `matrix` from the unit box to world space.
An optional `facing` cosine in (0, 1] fades coverage toward grazing incidence and excludes
back faces. Zero or omission retains two-sided depth fading.
Opaque lit surfaces receive the base color, metallic, roughness and normal maps in box UVs.

A specular-glossiness material keeps its reflectance as the specular color of a surface that is not
metallic, and its glossiness becomes a roughness image. It wins over the metallic-roughness values a
file gives beside it.

`KHR_animation_pointer` channels animate every property of [[Prism.AnimationPath]] that glTF has.
A channel that points to another property, or to an object the document lacks, is skipped, and the
extension is then listed in [[Prism.Scene.ignoredExtensions]].

A required extension that cannot be read reports `UnsupportedFormatError`; an index or a byte
range that does not hold, a cycle in the node graph, or a node with two parents reports
`InvalidFormatError`; a document beyond an [[Prism.ImportOptions]] limit reports `OverflowError`.
Every message names the faulty element, as in `glTF accessor 3 reads past the end of buffer view 1`.

External files must name files inside the base directory: a URI with a scheme, a root or a `..`
segment is refused.
*/
struct Importer {}

impl ISceneImporter for Importer
{
    mtd impl format()->SceneFormat => {"glTF 2.0 - GL Transmission Format", ".gltf;.glb;.vrm"}

    // A GLB container starts with its magic word. A JSON document opens an object and names
    // its `asset` early: exporters write it first, but only the head is searched.
    mtd impl matches(head: [..] const u8)->bool
    {
        if isGlb(head)
        {
            return true
        }

        for c, index in head where not Latin1.isSpace(c)
        {
            return c == '{' and Utf8.contains(head[index until head.count], "\"asset\"")
        }

        return false
    }

    mtd impl load(bytes: [..] const u8, baseDirectory: maybe string, options: ImportOptions)->Scene fail
        => try decodeMemory(bytes, baseDirectory, options)
}

internal func decodeMemory(bytes: [..] const u8, baseDirectory: maybe string, options: ImportOptions, mount: maybe *const SceneImportMount = null)->Scene fail
{
    if bytes.count > options.maxInputBytes
    {
        fail limitError("glTF input exceeds the limit of %", Format.byteSize(options.maxInputBytes))
    }

    var json = bytes
    var binary:      GlbRange
    var binaryChunk: [..] const u8 = ""
    if isGlb(bytes)
    {
        let layout = try readGlbLayout(bytes.count, func|bytes|(offset, destination)->bool
        {
            Memory.copy(destination.buffer, bytes.buffer + offset, destination.count)
            return true
        })
        json        = bytes[layout.json.offset until layout.json.offset + layout.json.size]
        binary      = layout.binary
        binaryChunk = bytes[binary.offset until binary.offset + binary.size]
    }

    with var parser: Parser
    {
        .options       = options
        .baseDirectory = baseDirectory
        .mount         = mount
        .binaryChunk   = binaryChunk
        .binary        = binary
        .loadedBytes   = bytes.count
    }

    parser.document = try readDocument(json)
    return try parser.run()
}

internal func loadGlbFile(stream: *File.FileStream, size: u64, directory: string, options: ImportOptions)->Scene fail
{
    return try loadGlbRanges(size, directory, options, func|stream|(offset, destination)->bool fail
    {
        return try stream.readExactAt(offset, destination)
    })
}

internal func loadGlbRanges(size: u64, directory: maybe string, options: ImportOptions, read: func||(u64, [..] u8)->bool fail, stampImages = true)->Scene fail
{
    let threshold = options.deferExternalAboveBytes
    let forceRanges = options.deferMeshBuffers or options.deferImageFiles or (directory != null and threshold != 0 and size > threshold)
    var glb = catch readGlbDocument(size, options.maxInputBytes, read) as error
    {
        // Preserve the eager byte-limit error when parsing cannot establish deferral.
        if not forceRanges and size > options.maxInputBytes
        {
            fail Errors.OverflowError{"file size exceeds the byte limit"}
        }

        fail error
    }

    with var parser: Parser
    {
        .document      = #move glb.document
        .options       = options
        .baseDirectory = directory
        .binary        = glb.layout.binary
        .glbRead       = read
        .loadedBytes   = glb.layout.json.size
    }

    var scene = try parser.run(size, stampImages)
    scene.limitDeferredImages(options)
    return #move scene
}

// The JSON and its reader can go away before we decide whether to read the binary payload.
private func readGlbDocument(size, maxInputBytes: u64, read: func||(u64, [..] u8)->bool fail)->struct {layout: GlbLayout, document: Document} fail
{
    let layout = try readGlbLayout(size, read)
    if layout.json.size > maxInputBytes
    {
        fail limitError("GLB JSON exceeds the limit of %", Format.byteSize(maxInputBytes))
    }

    var json: Array!{u8}
    json.resize(layout.json.size)
    let jsonSlice = json.toSlice()
    if not try read(layout.json.offset, jsonSlice)
    {
        fail invalidError("GLB JSON chunk is truncated")
    }

    var document = try readDocument(jsonSlice)
    return {layout, #move document}
}

private func readDocument(json: [..] const u8)->Document fail
{
    // The version alone, for a document whose other properties do not have the types of glTF 2.0.
    struct VersionEntry
    {
        asset: Asset
    }

    func versionOf(json: [..] const u8)->String
    {
        var decoder: Serialization.Decoder!{Serialization.Read.Json}
        let entry = catch decoder.readAll!{VersionEntry}(json) { return {} }
        defer Memory.delete(entry)
        return entry.asset.version
    }

    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    let decoded = catch decoder.readAll!{Document}(json) as e
    {
        // glTF 1.0 names its objects where 2.0 lists them.
        let version = versionOf(json)
        if not version.isEmpty() and not Utf8.startsWith(version, "2.")
        {
            fail unsupportedError("glTF version % is not supported", version)
        }

        fail invalidError("glTF JSON is malformed: %", Errors.message(e))
    }

    defer Memory.delete(decoded)
    return #move deref decoded
}
