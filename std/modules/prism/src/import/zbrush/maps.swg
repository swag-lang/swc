#global namespace ZBrush

using Core

// The file gives a displacement image path without a depth in UV units. Use the small depth
// documented for Prism's material relief.
private const DefaultParallaxDepthUv = 0.01_f32

// `loadedBytes` counts the bytes read so far over the whole import, and grows by those of the maps.
func loadMaterial(document: *const Document, scene: *Scene, directory: maybe string, loadedBytes: *u64, options: ImportOptions)->Material
{
    var material = Material{name: document.material, metallic: 0}
    var loader  = Ply.TextureLoader{options: options, loadedBytes: deref loadedBytes}
    defer deref loadedBytes = loader.loadedBytes
    let hasUvs  = document.uvs.count != 0
    let diffuse = loadMap(ref loader, scene, directory, mapName(document.diffuse), "diffuse", hasUvs)
    if diffuse != NoTexture
    {
        material.setTexture(.BaseColor, {texture: diffuse})
    }

    let normal = loadMap(ref loader, scene, directory, mapName(document.normal), "normal", hasUvs)
    if normal != NoTexture
    {
        material.setTexture(.Normal, {texture: normal})
    }

    let displacement = mapName(document.displacement)
    if not displacement.isEmpty()
    {
        addRelief(ref loader, scene, ref material, directory, displacement, hasUvs)
    }

    return material
}

private func addRelief(loader: *Ply.TextureLoader, scene: *Scene, material: *Material, directory: maybe string, name: string, hasUvs: bool)
{
    // Packing changes the image bytes, so the input file cannot be deferred or uploaded as blocks.
    loader.options.deferImageFiles    = false
    loader.options.textureCompression = .None

    let texture = loadMap(loader, scene, directory, name, "displacement", hasUvs)
    if texture == NoTexture
    {
        return
    }

    let image  = scene.textures[texture].image
    var packed = packHeight(ref scene.images[image], loader.options)
    if not packed.isValid()
    {
        // This texture and image were appended together for the relief map.
        scene.textures.removeBack()
        scene.images.removeBack()
        noteMap(scene, "displacement", name, "could not be converted to scalar relief")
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

// Packs scalar height in R, keeping roughness at one and metalness at zero. A source of more than
// eight bits keeps its samples, as 16-bit integers or floating point. Returns an empty image when
// the channels differ, which is how vector displacement shows.
private func packHeight(image: *const Pixel.Image, options: ImportOptions)->Pixel.Image
{
    let format = heightFormat(image.pixelFormat)
    let limits = Pixel.DecodeOptions{maxPixels: options.maxImagePixels, maxDecodedBytes: options.maxImageBytes}
    catch limits.checkImage(image.width, image.height, format) { return {} }

    switch format
    {
    case .RGBF32: return packSamples!{f32}(image, format, 1)
    case .RGB16:  return packSamples!{u16}(image, format, Swag.U16.Max)
    default:      return packSamples!{u8}(image, format, Swag.U8.Max)
    }
}

private func heightFormat(source: Pixel.PixelFormat)->Pixel.PixelFormat
{
    switch source
    {
    case .Gray16, .GrayAlpha16, .RGB16, .RGBA16:
        return .RGB16

    case .GrayF16, .GrayAlphaF16, .GrayF32, .GrayAlphaF32, .RGBF16, .RGBAF16, .RGBF32, .RGBAF32:
        return .RGBF32

    default:
        return .RGB8
    }
}

private func packSamples!{T}(image: *const Pixel.Image, format: Pixel.PixelFormat, one: T)->Pixel.Image
{
    var result = image.convertedSamplesTo(format)
    for y in result.height
    {
        if Swag.isCancelled()
        {
            return {}
        }

        let row = cast([*] T, result.pixels.storage() + cast(u64, y) * cast(u64, result.rowStride))
        for x in result.width
        {
            let pixel = row + cast(u64, x) * 3
            if pixel[0] != pixel[1] or pixel[0] != pixel[2]
            {
                return {}
            }

            pixel[1] = one
            pixel[2] = 0
        }
    }

    return result
}

private func mapName(bytes: [..] const u8)->String
{
    let text = textBytes(bytes)
    return Utf8.isValid(text) ? String.from(cast(string, text)) : Text.decode(text, .Windows1252)
}

private func noteMap(scene: *Scene, slot, name, reason: string)
{
    scene.noteIgnored(Format.toString("GoZ % map '%' %", slot, name, reason))
}

private func loadMap(loader: *Ply.TextureLoader, scene: *Scene, directory: maybe string, name, slot: string, hasUvs: bool)->u32
{
    if not name.count
    {
        return NoTexture
    }

    if not hasUvs
    {
        noteMap(scene, slot, name, "needs UV coordinates")
        return NoTexture
    }

    if not directory
    {
        noteMap(scene, slot, name, "needs a model directory")
        return NoTexture
    }

    if loader.files.baseDirectory.toString() != directory
    {
        loader.files = {baseDirectory: String.from(directory)}
    }

    loader.files.sawAmbiguity = false
    let found   = findReference(ref loader.files, name)
    let texture = found.isEmpty() ? NoTexture : loader.load(scene, directory, found.toString())
    if texture == NoTexture
    {
        noteMap(scene, slot, name, loader.files.sawAmbiguity ? "matches several files that differ in case only" : "could not be loaded")
    }

    return texture
}

// Folders of an absolute exporter path that can be found again below the model directory.
private const MaxReferenceFolders = 8_u64

// Returns the file of the model directory that `name`, taken from the file, stands for, or an empty
// string. A relative name must stay in the directory. An absolute one is the path of the exporting
// machine: the longest tail of it that the directory holds wins. A name that differs from its file
// in case only finds it, unless several files do.
func findReference(files: *Obj.FileLocator, name: string)->String
{
    var relative: String
    if not isAbsolute(name)
    {
        return Path.resolveContained(ref relative, name) and not relative.isEmpty() ? files.existingPath(relative.toString()) : String{}
    }

    // Starts of the last components, the file name first.
    var starts: [MaxReferenceFolders + 1] u64
    var count = 0_u64
    for index in reversed(name.count) where name[index] == '/' or name[index] == '\\' or name[index] == ':'
    {
        if index + 1 < name.count
        {
            starts[count] = index + 1
            count         += 1
            if count > MaxReferenceFolders
            {
                break
            }
        }
    }

    for index in reversed(count)
    {
        let tail = name[starts[index] until]
        if Path.resolveContained(ref relative, tail) and not relative.isEmpty()
        {
            let found = files.existingPath(relative.toString())
            if not found.isEmpty() or files.sawAmbiguity
            {
                return found
            }
        }
    }

    return {}
}

private func isAbsolute(name: string)->bool
    => name[0] == '/' or name[0] == '\\' or (name.count >= 2 and name[1] == ':')
