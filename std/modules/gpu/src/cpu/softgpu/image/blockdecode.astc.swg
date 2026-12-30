#global #[Swag.StrictSafety]
#global namespace SoftGpu.Image
#global internal

using Core

// ASTC decoder, 4x4 blocks, low dynamic range profile (Khronos Data Format Specification, section
// "ASTC"; decode mode as the Vulkan default: half-float output).
//
// A block is either a constant color (void extent) or a block mode, one to four partitions, color
// endpoints and a grid of weights, both stored as integer sequences: the weights from the end of the
// block backwards, the endpoints from the front. The decoder follows the reference decoder of the
// Arm ASTC encoder bit for bit, with these definitions where the reference reports an error: an
// invalid block, a void extent that is not low dynamic range, and an endpoint mode that is high
// dynamic range all decode to opaque magenta. A value written as the 16-bit result `c` becomes the
// half-float obtained by truncating `c / 65535` to eleven significant bits, as the reference does,
// and an sRGB format reads the top eight bits of each color channel through the sRGB curve.

// The five trits of each trit-block value, two bits each, the first trit lowest.
const AstcTrits: [256] u32 = [
    0, 1, 2, 32, 4, 5, 6, 33,
    8, 9, 10, 34, 40, 41, 42, 34,
    16, 17, 18, 36, 20, 21, 22, 37,
    24, 25, 26, 38, 640, 641, 642, 672,
    64, 65, 66, 96, 68, 69, 70, 97,
    72, 73, 74, 98, 104, 105, 106, 98,
    80, 81, 82, 100, 84, 85, 86, 101,
    88, 89, 90, 102, 644, 645, 646, 673,
    128, 129, 130, 160, 132, 133, 134, 161,
    136, 137, 138, 162, 168, 169, 170, 162,
    144, 145, 146, 164, 148, 149, 150, 165,
    152, 153, 154, 166, 648, 649, 650, 674,
    512, 513, 514, 544, 516, 517, 518, 545,
    520, 521, 522, 546, 552, 553, 554, 546,
    528, 529, 530, 548, 532, 533, 534, 549,
    536, 537, 538, 550, 680, 681, 682, 674,
    256, 257, 258, 288, 260, 261, 262, 289,
    264, 265, 266, 290, 296, 297, 298, 290,
    272, 273, 274, 292, 276, 277, 278, 293,
    280, 281, 282, 294, 656, 657, 658, 676,
    320, 321, 322, 352, 324, 325, 326, 353,
    328, 329, 330, 354, 360, 361, 362, 354,
    336, 337, 338, 356, 340, 341, 342, 357,
    344, 345, 346, 358, 660, 661, 662, 677,
    384, 385, 386, 416, 388, 389, 390, 417,
    392, 393, 394, 418, 424, 425, 426, 418,
    400, 401, 402, 420, 404, 405, 406, 421,
    408, 409, 410, 422, 664, 665, 666, 678,
    576, 577, 578, 608, 580, 581, 582, 609,
    584, 585, 586, 610, 616, 617, 618, 610,
    592, 593, 594, 612, 596, 597, 598, 613,
    600, 601, 602, 614, 680, 681, 682, 678]

// The three quints of each quint-block value, three bits each, the first quint lowest.
const AstcQuints: [128] u32 = [
    0, 1, 2, 3, 4, 32, 36, 292,
    8, 9, 10, 11, 12, 33, 100, 292,
    16, 17, 18, 19, 20, 34, 164, 292,
    24, 25, 26, 27, 28, 35, 228, 292,
    64, 65, 66, 67, 68, 96, 260, 288,
    72, 73, 74, 75, 76, 97, 268, 289,
    80, 81, 82, 83, 84, 98, 276, 290,
    88, 89, 90, 91, 92, 99, 284, 291,
    128, 129, 130, 131, 132, 160, 258, 259,
    136, 137, 138, 139, 140, 161, 266, 267,
    144, 145, 146, 147, 148, 162, 274, 275,
    152, 153, 154, 155, 156, 163, 282, 283,
    192, 193, 194, 195, 196, 224, 256, 257,
    200, 201, 202, 203, 204, 225, 264, 265,
    208, 209, 210, 211, 212, 226, 272, 273,
    216, 217, 218, 219, 220, 227, 280, 281]

// Per quantization level, 2 to 256 values: plain bits, then whether a trit or a quint is added.
const AstcBits: [21] u32 = [
    1, 0, 2, 0, 1, 3, 1, 2, 4, 2, 3, 5, 3, 4, 6, 4, 5, 7, 5, 6, 8]

const AstcTrit: [21] u32 = [
    0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0]

const AstcQuint: [21] u32 = [
    0, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0]

// Color endpoint values of the levels 6 to 256 in order, unquantized to eight bits.
const AstcColorUnquant: [1192] u32 = [
    0, 255, 51, 204, 102, 153, 0, 36, 73, 109, 146, 182, 219, 255, 0, 255,
    28, 227, 56, 199, 84, 171, 113, 142, 0, 255, 69, 186, 23, 232, 92, 163,
    46, 209, 116, 139, 0, 17, 34, 51, 68, 85, 102, 119, 136, 153, 170, 187,
    204, 221, 238, 255, 0, 255, 67, 188, 13, 242, 80, 175, 27, 228, 94, 161,
    40, 215, 107, 148, 54, 201, 121, 134, 0, 255, 33, 222, 66, 189, 99, 156,
    11, 244, 44, 211, 77, 178, 110, 145, 22, 233, 55, 200, 88, 167, 121, 134,
    0, 8, 16, 24, 33, 41, 49, 57, 66, 74, 82, 90, 99, 107, 115, 123,
    132, 140, 148, 156, 165, 173, 181, 189, 198, 206, 214, 222, 231, 239, 247, 255,
    0, 255, 32, 223, 65, 190, 97, 158, 6, 249, 39, 216, 71, 184, 104, 151,
    13, 242, 45, 210, 78, 177, 110, 145, 19, 236, 52, 203, 84, 171, 117, 138,
    26, 229, 58, 197, 91, 164, 123, 132, 0, 255, 16, 239, 32, 223, 48, 207,
    65, 190, 81, 174, 97, 158, 113, 142, 5, 250, 21, 234, 38, 217, 54, 201,
    70, 185, 86, 169, 103, 152, 119, 136, 11, 244, 27, 228, 43, 212, 59, 196,
    76, 179, 92, 163, 108, 147, 124, 131, 0, 4, 8, 12, 16, 20, 24, 28,
    32, 36, 40, 44, 48, 52, 56, 60, 65, 69, 73, 77, 81, 85, 89, 93,
    97, 101, 105, 109, 113, 117, 121, 125, 130, 134, 138, 142, 146, 150, 154, 158,
    162, 166, 170, 174, 178, 182, 186, 190, 195, 199, 203, 207, 211, 215, 219, 223,
    227, 231, 235, 239, 243, 247, 251, 255, 0, 255, 16, 239, 32, 223, 48, 207,
    64, 191, 80, 175, 96, 159, 112, 143, 3, 252, 19, 236, 35, 220, 51, 204,
    67, 188, 83, 172, 100, 155, 116, 139, 6, 249, 22, 233, 38, 217, 54, 201,
    71, 184, 87, 168, 103, 152, 119, 136, 9, 246, 25, 230, 42, 213, 58, 197,
    74, 181, 90, 165, 106, 149, 122, 133, 13, 242, 29, 226, 45, 210, 61, 194,
    77, 178, 93, 162, 109, 146, 125, 130, 0, 255, 8, 247, 16, 239, 24, 231,
    32, 223, 40, 215, 48, 207, 56, 199, 64, 191, 72, 183, 80, 175, 88, 167,
    96, 159, 104, 151, 112, 143, 120, 135, 2, 253, 10, 245, 18, 237, 26, 229,
    35, 220, 43, 212, 51, 204, 59, 196, 67, 188, 75, 180, 83, 172, 91, 164,
    99, 156, 107, 148, 115, 140, 123, 132, 5, 250, 13, 242, 21, 234, 29, 226,
    37, 218, 45, 210, 53, 202, 61, 194, 70, 185, 78, 177, 86, 169, 94, 161,
    102, 153, 110, 145, 118, 137, 126, 129, 0, 2, 4, 6, 8, 10, 12, 14,
    16, 18, 20, 22, 24, 26, 28, 30, 32, 34, 36, 38, 40, 42, 44, 46,
    48, 50, 52, 54, 56, 58, 60, 62, 64, 66, 68, 70, 72, 74, 76, 78,
    80, 82, 84, 86, 88, 90, 92, 94, 96, 98, 100, 102, 104, 106, 108, 110,
    112, 114, 116, 118, 120, 122, 124, 126, 129, 131, 133, 135, 137, 139, 141, 143,
    145, 147, 149, 151, 153, 155, 157, 159, 161, 163, 165, 167, 169, 171, 173, 175,
    177, 179, 181, 183, 185, 187, 189, 191, 193, 195, 197, 199, 201, 203, 205, 207,
    209, 211, 213, 215, 217, 219, 221, 223, 225, 227, 229, 231, 233, 235, 237, 239,
    241, 243, 245, 247, 249, 251, 253, 255, 0, 255, 8, 247, 16, 239, 24, 231,
    32, 223, 40, 215, 48, 207, 56, 199, 64, 191, 72, 183, 80, 175, 88, 167,
    96, 159, 104, 151, 112, 143, 120, 135, 1, 254, 9, 246, 17, 238, 25, 230,
    33, 222, 41, 214, 49, 206, 57, 198, 65, 190, 73, 182, 81, 174, 89, 166,
    97, 158, 105, 150, 113, 142, 121, 134, 3, 252, 11, 244, 19, 236, 27, 228,
    35, 220, 43, 212, 51, 204, 59, 196, 67, 188, 75, 180, 83, 172, 91, 164,
    99, 156, 107, 148, 115, 140, 123, 132, 4, 251, 12, 243, 20, 235, 28, 227,
    36, 219, 44, 211, 52, 203, 60, 195, 68, 187, 76, 179, 84, 171, 92, 163,
    100, 155, 108, 147, 116, 139, 124, 131, 6, 249, 14, 241, 22, 233, 30, 225,
    38, 217, 46, 209, 54, 201, 62, 193, 70, 185, 78, 177, 86, 169, 94, 161,
    102, 153, 110, 145, 118, 137, 126, 129, 0, 255, 4, 251, 8, 247, 12, 243,
    16, 239, 20, 235, 24, 231, 28, 227, 32, 223, 36, 219, 40, 215, 44, 211,
    48, 207, 52, 203, 56, 199, 60, 195, 64, 191, 68, 187, 72, 183, 76, 179,
    80, 175, 84, 171, 88, 167, 92, 163, 96, 159, 100, 155, 104, 151, 108, 147,
    112, 143, 116, 139, 120, 135, 124, 131, 1, 254, 5, 250, 9, 246, 13, 242,
    17, 238, 21, 234, 25, 230, 29, 226, 33, 222, 37, 218, 41, 214, 45, 210,
    49, 206, 53, 202, 57, 198, 61, 194, 65, 190, 69, 186, 73, 182, 77, 178,
    81, 174, 85, 170, 89, 166, 93, 162, 97, 158, 101, 154, 105, 150, 109, 146,
    113, 142, 117, 138, 121, 134, 125, 130, 2, 253, 6, 249, 10, 245, 14, 241,
    18, 237, 22, 233, 26, 229, 30, 225, 34, 221, 38, 217, 42, 213, 46, 209,
    50, 205, 54, 201, 58, 197, 62, 193, 66, 189, 70, 185, 74, 181, 78, 177,
    82, 173, 86, 169, 90, 165, 94, 161, 98, 157, 102, 153, 106, 149, 110, 145,
    114, 141, 118, 137, 122, 133, 126, 129, 0, 1, 2, 3, 4, 5, 6, 7,
    8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23,
    24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39,
    40, 41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51, 52, 53, 54, 55,
    56, 57, 58, 59, 60, 61, 62, 63, 64, 65, 66, 67, 68, 69, 70, 71,
    72, 73, 74, 75, 76, 77, 78, 79, 80, 81, 82, 83, 84, 85, 86, 87,
    88, 89, 90, 91, 92, 93, 94, 95, 96, 97, 98, 99, 100, 101, 102, 103,
    104, 105, 106, 107, 108, 109, 110, 111, 112, 113, 114, 115, 116, 117, 118, 119,
    120, 121, 122, 123, 124, 125, 126, 127, 128, 129, 130, 131, 132, 133, 134, 135,
    136, 137, 138, 139, 140, 141, 142, 143, 144, 145, 146, 147, 148, 149, 150, 151,
    152, 153, 154, 155, 156, 157, 158, 159, 160, 161, 162, 163, 164, 165, 166, 167,
    168, 169, 170, 171, 172, 173, 174, 175, 176, 177, 178, 179, 180, 181, 182, 183,
    184, 185, 186, 187, 188, 189, 190, 191, 192, 193, 194, 195, 196, 197, 198, 199,
    200, 201, 202, 203, 204, 205, 206, 207, 208, 209, 210, 211, 212, 213, 214, 215,
    216, 217, 218, 219, 220, 221, 222, 223, 224, 225, 226, 227, 228, 229, 230, 231,
    232, 233, 234, 235, 236, 237, 238, 239, 240, 241, 242, 243, 244, 245, 246, 247,
    248, 249, 250, 251, 252, 253, 254, 255]

// Weights of the levels 2 to 32 unquantized to zero to 64, indexed [level, coded value].
const AstcWeightUnquant: [12, 32] u32 = [
    0, 64, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 32, 64, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 21, 43, 64, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 16, 32, 48, 64, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 64, 12, 52, 25, 39, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 9, 18, 27, 37, 46, 55, 64, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 64, 7, 57, 14, 50, 21, 43, 28, 36, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 64, 17, 47, 5, 59, 23, 41, 11, 53, 28, 36, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 4, 8, 12, 17, 21, 25, 29, 35, 39, 43, 47, 52, 56, 60, 64,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 64, 16, 48, 3, 61, 19, 45, 6, 58, 23, 41, 9, 55, 26, 38,
    13, 51, 29, 35, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 64, 8, 56, 16, 48, 24, 40, 2, 62, 11, 53, 19, 45, 27, 37,
    5, 59, 13, 51, 22, 42, 30, 34, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 22, 24, 26, 28, 30,
    34, 36, 38, 40, 42, 44, 46, 48, 50, 52, 54, 56, 58, 60, 62, 64]

const AstcLevelValues: [21] u32 = [2, 3, 4, 5, 6, 8, 10, 12, 16, 20, 24, 32, 40, 48, 64, 80, 96, 128, 160, 192, 256]

// Bits of a sequence of `count` values of quantization `level`: plain bits plus a trit or quint block.
func astcSequenceBits(count, level: u32)->u32
{
    var bits = AstcBits[level] * count
    if AstcTrit[level] != 0
    {
        bits += (8 * count + 4) / 5
    }

    if AstcQuint[level] != 0
    {
        bits += (7 * count + 2) / 3
    }

    return bits
}

// Reads `count` bits at `position`; a reversed read counts from the end of the block backwards.
func astcRead(block: [..] const u8, position, count: u32, reversed: bool)->u32
{
    if not reversed
    {
        return readBits(block, position, count)
    }

    var result = 0_u32
    for bit in count
    {
        let at = 127 - (position + cast(u32, bit))
        result |= ((cast(u32, block[at >> 3]) >> (at & 7)) & 1) << cast(u32, bit)
    }

    return result
}

// Decodes `count` values of a bit, trit and quint sequence into `values`, one entry per value.
func astcDecodeSequence(block: [..] const u8, level, count, start: u32, reversed: bool, values: [..] u32)
{
    var results: [72] u32
    var packed:  [24] u32
    let bits       = AstcBits[level]
    let trits      = AstcTrit[level] != 0
    let quints     = AstcQuint[level] != 0
    let tritCount  = [2_u32, 2, 1, 2, 1]
    let tritShift  = [0_u32, 2, 4, 5, 7]
    let quintCount = [3_u32, 2, 2]
    let quintShift = [0_u32, 3, 5]

    var position = start
    var low      = 0_u32
    var high     = 0_u32
    for index in count
    {
        results[index] = astcRead(block, position, bits, reversed)
        position       += bits
        if trits
        {
            packed[high] |= astcRead(block, position, tritCount[low], reversed) << tritShift[low]
            position     += tritCount[low]
            if low == 4
            {
                high += 1
                low  = 0
            }
            else
            {
                low += 1
            }
        }

        if quints
        {
            packed[high] |= astcRead(block, position, quintCount[low], reversed) << quintShift[low]
            position     += quintCount[low]
            if low == 2
            {
                high += 1
                low  = 0
            }
            else
            {
                low += 1
            }
        }
    }

    if trits
    {
        for group in (count + 4) / 5
        {
            let entry = AstcTrits[packed[group]]
            for k in 5
            {
                results[group * 5 + k] |= ((entry >> (2 * cast(u32, k))) & 3) << bits
            }
        }
    }

    if quints
    {
        for group in (count + 2) / 3
        {
            let entry = AstcQuints[packed[group]]
            for k in 3
            {
                results[group * 3 + k] |= ((entry >> (3 * cast(u32, k))) & 7) << bits
            }
        }
    }

    for index in count
    {
        values[index] = results[index]
    }
}

// The constant color of an invalid block.
func astcMagenta(texels: [..] Math.Vector4)
{
    for index in 16
    {
        texels[index] = {1, 0, 1, 1}
    }
}

// Converts a 16-bit unorm value to the bits of a half-float by truncation, as the reference does.
func astcUnormToHalf(value: u32)->u32
{
    if value == 0xFFFF
    {
        return 0x3C00
    }

    if value < 4
    {
        return value << 8
    }

    var lead = 0_u32
    while (value & (0x8000 >> lead)) == 0
    {
        lead += 1
    }

    let shifted = (value << (lead + 1)) & 0xFFFF
    return (shifted >> 6) | ((14 - lead) << 10)
}

// The seeded hash behind partition assignment, with wrapping 32-bit arithmetic.
#[Swag.Safety(.Overflow, false)]
func astcHash(value: u32)->u32
{
    var input = value
    input ^= input >> 15
    input *= 0xEEDE0891
    input ^= input >> 5
    input += input << 16
    input ^= input >> 7
    input ^= input >> 3
    input ^= input << 6
    input ^= input >> 17
    return input
}

// The partition of the texel at (x, y) of a 4x4 block.
func astcPartition(index, x, y, count: u32)->u32
{
    let seed = index + (count - 1) * 1024
    let hash = astcHash(seed)
    var seeds: [12] u32
    for k in 8
    {
        seeds[k] = (hash >> (4 * cast(u32, k))) & 15
    }

    seeds[8]  = (hash >> 18) & 15
    seeds[9]  = (hash >> 22) & 15
    seeds[10] = (hash >> 26) & 15
    seeds[11] = ((hash >> 30) | (hash << 2)) & 15
    for k in 12
    {
        seeds[k] *= seeds[k]
    }

    var shift1 = count == 3 ? 6_u32 : 5
    var shift2 = (seed & 2) != 0 ? 4_u32 : 5
    if (seed & 1) != 0
    {
        shift1 = (seed & 2) != 0 ? 4 : 5
        shift2 = count == 3 ? 6 : 5
    }

    let shift3 = (seed & 16) != 0 ? shift1 : shift2
    for k in 8
    {
        seeds[k] >>= (k & 1) == 0 ? shift1 : shift2
    }

    for k in 4
    {
        seeds[8 + k] >>= shift3
    }

    // Coordinates of a block with fewer than 32 texels are doubled.
    let px = x << 1
    let py = y << 1
    var a  = (seeds[0] * px + seeds[1] * py + (hash >> 14)) & 63
    var b  = (seeds[2] * px + seeds[3] * py + (hash >> 10)) & 63
    var c  = (seeds[4] * px + seeds[5] * py + (hash >> 6)) & 63
    var d  = (seeds[6] * px + seeds[7] * py + (hash >> 2)) & 63
    if count <= 3
    {
        d = 0
    }

    if count <= 2
    {
        c = 0
    }

    if count <= 1
    {
        b = 0
    }

    if a >= b and a >= c and a >= d
    {
        return 0
    }

    if b >= c and b >= d
    {
        return 1
    }

    return c >= d ? 2 : 3
}

struct AstcMode
{
    valid:    bool
    dual:     bool
    xWeights: u32
    yWeights: u32
    quant:    u32
}

// Decodes the block mode of a 2D block. `Valid` is false for reserved modes and for modes whose weight
// grid does not fit a 4x4 block or whose weights need fewer than 24 or more than 96 bits.
func astcBlockMode(mode: u32)->AstcMode
{
    var result: AstcMode
    var base = (mode >> 4) & 1
    var high = (mode >> 9) & 1
    var dual = (mode >> 10) & 1
    let a    = (mode >> 5) & 3
    var x    = 0_u32
    var y    = 0_u32
    if (mode & 3) != 0
    {
        base |= (mode & 3) << 1
        var b = (mode >> 7) & 3
        switch (mode >> 2) & 3
        {
        case 0:
            x = b + 4
            y = a + 2

        case 1:
            x = b + 8
            y = a + 2

        case 2:
            x = a + 2
            y = b + 8

        default:
            b &= 1
            if (mode & 0x100) != 0
            {
                x = b + 2
                y = a + 2
            }
            else
            {
                x = a + 2
                y = b + 6
            }
        }
    }
    else
    {
        base |= ((mode >> 2) & 3) << 1
        if ((mode >> 2) & 3) == 0
        {
            return result
        }

        let b = (mode >> 9) & 3
        switch (mode >> 7) & 3
        {
        case 0:
            x = 12
            y = a + 2

        case 1:
            x = a + 2
            y = 12

        case 2:
            x    = a + 6
            y    = b + 6
            dual = 0
            high = 0

        default:
            switch (mode >> 5) & 3
            {
            case 0:
                x = 6
                y = 10

            case 1:
                x = 10
                y = 6

            default:
                return result
            }
        }
    }

    if base < 2 or x > 4 or y > 4
    {
        return result
    }

    let quant = (base - 2) + 6 * high
    let count = x * y * (dual + 1)
    let bits  = astcSequenceBits(count, quant)
    if bits < 24 or bits > 96
    {
        return result
    }

    result.valid    = true
    result.dual     = dual != 0
    result.xWeights = x
    result.yWeights = y
    result.quant    = quant
    return result
}

// Moves the blue channel back into red and green, the inverse of blue contraction.
func astcUncontract(color: [..] s32)
{
    color[0] = (color[0] + color[2]) >> 1
    color[1] = (color[1] + color[2]) >> 1
}

func astcClamp(value: s32)->s32
{
    if value < 0
    {
        return 0
    }

    return value > 255 ? 255 : value
}

// Expands the integers of one partition to two 8-bit RGBA endpoints, `endpoints[0..3]` and `[4..7]`.
// An endpoint mode of the high dynamic range gives the error color.
func astcEndpoints(format: u32, values: [..] const u32, endpoints: [..] s32)
{
    let v0 = cast(s32, values[0])
    let v1 = cast(s32, values[1])
    var first:  [4] s32
    var second: [4] s32
    switch format
    {
    case 0:
        first  = [v0, v0, v0, 255]
        second = [v1, v1, v1, 255]

    case 1:
        let low  = (v0 >> 2) | (v1 & 0xC0)
        var high = low + (v1 & 0x3F)
        if high > 255
        {
            high = 255
        }

        first  = [low, low, low, 255]
        second = [high, high, high, 255]

    case 4:
        first  = [v0, v0, v0, cast(s32, values[2])]
        second = [v1, v1, v1, cast(s32, values[3])]

    case 5:
        var lum0   = v0 | ((v1 & 0x80) << 1)
        var alpha0 = cast(s32, values[2]) | ((cast(s32, values[3]) & 0x80) << 1)
        var lum1   = v1 & 0x7F
        var alpha1 = cast(s32, values[3]) & 0x7F
        if (lum1 & 0x40) != 0
        {
            lum1 -= 0x80
        }

        if (alpha1 & 0x40) != 0
        {
            alpha1 -= 0x80
        }

        lum0   >>= 1
        lum1   >>= 1
        alpha0 >>= 1
        alpha1 >>= 1
        lum1   = astcClamp(lum1 + lum0)
        alpha1 = astcClamp(alpha1 + alpha0)
        first  = [lum0, lum0, lum0, alpha0]
        second = [lum1, lum1, lum1, alpha1]

    case 6:
        let scale = cast(s32, values[3])
        first  = [(v0 * scale) >> 8, (v1 * scale) >> 8, (cast(s32, values[2]) * scale) >> 8, 255]
        second = [v0, v1, cast(s32, values[2]), 255]

    case 10:
        let scale = cast(s32, values[3])
        first  = [(v0 * scale) >> 8, (v1 * scale) >> 8, (cast(s32, values[2]) * scale) >> 8, cast(s32, values[4])]
        second = [v0, v1, cast(s32, values[2]), cast(s32, values[5])]

    case 8, 12:
        first  = [v0, cast(s32, values[2]), cast(s32, values[4]), 255]
        second = [v1, cast(s32, values[3]), cast(s32, values[5]), 255]
        if format == 12
        {
            first[3]  = cast(s32, values[6])
            second[3] = cast(s32, values[7])
        }

        if first[0] + first[1] + first[2] > second[0] + second[1] + second[2]
        {
            astcUncontract(first)
            astcUncontract(second)
            let saved = first
            first  = second
            second = saved
        }

    case 9, 13:
        first  = [v0, cast(s32, values[2]), cast(s32, values[4]), 255]
        second = [v1, cast(s32, values[3]), cast(s32, values[5]), 255]
        if format == 13
        {
            first[3]  = cast(s32, values[6])
            second[3] = cast(s32, values[7])
        }

        // Bit transfer: the base gains the top bit of its delta, the delta becomes a signed 6-bit value.
        for k in 4
        {
            let delta = second[k]
            first[k] = (first[k] >> 1) | (delta & 0x80)
            var small = (delta >> 1) & 0x3F
            if (small & 0x20) != 0
            {
                small -= 0x40
            }

            second[k] = small
        }

        let sum = second[0] + second[1] + second[2]
        for k in 4
        {
            second[k] = second[k] + first[k]
        }

        if sum < 0
        {
            astcUncontract(first)
            astcUncontract(second)
            let saved = first
            first  = second
            second = saved
        }

        for k in 4
        {
            first[k]  = astcClamp(first[k])
            second[k] = astcClamp(second[k])
        }

        if format == 9
        {
            first[3]  = 255
            second[3] = 255
        }

    default:
        first  = [255, 0, 255, 255]
        second = [255, 0, 255, 255]
    }

    for k in 4
    {
        endpoints[k]     = first[k]
        endpoints[4 + k] = second[k]
    }
}

// Unquantizes the coded endpoint values of a quantization level to eight bits.
// The `while` form avoids a Release loop-vectorizer defect fixed in the compiler sources; restore
// `for index in count` once the published compilers are rebuilt from them.
#[Swag.NoInline]
func astcUnquantColors(level: u32, coded: [..] const u32, colors: [..] u32)
{
    var offset = 0_u32
    for earlier in 4 until level
    {
        offset += AstcLevelValues[earlier]
    }

    var index = 0_u32
    while index < coded.count
    {
        colors[index] = AstcColorUnquant[offset + coded[index]]
        index         += 1
    }
}

func decodeAstc(block: [..] const u8, srgb: bool, texels: [..] Math.Vector4)
{
    let mode = readBits(block, 0, 11)

    // Constant color: four 16-bit channels.
    if (mode & 0x1FF) == 0x1FC
    {
        if (mode & 0x200) != 0 or readBits(block, 10, 2) != 3
        {
            astcMagenta(texels)
            return
        }

        let lowS  = readBits(block, 12, 13)
        let highS = readBits(block, 25, 13)
        let lowT  = readBits(block, 38, 13)
        let highT = readBits(block, 51, 13)
        let open  = lowS == 0x1FFF and highS == 0x1FFF and lowT == 0x1FFF and highT == 0x1FFF
        if (lowS >= highS or lowT >= highT) and not open
        {
            astcMagenta(texels)
            return
        }

        var color: [4] f32
        for channel in 4
        {
            let value = cast(u32, Slice.loadAt!{u16}(block, 8 + channel * 2))
            if srgb and channel < 3
            {
                color[channel] = srgbToLinear(value >> 8)
            }
            else
            {
                color[channel] = halfToFloat(astcUnormToHalf(value))
            }
        }

        for index in 16
        {
            texels[index] = {color[0], color[1], color[2], color[3]}
        }

        return
    }

    let info       = astcBlockMode(mode)
    let partitions = readBits(block, 11, 2) + 1
    if not info.valid or (info.dual and partitions == 4)
    {
        astcMagenta(texels)
        return
    }

    // Weights, stored backwards from the end of the block.
    let gridCount  = info.xWeights * info.yWeights
    let realCount  = info.dual ? gridCount * 2 : gridCount
    let weightBits = astcSequenceBits(realCount, info.quant)
    var coded: [64] u32
    astcDecodeSequence(block, info.quant, realCount, 0, true, coded)
    var grid: [2, 32] u32
    for index in gridCount
    {
        if info.dual
        {
            grid[0, index] = AstcWeightUnquant[info.quant, coded[index * 2]]
            grid[1, index] = AstcWeightUnquant[info.quant, coded[index * 2 + 1]]
        }
        else
        {
            grid[0, index] = AstcWeightUnquant[info.quant, coded[index]]
        }
    }

    // Endpoint modes.
    var formats: [4] u32
    var below          = 128 - weightBits
    var highSize       = 0_u32
    var partitionIndex = 0_u32
    if partitions == 1
    {
        formats[0] = readBits(block, 13, 4)
    }
    else
    {
        highSize = 3 * partitions - 4
        below    -= highSize
        let encoded   = readBits(block, 23, 6) | (readBits(block, below, highSize) << 6)
        var baseClass = encoded & 3
        if baseClass == 0
        {
            for part in partitions
            {
                formats[part] = (encoded >> 2) & 15
            }

            below    += highSize
            highSize = 0
        }
        else
        {
            var at = 2_u32
            baseClass -= 1
            for part in partitions
            {
                formats[part] = (((encoded >> at) & 1) + baseClass) << 2
                at += 1
            }

            for part in partitions
            {
                formats[part] |= (encoded >> at) & 3
                at += 2
            }
        }

        partitionIndex = readBits(block, 13, 10)
    }

    var integerCount = 0_u32
    for part in partitions
    {
        integerCount += ((formats[part] >> 2) + 1) * 2
    }

    if integerCount > 18
    {
        astcMagenta(texels)
        return
    }

    var colorBits = (partitions == 1 ? 111 : 99) - cast(s32, weightBits) - cast(s32, highSize)
    if info.dual
    {
        colorBits -= 2
    }

    if colorBits < 0
    {
        colorBits = 0
    }

    var level = 20_u32
    while level >= 4 and astcSequenceBits(integerCount, level) > cast(u32, colorBits)
    {
        level -= 1
    }

    if level < 4
    {
        astcMagenta(texels)
        return
    }

    var plane2 = 0_u32
    if info.dual
    {
        plane2 = readBits(block, below - 2, 2)
    }

    var integers: [32] u32
    astcDecodeSequence(block, level, integerCount, partitions == 1 ? 17 : 29, false, integers)
    var colors: [32] u32
    astcUnquantColors(level, integers[until integerCount], colors[until integerCount])

    // Endpoints of every partition, as 16-bit values.
    var endpoints: [4, 8] s32
    var used = 0_u32
    for part in partitions
    {
        let colorEnd = used + ((formats[part] >> 2) + 1) * 2
        var eight: [8] s32
        astcEndpoints(formats[part], colors[used until colorEnd], eight)
        used = colorEnd
        for k in 8
        {
            if srgb and (k & 3) < 3
            {
                endpoints[part, k] = (eight[k] << 8) | 0x80
            }
            else
            {
                endpoints[part, k] = eight[k] * 257
            }
        }
    }

    // Each texel blends its partition's endpoints by weights interpolated from the grid.
    for index in 16
    {
        let texel = cast(u32, index)
        let x     = texel & 3
        let y     = texel >> 2
        let part  = partitions == 1 ? 0 : astcPartition(partitionIndex, x, y, partitions)

        let gridX   = ((342 * x * (info.xWeights - 1)) + 32) >> 6
        let gridY   = ((342 * y * (info.yWeights - 1)) + 32) >> 6
        let fracX   = gridX & 15
        let fracY   = gridY & 15
        let first   = (gridX >> 4) + (gridY >> 4) * info.xWeights
        let w3      = (fracX * fracY + 8) >> 4
        let w1      = fracX - w3
        let w2      = fracY - w3
        let w0      = 16 + w3 - fracX - fracY
        let taps    = [first, first + 1, first + info.xWeights, first + info.xWeights + 1]
        let factors = [w0, w1, w2, w3]
        var sums: [2] u32
        for plane in 2
        {
            sums[plane] = 8
            for tap in 4
            {
                if factors[tap] != 0
                {
                    sums[plane] += grid[plane, taps[tap]] * factors[tap]
                }
            }

            sums[plane] >>= 4
        }

        var channels: [4] f32
        for channel in 4
        {
            var weight = cast(s32, sums[0])
            if info.dual and cast(u32, channel) == plane2
            {
                weight = cast(s32, sums[1])
            }

            let blended = (endpoints[part, channel] * (64 - weight) + endpoints[part, 4 + channel] * weight + 32) >> 6
            if srgb and channel < 3
            {
                channels[channel] = srgbToLinear(cast(u32, blended) >> 8)
            }
            else
            {
                channels[channel] = halfToFloat(astcUnormToHalf(cast(u32, blended)))
            }
        }

        texels[index] = {channels[0], channels[1], channels[2], channels[3]}
    }
}
