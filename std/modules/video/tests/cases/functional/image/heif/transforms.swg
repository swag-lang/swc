#global private

using Swag, Core, Core.Errors, Pixel, Core.Math

const TransformedTiles = "generated-hevc-transformed-tiles.heic"

func writeWords(target: [*] u8, values: [..] const u32)
{
    for value, index in values
    {
        for i in 4_u32
        {
            target[4 * index + i] = cast(u8, (value >> (24 - 8 * i)) & 255)
        }
    }
}

// The fixture's tiles and their opacity share one whole aperture and one rotation by zero degrees.
struct TileFile
{
    bytes: Array!{u8}
    aperture, rotation: u64     // Offsets of the property payloads.
}

impl TileFile
{
    func open()->TileFile
    {
        var result: TileFile
        result.bytes = expect File.readAllBytes(videoFixturePath(TransformedTiles))
        let container = expect Heif.openContainer(result.bytes.toSlice())
        for property in container.properties
        {
            if property.kind == Heif.ApertureId
            {
                result.aperture = property.data
            }
            else if property.kind == Heif.RotationId
            {
                result.rotation = property.data
            }
        }

        Swag.require(result.aperture != 0 and result.rotation != 0)
        return #move result
    }

    // Changes the size of the picture and of its opacity.
    mtd resizeGrids(width, height: u32)
    {
        let container = expect Heif.openContainer(.bytes.toSlice())
        for id in [1_u32, 4]
        {
            let item       = expect container.requireItem(id)
            let descriptor = .bytes.storage() + item.extents[0].offset
            descriptor[4] = 0
            descriptor[5] = cast(u8, width)
            descriptor[6] = 0
            descriptor[7] = cast(u8, height)
        }

        for property in container.properties where property.kind == Heif.ExtentsId
        {
            let data = .bytes.storage() + property.data
            if data[7] == 128
            {
                writeWords(data + 4, [width, height])
            }
        }
    }

    mtd setAperture(values: [8] u32) => writeWords(.bytes.storage() + .aperture, values)
    mtd const decode()->Image        => expect Image.decode("tiles.heic", .bytes.toSlice())
}

func pixelAt(image: *const Image, x, y: s32)->u32
{
    return cast([*] const u32, image.pixels.storage() + cast(u64, image.height - 1 - y) * cast(u64, image.rowStride))[x]
}

// Each tile turns before it is placed, and the last ones are cut by the picture.
#test
{
    Heif.registerImageDecoder()
    var file      = TileFile.open()
    let reference = file.decode()
    Swag.require(reference.width == 128 and reference.height == 64 and reference.pixelFormat == .RGBA8)
    for resized in [false, true]
    {
        if resized
        {
            file.resizeGrids(121, 57)
        }

        for angle in 4_u8
        {
            file.bytes[file.rotation] = angle
            let image = file.decode()
            Swag.require(image.width == (resized ? 121 : 128) and image.height == (resized ? 57 : 64))
            Swag.require(image.pixelFormat == .RGBA8 and image.alphaMode == .Straight)
            for y in image.height
            {
                for x in image.width
                {
                    // Angles count quarter turns against the clock.
                    let left   = x & ~63
                    let at     = x & 63
                    var source = Point{at, y}
                    switch angle
                    {
                    case 1:  source = Point{63 - y, at}
                    case 2:  source = Point{63 - at, 63 - y}
                    case 3:  source = Point{x: y, y: 63 - at}
                    default: break
                    }

                    let expected = pixelAt(ref reference, left + cast(s32, source.x), cast(s32, source.y))
                    Swag.require(pixelAt(ref image, x, y) == expected)
                }
            }
        }
    }
}

// Sizes and top edges round to the nearest pixel, and left edges round down.
#test
{
    struct Selection
    {
        values: [8] u32
        left, top, width, height: s32
    }

    let selections: [4] Selection = [
        {[121, 2, 60, 1, 0, 1, 0, 1],                  1, 2, 61, 60},
        {[63, 1, 61, 1, 1, 2, 1, 2],                   1, 2, 63, 61},
        {[181, 3, 119, 2, 1, 4, 0xFFFFFFFF, 4],        2, 2, 60, 60},
        {[128, 2, 0x80000000, 0x02000000, 0, 7, 0, 1], 0, 0, 64, 64}]
    Heif.registerImageDecoder()
    let reference = TileFile.open().decode()
    for ref selection in selections
    {
        var file = TileFile.open()
        file.setAperture(selection.values)
        file.resizeGrids(cast(u32, 2 * selection.width - 3), cast(u32, selection.height))
        let image = file.decode()
        Swag.require(image.width == 2 * selection.width - 3 and image.height == selection.height)
        for y in image.height
        {
            for x in image.width
            {
                let column   = x % selection.width + selection.left + 64 * (x / selection.width)
                let expected = pixelAt(ref reference, column, y + selection.top)
                Swag.require(pixelAt(ref image, x, y) == expected)
            }
        }
    }
}

#test
{
    Heif.registerImageDecoder()
    let wrong: [5] [8] u32 = [
        [129, 2, 64, 1, 0, 1, 0, 1],                    // Wider than the tile.
        [63, 1, 64, 1, 2, 3, 0, 1],                     // Leaves the right edge.
        [64, 1, 64, 1, 0, 0, 0, 1],                     // Without a denominator.
        [1, 0xFFFFFFFF, 64, 1, 0, 1, 0, 1],             // Beyond the supported denominators.
        [0xFFFFFFFF, 1, 64, 1, 0x80000000, 1, 0, 1]     // The extreme values.
        ]
    for values, index in wrong
    {
        var file = TileFile.open()
        file.setAperture(values)
        var error: Swag.Error
        discard catch Image.decode("tiles.heic", file.bytes.toSlice()) into error
        if index == 3
        {
            Swag.require(error.value() is UnsupportedFormatError)
        }
        else
        {
            Swag.require(error.value() is InvalidFormatError)
        }
    }
}

// A trailing picture that only holds intra slices needs no other picture. A predicted one does.
#test
{
    Heif.registerImageDecoder()
    let image = expect Image.load(videoFixturePath("generated-hevc-trailing-intra.heic"))
    Swag.require(image.width == 64 and image.height == 64 and image.pixelFormat == .RGB8)

    // FFmpeg reconstructed these samples from the source video.
    struct Sample
    {
        x, y:  s32
        color: [3] s32
    }

    let samples: [4] Sample = [{5, 5, [25, 4, 47]}, {30, 30, [0, 64, 53]}, {50, 20, [19, 45, 38]}, {20, 58, [0, 255, 2]}]
    for sample in samples
    {
        let pixel = image.pixels.storage() + cast(u64, 63 - sample.y) * cast(u64, image.rowStride) + cast(u64, 3 * sample.x)
        for value, channel in sample.color
        {
            Swag.require(Math.abs(cast(s32, pixel[channel]) - value) <= 1)
        }
    }

    var error: Swag.Error
    discard catch Image.load(videoFixturePath("generated-hevc-trailing-predicted.heic")) into error
    Swag.require(error.value() is InvalidFormatError)
}
