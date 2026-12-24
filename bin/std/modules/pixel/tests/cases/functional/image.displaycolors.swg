#global private

using Swag, Core

// Eight patches of Display P3, and their sRGB values from Little CMS.
const Patches: [8] u32 = [0x000000, 0xFFFFFF, 0xC83C28, 0x28B446, 0x323CC8, 0x808080, 0xFADC1E, 0x6432C8]
const Shown:   [8] u32 = [0x000000, 0xFFFFFF, 0xD92A17, 0x00B731, 0x2F3CD0, 0x808080, 0xFFDB00, 0x6C2FD0]
const Turned:  [8] u32 = [0x00B731, 0x2F3CD0, 0x808080, 0xFFDB00, 0x6C2FD0, 0x000000, 0xFFFFFF, 0xD92A17]

func requirePatches(image: *const Image, side: s32, expected: [..] const u32, tolerance = 1)
{
    for color, index in expected
    {
        let pixel = image.pixelColor(cast(s32, index) * side + side / 2, side / 2)
        Swag.require(Math.abs(pixel.r - cast(s32, color >> 16)) <= tolerance and
                     Math.abs(pixel.g - cast(s32, color >> 8 & 0xFF)) <= tolerance and
                     Math.abs(pixel.b - cast(s32, color & 0xFF)) <= tolerance,
                     Format.toString("patch %: %", index, pixel).toString())
    }
}

// A picture decoded for display has the sRGB values of its profile, and any other decoding keeps the stored samples.
#test
{
    for name in ["icc-p3.tif", "icc-p3.jpg"]
    {
        let path   = getTestFixturePath(name)
        let stored = expect Image.load(path)
        requirePatches(ref stored, 8, Patches, 2)
        Swag.require(not stored.hasDisplayColors())

        let shown = expect Image.load(path, {useDisplayColors: true})
        requirePatches(ref shown, 8, Shown, 2)
        Swag.require(shown.hasDisplayColors() and shown.pixelFormat == stored.pixelFormat)

        // The profile must not describe the pixels any more.
        var again = shown
        again.convertToDisplayColors()
        Swag.require(Slice.equals(again.pixels.toSlice(), shown.pixels.toSlice()))
        let bare = expect Image.load(path, {useDisplayColors: true, decodeMetadata: false})
        Swag.require(bare.metadata.isEmpty() and Slice.equals(bare.pixels.toSlice(), shown.pixels.toSlice()))
    }

    let bytes  = expect File.readAllBytes(getTestFixturePath("icc-p3.jpg"))
    let direct = expect Jpg.decodePreview(bytes.toSlice(), 4, {useDisplayColors: true, decodeMetadata: false})
    Swag.require(direct.width == 16 and direct.metadata.isEmpty())
    requirePatches(ref direct, 2, Shown, 2)

    // A picture inside a drawing is always shown.
    let markup = Format.toString("<svg xmlns='http://www.w3.org/2000/svg' width='64' height='8'>" +
                                 "<image href='data:image/jpeg;base64,%' width='64' height='8'/></svg>",
                                 Base64.encode(bytes.toSlice()))
    let drawing = expect Svg.Drawing.parse(markup.toString())
    let raster  = drawing.rasterize(64, 8, 1)
    requirePatches(ref raster, 8, Shown, 2)
}

// The regions, the previews and the frames of a reader show the same colors.
#test
{
    func checkFrame(reader: *ImageReader, index: u32, expected: [..] const u32)
    {
        let image = expect reader.read(index)
        requirePatches(ref image, 8, expected)
        Swag.require(image.hasDisplayColors())
    }

    var reader = expect ImageReader.map(getTestFixturePath("icc-p3.tif"), {useDisplayColors: true})
    Swag.require(reader.canReadRegion(0))
    checkFrame(ref reader, 0, Shown)
    let region = expect reader.readRegion(0, 8, 0, 24, 8)
    requirePatches(ref region, 8, Shown[1 until 4])
    Swag.require(region.hasDisplayColors())
    let coarse = expect reader.readRegion(0, 0, 0, 64, 8, 4)
    requirePatches(ref coarse, 2, Shown)
    let preview = expect reader.readPreview(0, 16)
    requirePatches(ref preview.image, 2, Shown)

    var movie = expect ImageReader.load(getTestFixturePath("icc-p3-animated.webp"), {useDisplayColors: true})
    Swag.require(movie.info.frames.count == 2)
    checkFrame(ref movie, 0, Shown)
    checkFrame(ref movie, 1, Turned)
    checkFrame(ref movie, 0, Shown)
}

// Nothing changes without a usable profile, nor with one of sRGB.
#test
{
    let plain = expect Image.load(getTestFixturePath("icc-srgb.tif"))
    let shown = expect Image.load(getTestFixturePath("icc-srgb.tif"), {useDisplayColors: true})
    Swag.require(Slice.equals(plain.pixels.toSlice(), shown.pixels.toSlice()))
    Swag.require(not shown.hasDisplayColors() and shown.metadata.count == 1 and shown.metadata[0].isTag("ICC"))

    var damaged = expect Image.load(getTestFixturePath("icc-p3.tif"))
    let pixels  = damaged.pixels
    for size in [200_u64, 131, 1]
    {
        damaged.metadata[0].value.resize(size)
        damaged.convertToDisplayColors()
        Swag.require(not damaged.hasDisplayColors() and Slice.equals(damaged.pixels.toSlice(), pixels.toSlice()))
    }

    damaged.metadata.clear()
    damaged.convertToDisplayColors()
    Swag.require(Slice.equals(damaged.pixels.toSlice(), pixels.toSlice()))
}

// A damaged profile leaves the picture of its file readable.
#test
{
    // The directory entry of the profile, whose type becomes one that no profile has.
    const Entry: [4] u8 = [0x73, 0x87, 0x07, 0x00]
    var bytes = expect File.readAllBytes(getTestFixturePath("icc-p3.tif"))
    var at    = 0_u64
    while not Slice.equals(bytes.toSlice()[at until at + Entry.count], Entry)
    {
        at += 1
    }

    bytes[at + 2] = 5
    let image = expect Image.decode("damaged.tif", bytes.toSlice(), {useDisplayColors: true})
    requirePatches(ref image, 8, Patches)
    Swag.require(image.metadata.isEmpty())
}

// Large pictures use prepared tables, which agree with the transform of each pixel in every integer format.
#test
{
    const Width  = 320_s32
    const Height = 240_s32

    // Returns the mean difference between the two ways, and checks the largest one.
    func check(profileName: string, format: PixelFormat, tolerance: s32)->f32
    {
        let profile = (expect Image.load(getTestFixturePath(profileName))).metadata[0]
        var source  = Image.create(Width, Height, .RGBA8)
        for index in cast(u64, Width * Height)
        {
            let pixel = source.pixels.storage() + index * 4
            pixel[0] = cast(u8, index % 320 * 255 / 319)
            pixel[1] = cast(u8, index / 320 * 255 / 239)
            pixel[2] = cast(u8, index * 7 & 0xFF)
            pixel[3] = 200
        }

        source.convertTo(format)
        var large = source
        large.metadata.add(profile)
        large.convertToDisplayColors()
        Swag.require(large.hasDisplayColors())
        var total: u64
        for line in 18
        {
            let y   = cast(s32, line) * 13
            var row = source.cropped(0, y, Width, 1)
            row.metadata.clear()
            row.metadata.add(profile)
            row.convertToDisplayColors()
            Swag.require(row.hasDisplayColors())
            for x in Width
            {
                let one   = large.pixelColor(x, y)
                let two   = row.pixelColor(x, 0)
                let red   = Math.abs(cast(s32, one.r) - two.r)
                let green = Math.abs(cast(s32, one.g) - two.g)
                let blue  = Math.abs(cast(s32, one.b) - two.b)
                total += cast(u64, red + green + blue)
                Swag.require(one.a == two.a and Math.max(red, green, blue) <= tolerance,
                             Format.toString("%: % %", format, one, two).toString())
            }
        }

        return cast(f32, total) / cast(f32, 18 * Width * 3)
    }

    for format in [PixelFormat.RGB8, .BGR8, .RGBA8, .BGRA8, .RGB16, .RGBA16]
    {
        Swag.require(check("icc-p3.tif", format, 1) < 0.1)

        // The grid of a lookup profile rounds the edge of the gamut, where a channel leaves zero steeply.
        let mean = check("icc-rgb-stages.tif", format, 12)
        Swag.require(mean < 0.5, Format.toString("%", mean).toString())
    }
}

// The code points of a video standard describe colors without a profile.
#test
{
    func create(primaries, transfer: u8)->Image
    {
        var image = Image.create(1, 1, .RGB8, [200_u8, 60, 40])
        var record: ImageMetadata
        record.tag = "cICP"
        record.value.add([primaries, transfer, 0, 1])
        image.metadata.add(#move record)
        image.convertToDisplayColors()
        return image
    }

    let shown = create(12, 13)
    requirePatches(ref shown, 1, Shown[2 until 3])
    Swag.require(shown.hasDisplayColors())
    for codes in [[1_u8, 13], [1_u8, 1], [2_u8, 2], [1_u8, 16], [99_u8, 13]]
    {
        let image = create(codes[0], codes[1])
        requirePatches(ref image, 1, Patches[2 until 3], 0)
        Swag.require(not image.hasDisplayColors())
    }
}
