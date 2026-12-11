#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

// Expected texels are derived from the Khronos Data Format specification by hand: the ETC2 and
// EAC tables and bit layouts, and the ASTC integer sequence encoding, unquantization, endpoint
// modes, partition hash, weight infill, and UNORM16 interpolation.

const AstcError = 0xFFFF00FF_u32

func rgba(red, green, blue, alpha: u32)->u32 => red | (green << 8) | (blue << 16) | (alpha << 24)
func rgb(red, green, blue: u32)->u32         => rgba(red, green, blue, 255)
func gray(value: u32, alpha: u32 = 255)->u32 => rgba(value, value, value, alpha)

func requireTexels(actual, expected: [16] u32)
{
    for index in actual.count where actual[index] != expected[index]
    {
        Console.printf("texel % is %, expected %\n", index, actual[index], expected[index])
        Swag.require(false)
    }
}

func decodeEtc2(block: [..] const u8)->[16] u32
{
    var result: #returntype
    TextureBlocks.decodeEtc2Block(block.buffer, ref result)
    return result
}

// A hand-assembled ASTC block: fields count up from bit 0, and the weight stream counts down
// from bit 127.
struct AstcBlock
{
    bytes: [16] u8
}

impl AstcBlock
{
    mtd setBit(position: u32)
    {
        .bytes[position / 8] |= cast(u8, 1_u32 << (position % 8))
    }

    // Stores `count` bits of `value` from bit `start`, least significant first.
    mtd field(start, count: u32, value: u64)
    {
        for bit in count where ((value >> bit) & 1) != 0
        {
            .setBit(start + bit)
        }
    }

    // Stores consecutive `bits`-wide values from bit `start`.
    mtd values(start, bits: u32, list: [..] const u32)
    {
        for value, index in list
        {
            .field(start + cast(u32, index) * bits, bits, value)
        }
    }

    // Stores `count` bits of `value` at offset `start` of the weight stream.
    mtd weightBits(start, count: u32, value: u64)
    {
        for bit in count where ((value >> bit) & 1) != 0
        {
            .setBit(127 - start - bit)
        }
    }

    // Stores consecutive `bits`-wide weights from the start of the weight stream.
    mtd weights(bits: u32, list: [..] const u32)
    {
        for value, index in list
        {
            .weightBits(cast(u32, index) * bits, bits, value)
        }
    }

    mtd const decode()->[16] u32
    {
        var result: #returntype
        TextureBlocks.decodeAstcBlock(cast([*] const u8, ref .bytes), ref result)
        return result
    }
}

// Returns a single-partition block with the block mode, endpoint mode, and 8-bit endpoint values.
func astcSingle(mode, endpointMode: u32, colors: [..] const u32)->AstcBlock
{
    var result: #returntype
    result.field(0, 11, mode)
    result.field(13, 4, endpointMode)
    result.values(17, 8, colors)
    return result
}

// Returns a void-extent block of four UNORM16 channels with all-ones (unbounded) coordinates.
func astcVoidExtent(red, green, blue, alpha: u32)->AstcBlock
{
    var result: #returntype
    result.field(0, 12, 0xDFC)
    result.field(12, 52, 0xF_FFFF_FFFF_FFFF)
    result.values(64, 16, [red, green, blue, alpha])
    return result
}

// ETC1 individual mode: 4-bit base colors 8/4/2 and 15/0/12, tables 1 and 6, side by side.
#test
{
    const Block: [8] u8 = [0x8F, 0x40, 0x2C, 0x38, 0xF0, 0xF0, 0xCC, 0xCC]
    let top    = [rgb(141, 73, 39), rgb(131, 63, 29), rgb(255, 33, 237), rgb(222, 0, 171)]
    let bottom = [rgb(153, 85, 51), rgb(119, 51, 17), rgb(255, 106, 255), rgb(149, 0, 98)]
    var expected: [16] u32
    for x in 4
    {
        expected[x], expected[4 + x]       = top[x]
        expected[8 + x], expected[12 + x] = bottom[x]
    }

    requireTexels(decodeEtc2(Block), expected)
}

// ETC1 differential mode: base 20/5/31 with offsets -3/+3/0, tables 0 and 7, stacked by the flip bit.
#test
{
    const Block: [8] u8 = [0xA5, 0x2B, 0xF8, 0x1F, 0x00, 0xFF, 0x0F, 0x0F]
    let top    = [rgb(157, 33, 247), rgb(163, 39, 253), rgb(173, 49, 255), rgb(167, 43, 255)]
    let bottom = [rgb(0, 0, 72), rgb(93, 19, 208), rgb(255, 249, 255), rgb(187, 113, 255)]
    var expected: [16] u32
    for x in 4
    {
        expected[x], expected[4 + x]       = top[x]
        expected[8 + x], expected[12 + x] = bottom[x]
    }

    requireTexels(decodeEtc2(Block), expected)
}

// The T, H, and planar modes: each selector column picks one paint color in T and H.
#test
{
    func columns(colors: [4] u32)->[16] u32
    {
        var result: #returntype
        for index in 16
        {
            result[index] = colors[index % 4]
        }

        return result
    }

    // T mode: red 30 + 3 overflows. Colors 11/2/14 and 5/8/9, distance index 5 (32).
    const TBlock: [8] u8 = [0xF3, 0x2E, 0x58, 0x9B, 0xFF, 0x00, 0xF0, 0xF0]
    requireTexels(decodeEtc2(TBlock), columns([rgb(187, 34, 238), rgb(117, 168, 185), rgb(85, 136, 153), rgb(53, 104, 121)]))

    // H mode: green 0 - 2 underflows. Colors 4/6/5 and 9/12/3; the first is smaller, so the
    // distance index is 4 (23).
    const HBlock: [8] u8 = [0x23, 0x06, 0xCE, 0x1E, 0xFF, 0x00, 0xF0, 0xF0]
    requireTexels(decodeEtc2(HBlock), columns([rgb(91, 125, 108), rgb(45, 79, 62), rgb(176, 227, 74), rgb(130, 181, 28)]))

    // Planar mode: blue 29 + 3 overflows. Origin 130/80/60, horizontal 174/100/20, vertical 77/100/125.
    const PlanarBlock: [8] u8 = [0x40, 0x50, 0xEB, 0xD7, 0x64, 0x2A, 0x6C, 0x9F]
    let planar = [rgb(130, 80, 60), rgb(141, 85, 50), rgb(152, 90, 40), rgb(163, 95, 30),
                  rgb(117, 85, 76), rgb(128, 90, 66), rgb(139, 95, 56), rgb(150, 100, 46),
                  rgb(104, 90, 93), rgb(115, 95, 83), rgb(126, 100, 73), rgb(137, 105, 63),
                  rgb(90, 95, 109), rgb(101, 100, 99), rgb(112, 105, 89), rgb(123, 110, 79)]
    requireTexels(decodeEtc2(PlanarBlock), planar)
}

// EAC alpha replaces only the alpha byte, with several tables, multipliers, and clamping.
#test
{
    func decodeAlpha(block: [..] const u8)->[16] u32
    {
        var result: #returntype
        for index in 16
        {
            result[index] = 0x00123456
        }

        TextureBlocks.decodeEacAlpha(block.buffer, ref result)
        return result
    }

    func alphaRows(alpha: [16] u32)->[16] u32
    {
        var result: #returntype
        for index in 16
        {
            result[index] = 0x00123456 | (alpha[index] << 24)
        }

        return result
    }

    // Base 128, multiplier 3, table 13. Selectors 0 to 7 run down the columns twice.
    const Ramp: [8] u8 = [128, 0x3D, 0x05, 0x39, 0x77, 0x05, 0x39, 0x77]
    let levels = [125_u32, 122, 119, 98, 128, 131, 134, 155]
    var ramp: [16] u32
    for y in 4
    {
        for x in 4
        {
            ramp[y * 4 + x] = levels[(x % 2) * 4 + y]
        }
    }

    requireTexels(decodeAlpha(Ramp), alphaRows(ramp))

    // Base 250, multiplier 15, table 0: selector 7 clamps up, selector 3 drops to 25.
    const Clamped: [8] u8 = [250, 0xF0, 0xFF, 0xFF, 0xFF, 0x6D, 0xB6, 0xDB]
    var clamped: [16] u32
    for index in 16
    {
        clamped[index] = (index % 4) < 2 ? 255 : 25
    }

    requireTexels(decodeAlpha(Clamped), alphaRows(clamped))

    // Multiplier 0 gives every texel the base value.
    const Flat: [8] u8 = [77, 0x05, 0x12, 0x34, 0x56, 0x78, 0x9A, 0xBC]
    var flat: [16] u32
    for index in 16
    {
        flat[index] = 77
    }

    requireTexels(decodeAlpha(Flat), alphaRows(flat))

    // Base 3, multiplier 1, table 0, selector 3: clamps down to 0.
    const Low: [8] u8 = [3, 0x10, 0x6D, 0xB6, 0xDB, 0x6D, 0xB6, 0xDB]
    var low: [16] u32
    requireTexels(decodeAlpha(Low), alphaRows(low))
}

// ETC2 RGBA blocks decode the color block after the alpha block, through the shared block decoder.
#test
{
    const Block: [16] u8 = [128, 0x3D, 0x05, 0x39, 0x77, 0x05, 0x39, 0x77,
                            0x8F, 0x40, 0x2C, 0x38, 0xF0, 0xF0, 0xCC, 0xCC]
    var image = Image.create(4, 4, .RGBA8)
    expect TextureBlocks.decode(ref image, Block, .ETC2RGBA)
    let color = image.pixelColor(2, 2)
    Swag.require(color.r == 255 and color.g == 106 and color.b == 255 and color.a == 119)
    let corner = image.pixelColor(1, 0)
    Swag.require(corner.r == 131 and corner.g == 63 and corner.b == 29 and corner.a == 128)
}

// ASTC void-extent blocks keep the top byte of each UNORM16 channel; HDR and malformed ones fail.
#test
{
    var constant = astcVoidExtent(0x1234, 0xABCD, 0x00FF, 0xFFFF)
    var expected: [16] u32
    for index in 16
    {
        expected[index] = rgba(0x12, 0xAB, 0x00, 0xFF)
    }

    requireTexels(constant.decode(), expected)

    // A bounded extent is valid when each low coordinate is below its high one.
    var bounded: AstcBlock
    bounded.field(0, 12, 0xDFC)
    bounded.values(12, 13, [0_u32, 100, 0, 100])
    bounded.values(64, 16, [0x1234_u32, 0xABCD, 0x00FF, 0xFFFF])
    requireTexels(bounded.decode(), expected)

    var errors: [16] u32
    for index in 16
    {
        errors[index] = AstcError
    }

    var hdr = astcVoidExtent(0x1234, 0xABCD, 0x00FF, 0xFFFF)
    hdr.field(9, 1, 1)
    requireTexels(hdr.decode(), errors)

    var reserved = astcVoidExtent(0x1234, 0xABCD, 0x00FF, 0xFFFF)
    reserved.bytes[1] &= ~0x08_u8
    requireTexels(reserved.decode(), errors)

    var empty: AstcBlock
    empty.field(0, 12, 0xDFC)
    empty.values(12, 13, [5_u32, 5, 0, 100])
    requireTexels(empty.decode(), errors)
}

// A single-partition RGB direct block (endpoint mode 8) with a 4x4 grid of 2-bit weights.
#test
{
    // Block mode 0x42: a 4x4 grid of four-level weights. 32 weight bits leave room for 8-bit endpoints.
    var block   = astcSingle(0x42, 8, [10_u32, 250, 20, 200, 30, 100])
    let weights = [0_u32, 1, 2, 3, 3, 2, 1, 0, 0, 0, 3, 3, 1, 1, 2, 2]
    block.weights(2, weights)

    // Weights 0, 21, 43, and 64 between 10/20/30 and 250/200/100.
    let levels = [rgb(10, 20, 30), rgb(89, 79, 53), rgb(171, 141, 77), rgb(250, 200, 100)]
    var expected: [16] u32
    for index in 16
    {
        expected[index] = levels[weights[index]]
    }

    requireTexels(block.decode(), expected)
}

// An RGBA direct block (endpoint mode 12) with blue contraction and trit-encoded weights.
#test
{
    // Block mode 0x51: a 4x4 grid of three-level weights in 26 bits.
    var block = astcSingle(0x51, 12, [200_u32, 40, 100, 60, 50, 80, 255, 128])

    // Trits of the weights 2,1,0,2,1 / 0,2,1,1,0 / 2,0,1,2,0 / 2, packed by hand in groups of five.
    block.weightBits(0, 26, 0x025238C6)
    let weights = [2_u32, 1, 0, 2, 1, 0, 2, 1, 1, 0, 2, 0, 1, 2, 0, 2]

    // The second sum is smaller, so the endpoints swap and contract toward blue:
    // 60/70/80/128 and 125/75/50/255, at weights 0, 32, and 64.
    let levels = [rgba(60, 70, 80, 128), rgba(92, 72, 65, 192), rgba(125, 75, 50, 255)]
    var expected: [16] u32
    for index in 16
    {
        expected[index] = levels[weights[index]]
    }

    requireTexels(block.decode(), expected)
}

// A luminance block (endpoint mode 0) whose 3x3 weight grid is bilinearly infilled.
#test
{
    // Block mode 0x1BF: a 3x3 grid of eight-level weights in 27 bits.
    var block = astcSingle(0x1BF, 0, [0_u32, 255])
    block.weights(3, [0_u32, 2, 4, 1, 3, 5, 7, 6, 0])

    // Grid weights 0, 18, 37 / 9, 27, 46 / 64, 55, 0 infill to these texel weights:
    // 0, 12, 24, 37 / 6, 19, 30, 43 / 26, 34, 32, 32 / 64, 58, 38, 0.
    let levels = [0_u32, 48, 96, 147, 24, 76, 120, 171, 104, 135, 128, 128, 255, 231, 151, 0]
    var expected: [16] u32
    for index in 16
    {
        expected[index] = gray(levels[index])
    }

    requireTexels(block.decode(), expected)
}

// A dual-plane RGBA block: the second plane drives alpha through the channel selector.
#test
{
    // Block mode 0x51F: two 2x2 planes of eight-level weights in 24 bits, then the selector.
    var block = astcSingle(0x51F, 12, [0_u32, 255, 0, 255, 0, 255, 255, 0])
    block.weights(3, [0_u32, 0, 0, 7, 7, 0, 7, 7])
    block.field(102, 2, 3)

    // Plane 0 grows down the rows and plane 1 across the columns, as weights 0, 20, 44, and 64.
    let color = [0_u32, 80, 175, 255]
    let alpha = [255_u32, 175, 80, 0]
    var expected: [16] u32
    for y in 4
    {
        for x in 4
        {
            expected[y * 4 + x] = gray(color[y], alpha[x])
        }
    }

    requireTexels(block.decode(), expected)
}

// A two-partition block with different endpoint modes, 4 and 9, chosen by the partition hash.
#test
{
    var block: AstcBlock
    block.field(0, 11, 0x51)
    block.field(11, 2, 1)
    block.field(13, 10, 5)

    // Base class 1: partition 0 uses class 1 mode 0 (4), partition 1 class 2 mode 1 (9). The last
    // encoded bits sit below the 26 weight bits.
    block.field(23, 6, 10)
    block.field(100, 2, 1)

    // Ten 7-bit endpoint values fit the 71 bits left. Mode 9 offsets +6, -28, and +5 sum below
    // zero, so its endpoints swap and contract toward blue.
    block.values(29, 7, [10_u32, 120, 127, 64, 50, 70, 30, 100, 90, 5])
    block.weightBits(0, 26, 0x025238C6)

    // Partition 1 covers the upper left of the block for partition index 5.
    let first  = rgb(134, 124, 90)
    let middle = rgb(137, 118, 92)
    let last   = rgb(139, 112, 95)
    let dark   = gray(20)
    let light  = gray(241, 129)
    let blend  = gray(131, 192)
    let expected = [first, middle, last, light,
                    middle, last, light, blend,
                    middle, dark, light, dark,
                    middle, light, dark, light]
    requireTexels(block.decode(), expected)
}

// A four-partition block sharing luminance endpoints, with all weights zero.
#test
{
    var block: AstcBlock
    block.field(0, 11, 0x42)
    block.field(11, 2, 3)
    block.field(13, 10, 777)
    block.values(29, 8, [10_u32, 0, 60, 0, 120, 0, 240, 0])
    let map = [0_u32, 3, 3, 3, 0, 1, 3, 3, 0, 1, 3, 3, 1, 1, 3, 2]
    let levels = [10_u32, 60, 120, 240]
    var expected: [16] u32
    for index in 16
    {
        expected[index] = gray(levels[map[index]])
    }

    requireTexels(block.decode(), expected)
}

// Illegal encodings and HDR content decode to the error color.
#test
{
    var errors: [16] u32
    for index in 16
    {
        errors[index] = AstcError
    }

    // The all-zero block mode is reserved.
    var zero: AstcBlock
    requireTexels(zero.decode(), errors)

    // A 12-wide weight grid does not fit a 4x4 block.
    var wide = astcSingle(0x004, 0, [0_u32, 255])
    requireTexels(wide.decode(), errors)

    // Dual plane with four partitions.
    var dualFour = astcSingle(0x51F, 0, [0_u32, 255])
    dualFour.field(11, 2, 3)
    requireTexels(dualFour.decode(), errors)

    // HDR endpoint modes.
    for mode in [2_u32, 3, 7, 11, 14, 15]
    {
        var hdr = astcSingle(0x42, mode, [0_u32, 255, 0, 255, 0, 255, 0, 255])
        requireTexels(hdr.decode(), errors)
    }

    // Fewer than 24 weight bits: a 2x2 grid of 2-bit weights.
    var sparse = astcSingle(0x10E, 0, [0_u32, 255])
    requireTexels(sparse.decode(), errors)

    // More than 96 weight bits: two 4x4 planes of 4-bit weights.
    var dense = astcSingle(0x642, 0, [0_u32, 255])
    requireTexels(dense.decode(), errors)

    // More than 18 endpoint values: four partitions of RGBA endpoints.
    var crowded: AstcBlock
    crowded.field(0, 11, 0x42)
    crowded.field(11, 2, 3)
    crowded.field(23, 6, 12 << 2)
    requireTexels(crowded.decode(), errors)

    // Sixteen endpoint values cannot fit in the 19 bits left by 80 weight bits.
    var cramped: AstcBlock
    cramped.field(0, 11, 0x253)
    cramped.field(11, 2, 1)
    cramped.field(23, 6, 12 << 2)
    requireTexels(cramped.decode(), errors)
}

func nextRandom(state: *u64)->u64
{
    var x = deref state
    x ^= x << 13
    x ^= x >> 7
    x ^= x << 17
    deref state = x
    return x
}

// Random blocks never fail to decode: ASTC returns texels or the error color, and ETC2 is opaque.
#test
{
    var state = 0x9E3779B97F4A7C15_u64
    for 20000
    {
        var block: [16] u8
        let low  = nextRandom(ref state)
        let high = nextRandom(ref state)
        for index in 8
        {
            block[index]     = cast(u8, (low >> (index * 8)) & 255)
            block[8 + index] = cast(u8, (high >> (index * 8)) & 255)
        }

        // Bias half of the blocks toward the legal 4x4 block modes.
        if low & 0x10000
        {
            const Modes: [6] u16 = [0x42, 0x51, 0x1BF, 0x51F, 0x10E, 0x253]
            let mode = Modes[(high >> 60) % 6]
            block[0] = cast(u8, mode & 255)
            block[1] = (block[1] & 0xF8) | cast(u8, mode >> 8)
        }

        var texels: [16] u32
        TextureBlocks.decodeAstcBlock(cast([*] const u8, ref block), ref texels)

        var etc: [16] u32
        TextureBlocks.decodeEtc2Block(cast([*] const u8, ref block), ref etc)
        for texel in etc
        {
            Swag.require((texel >> 24) == 255)
        }

        TextureBlocks.decodeEacAlpha(cast([*] const u8, ref block) + 8, ref etc)
    }

    // Partial blocks at the right and bottom edges, through the shared block decoder.
    var bytes: [12 * 16] u8
    for index in bytes.count
    {
        bytes[index] = cast(u8, nextRandom(ref state) & 255)
    }

    for format in [TextureBlocks.Format.ASTC4x4, TextureBlocks.Format.ETC2RGB, TextureBlocks.Format.ETC2RGBA]
    {
        var image = Image.create(13, 9, .RGBA8)
        expect TextureBlocks.decode(ref image, bytes, format)
    }
}

// Returns a one-level KTX2 file of 4x4 blocks with `vkFormat` and no supercompression.
func blocksKtx2(vkFormat: u32, blocks: [..] const u8)->ConcatBuffer
{
    const DataOffset = 136_u64
    var result: #returntype
    result.addBytes([171_u8, 75, 84, 88, 32, 50, 48, 187, 13, 10, 26, 10])
    for value in [vkFormat, 1, 4, 4, 0, 0, 1, 1, 0, 104, 28, 0, 0]
    {
        result.addNative(value)
    }

    for value in [0_u64, 0, DataOffset, blocks.count, blocks.count]
    {
        result.addNative(value)
    }

    // The decoder reads only the descriptor length and its alpha-association flag.
    result.addNative(28_u32)
    for 28
    {
        result.addNative(0_u8)
    }

    result.addBytes(blocks)
    result.makeLinear()
    return result
}

// KTX2 exposes ASTC 4x4 and ETC2 levels as compressed textures, and decodes them top down.
#test
{
    var astc = astcSingle(0x42, 8, [10_u32, 250, 20, 200, 30, 100])
    let weights = [0_u32, 1, 2, 3, 3, 2, 1, 0, 0, 0, 3, 3, 1, 1, 2, 2]
    astc.weights(2, weights)
    let astcTexels = astc.decode()

    const Etc: [8] u8 = [0x8F, 0x40, 0x2C, 0x38, 0xF0, 0xF0, 0xCC, 0xCC]
    let etcTexels = decodeEtc2(Etc)

    var etcAlpha: [16] u8 = [128, 0x3D, 0x05, 0x39, 0x77, 0x05, 0x39, 0x77,
                             0x8F, 0x40, 0x2C, 0x38, 0xF0, 0xF0, 0xCC, 0xCC]
    var etcAlphaTexels = etcTexels
    TextureBlocks.decodeEacAlpha(cast([*] const u8, ref etcAlpha), ref etcAlphaTexels)

    const VkFormats: [4] u32                       = [157, 158, 147, 152]
    const Formats:   [4] CompressedTextureFormat = [.ASTC4x4, .ASTC4x4, .ETC2RGB, .ETC2RGBA]
    for index in VkFormats.count
    {
        var blocks:   [..] const u8
        var expected: [16] u32
        switch index
        {
        case 0, 1:
            blocks   = astc.bytes
            expected = astcTexels
        case 2:
            blocks   = Etc
            expected = etcTexels
        default:
            blocks   = etcAlpha
            expected = etcAlphaTexels
        }

        let fixture = blocksKtx2(VkFormats[index], blocks)
        var reader  = expect ImageReader.decode("blocks.ktx2", nnBytes(fixture.toSlice()))
        let source  = expect reader.readCompressedTexture(0)
        Swag.require(source.format == Formats[index] and
                     source.width == 4 and
                     source.height == 4 and
                     source.data().count == blocks.count and
                     source.isSrgb == (index % 2 == 1) and
                     source.hasAlpha == (Formats[index] != .ETC2RGB))

        let decoded = expect source.decode()
        let regular = expect reader.read(0)
        Swag.require(Slice.equals(decoded.pixels.toSlice(), regular.pixels.toSlice()))
        for y in 4
        {
            for x in 4
            {
                let pixel  = decoded.pixelColor(x, y)
                let texel  = expected[y * 4 + x]
                let packed = rgba(cast(u32, pixel.r), cast(u32, pixel.g), cast(u32, pixel.b), cast(u32, pixel.a))
                Swag.require(packed == texel)
            }
        }
    }
}
