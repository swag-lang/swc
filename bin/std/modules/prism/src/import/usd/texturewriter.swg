#global namespace Usd

using Core, Core.Math

// A decoded image to encode, and the texture file that receives it.
struct TextureEncoding
{
    image: u32     // Index in `Scene.images`.
    file:  u32     // Index in `SceneWriter.textures`.
}

// Encodes the images of a scene as files that USD viewers read: PNG, JPEG and OpenEXR.
impl SceneWriter
{
    // Encodes scene image `image` into `textures`, named after `name` when its file gives no name,
    // and returns its path relative to the layer. Returns an empty string for an image that the
    // importer could not read.
    //
    // An image left in its file is copied unchanged when viewers read its format. Any other is
    // written as PNG, or as OpenEXR when its pixels are floating-point. The images already decoded
    // stay without content until [[encodeTextures]].
    mtd addTextureFile(image: u32, name: string)->String fail
    {
        var file: PackageFile
        var extension = ""
        var givenName = name
        let isDecoded = .scene.images[image].isValid()
        if isDecoded
        {
            extension = imageExtension(.scene.images[image])
            .encodings.add({image, cast(u32, .textures.count)})
        }
        else if .isStored(image)
        {
            let source = ref .scene.imageFiles[image]
            let bytes  = try readImageFile(source, image)
            givenName = source.name.isEmpty() ? name : source.name.toString()
            extension = nativeExtension(bytes.toSlice())
            if extension.count
            {
                file.bytes = #move bytes
            }
            else
            {
                let pixels = try decodeImageFile(bytes.toSlice(), source, image)
                extension  = imageExtension(pixels)
                file.bytes = try encodeImage(pixels, extension, image)
            }
        }
        else
        {
            return {}
        }

        file.path = .texturePath(givenName, image)
        file.path += extension
        let result = file.path
        .textures.add(#move file)
        return result
    }

    // Returns a new path without extension, named after `name`, for scene image `image`.
    mtd texturePath(name: string, image: u32)->String
    {
        // Image names are often file names: the extension is the one of the format written.
        let stem = Path.isValidPathName(name) ? Path.fileNameWithoutExtension(name) orelse "" : name
        return Format.toString("%/%", .textureDirectory, .claimName("textures", stem, Format.toString("image%", image)))
    }

    // Encodes the images that [[addTextureFile]] put off, in parallel. When several fail, the
    // failure is the one of the first.
    mtd encodeTextures() fail
    {
        var failures: Array!{Swag.Error}
        failures.resize(.encodings.count)

        // The largest images start first, so that none ends the export alone.
        let scene = .scene
        var order: Array!{u32}
        for index in cast(u32, .encodings.count)
        {
            order.add(index)
        }

        func pixelBytes(scene: *const Scene, encoding: TextureEncoding)->u64 => scene.images[encoding.image].pixels.count

        let encodings = .encodings.toSlice()
        order.sort(func|scene, encodings|(a, b)->s32
        {
            let first  = pixelBytes(scene, encodings[a])
            let second = pixelBytes(scene, encodings[b])
            return first != second ? second <=> first : a <=> b
        })

        let textures = .textures.toSlice()
        let results  = failures.toSlice()
        var graph: Threading.TaskGraph
        for index in order
        {
            discard graph.add(func|scene, encodings, textures, results, index|(_)
            {
                if Swag.isCancelled()
                {
                    return
                }

                let encoding = encodings[index]
                let file     = ref textures[encoding.file]
                let format   = imageExtension(scene.images[encoding.image])
                catch { file.bytes = try encodeImage(scene.images[encoding.image], format, encoding.image); } into results[index]
            })
        }

        try graph.run()
        try checkImportCancellation("USD")
        for ref failure in failures where not failure.isEmpty()
        {
            fail failure.value()
        }
    }

    // Reports whether scene image `image` was left in its file by the importer.
    mtd const isStored(image: u32)->bool => image < .scene.imageFiles.count and not .scene.imageFiles[image].path.isEmpty()
}

func encodeImage(image: Pixel.Image, extension: string, index: u32)->Array!{u8} fail
{
    return catch image.encodeToBytes(extension) as e
    {
        fail unsupportedError("USD cannot store image %: %", index, Errors.message(e))
    }
}

func decodeImageFile(bytes: [..] const u8, source: ImageFile, index: u32)->Pixel.Image fail
{
    return catch Pixel.Image.decode(bytes) as e
    {
        fail invalidError("USD cannot store image %: \"%\" cannot be decoded: %", index, source.path, Errors.message(e))
    }
}

func readImageFile(source: ImageFile, index: u32)->Array!{u8} fail
{
    var result: #returntype
    catch
    {
        var stream = try File.openRead(source.path)
        let size   = try stream.size()
        if source.offset <= size and source.size <= size - source.offset
        {
            try stream.seek(.Begin, source.offset)
            result.resize(source.size)
            result.resize(try stream.read(result.toSlice()))
        }
    } as e
    {
        fail invalidError("USD cannot store image %: \"%\" cannot be read: %", index, source.path, Errors.message(e))
    }

    if result.isEmpty() or result.count != source.size
    {
        fail invalidError("USD cannot store image %: \"%\" is shorter than when the scene was imported", index, source.path)
    }

    return result
}

// Returns the extension of an encoded image that USD viewers read, or an empty string.
private func nativeExtension(bytes: [..] const u8)->string
{
    const Png  = [0x89_u8, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    const Jpeg = [0xFF_u8, 0xD8, 0xFF]
    const Exr  = [0x76_u8, 0x2F, 0x31, 0x01]
    if Utf8.startsWith(bytes, Png)
    {
        return ".png"
    }

    if Utf8.startsWith(bytes, Jpeg)
    {
        return ".jpg"
    }

    return Utf8.startsWith(bytes, Exr) ? ".exr" : ""
}

// Returns the extension of the format that keeps the pixels of `image`.
func imageExtension(image: Pixel.Image)->string
{
    switch image.pixelFormat
    {
    case .GrayF16, .GrayAlphaF16, .GrayF32, .GrayAlphaF32, .RGBF16, .RGBAF16, .RGBF32, .RGBAF32: return ".exr"
    default: return ".png"
    }
}
