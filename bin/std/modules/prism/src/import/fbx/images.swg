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

private impl ImageSource
{
    mtd const isPresent()->bool => .video != Missing or not .path.isEmpty()
    mtd const key()->String     => .video != Missing ? Format.toString("embedded %", .video) : .path
}

impl ImageStore
{
    // Returns the texture of object `texture`, which can be `Missing`, or an absent reference.
    mtd load(texture: u32, use: ImageUse)->TextureRef
    {
        let source = .sourceOf(texture)
        if Swag.isCancelled() or not source.isPresent()
        {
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

        return .reference(texture, image)
    }

    // Returns one texture with the roughness of `roughness` in green and the metalness of
    // `metalness` in blue. Either can be `Missing`; a channel without an image reads one.
    mtd loadMetallicRoughness(metalness, roughness: u32)->PackedTexture
    {
        let metalSource = .sourceOf(metalness)
        let roughSource = .sourceOf(roughness)
        if Swag.isCancelled() or (not metalSource.isPresent() and not roughSource.isPresent())
        {
            return {}
        }

        let key    = Format.toString("metal % rough %", metalSource.key(), roughSource.key())
        let found  = .packed.tryFind(key)
        var result = found ? found.value : .pack(metalSource, roughSource)
        if not found
        {
            .packed.add(key, result)
        }

        result.reference = .reference(result.hasRoughness ? roughness : metalness, result.image)
        return result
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

    // Returns the encoded bytes of `source`, empty when they cannot be read.
    private mtd readBytes(source: ImageSource)->Array!{u8}
    {
        if source.video == Missing
        {
            var bytes = catch File.readAllBytes(source.path, .options.maxInputBytes - .loadedBytes) { return {} }
            .loadedBytes += bytes.count
            return bytes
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
    private mtd decode(bytes: [..] const u8, path: string)->Pixel.Image
    {
        if not bytes.count
        {
            return {}
        }

        // The content selects the codec, and the extension helps with formats that have no signature.
        if path.count
        {
            return catch Pixel.Image.decode(path, bytes, .decodeOptions()) { return {} }
        }

        return catch Pixel.Image.decode(bytes, .decodeOptions()) { return {} }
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

        let bytes = .readBytes(source)
        var image = .decode(bytes.toSlice(), source.path)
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
            .scene.compressedImages.add(Gltf.blockImage(bytes.toSlice(), .options.textureCompression, .decodeOptions()))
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
    private mtd pack(metalSource, roughSource: ImageSource)->PackedTexture
    {
        func load(store: *ImageStore, source: ImageSource)->Pixel.Image
        {
            if not source.isPresent()
            {
                return {}
            }

            let bytes = store.readBytes(source)
            return store.decode(bytes.toSlice(), source.path)
        }

        let metal  = load(me, metalSource)
        let rough  = load(me, roughSource)
        let width  = Math.max(metal.width, rough.width)
        let height = Math.max(metal.height, rough.height)
        let limits = .decodeOptions()
        if not metal.isValid() and not rough.isValid()
        {
            return {}
        }

        catch limits.checkImage(width, height, .RGB8) { return {} }
        var image = Pixel.Image.create(width, height, .RGB8)
        for y in height
        {
            if Swag.isCancelled()
            {
                return {}
            }

            // Rows are stored bottom up and pixels are read top down.
            let row = image.pixels.storage() + cast(u64, height - 1 - y) * cast(u64, image.rowStride)
            for x in width
            {
                func sample(image: *const Pixel.Image, x, y, width, height: s32)->u8
                {
                    if not image.isValid()
                    {
                        return 255
                    }

                    return image.pixelColor(cast(s32, cast(s64, x) * image.width / width),
                                            cast(s32, cast(s64, y) * image.height / height)).r
                }

                let pixel = row + cast(u64, x) * 3
                pixel[0] = 255
                pixel[1] = sample(ref rough, x, y, width, height)
                pixel[2] = sample(ref metal, x, y, width, height)
            }
        }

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
// coordinates. Reading a texel applies the inverse, here in Prism's top-origin coordinates. A turn
// combined with a non-uniform scale has no equivalent in [[Prism.TextureTransform]] and is ignored.
private func placement(graph: *const ObjectGraph, texture: u32)->TextureTransform
{
    let offset = graph.vectorProperty(texture, "Translation")
    let scale  = graph.vectorProperty(texture, "Scaling", {1, 1, 1})
    if scale.x == 0 or scale.y == 0
    {
        return {}
    }

    let degrees = scale.x == scale.y ? graph.vectorProperty(texture, "Rotation").z : 0_f32
    let sine    = Math.sin(Math.toRadians(degrees))
    let cosine  = Math.cos(Math.toRadians(degrees))
    let top     = 1 - offset.y
    var result: #returntype
    result.rotation = Angle.fromDegrees(-degrees)
    result.scale    = {1 / scale.x, 1 / scale.y}
    result.offset   = {(sine * top - cosine * offset.x) / scale.x,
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
    if not Utf8.isValid(path) or not Obj.isLocalFile(path)
    {
        return {}
    }

    var result: #returntype = path
    result.replace('\\', "/")
    return result
}
