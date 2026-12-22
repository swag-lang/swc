//! Format: H.265/HEVC decoder component.
//! Supported: Progressive YCbCr and monochrome pictures up to twelve bits, I/P/B slices, tiles, wavefronts, dependent slice segments, PCM and lossless units, both in-loop filters, and the range extension tools.
//! Not supported: GBR video, luma and chroma of different depths, separate colour planes, field pictures, extended precision, and the multilayer, 3D, and screen content extensions.
//! Role: This file owns normative context initialization, scaling, and prediction tables.
//
#global namespace Hevc
#global internal

// Normative tables of Rec. ITU-T H.265, transcribed from the standard.
//
// Everything here is fixed by the format: a changed value changes what the decoder decodes, so
// each table names the clause it comes from and nothing here is tuned.

// The number of context variables one slice keeps.
const ContextCount = 173_u32

// The offset of each syntax element's context group in the flat context array.
const CtxSaoMergeFlag              = 0_u32
const CtxSaoTypeIdx                = 1_u32
const CtxSplitCuFlag               = 2_u32
const CtxCuTransquantBypassFlag    = 5_u32
const CtxCuSkipFlag                = 6_u32
const CtxPredModeFlag              = 9_u32
const CtxPartMode                  = 10_u32
const CtxPrevIntraLumaPredFlag     = 14_u32
const CtxIntraChromaPredMode       = 15_u32
const CtxRqtRootCbf                = 16_u32
const CtxMergeFlag                 = 17_u32
const CtxMergeIdx                  = 18_u32
const CtxInterPredIdc              = 19_u32
const CtxRefIdx                    = 24_u32
const CtxMvpFlag                   = 26_u32
const CtxSplitTransformFlag        = 27_u32
const CtxCbfLuma                   = 30_u32
const CtxCbfChroma                 = 32_u32
const CtxCbfChroma422              = 36_u32
const CtxAbsMvdGreater0Flag        = 37_u32
const CtxAbsMvdGreater1Flag        = 38_u32
const CtxCuQpDeltaAbs              = 39_u32
const CtxTransformSkipFlagLuma     = 41_u32
const CtxTransformSkipFlagChroma   = 42_u32
const CtxLastSigCoeffXPrefix       = 43_u32
const CtxLastSigCoeffYPrefix       = 61_u32
const CtxCodedSubBlockFlag         = 79_u32
const CtxSigCoeffFlag              = 83_u32
const CtxSigCoeffFlagTransformSkip = 125_u32
const CtxCoeffAbsLevelGreater1Flag = 127_u32
const CtxCoeffAbsLevelGreater2Flag = 151_u32
const CtxExplicitRdpcmFlag         = 157_u32
const CtxExplicitRdpcmDirFlag      = 159_u32
const CtxLog2ResScaleAbs           = 161_u32
const CtxResScaleSignFlag          = 169_u32
const CtxCuChromaQpOffsetFlag      = 171_u32
const CtxCuChromaQpOffsetIdx       = 172_u32

// A group whose syntax element cannot occur in a slice of that initialization type.
const NoInit = 0xFFFF_u16

// One syntax element's context group: where it lives in the flat context array, and where its
// initialization values start for each of the three initialization types.
struct ContextGroup
{
    offset: u16
    count:  u16
    init:   [3] u16
}

// Table 9-4: the association of context indices and syntax elements per initialization type.
const ContextGroups: [34] ContextGroup = [ContextGroup{0, 1, [0, 1, 2]}, ContextGroup{1, 1, [3, 4, 5]}, ContextGroup{2, 3, [6, 9, 12]}, ContextGroup{5, 1, [15, 16, 17]}, ContextGroup{6, 3, [NoInit, 18, 21]}, ContextGroup{9, 1, [NoInit, 24, 25]}, ContextGroup{10, 4, [26, 27, 31]}, ContextGroup{14, 1, [35, 36, 37]}, ContextGroup{15, 1, [38, 39, 40]}, ContextGroup{16, 1, [NoInit, 41, 42]}, ContextGroup{17, 1, [NoInit, 43, 44]}, ContextGroup{18, 1, [NoInit, 45, 46]}, ContextGroup{19, 5, [NoInit, 47, 52]}, ContextGroup{24, 2, [NoInit, 57, 59]}, ContextGroup{26, 1, [NoInit, 61, 62]}, ContextGroup{27, 3, [63, 66, 69]}, ContextGroup{30, 2, [72, 74, 76]}, ContextGroup{32, 4, [78, 82, 86]}, ContextGroup{36, 1, [90, 91, 92]}, ContextGroup{37, 1, [NoInit, 93, 95]}, ContextGroup{38, 1, [NoInit, 94, 96]}, ContextGroup{39, 2, [97, 99, 101]}, ContextGroup{41, 1, [103, 104, 105]}, ContextGroup{42, 1, [106, 107, 108]}, ContextGroup{43, 18, [109, 127, 145]}, ContextGroup{61, 18, [163, 181, 199]}, ContextGroup{79, 4, [217, 221, 225]}, ContextGroup{83, 42, [229, 271, 313]}, ContextGroup{125, 2, [355, 357, 359]}, ContextGroup{127, 24, [361, 385, 409]}, ContextGroup{151, 6, [433, 439, 445]},
                                          ContextGroup{157, 2, [NoInit, 451, 451]}, ContextGroup{159, 2, [NoInit, 451, 451]}, ContextGroup{161, 12, [453, 453, 453]}]

// Tables 9-5 to 9-31: the 8-bit initialization value of every context variable, concatenated in
// table order. `ContextGroups` indexes into this.
const ContextInitValues: [465] u8 = [
    153, 153, 153, 200, 185, 160, 139, 141, 157, 107, 139, 126, 107, 139, 126, 154,
    154, 154, 197, 185, 201, 197, 185, 201, 149, 134, 184, 154, 139, 154, 154, 154,
    139, 154, 154, 184, 154, 183, 63, 152, 152, 79, 79, 110, 154, 122, 137, 95,
    79, 63, 31, 31, 95, 79, 63, 31, 31, 153, 153, 153, 153, 168, 168, 153,
    138, 138, 124, 138, 94, 224, 167, 122, 111, 141, 153, 111, 153, 111, 94, 138,
    182, 154, 149, 107, 167, 154, 149, 92, 167, 154, 154, 154, 154, 140, 198, 169,
    198, 154, 154, 154, 154, 154, 154, 139, 139, 139, 139, 139, 139, 110, 110, 124,
    125, 140, 153, 125, 127, 140, 109, 111, 143, 127, 111, 79, 108, 123, 63, 125,
    110, 94, 110, 95, 79, 125, 111, 110, 78, 110, 111, 111, 95, 94, 108, 123,
    108, 125, 110, 124, 110, 95, 94, 125, 111, 111, 79, 125, 126, 111, 111, 79,
    108, 123, 93, 110, 110, 124, 125, 140, 153, 125, 127, 140, 109, 111, 143, 127,
    111, 79, 108, 123, 63, 125, 110, 94, 110, 95, 79, 125, 111, 110, 78, 110,
    111, 111, 95, 94, 108, 123, 108, 125, 110, 124, 110, 95, 94, 125, 111, 111,
    79, 125, 126, 111, 111, 79, 108, 123, 93, 91, 171, 134, 141, 121, 140, 61,
    154, 121, 140, 61, 154, 111, 111, 125, 110, 110, 94, 124, 108, 124, 107, 125,
    141, 179, 153, 125, 107, 125, 141, 179, 153, 125, 107, 125, 141, 179, 153, 125,
    140, 139, 182, 182, 152, 136, 152, 136, 153, 136, 139, 111, 136, 139, 111, 155,
    154, 139, 153, 139, 123, 123, 63, 153, 166, 183, 140, 136, 153, 154, 166, 183,
    140, 136, 153, 154, 166, 183, 140, 136, 153, 154, 170, 153, 123, 123, 107, 121,
    107, 121, 167, 151, 183, 140, 151, 183, 140, 170, 154, 139, 153, 139, 123, 123,
    63, 124, 166, 183, 140, 136, 153, 154, 166, 183, 140, 136, 153, 154, 166, 183,
    140, 136, 153, 154, 170, 153, 138, 138, 122, 121, 122, 121, 167, 151, 183, 140,
    151, 183, 140, 141, 111, 140, 140, 140, 140, 140, 92, 137, 138, 140, 152, 138,
    139, 153, 74, 149, 92, 139, 107, 122, 152, 140, 179, 166, 182, 140, 227, 122,
    197, 154, 196, 196, 167, 154, 152, 167, 182, 182, 134, 149, 136, 153, 121, 136,
    137, 169, 194, 166, 167, 154, 167, 137, 182, 154, 196, 167, 167, 154, 152, 167,
    182, 182, 134, 149, 136, 153, 121, 136, 122, 169, 208, 166, 167, 154, 152, 167,
    182, 138, 153, 136, 167, 152, 152, 107, 167, 91, 122, 107, 167, 107, 167, 91,
    107, 107, 167, 139, 139, 154, 154, 154, 154, 154, 154, 154, 154, 154, 154, 154,
    154]

// Table 8-5: the angle of each directional intra prediction mode, in thirty-seconds of a sample
// per row. Modes 0 and 1 are planar and DC, which have no angle.
const IntraPredAngle: [35] s8 = [
    0, 0, 32, 26, 21, 17, 13, 9, 5, 2, 0, -2, -5, -9, -13, -17, -21, -26,
    -32, -26, -21, -17, -13, -9, -5, -2, 0, 2, 5, 9, 13, 17, 21, 26, 32]

// Table 8-6: the inverse angle that projects the reference row onto the reference column, for
// modes 11 to 25. Indexed by predModeIntra, and zero where the mode has no inverse.
const IntraInvAngle: [35] s16 = [
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, -4096,
    -1638, -910, -630, -482, -390, -315, -256, -315, -390, -482, -630, -910,
    -1638, -4096, 0, 0, 0, 0, 0, 0, 0, 0, 0]

// Table 8-10: the chroma quantization parameter as a function of qPi, for 4:2:0, over the range
// 30 to 43. Below that the chroma parameter follows the luma one, and above it trails it by six.
const ChromaQpMapping: [14] u8 = [29, 30, 31, 32, 33, 33, 34, 34, 35, 35, 36, 36, 37, 37]

// Table 8-12: the deblocking thresholds derived from the filter strength Q.
const DeblockBeta: [52] u8 = [
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 6, 7,
    8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 20, 22, 24, 26, 28, 30, 32,
    34, 36, 38, 40, 42, 44, 46, 48, 50, 52, 54, 56, 58, 60, 62, 64]

const DeblockTc: [54] u8 = [
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    1, 1, 1, 1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4,
    4, 4, 5, 5, 6, 6, 7, 8, 9, 10, 11, 13, 14, 16, 18, 20, 22, 24]

// Equations 8-319 and 8-321: the 32-point inverse transform of clause 8.6.4.2, indexed as
// [basis][sample]. A transform of size nTbS uses every (32 / nTbS)-th basis row.
const TransMatrix32: [32, 32] s16 = [
    64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64,
    90, 90, 88, 85, 82, 78, 73, 67, 61, 54, 46, 38, 31, 22, 13, 4, -4, -13, -22, -31, -38, -46, -54, -61, -67, -73, -78, -82, -85, -88, -90, -90,
    90, 87, 80, 70, 57, 43, 25, 9, -9, -25, -43, -57, -70, -80, -87, -90, -90, -87, -80, -70, -57, -43, -25, -9, 9, 25, 43, 57, 70, 80, 87, 90,
    90, 82, 67, 46, 22, -4, -31, -54, -73, -85, -90, -88, -78, -61, -38, -13, 13, 38, 61, 78, 88, 90, 85, 73, 54, 31, 4, -22, -46, -67, -82, -90,
    89, 75, 50, 18, -18, -50, -75, -89, -89, -75, -50, -18, 18, 50, 75, 89, 89, 75, 50, 18, -18, -50, -75, -89, -89, -75, -50, -18, 18, 50, 75, 89,
    88, 67, 31, -13, -54, -82, -90, -78, -46, -4, 38, 73, 90, 85, 61, 22, -22, -61, -85, -90, -73, -38, 4, 46, 78, 90, 82, 54, 13, -31, -67, -88,
    87, 57, 9, -43, -80, -90, -70, -25, 25, 70, 90, 80, 43, -9, -57, -87, -87, -57, -9, 43, 80, 90, 70, 25, -25, -70, -90, -80, -43, 9, 57, 87,
    85, 46, -13, -67, -90, -73, -22, 38, 82, 88, 54, -4, -61, -90, -78, -31, 31, 78, 90, 61, 4, -54, -88, -82, -38, 22, 73, 90, 67, 13, -46, -85,
    83, 36, -36, -83, -83, -36, 36, 83, 83, 36, -36, -83, -83, -36, 36, 83, 83, 36, -36, -83, -83, -36, 36, 83, 83, 36, -36, -83, -83, -36, 36, 83,
    82, 22, -54, -90, -61, 13, 78, 85, 31, -46, -90, -67, 4, 73, 88, 38, -38, -88, -73, -4, 67, 90, 46, -31, -85, -78, -13, 61, 90, 54, -22, -82,
    80, 9, -70, -87, -25, 57, 90, 43, -43, -90, -57, 25, 87, 70, -9, -80, -80, -9, 70, 87, 25, -57, -90, -43, 43, 90, 57, -25, -87, -70, 9, 80,
    78, -4, -82, -73, 13, 85, 67, -22, -88, -61, 31, 90, 54, -38, -90, -46, 46, 90, 38, -54, -90, -31, 61, 88, 22, -67, -85, -13, 73, 82, 4, -78,
    75, -18, -89, -50, 50, 89, 18, -75, -75, 18, 89, 50, -50, -89, -18, 75, 75, -18, -89, -50, 50, 89, 18, -75, -75, 18, 89, 50, -50, -89, -18, 75,
    73, -31, -90, -22, 78, 67, -38, -90, -13, 82, 61, -46, -88, -4, 85, 54, -54, -85, 4, 88, 46, -61, -82, 13, 90, 38, -67, -78, 22, 90, 31, -73,
    70, -43, -87, 9, 90, 25, -80, -57, 57, 80, -25, -90, -9, 87, 43, -70, -70, 43, 87, -9, -90, -25, 80, 57, -57, -80, 25, 90, 9, -87, -43, 70,
    67, -54, -78, 38, 85, -22, -90, 4, 90, 13, -88, -31, 82, 46, -73, -61, 61, 73, -46, -82, 31, 88, -13, -90, -4, 90, 22, -85, -38, 78, 54, -67,
    64, -64, -64, 64, 64, -64, -64, 64, 64, -64, -64, 64, 64, -64, -64, 64, 64, -64, -64, 64, 64, -64, -64, 64, 64, -64, -64, 64, 64, -64, -64, 64,
    61, -73, -46, 82, 31, -88, -13, 90, -4, -90, 22, 85, -38, -78, 54, 67, -67, -54, 78, 38, -85, -22, 90, 4, -90, 13, 88, -31, -82, 46, 73, -61,
    57, -80, -25, 90, -9, -87, 43, 70, -70, -43, 87, 9, -90, 25, 80, -57, -57, 80, 25, -90, 9, 87, -43, -70, 70, 43, -87, -9, 90, -25, -80, 57,
    54, -85, -4, 88, -46, -61, 82, 13, -90, 38, 67, -78, -22, 90, -31, -73, 73, 31, -90, 22, 78, -67, -38, 90, -13, -82, 61, 46, -88, 4, 85, -54,
    50, -89, 18, 75, -75, -18, 89, -50, -50, 89, -18, -75, 75, 18, -89, 50, 50, -89, 18, 75, -75, -18, 89, -50, -50, 89, -18, -75, 75, 18, -89, 50,
    46, -90, 38, 54, -90, 31, 61, -88, 22, 67, -85, 13, 73, -82, 4, 78, -78, -4, 82, -73, -13, 85, -67, -22, 88, -61, -31, 90, -54, -38, 90, -46,
    43, -90, 57, 25, -87, 70, 9, -80, 80, -9, -70, 87, -25, -57, 90, -43, -43, 90, -57, -25, 87, -70, -9, 80, -80, 9, 70, -87, 25, 57, -90, 43,
    38, -88, 73, -4, -67, 90, -46, -31, 85, -78, 13, 61, -90, 54, 22, -82, 82, -22, -54, 90, -61, -13, 78, -85, 31, 46, -90, 67, 4, -73, 88, -38,
    36, -83, 83, -36, -36, 83, -83, 36, 36, -83, 83, -36, -36, 83, -83, 36, 36, -83, 83, -36, -36, 83, -83, 36, 36, -83, 83, -36, -36, 83, -83, 36,
    31, -78, 90, -61, 4, 54, -88, 82, -38, -22, 73, -90, 67, -13, -46, 85, -85, 46, 13, -67, 90, -73, 22, 38, -82, 88, -54, -4, 61, -90, 78, -31,
    25, -70, 90, -80, 43, 9, -57, 87, -87, 57, -9, -43, 80, -90, 70, -25, -25, 70, -90, 80, -43, -9, 57, -87, 87, -57, 9, 43, -80, 90, -70, 25,
    22, -61, 85, -90, 73, -38, -4, 46, -78, 90, -82, 54, -13, -31, 67, -88, 88, -67, 31, 13, -54, 82, -90, 78, -46, 4, 38, -73, 90, -85, 61, -22,
    18, -50, 75, -89, 89, -75, 50, -18, -18, 50, -75, 89, -89, 75, -50, 18, 18, -50, 75, -89, 89, -75, 50, -18, -18, 50, -75, 89, -89, 75, -50, 18,
    13, -38, 61, -78, 88, -90, 85, -73, 54, -31, 4, 22, -46, 67, -82, 90, -90, 82, -67, 46, -22, -4, 31, -54, 73, -85, 90, -88, 78, -61, 38, -13,
    9, -25, 43, -57, 70, -80, 87, -90, 90, -87, 80, -70, 57, -43, 25, -9, -9, 25, -43, 57, -70, 80, -87, 90, -90, 87, -80, 70, -57, 43, -25, 9,
    4, -13, 22, -31, 38, -46, 54, -61, 67, -73, 78, -82, 85, -88, 90, -90, 90, -90, 88, -85, 82, -78, 73, -67, 61, -54, 46, -38, 31, -22, 13, -4]

// Tables 7-5 and 7-6: the default quantization matrices, in up-right diagonal scan order. The
// 4x4 matrix is flat, and the larger ones differ between intra and inter prediction.
const DefaultScalingList4x4: [16] u8 = [
    16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16]

const DefaultScalingListIntra: [64] u8 = [
    16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 17, 16, 17, 16, 17, 18,
    17, 18, 18, 17, 18, 21, 19, 20, 21, 20, 19, 21, 24, 22, 22, 24,
    24, 22, 22, 24, 25, 25, 27, 30, 27, 25, 25, 29, 31, 35, 35, 31,
    29, 36, 41, 44, 41, 36, 47, 54, 54, 47, 65, 70, 65, 88, 88, 115]

const DefaultScalingListInter: [64] u8 = [
    16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 17, 17, 17, 17, 17, 18,
    18, 18, 18, 18, 18, 20, 20, 20, 20, 20, 20, 20, 24, 24, 24, 24,
    24, 24, 24, 24, 25, 25, 25, 25, 25, 25, 25, 28, 28, 28, 28, 28,
    28, 33, 33, 33, 33, 33, 41, 41, 41, 41, 54, 54, 54, 71, 71, 91]
