#global namespace Maya

using Core, Core.Math, Core.Errors

// Texels of the panorama made for a light of one color.
private const PlainWidth = 8_s32

// Bytes of a texel of a panorama: three 32-bit floats.
private const TexelBytes = 12_u64

// Adds up the ambient and sky dome lights in the environment of the scene, in nits. The texture of
// a dome keeps the layout of its file, whatever the placement of its node.
func publishEnvironment(document: *Document, scene: *Scene, nodes: [..] const u32, options: ImportOptions, baseDirectory: maybe string, inputBytes: u64) fail
{
    if not nodes.count
    {
        return
    }

    var panorama: Pixel.Image
    var uniform:  Vector3
    for node in nodes
    {
        try checkImportCancellation("Maya")
        let entry = ref document.nodes[node]
        let view  = ref document.views[entry.view]
        let file  = textureOfLight(document, node)
        if file == Missing
        {
            uniform += view.radiance()
            continue
        }

        let name  = document.materialGraph.shaders[file].file
        var image = readPanorama(document, file, options, baseDirectory, inputBytes)
        if not image.isValid()
        {
            let note = Format.toString("Maya dome light texture % missing or unreadable", name)
            scene.noteIgnored(note.toString())
            continue
        }

        if panorama.isValid()
        {
            scene.noteIgnored("Maya sky dome lights after the first textured one")
            continue
        }

        scaleTexels(ref image, view.radiance())
        panorama = #move image
        scene.noteIgnored("Maya dome light rotation and orientation")
    }

    if not panorama.isValid()
    {
        if uniform == Vector3.Zero
        {
            return
        }

        panorama = Pixel.Image.create(PlainWidth, PlainWidth / 2, .RGBF32)
        panorama.pixels.fill(0)
    }

    if not uniform.isFinite()
    {
        fail InvalidFormatError{"Maya environment exceeds the finite range"}
    }

    addTexels(ref panorama, uniform)
    scene.environment = #move panorama
}

// Returns the file shading node that feeds the color of a light, or `Missing`.
private func textureOfLight(document: *Document, node: u32)->u32
{
    let graph = ref document.materialGraph
    for ref connection in graph.connections
    {
        let input = connection.destination.attribute
        if (input != "sc" and input != "cl" and input != "color") or
           document.findNode(connection.destination.node) != node
        {
            continue
        }

        let source = graph.find(connection.source.node)
        if source != Missing and
           graph.shaders[source].kind == .File and
           graph.shaders[source].file.count != 0
        {
            return source
        }
    }

    return Missing
}

// Decodes the file of a shading node to linear light, or returns an empty image when it is missing,
// outside the directory of the document, damaged or over the limits.
private func readPanorama(document: *Document, file: u32, options: ImportOptions, baseDirectory: maybe string, inputBytes: u64)->Pixel.Image
{
    if not baseDirectory or inputBytes >= options.maxInputBytes
    {
        return {}
    }

    var files  = Obj.FileLocator{baseDirectory: String.from(baseDirectory)}
    let shader = ref document.materialGraph.shaders[file]
    let path   = files.locate("", shader.file)
    if path.isEmpty()
    {
        return {}
    }

    let remaining = options.maxInputBytes - inputBytes
    let bytes     = catch files.read(path, remaining) { return {} }
    let limits    = Pixel.DecodeOptions{maxInputBytes: remaining,
                                        maxPixels: options.maxImagePixels,
                                        maxDecodedBytes: options.maxImageBytes}
    let decoded = catch Pixel.Image.decode(path, bytes.toSlice(), limits) { return {} }
    if cast(u64, decoded.width) * cast(u64, decoded.height) > options.maxImageBytes / TexelBytes
    {
        return {}
    }

    let isEncoded = not decoded.pixelFormat.isFloat() and shader.colorSpace != "Raw"
    var result    = decoded.convertedTo(.RGBF32)
    for row in cast(u64, result.height)
    {
        let numbers = cast([*] f32, result.pixels.storage() + row * cast(u64, result.rowStride))
        for index in cast(u64, result.width) * 3
        {
            let number = isEncoded ? Shading.decodeSrgb(numbers[index]) : numbers[index]
            numbers[index] = Math.isFinite(number) ? Math.max(number, 0) : 0
        }
    }

    return result
}

private func scaleTexels(image: *Pixel.Image, factor: Vector3)
{
    for row in cast(u64, image.height)
    {
        let line = cast([*] Vector3, image.pixels.storage() + row * cast(u64, image.rowStride))
        for column in image.width
        {
            line[column] = {line[column].x * factor.x, line[column].y * factor.y, line[column].z * factor.z}
        }
    }
}

private func addTexels(image: *Pixel.Image, added: Vector3)
{
    for row in cast(u64, image.height)
    {
        let line = cast([*] Vector3, image.pixels.storage() + row * cast(u64, image.rowStride))
        for column in image.width
        {
            line[column] += added
        }
    }
}
