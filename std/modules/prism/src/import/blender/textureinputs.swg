#global namespace Blender

using Core, Core.Math

const TiledImageSource     = 6_u64
const SequenceImageSource  = 2_u64
const MovieImageSource     = 3_u64
const GeneratedImageSource = 4_u64

private const ClosestInterpolation = 1_u64
private const ExtendExtension      = 1_u64
private const ClipExtension        = 2_u64
private const MirrorExtension      = 3_u64

private const PointMapping  = 0_u64
private const VectorMapping = 2_u64

// What feeds one input of the surface: one output of an Image Texture node, possibly through a
// Separate Color node, read with its coordinates and sampler.
struct ImageInput
{
    valid:     bool
    linked:    bool     // Something other than a constant node feeds the input.
    node:      u64
    texture:   u32 = NoTexture
    channel:   Obj.MapChannel = .Default     // Default stands for the whole color.
    isData:    bool     // The image is tagged as linear data.
    texCoord:  u32
    transform: TextureTransform
}

impl ImageInput
{
    mtd const reference()->TextureRef => {.texture, .texCoord, .transform}

    mtd const sameRead(other: ImageInput)->bool
        => .texture == other.texture and .texCoord == other.texCoord and .transform.offset == other.transform.offset and
           .transform.scale == other.transform.scale and .transform.rotation == other.transform.rotation
}

impl MaterialStore
{
    // Reads what drives `input`. A constant Value or RGB node counts as unlinked; a graph that no
    // image reads directly is returned as linked and invalid for the caller to report.
    private mtd imageInput(graph: *const ShaderGraph, node: Record, input: string, scene: *Scene)->ImageInput fail
    {
        var result: ImageInput
        var link = try .followReroutes(graph, try graph.link(try graph.input(node, input)))
        if not link.node
        {
            return result
        }

        var source = try graph.record(link.node, "bNode")
        var kind   = try graph.nodeType(source)
        if kind == "ShaderNodeValue" or kind == "ShaderNodeRGB"
        {
            return result
        }

        result.linked = true
        let output    = try graph.socketName(link.socket)
        var separated = Obj.MapChannel.Default
        if kind == "ShaderNodeSeparateColor" or kind == "ShaderNodeSeparateRGB"
        {
            switch output.toString()
            {
            case "Red", "R":   separated = .Red
            case "Green", "G": separated = .Green
            case "Blue", "B":  separated = .Blue
            default:           return result
            }

            if kind == "ShaderNodeSeparateColor"
            {
                let storage = try .document.pointerIf(source, "storage")
                if storage
                {
                    let mode = try graph.record(storage, "NodeCombSepColor")
                    if try .document.numberIf(mode, "mode")
                    {
                        return result
                    }
                }
            }

            link = try .followReroutes(graph, try graph.link(try graph.input(source, kind == "ShaderNodeSeparateColor" ? "Color" : "Image")))
            if not link.node
            {
                return result
            }

            source = try graph.record(link.node, "bNode")
            kind   = try graph.nodeType(source)
            if try graph.socketName(link.socket) != "Color"
            {
                return result
            }
        }

        if kind != "ShaderNodeTexImage"
        {
            return result
        }

        let coordinates = try .coordinates(graph, source, scene)
        if not coordinates.valid
        {
            return result
        }

        result.node      = link.node
        result.texCoord  = coordinates.texCoord
        result.transform = coordinates.transform
        result.channel   = separated
        if separated == .Default and (try graph.socketName(link.socket)) == "Alpha"
        {
            result.channel = .Alpha
        }

        var sampler: Sampler
        let storage = try .document.pointerIf(source, "storage")
        if storage
        {
            let settings = try graph.record(storage, "NodeTexImage")
            if try .document.numberIf(settings, "interpolation") == ClosestInterpolation
            {
                sampler.magFilter = .Nearest
                sampler.minFilter = .Nearest
            }

            var wrap = TextureWrap.Repeat
            switch try .document.numberIf(settings, "extension")
            {
            case ExtendExtension: wrap = .ClampToEdge
            case MirrorExtension: wrap = .MirroredRepeat
            case ClipExtension:
                scene.noteIgnored("Blender clipped image textures (the edge texels extend)")
                wrap = .ClampToEdge
            }

            sampler.wrapS = wrap
            sampler.wrapT = wrap
        }

        let image = try .document.pointerIf(source, "id")
        if not image
        {
            return result
        }

        let texture = try .imageTexture(image, scene)
        if texture == NoTexture
        {
            return result
        }

        result.texture = .sampled(texture, sampler, scene)
        result.isData  = try .isDataImage(image)
        result.valid   = true
        return result
    }

    private mtd const followReroutes(graph: *const ShaderGraph, start: ShaderLink)->ShaderLink fail
    {
        var link  = start
        var count = 0_u64
        while link.node
        {
            let node = try graph.record(link.node, "bNode")
            if try graph.nodeType(node) != "NodeReroute"
            {
                break
            }

            link  = try graph.link(try graph.input(node, "Input"))
            count += 1
            if count > .document.blocks.count
            {
                fail invalidError("Blender shader reroutes contain a cycle")
            }
        }

        return link
    }

    // The coordinates an Image Texture reads: a UV map, optionally through a 2D Mapping node.
    private mtd coordinates(graph: *const ShaderGraph, imageNode: Record, scene: *Scene)->struct {valid: bool, texCoord: u32, transform: TextureTransform} fail
    {
        var link = try .followReroutes(graph, try graph.link(try graph.input(imageNode, "Vector")))
        var transform: TextureTransform
        if not link.node
        {
            return {true, 0, transform}
        }

        var selector = try graph.record(link.node, "bNode")
        var kind     = try graph.nodeType(selector)
        if kind == "ShaderNodeMapping"
        {
            let type     = try .document.numberIf(selector, "custom1")
            let scale    = try .constantVector(graph, selector, "Scale", {1, 1, 1})
            let rotation = try .constantVector(graph, selector, "Rotation", {})
            var location = try .constantVector(graph, selector, "Location", {})
            if (type != PointMapping and type != VectorMapping) or
               not scale.valid or
               not rotation.valid or
               not location.valid or
               rotation.value.x != 0 or
               rotation.value.y != 0
            {
                scene.noteIgnored("Blender texture mappings other than constant 2D point or vector transforms")
                return {false, 0, transform}
            }

            if type == VectorMapping
            {
                location.value = {}
            }

            // Blender's V runs up and the scene's runs down, so the offset absorbs the flip.
            let angle  = Angle.fromRadians(rotation.value.z)
            transform.scale    = {scale.value.x, scale.value.y}
            transform.rotation = angle
            transform.offset   = {location.value.x - angle.sin() * scale.value.y,
                                  1 - angle.cos() * scale.value.y - location.value.y}

            link = try .followReroutes(graph, try graph.link(try graph.input(selector, "Vector")))
            if not link.node
            {
                scene.noteIgnored("Blender texture coordinate graphs")
                return {false, 0, transform}
            }

            selector = try graph.record(link.node, "bNode")
            kind     = try graph.nodeType(selector)
        }

        if kind == "ShaderNodeUVMap"
        {
            return {true, try .namedUvSet(selector, scene), transform}
        }

        if kind == "ShaderNodeTexCoord" and (try graph.socketName(link.socket)) == "UV"
        {
            return {true, 0, transform}
        }

        scene.noteIgnored("Blender texture coordinate graphs")
        return {false, 0, transform}
    }

    private mtd const constantVector(graph: *const ShaderGraph, node: Record, name: string, fallback: Vector3)->struct {valid: bool, value: Vector3} fail
    {
        let socket = try graph.input(node, name)
        if not socket
        {
            return {true, fallback}
        }

        if (try graph.link(socket)).node
        {
            return {false, fallback}
        }

        let address = try .document.pointerIf(try graph.record(socket, "bNodeSocket"), "default_value")
        if not address
        {
            return {true, fallback}
        }

        let data  = try graph.record(address, "bNodeSocketValueVector")
        let field = try .document.field(data, "value")
        if field.size < 12
        {
            fail invalidError("Blender vector socket value is truncated")
        }

        let value = .document.reader.vectorAt(data.offset + field.offset)
        return {value.isFinite(), value}
    }

    // Returns the texture that reads the image of `texture` through `sampler`.
    private mtd sampled(texture: u32, sampler: Sampler, scene: *Scene)->u32
    {
        if sampler.magFilter == .Linear and sampler.minFilter == .Linear and sampler.wrapS == .Repeat
        {
            return texture
        }

        var index = NoSampler
        for existing, position in scene.samplers
        {
            if existing.magFilter == sampler.magFilter and existing.minFilter == sampler.minFilter and
               existing.wrapS == sampler.wrapS and existing.wrapT == sampler.wrapT
            {
                index = cast(u32, position)
                break
            }
        }

        if index == NoSampler
        {
            index = cast(u32, scene.samplers.count)
            scene.samplers.add(sampler)
        }

        let image = scene.textures[texture].image
        for existing, position in scene.textures
        {
            if existing.image == image and existing.sampler == index
            {
                return cast(u32, position)
            }
        }

        scene.textures.add({image: image, sampler: index})
        return cast(u32, scene.textures.count - 1)
    }

    private mtd const isDataImage(address: u64)->bool fail
    {
        let record = try .document.record(try .document.requireBlock(address), "Image")
        let field  = .document.schema.find(record.structure, "colorspace_settings")
        if not field
        {
            return false
        }

        let settings = try .document.embedded(record, deref field)
        let name     = try .document.name(settings, try .document.field(settings, "name"))
        return name == "Non-Color" or name == "Raw" or Utf8.startsWith(name.toString(), "Linear")
    }

    // The decoded texels of a texture, read from its file when the decode is deferred.
    private mtd const texels(texture: u32, scene: *const Scene)->Pixel.Image
    {
        let image = scene.textures[texture].image
        if scene.images[image].isValid()
        {
            return scene.images[image]
        }

        if image >= scene.imageFiles.count or scene.imageFiles[image].path.isEmpty()
        {
            return {}
        }

        let options = .externalImages.options
        let bytes   = catch File.readAllBytes(scene.imageFiles[image].path, options.maxInputBytes) { return {} }
        let limits  = Pixel.DecodeOptions{maxInputBytes: options.maxInputBytes,
                                          maxPixels: options.maxImagePixels,
                                          maxDecodedBytes: options.maxImageBytes}
        return catch decodeTexels(scene.imageFiles[image].path, bytes.toSlice(), limits) { return {} }
    }

    // Adds an image made from others and returns its texture, read as `like` is. The image made
    // earlier under the same `key` is reused and `image` is dropped.
    private mtd derivedTexture(key: String, image: #move Pixel.Image, like: u32, scene: *Scene)->u32
    {
        if let known = .derived.tryFind(key)
        {
            return known.value
        }

        let sampler = scene.textures[like].sampler
        let index   = cast(u32, scene.images.count)
        if scene.compressedImages.count == index and .externalImages.options.textureCompression != .None
        {
            scene.compressedImages.add({})
        }

        scene.images.add(#move image)
        scene.textures.add({image: index, sampler: sampler})
        let texture = cast(u32, scene.textures.count - 1)
        .derived.add(key, texture)
        return texture
    }

    // One channel of an input as a gray image of linear values, or an invalid image.
    private mtd const channelImage(input: ImageInput, scene: *const Scene)->Pixel.Image
    {
        let source = .texels(input.texture, scene)
        if not source.isValid()
        {
            return {}
        }

        var levels: [256] u8
        for ref level, value in levels
        {
            let share = cast(f32, value) / 255
            deref level = input.isData or input.channel == .Alpha ? cast(u8, value) : cast(u8, Math.round(linearFromSrgb(share) * 255))
        }

        var result = Pixel.Image.create(source.width, source.height, .Gray8)
        for y in source.height
        {
            let row = result.pixels.storage() + cast(u64, source.height - 1 - y) * cast(u64, result.rowStride)
            for x in source.width
            {
                let color = source.pixelColor(cast(s32, x), cast(s32, y))
                if input.channel == .Alpha
                {
                    row[x] = color.a
                }
                else
                {
                    // A color drives a value through its linear luminance.
                    let r = levels[color.r]
                    let g = levels[color.g]
                    let b = levels[color.b]
                    switch input.channel
                    {
                    case .Red:   row[x] = r
                    case .Green: row[x] = g
                    case .Blue:  row[x] = b
                    default:     row[x] = cast(u8, (cast(u32, r) * 54 + cast(u32, g) * 183 + cast(u32, b) * 19 + 128) / 256)
                    }
                }
            }

            if Swag.isCancelled()
            {
                return {}
            }
        }

        return result
    }

    // Reads an image in a slot whose color space the image does not have: a data image in a color
    // slot is encoded to sRGB, a color image in a data slot is decoded to linear.
    private mtd converted(input: ImageInput, linear: bool, scene: *Scene)->TextureRef
    {
        if input.isData == linear
        {
            return input.reference()
        }

        let key = Format.toString("% %", linear ? "linear" : "encoded", input.texture)
        if let known = .derived.tryFind(key)
        {
            var reference = input.reference()
            reference.texture = known.value
            return reference
        }

        let source = .texels(input.texture, scene)
        if not source.isValid()
        {
            scene.noteIgnored("Blender color space of an unreadable image")
            return input.reference()
        }

        var levels: [256] u8
        for ref level, value in levels
        {
            let share = cast(f32, value) / 255
            deref level = cast(u8, Math.round((linear ? linearFromSrgb(share) : srgbFromLinear(share)) * 255))
        }

        var result = Pixel.Image.create(source.width, source.height, .RGBA8)
        for y in source.height
        {
            let row = result.pixels.storage() + cast(u64, source.height - 1 - y) * cast(u64, result.rowStride)
            for x in source.width
            {
                let color = source.pixelColor(cast(s32, x), cast(s32, y))
                let pixel = row + cast(u64, x) * 4
                pixel[0] = levels[color.r]
                pixel[1] = levels[color.g]
                pixel[2] = levels[color.b]
                pixel[3] = color.a
            }

            if Swag.isCancelled()
            {
                return input.reference()
            }
        }

        var reference = input.reference()
        reference.texture = .derivedTexture(key, #move result, input.texture, scene)
        return reference
    }
}

private func linearFromSrgb(value: f32)->f32
    => value <= 0.04045 ? value / 12.92 : Math.pow((value + 0.055) / 1.055, 2.4_f32)

private func srgbFromLinear(value: f32)->f32
    => value <= 0.0031308 ? value * 12.92 : 1.055 * Math.pow(value, 1_f32 / 2.4) - 0.055
