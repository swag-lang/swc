//! Format: MPEG-1 and MPEG-2 video (ISO/IEC 11172-2 and 13818-2) decoder component.
//! Supported: Every variable length code of the macroblock and block layers, the two quantiser scales, and the default weighting matrices.
//! Not supported: The macroblock types of the spatial and SNR scalability extensions.
//! Role: This file owns the constant tables of the syntax and the lookup tables derived from them.
//
#global #[Swag.StrictSafety]
#global namespace Mpeg2
#global internal

using Core

// One variable length code: its bits, right aligned, and how many there are.
struct VlcCode
{
    bits:   u16
    length: u8
}

// A lookup by the next bits of the stream. Each entry holds the value above the code length,
// which is zero where no code begins with those bits.
#[Swag.ConstExpr]
func vlcEntry(value: s32, length: u32)->s16 => cast(s16, value * 32 + cast(s32, length))

private func fillVlc(table: [..] s16, tableBits, code, length: u32, value: s32)
{
    let rest = tableBits - length
    for suffix in 1_u32 << rest
    {
        Swag.assert(table[(code << rest) + suffix] == 0, "two codes share a prefix")
        table[(code << rest) + suffix] = vlcEntry(value, length)
    }
}

const AddressIncrementBits     = 11_u32
const AddressIncrementEscape   = 34_s32     // Adds 33 to the next increment.
const AddressIncrementStuffing = 35_s32     // Carries nothing, clause 2.4.3.6 of ISO/IEC 11172-2.

// Table B.1, for the increments 1 to 33, then the escape and the stuffing.
private const AddressIncrementCodes: [35] VlcCode = [
    {1, 1},
    {3, 3}, {2, 3},
    {3, 4}, {2, 4},
    {3, 5}, {2, 5},
    {7, 7}, {6, 7},
    {11, 8}, {10, 8}, {9, 8}, {8, 8}, {7, 8}, {6, 8},
    {23, 10}, {22, 10}, {21, 10}, {20, 10}, {19, 10}, {18, 10},
    {35, 11}, {34, 11}, {33, 11}, {32, 11}, {31, 11}, {30, 11},
    {29, 11}, {28, 11}, {27, 11}, {26, 11}, {25, 11}, {24, 11},
    {8, 11}, {15, 11}]

const AddressIncrements: [2048] s16 = #run
{
    var result: [2048] s16
    for index in AddressIncrementCodes.count
    {
        let code = AddressIncrementCodes[index]
        fillVlc(result, AddressIncrementBits, code.bits, code.length, cast(s32, index) + 1)
    }

    return result
}

// What a macroblock type states, Tables B.2 to B.4.
const MbIntra    = 1_u32
const MbPattern  = 2_u32
const MbBackward = 4_u32
const MbForward  = 8_u32
const MbQuant    = 16_u32

const MacroblockTypeBits = 6_u32

private struct MacroblockTypeCode
{
    flags:  u32
    bits:   u8
    length: u8
}

private const IntraTypeCodes: [2] MacroblockTypeCode = [
    {MbIntra,           1, 1},
    {MbIntra | MbQuant, 1, 2}]

private const PredictedTypeCodes: [7] MacroblockTypeCode = [
    {MbForward | MbPattern,           1, 1},
    {MbPattern,                       1, 2},
    {MbForward,                       1, 3},
    {MbIntra,                         3, 5},
    {MbForward | MbPattern | MbQuant, 2, 5},
    {MbPattern | MbQuant,             1, 5},
    {MbIntra | MbQuant,               1, 6}]

private const BidirectionalTypeCodes: [11] MacroblockTypeCode = [
    {MbForward | MbBackward,                       2, 2},
    {MbForward | MbBackward | MbPattern,           3, 2},
    {MbBackward,                                   2, 3},
    {MbBackward | MbPattern,                       3, 3},
    {MbForward,                                    2, 4},
    {MbForward | MbPattern,                        3, 4},
    {MbIntra,                                      3, 5},
    {MbForward | MbBackward | MbPattern | MbQuant, 2, 5},
    {MbForward | MbPattern | MbQuant,              3, 6},
    {MbBackward | MbPattern | MbQuant,             2, 6},
    {MbIntra | MbQuant,                            1, 6}]

private func buildTypes(codes: [..] const MacroblockTypeCode)->[64] s16
{
    var result: #returntype
    for code in codes
    {
        fillVlc(result, MacroblockTypeBits, code.bits, code.length, cast(s32, code.flags))
    }

    return result
}

private const IntraTypes:         [64] s16 = #run buildTypes(IntraTypeCodes)
private const PredictedTypes:     [64] s16 = #run buildTypes(PredictedTypeCodes)
private const BidirectionalTypes: [64] s16 = #run buildTypes(BidirectionalTypeCodes)

#[Swag.Inline]
func macroblockTypes(kind: u32)->[*] const s16
{
    switch kind
    {
    case PictureIntra:     return IntraTypes.buffer
    case PicturePredicted: return PredictedTypes.buffer
    default: return BidirectionalTypes.buffer
    }
}

const BlockPatternBits = 9_u32

// Table B.9, by coded block pattern.
private const BlockPatternCodes: [64] VlcCode = [
    {1, 9}, {11, 5}, {9, 5}, {13, 6}, {13, 4}, {23, 7}, {19, 7}, {31, 8},
    {12, 4}, {22, 7}, {18, 7}, {30, 8}, {19, 5}, {27, 8}, {23, 8}, {19, 8},
    {11, 4}, {21, 7}, {17, 7}, {29, 8}, {17, 5}, {25, 8}, {21, 8}, {17, 8},
    {15, 6}, {15, 8}, {13, 8}, {3, 9}, {15, 5}, {11, 8}, {7, 8}, {7, 9},
    {10, 4}, {20, 7}, {16, 7}, {28, 8}, {14, 6}, {14, 8}, {12, 8}, {2, 9},
    {16, 5}, {24, 8}, {20, 8}, {16, 8}, {14, 5}, {10, 8}, {6, 8}, {6, 9},
    {18, 5}, {26, 8}, {22, 8}, {18, 8}, {13, 5}, {9, 8}, {5, 8}, {5, 9},
    {12, 5}, {8, 8}, {4, 8}, {4, 9}, {7, 3}, {10, 5}, {8, 5}, {12, 6}]

const BlockPatterns: [512] s16 = #run
{
    var result: [512] s16
    for index in BlockPatternCodes.count
    {
        let code = BlockPatternCodes[index]
        fillVlc(result, BlockPatternBits, code.bits, code.length, cast(s32, index))
    }

    return result
}

const MotionCodeBits = 11_u32

// Table B.10, by magnitude; a sign bit follows every code but the first.
private const MotionCodes: [17] VlcCode = [
    {1, 1}, {1, 2}, {1, 3}, {1, 4}, {3, 6}, {5, 7}, {4, 7}, {3, 7}, {11, 9},
    {10, 9}, {9, 9}, {17, 10}, {16, 10}, {15, 10}, {14, 10}, {13, 10}, {12, 10}]

// The signed codes, whose length includes the sign.
const MotionDeltas: [2048] s16 = #run
{
    var result: [2048] s16
    fillVlc(result, MotionCodeBits, 1, 1, 0)
    for index in 1_u64 until MotionCodes.count
    {
        let bits   = cast(u32, MotionCodes[index].bits) << 1
        let length = cast(u32, MotionCodes[index].length) + 1
        fillVlc(result, MotionCodeBits, bits, length, cast(s32, index))
        fillVlc(result, MotionCodeBits, bits | 1, length, -cast(s32, index))
    }

    return result
}

const DcSizeBits = 10_u32

// Tables B.12 and B.13, by the number of bits the difference takes.
private const LumaDcSizeCodes: [12] VlcCode = [
    {4, 3}, {0, 2}, {1, 2}, {5, 3}, {6, 3}, {14, 4}, {30, 5}, {62, 6}, {126, 7}, {254, 8}, {510, 9}, {511, 9}]
private const ChromaDcSizeCodes: [12] VlcCode = [
    {0, 2}, {1, 2}, {2, 2}, {6, 3}, {14, 4}, {30, 5}, {62, 6}, {126, 7}, {254, 8}, {510, 9}, {1022, 10}, {1023, 10}]

private func buildDcSizes(codes: [..] const VlcCode)->[1024] s16
{
    var result: #returntype
    for index in codes.count
    {
        fillVlc(result, DcSizeBits, codes[index].bits, codes[index].length, cast(s32, index))
    }

    return result
}

const LumaDcSizes:   [1024] s16 = #run buildDcSizes(LumaDcSizeCodes)
const ChromaDcSizes: [1024] s16 = #run buildDcSizes(ChromaDcSizeCodes)

// The run of zeros and the level each code of Tables B.14 and B.15 names, in the order both code
// lists below follow: every level of a run before the next run.
private const MaxLevelOfRun: [32] u8 = [
    40, 18, 5, 4, 3, 3, 3, 2, 2, 2, 2, 2, 2, 2, 2, 2,
    2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1]

// Table B.14. Its first code is the one a block uses past its first coefficient.
private const CoefficientCodesZero: [111] VlcCode = [
    {3, 2}, {4, 4}, {5, 5}, {6, 7}, {38, 8}, {33, 8}, {10, 10}, {29, 12}, {24, 12}, {19, 12},
    {16, 12}, {26, 13}, {25, 13}, {24, 13}, {23, 13}, {31, 14}, {30, 14}, {29, 14}, {28, 14}, {27, 14},
    {26, 14}, {25, 14}, {24, 14}, {23, 14}, {22, 14}, {21, 14}, {20, 14}, {19, 14}, {18, 14}, {17, 14},
    {16, 14}, {24, 15}, {23, 15}, {22, 15}, {21, 15}, {20, 15}, {19, 15}, {18, 15}, {17, 15}, {16, 15},
    {3, 3}, {6, 6}, {37, 8}, {12, 10}, {27, 12}, {22, 13}, {21, 13}, {31, 15}, {30, 15}, {29, 15},
    {28, 15}, {27, 15}, {26, 15}, {25, 15}, {19, 16}, {18, 16}, {17, 16}, {16, 16},
    {5, 4}, {4, 7}, {11, 10}, {20, 12}, {20, 13},
    {7, 5}, {36, 8}, {28, 12}, {19, 13},
    {6, 5}, {15, 10}, {18, 12},
    {7, 6}, {9, 10}, {18, 13},
    {5, 6}, {30, 12}, {20, 16},
    {4, 6}, {21, 12},
    {7, 7}, {17, 12},
    {5, 7}, {17, 13},
    {39, 8}, {16, 13},
    {35, 8}, {26, 16},
    {34, 8}, {25, 16},
    {32, 8}, {24, 16},
    {14, 10}, {23, 16},
    {13, 10}, {22, 16},
    {8, 10}, {21, 16},
    {31, 12}, {26, 12}, {25, 12}, {23, 12}, {22, 12},
    {31, 13}, {30, 13}, {29, 13}, {28, 13}, {27, 13},
    {31, 16}, {30, 16}, {29, 16}, {28, 16}, {27, 16}]

// Table B.15, which an intra block uses when the picture sets `intra_vlc_format`.
private const CoefficientCodesOne: [111] VlcCode = [
    {2, 2}, {6, 3}, {7, 4}, {28, 5}, {29, 5}, {5, 6}, {4, 6}, {123, 7}, {124, 7}, {35, 8},
    {34, 8}, {250, 8}, {251, 8}, {254, 8}, {255, 8}, {31, 14}, {30, 14}, {29, 14}, {28, 14}, {27, 14},
    {26, 14}, {25, 14}, {24, 14}, {23, 14}, {22, 14}, {21, 14}, {20, 14}, {19, 14}, {18, 14}, {17, 14},
    {16, 14}, {24, 15}, {23, 15}, {22, 15}, {21, 15}, {20, 15}, {19, 15}, {18, 15}, {17, 15}, {16, 15},
    {2, 3}, {6, 5}, {121, 7}, {39, 8}, {32, 8}, {22, 13}, {21, 13}, {31, 15}, {30, 15}, {29, 15},
    {28, 15}, {27, 15}, {26, 15}, {25, 15}, {19, 16}, {18, 16}, {17, 16}, {16, 16},
    {5, 5}, {7, 7}, {252, 8}, {12, 10}, {20, 13},
    {7, 5}, {38, 8}, {28, 12}, {19, 13},
    {6, 6}, {253, 8}, {18, 12},
    {7, 6}, {4, 9}, {18, 13},
    {6, 7}, {30, 12}, {20, 16},
    {4, 7}, {21, 12},
    {5, 7}, {17, 12},
    {120, 7}, {17, 13},
    {122, 7}, {16, 13},
    {33, 8}, {26, 16},
    {37, 8}, {25, 16},
    {36, 8}, {24, 16},
    {5, 9}, {23, 16},
    {7, 9}, {22, 16},
    {13, 10}, {21, 16},
    {31, 12}, {26, 12}, {25, 12}, {23, 12}, {22, 12},
    {31, 13}, {30, 13}, {29, 13}, {28, 13}, {27, 13},
    {31, 16}, {30, 16}, {29, 16}, {28, 16}, {27, 16}]

private const EndOfBlockZero: VlcCode = {2, 2}
private const EndOfBlockOne:  VlcCode = {6, 4}
private const EscapeCode:     VlcCode = {1, 6}

// Every code that needs more than ten bits begins with seven zeros. The first part of a table is
// indexed by the sixteen bits of those codes, the rest by the first ten bits of the others.
const LongCoefficientCodes = 512_u32

// One entry: the code length in the low five bits, the run in the six above, and the level from
// bit sixteen. A level of zero is no code, or one of the two below.
const CoefficientEnd    = 1_u32 << 11
const CoefficientEscape = 1_u32 << 12

struct CoefficientTable
{
    entries: [LongCoefficientCodes + 1024] u32
}

// Where a table keeps the code that begins the sixteen bits `window`.
#[Swag.Inline, Swag.ConstExpr]
func coefficientIndex(window: u32)->u32
{
    return window < LongCoefficientCodes ? window : LongCoefficientCodes + (window >> 6)
}

private func fillCoefficient(table: *CoefficientTable, code: VlcCode, fields: u32)
{
    let length = cast(u32, code.length)
    let first  = cast(u32, code.bits) << (16 - length)
    for suffix in 1_u32 << (16 - length)
    {
        let at    = coefficientIndex(first + suffix)
        let entry = fields | length
        Swag.assert(table.entries[at] == 0 or table.entries[at] == entry, "two codes share a prefix")
        table.entries[at] = entry
    }
}

private func buildCoefficients(codes: [..] const VlcCode, endOfBlock: VlcCode)->CoefficientTable
{
    var result: #returntype
    var index = 0_u64
    for run in 32_u32
    {
        for level in cast(u32, MaxLevelOfRun[run])
        {
            fillCoefficient(ref result, codes[index], ((level + 1) << 16) | (run << 5))
            index += 1
        }
    }

    fillCoefficient(ref result, endOfBlock, CoefficientEnd)
    fillCoefficient(ref result, EscapeCode, CoefficientEscape)
    return result
}

var CoefficientsZero = #run buildCoefficients(CoefficientCodesZero, EndOfBlockZero)
var CoefficientsOne  = #run buildCoefficients(CoefficientCodesOne, EndOfBlockOne)

// The quantiser scale of Table 7-6 when `q_scale_type` is set; otherwise it is twice the code.
const NonLinearQuantiserScale: [32] u8 = [
    0, 1, 2, 3, 4, 5, 6, 7, 8, 10, 12, 14, 16, 18, 20, 22,
    24, 28, 32, 36, 40, 44, 48, 52, 56, 64, 72, 80, 88, 96, 104, 112]

// The default intra matrix of clause 6.3.11, in raster order. The default of every other block
// is sixteen throughout.
const DefaultIntraMatrix: [64] u8 = [
    8, 16, 19, 22, 26, 27, 29, 34,
    16, 16, 22, 24, 27, 29, 34, 37,
    19, 22, 26, 27, 29, 34, 34, 38,
    22, 22, 26, 27, 29, 34, 37, 40,
    22, 26, 27, 29, 32, 35, 40, 48,
    26, 27, 29, 32, 35, 40, 48, 58,
    26, 27, 29, 34, 38, 46, 56, 69,
    27, 29, 35, 38, 46, 56, 69, 83]
const DefaultInterWeight = 16_u8

// Table 6-4, by `frame_rate_code`.
const FrameRates: [9] struct {numerator, denominator: u32} = [
    {0, 1}, {24_000, 1001}, {24, 1}, {25, 1}, {30_000, 1001}, {30, 1}, {50, 1}, {60_000, 1001}, {60, 1}]

// The height of a sample over its width, in ten thousandths, by `pel_aspect_ratio`, clause
// 2.4.3.2 of ISO/IEC 11172-2.
const PelAspectRatios: [15] u32 = [
    0, 10_000, 6735, 7031, 7615, 8055, 8437, 8935, 9157, 9815, 10_255, 10_695, 10_950, 11_575, 12_015]
