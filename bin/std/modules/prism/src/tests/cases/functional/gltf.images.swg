#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Images are read and decoded by parallel jobs of the import. These tests check that the result
// does not depend on the order the jobs run in: every image lands in its own slot with the pixels
// a lone decode gives, and a failure names the same image whichever job fails first.

// Returns a `width` by `height` RGB image whose bytes follow `seed`.
func patternImage(width, height: s32, seed: u64)->Pixel.Image
{
    var result = Pixel.Image.create(width, height, .RGB8)
    let pixels = result.pixels.storage()
    for i in result.byteCount
    {
        pixels[i] = cast(u8, (i * 7 + seed * 31 + (i >> 5)) & 255)
    }

    return result
}

// Returns a glTF document of version 2.0 whose images are `images`, a JSON array body.
func imagesDocument(images: string)->String => Format.toString(#raw """{"asset": {"version": "2.0"}, "images": [%]}""", images)

// A directory of encoded images, deleted when dropped.
struct ImageFiles
{
    directory: String
    names:     Array!{String}
}

impl ImageFiles
{
    mtd opDrop()
    {
        for name in .names
        {
            discard catch File.delete(Path.combine(.directory, deref name).toString())
        }

        discard catch Directory.delete(.directory.toString())
    }

    // Writes `bytes` as the file `name` of the directory.
    mtd write(name: string, bytes: [..] const u8)
    {
        discard expect File.writeAllBytes(Path.combine(.directory, name).toString(), bytes)
        .names.add(name)
    }
}

// Returns an empty directory of its own under the temporary directory.
func imageFiles()->ImageFiles
{
    var result: #returntype
    result.directory = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("prism-gltf-images-%", Guid128.random()))
    expect Directory.create(result.directory.toString())
    return result
}

// External files and data URIs of different sizes each decode into their own slot, to the pixels
// of a lone decode, wherever the size ordering of the jobs puts them.
#test
{
    var files = imageFiles()
    var encoded: Array!{Array!{u8}}
    var entries: Array!{String}
    for index in 12
    {
        let side  = cast(s32, 4 + ((index * 37) % 11) * 9)
        let image = patternImage(side, side + cast(s32, index), index)
        let bytes = expect image.encodeToBytes("image.png")
        if index % 3 == 1
        {
            entries.add(Format.toString(#raw """{"uri": "data:image/png;base64,%"}""", Base64.encode(bytes.toSlice())))
        }
        else
        {
            let name = Format.toString("image-%.png", index)
            files.write(name, bytes.toSlice())
            entries.add(Format.toString(#raw """{"uri": "%"}""", name))
        }

        encoded.add(#move bytes)
    }

    var list: String
    for entry, index in entries
    {
        list += index ? ", " : ""
        list += deref entry
    }

    let scene = expect Scene.decode(imagesDocument(list), "", files.directory)
    Swag.require(scene.images.count == encoded.count)
    for bytes, index in encoded
    {
        let alone = expect Pixel.Image.decode(bytes.toSlice())
        let image = ref scene.images[index]
        Swag.require(image.width == alone.width and
                     image.height == alone.height and
                     image.pixelFormat == alone.pixelFormat)
        Swag.require(Memory.compare(image.pixels.storage(), alone.pixels.storage(), alone.byteCount) == 0)
    }
}

// The failure reported is the one of the image with the lowest index, though the larger broken
// image starts decoding first.
#test
{
    let valid = expect patternImage(16, 16, 3).encodeToBytes("image.png")
    let image = Format.toString(#raw """{"uri": "data:image/png;base64,%"}""", Base64.encode(valid.toSlice()))
    let json  = imagesDocument(Format.toString(#raw """%, {"uri": "data:image/png;base64,AAAA"}, %, {"uri": "data:image/png;base64,AAAAAAAAAAAAAAAA"}""", image, image))
    Swag.require(Utf8.startsWith(decodeFailure(json), "glTF image 1 cannot be decoded: "))
}

// An external image is checked against the input limit before it is read, and a file that cannot
// be read names the image.
#test
{
    var files = imageFiles()
    let bytes = expect patternImage(32, 32, 5).encodeToBytes("image.png")
    files.write("limit.png", bytes.toSlice())
    let json = imagesDocument(#raw """{"uri": "limit.png"}""")

    var error: Swag.Error
    let options = ImportOptions{maxInputBytes: json.count + bytes.count - 1}
    discard catch Scene.decode(json, "", files.directory, options) into error
    Swag.require(error.value() is Errors.OverflowError)
    Swag.require(Errors.message(error.value()) == Format.toString("glTF input exceeds the limit of % bytes", options.maxInputBytes))

    let scene = expect Scene.decode(json, "", files.directory, {maxInputBytes: json.count + bytes.count})
    Swag.require(scene.images[0].width == 32)

    let missing = decodeFailure(imagesDocument(#raw """{"uri": "missing-image.png"}"""), baseDirectory: files.directory)
    Swag.require(Utf8.startsWith(missing, "glTF image 0 cannot read \"missing-image.png\": "))
}

// With deferred image files, an external image is left undecoded and its file recorded for the
// renderer to stream, while an image inside the document is still decoded.
#test
{
    var files = imageFiles()
    let bytes = expect patternImage(8, 8, 2).encodeToBytes("image.png")
    files.write("deferred.png", bytes.toSlice())
    let json  = imagesDocument(Format.toString(#raw """{"uri": "deferred.png"}, {"uri": "data:image/png;base64,%"}""", Base64.encode(bytes.toSlice())))
    let scene = expect Scene.decode(json, "", files.directory, {deferImageFiles: true})
    Swag.require(scene.images.count == 2 and scene.imageFiles.count == 2)
    Swag.require(scene.images[0].width == 0 and scene.images[1].width == 8)
    Swag.require(Path.fileName(scene.imageFiles[0].path) == "deferred.png" and scene.imageFiles[0].size == bytes.count)
    Swag.require(scene.imageFiles[1].path.isEmpty())
}

// A deferred image file does not count against the input limit: the import does not read it, and
// the budgets of the renderer that streams it bound what it holds.
#test
{
    var files = imageFiles()
    let bytes = expect patternImage(32, 32, 7).encodeToBytes("image.png")
    files.write("streamed.png", bytes.toSlice())
    let json  = imagesDocument(#raw """{"uri": "streamed.png"}""")
    let scene = expect Scene.decode(json, "", files.directory, {maxInputBytes: json.count, deferImageFiles: true})
    Swag.require(scene.imageFiles[0].size == bytes.count and scene.images[0].width == 0)
    Swag.require(decodeFailure(json, {maxInputBytes: json.count}, files.directory) == Format.toString("glTF input exceeds the limit of % bytes", json.count))
}
