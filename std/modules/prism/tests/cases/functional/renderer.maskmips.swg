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
        cook.maskCutoffs.add(cutoff)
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

        var pointBlend = cook
        pointBlend.maskCutoffs.pointMipBlend = true
        Swag.require(pointBlend.recipe("", 0, 0).sourceKey(root, []) != cook.recipe("", 0, 0).sourceKey(root, []))
    }
}

// Across three cutoffs the base fractions differ. The same mip has to reduce
// coverage at the lowest threshold and raise it at the other two.
#test
{
    let image = gradedMaskMipChart()
    let pixels = image.pixels.toSlice()

    const Cutoffs = [64_u32, 128, 192]
    const Wanted = [4_u64, 3, 1]
    const Raw = [5_u64, 2, 0]
    var cook = TextureCook.create(true, .Rgba8, linearLight: true)
    let plain = expect cook.cook(image)
    for cutoff in Cutoffs
    {
        cook.maskCutoffs.add(cutoff)
    }

    let corrected = expect cook.cook(image)
    Swag.require(plain.levels[0].toSlice() == corrected.levels[0].toSlice())
    for cutoff, index in Cutoffs
    {
        Swag.require(coveredAlpha(pixels, cutoff) == Wanted[index] * 16)
        Swag.require(coveredAlpha(plain.levels[2].toSlice(), cutoff) == Raw[index])
        Swag.require(coveredAlpha(corrected.levels[2].toSlice(), cutoff) == Wanted[index])
    }

    let source = [Hash.Md5.compute(pixels)]
    let sharedKey = cook.recipe("", 0, 0).sourceKey(source, [])
    cook.maskCutoffs = {}
    cook.maskCutoffs.add(192)
    Swag.require(cook.recipe("", 0, 0).sourceKey(source, []) != sharedKey)
    cook.maskCutoffs.add(128)
    Swag.require(cook.recipe("", 0, 0).sourceKey(source, []) != sharedKey)
    cook.maskCutoffs.add(64)
    cook.maskCutoffs.add(192)
    Swag.require(cook.recipe("", 0, 0).sourceKey(source, []) == sharedKey)
}

// Tiles with different authored coverage can have the same box-filtered alpha.
// Split the ties for both thresholds and keep the last column of padding clear.
#test
{
    var image = Pixel.Image.create(10, 8, .RGBA8)
    let pixels = image.pixels.toSlice()
    Memory.set(pixels.buffer, 0, pixels.count)
    for i in pixels.count / 4
    {
        let x = i % 10
        let y = i / 10
        if x < 8 and y % 2 == 0
        {
            pixels[i * 4 + 3] = x < 4 ? (x % 2 == 0 ? 255 : 0) : 128
        }
    }

    var cook = TextureCook.create(true, .Rgba8, linearLight: true)
    cook.maskCutoffs.add(128)
    cook.maskCutoffs.add(192)
    let cooked = expect cook.cook(image)
    let mip = cooked.levels[1].toSlice()
    Swag.require(coveredAlpha(mip, 128) == 6 and coveredAlpha(mip, 192) == 2)
    for row in 4
    {
        Swag.require(mip[(row * 5 + 4) * 4 + 3] == 0)
    }
}

// Static uses collect exact cutoffs and uniform animation covers their full range.
// Blending, vertex alpha, mapped opacity and mixed color/data reads keep the ordinary chain.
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
    let pointSampler = cast(u32, scene.samplers.count)
    scene.samplers.add({minFilter: .Nearest, magFilter: .Nearest, mipmapFilter: .Linear})
    scene.textures[0].sampler = pointSampler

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
    clip.channels.add({target: 5, path: .BaseColor})
    scene.animations.add(#move clip)
    scene.materials[5].setTexture(.Opacity, {texture: 6})
    scene.materials[6].setTexture(.Occlusion, {texture: 6})

    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {cook: {directory: directory, racyWindow: 0}})
    expect renderer.upload(ref scene)
    let point = streamed(ref renderer, 0).cook.maskCutoffs
    Swag.require(point.contains(128) and point.pointMipBlend)
    let shared = streamed(ref renderer, 1).cook.maskCutoffs
    Swag.require(shared.contains(128) and shared.contains(192) and not shared.pointMipBlend)
    let animated = streamed(ref renderer, 4).cook.maskCutoffs
    Swag.require(animated.contains(1) and animated.contains(255))
    for index in [2_u32, 3, 5, 6]
    {
        Swag.require(streamed(ref renderer, index).cook.maskCutoffs.isEmpty())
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
    var cutoffs: MaskCutoffs
    cutoffs.add(64)
    Swag.require(MaskCoverage.from(ref image, cutoffs).matches(ref image, ref decoded))
    cutoffs.add(128)
    Swag.require(not MaskCoverage.from(ref image, cutoffs).matches(ref image, ref decoded))

    var cook = TextureCook.create(true, .Bc7, linearLight: true)
    cook.maskCutoffs = cutoffs
    let fallback = expect cook.cook(image)
    Swag.require(fallback.format == .Rgba8 and fallback.levels.count == 3)
    let base = image.flipped()
    Swag.require(fallback.levels[0].toSlice() == base.pixels.toSlice())
    let format = fallback.format
    let repair = expect cook.cook(image, baseFormat: ref format)
    Swag.require(repair.format == format and repair.levels.count == 1)
    Swag.require(repair.levels[0].toSlice() == fallback.levels[0].toSlice())
}
