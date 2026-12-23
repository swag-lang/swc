#global namespace H264
#global internal

//! Format: H.264/AVC decoder component.
//! Supported: Progressive and interlaced 8-, 9- and 10-bit monochrome, 4:2:0, 4:2:2, and 4:4:4 Baseline, Main, High, High 10, High 4:2:2, and High 4:4:4 Predictive streams with CAVLC/CABAC, I/P/B slices, weighted prediction, cropping, reordering, and deblocking.
//! Not supported: Interlaced separate colour planes, interlaced slice groups, bit depths above 10, planes of different depths, SP and SI slices, the added layers and views of scalable and multiview streams, and lossless separate colour planes.
//! Role: This file owns sequence and picture parameter-set parsing and capability checks.
//

using Core, Core.Errors

// 4x4 zig-zag scan: scan position to raster position.
const Zigzag4: [16] u8 = [0, 1, 4, 8, 5, 2, 3, 6, 9, 12, 13, 10, 7, 11, 14, 15]

// 8x8 zig-zag scan: scan position to raster position.
const Zigzag8: [64] u8 = [
    0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5,
    12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6, 7, 14, 21,
    28, 35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37,
    44, 51, 58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47,
    55, 62, 63]

// 4x4 field scan, used by field macroblocks: scan position to raster position.
const FieldScan4: [16] u8 = [0, 4, 1, 8, 12, 5, 9, 13, 2, 6, 10, 14, 3, 7, 11, 15]

// Where each coefficient a residual block codes lands in its block, by the shape of the block.
//
// The entropy decoders store every level at its raster position, already dequantized, so the
// inverse transform reads the block as it is. A DC block keeps its own order, since it goes
// through a transform of its own before it is scaled. An AC block codes the zigzag scan from
// its second position, the first being the DC that reconstruction adds. A 4x4 or 8x8 block is
// stored transposed, column after column, as FFmpeg stores it: the packed transforms then find
// the columns their row pass needs already in their vectors, and transpose once instead of
// twice. The orders of the field scans follow the frame ones, [[ResidualFieldOrders]] further.
const ResidualOrderDc         = 0_u64
const ResidualOrder4x4        = 16_u64
const ResidualOrderAc         = 32_u64
const ResidualOrder8x8        = 48_u64
const ResidualFieldOrders     = 112_u64
const ResidualOrder: [224] u8 = [
    0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
    0, 4, 1, 2, 5, 8, 12, 9, 6, 3, 7, 10, 13, 14, 11, 15,
    4, 1, 2, 5, 8, 12, 9, 6, 3, 7, 10, 13, 14, 11, 15, 0,
    0, 8, 1, 2, 9, 16, 24, 17, 10, 3, 4, 11, 18, 25, 32, 40,
    33, 26, 19, 12, 5, 6, 13, 20, 27, 34, 41, 48, 56, 49, 42,
    35, 28, 21, 14, 7, 15, 22, 29, 36, 43, 50, 57, 58, 51, 44,
    37, 30, 23, 31, 38, 45, 52, 59, 60, 53, 46, 39, 47, 54, 61,
    62, 55, 63,
    0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
    0, 1, 4, 2, 3, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
    1, 4, 2, 3, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 0,
    0, 1, 2, 8, 9, 3, 4, 10, 16, 11, 5, 6, 7, 12, 17, 24,
    18, 13, 14, 15, 19, 25, 32, 26, 20, 21, 22, 23, 27, 33, 40, 34,
    28, 29, 30, 31, 35, 41, 48, 42, 36, 37, 38, 39, 43, 49, 50, 44,
    45, 46, 47, 51, 56, 57, 52, 53, 54, 55, 58, 59, 60, 61, 62, 63]

// Scales one coefficient level by its factor, sections 8.5.12.1 and 8.5.13.1: `shift` is 4
// for a 4x4 block and 6 for an 8x8 one.
//
// The product is formed at 64 bits, where no level a stream can code overflows it, so the level
// needs no clamp of its own before the one the result takes into the range of its block.
#[Swag.Inline]
func dequantLevel!{C}(level: s32, scale: u32, shift: u32)->C => clampCoefficient!{C}((cast(s64, level) * cast(s64, scale) + (1_s64 << (shift - 1))) >> shift)

// Stores the levels of one block, decoded in scan order, at their raster positions, dequantized
// with one row of the scaling table.
func storeLevels!{COUNT: u32, C}(levels: *const ([16] C), coeffs: [*] C, order: u64, scale: [*] const u32, shift: u32)
{
    using Core.Math.Simd
    var present: u32
    #static if C == s16
    {
        let input = cast([*] const u16, levels)
        let zero  = splat(0_u16)
        let low   = bitmask(load(input) != zero)
        let high  = bitmask(load(input + 8) != zero)
        present = (low | (high << 8)) & ((1_u32 << COUNT) - 1)
    }
    else
    {
        for index in COUNT
        {
            present |= cast(u32, (deref levels)[index] != 0 ? 1 : 0) << index
        }
    }

    while present
    {
        let index  = cast(u64, Swag.trailingZeros(present))
        let raster = cast(u64, ResidualOrder[order + index])
        let level  = cast(s32, (deref levels)[index])
        coeffs[raster] = dequantLevel!{C}(level, scale[raster], shift)
        present        &= present - 1
    }
}

// One sequence parameter set, reduced to what the decoder uses.
struct Sps
{
    valid:   bool
    payload: Array!{u8}     // The set as coded, which tells a repeated set from a changed one.
    profile: u8

    // `chroma_format_idc`: 1 for 4:2:0, 2 for 4:2:2, and 3 for 4:4:4. It determines the
    // plane dimensions and whether the chroma planes follow luma syntax.
    chromaFormat:         u8
    chromaArrayType:      u8
    separateColourPlanes: bool
    bitDepth:             u32 = 8     // Of luma and chroma alike.
    transformBypass:      bool        // A zero luma QP stores spatial residuals without quantization.

    pocType:              u8
    log2MaxFrameNum:      u32
    log2MaxPocLsb:        u32
    deltaPocAlwaysZero:   bool
    offsetForNonRefPic:   s32
    offsetForTopToBottom: s32
    pocCycle:             Array!{s32}     // offset_for_ref_frame of picture-order type 1.
    maxRefFrames:         u32
    gapsAllowed:          bool
    mbWidth:              s32     // Coded width, in macroblocks.
    mbHeight:             s32     // Coded height of a frame, in macroblocks.
    frameMbsOnly:         bool
    mbAdaptive:           bool     // Every macroblock pair of a frame picture chooses frame or field coding.
    direct8x8Inference:   bool
    cropLeft:             s32     // Cropping, in luma pixels.
    cropRight:            s32
    cropTop:              s32
    cropBottom:           s32
    sampleAspectWidth:    u32 = 1
    sampleAspectHeight:   u32 = 1
    frameRate:            FrameRate

    hasVideoSignal:          bool     // The full-range flag is explicitly present.
    hasColorDescription:     bool     // The SPS contains the three colour codes.
    fullRange:               bool
    colorPrimaries:          u8 = 2     // H.273 colour_primaries.
    transferCharacteristics: u8 = 2     // H.273 transfer_characteristics.
    matrixCoefficients:      u8 = 2     // H.273 matrix_coefficients; 2 means unspecified.
    chromaLocation:          ChromaLocation

    hasScaling: bool
    scaling4:   [96] u8     // Six weight lists of Table 7-2, in zig-zag scan order.

    // 8x8 weight lists of Table 7-2, in zig-zag scan order: intra then inter for luma, and in
    // 4:4:4 the same pair for Cb and then for Cr. A 4:2:0 stream leaves the last four flat.
    scaling8: [384] u8
}

// The quantizers of ten-bit samples.
const DequantQpCount = 64_u64

// One picture parameter set, with its dequantization tables resolved against its sequence set.
struct Pps
{
    valid:                  bool
    payload:                Array!{u8}     // The set as coded, which tells a repeated set from a changed one.
    spsId:                  u32
    cabac:                  bool
    picOrderPresent:        bool
    defaultRefCount:        [2] u32
    weightedPred:           bool
    weightedBipredIdc:      u32
    initQp:                 s32
    chromaQpOffset:         [2] s32
    deblockControlPresent:  bool
    constrainedIntra:       bool
    redundantPicCntPresent: bool
    transform8x8:           bool
    groups:                 SliceGroups

    // Dequantization multiplier per list, QP, and raster position, with the `QP / 6` shift
    // folded in: a 4x4 level dequantizes as `(level * dequant4 + 8) >> 4`, an 8x8 one as
    // `(level * dequant8 + 32) >> 6`. Lists follow Table 7-2: intra Y, Cb, Cr then inter Y,
    // Cb, Cr for 4x4, and intra then inter per plane for 8x8.
    //
    // The quantizers of deeper samples start below zero. The tables count them from the lowest one.
    dequant4: [6, DequantQpCount, 16] u32
    dequant8: [6, DequantQpCount, 64] u32
}

// Parses one `scaling_list` syntax structure into `list`, reporting the use-default escape.
private func parseScalingList(bits: *BitReader, list: [..] u8)->bool
{
    var lastScale  = 8_s32
    var nextScale  = 8_s32
    var useDefault = false
    for index in list.count
    {
        if nextScale != 0
        {
            let delta = bits.se()

            // Only the low byte counts, and a damaged list can state any difference.
            nextScale = (lastScale + (delta & 0xFF)) & 0xFF
            if index == 0 and nextScale == 0
            {
                useDefault = true
            }
        }

        list[index] = cast(u8, (nextScale == 0 ? lastScale : nextScale))
        lastScale   = cast(s32, list[index])
    }

    return useDefault
}

// Fills `list` with `values`.
private func setList(list: [..] u8, values: [..] const u8)
{
    for index in list.count
    {
        list[index] = values[index]
    }
}

// Parses the scaling lists shared by the sequence and picture sets.
//
// A 4:2:0 stream carries eight lists, six 4x4 and two 8x8; a 4:4:4 stream carries twelve,
// because its Cb and Cr planes take the 8x8 transform as luma does and so need an intra and an
// inter 8x8 list of their own.
//
// `toDefaults` selects the fall-back rule: an absent sequence list falls back to the default
// matrices, and so does an absent picture list when the sequence set carries no lists, while
// one that carries them lends its own.
private func parseScalingMatrices(bits: *BitReader, sps: *Sps, scaling4: [..] u8, scaling8: [..] u8, toDefaults: bool, listCount: u64)
{
    for listIndex in listCount
    {
        let is8x8      = listIndex >= 6
        let index8     = is8x8 ? listIndex - 6 : 0
        let list4      = is8x8 ? scaling4[0 until 16] : scaling4[listIndex * 16 until listIndex * 16 + 16]
        let list8      = scaling8[index8 * 64 until index8 * 64 + 64]
        let present    = bits.bit() != 0
        var useDefault = false
        if present
        {
            useDefault = parseScalingList(bits, is8x8 ? list8 : list4)
        }

        if present and not useDefault
        {
            continue
        }

        // Fall-back rules A and B of Table 7-2, with the in-stream default escape folded in.
        // An 8x8 list of a colour plane falls back to the list of the same intra or inter kind
        // two places before it, which is the plane before it.
        let defaults4 = listIndex < 3 ? DefaultScaling4[0 until 16] : DefaultScaling4[16 until 32]
        let defaults8 = (index8 & 1) == 0 ? DefaultScaling8[0 until 64] : DefaultScaling8[64 until 128]
        switch
        {
        case listIndex == 0 or listIndex == 3:
            if useDefault or toDefaults
            {
                setList(list4, defaults4)
            }
            else
            {
                setList(list4, sps.scaling4[listIndex * 16 until listIndex * 16 + 16])
            }

        case listIndex == 6 or listIndex == 7:
            if useDefault or toDefaults
            {
                setList(list8, defaults8)
            }
            else
            {
                setList(list8, sps.scaling8[index8 * 64 until index8 * 64 + 64])
            }

        case is8x8:
            if useDefault
            {
                setList(list8, defaults8)
            }
            else
            {
                setList(list8, scaling8[(index8 - 2) * 64 until (index8 - 1) * 64])
            }

        default:
            if useDefault
            {
                setList(list4, defaults4)
            }
            else
            {
                setList(list4, scaling4[(listIndex - 1) * 16 until listIndex * 16])
            }
        }
    }
}

impl Sps
{
    // Parses one sequence parameter set payload.
    mtd parse(payload: [..] const u8, readVuiTiming = false) fail
    {
        var bits: BitReader
        bits.init(payload)

        .sampleAspectWidth  = 1
        .sampleAspectHeight = 1
        .frameRate          = {}

        .hasVideoSignal      = false
        .hasColorDescription = false

        .profile = cast(u8, bits.read(8))
        bits.skip(8)          // Constraint flags and reserved bits.
        bits.skip(8)          // level_idc.
        discard bits.ue()     // seq_parameter_set_id, checked by the caller.

        // Every list weight defaults to 16, the flat matrix.
        for ref value in .scaling4
        {
            deref value = 16
        }

        for ref value in .scaling8
        {
            deref value = 16
        }

        .bitDepth             = 8
        .transformBypass      = false
        .separateColourPlanes = false
        var chromaFormat = 1_u32
        if .profile == 100 or
           .profile == 110 or
           .profile == 122 or
           .profile == 244 or
           .profile == 44 or
           .profile == 83 or
           .profile == 86 or
           .profile == 118 or
           .profile == 128 or
           .profile == 138 or
           .profile == 139 or
           .profile == 134 or
           .profile == 135
        {
            chromaFormat = bits.ue()
            if chromaFormat == 3
            {
                .separateColourPlanes = bits.bit() != 0
            }

            let extraLumaBits   = bits.ue()
            let extraChromaBits = bits.ue()
            let transformBypass = bits.bit()
            if chromaFormat > 3
            {
                fail UnsupportedFormatError{"video decoder only supports monochrome, 4:2:0, 4:2:2, and 4:4:4 H.264 streams"}
            }

            if .separateColourPlanes and .profile != 244
            {
                fail UnsupportedFormatError{"H.264 separate colour planes require the High 4:4:4 Predictive profile"}
            }

            if extraLumaBits > 2 or (chromaFormat != 0 and extraChromaBits > 2)
            {
                fail UnsupportedFormatError{"video decoder only supports H.264 streams of 8, 9 and 10 bits per sample"}
            }

            if chromaFormat != 0 and extraChromaBits != extraLumaBits
            {
                fail UnsupportedFormatError{"video decoder only supports H.264 streams with one bit depth for luma and chroma"}
            }

            .bitDepth = 8 + extraLumaBits

            if transformBypass and (.profile != 244 or .separateColourPlanes)
            {
                fail UnsupportedFormatError{"H.264 transform bypass requires High 4:4:4 Predictive without separate colour planes"}
            }

            .transformBypass = transformBypass != 0

            .hasScaling = bits.bit() != 0
            if .hasScaling
            {
                parseScalingMatrices(ref bits, me, .scaling4, .scaling8, toDefaults: true, listCount: chromaFormat == 3 ? 12 : 8)
            }
        }

        .chromaFormat    = cast(u8, chromaFormat)
        .chromaArrayType = .separateColourPlanes ? 0_u8 : .chromaFormat

        let log2MaxFrameNumMinus4 = bits.ue()
        if log2MaxFrameNumMinus4 > 12
        {
            fail InvalidFormatError{"H.264 sequence set declares an out-of-range frame-number size"}
        }

        .log2MaxFrameNum = log2MaxFrameNumMinus4 + 4
        .pocType         = cast(u8, Math.min(bits.ue(), 3))
        switch .pocType
        {
        case 0:
            .log2MaxPocLsb = bits.ue() + 4
            if .log2MaxPocLsb > 16
            {
                fail InvalidFormatError{"H.264 sequence set declares an out-of-range picture-order size"}
            }

        case 1:
            .deltaPocAlwaysZero   = bits.bit() != 0
            .offsetForNonRefPic   = bits.seBounded()
            .offsetForTopToBottom = bits.seBounded()
            let cycleCount = bits.ue()
            if cycleCount > 255
            {
                fail InvalidFormatError{"H.264 sequence set declares an out-of-range picture-order cycle"}
            }

            .pocCycle.reserve(cycleCount)
            for cycleCount
            {
                .pocCycle.add(bits.seBounded())
            }

        case 2:
            break

        default:
            fail InvalidFormatError{"H.264 sequence set declares an unknown picture-order type"}
        }

        .maxRefFrames = bits.ue()
        if .maxRefFrames > 16
        {
            fail InvalidFormatError{"H.264 sequence set declares more than sixteen reference frames"}
        }

        .gapsAllowed = bits.bit() != 0

        let widthInMbs       = bits.ue() + 1
        let heightInMapUnits = bits.ue() + 1
        .frameMbsOnly = bits.bit() != 0
        .mbAdaptive   = false
        if not .frameMbsOnly
        {
            if .separateColourPlanes
            {
                fail UnsupportedFormatError{"video decoder does not support interlaced H.264 streams with separate colour planes"}
            }

            .mbAdaptive = bits.bit() != 0
        }

        // A map unit of a stream that can code fields is one macroblock row of each field.
        let rowsPerUnit = .frameMbsOnly ? 1_u32 : 2_u32
        if widthInMbs > 1024 or heightInMapUnits > 1024 / rowsPerUnit
        {
            fail UnsupportedFormatError{"H.264 frame size exceeds the decoder's limits"}
        }

        .mbWidth  = cast(s32, widthInMbs)
        .mbHeight = cast(s32, heightInMapUnits * rowsPerUnit)

        .direct8x8Inference = bits.bit() != 0
        if not .frameMbsOnly and not .direct8x8Inference
        {
            fail InvalidFormatError{"H.264 interlaced sequence set disables direct 8x8 inference"}
        }

        if bits.bit()
        {
            // Monochrome and separate colour planes use luma units. A stream that can code fields
            // crops whole lines of both.
            let unitX       = .chromaArrayType == 0 ? 1_u64 : 1_u64 << .chromaShift()
            let unitY       = (.chromaArrayType == 0 ? 1_u64 : 1_u64 << .chromaShiftY()) * rowsPerUnit
            let cropLeft    = cast(u64, bits.ue()) * unitX
            let cropRight   = cast(u64, bits.ue()) * unitX
            let cropTop     = cast(u64, bits.ue()) * unitY
            let cropBottom  = cast(u64, bits.ue()) * unitY
            let codedWidth  = cast(u64, .mbWidth) * 16
            let codedHeight = cast(u64, .mbHeight) * 16
            if cropLeft + cropRight >= codedWidth or cropTop + cropBottom >= codedHeight
            {
                fail InvalidFormatError{"H.264 cropping exceeds the coded picture"}
            }

            .cropLeft   = cast(s32, cropLeft)
            .cropRight  = cast(s32, cropRight)
            .cropTop    = cast(s32, cropTop)
            .cropBottom = cast(s32, cropBottom)
        }

        // Only the elementary stream needs the VUI clock. Containers already provide one.
        if bits.bit()
        {
            if bits.bit()
            {
                readSampleAspectRatio(ref bits, me)
            }

            if bits.bit()
            {
                bits.skip(1)
            }

            if bits.bit()
            {
                bits.skip(3)
                .hasVideoSignal = true
                .fullRange      = bits.bit() != 0
                if bits.bit()
                {
                    .hasColorDescription     = true
                    .colorPrimaries          = cast(u8, bits.read(8))
                    .transferCharacteristics = cast(u8, bits.read(8))
                    .matrixCoefficients      = cast(u8, bits.read(8))
                }
            }

            if bits.overran
            {
                fail InvalidFormatError{"H.264 sequence parameter set is truncated"}
            }

            .chromaLocation = .Unspecified
            if bits.bit()
            {
                .chromaLocation = chromaLocationOf(bits.ue())
                discard bits.ue()
            }

            if readVuiTiming
            {
                try .readTiming(ref bits)
            }
            else if bits.overran
            {
                // Nothing here depends on the end of this structure, which some writers cut short.
                .chromaLocation = .Unspecified
                bits.overran    = false
            }
        }

        if bits.overran
        {
            fail InvalidFormatError{"H.264 sequence parameter set is truncated"}
        }

        let width  = .mbWidth * 16 - .cropLeft - .cropRight
        let height = .mbHeight * 16 - .cropTop - .cropBottom
        if width <= 0 or height <= 0
        {
            fail InvalidFormatError{"H.264 cropping leaves no visible picture"}
        }

        .valid = true
    }

    // AVC counts two clock ticks per progressive picture.
    private mtd readTiming(bits: *BitReader) fail
    {
        if not bits.bit()
        {
            return
        }

        let units = bits.read(32)
        let scale = bits.read(32)
        discard bits.bit()     // fixed_frame_rate_flag. Without it the rate is nominal.
        if bits.overran or not units or not scale
        {
            fail InvalidFormatError{"H.264 sequence set has invalid VUI timing"}
        }

        let ticks   = 2 * cast(s64, units)
        let divisor = try Math.gcd(cast(s64, scale), ticks)
        if ticks / divisor > Swag.U32.Max
        {
            fail UnsupportedFormatError{"H.264 VUI rate exceeds the frame-rate range"}
        }

        .frameRate = try FrameRate.create(cast(u32, (scale / divisor)), cast(u32, (ticks / divisor)))
    }

    // Reports whether the sequence codes all three planes in one 4:4:4 macroblock.
    //
    // In 4:4:4 a colour plane is not merely larger: it is predicted, transformed, entropy coded
    // and filtered exactly as luma is, so almost every place that asks this question then takes
    // the luma path with a plane index rather than the chroma one.
    #[Swag.Inline]
    mtd const is444()->bool => .chromaArrayType == 3

    // Returns how far below zero the quantizers of these samples start. A decoder keeps every
    // quantizer above zero by this much.
    #[Swag.Inline]
    mtd const qpOffset()->s32 => cast(s32, .bitDepth - 8) * 6

    #[Swag.Inline]
    mtd const hasSubsampledChroma()->bool => .chromaArrayType == 1 or .chromaArrayType == 2

    #[Swag.Inline]
    mtd const isMonochrome()->bool => .chromaFormat == 0

    // Reports whether chroma has half luma's width and its full height.
    #[Swag.Inline]
    mtd const is422()->bool => .chromaFormat == 2

    // Returns the shift from horizontal luma coordinates to chroma coordinates.
    #[Swag.Inline]
    mtd const chromaShift()->s32 => .chromaFormat == 3 ? 0 : 1

    // Returns the vertical shift for planar output, including synthesized monochrome chroma.
    #[Swag.Inline]
    mtd const chromaShiftY()->s32 => .chromaFormat <= 1 ? 1 : 0

    // Returns the number of chroma transform block rows in a macroblock.
    #[Swag.Inline]
    mtd const chromaBlockRows()->s32 => 4 >> .chromaShiftY()

    // Returns the visible frame width, in pixels.
    mtd const width()->s32 => .mbWidth * 16 - .cropLeft - .cropRight

    // Returns the visible frame height, in pixels.
    mtd const height()->s32 => .mbHeight * 16 - .cropTop - .cropBottom

    // Hides what the container leaves out of the last macroblock column and row, unless the
    // stream already moves the corner of the picture.
    mtd cropToContainer(width, height: s32)
    {
        let hiddenRight  = .width() - width
        let hiddenBottom = .height() - height
        let fits         = width > 0 and height > 0 and hiddenRight >= 0 and hiddenBottom >= 0
        if not fits or
           .cropLeft or
           .cropTop or
           (width + 15) / 16 != (.width() + 15) / 16 or
           (height + 15) / 16 != (.height() + 15) / 16 or
           (hiddenRight | hiddenBottom) & 1
        {
            return
        }

        .cropRight  += hiddenRight
        .cropBottom += hiddenBottom
    }
}

// Reads the H.264/HEVC Table E-1 sample aspect ratio from a VUI.
func readSampleAspectRatio(bits: *BitReader, sps: *Sps)
{
    let aspect = bits.read(8)
    switch aspect
    {
    case 1:
        sps.sampleAspectWidth  = 1
        sps.sampleAspectHeight = 1

    case 2:
        sps.sampleAspectWidth  = 12
        sps.sampleAspectHeight = 11

    case 3:
        sps.sampleAspectWidth  = 10
        sps.sampleAspectHeight = 11

    case 4:
        sps.sampleAspectWidth  = 16
        sps.sampleAspectHeight = 11

    case 5:
        sps.sampleAspectWidth  = 40
        sps.sampleAspectHeight = 33

    case 6:
        sps.sampleAspectWidth  = 24
        sps.sampleAspectHeight = 11

    case 7:
        sps.sampleAspectWidth  = 20
        sps.sampleAspectHeight = 11

    case 8:
        sps.sampleAspectWidth  = 32
        sps.sampleAspectHeight = 11

    case 9:
        sps.sampleAspectWidth  = 80
        sps.sampleAspectHeight = 33

    case 10:
        sps.sampleAspectWidth  = 18
        sps.sampleAspectHeight = 11

    case 11:
        sps.sampleAspectWidth  = 15
        sps.sampleAspectHeight = 11

    case 12:
        sps.sampleAspectWidth  = 64
        sps.sampleAspectHeight = 33

    case 13:
        sps.sampleAspectWidth  = 160
        sps.sampleAspectHeight = 99

    case 14:
        sps.sampleAspectWidth  = 4
        sps.sampleAspectHeight = 3

    case 15:
        sps.sampleAspectWidth  = 3
        sps.sampleAspectHeight = 2

    case 16:
        sps.sampleAspectWidth  = 2
        sps.sampleAspectHeight = 1

    case 255:
        let width  = bits.read(16)
        let height = bits.read(16)
        if width != 0 and height != 0
        {
            sps.sampleAspectWidth  = width
            sps.sampleAspectHeight = height
        }
    }
}

impl Pps
{
    // Parses one picture parameter set payload and resolves its dequantization tables
    // against `sps`.
    mtd parse(payload: [..] const u8, sps: *Sps) fail
    {
        var bits: BitReader
        bits.init(payload)

        discard bits.ue()     // pic_parameter_set_id, checked by the caller.
        .spsId = bits.ue()
        .cabac = bits.bit() != 0
        .picOrderPresent = bits.bit() != 0

        try .groups.parse(ref bits, cast(u32, (sps.mbWidth * sps.mbHeight)))
        if .groups.count > 1 and not sps.frameMbsOnly
        {
            fail UnsupportedFormatError{"video decoder does not support slice groups in interlaced H.264 streams"}
        }

        .defaultRefCount[0] = bits.ue() + 1
        .defaultRefCount[1] = bits.ue() + 1
        if .defaultRefCount[0] > 32 or .defaultRefCount[1] > 32
        {
            fail InvalidFormatError{"H.264 picture set declares an out-of-range reference count"}
        }

        .weightedPred      = bits.bit() != 0
        .weightedBipredIdc = bits.read(2)
        .initQp            = 26 + bits.seBounded()
        discard bits.se()     // pic_init_qs_minus26, SP/SI slices only.
        .chromaQpOffset[0]      = bits.seBounded()
        .chromaQpOffset[1]      = .chromaQpOffset[0]
        .deblockControlPresent  = bits.bit() != 0
        .constrainedIntra       = bits.bit() != 0
        .redundantPicCntPresent = bits.bit() != 0

        var scaling4 = sps.scaling4
        var scaling8 = sps.scaling8
        if bits.moreData()
        {
            .transform8x8 = bits.bit() != 0

            // A picture set carries the six 4x4 lists, and the 8x8 ones only when it turns the
            // 8x8 transform on: two of them, or one per colour plane in 4:4:4.
            if bits.bit()
            {
                var listCount = 6_u64
                if .transform8x8
                {
                    listCount += sps.chromaFormat == 3 ? 6 : 2
                }

                parseScalingMatrices(ref bits, sps, scaling4, scaling8, toDefaults: not sps.hasScaling, listCount: listCount)
            }

            .chromaQpOffset[1] = bits.seBounded()
        }

        if bits.overran
        {
            fail InvalidFormatError{"H.264 picture parameter set is truncated"}
        }

        if Math.max(.chromaQpOffset[0], .chromaQpOffset[1]) > 12 or Math.min(.chromaQpOffset[0], .chromaQpOffset[1]) < -12
        {
            fail InvalidFormatError{"H.264 picture set declares an out-of-range chroma QP offset"}
        }

        if .initQp < -sps.qpOffset() or .initQp > 51
        {
            fail InvalidFormatError{"H.264 picture set declares an out-of-range picture QP"}
        }

        .buildDequant(scaling4, scaling8, 52 + cast(u64, sps.qpOffset()))
        .valid = true
    }

    // Builds the per-QP dequantization multipliers from the effective weight lists.
    mtd buildDequant(scaling4, scaling8: [..] const u8, qpCount: u64)
    {
        for list in 6_u64
        {
            for qp in qpCount
            {
                let shift = cast(u32, (qp / 6))
                let mod6  = qp % 6
                for scan in 16_u64
                {
                    let raster   = cast(u64, Zigzag4[scan])
                    let x        = raster & 3
                    let y        = raster >> 2
                    let posClass = (x & 1) + (y & 1)
                    .dequant4[list, qp, x * 4 + y] = (cast(u32, scaling4[list * 16 + scan]) * cast(u32, Dequant4Scale[mod6 * 3 + posClass])) << shift
                }
            }
        }

        for list in 6_u64
        {
            for qp in qpCount
            {
                let shift = cast(u32, (qp / 6))
                let mod6  = qp % 6
                for scan in 64_u64
                {
                    let raster   = cast(u64, Zigzag8[scan])
                    let x        = raster & 7
                    let y        = raster >> 3
                    let posClass = cast(u64, Dequant8ScaleClass[(x & 3) + (y & 3) * 4])
                    .dequant8[list, qp, x * 8 + y] = (cast(u32, scaling8[list * 64 + scan]) * cast(u32, Dequant8Scale[mod6 * 6 + posClass])) << shift
                }
            }
        }
    }
}
