#global #[Swag.StrictSafety]
#global private

using Core

const LinearHeader = 0x00081007_u32
const PitchHeader  = 0x0000100F_u32

struct LayoutFixture
{
    flags:      u32 = LinearHeader
    width:      u32
    height:     u32
    pitch:      u32
    levels:     u32 = 1
    pixelFlags: u32
    fourCc:     u32
    bits:       u32
    masks:      [4] u32
}

func layoutFile(fixture: LayoutFixture, data: [..] const u8, extended: [..] const u32 = [])->Array!{u8}
{
    let header: [32] u32 = [
        0x20534444, 124, fixture.flags, fixture.height, fixture.width, fixture.pitch, 0, fixture.levels,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        32, fixture.pixelFlags, fixture.fourCc, fixture.bits,
        fixture.masks[0], fixture.masks[1], fixture.masks[2], fixture.masks[3],
        0x1000, 0, 0, 0, 0]
    var result: ConcatBuffer
    for field in header
    {
        result.addLittleEndian(field)
    }

    for field in extended
    {
        result.addLittleEndian(field)
    }

    result.addBytes(data)
    return result.toArray()
}

// The pitch field holds the size of the image, or a padded row that the data does not follow.
#test
{
    const Pixels: [6] u8 = [10, 20, 30, 40, 50, 60]
    const Fixtures       = [
        LayoutFixture{flags: LinearHeader, width: 3, height: 2, pitch: 6, pixelFlags: 0x20000, bits: 8, masks: [255, 0, 0, 0]},
        LayoutFixture{flags: PitchHeader, width: 3, height: 2, pitch: 4, pixelFlags: 0x20000, bits: 8, masks: [255, 0, 0, 0]}]
    for fixture in Fixtures
    {
        let bytes = layoutFile(fixture, Pixels)
        let image = expect Image.decode("tight.dds", nnBytes(bytes.toSlice()))
        assertImage(image, 3, 2, .Gray8)
        for value, index in Pixels
        {
            Swag.require(image.pixelColor(cast(s32, index % 3), cast(s32, index / 3)).r == value)
        }

        let truncated = layoutFile(fixture, Pixels[until 5])
        requireError(try Image.decode("tight.dds", nnBytes(truncated.toSlice())), Errors.InvalidFormatError)
    }
}

// A header can count more levels than the texture has, or than the file stores.
#test
{
    const Pixels: [7] u8 = [1, 2, 3, 4, 5, 6, 7]
    for count in [6_u64, 7]
    {
        let bytes  = layoutFile({width: 3, height: 2, levels: 4, pixelFlags: 0x20000, bits: 8, masks: [255, 0, 0, 0]}, Pixels[until count])
        let reader = expect ImageReader.decode("levels.dds", nnBytes(bytes.toSlice()))
        Swag.require(reader.info.frames.count == count - 5)
    }
}

// A luminance mask made for 32-bit pixels selects no bit of an 8-bit one.
#test
{
    const Pixels: [2] u8 = [90, 200]
    let bytes = layoutFile({width: 2, height: 1, pixelFlags: 0x20000, bits: 8, masks: [0xFF000000, 0xFF000000, 0xFF000000, 0]}, Pixels)
    let image = expect Image.decode("luminance.dds", nnBytes(bytes.toSlice()))
    assertImage(image, 2, 1, .Gray8)
    Swag.require(image.pixels[0] == 90 and image.pixels[1] == 200)
}

// A mask with a hole keeps its full range inside the byte that receives it.
#test
{
    const Pixels: [4] u8 = [0xFF, 0xFF, 0xFF, 0xFF]
    let bytes = layoutFile({width: 1, height: 1, pixelFlags: 0x40, bits: 32, masks: [0xF000000F, 0x0F0000F0, 0, 0]}, Pixels)
    let image = expect Image.decode("holes.dds", nnBytes(bytes.toSlice()))
    Swag.require(image.pixelColor(0, 0) == Color.fromRgb(255, 255, 0))
}

// Typeless blocks decode like their normalized format, and an array size of zero means one texture.
#test
{
    const Block:    [16] u8 = [255, 0, 0x88, 0xC6, 0xFA, 0, 0, 0, 0, 0xF8, 0xE0, 0x07, 0xE4, 0xE4, 0xE4, 0xE4]
    const Typeless: [6] u32 = [70, 73, 76, 79, 82, 97]
    const Unorm:    [6] u32 = [71, 74, 77, 80, 83, 98]
    let fixture = LayoutFixture{width: 4, height: 4, pixelFlags: 4, fourCc: 0x30315844}
    for index in Typeless.count
    {
        let typeless = layoutFile(fixture, Block, [Typeless[index], 0, 0, 0, 0])
        let unorm    = layoutFile(fixture, Block, [Unorm[index], 3, 0, 1, 0])
        let image    = expect Image.decode("typeless.dds", nnBytes(typeless.toSlice()))
        let expected = expect Image.decode("unorm.dds", nnBytes(unorm.toSlice()))
        assertImage(image, 4, 4, .RGBA8)
        Swag.require(Slice.equals(image.pixels.toSlice(), expected.pixels.toSlice()))
    }

    const Pixel: [4] u8 = [1, 2, 3, 4]
    let rgba  = layoutFile({width: 1, height: 1, pixelFlags: 4, fourCc: 0x30315844}, Pixel, [27, 3, 0, 1, 0])
    let image = expect Image.decode("rgba.dds", nnBytes(rgba.toSlice()))
    Swag.require(Slice.equals(image.pixels.toSlice(), Pixel))
}

// Both palette declarations read one color table before the indices.
#test
{
    var data: [1026] u8
    data[4]    = 10
    data[5]    = 20
    data[6]    = 30
    data[7]    = 40
    data[1023] = 255
    data[1024] = 255
    data[1025] = 1
    for fixture in [LayoutFixture{width: 2, height: 1, pixelFlags: 0x20, bits: 8},
                    LayoutFixture{width: 2, height: 1, pixelFlags: 4, fourCc: 0x20203850}]
    {
        let bytes = layoutFile(fixture, data)
        let image = expect Image.decode("palette.dds", nnBytes(bytes.toSlice()))
        assertImage(image, 2, 1, .RGBA8)
        const Expected: [8] u8 = [0, 0, 0, 255, 10, 20, 30, 40]
        Swag.require(Slice.equals(image.pixels.toSlice(), Expected))

        for count in [1023_u64, 1025]
        {
            let truncated = layoutFile(fixture, data[until count])
            requireError(try Image.decode("palette.dds", nnBytes(truncated.toSlice())), Errors.InvalidFormatError)
        }
    }
}

// One-bit rows start in the highest bit and end on a whole byte.
#test
{
    const Rows: [4] u8 = [0xA0, 0x40, 0x00, 0x80]
    for extended in [false, true]
    {
        let fixture = LayoutFixture{width: 10, height: 2, pixelFlags: 4, fourCc: extended ? 0x30315844_u32 : 0x20203147_u32}
        let bytes   = extended ? layoutFile(fixture, Rows, [66, 3, 0, 1, 0]) : layoutFile(fixture, Rows)
        let image   = expect Image.decode("bits.dds", nnBytes(bytes.toSlice()))
        assertImage(image, 10, 2, .Gray8)
        for y in 2
        {
            for x in 10
            {
                let isWhite = y == 0 ? x == 0 or x == 2 or x == 9 : x == 8
                Swag.require(image.pixelColor(x, y).r == (isWhite ? 255_u8 : 0_u8))
            }
        }
    }
}

// Packed chroma converts with the studio range of BT.601, and an odd width ignores the last sample.
#test
{
    const Yuy2: [8] u8 = [81, 90, 16, 240, 81, 90, 200, 240]
    const Uyvy: [8] u8 = [90, 81, 240, 16, 90, 81, 240, 200]
    const Codes        = [0x32595559_u32, 0x59565955, 0x30315844]
    const Pixels       = [Yuy2, Uyvy, Yuy2]
    for index in Codes.count
    {
        let fixture = LayoutFixture{width: 3, height: 1, pixelFlags: 4, fourCc: Codes[index]}
        let bytes   = index == 2 ? layoutFile(fixture, Pixels[index], [107, 3, 0, 1, 0]) : layoutFile(fixture, Pixels[index])
        let image   = expect Image.decode("chroma.dds", nnBytes(bytes.toSlice()))
        assertImage(image, 3, 1, .RGB8)
        for x in [0, 2]
        {
            let color = image.pixelColor(x, 0)
            Swag.require(color.r >= 253 and color.g <= 1 and color.b <= 1)
        }

        // The luma between them is black, which leaves only the red chroma.
        let dark = image.pixelColor(1, 0)
        Swag.require(dark.r >= 177 and dark.r <= 180 and dark.g == 0 and dark.b == 0)
    }
}

// RXGB keeps red in the alpha block, so its payload is not a plain BC3 texture.
#test
{
    const Block: [16] u8 = [200, 0, 0, 0, 0, 0, 0, 0, 0xE0, 0x07, 0xE0, 0x07, 0, 0, 0, 0]
    let bytes = layoutFile({width: 4, height: 4, pixelFlags: 4, fourCc: 0x42475852}, Block)
    let image = expect Image.decode("normals.dds", nnBytes(bytes.toSlice()))
    assertImage(image, 4, 4, .RGBA8)
    Swag.require(image.pixelColor(0, 0) == Color.fromRgb(200, 255, 0))

    var reader = expect ImageReader.decode("normals.dds", nnBytes(bytes.toSlice()))
    requireError(try reader.readCompressedTexture(0))
}

// A refusal names the layout that the decoder does not read.
#test
{
    var pixels: [16] u8
    let bytes = layoutFile({width: 2, height: 1, pixelFlags: 4, fourCc: 0x47424752}, pixels)
    var saved:  Swag.Error
    discard catch Image.decode("packed.dds", nnBytes(bytes.toSlice())) into saved
    if saved.value() is Errors.UnsupportedFormatError as error
    {
        Swag.require(error.message == "DDS pixel format 'RGBG' is not supported")
        return
    }

    Swag.require(false, "RGBG pixels must be refused as unsupported")
}
