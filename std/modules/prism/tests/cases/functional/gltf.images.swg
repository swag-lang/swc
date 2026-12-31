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

    let options = ImportOptions{maxInputBytes: json.count + bytes.count - 1}
    requireError(try Scene.decode(json, "", files.directory, options), Errors.OverflowError, Format.toString("glTF input exceeds the limit of %", Format.byteSize(options.maxInputBytes)))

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
    Swag.require(decodeFailure(json, {maxInputBytes: json.count}, files.directory) == Format.toString("glTF input exceeds the limit of %", Format.byteSize(json.count)))
}

// A deferred range inside a GLB preserves the same limits as an external file.
#test
{
    let scene = expect Scene.load(testFixturePath("cube.glb"), {deferImageFiles: true, maxImagePixels: 3, maxImageBytes: 12})
    Swag.require(scene.imageFiles.count == 1 and scene.images[0].width == 0)
    let image = ref scene.imageFiles[0]
    Swag.require(image.offset > 0 and image.maxPixels == 3 and image.maxDecodedBytes == 12)

    let stream = ImageStreaming.create({}, null, false)
    defer ImageStreaming.close(stream)
    stream.loader = Streaming.Loader.create({manual: true})
    stream.add(0, deref image, {color: true})
    let request = stream.images[0].whole
    stream.loader.waitFor(request)
    Swag.require(stream.loader.state(request) == .Failed)
}

// A specular-glossiness material is a surface without metalness that keeps its reflectance, and its
// glossiness becomes a roughness image, one per factor, even when image files are left undecoded.
#test
{
    var files = imageFiles()
    var gloss = Pixel.Image.create(2, 1, .RGBA8)
    let texels: [8] u8 = [200, 100, 50, 255, 200, 100, 50, 51]
    Memory.copy(gloss.pixels.storage(), texels.buffer, texels.count)
    files.write("gloss.png", (expect gloss.encodeToBytes("gloss.png")).toSlice())
    files.write("color.png", (expect patternImage(4, 4, 1).encodeToBytes("color.png")).toSlice())

    let json = #raw """
        {"asset": {"version": "2.0"}, "extensionsUsed": ["KHR_materials_pbrSpecularGlossiness"],
        "extensionsRequired": ["KHR_materials_pbrSpecularGlossiness"],
        "images": [{"uri": "color.png"}, {"uri": "gloss.png"}],
        "samplers": [{"wrapS": 33071}],
        "textures": [{"source": 0}, {"source": 1, "sampler": 0}],
        "materials": [
        {"pbrMetallicRoughness": {"baseColorFactor": [0, 0, 0, 1], "baseColorTexture": {"index": 1}},
        "extensions": {"KHR_materials_pbrSpecularGlossiness": {
        "diffuseFactor": [0.5, 0.25, 1, 0.75], "diffuseTexture": {"index": 0, "texCoord": 1},
        "specularFactor": [1, 0.5, 0], "specularGlossinessTexture": {"index": 1, "texCoord": 2}}}},
        {"extensions": {"KHR_materials_pbrSpecularGlossiness": {"specularFactor": [0.04, 0.04, 0.04], "glossinessFactor": 0.25}}},
        {"extensions": {"KHR_materials_pbrSpecularGlossiness": {"glossinessFactor": 0.5, "specularGlossinessTexture": {"index": 1}}}},
        {"extensions": {"KHR_materials_pbrSpecularGlossiness": {"glossinessFactor": 0.5, "specularGlossinessTexture": {"index": 1}}}},
        {"extensions": {"KHR_materials_pbrSpecularGlossiness": {}}}]}
        """
    for isDeferred in [false, true]
    {
        let scene = expect Scene.decode(json, "", files.directory, {deferImageFiles: isDeferred})
        Swag.require(scene.ignoredExtensions.isEmpty())

        let first = ref scene.materials[0]
        Swag.require(first.metallic == 0 and
                     first.roughness == 1 and
                     first.baseColor == Vector4{0.5, 0.25, 1, 0.75})
        Swag.require(first.specular.color.isEqualEpsilon({25, 12.5, 0}, 1e-3))
        Swag.require(first.texture(.BaseColor).texture == 0 and first.texture(.BaseColor).texCoord == 1)
        Swag.require(first.texture(.SpecularColor).texture == 1 and first.texture(.MetallicRoughness).texCoord == 2)

        // Without an image, the factors alone give a plain dielectric.
        let plain = ref scene.materials[1]
        Swag.require(plain.roughness == 0.75 and
                     plain.specular.color.isEqualEpsilon({1, 1, 1}, 1e-5) and
                     plain.textureMask() == 0)
        Swag.require(scene.materials[4].roughness == 0 and scene.materials[4].baseColor == Vector4{1, 1, 1, 1})

        // The images made from the glossiness follow those of the document.
        Swag.require(scene.images.count == 4 and scene.textures.count == 4 and scene.compressedImages.count == 4)
        Swag.require(scene.images[0].isValid() != isDeferred and scene.images[1].isValid())
        Swag.require(not isDeferred or scene.imageFiles.count == 4)

        func roughnessAt(scene: *const Scene, material: u64, column: s32)->u8
        {
            let texture = ref scene.textures[scene.materials[material].texture(.MetallicRoughness).texture]
            Swag.require(texture.sampler == 0)
            return scene.images[texture.image].pixelColor(column, 0).g
        }

        Swag.require(roughnessAt(ref scene, 0, 0) == 0 and roughnessAt(ref scene, 0, 1) == 204)
        Swag.require(roughnessAt(ref scene, 2, 0) == 128 and roughnessAt(ref scene, 2, 1) == 230)
        Swag.require(scene.materials[2].texture(.MetallicRoughness).texture == scene.materials[3].texture(.MetallicRoughness).texture)
    }

    // The images made count against a limit of their own, since a small file can ask for many.
    const Many = #raw """
        {"asset": {"version": "2.0"}, "images": [{"uri": "gloss.png"}], "textures": [{"source": 0}], "materials": [
        {"extensions": {"KHR_materials_pbrSpecularGlossiness": {"glossinessFactor": 0.1, "specularGlossinessTexture": {"index": 0}}}},
        {"extensions": {"KHR_materials_pbrSpecularGlossiness": {"glossinessFactor": 0.2, "specularGlossinessTexture": {"index": 0}}}}]}
        """
    requireError(try Scene.decode(Many, "", files.directory, {maxImageBytes: 8}), Errors.OverflowError)
}
