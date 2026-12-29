#global namespace Ply

using Core

// Loads the image files a PLY header names, from the directory of the document.
struct TextureLoader
{
    options:     ImportOptions
    loadedBytes: u64     // Bytes read so far, the PLY file included.
    files:       Obj.FileLocator     // Finds the images in the directory of the document.
}

impl TextureLoader
{
    // Adds the image `name` to `scene` and returns its texture, or `NoTexture` when the file is
    // missing, broken, over a limit, or not under `baseDirectory`. A name that differs from its file
    // in case only finds it.
    mtd load(scene: *Scene, baseDirectory, name: string)->u32
        where ends scene.textures
    {
        var relative: String
        if Swag.isCancelled() or not Path.resolveContained(ref relative, name) or relative.isEmpty()
        {
            return NoTexture
        }

        // The listings are those of one directory.
        if .files.baseDirectory.toString() != baseDirectory
        {
            .files = {baseDirectory: String.from(baseDirectory)}
        }

        let found = .files.existingPath(relative.toString())
        if found.isEmpty()
        {
            return NoTexture
        }

        let path  = .files.fullPath(found.toString())
        let image = .loadImage(scene, path.toString())
        if image == NoImage
        {
            return NoTexture
        }

        scene.textures.add({image: image})
        return cast(u32, scene.textures.count - 1)
    }

    private mtd loadImage(scene: *Scene, path: string)->u32
    {
        let index = cast(u32, scene.images.count)
        if .options.deferImageFiles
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
        let decoding = Pixel.DecodeOptions{maxInputBytes: remaining,
                                           maxPixels: .options.maxImagePixels,
                                           maxDecodedBytes: .options.maxImageBytes}
        var image = catch decodeTexels(path, bytes.toSlice(), decoding) { return NoImage }
        scene.images.add(#move image)
        if .options.textureCompression != .None
        {
            scene.compressedImages.add(Gltf.blockImage(bytes.toSlice(), .options.textureCompression, decoding))
        }

        return index
    }
}
