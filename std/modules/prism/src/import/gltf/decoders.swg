#global public
#global namespace Gltf

using Core

/*
Decoders plug compressed geometry and texture formats into the glTF importer.

The importer reads the JSON of every extension it knows and validates the bytes it names; a
decoder only turns those bytes into plain data. Three families exist, one interface each:

| Interface | Extensions | Decodes |
| --- | --- | --- |
| [[Prism.Gltf.IBufferViewDecoder]] | `EXT_meshopt_compression`, `KHR_meshopt_compression` | A compressed buffer view into its plain bytes |
| [[Prism.Gltf.IImageDecoder]] | `KHR_texture_basisu`, `EXT_texture_webp`, `EXT_texture_avif`, `MSFT_texture_dds` | The image a texture extension names |
| [[Prism.Gltf.IPrimitiveDecoder]] | `KHR_draco_mesh_compression` | A compressed primitive into its index and attribute arrays |

[[Prism.Gltf.registerDecoder]] registers a type under every family it implements. A file that
requires an extension then imports when a decoder for it is registered, and fails otherwise. An
optional extension without a decoder is listed in [[Prism.Scene.ignoredExtensions]] and its
fallback data is read. Some extensions are read without a registered decoder: both meshopt
extensions by [[Prism.Meshopt.decode]], `KHR_draco_mesh_compression` by
[[Prism.Draco.GltfDecoder]], and `KHR_texture_basisu`, `EXT_texture_webp` and
`MSFT_texture_dds` by [[Pixel.Image.decode]]. A registered decoder replaces the built-in one.

Decoders are called with no instance behind them, so they must not read their own state. Buffer
view and primitive decoders run on the thread that imports, except for the primitives left in
their files ([[Prism.ImportOptions.deferMeshBuffers]]): those are decoded later on streaming
workers, several at once, by the decoders registered when the scene was imported. Image decoders run in parallel jobs
of the import, several at once, so [[Prism.Gltf.IImageDecoder.decodeImage]] must be safe to call
concurrently. Registration updates a shared registry and is not synchronized with a concurrent
import.
*/

// Parameters of a compressed buffer view, as the meshopt extensions describe it.
struct CompressedView
{
    public
    {
        byteStride: u64        // Bytes per element of the decoded view.
        count:      u64        // Elements in the decoded view.
        mode:       string     // Compression mode, such as `ATTRIBUTES`, `TRIANGLES` or `INDICES`.
        filter:     string     // Filter applied after decoding, such as `NONE` or `OCTAHEDRAL`; empty for none.
    }
}

// Decodes the compressed buffer views of one glTF extension.
interface IBufferViewDecoder
{
    // Returns the extension name the decoder implements, such as `EXT_meshopt_compression`.
    mtd extension()->string

    // Decodes `source` into exactly `view.byteStride * view.count` bytes.
    //
    // Fails when `source` is malformed. The importer checks the length of the result.
    mtd decodeView(source: [..] const u8, view: CompressedView)->Array!{u8} fail
}

// Decodes the images that one glTF texture extension names.
interface IImageDecoder
{
    // Returns the extension name the decoder implements, such as `KHR_texture_basisu`.
    mtd extension()->string

    // Decodes one complete image file held in `bytes`.
    //
    // `mimeType` is the type the document declares, possibly empty. The decoder honors the limits
    // of `options` and fails when the image is malformed or exceeds them.
    mtd decodeImage(bytes: [..] const u8, mimeType: string, options: Pixel.DecodeOptions)->Pixel.Image fail
}

// One attribute a compressed primitive must produce, laid out as its accessor declares.
struct AttributeRequest
{
    public
    {
        id:            u32     // Identifier of the attribute inside the compressed data.
        components:    u32     // Components per element: 1 to 4.
        componentType: u32     // glTF component type of each component, such as 5126 for float.
        count:         u64     // Elements expected.
    }
}

// The arrays a compressed primitive decodes to.
struct DecodedPrimitive
{
    public
    {
        indices:    Array!{u32}            // Three vertex indices per triangle.
        attributes: Array!{Array!{u8}}     // One tightly packed array per request, in request order.
    }
}

// Decodes the compressed primitives of one glTF extension.
interface IPrimitiveDecoder
{
    // Returns the extension name the decoder implements, such as `KHR_draco_mesh_compression`.
    mtd extension()->string

    // Decodes `source` into indices and the attributes of `requests`.
    //
    // Attribute `n` of the result holds `requests[n].count` elements of the requested component
    // type and count, tightly packed and little-endian. The importer checks every length and
    // index.
    mtd decodePrimitive(source: [..] const u8, requests: [..] const AttributeRequest)->DecodedPrimitive fail
}

// Registers `T` as the decoder of its extension in every decoder family it implements.
//
// `T` implements at least one of [[Prism.Gltf.IBufferViewDecoder]], [[Prism.Gltf.IImageDecoder]]
// and [[Prism.Gltf.IPrimitiveDecoder]], and its extension is one of those the family lists. A
// decoder registered later for the same extension replaces the earlier one.
func registerDecoder!{T}()
{
    registerDecoder!{T}(0)
}

// Registers a decoder with a geometry output compatibility version.
//
// Keep the version stable when the same fully scoped decoder type produces compatible geometry.
// Change it when its output changes. A zero version limits reuse of derived geometry to this
// registration. Each registration already in use by a deferred primitive keeps its own identity.
func registerDecoder!{T}(compatibilityVersion: u64)
{
    #assert(Reflection.hasInterface(#typeof(T), IBufferViewDecoder) or
            Reflection.hasInterface(#typeof(T), IImageDecoder) or
            Reflection.hasInterface(#typeof(T), IPrimitiveDecoder))
    registerDecoder(#typeof(T), compatibilityVersion)
}

// Registers the decoder type described by reflection, as [[Prism.Gltf.registerDecoder]] does.
func registerDecoder(type: *const Swag.TypeInfoStruct)
{
    registerDecoder(type, 0)
}

// Registers the reflected decoder with the same version contract as [[Prism.Gltf.registerDecoder]].
func registerDecoder(type: *const Swag.TypeInfoStruct, compatibilityVersion: u64)
{
    DecoderRegistry.register(type, compatibilityVersion)
}

// Removes every registration of the decoder type `T`.
func unregisterDecoder!{T}()
{
    unregisterDecoder(#typeof(T))
}

// Removes every registration of the decoder type described by reflection.
func unregisterDecoder(type: *const Swag.TypeInfoStruct)
{
    DecoderRegistry.unregister(type)
}

// The extensions whose JSON the importer reads for each decoder family.
internal const BufferViewExtensionNames: [2] string = ["EXT_meshopt_compression", "KHR_meshopt_compression"]
internal const ImageExtensionNames:      [4] string = ["KHR_texture_basisu", "EXT_texture_webp", "EXT_texture_avif", "MSFT_texture_dds"]
internal const PrimitiveExtensionNames:  [1] string = ["KHR_draco_mesh_compression"]

// Image source extensions that [[Pixel.Image.decode]] reads without a registered decoder.
internal const BuiltinImageExtensionNames: [3] string = ["KHR_texture_basisu", "EXT_texture_webp", "MSFT_texture_dds"]

// Decodes both meshopt extensions with [[Prism.Meshopt.decode]] when no decoder is registered;
// the EXT bitstream is the version 0 subset of the KHR one.
internal struct MeshoptViewDecoder {}

internal impl IBufferViewDecoder for MeshoptViewDecoder
{
    mtd impl extension()->string => "KHR_meshopt_compression"

    mtd impl decodeView(source: [..] const u8, view: CompressedView)->Array!{u8} fail
    {
        let encoding = Meshopt.Encoding{mode: try Meshopt.parseMode(view.mode),
                                        filter: try Meshopt.parseFilter(view.filter),
                                        count: view.count,
                                        byteStride: view.byteStride}
        return try Meshopt.decode(source, encoding)
    }
}

// Actual implementation and compatibility selected at import, including for delayed decoding.
internal struct DecoderSelection
{
    type:          maybe *const Swag.TypeInfoStruct
    version:       u64
    registration:  Guid128    // Unique per registration with no declared compatibility.
}

internal impl DecoderSelection
{
    mtd const implementation()->string => .type?.fullname orelse ""

    // A compact identity for in-process range and primitive sharing.
    mtd const identity(seed: u64)->u64
    {
        if not .type
        {
            return seed
        }

        let name = .implementation()
        let version: [1] u64 = [.version]
        let named = Hash.xxHash64(cast([..] const u8, name), seed)
        let bytes = Swag.makeSlice(cast([*] const u8, version.buffer), #sizeof(version))
        let versioned = Hash.xxHash64(bytes, named)
        return .version ? versioned : Hash.xxHash64(.registration.bytes, versioned)
    }

    // Write named parameters for a cook. The session-specific contribution prevents another
    // registration or process from restoring an unversioned decoder's pack.
    mtd const addTo(recipe: *Cook.Recipe, label: string)
    {
        if not .type
        {
            return
        }

        recipe.addParameter(label, cast([..] const u8, .implementation()))
        recipe.addNumber("decoder compatibility", .version)
        if not .version
        {
            recipe.addParameter("decoder registration", .registration.bytes)
        }
    }
}

internal struct DecoderEntry
{
    extension: string
    selected:  DecoderSelection
}

internal struct DecoderRegistry {}

internal impl DecoderRegistry
{
    // Nothing of a decoder is called under this lock.
    var lock: Swag.Mutex

    #[Swag.GuardedBy("lock")]
    var bufferViews: Array!{DecoderEntry}

    #[Swag.GuardedBy("lock")]
    var images: Array!{DecoderEntry}

    #[Swag.GuardedBy("lock")]
    var primitives: Array!{DecoderEntry}

    func register(type: *const Swag.TypeInfoStruct, compatibilityVersion: u64)
    {
        func store(entries: *Array!{DecoderEntry}, extension: string, names: [..] const string, selected: DecoderSelection)
        {
            Swag.assert(Slice.contains(names, extension), "the decoder's extension is not one the importer reads")
            Sync.scopedLock(ref lock)
            Memory.useProcessAllocator()
            for ref entry in deref entries where entry.extension == extension
            {
                entry.selected = selected
                return
            }

            entries.add({extension, selected})
        }

        var selected = DecoderSelection{type: type, version: compatibilityVersion}
        if not compatibilityVersion
        {
            selected.registration = Guid128.random()
        }

        if let decoder = Swag.makeInterface(null, type, IBufferViewDecoder)
        {
            store(ref bufferViews, decoder.extension(), BufferViewExtensionNames, selected)
        }

        if let decoder = Swag.makeInterface(null, type, IImageDecoder)
        {
            store(ref images, decoder.extension(), ImageExtensionNames, selected)
        }

        if let decoder = Swag.makeInterface(null, type, IPrimitiveDecoder)
        {
            store(ref primitives, decoder.extension(), PrimitiveExtensionNames, selected)
        }
    }

    func unregister(type: *const Swag.TypeInfoStruct)
    {
        func remove(entries: *Array!{DecoderEntry}, type: *const Swag.TypeInfoStruct)
        {
            var index = 0_u64
            while index < entries.count
            {
                if entries[index].selected.type == type
                {
                    entries.removeAt(index)
                }
                else
                {
                    index += 1
                }
            }
        }

        Sync.scopedLock(ref lock)
        remove(ref bufferViews, type)
        remove(ref images, type)
        remove(ref primitives, type)
    }

    func find(entries: *const Array!{DecoderEntry}, extension: string)->DecoderSelection
    {
        Sync.scopedLock(ref lock)
        for ref entry in deref entries where entry.extension == extension
        {
            return entry.selected
        }

        return {}
    }

    // Returns the registered buffer view implementation or the built-in decoder for the extension.
    func bufferViewSelection(extension: string)->DecoderSelection
    {
        let selected = find(ref bufferViews, extension)
        if selected.type
        {
            return selected
        }

        if Slice.contains(BufferViewExtensionNames, extension)
        {
            return {type: #typeof(MeshoptViewDecoder), version: 1}
        }

        return {}
    }

    func imageDecoder(extension: string)->maybe IImageDecoder
    {
        if let type = find(ref images, extension).type
        {
            return Swag.makeInterface(null, type, IImageDecoder)
        }

        return null
    }

    // Returns the registered primitive implementation or the built-in decoder for the extension.
    func primitiveSelection(extension: string)->DecoderSelection
    {
        let selected = find(ref primitives, extension)
        if selected.type
        {
            return selected
        }

        if Slice.contains(PrimitiveExtensionNames, extension)
        {
            return {type: #typeof(Draco.GltfDecoder), version: 1}
        }

        return {}
    }

    // Reports whether an extension of one of the families can be read.
    func canRead(extension: string)->bool
    {
        return find(ref bufferViews, extension).type != null or
               find(ref images, extension).type != null or
               find(ref primitives, extension).type != null or
               Slice.contains(BufferViewExtensionNames, extension) or
               Slice.contains(PrimitiveExtensionNames, extension) or
               Slice.contains(BuiltinImageExtensionNames, extension)
    }
}
