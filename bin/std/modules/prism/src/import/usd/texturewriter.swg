#global namespace Usd

using Core, Core.Math

// Encodes the images of a scene as files that USD viewers read: PNG, JPEG and OpenEXR.
impl SceneWriter
{
    // Encodes scene image `image` into `textures`, named after `name` when its file gives no name,
    // and returns its path relative to the layer. Returns an empty string for an image that the
    // importer could not read.
    //
    // An image left in its file is copied unchanged when viewers read its format. Any other is
    // written as PNG, or as OpenEXR when its pixels are floating-point.
    mtd addTextureFile(image: u32, name: string)->String fail
    {
        var file: PackageFile
        var extension = ""
        var givenName = name
        let isDecoded = .scene.images[image].isValid()
        if isDecoded
        {
            extension  = imageExtension(.scene.images[image])
            file.bytes = try encodeImage(.scene.images[image], extension, image)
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
                let pixels = catch Pixel.Image.decode(bytes.toSlice()) as e
                {
                    fail invalidError("USD cannot store image %: \"%\" cannot be decoded: %", image, source.path, Errors.message(e))
                }

                extension  = imageExtension(pixels)
                file.bytes = try encodeImage(pixels, extension, image)
            }
        }
        else
        {
            return {}
        }

        // Image names are often file names: the extension is the one of the format written.
        let stem = Path.isValidPathName(givenName) ? Path.fileNameWithoutExtension(givenName) orelse "" : givenName
        file.path = Format.toString("%/%", .textureDirectory, .claimName("textures", stem, Format.toString("image%", image)))
        file.path += extension
        let result = file.path
        .textures.add(#move file)
        return result
    }

    // Reports whether scene image `image` was left in its file by the importer.
    mtd const isStored(image: u32)->bool => image < .scene.imageFiles.count and not .scene.imageFiles[image].path.isEmpty()
}

private func encodeImage(image: Pixel.Image, extension: string, index: u32)->Array!{u8} fail
{
    return catch image.encodeToBytes(extension) as e
    {
        fail unsupportedError("USD cannot store image %: %", index, Errors.message(e))
    }
}

private func readImageFile(source: ImageFile, index: u32)->Array!{u8} fail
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
private func imageExtension(image: Pixel.Image)->string
{
    switch image.pixelFormat
    {
    case .GrayF16, .GrayAlphaF16, .GrayF32, .GrayAlphaF32, .RGBF16, .RGBAF16, .RGBF32, .RGBAF32: return ".exr"
    default: return ".png"
    }
}
