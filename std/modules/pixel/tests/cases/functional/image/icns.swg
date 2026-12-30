#global #[Swag.StrictSafety]
#global private

using Swag, Core, Core.Errors

const IconsFixture = "generated-icons.icns"

// Position of each icon in the fixture.
enum IconIndex: u32
{
    Mono16
    Palette4
    Palette8
    Small8
    Runs16
    Raw32
    Mono32
    Runs128
    Argb16
    Png32
    Jpeg2000
}

func requirePixel(image: *const Image, x, y: s32, red, green, blue, alpha: u8)
{
    let color = image.pixelColor(x, y)
    Swag.require(color.r == red and color.g == green and color.b == blue and color.a == alpha)
}

// The color ramp of the entries that hold every color. Large icons keep the upper four bits.
func requireRamp(image: *const Image, offset, mask: u8, opaque: bool)
{
    let last = image.width - 1
    for y in image.height
    {
        for x in image.width
        {
            let color = image.pixelColor(x, y)
            let check = cast(u8, ((x / 4 + y / 4) & 1) * 200) + offset
            Swag.require(color.r == cast(u8, x * 255 / last) & mask and color.g == cast(u8, y * 255 / last) & mask)
            Swag.require(color.b == check & mask)
            Swag.require(color.a == (opaque ? 255 : cast(u8, (x + y) * 255 / (2 * last)) & mask))
        }
    }
}

func requireEntry(reader: *ImageReader, index: IconIndex, offset, mask: u8, opaque: bool)
{
    let image = expect reader.read(cast(u32, index))
    requireRamp(ref image, offset, mask, opaque)
}

#test
{
    var reader = expect ImageReader.load(getTestFixturePath(IconsFixture))
    let frames = ref reader.info.frames
    let sizes  = [16, 16, 16, 16, 16, 32, 32, 128, 16, 32, 64]
    Swag.require(frames.count == sizes.count and reader.info.representativeIndex == cast(u32, IconIndex.Runs128))
    for size, index in sizes
    {
        Swag.require(frames[index].kind == .Variant and frames[index].width == size)
        Swag.require(frames[index].height == (index == cast(u64, IconIndex.Small8) ? 12 : size))
    }

    requireEntry(ref reader, .Runs16, 0, 255, opaque: false)
    requireEntry(ref reader, .Raw32, 9, 255, opaque: true)
    requireEntry(ref reader, .Runs128, 0, 0xF0, opaque: false)
    requireEntry(ref reader, .Argb16, 5, 255, opaque: false)
    requireEntry(ref reader, .Png32, 0, 255, opaque: false)
    requireEntry(ref reader, .Jpeg2000, 0, 255, opaque: true)

    let image = expect Image.load(getTestFixturePath(IconsFixture))
    Swag.require(image.width == 128)
    requireRamp(ref image, 0, 0xF0, opaque: false)
}

// Entries of few colors take their opacity from the one-bit mask of their size, a diamond here.
#test
{
    var reader = expect ImageReader.load(getTestFixturePath(IconsFixture))
    let mono   = expect reader.read(cast(u32, IconIndex.Mono16))
    let four   = expect reader.read(cast(u32, IconIndex.Palette4))
    let eight  = expect reader.read(cast(u32, IconIndex.Palette8))
    for y in 16
    {
        for x in 16
        {
            let inside = Math.abs(2 * cast(s32, x) - 15) + Math.abs(2 * cast(s32, y) - 15) < 18
            let alpha  = inside ? 255_u8 : 0_u8
            let level  = (x + y) % 3 ? 255_u8 : 0_u8
            requirePixel(ref mono, x, y, level, level, level, alpha)
            Swag.require(four.pixelColor(x, y).a == alpha and eight.pixelColor(x, y).a == alpha)
        }
    }

    // Colors of the system palettes, at their index.
    requirePixel(ref four, 0, 8, 255, 255, 255, 255)
    requirePixel(ref four, 7, 8, 0x02, 0xAB, 0xEA, 255)
    requirePixel(ref four, 11, 8, 0x90, 0x71, 0x3A, 255)
    requirePixel(ref four, 15, 8, 0, 0, 0, 255)
    requirePixel(ref eight, 0, 0, 255, 255, 255, 0)
    requirePixel(ref eight, 6, 13, 0, 0, 0x33, 255)
    requirePixel(ref eight, 7, 13, 0xEE, 0, 0, 255)
    requirePixel(ref eight, 1, 14, 0, 0xEE, 0, 0)
    requirePixel(ref eight, 15, 15, 0, 0, 0, 0)

    // No mask has the size of these ones.
    let small = expect reader.read(cast(u32, IconIndex.Small8))
    let line  = expect reader.read(cast(u32, IconIndex.Mono32))
    requirePixel(ref small, 7, 3, 255, 0xCC, 0xCC, 255)
    requirePixel(ref line, 7, 0, 0, 0, 0, 255)
    requirePixel(ref line, 8, 0, 255, 255, 255, 255)
}

// Builds a container with one element.
func singleIcon(name: string, payload: [..] const u8)->Array!{u8}
{
    var result: #returntype
    let header = "icns"
    for text in [header, name]
    {
        let size = cast(u32, payload.count) + (text == header ? 16 : 8)
        for i in 4_u64
        {
            result.add(text[i])
        }

        for i in 4_u32
        {
            result.add(cast(u8, (size >> (24 - 8 * i)) & 255))
        }
    }

    result.add(payload)
    return result
}

#test
{
    let path = "icon.icns"

    // A run of 130 samples, one of 126, then two planes that end exactly.
    let runs: [12] u8 = [255, 1, 251, 2, 255, 3, 251, 4, 255, 5, 251, 6]
    let valid         = singleIcon("is32", runs)
    let image         = expect Image.decode(path, valid.toSlice())
    requirePixel(ref image, 0, 0, 1, 3, 5, 255)
    requirePixel(ref image, 15, 15, 2, 4, 6, 255)

    // A run that crosses into the next plane, and data that ends early.
    let crossing: [12] u8 = [255, 1, 252, 2, 255, 3, 251, 4, 255, 5, 251, 6]
    requireError(try Image.decode(path, singleIcon("is32", crossing).toSlice()), InvalidFormatError)
    requireError(try Image.decode(path, singleIcon("is32", runs[until 11]).toSlice()), InvalidFormatError)
    requireError(try Image.decode(path, singleIcon("it32", runs).toSlice()), InvalidFormatError)
    requireError(try Image.decode(path, singleIcon("ics8", runs).toSlice()), InvalidFormatError)

    // Unknown codecs and unknown elements have a name.
    requireError(try Image.decode(path, singleIcon("ic08", runs).toSlice()), UnsupportedFormatError)
    requireError(try Image.decode(path, singleIcon("TOC ", runs).toSlice()), UnsupportedFormatError)

    // Lengths that leave the file.
    for offset in [7_u64, 15]
    {
        var damaged = valid
        damaged[offset] = 200
        requireError(try Image.decode(path, damaged.toSlice()), InvalidFormatError)
    }

    var short = valid
    short[15] = 7
    requireError(try Image.decode(path, short.toSlice()), InvalidFormatError)
}
