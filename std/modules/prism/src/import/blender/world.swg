#global namespace Blender

using Core, Core.Math

// The gray world of a new Blender file. It says nothing about the scene, which keeps the lighting
// of the view.
private const DefaultWorldGray = 0.050876_f32

private const PlainWorldWidth = 64_s32
private const TextureMapping  = 1_u64
private const NormalMapping   = 3_u64

// A rotated, scaled and moved lookup of the environment texture, as a Mapping node gives it.
private struct WorldMapping
{
    active:   bool
    inverse:  bool     // The Texture type of the node applies the transform backwards.
    location: Vector3
    scale:    Vector3 = {1, 1, 1}
    axes:     [3] Vector3     // Images of the X, Y and Z axes under the rotation.
}

impl WorldMapping
{
    mtd const apply(direction: Vector3)->Vector3
    {
        if not .active
        {
            return direction
        }

        if .inverse
        {
            let moved = direction - .location
            return {Vector3.dot(moved, .axes[0]) / .scale.x,
                    Vector3.dot(moved, .axes[1]) / .scale.y,
                    Vector3.dot(moved, .axes[2]) / .scale.z}
        }

        return .axes[0] * (direction.x * .scale.x) + .axes[1] * (direction.y * .scale.y) +
               .axes[2] * (direction.z * .scale.z) + .location
    }
}

// Lights the scene with the World of the Blender scene, in the radiance units of its lamps: a
// plain color, or an equirectangular Environment Texture through a constant Mapping node.
func readWorld(document: *const Document, sceneRecord: Record, store: *MaterialStore, scene: *Scene) fail
{
    let address = try document.pointerIf(sceneRecord, "world")
    if not address
    {
        return
    }

    let block = try document.requireBlock(address, sceneRecord.owner)
    if block.code == #run blockCode("ID")
    {
        scene.noteIgnored("Blender linked libraries")
        return
    }

    let world = try document.record(block, "World")
    let tree  = try document.pointerIf(world, "nodetree")
    if not tree or not try document.numberIf(world, "use_nodes", 1)
    {
        let color = Vector3{try document.floatIf(world, "horr", DefaultWorldGray),
                            try document.floatIf(world, "horg", DefaultWorldGray),
                            try document.floatIf(world, "horb", DefaultWorldGray)}
        lightPlainWorld(color, scene)
        return
    }

    let record = try document.record(try document.requireBlock(tree, world.owner), "bNodeTree")
    var graph  = ShaderGraph{document: document}
    try graph.read(record)
    var surface = try followNodes(document, ref graph, try graph.surface(record, "ShaderNodeOutputWorld"))
    if not surface.node
    {
        lightPlainWorld({}, scene)
        return
    }

    let background = try graph.record(surface.node, "bNode")
    if try graph.nodeType(background) != "ShaderNodeBackground"
    {
        scene.noteIgnored("Blender procedural world")
        return
    }

    let strength      = try graph.scalar(background, "Strength", 1)
    let strengthLink  = try followNodes(document, ref graph, try graph.link(try graph.input(background, "Strength")))
    if strengthLink.node and try graph.nodeType(try graph.record(strengthLink.node, "bNode")) != "ShaderNodeValue"
    {
        scene.noteIgnored("Blender procedural world")
        return
    }

    let scale = Math.max(0, strength)
    surface   = try followNodes(document, ref graph, try graph.link(try graph.input(background, "Color")))
    var kind: String
    var node: Record
    if surface.node
    {
        node = try graph.record(surface.node, "bNode")
        kind = try graph.nodeType(node)
    }

    if not surface.node or kind == "ShaderNodeRGB"
    {
        let color = try graph.color(background, "Color", {DefaultWorldGray, DefaultWorldGray, DefaultWorldGray, 1})
        lightPlainWorld(color.xyz() * scale, scene)
        return
    }

    if kind != "ShaderNodeTexEnvironment"
    {
        scene.noteIgnored("Blender procedural world")
        return
    }

    try lightTexturedWorld(document, ref graph, node, scale, store, scene)
}

private func followNodes(document: *const Document, graph: *const ShaderGraph, start: ShaderLink)->ShaderLink fail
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
        if count > document.blocks.count
        {
            fail invalidError("Blender shader reroutes contain a cycle")
        }
    }

    return link
}

private func lightPlainWorld(color: Vector3, scene: *Scene)
{
    func isDefault(value: f32)->bool => Math.abs(value - DefaultWorldGray) < 1e-4

    if not color.isFinite() or (isDefault(color.x) and isDefault(color.y) and isDefault(color.z))
    {
        return
    }

    var panorama = Pixel.Image.create(PlainWorldWidth, PlainWorldWidth / 2, .RGBF32)
    let nits     = Vector3{Math.max(color.x, 0), Math.max(color.y, 0), Math.max(color.z, 0)} * LumensPerWatt
    for row in panorama.height
    {
        let line = panoramaRow(ref panorama, row)
        for column in panorama.width
        {
            line[column] = nits
        }
    }

    scene.environment = #move panorama
}

// Row `row` of `image` counted from the top. An image stores its bottom row first.
private func panoramaRow(image: *Pixel.Image, row: s32)->[*] Vector3
    => cast([*] Vector3, image.pixels.storage() + cast(u64, image.height - 1 - row) * cast(u64, image.rowStride))

private func lightTexturedWorld(document: *const Document, graph: *const ShaderGraph, node: Record, strength: f32,
                                store: *MaterialStore, scene: *Scene) fail
{
    let storage = try document.pointerIf(node, "storage")
    if storage and try document.numberIf(try graph.record(storage, "NodeTexEnvironment"), "projection")
    {
        scene.noteIgnored("Blender mirror ball world textures")
        return
    }

    var mapping: WorldMapping
    if not try readWorldMapping(document, graph, node, ref mapping)
    {
        scene.noteIgnored("Blender procedural world")
        return
    }

    let image = try document.pointerIf(node, "id")
    if not image
    {
        return
    }

    var source = try store.linearImage(image, scene)
    if not source.isValid()
    {
        scene.noteIgnored("Blender unreadable world texture")
        return
    }

    // Both layouts put the zenith on the first row and +X at the center column, and grow their
    // columns toward Prism's +Z, which is Blender's -Y. Without a mapping the texels are the same.
    var panorama = Pixel.Image.create(source.width, source.height, .RGBF32)
    let nits     = strength * LumensPerWatt
    for row in panorama.height
    {
        let line   = panoramaRow(ref panorama, row)
        let stored = panoramaRow(ref source, row)
        let theta  = (cast(f32, row) + 0.5) / panorama.height * Math.ConstF32.Pi
        for column in panorama.width
        {
            var color = stored[column]
            if mapping.active
            {
                let phi    = ((cast(f32, column) + 0.5) / panorama.width - 0.5) * Math.ConstF32.TwoPi
                let sine   = Math.sin(theta)
                let looked = mapping.apply({sine * Math.cos(phi), -sine * Math.sin(phi), Math.cos(theta)})
                color = sampleWorld(ref source, looked)
            }

            line[column] = color * nits
        }

        if row % 64 == 0
        {
            try checkImportCancellation("Blender")
        }
    }

    scene.environment = #move panorama
}

// Reads the direction `looked`, in Blender's axes, of an equirectangular image.
private func sampleWorld(source: *Pixel.Image, looked: Vector3)->Vector3
{
    let length = looked.length()
    if not Math.isFinite(length) or length <= 0
    {
        return {}
    }

    let u = 0.5 - Math.atan2(looked.y, looked.x) / Math.ConstF32.TwoPi
    let v = Math.acos(Math.clamp(looked.z / length, -1, 1)) / Math.ConstF32.Pi
    let x = u * source.width - 0.5
    let y = Math.clamp(v * source.height - 0.5, 0, cast(f32, source.height - 1))

    let left   = cast(s32, Math.floor(x))
    let top    = cast(s32, y)
    let across = x - left
    let down   = y - top
    let width  = source.width
    let first  = (left % width + width) % width
    let second = (first + 1) % width
    let above  = panoramaRow(source, top)
    let below  = panoramaRow(source, Math.min(top + 1, source.height - 1))
    let upper  = above[first] * (1 - across) + above[second] * across
    let lower  = below[first] * (1 - across) + below[second] * across
    return upper * (1 - down) + lower * down
}

// Reads the lookup of an Environment Texture: the direction itself, or the direction through a
// constant Mapping node. Returns false for another graph.
private func readWorldMapping(document: *const Document, graph: *const ShaderGraph, node: Record,
                              mapping: *WorldMapping)->bool fail
{
    var link = try followNodes(document, graph, try graph.link(try graph.input(node, "Vector")))
    if not link.node
    {
        return true
    }

    var selector = try graph.record(link.node, "bNode")
    if try graph.nodeType(selector) == "ShaderNodeMapping"
    {
        let type = try document.numberIf(selector, "custom1")
        if type == NormalMapping
        {
            return false
        }

        var location, rotation: Vector3
        var scale = Vector3{1, 1, 1}
        for name, value in ["Location", "Rotation", "Scale"]
        {
            let socket = try graph.input(selector, name)
            if not socket
            {
                continue
            }

            if (try graph.link(socket)).node
            {
                return false
            }

            let address = try document.pointerIf(try graph.record(socket, "bNodeSocket"), "default_value")
            if not address
            {
                continue
            }

            let data  = try graph.record(address, "bNodeSocketValueVector")
            let field = try document.field(data, "value")
            if field.size < 12
            {
                fail invalidError("Blender vector socket value is truncated")
            }

            let stored = document.reader.vectorAt(data.offset + field.offset)
            switch value
            {
            case 0:  location = stored
            case 1:  rotation = stored
            default: scale = stored
            }
        }

        if not location.isFinite() or not rotation.isFinite() or not scale.isFinite() or
           scale.x == 0 or scale.y == 0 or scale.z == 0
        {
            return false
        }

        mapping.active   = true
        mapping.inverse  = type == TextureMapping
        mapping.location = type == 2 ? Vector3{} : location
        mapping.scale    = scale
        for axis in 3
        {
            // Blender applies the X rotation first, then Y, then Z.
            var turned = Vector3{axis == 0 ? 1_f32 : 0, axis == 1 ? 1_f32 : 0, axis == 2 ? 1_f32 : 0}
            turned = turnedAround(turned, 0, rotation.x)
            turned = turnedAround(turned, 1, rotation.y)
            turned = turnedAround(turned, 2, rotation.z)
            mapping.axes[axis] = turned
        }

        link = try followNodes(document, graph, try graph.link(try graph.input(selector, "Vector")))
        if not link.node
        {
            return false
        }

        selector = try graph.record(link.node, "bNode")
    }

    return try graph.nodeType(selector) == "ShaderNodeTexCoord" and (try graph.socketName(link.socket)) == "Generated"
}

private func turnedAround(value: Vector3, axis: u32, angle: f32)->Vector3
{
    let cosine = Math.cos(angle)
    let sine   = Math.sin(angle)
    switch axis
    {
    case 0:  return {value.x, value.y * cosine - value.z * sine, value.y * sine + value.z * cosine}
    case 1:  return {value.x * cosine + value.z * sine, value.y, value.z * cosine - value.x * sine}
    default: return {value.x * cosine - value.y * sine, value.x * sine + value.y * cosine, value.z}
    }
}

impl MaterialStore
{
    // The linear radiance of the image data-block at `address`, packed or in a file below the
    // folder of the main file. Invalid when it cannot be read within the limits.
    private mtd linearImage(address: u64, scene: *Scene)->Pixel.Image fail
    {
        let block = try .document.requireBlock(address)
        if block.code == #run blockCode("ID")
        {
            scene.noteIgnored("Blender linked libraries")
            return {}
        }

        let record = try .document.record(block, "Image")
        var path   = try .document.name(record, try .document.fieldAny(record, "filepath", "name"))
        var packed = try .document.pointerIf(record, "packedfile")
        if .document.schema.find(record.structure, "packedfiles")
        {
            let first = try .document.first(record, "packedfiles")
            if first
            {
                let entry = try .document.record(try .document.requireBlock(first, record.owner), "ImagePackedFile")
                packed = try .document.pointerIf(entry, "packedfile")
            }
        }

        let options = .externalImages.options
        var bytes: Array!{u8}
        if packed
        {
            let file = try .document.record(try .document.requireBlock(packed, record.owner), "PackedFile")
            let size = try .document.count(file, "size", "size")
            let data = try .document.requireBlock(try .document.pointerIf(file, "data"), file.owner)
            if size > data.size
            {
                fail invalidError("Blender packed image is truncated")
            }

            bytes.add(.document.reader.bytes[data.offset until data.offset + size])
        }
        else if let directory = .directory
        {
            var relative, name: String
            name += .document.directoryOf(record)
            if not Utf8.startsWith(path.toString(), "//")
            {
                return {}
            }

            if not name.isEmpty()
            {
                name += "/"
            }

            name += path.toString()[2 until]
            if not Path.resolveContained(ref relative, name.toString()) or relative.isEmpty()
            {
                return {}
            }

            var files = Obj.FileLocator{baseDirectory: String.from(directory)}
            let found = files.existingPath(relative.toString())
            if found.isEmpty() or .externalImages.loadedBytes >= options.maxInputBytes
            {
                return {}
            }

            bytes = catch File.readAllBytes(files.fullPath(found.toString()).toString(),
                                            options.maxInputBytes - .externalImages.loadedBytes) { return {} }
            .externalImages.loadedBytes += bytes.count
        }

        if bytes.isEmpty()
        {
            return {}
        }

        let limits  = Pixel.DecodeOptions{maxInputBytes: options.maxInputBytes,
                                          maxPixels: options.maxImagePixels,
                                          maxDecodedBytes: options.maxImageBytes}
        let decoded = catch Pixel.Image.decode(path.toString(), bytes.toSlice(), limits) { return {} }
        if cast(u64, decoded.width) * cast(u64, decoded.height) > options.maxImageBytes / 12
        {
            return {}
        }

        // Blender decodes an image tagged sRGB even when it stores floats.
        let settings = try .document.embedded(record, try .document.field(record, "colorspace_settings"))
        let space    = try .document.name(settings, try .document.field(settings, "name"))
        let encoded  = space == "sRGB" or (not decoded.pixelFormat.isFloat() and not try .isDataImage(address))
        var result  = decoded.convertedTo(.RGBF32)
        for row in cast(u64, result.height)
        {
            let values = cast([*] f32, result.pixels.storage() + row * cast(u64, result.rowStride))
            for index in cast(u64, result.width) * 3
            {
                let value = encoded ? Shading.decodeSrgb(values[index]) : values[index]
                values[index] = Math.isFinite(value) ? Math.max(value, 0) : 0
            }

            if row % 64 == 0
            {
                try checkImportCancellation("Blender")
            }
        }

        return result
    }
}
