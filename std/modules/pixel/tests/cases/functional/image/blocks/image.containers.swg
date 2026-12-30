#global #[Swag.StrictSafety]
#global private

using Swag, Core, Core.Errors

struct Expectation
{
    name:          string
    width, height: s32
    format:        PixelFormat
    checksum:      u32
}

// Checksums of the RGBA8 pixels, from the bottom row. An independent decoder reconstructed the PVRTC
// and ETC1 blocks, and astcenc its own file. The packed colors come from their stored fields.
#test
{
    const Expectations = [
        Expectation{"pvrtc-2bpp.pvr", 64, 64, .RGBA8, 2085542246},
        Expectation{"pvrtc-4bpp.pvr", 32, 8, .RGBA8, 2743417190},
        Expectation{"pvrtc-legacy.pvr", 32, 8, .RGBA8, 749928655},
        Expectation{"etc1.ktx", 20, 12, .RGBA8, 3117881231},
        Expectation{"rgba5551-swapped.ktx", 7, 5, .RGBA8, 82645670},
        Expectation{"footprint.astc", 47, 33, .RGBA8, 494012555}]
    for expected in Expectations
    {
        let image = expect Image.load(getTestFixturePath(expected.name))
        Swag.require(image.width == expected.width and image.height == expected.height)
        Swag.require(image.pixelFormat == expected.format)
        Swag.require(Hash.Crc32.compute(image.pixels.toSlice()) == expected.checksum)
    }
}

func addWord(bytes: *Array!{u8}, value: u32)
{
    for shift in [0_u32, 8, 16, 24]
    {
        bytes.add(cast(u8, (value >> shift) & 255))
    }
}

func addWords(bytes: *Array!{u8}, values: [..] const u32)
{
    for value in values
    {
        addWord(bytes, value)
    }
}

// Appends the rows of a square RGB image of one gray level. The rows take a multiple of `alignment`.
func addSurface(bytes: *Array!{u8}, side: u64, alignment: u64, level: u8)
{
    for _ in side
    {
        for _ in side * 3
        {
            bytes.add(level)
        }

        for _ in (alignment - side * 3 % alignment) % alignment
        {
            bytes.add(0xEE_u8)
        }
    }
}

func levelOf(level, layer, face: u32)->u8 => cast(u8, 1 + level * 100 + layer * 10 + face)

// Checks that every image of the file has the level that its indices give.
func requireSurfaces(bytes: Array!{u8}, name: string, count: u64)
{
    var reader = expect ImageReader.decode(name, bytes.toSlice())
    Swag.require(reader.info.frames.count == count)
    for ref frame, index in reader.info.frames
    {
        let image = expect reader.read(cast(u32, index))
        Swag.require(frame.kind == .Texture)
        Swag.require(image.width == Math.max(3 >> frame.level, 1) and image.height == image.width)
        Swag.require(image.pixelFormat == .RGB8)
        let expected = levelOf(frame.level, frame.layer + frame.depthSlice, frame.face)
        for value in image.pixels
        {
            Swag.require(value == expected)
        }
    }
}

const PvrMagic  = 0x0352_5650_u32
const RgbFormat = 0x0062_6772_u32     // The channel names of a version 3 file.

// KTX aligns the rows, and stores the faces of one level together.
#test
{
    var bytes: Array!{u8}
    addWords(ref bytes, [0x5854_4BAB, 0xBB31_3120, 0x0A1A_0A0D])     // The signature of version 1.1.
    addWords(ref bytes, [0x0403_0201, 0x1401, 1, 0x1907, 0x8051, 0x1907, 3, 3, 0, 0, 6, 2, 0])
    for level in 2_u32
    {
        let side = level ? 1_u64 : 3_u64
        addWord(ref bytes, level ? 4 : 36)
        for face in 6_u32
        {
            addSurface(ref bytes, side, 4, levelOf(level, 0, face))
        }
    }

    requireSurfaces(bytes, "cube.ktx", 12)
}

// PVR version 3 stores every layer of a level together, without padding.
#test
{
    var bytes: Array!{u8}
    addWords(ref bytes, [PvrMagic, 0, RgbFormat, 0x0008_0808, 0, 0, 3, 3, 1, 2, 1, 2, 0])
    for level in 2_u32
    {
        for layer in 2_u32
        {
            addSurface(ref bytes, level ? 1 : 3, 1, levelOf(level, layer, 0))
        }
    }

    requireSurfaces(bytes, "array.pvr", 4)
}

// A volume has half the slices at the next level.
#test
{
    var bytes: Array!{u8}
    addWords(ref bytes, [PvrMagic, 0, RgbFormat, 0x0008_0808, 0, 0, 3, 3, 2, 1, 1, 2, 0])
    addSurface(ref bytes, 3, 1, levelOf(0, 0, 0))
    addSurface(ref bytes, 3, 1, levelOf(0, 1, 0))
    addSurface(ref bytes, 1, 1, levelOf(1, 0, 0))
    requireSurfaces(bytes, "volume.pvr", 3)
}

// PVR version 2 stores every level of a face together.
#test
{
    var bytes: Array!{u8}
    addWords(ref bytes, [52, 3, 3, 1, 0x1115, 180, 24, 0, 0, 0, 0, 0x2152_5650, 6])
    for face in 6_u32
    {
        addSurface(ref bytes, 3, 1, levelOf(0, 0, face))
        addSurface(ref bytes, 1, 1, levelOf(1, 0, face))
    }

    requireSurfaces(bytes, "legacy.pvr", 12)
}

// ETC1 blocks reach a GPU as ETC2, in the order of the file.
#test
{
    var reader = expect ImageReader.load(getTestFixturePath("etc1.ktx"))
    let source = expect reader.readCompressedTexture(0)
    Swag.require(source.format == .ETC2RGB and source.width == 20 and source.height == 12)
    let bytes = expect File.readAllBytes(getTestFixturePath("etc1.ktx"))
    Swag.require(Slice.equals(source.blocks.toSlice(), bytes.toSlice()[bytes.count - 120 to]))
}

func requireFailure!{T}(name: string, bytes: [..] const u8)
{
    var issue: Swag.Error
    discard catch Image.decode(name, bytes) into issue
    Swag.require(issue.value() is T)
}

// Truncated files, sizes that PVRTC cannot store, and three-dimensional ASTC blocks are refused.
#test
{
    for name in ["pvrtc-4bpp.pvr", "pvrtc-legacy.pvr", "etc1.ktx", "footprint.astc"]
    {
        let bytes = expect File.readAllBytes(getTestFixturePath(name))
        requireFailure!{InvalidFormatError}(name, bytes.toSlice()[until bytes.count - 1])
        requireFailure!{InvalidFormatError}(name, bytes.toSlice()[until 14])
    }

    var pvr = expect File.readAllBytes(getTestFixturePath("pvrtc-4bpp.pvr"))
    pvr[28] = 31
    requireFailure!{UnsupportedFormatError}("odd.pvr", pvr.toSlice())

    var astc = expect File.readAllBytes(getTestFixturePath("footprint.astc"))
    astc[6] = 4
    requireFailure!{UnsupportedFormatError}("volume.astc", astc.toSlice())
}
