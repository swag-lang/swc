#global namespace Usd

using Core, Core.Math

// Bytes that the images made from others can take, in units of `ImportOptions.maxImageBytes`.
//
// One file can feed any number of materials, each asking for another mix of its channels, so
// the input budget does not bound them.
private const DerivedImageBudget = 8_u64

// Part of the name of a tiled texture that stands for the number of the tile.
private const UdimTag = "<UDIM>"

// Where one channel of a texture slot comes from: `texel[channel] * scale + offset`, or the
// constant `offset` without a source.
struct TexelTerm
{
    source:  u32 = NoImage     // Index in `TextureImages.sources`.
    channel: u8
    isSrgb:  bool     // Whether the texel is decoded to linear first.
    isUsed:  bool     // Whether the slot reads the channel.
    scale:   f32 = 1
    offset:  f32
}

// One image file of the stage.
struct SourceImage
{
    path:        String
    image:       Pixel.Image         // Decoded pixels, until the scene takes them.
    blocks:      CompressedImage     // GPU blocks of the file, when `ImportOptions.textureCompression` keeps them.
    file:        ImageFile           // Where a renderer streams the image from; its path is empty when it must be decoded.
    isLocated:   bool                // Whether `file` is known.
    sceneImage:  u32 = NoImage       // Index in `Scene.images` once a material reads the file as it is.
    isRead:      bool                // Whether reading it was tried.
    isMeasured:  bool                // Whether the two next fields are known.
    isOpaque:    bool                // Whether no texel has an alpha below one.
    isGrayscale: bool                // Whether the color channels of every texel are equal.
}

// Reads the images of a stage once each, and makes the ones whose channels or color space no
// texture slot reads as they are.
struct TextureImages
{
    builder:      *SceneBuilder
    sources:      Array!{SourceImage}
    indices:      HashTable!{String, u32}     // Index in `sources` by path.
    derived:      HashTable!{String, u32}     // Scene image by recipe, `NoImage` for one that failed.
    textures:     HashTable!{u64, u32}        // Scene texture by image and sampler.
    loadedBytes:  u64
    derivedBytes: u64
}

impl TextureImages
{
    // Returns the source of the file `path`, or `NoImage` when it cannot be read.
    mtd open(path: string)->u32
    {
        if not path.count
        {
            return NoImage
        }

        if let known = .indices.tryFind(path)
        {
            return .isAvailable(known.value) ? known.value : NoImage
        }

        let index = cast(u32, .sources.count)
        .sources.add(SourceImage{path: String.from(path)})
        .indices.add(path, index)
        return .isAvailable(index) ? index : NoImage
    }

    // Reports whether no texel of `source` is transparent.
    mtd isOpaque(source: u32)->bool
    {
        .measure(source)
        return .sources[source].isOpaque
    }

    // Reports whether the texels of `source` are decoded from sRGB when it is read as `space`. An
    // image without a color space holds what its slot does, except that wide samples are linear.
    mtd isSrgb(source: u32, space: SourceColorSpace, isColor: bool)->bool
    {
        switch space
        {
        case .Raw:
            return false

        case .Srgb:
            return true

        case .Auto:
            if not isColor or .isStreamed(source)
            {
                return isColor
            }

            let image = .pixels(source)
            return image == null or not image.pixelFormat.isFloat()
        }
    }

    // Returns the scene image whose channels are the used `terms`, or `NoImage`. A color slot
    // holds sRGB values in its first three channels.
    mtd imageFor(terms: [4] TexelTerm, isColor: bool)->u32
    {
        let plain = .plainSource(terms, isColor)
        if plain != NoImage
        {
            return .publish(plain)
        }

        var key = isColor ? String.from("color") : String.from("data")
        for term in terms
        {
            if term.isUsed
            {
                key.append(Format.toString(" % % % % %", term.source, term.channel, term.isSrgb, term.scale, term.offset))
            }
            else
            {
                key += " -"
            }
        }

        if let known = .derived.tryFind(key)
        {
            return known.value
        }

        let image = .bake(terms, isColor)
        .derived.add(key, image)
        return image
    }

    // Returns the scene texture that reads `image` with the given wrapping.
    mtd textureFor(image: u32, wrapS, wrapT: TextureWrap)->u32
    {
        let scene   = ref .builder.scene
        var sampler = NoSampler
        if wrapS != .Repeat or wrapT != .Repeat
        {
            for known, index in scene.samplers where known.wrapS == wrapS and known.wrapT == wrapT
            {
                sampler = cast(u32, index)
                break
            }

            if sampler == NoSampler
            {
                sampler = cast(u32, scene.samplers.count)
                scene.samplers.add(Sampler{wrapS: wrapS, wrapT: wrapT})
            }
        }

        let key = Math.make64(image, sampler)
        if let known = .textures.tryFind(key)
        {
            return known.value
        }

        let index = cast(u32, scene.textures.count)
        scene.textures.add({image: image, sampler: sampler})
        .textures.add(key, index)
        return index
    }
}

private impl TextureImages
{
    mtd const isDeferred()->bool => .builder.options.deferImageFiles

    // Returns the first tile of a tiled texture, the only one read, and other paths unchanged.
    mtd filePath(source: u32)->String
    {
        var path = .sources[source].path
        if path.contains(UdimTag)
        {
            .builder.ignore("USD texture tiles")
            path.replace(UdimTag, "1001")
        }

        return path
    }

    // Reports whether `source` can stay in its file: a plain one next to the document, not in a
    // package, that holds integers as every slot expects.
    mtd isStreamed(source: u32)->bool
    {
        let entry = ref .sources[source]
        if not entry.isLocated
        {
            entry.isLocated = true
            .locate(source)
        }

        return not entry.file.path.isEmpty()
    }

    mtd locate(source: u32)
    {
        let document = .builder.options.documentPath
        let path     = .filePath(source)
        if not .isDeferred() or
           not document.count or
           Path.isRooted(path) or
           path.contains("..") or
           path.contains("[") or
           Path.lowercaseExtension(document) == ".usdz"
        {
            return
        }

        let extension = Path.lowercaseExtension(path)
        switch extension.toString()
        {
        case ".png", ".jpg", ".jpeg", ".tga", ".bmp", ".webp", ".ktx2", ".dds": break
        default: return
        }

        let file = Path.combine(Path.directoryName(document), path)
        let info = catch File.info(file) { return; }
        if not info.size or info.isDirectory()
        {
            return
        }

        .sources[source].file = ImageFile{path: file, size: info.size, modified: info.lastWriteTime, ktx2: extension == ".ktx2"}
    }

    // Reports whether `source` can be used, reading it unless it can stay in its file.
    mtd isAvailable(source: u32)->bool
    {
        return .isStreamed(source) or .pixels(source) != null
    }

    // Returns the decoded pixels of `source`, or null when it cannot be read.
    mtd pixels(source: u32)->maybe *const Pixel.Image
    {
        let entry = ref .sources[source]
        if not entry.isRead
        {
            entry.isRead = true
            .decode(source)
        }

        if entry.image.isValid()
        {
            return ref entry.image
        }

        if entry.sceneImage != NoImage and .builder.scene.images[entry.sceneImage].isValid()
        {
            return ref .builder.scene.images[entry.sceneImage]
        }

        return null
    }

    // Decodes `source`, which stays empty when the file is missing, damaged or over the limits.
    mtd decode(source: u32)
    {
        let options = ref .builder.options
        if .loadedBytes >= options.maxInputBytes or Swag.isCancelled()
        {
            return
        }

        let path  = .filePath(source)
        let bytes = catch .builder.source.read(path) { return; }
        .loadedBytes += bytes.count
        if .loadedBytes > options.maxInputBytes
        {
            return
        }

        // A member of a package names its format by its own extension.
        let name   = path.endsWith("]") ? path[0 until path.count - 1] : path.toString()
        let limits = Pixel.DecodeOptions{maxInputBytes: options.maxInputBytes,
                                         maxPixels: options.maxImagePixels,
                                         maxDecodedBytes: options.maxImageBytes}
        .sources[source].image  = catch Pixel.Image.decode(name, bytes.toSlice(), limits) { return; }
        .sources[source].blocks = Gltf.blockImage(bytes.toSlice(), options.textureCompression, limits)
    }

    mtd measure(source: u32)
    {
        let entry = ref .sources[source]
        if entry.isMeasured
        {
            return
        }

        entry.isMeasured = true
        if .isStreamed(source) and (entry.path.endsWith(".jpg") or entry.path.endsWith(".jpeg"))
        {
            // JPEG has no alpha; only a gray one would gain from being read.
            entry.isOpaque = true
            return
        }

        let image = .pixels(source)
        if image == null
        {
            return
        }

        let isGray  = image.pixelFormat.isGrayscale()
        var opaque  = true
        var uniform = true
        for y in image.height
        {
            for x in image.width
            {
                let color = image.pixelColor(cast(s32, x), cast(s32, y))
                opaque  = opaque and color.a == 255
                uniform = uniform and color.r == color.g and color.g == color.b
            }

            if not opaque and not uniform
            {
                break
            }
        }

        entry.isOpaque    = opaque
        entry.isGrayscale = isGray or uniform

        // The scene leaves this image in its file, so its pixels are not kept either.
        if .isStreamed(source)
        {
            entry.image  = {}
            entry.isRead = false
        }
    }

    // Returns the source that every used term reads just as the slot does, or `NoImage`.
    mtd plainSource(terms: [4] TexelTerm, isColor: bool)->u32
    {
        var result = NoImage
        for term, index in terms where term.isUsed
        {
            if term.source == NoImage or
               term.scale != 1 or
               term.offset != 0 or
               (result != NoImage and result != term.source)
            {
                return NoImage
            }

            if index < 3 and term.isSrgb != isColor
            {
                return NoImage
            }

            result = term.source
            if term.channel == index
            {
                continue
            }

            // The color channels of a gray image are interchangeable.
            if term.channel == 3 or index == 3
            {
                return NoImage
            }

            .measure(term.source)
            if not .sources[term.source].isGrayscale
            {
                return NoImage
            }
        }

        return result
    }

    // Puts `source` in the scene as it is.
    mtd publish(source: u32)->u32
    {
        let entry = ref .sources[source]
        if entry.sceneImage != NoImage
        {
            return entry.sceneImage
        }

        entry.sceneImage = cast(u32, .builder.scene.images.count)
        if .isStreamed(source)
        {
            .addImage({}, {})
            .builder.scene.imageFiles[entry.sceneImage] = entry.file
            return entry.sceneImage
        }

        .addImage(#move entry.image, #move entry.blocks)
        return entry.sceneImage
    }

    mtd addImage(image: #move Pixel.Image, blocks: #move CompressedImage)
    {
        .builder.scene.images.add(#move image)
        if .builder.options.textureCompression != .None
        {
            .builder.scene.compressedImages.add(#move blocks)
        }

        if .isDeferred()
        {
            .builder.scene.imageFiles.add({})
        }
    }

    // Makes an image from the used terms, as large as the largest of its sources; smaller ones
    // are read at their nearest texel.
    mtd bake(terms: [4] TexelTerm, isColor: bool)->u32
    {
        // Hold every source before taking a pointer to any: reading one moves the others.
        var width  = 0_s32
        var height = 0_s32
        for term in terms where term.isUsed and term.source != NoImage
        {
            let image = .pixels(term.source)
            if image == null
            {
                return NoImage
            }

            width  = Math.max(width, image.width)
            height = Math.max(height, image.height)
        }

        if not width or not height
        {
            return NoImage
        }

        let hasAlpha      = terms[3].isUsed and (terms[3].source != NoImage or terms[3].offset != 1)
        let channels: u64 = hasAlpha ? 4 : (terms[1].isUsed or terms[2].isUsed ? 3 : 1)
        let format        = channels == 4 ? Pixel.PixelFormat.RGBA8 : (channels == 3 ? Pixel.PixelFormat.RGB8 : Pixel.PixelFormat.Gray8)
        let bytes         = cast(u64, width) * cast(u64, height) * channels
        let limit         = .builder.options.maxImageBytes
        if bytes > limit or
           cast(u64, width) * cast(u64, height) > .builder.options.maxImagePixels or
           .derivedBytes / DerivedImageBudget + bytes / DerivedImageBudget > limit
        {
            return NoImage
        }

        .derivedBytes += bytes
        var result = Pixel.Image.create(width, height, format)
        for channel in channels
        {
            let term   = ref terms[channel]
            let encode = isColor and channel < 3
            if term.isUsed and term.source != NoImage
            {
                .bakeChannel(ref result, term, channel, channels, encode)
                continue
            }

            let value  = term.isUsed ? quantized(term.offset, encode) : 255_u8
            let target = result.pixels.storage() + channel
            for texel in cast(u64, width) * cast(u64, height)
            {
                target[texel * channels] = value
            }
        }

        if Swag.isCancelled()
        {
            return NoImage
        }

        let index = cast(u32, .builder.scene.images.count)
        .addImage(#move result, {})
        return index
    }

    // Writes channel `channel` of `target`, whose texels take `stride` bytes, from its term.
    mtd bakeChannel(target: *Pixel.Image, term: *const TexelTerm, channel, stride: u64, encode: bool)
    {
        let source  = unwrap .pixels(term.source)
        let columns = cast(u64, target.width)
        let rows    = cast(u64, target.height)

        // Eight bits have few values, so each is computed once.
        let isWide = source.pixelFormat.isFloat()
        var table: [256] u8
        for value in 256
        {
            table[value] = termValue(term, cast(f32, value) / 255, encode)
        }

        for row in rows
        {
            if Swag.isCancelled()
            {
                return
            }

            let sourceRow = cast(s32, row * cast(u64, source.height) / rows)
            let line      = target.pixels.storage() + (rows - 1 - row) * cast(u64, target.rowStride) + channel
            for column in columns
            {
                let sourceColumn = cast(s32, column * cast(u64, source.width) / columns)
                if isWide
                {
                    line[column * stride] = termValue(term, floatTexel(source, sourceColumn, sourceRow, term.channel), encode)
                    continue
                }

                let color = source.pixelColor(sourceColumn, sourceRow)
                switch term.channel
                {
                case 0:  line[column * stride] = table[color.r]
                case 1:  line[column * stride] = table[color.g]
                case 2:  line[column * stride] = table[color.b]
                default: line[column * stride] = table[color.a]
                }
            }
        }
    }
}

// Computes one byte of a baked channel from a texel value.
private func termValue(term: *const TexelTerm, texel: f32, encode: bool)->u8
{
    let value = term.isSrgb and term.channel < 3 ? srgbToLinear(texel) : texel
    return quantized(value * term.scale + term.offset, encode)
}

private func quantized(value: f32, encode: bool)->u8
{
    let bounded = value > 0 ? Math.min(value, 1.0) : 0
    return cast(u8, Math.round((encode ? linearToSrgb(bounded) : bounded) * 255))
}

// Returns channel `channel` of a texel of a floating-point image, coordinates from its top left.
private func floatTexel(image: *const Pixel.Image, x, y: s32, channel: u8)->f32
{
    let format   = image.pixelFormat
    let isHalf   = format == .GrayF16 or format == .GrayAlphaF16 or format == .RGBF16 or format == .RGBAF16
    let width    = isHalf ? 2_u64 : 4_u64
    let count    = cast(u64, image.bytesPerPixel) / width
    let isGray   = count < 3
    let hasAlpha = count == 2 or count == 4
    if channel == 3 and not hasAlpha
    {
        return 1
    }

    let index  = channel == 3 ? count - 1 : (isGray ? 0 : cast(u64, channel))
    let row    = cast(u64, image.height - 1 - y) * cast(u64, image.rowStride)
    let sample = image.pixels.storage() + row + cast(u64, x) * cast(u64, image.bytesPerPixel) + index * width
    if isHalf
    {
        return halfToFloat(deref cast(*const u16, sample))
    }

    return deref cast(*const f32, sample)
}
