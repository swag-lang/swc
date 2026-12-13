#global namespace Obj

using Core, Core.Math

private enum MapChannel
{
    Luminance
    Red
    Green
    Blue
    Alpha
}

// One MTL texture line, resolved relative to its library inside the model directory.
struct MaterialMap
{
    slot:        TextureSlot
    path:        String
    transform:   TextureTransform
    clamp:       bool
    normalScale: f32 = 1
    height:      bool
    channel:     MapChannel
}

impl MaterialMap
{
    func slotFor(directive: string)->TextureSlot
    {
        switch directive
        {
        case "map_Kd": return .BaseColor
        case "map_Ks": return .SpecularColor
        case "map_Ke": return .Emissive
        case "map_d":  return .Opacity
        default:       return .Normal
        }
    }

    func parse(directive, line: string, offset: u64, relativeDirectory: string)->MaterialMap
    {
        var result = MaterialMap{slot: slotFor(directive)}
        result.height = directive == "bump" or directive == "map_bump" or directive == "map_Bump"
        var cursor = offset
        while true
        {
            let option = nextToken(line, cursor)
            if not Utf8.startsWith(option.value, "-")
            {
                break
            }

            cursor = option.next
            switch option.value
            {
            case "-clamp":
                let value = nextToken(line, cursor)
                if value.value != "on" and value.value != "off"
                {
                    return {}
                }

                result.clamp = value.value == "on"
                cursor       = value.next

            case "-imfchan":
                let value = nextToken(line, cursor)
                switch value.value
                {
                case "r": result.channel = .Red
                case "g": result.channel = .Green
                case "b": result.channel = .Blue
                case "m": result.channel = .Alpha
                case "l": result.channel = .Luminance
                default:  return {}
                }

                cursor = value.next

            case "-s", "-o", "-bm":
                let coordinate      = option.value != "-bm"
                let fallback        = option.value == "-s" ? 1_f32 : 0_f32
                var values: [2] f32 = [fallback, fallback]
                var read            = 0_u32
                for index in coordinate ? 3 : 1
                {
                    let token = nextToken(line, cursor)
                    if not token.value.count
                    {
                        break
                    }

                    let number = catch StrConv.parseF32Invariant(token.value) { break }
                    if number.eat != token.value.count or number.ovf or not Math.isFinite(number.value)
                    {
                        break
                    }

                    if index < 2
                    {
                        values[index] = number.value
                    }

                    read   += 1
                    cursor = token.next
                }

                if not read
                {
                    return {}
                }

                switch option.value
                {
                case "-s": result.transform.scale = {values[0], values[1]}
                case "-o": result.transform.offset = {values[0], values[1]}
                default:   result.normalScale = values[0]
                }

            default:

                // The scalar material stays usable if this map uses an unsupported option.
                return {}
            }
        }

        let name = mapFileName(line, cursor)
        result.path = relativeMapPath(relativeDirectory, name)

        // Apply the authored transform in OBJ's bottom-origin coordinates.
        result.transform.offset.y = 1 - result.transform.scale.y - result.transform.offset.y
        return result
    }
}

private func mapFileName(line: string, offset: u64)->string
{
    let tail = Latin1.trim(line[offset to])
    if not Utf8.startsWith(tail, "\"")
    {
        return lineRemainder(line, offset)
    }

    let end = Utf8.indexOf(tail[1 to], '"')
    if end == Swag.U64.Max
    {
        return ""
    }

    let after = Latin1.trim(tail[end + 2 to])
    return not after.count or after[0] == '#' ? tail[1 until end + 1] : ""
}

private func relativeMapPath(directory, name: string)->String
{
    if not isLocalFile(name, allowParent: true)
    {
        return {}
    }

    var relative = Path.combine(directory, name)
    relative.replace('\\', "/")
    let path  = relative.toString()
    var parts: Array!{string}
    var start = 0_u64
    for end in path.count + 1 where end == path.count or path[end] == '/'
    {
        let part = path[start until end]
        start = end + 1
        switch part
        {
        case "", ".":
            break

        case "..":
            if parts.isEmpty()
            {
                return {}
            }

            parts.removeBack()

        default:
            parts.add(part)
        }
    }

    var result: String
    for part in parts
    {
        if not result.isEmpty()
        {
            result += '/'
        }

        result += part
    }

    return result
}

private func scalarChannel(color: Pixel.Color, channel: MapChannel)->u8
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

    case .Luminance:
        let weighted = cast(u32, color.r) * 54 + cast(u32, color.g) * 183 + cast(u32, color.b) * 19
        return cast(u8, (weighted + 128) / 256)
    }
}

private func scalarImage(image: *const Pixel.Image, channel: MapChannel)->Pixel.Image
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

private func edgePixel(index, size: s32, clamp: bool)->s32
{
    if index < 0
    {
        return clamp ? 0 : size - 1
    }

    return index == size ? (clamp ? size - 1 : 0) : index
}

private func normalByte(value: f32)->u8 => cast(u8, Math.round(127.5 * (1 + value)))

private func normalImage(height: *const Pixel.Image, map: *const MaterialMap)->Pixel.Image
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
            let dx    = cast(f32, height.pixels[center + cast(u64, left)]) - cast(f32, height.pixels[center + cast(u64, right)])
            let dy    = cast(f32, height.pixels[above + cast(u64, x)]) - cast(f32, height.pixels[below + cast(u64, x)])
            let value = Vector3{dx * stepU, dy * stepV, 1}.normalized()
            let pixel = target + column * 3
            pixel[0] = normalByte(value.x)
            pixel[1] = normalByte(value.y)
            pixel[2] = normalByte(value.z)
        }
    }

    return normal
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
    mtd load(scene: *Scene, baseDirectory: string, map: *const MaterialMap)->TextureRef
    {
        if Swag.isCancelled()
        {
            return {}
        }

        let path = Path.combine(baseDirectory, map.path)
        var key  = path
        if map.height
        {
            let u = Math.sign(map.transform.scale.x)
            let v = Math.sign(map.transform.scale.y)
            key = Format.toString("height % % % %\n%", cast(u32, map.channel), map.clamp, u, v, path)
        }
        else if map.slot == .Opacity
        {
            key = Format.toString("opacity %\n%", cast(u32, map.channel), path)
        }

        let found = .indices.tryFind(key)
        var image: u32
        if found
        {
            image = found.value
        }
        else
        {
            image = .loadImage(scene, path, map)
            .indices.add(key, image)
        }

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

    private mtd loadImage(scene: *Scene, path: string, map: *const MaterialMap)->u32
    {
        let index  = cast(u32, scene.images.count)
        let derive = map.height or map.slot == .Opacity
        if .options.deferImageFiles and not derive
        {
            let info = catch File.info(path) { return NoImage }
            if not info.size or info.isDirectory()
            {
                return NoImage
            }

            scene.images.add({})
            scene.imageFiles.add({path: String.from(path), size: info.size, modified: info.lastWriteTime})
            return index
        }

        let remaining = .options.maxInputBytes - .loadedBytes
        if not remaining
        {
            return NoImage
        }

        let bytes = catch File.readAllBytes(path, remaining) { return NoImage }
        .loadedBytes += bytes.count
        let imageOptions = Pixel.DecodeOptions{maxInputBytes: remaining,
                                               maxPixels: .options.maxImagePixels,
                                               maxDecodedBytes: .options.maxImageBytes}
        var image = catch Pixel.Image.decode(path, bytes.toSlice(), imageOptions) { return NoImage }
        if derive
        {
            let format = map.height ? Pixel.PixelFormat.RGB8 : Pixel.PixelFormat.Gray8
            catch imageOptions.checkImage(image.width, image.height, format) { return NoImage }
            image = scalarImage(ref image, map.channel)
            if map.height and image.isValid()
            {
                image = normalImage(ref image, map)
            }

            if not image.isValid()
            {
                return NoImage
            }
        }

        scene.images.add(#move image)
        if .options.deferImageFiles
        {
            scene.imageFiles.add({})
        }
        else if .options.textureCompression != .None
        {
            scene.compressedImages.add(derive ? {} : Gltf.blockImage(bytes.toSlice(), .options.textureCompression, imageOptions))
        }

        return index
    }
}
