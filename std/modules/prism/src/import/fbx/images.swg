#global namespace Fbx

using Core, Core.Math

// How the pixels of a source image reach the scene.
enum ImageUse
{
    AsStored
    Opacity           // One channel, the luminance of the source.
    HeightNormals     // Tangent-space normals of a height map.
}

// Reads the images textures refer to, each once per use, and builds the scene textures.
//
// An image that is missing, unreadable, or beyond the limits yields no texture, which leaves the
// material its scalar values.
struct ImageStore
{
    graph:         *const ObjectGraph
    scene:         *Scene
    baseDirectory: maybe string
    options:       ImportOptions
    loadedBytes:   u64
    decodes:       *ImageDecodes     // Images decoded ahead.
    indices:       HashTable!{String, u32}     // Scene image of each source and use, or `NoImage`.
    packed:        HashTable!{String, PackedTexture}     // Combined image of each pair of sources.
    samplers:      [4] u32 = [NoSampler, NoSampler, NoSampler, NoSampler]     // By clamped axes: U in bit 0, V in bit 1.
}

// A metalness and a roughness image packed in one.
struct PackedTexture
{
    reference:    TextureRef
    image:        u32 = NoImage
    hasMetalness: bool
    hasRoughness: bool
}

// Where the encoded bytes of an image are.
private struct ImageSource
{
    video: u32 = Missing     // Object embedding the bytes, or `Missing` when `path` holds them.
    path:  String
}

// The encoded and decoded forms of an image.
private struct ImageContent
{
    bytes:     Array!{u8}     // Kept only for a scene that also wants the blocks of the image.
    byteCount: u64            // Bytes read from a file of its own.
    image:     Pixel.Image
}

// An image being decoded.
#[Swag.NoCopy]
private struct ImageDecode
{
    source:  ImageSource
    content: ImageContent
    group:   Swag.TaskGroup
}

// Decodes the images of a scene on other threads while its meshes are built.
//
// The store still takes them one after the other, in the order a single thread would, so the scene
// does not depend on which one is ready first. What the store does not find here, it decodes itself.
#[Swag.NoCopy]
struct ImageDecodes
{
    items: Array!{ImageDecode}
    known: HashTable!{String, u32}     // Item of each source not taken yet.
}

private impl ImageSource
{
    mtd const isPresent()->bool => .video != Missing or not .path.isEmpty()
    mtd const key()->String     => .video != Missing ? Format.toString("embedded %", .video) : .path
}

impl ImageStore
{
    // Starts to decode the images of `textures`, which are texture objects.
    mtd decodeAhead(textures: Array!{u32})
        where ends any ImageDecodes.items
    {
        if Swag.workerCount() < 2
        {
            return
        }

        // The jobs hold the address of their item, so list the items first.
        for texture in textures
        {
            let source = .sourceOf(texture)
            let isFile = source.video == Missing
            if not source.isPresent() or
               (isFile and .options.deferImageFiles) or
               .decodes.known.contains(source.key())
            {
                continue
            }

            .decodes.known.add(source.key(), cast(u32, .decodes.items.count))
            .decodes.items.add({source: source})
        }

        let store = me
        for ref item in .decodes.items
        {
            item.group.spawn(func|store, item|()
            {
                if not Swag.isCancelled()
                {
                    item.content = store.contentOf(item.source, store.options.maxInputBytes)
                }
            })
        }
    }

    // Returns the texture of object `texture`, which can be `Missing`, or an absent reference.
    mtd load(texture: u32, use: ImageUse)->TextureRef
    {
        let source = .sourceOf(texture)
        if Swag.isCancelled() or not source.isPresent()
        {
            .noteUnreadable(texture)
            return {}
        }

        let key   = Format.toString("% %", cast(u32, use), source.key())
        let found = .indices.tryFind(key)
        var image: u32
        if found
        {
            image = found.value
        }
        else
        {
            image = .loadImage(source, use)
            .indices.add(key, image)
        }

        if image == NoImage
        {
            .noteUnreadable(texture)
        }

        return .reference(texture, image)
    }

    // Returns one texture with the roughness of `roughness` in green and the metalness of
    // `metalness` in blue. Either can be `Missing`; a channel without an image reads one. `curve`
    // gives the roughness from the values of its image.
    mtd loadMetallicRoughness(metalness, roughness: u32, curve: ScalarCurve)->PackedTexture
    {
        let metalSource = .sourceOf(metalness)
        let roughSource = .sourceOf(roughness)
        if Swag.isCancelled() or (not metalSource.isPresent() and not roughSource.isPresent())
        {
            .noteUnreadable(metalness)
            .noteUnreadable(roughness)
            return {}
        }

        let key    = Format.toString("metal % % % % %", metalSource.key(), curve.offset, curve.scale, curve.exponent, roughSource.key())
        let found  = .packed.tryFind(key)
        var result = found ? found.value : .pack(metalSource, roughSource, curve)
        if not found
        {
            .packed.add(key, result)
        }

        if not result.hasMetalness
        {
            .noteUnreadable(metalness)
        }

        if not result.hasRoughness
        {
            .noteUnreadable(roughness)
        }

        result.reference = .reference(result.hasRoughness ? roughness : metalness, result.image)
        return result
    }

    // Says that the image of texture object `texture`, which can be `Missing`, is missing, damaged
    // or over the limits.
    private mtd noteUnreadable(texture: u32)
        where ends .scene.ignoredExtensions
    {
        if texture == Missing or Swag.isCancelled()
        {
            return
        }

        // The path the file states says which image to restore.
        let graph = .graph
        var name  = graph.nameOf(texture)
        for member in ["RelativeFilename", "FileName", "Filename"]
        {
            let stated = graph.document.text(graph.member(texture, member))
            if stated.count
            {
                name = localPath(lastSegment(stated)).toString()
                break
            }
        }

        .scene.noteIgnored(Format.toString("FBX texture '%' that cannot be read", name))
    }

    // Reports whether two texture objects read the same image.
    mtd const isSameImage(a, b: u32)->bool
    {
        let source = .sourceOf(a)
        return source.isPresent() and source.key() == .sourceOf(b).key()
    }

    // Returns where the image of texture object `texture` is stored.
    private mtd const sourceOf(texture: u32)->ImageSource
    {
        if texture == Missing
        {
            return {}
        }

        let graph    = .graph
        let document = graph.document
        let video    = graph.childOf(texture, .Video)
        if video != Missing
        {
            let content = document.value(graph.member(video, "Content"))
            if content and content.data.count
            {
                return {video: video}
            }
        }

        // The stored paths come from the machine that wrote the file. Follow the relative one
        // while it stays next to the document, else look for the file name alone.
        if let directory = .baseDirectory
        {
            for owner in [texture, video] where owner != Missing
            {
                for name in ["RelativeFilename", "FileName", "Filename"]
                {
                    let stated = document.text(graph.member(owner, name))
                    for path in [localPath(stated), localPath(lastSegment(stated))] where not path.isEmpty()
                    {
                        let file = Path.combine(directory, path.toString())
                        if File.exists(file)
                        {
                            return {path: file}
                        }
                    }
                }
            }
        }

        return {}
    }

    // Returns the image of `source`, not valid when it cannot be read.
    private mtd read(source: ImageSource)->ImageContent
    {
        let limit = .options.maxInputBytes - .loadedBytes
        var result: #returntype
        if let ahead = .decodes.known.tryFind(source.key())
        {
            // A second use of the image decodes it again.
            let item = ref .decodes.items[ahead.value]
            .decodes.known.remove(source.key())
            item.group.wait()
            result = #move item.content
            if result.byteCount > limit
            {
                return {}
            }
        }
        else
        {
            result = .contentOf(source, limit)
        }

        .loadedBytes += result.byteCount
        return result
    }

    // Reads and decodes `source`, whose file can hold at most `limit` bytes.
    private mtd const contentOf(source: ImageSource, limit: u64)->ImageContent
    {
        var bytes  = .readBytes(source, limit)
        var result = ImageContent{image: .decode(bytes.toSlice(), source.path)}
        result.byteCount = source.video == Missing ? bytes.count : 0
        if .options.textureCompression != .None
        {
            result.bytes = #move bytes
        }

        return result
    }

    // Returns the encoded bytes of `source`, empty when they cannot be read.
    private mtd const readBytes(source: ImageSource, limit: u64)->Array!{u8}
    {
        if source.video == Missing
        {
            return catch File.readAllBytes(source.path, limit) { return {} }
        }

        // Binary files hold the bytes, ASCII files their Base64 text cut in quoted pieces.
        let document = .graph.document
        let content  = .graph.member(source.video, "Content")
        let first    = unwrap document.value(content)
        var bytes: #returntype
        if first.kind == .Bytes
        {
            bytes.add(first.data)
            return bytes
        }

        var text: String
        for piece in document.elements[content].valueCount
        {
            text += document.text(content, piece)
        }

        bytes = catch Base64.decode(text) { return {} }
        return bytes
    }

    private mtd const decodeOptions()->Pixel.DecodeOptions
    {
        return {maxInputBytes: .options.maxInputBytes,
                maxPixels: .options.maxImagePixels,
                maxDecodedBytes: .options.maxImageBytes}
    }

    // Returns the decoded image of `source`, not valid when it cannot be read.
    private mtd const decode(bytes: [..] const u8, path: string)->Pixel.Image
    {
        if not bytes.count
        {
            return {}
        }

        // The content selects the codec, and the extension helps with formats that have no signature.
        return catch decodeTexels(path, bytes, .decodeOptions()) { return {} }
    }

    // Adds the image of `source` to the scene, and returns its index or `NoImage`.
    private mtd loadImage(source: ImageSource, use: ImageUse)->u32
    {
        let index = cast(u32, .scene.images.count)
        if .options.deferImageFiles and use == .AsStored and source.video == Missing
        {
            let info = catch File.info(source.path) { return NoImage }
            if not info.size or info.isDirectory()
            {
                return NoImage
            }

            .scene.images.add({})
            .scene.imageFiles.add({path: source.path, size: info.size, modified: info.lastWriteTime})
            return index
        }

        var content = .read(source)
        var image   = #move content.image
        if not image.isValid()
        {
            return NoImage
        }

        if use != .AsStored
        {
            let format = use == .HeightNormals ? Pixel.PixelFormat.RGB8 : Pixel.PixelFormat.Gray8
            let limits = .decodeOptions()
            catch limits.checkImage(image.width, image.height, format) { return NoImage }
            image = Obj.scalarImage(ref image, .Luminance)
            if use == .HeightNormals and image.isValid()
            {
                var map: Obj.MaterialMap
                image = Obj.normalImage(ref image, ref map)
            }

            return .addDerived(#move image)
        }

        .scene.images.add(#move image)
        if .options.deferImageFiles
        {
            .scene.imageFiles.add({})
        }
        else if .options.textureCompression != .None
        {
            .scene.compressedImages.add(Gltf.blockImage(content.bytes.toSlice(), .options.textureCompression, .decodeOptions()))
        }

        return index
    }

    // Adds an image computed at import, which no file stores.
    private mtd addDerived(image: #move Pixel.Image)->u32
    {
        if not image.isValid()
        {
            return NoImage
        }

        .scene.images.add(#move image)
        if .options.deferImageFiles
        {
            .scene.imageFiles.add({})
        }
        else if .options.textureCompression != .None
        {
            .scene.compressedImages.add({})
        }

        return cast(u32, .scene.images.count - 1)
    }

    // Packs two gray images in the channels glTF reads, at the size of the larger one.
    private mtd pack(metalSource, roughSource: ImageSource, curve: ScalarCurve)->PackedTexture
    {
        func load(store: *ImageStore, source: ImageSource)->Pixel.Image
        {
            if not source.isPresent()
            {
                return {}
            }

            var content = store.read(source)
            return #move content.image
        }

        let metal = load(me, metalSource)
        let rough = load(me, roughSource)
        var image = packMetallicRoughness({image: ref metal, channel: .Red}, {ref rough, .Red, curve}, .decodeOptions())
        return {image: .addDerived(#move image), hasMetalness: metal.isValid(), hasRoughness: rough.isValid()}
    }

    // Returns a reference to `image` with the wrapping and placement of texture object `texture`.
    private mtd reference(texture, image: u32)->TextureRef
    {
        if image == NoImage
        {
            return {}
        }

        let clampU = .graph.integerProperty(texture, "WrapModeU", 0) == 1
        let clampV = .graph.integerProperty(texture, "WrapModeV", 0) == 1
        let wrap   = (clampU ? 1_u32 : 0) | (clampV ? 2_u32 : 0)
        let scene  = .scene
        if wrap and .samplers[wrap] == NoSampler
        {
            .samplers[wrap] = cast(u32, scene.samplers.count)
            scene.samplers.add({wrapS: clampU ? TextureWrap.ClampToEdge : TextureWrap.Repeat,
                                wrapT: clampV ? TextureWrap.ClampToEdge : TextureWrap.Repeat})
        }

        let sampler   = .samplers[wrap]
        let transform = placement(.graph, texture)
        for existing, index in scene.textures where existing.image == image and existing.sampler == sampler
        {
            return {texture: cast(u32, index), transform: transform}
        }

        scene.textures.add({name: .graph.nameOf(texture), image: image, sampler: sampler})
        return {texture: cast(u32, scene.textures.count - 1), transform: transform}
    }
}

// Returns how the coordinates of a mesh map to those of texture object `texture`.
//
// The file places the image over the surface: translated, turned and scaled in bottom-origin
// coordinates. Reading a texel applies the inverse, here in Prism's top-origin coordinates. That turns
// before it scales, the reverse of [[Prism.TextureTransform]], so an uneven scale adds a skew.
private func placement(graph: *const ObjectGraph, texture: u32)->TextureTransform
{
    let offset = graph.vectorProperty(texture, "Translation")
    let scale  = graph.vectorProperty(texture, "Scaling", {1, 1, 1})
    if scale.x == 0 or scale.y == 0
    {
        return {}
    }

    // The usual quarter turns stay exact.
    let degrees  = graph.vectorProperty(texture, "Rotation").z
    let isSquare = Math.round(degrees / 90) * 90 == degrees
    let turn     = Math.toRadians(degrees)
    let sine     = isSquare ? Math.round(Math.sin(turn)) : Math.sin(turn)
    let cosine   = isSquare ? Math.round(Math.cos(turn)) : Math.cos(turn)
    let top      = 1 - offset.y
    var result   = TextureTransform.ofAxes(cosine / scale.x, -sine / scale.x, sine / scale.y, cosine / scale.y)
    result.offset = {(sine * top - cosine * offset.x) / scale.x,
                     1 - (sine * offset.x + cosine * top) / scale.y}
    return result
}

private func lastSegment(path: string)->string
{
    var start = 0_u64
    for index in path.count where path[index] == '/' or path[index] == '\\'
    {
        start = index + 1
    }

    return path[start to]
}

// Returns `path` with forward slashes, or an empty string when it can leave the directory of the
// document.
private func localPath(path: string)->String
{
    var result: #returntype
    if Utf8.isValid(path)
    {
        discard Path.resolveContained(ref result, path)
    }

    return result
}
