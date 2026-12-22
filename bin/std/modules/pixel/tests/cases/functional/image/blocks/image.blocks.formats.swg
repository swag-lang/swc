#global private

using Swag, Core

// The checksums cover the pixels that independent decoders reconstruct from the same bytes:
// texture2ddecoder for ETC2, astcenc for ASTC, and direct models of the specifications for the rest.
struct TextureCase
{
    format:        u32
    width, height: u32
    checksum:      u32
}

// Vulkan formats.
const Ktx2Cases: [54] TextureCase = [
    {140,        61,  37,  0xB0B567AD},
    {142,        61,  37,  0x18B02D6D},
    {153,        61,  37,  0x7F92E4FB},
    {155,        61,  37,  0x0CC8093F},
    {154,        61,  37,  0xE6D0C4F1},
    {156,        61,  37,  0x99B56CD5},
    {149,        61,  37,  0x831E8B98},
    {157,        63,  63,  0x098751EE},
    {1000066000, 63,  63,  0x6634F57A},
    {159,        79,  63,  0xEB5E6FAA},
    {1000066001, 79,  63,  0x6A297B11},
    {161,        79,  79,  0xA8ADC9F1},
    {1000066002, 79,  79,  0x1796216D},
    {163,        95,  79,  0x6EC0B8AA},
    {1000066003, 95,  79,  0x7795DCAC},
    {165,        95,  95,  0xA59C1FF7},
    {1000066004, 95,  95,  0x0E866455},
    {167,        127, 79,  0x51D93EA7},
    {1000066005, 127, 79,  0x07666EDC},
    {169,        127, 95,  0x661B9115},
    {1000066006, 127, 95,  0x768AA75C},
    {171,        127, 127, 0x4CDBE152},
    {1000066007, 127, 127, 0x0D20594F},
    {173,        159, 79,  0x3CED0A65},
    {1000066008, 159, 79,  0x21FF13DB},
    {175,        159, 95,  0x8C1AAF55},
    {1000066009, 159, 95,  0x17B22CB5},
    {177,        159, 127, 0x207AAB31},
    {1000066010, 159, 127, 0xF662A5E3},
    {179,        159, 159, 0x3F2A898F},
    {1000066011, 159, 159, 0x5AE588B1},
    {181,        191, 159, 0x8F49A4D0},
    {1000066012, 191, 159, 0x831170EB},
    {183,        191, 191, 0x62E853FC},
    {1000066013, 191, 191, 0x5769A2B0},
    {4,          61,  37,  0x36DF617A},
    {5,          61,  37,  0x199905AF},
    {6,          61,  37,  0x82E1A186},
    {7,          61,  37,  0x56733FA0},
    {8,          61,  37,  0x08769D62},
    {2,          61,  37,  0x333451C7},
    {3,          61,  37,  0xF1965F44},
    {64,         61,  37,  0xE1CCC01F},
    {58,         61,  37,  0x171ECC5C},
    {122,        61,  37,  0x7E472D71},
    {123,        61,  37,  0x11FEDC83},
    {10,         61,  37,  0x919F4B89},
    {17,         61,  37,  0x9927992D},
    {24,         61,  37,  0x9E2EB7D0},
    {38,         61,  37,  0xA356AAA7},
    {71,         61,  37,  0x27173FEB},
    {78,         61,  37,  0x65DFF999},
    {85,         61,  37,  0x7BDF3962},
    {92,         61,  37,  0xF6428CDB}]

// DXGI formats.
const DdsCases: [16] TextureCase = [
    {81,  61, 37, 0xB0B567AD},
    {84,  61, 37, 0x18B02D6D},
    {85,  61, 37, 0x36DF617A},
    {86,  61, 37, 0x08769D62},
    {191, 61, 37, 0x333451C7},
    {115, 61, 37, 0xC89B2C14},
    {24,  61, 37, 0xE1CCC01F},
    {26,  61, 37, 0x7E472D71},
    {67,  61, 37, 0x11FEDC83},
    {63,  61, 37, 0x919F4B89},
    {51,  61, 37, 0x9927992D},
    {31,  61, 37, 0xA356AAA7},
    {58,  61, 37, 0x27173FEB},
    {37,  61, 37, 0x65DFF999},
    {13,  61, 37, 0xF6428CDB},
    {65,  61, 37, 0xA86B64D8}]

// Generates the bytes shared by every case.
func fillTexture(bytes: [..] u8)
{
    var state = 1_u64
    for i in bytes.count / 8
    {
        state = state * #wrap 6364136223846793005 + #wrap 1442695040888963407
        deref cast(*u64, bytes.buffer + i * 8) = state ^ (state >> 32)
    }
}

func buildKtx2(vkFormat, width, height: u32, texels: [..] const u8)->ConcatBuffer
{
    var result: ConcatBuffer
    result.addBytes([171_u8, 75, 84, 88, 32, 50, 48, 187, 13, 10, 26, 10])
    for value in [vkFormat, 1, width, height, 0, 0, 1, 1, 0, 104, 28, 0, 0, 0, 0, 0, 0, 136, 0]
    {
        result.addNative(value)
    }

    result.addNative(texels.count)
    result.addNative(texels.count)
    result.addNative(28_u32)
    for 7
    {
        result.addNative(0_u32)
    }

    result.addBytes(texels)
    return result
}

func buildDds(pixelFormat: [8] u32, dxgiFormat, width, height: u32, texels: [..] const u8)->ConcatBuffer
{
    var result: ConcatBuffer
    for value in [0x20534444_u32, 124, 0x1007, height, width, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    {
        result.addNative(value)
    }

    for value in pixelFormat
    {
        result.addNative(value)
    }

    for value in [0x1000_u32, 0, 0, 0, 0]
    {
        result.addNative(value)
    }

    if dxgiFormat
    {
        for value in [dxgiFormat, 3_u32, 0, 1, 0]
        {
            result.addNative(value)
        }
    }

    result.addBytes(texels)
    return result
}

func checksumOf(name: string, encoded: ConcatBuffer)->u32
{
    let bytes = encoded.toArray()
    let image = expect Image.decode(name, bytes.toSlice())
    return Hash.Crc32.compute(image.pixels.toSlice())
}

// Every texture format reconstructs the reference pixels, with partial blocks at both edges.
#test
{
    var texels: [32768] u8
    fillTexture(texels)
    for it in Ktx2Cases
    {
        var blocks: TextureBlocks.Format
        var packed: PackedTexels.Layout
        var format: PixelFormat
        Swag.require(Ktx2.vkPixelFormat(it.format, ref format, ref blocks, ref packed))
        let size = blocks != .None ? TextureBlocks.encodedBytes(blocks, it.width, it.height, Ktx2.vkAstcFootprint(it.format)) : cast(u64, it.width) * it.height * PackedTexels.texelBytes(packed)
        Swag.require(checksumOf("texture.ktx2", buildKtx2(it.format, it.width, it.height, texels[0 until size])) == it.checksum)
    }

    for it in DdsCases
    {
        var blocks: TextureBlocks.Format
        var packed: PackedTexels.Layout
        var format: PixelFormat
        Swag.require(Dds.dxgiFormat(it.format, ref format, ref blocks, ref packed))
        let size = blocks != .None ? TextureBlocks.encodedBytes(blocks, it.width, it.height) : cast(u64, it.width) * it.height * PackedTexels.texelBytes(packed)
        Swag.require(checksumOf("texture.dds", buildDds([32, 4, 0x30315844, 0, 0, 0, 0, 0], it.format, it.width, it.height, texels[0 until size])) == it.checksum)
    }
}

// The D3D9 descriptions of these formats give the same pixels as their DXGI numbers.
#test
{
    const FourCc     = 4_u32
    const SignedBump = 0x80000_u32
    const Cases: [7] { pixelFormat: [8] u32, dxgi: u32, texelBits: u32 } = [
        {[32, FourCc, 0x53344342, 0, 0, 0, 0, 0],                     81, 4},
        {[32, FourCc, 0x53354342, 0, 0, 0, 0, 0],                     84, 8},
        {[32, FourCc, 110, 0, 0, 0, 0, 0],                            13, 64},
        {[32, SignedBump, 0, 16, 0xFF, 0xFF00, 0, 0],                 51, 16},
        {[32, SignedBump, 0, 32, 0xFFFF, 0xFFFF0000, 0, 0],           37, 32},
        {[32, SignedBump, 0, 32, 0xFF, 0xFF00, 0xFF0000, 0xFF000000], 31, 32},
        {[32, 2, 0, 8, 0, 0, 0, 0xFF],                                65, 8}]
    var texels: [2048] u8
    fillTexture(texels)
    for it in Cases
    {
        let bytes  = texels[0 until cast(u64, it.texelBits) * 32]
        let modern = checksumOf("texture.dds", buildDds([32, FourCc, 0x30315844, 0, 0, 0, 0, 0], it.dxgi, 16, 16, bytes))
        Swag.require(checksumOf("texture.dds", buildDds(it.pixelFormat, 0, 16, 16, bytes)) == modern)
    }
}

// Truncated rows and blocks are rejected.
#test
{
    var texels: [64] u8
    for vkFormat in [140_u32, 183, 1000066013, 64]
    {
        let encoded = buildKtx2(vkFormat, 13, 13, texels[0 until 60])
        let bytes   = encoded.toArray()
        var error: Swag.Error
        discard catch Image.decode("texture.ktx2", bytes.toSlice()) into error
        Swag.require(error.value() is Errors.InvalidFormatError)
    }

    let encoded = buildDds([32, 4, 0x30315844, 0, 0, 0, 0, 0], 24, 5, 4, texels[0 until 60])
    let bytes   = encoded.toArray()
    var error: Swag.Error
    discard catch Image.decode("texture.dds", bytes.toSlice()) into error
    Swag.require(error.value() is Errors.InvalidFormatError)
}
