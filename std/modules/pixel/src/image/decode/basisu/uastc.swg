//! Format: UASTC LDR 4x4, the universal block format of Basis Universal (KTX2 color model 166).
//! Supported: Every one of the 19 modes, decoded to RGBA8 as the reference transcoder does.
//! Not supported: UASTC HDR. Transcoding to BC7, ASTC and ETC2 lives in `uastc.*.swg`.
//! Role: This file unpacks one 128-bit UASTC block and reconstructs its 16 texels.
//
// A UASTC block is an ASTC block in a denser coding: a prefix-coded mode, hints that speed up
// transcoding to other block formats, optional partition pattern and plane selector, endpoints in
// bounded integer sequence encoding, and weights. The mode, pattern, anchor and endpoint tables
// below come from the Basis Universal specification and its reference transcoder; the endpoint
// values are the ASTC unquantization of each endpoint range.
#global namespace Uastc

using Core, Core.Math

const BlockBytes = 16_u64
const ModeCount  = 19_u32
const SolidMode  = 8_u32

// Mode of each value of the low 7 bits of a block: a prefix code with 2 to 7 bits.
const HuffModes: [128] u8 = [
    11, 0, 10, 3, 11, 15, 12, 7, 11, 18, 10, 5, 11, 14, 12, 9, 11, 0, 10, 4, 11, 16, 12, 8, 11, 18, 10, 6, 11, 2, 12, 13,
    11, 0, 10, 3, 11, 17, 12, 7, 11, 18, 10, 5, 11, 14, 12, 9, 11, 0, 10, 4, 11, 1, 12, 8, 11, 18, 10, 6, 11, 2, 12, 13,
    11, 0, 10, 3, 11, 19, 12, 7, 11, 18, 10, 5, 11, 14, 12, 9, 11, 0, 10, 4, 11, 16, 12, 8, 11, 18, 10, 6, 11, 2, 12, 13,
    11, 0, 10, 3, 11, 17, 12, 7, 11, 18, 10, 5, 11, 14, 12, 9, 11, 0, 10, 4, 11, 1, 12, 8, 11, 18, 10, 6, 11, 2, 12, 13]

// Length in bits of each mode's prefix code.
const ModeCodeBits: [19] u8 = [4, 6, 5, 5, 5, 5, 5, 5, 5, 5, 3, 2, 3, 5, 5, 7, 6, 6, 4]

// Bits of the hints for other formats that follow the mode; a decoder to pixels skips them.
const ModeHintBits: [19] u8 = [15, 15, 15, 15, 15, 15, 15, 15, 0, 23, 17, 17, 17, 23, 23, 23, 23, 23, 15]

// Weight precision in bits.
const ModeWeightBits: [19] u8 = [4, 2, 3, 2, 2, 3, 2, 2, 0, 2, 4, 2, 3, 1, 2, 4, 2, 2, 5]

// Number of partition subsets.
const ModeSubsets: [19] u8 = [1, 1, 2, 3, 2, 1, 1, 2, 0, 2, 1, 1, 1, 1, 1, 1, 2, 1, 1]

// Number of endpoint components: 2 for luminance and alpha, 3 for RGB, 4 for RGBA.
const ModeComponents: [19] u8 = [3, 3, 3, 3, 3, 3, 3, 3, 4, 4, 4, 4, 4, 4, 4, 2, 2, 2, 3]

// Plain bits of each endpoint value in its integer sequence encoding.
const ModeEndpointBits: [19] u8 = [6, 8, 4, 2, 3, 8, 5, 3, 1, 4, 4, 4, 6, 8, 8, 8, 8, 8, 5]

// Radix of the trit (3) or quint (5) packed beside the plain bits, or 0.
const ModeEndpointRadix: [19] u8 = [3, 0, 0, 3, 5, 0, 5, 5, 0, 0, 3, 3, 3, 0, 0, 0, 0, 0, 0]

// Start of each mode's endpoint range in [[EndpointValues]].
const ModeEndpointTable: [19] u16 = [308, 500, 12, 0, 60, 500, 148, 60, 0, 12, 100, 100, 308, 500, 500, 500, 500, 500, 28]

// Unquantized 8-bit endpoint of every coded value, for each endpoint range the modes use.
const EndpointValues: [756] u8 = [
    0, 255, 69, 186, 23, 232, 92, 163, 46, 209, 116, 139, 0, 17, 34, 51, 68, 85, 102, 119, 136, 153, 170, 187,
    204, 221, 238, 255, 0, 8, 16, 24, 33, 41, 49, 57, 66, 74, 82, 90, 99, 107, 115, 123, 132, 140, 148, 156,
    165, 173, 181, 189, 198, 206, 214, 222, 231, 239, 247, 255, 0, 255, 32, 223, 65, 190, 97, 158, 6, 249, 39, 216,
    71, 184, 104, 151, 13, 242, 45, 210, 78, 177, 110, 145, 19, 236, 52, 203, 84, 171, 117, 138, 26, 229, 58, 197,
    91, 164, 123, 132, 0, 255, 16, 239, 32, 223, 48, 207, 65, 190, 81, 174, 97, 158, 113, 142, 5, 250, 21, 234,
    38, 217, 54, 201, 70, 185, 86, 169, 103, 152, 119, 136, 11, 244, 27, 228, 43, 212, 59, 196, 76, 179, 92, 163,
    108, 147, 124, 131, 0, 255, 8, 247, 16, 239, 24, 231, 32, 223, 40, 215, 48, 207, 56, 199, 64, 191, 72, 183,
    80, 175, 88, 167, 96, 159, 104, 151, 112, 143, 120, 135, 1, 254, 9, 246, 17, 238, 25, 230, 33, 222, 41, 214,
    49, 206, 57, 198, 65, 190, 73, 182, 81, 174, 89, 166, 97, 158, 105, 150, 113, 142, 121, 134, 3, 252, 11, 244,
    19, 236, 27, 228, 35, 220, 43, 212, 51, 204, 59, 196, 67, 188, 75, 180, 83, 172, 91, 164, 99, 156, 107, 148,
    115, 140, 123, 132, 4, 251, 12, 243, 20, 235, 28, 227, 36, 219, 44, 211, 52, 203, 60, 195, 68, 187, 76, 179,
    84, 171, 92, 163, 100, 155, 108, 147, 116, 139, 124, 131, 6, 249, 14, 241, 22, 233, 30, 225, 38, 217, 46, 209,
    54, 201, 62, 193, 70, 185, 78, 177, 86, 169, 94, 161, 102, 153, 110, 145, 118, 137, 126, 129, 0, 255, 4, 251,
    8, 247, 12, 243, 16, 239, 20, 235, 24, 231, 28, 227, 32, 223, 36, 219, 40, 215, 44, 211, 48, 207, 52, 203,
    56, 199, 60, 195, 64, 191, 68, 187, 72, 183, 76, 179, 80, 175, 84, 171, 88, 167, 92, 163, 96, 159, 100, 155,
    104, 151, 108, 147, 112, 143, 116, 139, 120, 135, 124, 131, 1, 254, 5, 250, 9, 246, 13, 242, 17, 238, 21, 234,
    25, 230, 29, 226, 33, 222, 37, 218, 41, 214, 45, 210, 49, 206, 53, 202, 57, 198, 61, 194, 65, 190, 69, 186,
    73, 182, 77, 178, 81, 174, 85, 170, 89, 166, 93, 162, 97, 158, 101, 154, 105, 150, 109, 146, 113, 142, 117, 138,
    121, 134, 125, 130, 2, 253, 6, 249, 10, 245, 14, 241, 18, 237, 22, 233, 26, 229, 30, 225, 34, 221, 38, 217,
    42, 213, 46, 209, 50, 205, 54, 201, 58, 197, 62, 193, 66, 189, 70, 185, 74, 181, 78, 177, 82, 173, 86, 169,
    90, 165, 94, 161, 98, 157, 102, 153, 106, 149, 110, 145, 114, 141, 118, 137, 122, 133, 126, 129, 0, 1, 2, 3,
    4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27,
    28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51,
    52, 53, 54, 55, 56, 57, 58, 59, 60, 61, 62, 63, 64, 65, 66, 67, 68, 69, 70, 71, 72, 73, 74, 75,
    76, 77, 78, 79, 80, 81, 82, 83, 84, 85, 86, 87, 88, 89, 90, 91, 92, 93, 94, 95, 96, 97, 98, 99,
    100, 101, 102, 103, 104, 105, 106, 107, 108, 109, 110, 111, 112, 113, 114, 115, 116, 117, 118, 119, 120, 121, 122, 123,
    124, 125, 126, 127, 128, 129, 130, 131, 132, 133, 134, 135, 136, 137, 138, 139, 140, 141, 142, 143, 144, 145, 146, 147,
    148, 149, 150, 151, 152, 153, 154, 155, 156, 157, 158, 159, 160, 161, 162, 163, 164, 165, 166, 167, 168, 169, 170, 171,
    172, 173, 174, 175, 176, 177, 178, 179, 180, 181, 182, 183, 184, 185, 186, 187, 188, 189, 190, 191, 192, 193, 194, 195,
    196, 197, 198, 199, 200, 201, 202, 203, 204, 205, 206, 207, 208, 209, 210, 211, 212, 213, 214, 215, 216, 217, 218, 219,
    220, 221, 222, 223, 224, 225, 226, 227, 228, 229, 230, 231, 232, 233, 234, 235, 236, 237, 238, 239, 240, 241, 242, 243,
    244, 245, 246, 247, 248, 249, 250, 251, 252, 253, 254, 255]

// Subset of each texel for the 30 two-subset patterns shared with BC7.
const Patterns2: [480] u8 = [
    0, 0, 1, 1, 0, 0, 1, 1, 0, 0, 1, 1, 0, 0, 1, 1,
    0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1,
    1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0,
    0, 0, 0, 1, 0, 0, 1, 1, 0, 0, 1, 1, 0, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 0, 1, 1, 1, 0, 1, 1, 0, 0,
    0, 0, 1, 1, 0, 1, 1, 1, 0, 1, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 0, 1, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0,
    1, 1, 1, 1, 1, 1, 1, 0, 1, 1, 0, 0, 1, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 1, 1,
    1, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 1, 0, 1, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 1, 0, 0, 0,
    1, 1, 1, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0,
    1, 0, 0, 0, 1, 1, 1, 0, 1, 1, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1, 0, 1, 1, 1, 0, 0, 0, 1,
    0, 1, 1, 1, 0, 0, 1, 1, 0, 0, 0, 1, 0, 0, 0, 0,
    0, 0, 1, 1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 1, 0, 0, 0, 1, 1, 0, 0, 1, 1, 1, 0,
    1, 1, 1, 1, 1, 1, 1, 1, 0, 1, 1, 1, 0, 0, 1, 1,
    1, 0, 0, 0, 1, 1, 0, 0, 1, 1, 0, 0, 1, 1, 1, 0,
    0, 0, 1, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 0,
    1, 1, 1, 1, 0, 1, 1, 1, 0, 1, 1, 1, 0, 0, 1, 1,
    0, 1, 1, 0, 0, 1, 1, 0, 0, 1, 1, 0, 0, 1, 1, 0,
    1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1,
    1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0,
    1, 1, 1, 1, 0, 0, 0, 0, 1, 1, 1, 1, 0, 0, 0, 0,
    1, 0, 0, 1, 0, 0, 1, 1, 0, 1, 1, 0, 1, 1, 0, 0]

// Subset of each texel for the 11 three-subset patterns shared with BC7.
const Patterns3: [176] u8 = [
    0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 2, 2, 1, 1, 2, 2,
    1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 2, 2, 2, 2,
    1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 2, 2, 2, 2,
    1, 1, 1, 1, 2, 2, 2, 2, 0, 0, 0, 0, 0, 0, 0, 0,
    1, 1, 2, 0, 1, 1, 2, 0, 1, 1, 2, 0, 1, 1, 2, 0,
    0, 1, 1, 2, 0, 1, 1, 2, 0, 1, 1, 2, 0, 1, 1, 2,
    0, 2, 1, 1, 0, 2, 1, 1, 0, 2, 1, 1, 0, 2, 1, 1,
    2, 0, 0, 0, 2, 0, 0, 0, 2, 1, 1, 1, 2, 1, 1, 1,
    2, 0, 1, 2, 2, 0, 1, 2, 2, 0, 1, 2, 2, 0, 1, 2,
    1, 1, 1, 1, 0, 0, 0, 0, 2, 2, 2, 2, 1, 1, 1, 1,
    0, 0, 2, 2, 0, 0, 1, 1, 0, 0, 1, 1, 0, 0, 2, 2]

// Subset of each texel for the 19 two-subset patterns of mode 7.
const Patterns2Mode7: [304] u8 = [
    0, 0, 0, 0, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0,
    1, 1, 0, 0, 1, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 1, 1, 0, 0, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 1, 1, 1, 1,
    0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0,
    0, 0, 0, 1, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
    0, 1, 1, 1, 0, 0, 1, 1, 0, 0, 1, 1, 0, 0, 1, 1,
    1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 0, 0,
    0, 1, 1, 1, 0, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 0, 1, 1, 1, 0,
    1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 0, 0,
    0, 1, 1, 1, 0, 0, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 1, 1, 0,
    1, 1, 0, 0, 1, 1, 0, 0, 1, 1, 0, 0, 1, 0, 0, 0,
    1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 1, 0, 0, 0,
    0, 0, 1, 1, 0, 1, 1, 0, 1, 1, 0, 0, 1, 0, 0, 0,
    1, 1, 1, 1, 0, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0]

// First texel of each subset, whose weight is stored without its top bit.
const Anchors2: [60] u8 = [
    0, 2, 0, 3, 1, 0, 0, 3, 7, 0, 0, 2, 3, 0, 7, 0,
    0, 11, 2, 0, 0, 7, 11, 0, 3, 0, 8, 0, 0, 4, 12, 0,
    1, 0, 8, 0, 0, 1, 0, 2, 0, 4, 8, 0, 1, 0, 0, 2,
    4, 0, 0, 1, 4, 0, 1, 0, 4, 0, 1, 0]

const Anchors3: [33] u8 = [
    0, 8, 10, 8, 0, 12, 4, 0, 12, 8, 0, 4, 3, 0, 2,
    0, 1, 3, 0, 2, 1, 1, 9, 0, 1, 2, 0, 4, 0, 8,
    0, 6, 2]

const Anchors2Mode7: [38] u8 = [
    0, 4, 0, 2, 2, 0, 0, 7, 8, 0, 0, 1, 0, 3, 0, 1,
    2, 0, 0, 1, 0, 8, 2, 0, 0, 1, 0, 7, 12, 0, 2, 0,
    9, 0, 0, 2, 4, 0]

// Subset of every texel of a single-subset block.
const ZeroPattern: [16] u8 = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]

// Weight scale on 0..64 for each weight precision in bits, as ASTC and BC7 interpolate.
const Weights1: [2] u8  = [0, 64]
const Weights2: [4] u8  = [0, 21, 43, 64]
const Weights3: [8] u8  = [0, 9, 18, 27, 37, 46, 55, 64]
const Weights4: [16] u8 = [0, 4, 8, 12, 17, 21, 25, 29, 35, 39, 43, 47, 52, 56, 60, 64]
const Weights5: [32] u8 = [0, 2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 22, 24, 26, 28, 30, 34, 36, 38, 40, 42, 44, 46, 48, 50, 52, 54, 56, 58, 60, 62, 64]

// The weight scales again, two levels to eight 16-bit lanes: each level's weight in four lanes,
// one per channel. Precision `bits` starts at pair `2^(bits - 1) - 1`.
const PaletteWeights: [248] u16 = #run
{
    return paletteWeights()
}

// Returns the [[PaletteWeights]] table.
func paletteWeights()->[248] u16
{
    var result: [248] u16
    var at = 0_u32
    for bits in 1 to 5
    {
        var scale: [*] const u8
        switch bits
        {
        case 1:  scale = Weights1.buffer
        case 2:  scale = Weights2.buffer
        case 3:  scale = Weights3.buffer
        case 4:  scale = Weights4.buffer
        default: scale = Weights5.buffer
        }

        for level in 1_u32 << bits
        {
            for 4
            {
                result[at] = scale[level]
                at         += 1
            }
        }
    }

    return result
}

// Reads `count` bits, at most 64, at `offset` of the 128-bit block held as two little-endian halves.
#[Swag.Inline, Swag.Safety(.Overflow, false)]
private func bitsAt(low, high: u64, offset, count: u32)->u64
{
    let mask = count >= 64 ? Swag.U64.Max : (1_u64 << count) - 1
    if offset >= 64
    {
        return (high >> (offset - 64)) & mask
    }

    if offset + count <= 64
    {
        return (low >> offset) & mask
    }

    return ((low >> offset) | (high << (64 - offset))) & mask
}

// Returns whether `block` names a defined mode and partition pattern.
//
// Every other field of a block decodes to some color, so this is the whole validity check.
func isValidBlock(block: [*] const u8)->bool
{
    let mode = cast(u32, HuffModes[block[0] & 127])
    if mode >= ModeCount
    {
        return false
    }

    if ModeSubsets[mode] < 2
    {
        return true
    }

    let low     = deref cast(*const u64, block)
    let offset  = cast(u32, ModeCodeBits[mode]) + ModeHintBits[mode]
    let pattern = cast(u32, bitsAt(low, 0, offset, mode == 3 ? 4 : 5))
    switch mode
    {
    case 3:  return pattern < 11
    case 7:  return pattern < 19
    default: return pattern < 30
    }
}

// Base-3 digits of each packed trit value and base-5 digits of each packed quint value, three
// bits per digit, the first digit lowest.
const TritDigits: [256] u16 = #run
{
    return packedDigits(3, 5)
}

const QuintDigits: [256] u16 = #run
{
    return packedDigits(5, 3)
}

// Returns the first `count` digits in base `radix` of every byte, three bits per digit.
func packedDigits(radix, count: u32)->[256] u16
{
    var result: [256] u16
    for value in 256
    {
        var digits = cast(u32, value)
        for i in count
        {
            result[value] |= cast(u16, (digits % radix) << (i * 3))
            digits        /= radix
        }
    }

    return result
}

// The fields of one block, with its endpoints unquantized to 8 bits.
struct Unpacked
{
    mode:          u32
    pattern:       u32               // Partition pattern of a multi-subset mode.
    planeSelector: u32               // Component with its own weights in a dual-plane mode, or 4.
    color:         u32               // RGBA8 color of a solid block.
    endpoints:     [24] u8           // Low and high value of each component, component by component, subset by subset.
    codes:         [24] u8           // The same endpoints as coded, before unquantization.
    packedWeights: [2] u64           // One weight per texel at the mode's precision, the first one lowest, two interleaved planes in a dual-plane mode.
    subsetOf:      [..] const u8     // Subset of each texel.
}

// Unpacks a block checked with [[isValidBlock]].
#[Swag.Safety(.Overflow | .BoundCheck, false)]
func unpackPacked(block: [*] const u8)->Unpacked
{
    var result = Unpacked{subsetOf: ZeroPattern}
    let low    = deref cast(*const u64, block)
    let high   = deref cast(*const u64, block + 8)
    let mode   = cast(u32, HuffModes[block[0] & 127])
    var bit    = cast(u32, ModeCodeBits[mode])
    result.mode          = mode
    result.pattern       = 0
    result.planeSelector = 4

    if mode == SolidMode
    {
        result.color = cast(u32, bitsAt(low, high, bit, 32))
        return result
    }

    bit += ModeHintBits[mode]

    // Partition pattern of the multi-subset modes.
    let subsets = cast(u32, ModeSubsets[mode])
    var pattern = 0_u32
    if subsets == 3
    {
        pattern = cast(u32, bitsAt(low, high, bit, 4))
        bit     += 4
    }
    else if subsets == 2
    {
        pattern = cast(u32, bitsAt(low, high, bit, 5))
        bit     += 5
    }

    result.pattern = pattern

    // Dual-plane modes give one component its own weights.
    var planes = 1_u32
    switch mode
    {
    case 6, 11, 13:
        result.planeSelector = cast(u32, bitsAt(low, high, bit, 2))
        planes = 2
        bit    += 2

    case 17:
        result.planeSelector = 3
        planes = 2
    }

    // Endpoints in bounded integer sequence encoding: packed trits or quints first, then the plain
    // bits. The digits of every packed bundle are gathered first, three bits per value.
    let components = cast(u32, ModeComponents[mode])
    let valueCount = components * 2 * subsets
    let plainBits  = cast(u32, ModeEndpointBits[mode])
    let radix      = cast(u32, ModeEndpointRadix[mode])
    var digits     = 0_u64
    if radix
    {
        let bundleSize = radix == 3 ? 5_u32 : 3_u32
        let table      = radix == 3 ? cast([*] const u16, TritDigits.buffer) : cast([*] const u16, QuintDigits.buffer)
        var first      = 0_u32
        while first < valueCount
        {
            var width     = radix == 3 ? 8_u32 : 7_u32
            let remaining = valueCount - first
            if radix == 3
            {
                switch remaining
                {
                case 1: width = 2
                case 2: width = 4
                case 3: width = 5
                case 4: width = 7
                }
            }
            else
            {
                switch remaining
                {
                case 1: width = 3
                case 2: width = 5
                }
            }

            digits |= cast(u64, table[bitsAt(low, high, bit, width)]) << (first * 3)
            bit    += width
            first  += bundleSize
        }
    }

    // The plain bits of every value fit in 64 bits.
    let unquantized = cast([*] const u8, EndpointValues.buffer) + ModeEndpointTable[mode]
    let plain       = bitsAt(low, high, bit, valueCount * plainBits)
    let plainMask   = (1_u64 << plainBits) - 1
    bit += valueCount * plainBits
    for i in valueCount
    {
        let value = ((plain >> (i * plainBits)) & plainMask) | (((digits >> (i * 3)) & 7) << plainBits)
        result.codes[i]     = cast(u8, value)
        result.endpoints[i] = unquantized[value]
    }

    // Subset of each texel, and the anchor texels whose weights drop their top bit.
    var anchors = 1_u32
    if subsets == 3
    {
        let table = Anchors3.buffer + pattern * 3
        result.subsetOf = Patterns3[pattern * 16 until (pattern + 1) * 16]
        anchors         = (1_u32 << table[0]) | (1_u32 << table[1]) | (1_u32 << table[2])
    }
    else if subsets == 2
    {
        let table = (mode == 7 ? cast([*] const u8, Anchors2Mode7.buffer) : cast([*] const u8, Anchors2.buffer)) + pattern * 2
        result.subsetOf = mode == 7 ? Patterns2Mode7[pattern * 16 until (pattern + 1) * 16] : Patterns2[pattern * 16 until (pattern + 1) * 16]
        anchors         = (1_u32 << table[0]) | (1_u32 << table[1])
    }
    else if planes == 2
    {
        // Both weights of the first texel.
        anchors = 3
    }

    // Weights, one per texel and plane, interleaved by plane. Only the weights of mode 18 need
    // more than 64 bits, with its single anchor at the start.
    let weightBits = cast(u32, ModeWeightBits[mode])
    let storedBits = 16 * planes * weightBits - Swag.countOnes(anchors)
    if storedBits > 64
    {
        let first = bitsAt(low, high, bit, 64)
        let below = (1_u64 << (weightBits - 1)) - 1
        result.packedWeights[0] = (first & below) | ((first & ~below) << 1)
        result.packedWeights[1] = bitsAt(low, high, bit + 63, storedBits - 63)
        return result
    }

    // An anchor weight is stored without its top bit, which is zero.
    var weights = bitsAt(low, high, bit, storedBits)
    while anchors
    {
        let top   = Swag.trailingZeros(anchors) * weightBits + weightBits - 1
        let below = (1_u64 << top) - 1
        weights = (weights & below) | ((weights & ~below) << 1)
        anchors &= anchors - 1
    }

    result.packedWeights[0] = weights
    return result
}

// Decodes one block into 16 RGBA8 texels, row by row, each texel a little-endian `u32` with red in the low byte.
//
// The caller has checked the block with [[isValidBlock]].
#[Swag.Safety(.Overflow | .BoundCheck, false)]
func decodeBlock(block: [*] const u8, pixels: *[16] u32)
{
    let texels   = cast([*] u32, pixels)
    let unpacked = unpackPacked(block)
    let mode     = unpacked.mode
    if mode == SolidMode
    {
        for i in 16
        {
            texels[i] = unpacked.color
        }

        return
    }

    let subsets       = cast(u32, ModeSubsets[mode])
    let components    = cast(u32, ModeComponents[mode])
    let weightBits    = cast(u32, ModeWeightBits[mode])
    let planeSelector = unpacked.planeSelector
    let planes        = planeSelector < 4 ? 2_u32 : 1_u32
    let subsetOf      = unpacked.subsetOf

    // The RGBA8 color of the low or high endpoints of one subset. Luminance and alpha endpoints
    // spread the luminance to red, green and blue.
    #[Swag.Inline]
    func endpointColor(values: [*] const u8, components: u32)->u32
    {
        switch components
        {
        case 2:
            return (cast(u32, values[0]) * 0x01_0101) | (cast(u32, values[2]) << 24)

        case 3:
            return cast(u32, values[0]) |
                   (cast(u32, values[2]) << 8) |
                   (cast(u32, values[4]) << 16) |
                   0xFF00_0000

        default:
            return cast(u32, values[0]) |
                   (cast(u32, values[2]) << 8) |
                   (cast(u32, values[4]) << 16) |
                   (cast(u32, values[6]) << 24)
        }
    }

    // Interpolate the palette of every subset at each weight level, four levels to a vector,
    // subset after subset. With `x = l * (64 - w) + h * w` on the 8-bit endpoints, the 16-bit
    // interpolation `((l * 257 * (64 - w) + h * 257 * w + 32) >> 6) >> 8` is
    // `(x + ((x + 32) >> 8)) >> 6`, which stays within 16-bit lanes. No mode has more than 32
    // levels in all its subsets. The two levels of 1-bit weights fill a whole vector: the two
    // levels after them are never read.
    let weights = PaletteWeights.buffer + ((1_u32 << (weightBits - 1)) - 1) * 8
    let quads   = ((1_u32 << weightBits) + 3) / 4
    var palette: [32 * 4] u8
    for s in subsets
    {
        let base   = unpacked.endpoints.buffer + s * components * 2
        let low    = Simd.widenLow(cast #bit(Simd.U8x16, Simd.splat(endpointColor(base, components))))
        let high   = Simd.widenLow(cast #bit(Simd.U8x16, Simd.splat(endpointColor(base + 1, components))))
        let target = palette.buffer + (s << weightBits) * 4
        for quad in quads
        {
            let first  = Simd.load(weights + quad * 16)
            let second = Simd.load(weights + quad * 16 + 8)
            let mixed0 = low * (Simd.splat(64_u16) - first) + high * first
            let mixed1 = low * (Simd.splat(64_u16) - second) + high * second
            let level0 = (mixed0 + ((mixed0 + 32_u16) >> 8)) >> 6
            let level1 = (mixed1 + ((mixed1 + 32_u16) >> 8)) >> 6
            Simd.store(target + quad * 16, Simd.packUnsigned(cast #bit(Simd.S16x8, level0), cast #bit(Simd.S16x8, level1)))
        }
    }

    // Each texel reads its subset's palette at its weight.
    let colors = cast([*] const u32, palette.buffer)
    let packed = unpacked.packedWeights
    let mask   = (1_u64 << weightBits) - 1
    if planes == 1
    {
        if 16 * weightBits <= 64
        {
            for i in 16
            {
                let weight = cast(u32, (packed[0] >> (i * weightBits)) & mask)
                texels[i] = colors[(cast(u32, subsetOf[i]) << weightBits) | weight]
            }

            return
        }

        for i in 16
        {
            let weight = cast(u32, bitsAt(packed[0], packed[1], i * weightBits, weightBits))
            texels[i] = colors[(cast(u32, subsetOf[i]) << weightBits) | weight]
        }

        return
    }

    // A dual-plane mode has a single subset, and its 32 weights fit in 64 bits.
    let bytes = cast([*] u8, texels)
    for i in 16
    {
        let first  = colors[(packed[0] >> (i * 2 * weightBits)) & mask]
        let second = colors[(packed[0] >> ((i * 2 + 1) * weightBits)) & mask]
        texels[i] = first
        bytes[i * 4 + planeSelector] = cast(u8, second >> (planeSelector * 8))
    }
}
