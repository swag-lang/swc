#global private

using Core

// A float image of one color above one, with the alpha asked.
func hdrImage(width, height: s32, color: Math.Vector4)->Pixel.Image
{
    var image = Pixel.Image.create(width, height, .RGBAF32)
    let bytes = image.pixels.toSlice()
    for pixel in cast(u64, width) * cast(u64, height)
    {
        Slice.storeAt(bytes, pixel * 16, color.x)
        Slice.storeAt(bytes, pixel * 16 + 4, color.y)
        Slice.storeAt(bytes, pixel * 16 + 8, color.z)
        Slice.storeAt(bytes, pixel * 16 + 12, color.w)
    }

    return image
}

func hdrRecipe()->TextureCook
{
    var cook = TextureCook.create(true, .Bc7, linearLight: true)
    cook.candidate = .Bc1
    cook.hdrBlocks = true
    return cook
}

// Opaque float color cooks to a whole chain of BC6H blocks, which keeps radiance above one.
#test
{
    let cooked = expect hdrRecipe().cook(hdrImage(16, 8, {4, 1, 0.5, 1}))
    Swag.require(cooked.format == .Bc6hUfloat)
    Swag.require(cooked.levels.count == 5)
    Swag.require(cooked.levels[0].count == 8 * 16)
    Swag.require(cooked.levels[4].count == 16)

    let expected = expect Pixel.CompressedTextureSource.encode(hdrImage(16, 8, {4, 1, 0.5, 1}), .BC6HUnsigned)
    for value, i in cooked.levels[0]
    {
        Swag.require(value == expected.data()[i])
    }
}

// A negative color needs the signed blocks.
#test
{
    let cooked = expect hdrRecipe().cook(hdrImage(4, 4, {-2, 1, 0.5, 1}))
    Swag.require(cooked.format == .Bc6hSfloat)
}

// BC6H has no alpha, data is not color, and a device that cannot sample BC6H keeps eight bits.
#test
{
    let transparent = expect hdrRecipe().cook(hdrImage(8, 8, {4, 1, 0.5, 0.5}))
    Swag.require(transparent.format == .Bc7)

    var data = hdrRecipe()
    data.linearLight = false
    data.candidate   = .Rgba8
    Swag.require((expect data.cook(hdrImage(8, 8, {4, 1, 0.5, 1}))).format == .Bc7)

    var unsupported = hdrRecipe()
    unsupported.hdrBlocks = false
    Swag.require((expect unsupported.cook(hdrImage(8, 8, {4, 1, 0.5, 1}))).format == .Bc1)
}

// The packs of a renderer that samples BC6H differ from those of one that does not.
#test
{
    var without = hdrRecipe()
    without.hdrBlocks = false
    let digests = [Hash.Md5.compute("source")]
    Swag.require(hdrRecipe().recipe("", 0, 0).sourceKey(digests, []) != without.recipe("", 0, 0).sourceKey(digests, []))
}

// An EXR file streamed by path cooks to BC6H, publishes its pack, and the next run reads it.
#test
{
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = Path.combine(directory, "lamp.exr")
    let bytes = expect hdrImage(512, 256, {4, 1, 0.5, 1}).encodeToBytes(".exr")
    discard expect File.writeAllBytes(path.toString(), bytes.toSlice())

    var cache: Cook.Cache
    cache.open({tiers: [{path: directory}]})
    for pass in 2
    {
        let streaming = ImageStreaming.create({}, ref cache, true)
        defer ImageStreaming.close(streaming)
        streaming.loader = Streaming.Loader.create({manual: true})
        streaming.images.add({path: path.toString(), size: bytes.toSlice().count, cook: hdrRecipe()})
        let image = ref streaming.images[0]
        streaming.beginCooked(image)
        streaming.loader.waitFor(image.head)
        if pass == 0
        {
            streaming.readLookup(image)
            streaming.loader.waitFor(image.whole)
            Swag.require(streaming.loader.state(image.whole) == .Ready)
            let head = readLevelsHeader(streaming.loader.data(image.whole))
            // The decode delivers the small levels; the finer ones stream from the published pack.
            Swag.require(head.format == .Bc6hUfloat and head.width == 128 and head.height == 64)
            cache.waitPublications()
        }
        else
        {
            streaming.readLookup(image)
            Swag.require(not image.cookPath.isEmpty(), "the pack of the first run was not found")
            streaming.loader.waitFor(image.head)
            streaming.readCookedHeader(image)
            Swag.require(image.pack != null)
            Swag.require(image.packFormat == .Bc6hUfloat)
        }
    }
}
