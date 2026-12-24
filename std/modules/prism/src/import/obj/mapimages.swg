#global namespace Obj

using Core, Core.Math

// Phong exponent a white texel of `map_Ns` stands for when the material gives none.
const DefaultMaxShininess = 1000_f32

// Returns the perceptual roughness whose highlight is as wide as that of the Phong exponent
// `shininess`: the microfacet roughness is `sqrt(2 / (shininess + 2))`, the square of the perceptual one.
func roughnessFromShininess(shininess: f32)->f32 => Math.sqrt(Math.sqrt(2 / (Math.max(shininess, 0) + 2)))

func scalarChannel(color: Pixel.Color, channel: MapChannel)->u8
{
    switch #complete channel
    {
    case .Red:
        return color.r

    case .Green:
        return color.g

    case .Blue:
        return color.b

    case .Alpha:
        return color.a

    case .Default, .Luminance:
        let weighted = cast(u32, color.r) * 54 + cast(u32, color.g) * 183 + cast(u32, color.b) * 19
        return cast(u8, (weighted + 128) / 256)
    }
}

// Reports whether a pixel is not opaque.
private func hasTransparency(image: *const Pixel.Image)->bool
{
    for y in image.height
    {
        for x in image.width where image.pixelColor(cast(s32, x), cast(s32, y)).a != 255
        {
            return true
        }

        if Swag.isCancelled()
        {
            return false
        }
    }

    return false
}

func scalarImage(image: *const Pixel.Image, channel: MapChannel)->Pixel.Image
{
    var scalar = Pixel.Image.create(image.width, image.height, .Gray8)
    for row in image.height
    {
        if Swag.isCancelled()
        {
            return {}
        }

        let target = scalar.pixels.storage() + cast(u64, row) * cast(u64, scalar.rowStride)
        for x in image.width
        {
            let color = image.pixelColor(cast(s32, x), image.height - 1 - cast(s32, row))
            target[x] = scalarChannel(color, channel)
        }
    }

    return scalar
}

// Recognizes tangent-space normals, which published libraries often name in `bump` in place of
// heights: their average is a light blue, while heights are gray.
private func looksLikeNormals(image: *const Pixel.Image)->bool
{
    const Samples = 32
    var red, green, blue: u32
    for row in Samples
    {
        for column in Samples
        {
            let x     = cast(s32, cast(s64, column) * image.width / Samples)
            let y     = cast(s32, cast(s64, row) * image.height / Samples)
            let color = image.pixelColor(x, y)
            red   += color.r
            green += color.g
            blue  += color.b
        }
    }

    const Count = cast(u32, Samples * Samples)
    let isCentered = red / Count >= 96 and red / Count <= 160 and green / Count >= 96 and green / Count <= 160
    return isCentered and blue / Count >= 176
}

private func edgePixel(index, size: s32, clamp: bool)->s32
{
    if index < 0
    {
        return clamp ? 0 : size - 1
    }

    return index == size ? (clamp ? size - 1 : 0) : index
}

private func normalByte(value: f32)->u8 => cast(u8, Math.round(127.5 * (1 + value)))

private func unitByte(value: f32)->u8 => cast(u8, Math.round(255 * Math.clamp(value, 0, 1)))

func normalImage(height: *const Pixel.Image, map: *const MaterialMap)->Pixel.Image
{
    var normal = Pixel.Image.create(height.width, height.height, .RGB8)
    let stepU  = Math.sign(map.transform.scale.x) * cast(f32, height.width) / 510
    let stepV  = Math.sign(map.transform.scale.y) * cast(f32, height.height) / 510
    for row in height.height
    {
        if Swag.isCancelled()
        {
            return {}
        }

        // Images store their rows bottom up, while the mesh tangent frame uses V down.
        let y      = cast(s32, row)
        let stride = cast(u64, height.rowStride)
        let below  = cast(u64, edgePixel(y - 1, height.height, map.clamp)) * stride
        let above  = cast(u64, edgePixel(y + 1, height.height, map.clamp)) * stride
        let center = cast(u64, row) * stride
        let target = normal.pixels.storage() + cast(u64, row) * cast(u64, normal.rowStride)
        for column in height.width
        {
            let x     = cast(s32, column)
            let left  = edgePixel(x - 1, height.width, map.clamp)
            let right = edgePixel(x + 1, height.width, map.clamp)
            let west  = cast(f32, height.pixels[center + cast(u64, left)])
            let east  = cast(f32, height.pixels[center + cast(u64, right)])
            let north = cast(f32, height.pixels[above + cast(u64, x)])
            let south = cast(f32, height.pixels[below + cast(u64, x)])
            let value = Vector3{(west - east) * stepU, (north - south) * stepV, 1}.normalized()
            let pixel = target + column * 3
            pixel[0] = normalByte(value.x)
            pixel[1] = normalByte(value.y)
            pixel[2] = normalByte(value.z)
        }
    }

    return normal
}

// Returns the sRGB value that decodes to `linear`.
private func encodedByte(linear: f32)->u8 => unitByte(linear <= 0.0031308 ? linear * 12.92 : 1.055 * Math.pow(linear, 1 / 2.4) - 0.055)

// Encodes a linear scalar as the gray sRGB color that decodes to it.
private func encodeScalar(image: *Pixel.Image)
{
    var encoded: [256] u8
    for ref value, index in encoded
    {
        deref value = encodedByte(cast(f32, index) / 255)
    }

    for ref pixel in image.pixels
    {
        deref pixel = encoded[deref pixel]
    }
}

// Moves roughness, metalness and occlusion to the channels a scene reads them from.
private func reorderPacked(image: *const Pixel.Image)->Pixel.Image
{
    var packed = Pixel.Image.create(image.width, image.height, .RGB8)
    for row in image.height
    {
        if Swag.isCancelled()
        {
            return {}
        }

        let target = packed.pixels.storage() + cast(u64, row) * cast(u64, packed.rowStride)
        for column in image.width
        {
            let color = image.pixelColor(cast(s32, column), image.height - 1 - cast(s32, row))
            let pixel = target + column * 3
            pixel[0] = color.b
            pixel[1] = color.r
            pixel[2] = color.g
        }
    }

    return packed
}

// Returns the layers of a color as one image. A layer whose image is empty is left out.
private func layeredImage(width, height: s32, color: Vector3, bottom: *const Pixel.Image, bottomAmount: f32, top: *const Pixel.Image, topAmount: f32)->Pixel.Image
{
    // Layers mix as they are stored, and the color of a material is linear.
    let ground: [3] f32 = [cast(f32, encodedByte(color.x)), cast(f32, encodedByte(color.y)), cast(f32, encodedByte(color.z))]

    let layers  = [bottom, top]
    let amounts = [bottomAmount, topAmount]
    var result  = Pixel.Image.create(width, height, .RGB8)
    for row in height
    {
        if Swag.isCancelled()
        {
            return {}
        }

        let target = result.pixels.storage() + cast(u64, row) * cast(u64, result.rowStride)
        for column in width
        {
            var mixed = ground
            for layer, index in layers where layer.isValid()
            {
                let x     = cast(s64, column) * layer.width / width
                let y     = cast(s64, height - 1 - row) * layer.height / height
                let texel = layer.pixelColor(cast(s32, x), cast(s32, y))
                let cover = amounts[index] * (index == 0 ? 1 : cast(f32, texel.a) / 255)
                mixed[0] = Math.lerp(mixed[0], cast(f32, texel.r), cover)
                mixed[1] = Math.lerp(mixed[1], cast(f32, texel.g), cover)
                mixed[2] = Math.lerp(mixed[2], cast(f32, texel.b), cover)
            }

            for channel in 3
            {
                target[cast(u64, column) * 3 + channel] = cast(u8, Math.round(mixed[channel]))
            }
        }
    }

    return result
}

// The scalar images that share one metallic-roughness texture.
private struct SurfaceSources
{
    roughness: Pixel.Image     // Empty for a constant 1.
    metallic:  Pixel.Image     // Empty for a constant 1.
    curve:     [256] u8        // Roughness that each value of `roughness` stands for.
}

// Returns the roughness of each value of an image that holds shares of the Phong exponent
// `shininess`, or the values themselves when it is zero.
private func roughnessCurve(shininess: f32)->[256] u8
{
    var result: #returntype
    for ref value, index in result
    {
        let share = cast(f32, index) / 255
        deref value = shininess > 0 ? unitByte(roughnessFromShininess(share * shininess)) : cast(u8, index)
    }

    return result
}

private impl SurfaceSources
{
    // Reads both images at the size of the largest.
    mtd const pack(width, height: s32)->Pixel.Image
    {
        var packed = Pixel.Image.create(width, height, .RGB8)
        for row in height
        {
            if Swag.isCancelled()
            {
                return {}
            }

            let target = packed.pixels.storage() + cast(u64, row) * cast(u64, packed.rowStride)
            for column in width
            {
                let pixel = target + column * 3
                pixel[0] = 255
                pixel[1] = .roughness.isValid() ? .curve[texelAt(.roughness, column, row, width, height)] : 255
                pixel[2] = .metallic.isValid() ? texelAt(.metallic, column, row, width, height) : 255
            }
        }

        return packed
    }

    #[Swag.Inline]
    func texelAt(image: Pixel.Image, column, row: u64, width, height: s32)->u8
    {
        let x = column * cast(u64, image.width) / cast(u64, width)
        let y = row * cast(u64, image.height) / cast(u64, height)
        return image.pixels[y * cast(u64, image.rowStride) + x]
    }
}

// Reuses images with the same source and channel interpretation across materials and samplers.
struct MapImages
{
    options:      ImportOptions
    loadedBytes:  u64
    indices:      HashTable!{String, u32}
    clampSampler: u32 = NoSampler
}

impl MapImages
{
    // Returns the texture of a map that fills its slot alone, or an absent one when its image cannot
    // be read.
    mtd load(scene: *Scene, files: *FileLocator, map: *const MaterialMap)->TextureRef
        where ends scene.imageFiles
        where ends scene.images
    {
        let path = files.locate(map.directory, map.name)
        if path.isEmpty() or Swag.isCancelled()
        {
            return {}
        }

        let isBump  = map.role == .Bump
        let derived = isBump or
                      map.role == .Opacity or
                      map.role == .Sheen or
                      map.role == .RoughnessPacked or
                      isScalar(map.role) and
                      map.channel != .Default
        var key = path
        if isBump
        {
            let u = Math.sign(map.transform.scale.x)
            let v = Math.sign(map.transform.scale.y)
            key = Format.toString("height % % % %\n%", cast(u32, map.channel), map.clamp, u, v, path)
        }
        else if derived
        {
            let kind = map.role == .Sheen or map.role == .RoughnessPacked ? map.role : MapRole.Opacity
            key = Format.toString("derived % %\n%", cast(u32, kind), cast(u32, map.channel), path)
        }

        let found = .indices.tryFind(key)
        var image: u32
        if found
        {
            image = found.value
        }
        else
        {
            image = derived ? .deriveImage(scene, files, path, map) : .loadImage(scene, files, path)
            .indices.add(key, image)
        }

        return .textureOf(scene, image, map)
    }

    // Returns the metallic-roughness texture that one or two maps make, or an absent one when an
    // image cannot be read. `shininess` is the exponent of the material when `roughness` is a `map_Ns`.
    mtd loadSurface(scene: *Scene,
                    files: *FileLocator,
                    roughness,
                    metallic: maybe *const MaterialMap,
                    shininess: f32)->TextureRef
    {
        var exponent = 0_f32
        if roughness and roughness.role == .Shininess
        {
            exponent = shininess > 0 ? shininess : DefaultMaxShininess
        }

        var key = Format.toString("surface %", exponent)
        for map in [roughness, metallic]
        {
            key += '\n'
            if map
            {
                key += Format.toString("% %", cast(u32, map.channel), files.locate(map.directory, map.name))
            }
        }

        let found = .indices.tryFind(key)
        var image: u32
        if found
        {
            image = found.value
        }
        else
        {
            image = .packSurface(scene, files, roughness, metallic, roughnessCurve(exponent))
            .indices.add(key, image)
        }

        return .textureOf(scene, image, unwrap (roughness orelse metallic))
    }

    // Returns the metallic-roughness texture of a map that holds glossiness, whose Phong exponent is
    // `2^(10 * glossiness)`, or an absent one when the image cannot be read. The map takes the share
    // `amount` of the result, and `glossiness` the rest.
    mtd loadGlossiness(scene: *Scene, files: *FileLocator, map: *const MaterialMap, glossiness, amount: f32)->TextureRef
    {
        let key   = Format.toString("glossiness % % %\n%", glossiness, amount, cast(u32, map.channel), files.locate(map.directory, map.name))
        let found = .indices.tryFind(key)
        var image: u32
        if found
        {
            image = found.value
        }
        else
        {
            var curve: [256] u8
            for ref value, index in curve
            {
                let mixed = Math.lerp(glossiness, cast(f32, index) / 255, amount)
                deref value = unitByte(roughnessFromShininess(Math.pow(2_f32, mixed * 10)))
            }

            image = .packSurface(scene, files, map, null, curve)
            .indices.add(key, image)
        }

        return .textureOf(scene, image, map)
    }

    // Returns the texture of the layers of a color, or an absent one when no image can be read.
    //
    // Each layer covers those before it by its amount, the second one by its alpha too, and `color`
    // shows where they do not. The result has the coordinates and the wrapping of `top`.
    mtd loadLayers(scene: *Scene, files: *FileLocator, color: Vector3, bottom: maybe *const MaterialMap, bottomAmount: f32, top: *const MaterialMap, topAmount: f32)->TextureRef
    {
        let bottomPath = bottom ? files.locate(bottom.directory, bottom.name) : String{}
        let topPath    = files.locate(top.directory, top.name)
        let key        = Format.toString("layers % % % % %\n%\n%", color.x, color.y, color.z, bottomAmount, topAmount, bottomPath, topPath)
        let found      = .indices.tryFind(key)
        var image: u32
        if found
        {
            image = found.value
        }
        else
        {
            let below = bottomPath.isEmpty() ? Pixel.Image{} : .decodeFile(files, bottomPath)
            let above = topPath.isEmpty() ? Pixel.Image{} : .decodeFile(files, topPath)
            image = NoImage
            if below.isValid() or above.isValid()
            {
                let width     = Math.max(below.width, above.width)
                let height    = Math.max(below.height, above.height)
                var isAllowed = true
                catch .decodeLimits().checkImage(width, height, .RGB8) { isAllowed = false }
                if isAllowed
                {
                    image = .addDerived(scene, layeredImage(width, height, color, ref below, bottomAmount, ref above, topAmount))
                }
            }

            .indices.add(key, image)
        }

        return .textureOf(scene, image, top)
    }

    // Returns the texture that reads `image` with the coordinates and the wrapping of `map`.
    private mtd textureOf(scene: *Scene, image: u32, map: *const MaterialMap)->TextureRef
    {
        if image == NoImage
        {
            return {}
        }

        if map.clamp and .clampSampler == NoSampler
        {
            .clampSampler = cast(u32, scene.samplers.count)
            scene.samplers.add(Sampler{wrapS: .ClampToEdge, wrapT: .ClampToEdge})
        }

        let sampler = map.clamp ? .clampSampler : NoSampler
        for texture, index in scene.textures where texture.image == image and texture.sampler == sampler
        {
            return {texture: cast(u32, index), transform: map.transform}
        }

        let index = cast(u32, scene.textures.count)
        scene.textures.add({image: image, sampler: sampler})
        return {texture: index, transform: map.transform}
    }

    // Records an image that the document itself holds, or returns `NoImage` when it cannot be read.
    mtd addEmbedded(scene: *Scene, bytes: [..] const u8)->u32
    {
        return .addImage(scene, "", bytes, .decodeLimits())
    }

    private mtd addImage(scene: *Scene, name: string, bytes: [..] const u8, limits: Pixel.DecodeOptions)->u32
    {
        var image = catch decodeTexels(name, bytes, limits) { return NoImage }
        let index = cast(u32, scene.images.count)
        scene.images.add(#move image)
        if .options.deferImageFiles
        {
            scene.imageFiles.add({})
        }
        else if .options.textureCompression != .None
        {
            scene.compressedImages.add(Gltf.blockImage(bytes, .options.textureCompression, limits))
        }

        return index
    }

    // Returns `reference` read with the given wrap modes.
    mtd wrapped(scene: *Scene, reference: TextureRef, wrapS, wrapT: TextureWrap)->TextureRef
    {
        if not reference.isPresent()
        {
            return reference
        }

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

        var result = reference
        let image  = scene.textures[reference.texture].image
        for texture, index in scene.textures where texture.image == image and texture.sampler == sampler
        {
            result.texture = cast(u32, index)
            return result
        }

        result.texture = cast(u32, scene.textures.count)
        scene.textures.add({image: image, sampler: sampler})
        return result
    }

    // Records an image that is read as it is stored, left in its file when the options defer it.
    private mtd loadImage(scene: *Scene, files: *const FileLocator, path: string)->u32
    {
        if .options.deferImageFiles and not files.package
        {
            let fullPath = files.fullPath(path)
            let info     = catch File.info(fullPath) { return NoImage }
            if not info.size or info.isDirectory()
            {
                return NoImage
            }

            scene.images.add({})
            scene.imageFiles.add({path: fullPath, size: info.size, modified: info.lastWriteTime})
            return cast(u32, scene.images.count - 1)
        }

        let limits = .decodeLimits()
        let bytes  = .readFile(files, path)
        return .addImage(scene, path, bytes.toSlice(), limits)
    }

    // Records the image a map needs in another form than the one its file has.
    private mtd deriveImage(scene: *Scene, files: *const FileLocator, path: string, map: *const MaterialMap)->u32
    {
        var image = .decodeFile(files, path)
        if not image.isValid()
        {
            return NoImage
        }

        let isColor = map.role == .Bump or map.role == .RoughnessPacked
        catch .decodeLimits().checkImage(image.width, image.height, isColor ? .RGB8 : .Gray8) { return NoImage }
        switch map.role
        {
        case .RoughnessPacked:
            image = reorderPacked(ref image)

        case .Bump:
            if map.channel != .Default or not looksLikeNormals(ref image)
            {
                image = scalarImage(ref image, map.channel)
                if image.isValid()
                {
                    image = normalImage(ref image, map)
                }
            }

        case .Opacity:
            let channel = map.channel == .Default and hasTransparency(ref image) ? MapChannel.Alpha : map.channel
            image = scalarImage(ref image, channel)

        default:
            image = scalarImage(ref image, map.channel)
            if map.role == .Sheen
            {
                encodeScalar(ref image)
            }
        }

        return .addDerived(scene, #move image)
    }

    private mtd packSurface(scene: *Scene,
                            files: *FileLocator,
                            roughness,
                            metallic: maybe *const MaterialMap,
                            curve: [256] u8)->u32
    {
        var sources = SurfaceSources{curve: curve}
        if roughness
        {
            sources.roughness = .loadScalar(files, roughness)
        }

        if metallic
        {
            sources.metallic = .loadScalar(files, metallic)
        }

        if (roughness and not sources.roughness.isValid()) or (metallic and not sources.metallic.isValid())
        {
            return NoImage
        }

        let width  = Math.max(sources.roughness.width, sources.metallic.width)
        let height = Math.max(sources.roughness.height, sources.metallic.height)
        catch .decodeLimits().checkImage(width, height, .RGB8) { return NoImage }
        return .addDerived(scene, sources.pack(width, height))
    }

    private mtd addDerived(scene: *Scene, image: #move Pixel.Image)->u32
    {
        if not image.isValid()
        {
            return NoImage
        }

        scene.images.add(#move image)
        if .options.deferImageFiles
        {
            scene.imageFiles.add({})
        }
        else if .options.textureCompression != .None
        {
            scene.compressedImages.add({})
        }

        return cast(u32, scene.images.count - 1)
    }

    // Returns one channel of an image file as gray values, or an empty image.
    private mtd loadScalar(files: *FileLocator, map: *const MaterialMap)->Pixel.Image
    {
        let path = files.locate(map.directory, map.name)
        if path.isEmpty()
        {
            return {}
        }

        let image = .decodeFile(files, path)
        if not image.isValid()
        {
            return {}
        }

        return scalarImage(ref image, map.channel)
    }

    private mtd decodeFile(files: *const FileLocator, path: string)->Pixel.Image
    {
        let limits = .decodeLimits()
        let bytes  = .readFile(files, path)
        return catch decodeTexels(path, bytes.toSlice(), limits) orelse {}
    }

    // Returns the bytes of a file, or none when it cannot be read within the input budget.
    private mtd readFile(files: *const FileLocator, path: string)->Array!{u8}
    {
        let remaining = .options.maxInputBytes - .loadedBytes
        if not remaining
        {
            return {}
        }

        let bytes = catch files.read(path, remaining) orelse {}
        .loadedBytes += bytes.count
        return bytes
    }

    private mtd const decodeLimits()->Pixel.DecodeOptions
    {
        return {maxInputBytes: .options.maxInputBytes - .loadedBytes,
                maxPixels: .options.maxImagePixels,
                maxDecodedBytes: .options.maxImageBytes}
    }
}

private func isScalar(role: MapRole)->bool
{
    switch role
    {
    case .Roughness, .Metallic, .Clearcoat, .ClearcoatRoughness: return true
    default: return false
    }
}
