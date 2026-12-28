#global private

using Core

func coveredAlpha(pixels: [..] const u8, cutoff: u32)->u64
{
    var result = 0_u64
    for i in pixels.count / 4 where pixels[i * 4 + 3] >= cutoff
    {
        result += 1
    }

    return result
}

// A coarse box keeps one eighth of the authored area. Filtering the adjusted alpha again
// would change which strip passes the cutoff on the following mips.
#test
{
    let image = maskMipChart()
    var plain = TextureCook.create(true, .Rgba8, linearLight: true)
    let averaged = expect plain.cook(image)
    for cutoff in [64_u32, 128, 192]
    {
        var cook = plain
        cook.maskCutoff = cutoff
        let corrected = expect cook.cook(image)
        Swag.require(corrected.levels[0].toSlice() == averaged.levels[0].toSlice())
        Swag.require(coveredAlpha(corrected.levels[0].toSlice(), cutoff) == 128 * 64 / 8)
        for level in 2 to 4
        {
            let raw = averaged.levels[level].toSlice()
            let mask = corrected.levels[level].toSlice()
            Swag.require(coveredAlpha(mask, cutoff) == mask.count / 32)
            if cutoff >= 128
            {
                Swag.require(coveredAlpha(raw, cutoff) == 0)
            }

            for value, index in raw where index % 4 != 3 or value == 0
            {
                Swag.require(value == mask[index])
            }
        }

        let root = [Hash.Md5.compute(image.pixels.toSlice())]
        Swag.require(cook.recipe("", 0, 0).sourceKey(root, []) != plain.recipe("", 0, 0).sourceKey(root, []))
    }
}

// Only the common static cutoff can correct a shared file. Blending, a second cutoff,
// a colored variant, animation, and multiplied opacity each need the ordinary chain.
#test
{
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path = Path.combine(directory, "cutout.png")
    let image = maskMipChart()
    discard expect File.writeAllBytes(path.toString(), expect image.encode("cutout.png"))
    var scene = texturedSquares(7, {})
    for index in 7_u32
    {
        addImageFile(ref scene, path)
        scene.materials[index].alphaMode = .Mask
        scene.materials[index].alphaCutoff = 0.75
    }

    scene.materials[0].baseColor.w = 0.8
    scene.materials[0].alphaCutoff = 0.4

    var alternate = scene.materials[1]
    alternate.alphaCutoff = 0.5
    scene.materials.add(alternate)
    alternate = scene.materials[2]
    alternate.alphaMode = .Blend
    scene.materials.add(alternate)

    scene.variants.add(String.from("Colored"))
    let primitive = ref scene.meshes[0].primitives[0]
    // The first mask ignores these vertex alpha values. Its variant reads them.
    scene.materials[0].vertexColorChannels = .Rgb
    primitive.colors.add([{1, 1, 1, 0.5}, {1, 1, 1, 0.75}, {1, 1, 1, 1}, {1, 1, 1, 1}])
    primitive.variants.add({variant: 0, material: 3})

    var clip: Animation
    clip.channels.add({target: 4, path: .AlphaCutoff})
    scene.animations.add(#move clip)
    scene.materials[5].setTexture(.Opacity, {texture: 6})
    scene.materials[6].setTexture(.Occlusion, {texture: 6})

    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {cook: {directory: directory, racyWindow: 0}})
    expect renderer.upload(ref scene)
    Swag.require(streamed(ref renderer, 0).cook.maskCutoff == 128)
    for index in 1_u32 until 7
    {
        Swag.require(streamed(ref renderer, index).cook.maskCutoff == 0)
    }
}

// Color and alpha share BC7 selectors. If a level crosses the cutoff under
// compression, the whole chain and a repaired base use the same raw format.
#test
{
    var image = Pixel.Image.create(4, 4, .RGBA8)
    let pixels = image.pixels.toSlice()
    for i in 16_u32
    {
        pixels[i * 4]     = cast(u8, (i * 73) % 256)
        pixels[i * 4 + 1] = cast(u8, (i * 123 + 100) % 256)
        pixels[i * 4 + 2] = cast(u8, (i * 211 + 64) % 256)
        pixels[i * 4 + 3] = 127 + cast(u8, i % 2)
    }

    let archive = expect Pixel.CompressedTextureSource.encode(image, .BC7)
    let decoded = expect archive.decode()
    Swag.require(not MaskCoverage{cutoff: 128}.matches(ref image, ref decoded))

    var cook = TextureCook.create(true, .Bc7, linearLight: true)
    cook.maskCutoff = 128
    let fallback = expect cook.cook(image)
    Swag.require(fallback.format == .Rgba8 and fallback.levels.count == 3)
    let base = image.flipped()
    Swag.require(fallback.levels[0].toSlice() == base.pixels.toSlice())
    let format = fallback.format
    let repair = expect cook.cook(image, baseFormat: ref format)
    Swag.require(repair.format == format and repair.levels.count == 1)
    Swag.require(repair.levels[0].toSlice() == fallback.levels[0].toSlice())
}
