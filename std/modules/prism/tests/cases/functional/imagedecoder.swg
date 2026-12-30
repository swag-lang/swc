#global private

using Core, Core.Math

const Width  = 64_u32
const Height = 40_u32
const Camera = OrbitCamera{distance: 3, sceneRadius: 2, halfHeight: 1.15}

// Reads bare BGRA rows stored from the bottom, as an asset container can hold them.
struct BareImageDecoder {}

impl IImageDecoder for BareImageDecoder
{
    mtd impl decodeImage(source, parameters: [..] const u8, options: Pixel.DecodeOptions)->Pixel.Image fail
    {
        if parameters.count != 2 or source.count != cast(u64, parameters[0]) * parameters[1] * 4
        {
            fail Errors.InvalidFormatError{"truncated bare image"}
        }

        try options.checkImage(parameters[0], parameters[1], .RGBA8)
        var image = Pixel.Image.create(parameters[0], parameters[1], .RGBA8)
        Memory.copy(image.pixels.storage(), source.buffer, source.count)
        swapRedBlue(ref image)
        return #move image
    }
}

func swapRedBlue(image: *Pixel.Image)
{
    for index in image.pixels.count / 4
    {
        swap(ref image.pixels[index * 4], ref image.pixels[index * 4 + 2])
    }
}

func checkerImage()->Pixel.Image
{
    var image = Pixel.Image.create(8, 8, .RGBA8)
    for index in 64_u64
    {
        let red = (index % 8 < 4) != (index / 8 < 4)
        image.pixels[index * 4]     = red ? 230 : 20
        image.pixels[index * 4 + 1] = 60
        image.pixels[index * 4 + 2] = red ? 20 : 230
        image.pixels[index * 4 + 3] = 255
    }

    return image
}

func texturedQuad(file: ImageFile)->Scene
{
    var result: #returntype
    result.images.add({})
    result.imageFiles.add(file)
    result.textures.add({image: 0})
    var material = Material{unlit: true}
    material.setTexture(.BaseColor, {texture: 0})
    result.materials.add(#move material)

    var surface = primitiveOf(0)
    addQuad(ref surface, {-0.8, -0.8, 0}, {1.6, 0, 0}, {0, 1.6, 0})
    surface.texCoordSets.resize(1)
    surface.texCoordSets[0].add([Vector2{0, 0}, {1, 0}, {1, 1}, {0, 1}])
    var parts: Array!{Primitive}
    parts.add(#move surface)
    placeMesh(ref result, #move parts)
    return result
}

// A source range which is not an image file streams through the decoder its importer selected.
#test
{
    const Prefix = 24_u64
    let folder = CookDirectory.create("prism-image-decoder")
    let image  = checkerImage()

    let png     = folder.file("checker.png")
    let encoded = expect image.encode(".png")
    expect File.writeAllBytes(png, encoded)

    var stored = image
    swapRedBlue(ref stored)
    var container: Array!{u8}
    container.resize(Prefix)
    container.add(stored.pixels.toSlice())
    container.add([1_u8, 2, 3])
    let bare = folder.file("checker.asset")
    expect File.writeAllBytes(bare, container.toSlice())

    let decoder = ImageDecoder.create!{BareImageDecoder}(1, 8, 8, [8_u8, 8])
    let files: [2] ImageFile = [{path: png, size: encoded.count()},
                                {path: bare, offset: Prefix, size: stored.pixels.count, decoder: decoder}]
    var frames: [2] Pixel.Image
    for file, index in files
    {
        var rig = expect GoldenRig.open(checked: true)
        defer rig.close()
        var scene = texturedQuad(file)
        rig.renderer.settings.environmentIntensity = 1
        expect rig.renderer.upload(ref scene)
        var world: RenderWorld
        world.extract(ref scene)
        let target = expect rig.gpu.createTarget({width: Width, height: Height})
        defer rig.gpu.destroyTarget(target)
        drawViewUntil(rig.renderer, ref world, Camera, target, Swag.U64.Max,
                      func(renderer: *Renderer)->bool => renderer.imageStreamingStats().drawable == 1)
        frames[index] = expect rig.frame(ref world, Camera, Width, Height)
    }

    let shown = frames[0].pixelColor(Width / 2 - 6, Height / 2 - 6)
    Swag.require(shown.r > 150 or shown.b > 150)
    Swag.require(frames[0].pixels.toSlice() == frames[1].pixels.toSlice())
}

// The implementation, its version and its parameters each select another cooked copy.
#test
{
    func keyOf(decoder: ImageDecoder)->Cook.Key
    {
        var cook = TextureCook.create(true, .Bc7, linearLight: true)
        cook.decoder = decoder.isEmpty() ? null : ref decoder
        return cook.recipe("", 0, 0).sourceKey([Hash.Md5.compute("same bytes")], [])
    }

    let base = keyOf(ImageDecoder.create!{BareImageDecoder}(1, 8, 8, [8_u8, 8]))
    Swag.require(base == keyOf(ImageDecoder.create!{BareImageDecoder}(1, 8, 8, [8_u8, 8])))
    Swag.require(base != keyOf({}))
    Swag.require(base != keyOf(ImageDecoder.create!{BareImageDecoder}(2, 8, 8, [8_u8, 8])))
    Swag.require(base != keyOf(ImageDecoder.create!{BareImageDecoder}(1, 8, 8, [4_u8, 16])))
}

// A decoder cannot deliver another extent than the one admitted.
#test
{
    let pixels = checkerImage()
    let decoder = ImageDecoder.create!{BareImageDecoder}(1, 4, 8, [8_u8, 8])
    requireError(try decoder.decode(pixels.pixels.toSlice()))
}
