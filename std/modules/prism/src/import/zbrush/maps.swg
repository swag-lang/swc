#global namespace ZBrush

using Core

// The file gives a displacement image path without a depth in UV units. Use the small depth
// documented for Prism's material relief.
private const DefaultParallaxDepthUv = 0.01_f32

func loadMaterial(document: *const Document, scene: *Scene, directory: maybe string, inputBytes: u64, options: ImportOptions)->Material
{
    var material = Material{name: document.material, metallic: 0}
    if not directory or not document.uvs.count
    {
        if document.displacement.count
        {
            scene.noteIgnored("GoZ displacement map")
        }

        return material
    }

    var loader  = Ply.TextureLoader{options: options, loadedBytes: inputBytes}
    let diffuse = loadMap(ref loader, scene, directory, document.diffuse)
    if diffuse != NoTexture
    {
        material.setTexture(.BaseColor, {texture: diffuse})
    }

    let normal = loadMap(ref loader, scene, directory, document.normal)
    if normal != NoTexture
    {
        material.setTexture(.Normal, {texture: normal})
    }

    if document.displacement.count
    {
        addRelief(ref loader, scene, ref material, directory, document.displacement)
    }

    return material
}

private func addRelief(loader: *Ply.TextureLoader, scene: *Scene, material: *Material, directory: string, path: [..] const u8)
{
    // Packing changes the image bytes, so the input file cannot be deferred or uploaded as blocks.
    loader.options.deferImageFiles    = false
    loader.options.textureCompression = .None

    let texture = loadMap(loader, scene, directory, path)
    if texture == NoTexture
    {
        scene.noteIgnored("GoZ displacement map")
        return
    }

    let image  = scene.textures[texture].image
    var packed = packHeight(ref scene.images[image], loader.options)
    if not packed.isValid()
    {
        // This texture and image were appended together for the relief map.
        scene.textures.removeBack()
        scene.images.removeBack()
        scene.noteIgnored("GoZ displacement map")
        return
    }

    scene.images[image] = #move packed
    if not scene.imageFiles.isEmpty()
    {
        scene.imageFiles.add({})
    }

    if not scene.compressedImages.isEmpty()
    {
        scene.compressedImages.add({})
    }

    material.setTexture(.MetallicRoughness, {texture: texture})
    material.parallaxDepthUv = DefaultParallaxDepthUv
}

// Packs normalized scalar height in R, keeping roughness at one and metalness at zero.
private func packHeight(image: *const Pixel.Image, options: ImportOptions)->Pixel.Image
{
    let limits = Pixel.DecodeOptions{maxPixels: options.maxImagePixels, maxDecodedBytes: options.maxImageBytes}
    catch limits.checkImage(image.width, image.height, .RGB8) { return {} }

    var result = Pixel.Image.create(image.width, image.height, .RGB8)
    for y in image.height
    {
        if Swag.isCancelled()
        {
            return {}
        }

        // Pixel stores rows bottom up, while texture coordinates count rows from the top.
        let row = result.pixels.storage() + cast(u64, result.height - 1 - y) * cast(u64, result.rowStride)
        for x in image.width
        {
            let color = image.pixelColor(x, y)
            if color.r != color.g or color.r != color.b
            {
                return {}
            }

            let pixel = row + cast(u64, x) * 3
            pixel[0] = color.r
            pixel[1] = 255
            pixel[2] = 0
        }
    }

    return result
}

// GoZ can give the exporter machine's absolute path. Only the name of a co-located image is
// used in that case. Relative paths still pass the texture loader's containment check.
private func loadMap(loader: *Ply.TextureLoader, scene: *Scene, directory: string, bytes: [..] const u8)->u32
{
    let text = textBytes(bytes)
    if not text.count
    {
        return NoTexture
    }

    let name = Utf8.isValid(text) ? String.from(cast(string, text)) : Text.decode(text, .Windows1252)
    var path = name.toString()
    if path[0] == '/' or path[0] == '\\' or (path.count >= 2 and path[1] == ':')
    {
        for index in reversed(path.count) where path[index] == '/' or path[index] == '\\' or path[index] == ':'
        {
            path = path[index + 1 until]
            break
        }
    }

    return loader.load(scene, directory, path)
}
