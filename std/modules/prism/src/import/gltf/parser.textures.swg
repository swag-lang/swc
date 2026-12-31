#global namespace Gltf

using Core, Core.Math, Swag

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

impl Parser
{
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

func vector3(values: Array!{f32}, fallback: Vector3, user, property: string)->Vector3 fail
{
    switch values.count
    {
    case 0:  return fallback
    case 3:  return {values[0], values[1], values[2]}
    default: fail invalidError("glTF % % needs 3 numbers", user, property)
    }
}

func vector4(values: Array!{f32}, fallback: Vector4, user, property: string)->Vector4 fail
{
    switch values.count
    {
    case 0:  return fallback
    case 4:  return {values[0], values[1], values[2], values[3]}
    default: fail invalidError("glTF % % needs 4 numbers", user, property)
    }
}
