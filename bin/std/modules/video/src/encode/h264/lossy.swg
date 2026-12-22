//! Format: H.264/AVC constrained-baseline quantized picture coding.
//! Supported: Progressive 8-bit 4:2:0 I and P pictures, quarter-sample 16x16 motion, P-skip, Intra_16x16 and Intra_4x4 prediction in both, CAVLC residuals at a QP of 1 through 51, key pictures three steps finer, and I_PCM for what CAVLC cannot hold.
//! Not supported: Macroblock partitions, several references, B pictures, CABAC, the 8x8 transform, and rate control.
//! Role: This file codes the pictures of a quantized encoder against its own decoded reference.
//
#global namespace H264
#global internal

using Core, Core.Math

// Forward quantizer factors by QP modulo six and coefficient position class.
const LossyQuantFactor: [6, 3] u16 = [
    [13_107, 8_066, 5_243],
    [11_916, 7_490, 4_660],
    [10_082, 6_554, 4_194],
    [9_362, 5_825, 3_647],
    [8_192, 5_243, 3_355],
    [7_282, 4_559, 2_893]]

// Column and row of each luma 4x4 block, in the order the syntax codes them.
const LossyBlockColumn: [16] u8 = [0, 1, 0, 1, 2, 3, 2, 3, 0, 1, 0, 1, 2, 3, 2, 3]
const LossyBlockRow:    [16] u8 = [0, 0, 1, 1, 0, 0, 1, 1, 2, 2, 3, 3, 2, 2, 3, 3]

// Cost of an isolated unit level by the run of zeros before it, as coefficient elimination
// weighs it: a lone small coefficient far down the scan costs more bits than it repairs.
const LossyRunScore: [16] u8 = [3, 2, 2, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]

// Largest whole-sample excursion of a motion vector around its macroblock.
const LossySearchRange = 64_s32

// Quantizer steps a key picture is coded finer than the pictures predicted from it.
const LossyKeyQpGain = 3_s32

// Bits an intra macroblock of a predicted picture is taken to cost above an inter one.
const LossyIntraBits = 12_u32

// Bits sixteen Intra_4x4 blocks are taken to cost above one Intra_16x16 prediction.
const LossySmallBlocksBits = 12_u32

// Transformed distance under which the Intra_16x16 prediction of a predicted picture is kept untried against Intra_4x4.
const LossySmoothCost = 512_u32

// Bits past which raw samples are both exact and smaller than a coded macroblock. A raw
// macroblock spends 3072 bits on samples and at most sixteen on its type and alignment, and the
// standard allows 3200 to any macroblock.
const LossyRawMbBits = 3_088_u64

// Width of the regions whose overall translation is estimated before their macroblocks are searched.
const LossyRegionWidth = 256_u64

// What a coded macroblock leaves for its neighbours to predict from.
struct LossyMb
{
    mvX:   s16     // Motion in quarter samples; zero for an intra macroblock.
    mvY:   s16
    inter: bool        // Predicted from the reference picture.
    coded: bool        // Already coded in this picture.
    qp:    u8          // Quantizer the loop filter weighs this macroblock with; zero for raw samples.
    modes: [16] u8     // Intra_4x4 mode of each block by raster position; DC for any other type.
}

// Quantized levels of one macroblock, in the layout CAVLC writes them.
struct LossyResidual
{
    luma:        [256] s16     // Sixteen blocks by raster position, sixteen zigzag levels each.
    lumaDc:      [16] s16      // Intra_16x16 DC levels in zigzag order.
    chromaDc:    [8] s16       // Two planes of four DC levels.
    chromaAc:    [128] s16     // Two planes of four blocks, sixteen zigzag levels each.
    lumaCount:   [16] u8       // Coded levels per luma block, DC left out for Intra_16x16.
    chromaCount: [8] u8        // Coded AC levels per chroma block.
    cbpLuma:     u32
    cbpChroma:   u32
}

// Codes quantized pictures against the reference a decoder rebuilds from them.
//
// The source is kept planar and padded to whole macroblocks, so a picture whose sides are not
// multiples of sixteen codes its last column and row like any other. Each picture is rebuilt
// in `frames`, with the very arithmetic of the decoder, and becomes the next reference.
struct LossyCoder
{
    frames:        [2] Frame
    currentIndex:  u32
    sourceY:       Array!{u8}
    sourceU:       Array!{u8}
    sourceV:       Array!{u8}
    priorY:        Array!{u8}
    priorU:        Array!{u8}
    priorV:        Array!{u8}
    hasPrior:      bool
    mbs:           Array!{LossyMb}
    priorMotion:   Array!{s16}     // Motion of the previous picture, two components per macroblock.
    nonZero:       Array!{u8}
    chromaNonZero: Array!{u8}
    intraCbpCode:  [48] u8
    mbWidth:       u32
    mbHeight:      u32
    width:         s32
    height:        s32
    baseQp:        u32     // Quantizer of predicted pictures.
    qp:            u32     // Quantizer of the picture being coded.
    lambda:        s32
}

impl LossyCoder
{
    mtd create(width, height: s32, mbWidth, mbHeight, qp: u32)
    {
        .width    = width
        .height   = height
        .mbWidth  = mbWidth
        .mbHeight = mbHeight
        .baseQp   = qp
        .setPictureQp(qp)
        for ref frame in .frames
        {
            frame.prepare(cast(s32, mbWidth), cast(s32, mbHeight), 1)
        }

        let lumaSize   = cast(u64, mbWidth) * 16 * cast(u64, mbHeight) * 16
        let chromaSize = lumaSize / 4
        .sourceY.resize(lumaSize)
        .priorY.resize(lumaSize)
        for plane in [ref .sourceU, ref .sourceV, ref .priorU, ref .priorV]
        {
            plane.resize(chromaSize)
        }

        let count = cast(u64, mbWidth) * mbHeight
        .mbs.resize(count)
        .priorMotion.resize(count * 2)
        .nonZero.resize(count * 16)
        .chromaNonZero.resize(count * 8)
        for code in 48_u64
        {
            .intraCbpCode[GolombToIntraCbp[code]] = cast(u8, code)
        }
    }

    // Sets the quantizer of the next picture and the weight of a bit against a unit of distance.
    mtd setPictureQp(qp: u32)
    {
        .qp     = qp
        .lambda = Math.max(1, cast(s32, Math.round(Math.pow(2.0, (cast(f64, qp) - 12) / 6))))
    }

    mtd current()->*Frame   => ref .frames[.currentIndex]
    mtd reference()->*Frame => ref .frames[1 - .currentIndex]

    mtd const lumaStride()->u64   => cast(u64, .mbWidth) * 16
    mtd const chromaStride()->u64 => cast(u64, .mbWidth) * 8

    // Copies the NV12 picture into padded planes, repeating its last column and row.
    mtd loadSource(frame: *const Nv12Frame)
    {
        let width   = cast(u64, .width)
        let height  = cast(u64, .height)
        let stride  = .lumaStride()
        let rows    = cast(u64, .mbHeight) * 16
        let luma    = frame.luma()
        let chroma  = frame.chroma()
        let targetY = .sourceY.storage()
        for row in rows
        {
            let line = targetY + row * stride
            Memory.copy(line, luma.buffer + Math.min(row, height - 1) * width, width)
            for column in width until stride
            {
                line[column] = line[width - 1]
            }
        }

        let chromaStride = .chromaStride()
        let chromaWidth  = width / 2
        let chromaHeight = height / 2
        let targetU      = .sourceU.storage()
        let targetV      = .sourceV.storage()
        for row in rows / 2
        {
            let from    = chroma.buffer + Math.min(row, chromaHeight - 1) * width
            let lineU   = targetU + row * chromaStride
            let lineV   = targetV + row * chromaStride
            let groups  = chromaWidth / 16
            let lowByte = Simd.splat(255_u16)
            for group in groups
            {
                let column = group * 16
                let first  = cast #bit(Simd.U16x8, Simd.load(from + column * 2))
                let next   = cast #bit(Simd.U16x8, Simd.load(from + column * 2 + 16))
                Simd.store(lineU + column, Simd.packUnsigned(cast #bit(Simd.S16x8, first & lowByte), cast #bit(Simd.S16x8, next & lowByte)))
                Simd.store(lineV + column, Simd.packUnsigned(cast #bit(Simd.S16x8, first >> 8), cast #bit(Simd.S16x8, next >> 8)))
            }

            for column in groups * 16 until chromaWidth
            {
                lineU[column] = from[column * 2]
                lineV[column] = from[column * 2 + 1]
            }

            for column in chromaWidth until chromaStride
            {
                lineU[column] = lineU[chromaWidth - 1]
                lineV[column] = lineV[chromaWidth - 1]
            }
        }
    }

    // Codes one picture into `packet`, one NAL per slice, and makes it the next reference.
    mtd encodeFrame(frame: *const Nv12Frame, key: bool, frameNumber, idrPictureId, sliceCount: u32, packet: *Array!{u8})
    {
        .loadSource(frame)

        // Everything until the next key picture is predicted from this one, and what does not
        // move keeps its precision for nothing: a key picture is worth a finer quantizer.
        .setPictureQp(key ? cast(u32, Math.max(cast(s32, .baseQp) - LossyKeyQpGain, 1)) : .baseQp)
        for ref mb in .mbs
        {
            mb.mvX   = 0
            mb.mvY   = 0
            mb.inter = false
            mb.coded = false
            mb.qp    = cast(u8, .qp)
            for ref mode in mb.modes
            {
                deref mode = cast(u8, IntraDc)
            }
        }

        Memory.clear(.nonZero.storage(), .nonZero.count)
        Memory.clear(.chromaNonZero.storage(), .chromaNonZero.count)

        var slices: Array!{EncoderSlicePacket}
        slices.resize(sliceCount)
        let coder = me
        let slots = slices.storage()
        if sliceCount == 1
        {
            coder.encodeSlice(key, frameNumber, idrPictureId, 0, sliceCount, ref slots[0].bytes)
        }
        else
        {
            parallel for |coder, key, frameNumber, idrPictureId, sliceCount, slots| sliceIndex in cast(u64, sliceCount)
            {
                coder.encodeSlice(key, frameNumber, idrPictureId, cast(u32, sliceIndex), sliceCount, ref slots[sliceIndex].bytes)
            }
        }

        for ref slice in slices
        {
            packet.add(slice.bytes.toSlice())
        }

        // The picture just rebuilt is what the next one predicts from, edges included.
        .current().extendEdges()
        for ref mb, index in .mbs
        {
            .priorMotion[index * 2]     = mb.mvX
            .priorMotion[index * 2 + 1] = mb.mvY
        }

        .currentIndex = 1 - .currentIndex
        Core.swap(ref .sourceY, ref .priorY)
        Core.swap(ref .sourceU, ref .priorU)
        Core.swap(ref .sourceV, ref .priorV)
        .hasPrior = true
    }

    // One independently coded band of macroblock rows. Every spatial context restarts at its
    // first row, which is what lets the bands of a picture be coded at the same time.
    mtd encodeSlice(key: bool, frameNumber, idrPictureId, sliceIndex, sliceCount: u32, packet: *Array!{u8})
    {
        let firstRow = sliceIndex * .mbHeight / sliceCount
        let lastRow  = (sliceIndex + 1) * .mbHeight / sliceCount
        var bits: EncoderBits
        bits.unsigned(firstRow * .mbWidth)     // first_mb_in_slice.
        bits.unsigned(key ? 2 : 0)             // I or P slice.
        bits.unsigned(0)     // pic_parameter_set_id.
        bits.bits(key ? 0 : frameNumber, 8)
        if key
        {
            bits.unsigned(idrPictureId)     // idr_pic_id.
            bits.bit(0)     // no_output_of_prior_pics_flag.
            bits.bit(0)     // long_term_reference_flag.
        }
        else
        {
            bits.bit(0)     // num_ref_idx_active_override_flag.
            bits.bit(0)     // ref_pic_list_modification_flag_l0.
            bits.bit(0)     // adaptive_ref_pic_marking_mode_flag.
        }

        bits.signed(cast(s32, .qp) - 26)     // slice_qp_delta: the whole slice keeps one QP.
        bits.unsigned(2)     // disable_deblocking_filter_idc: filter inside the slice only.
        bits.signed(0)       // slice_alpha_c0_offset_div2.
        bits.signed(0)       // slice_beta_offset_div2.

        // A scroll or a pan moves a whole area by one vector that no local search finds on fine
        // detail; each region of the slice proposes the translation its profiles show.
        var regions: Array!{LossyRegionResult}
        if not key
        {
            var motionWorkspace: LossyMotionWorkspace
            for region in (.lumaStride() + LossyRegionWidth - 1) / LossyRegionWidth
            {
                regions.add(.regionMotion(firstRow, lastRow, region, ref motionWorkspace))
            }
        }

        var skipRun = 0_u32
        for mbY in firstRow until lastRow
        {
            for mbX in .mbWidth
            {
                if key
                {
                    .encodeIntraMb(ref bits, mbX, mbY, firstRow, false)
                }
                else
                {
                    .encodeInterMb(ref bits, mbX, mbY, firstRow, regions[cast(u64, mbX) * 16 / LossyRegionWidth], ref skipRun)
                }
            }
        }

        if not key and skipRun
        {
            bits.unsigned(skipRun)
        }

        bits.trailing()

        // Prediction inside the slice read the samples as they were decoded; the edges are
        // smoothed only now, as a decoder does before it keeps the picture as a reference.
        for mbY in firstRow until lastRow
        {
            for mbX in .mbWidth
            {
                .deblockMb(mbX, mbY, firstRow)
            }
        }

        appendEncoderNal(packet, key ? 0x65 : 0x41, bits.bytes.toSlice())
    }

    #[Swag.Inline]
    mtd const mbIndex(mbX, mbY: u32)->u64 => cast(u64, mbY) * .mbWidth + mbX
}

// ---------------------------------------------------------------------------------------------
// Transform and quantization
// ---------------------------------------------------------------------------------------------

// Forward 4x4 core transform of `source` minus `prediction`, as raster coefficients.
func lossyForward4x4(source: [*] const u8, sourceStride: u64, prediction: [*] const u8, predictionStride: u64, coefficients: [*] s32)
{
    var horizontal: [16] s32
    for row in 4_u64
    {
        let src  = source + row * sourceStride
        let pred = prediction + row * predictionStride
        let a0   = cast(s32, src[0]) - cast(s32, pred[0])
        let a1   = cast(s32, src[1]) - cast(s32, pred[1])
        let a2   = cast(s32, src[2]) - cast(s32, pred[2])
        let a3   = cast(s32, src[3]) - cast(s32, pred[3])
        let s0   = a0 + a3
        let s1   = a1 + a2
        let s2   = a1 - a2
        let s3   = a0 - a3
        horizontal[row * 4]     = s0 + s1
        horizontal[row * 4 + 1] = 2 * s3 + s2
        horizontal[row * 4 + 2] = s0 - s1
        horizontal[row * 4 + 3] = s3 - 2 * s2
    }

    for column in 4_u64
    {
        let a0 = horizontal[column]
        let a1 = horizontal[4 + column]
        let a2 = horizontal[8 + column]
        let a3 = horizontal[12 + column]
        let s0 = a0 + a3
        let s1 = a1 + a2
        let s2 = a1 - a2
        let s3 = a0 - a3
        coefficients[column]      = s0 + s1
        coefficients[4 + column]  = 2 * s3 + s2
        coefficients[8 + column]  = s0 - s1
        coefficients[12 + column] = s3 - 2 * s2
    }
}

// Four-point Hadamard in wide lanes: 8-bit residuals may put 65280 in the first
// forward DC coefficient, which the decoder's signed-16-bit inverse helper would clamp.
func forwardIntraDc4x4(input: [*] const s32, output: [*] s32)
{
    var rows: [16] s32
    for row in 4_u64
    {
        let at = row * 4
        let c0 = input[at]
        let c1 = input[at + 1]
        let c2 = input[at + 2]
        let c3 = input[at + 3]
        let e0 = c0 + c2
        let e1 = c0 - c2
        let e2 = c1 - c3
        let e3 = c1 + c3
        rows[at]     = e0 + e3
        rows[at + 1] = e1 + e2
        rows[at + 2] = e1 - e2
        rows[at + 3] = e0 - e3
    }

    for column in 4_u64
    {
        let c0 = rows[column]
        let c1 = rows[4 + column]
        let c2 = rows[8 + column]
        let c3 = rows[12 + column]
        let e0 = c0 + c2
        let e1 = c0 - c2
        let e2 = c1 - c3
        let e3 = c1 + c3
        output[column]      = e0 + e3
        output[4 + column]  = e1 + e2
        output[8 + column]  = e1 - e2
        output[12 + column] = e0 - e3
    }
}

// Quantizes raster `coefficients` into zigzag `levels` and writes dequantized coefficients into
// `scaled` in the inverse transform's column-major order. AC-only blocks leave the DC at zero.
// `rounding` is the dead zone as a fraction of one step, out of 65536. Returns the level count.
func lossyQuantize4x4(coefficients: [*] const s32, acOnly: bool, qp: u32, rounding: s64, levels, scaled: [*] s16)->u32
{
    let qmod        = cast(u64, qp % 6)
    let qdiv        = qp / 6
    let bits        = 15 + qdiv
    let offset      = cast(s32, (rounding << bits) >> 16)
    let f0          = cast(s32, LossyQuantFactor[qmod, 0])
    let f1          = cast(s32, LossyQuantFactor[qmod, 1])
    let f2          = cast(s32, LossyQuantFactor[qmod, 2])
    let evenFactors = cast(Simd.S32x4, [f0, f1, f0, f1])
    let oddFactors  = cast(Simd.S32x4, [f1, f2, f1, f2])

    // The transform's greatest coefficient has a weight sum of 36. At 255 per
    // sample and a factor of at most 13107, its product and offset fit in 32 bits.
    #[Swag.Inline]
    func quantize(values, factors: Simd.S32x4, offset: s32, bits: u32)->Simd.S32x4
    {
        let sign      = values >> 31
        let magnitude = (Math.abs(values) * factors + offset) >> bits
        return (magnitude ^ sign) - sign
    }

    var firstRow = Simd.load(coefficients)
    if acOnly
    {
        firstRow &= cast(Simd.S32x4, [0_s32, -1, -1, -1])
    }

    let q0 = quantize(firstRow, evenFactors, offset, bits)
    let q1 = quantize(Simd.load(coefficients + 4), oddFactors, offset, bits)
    let q2 = quantize(Simd.load(coefficients + 8), evenFactors, offset, bits)
    let q3 = quantize(Simd.load(coefficients + 12), oddFactors, offset, bits)

    // The first and second halves of Zigzag4.
    const ScanLow  = cast(Simd.U16x8, [0_u16, 1, 4, 8, 5, 2, 3, 6])
    const ScanHigh = cast(Simd.U16x8, [9_u16, 12, 13, 10, 7, 11, 14, 15])
    let low  = Simd.packSigned(q0, q1)
    let high = Simd.packSigned(q2, q3)
    Simd.store(levels, Simd.permute2(low, high, ScanLow))
    Simd.store(levels + 8, Simd.permute2(low, high, ScanHigh))

    // The decoder's 4x4 scale cancels its four-bit normalization. Transpose
    // the products and saturate to the same signed 16-bit coefficients.
    let d0        = cast(s32, Dequant4Scale[qmod * 3]) << qdiv
    let d1        = cast(s32, Dequant4Scale[qmod * 3 + 1]) << qdiv
    let d2        = cast(s32, Dequant4Scale[qmod * 3 + 2]) << qdiv
    let evenScale = cast(Simd.S32x4, [d0, d1, d0, d1])
    let oddScale  = cast(Simd.S32x4, [d1, d2, d1, d2])
    var rows: [4] Simd.U32x4 = [cast #bit(Simd.U32x4, q0 * evenScale),
                                cast #bit(Simd.U32x4, q1 * oddScale),
                                cast #bit(Simd.U32x4, q2 * evenScale),
                                cast #bit(Simd.U32x4, q3 * oddScale)]
    Simd.transpose4x4(ref rows)
    Simd.store(scaled, Simd.packSigned(cast #bit(Simd.S32x4, rows[0]), cast #bit(Simd.S32x4, rows[1])))
    Simd.store(scaled + 8, Simd.packSigned(cast #bit(Simd.S32x4, rows[2]), cast #bit(Simd.S32x4, rows[3])))
    let zero = Simd.splat(0_s16)
    return Simd.countTrue(low != zero) + Simd.countTrue(high != zero)
}

// Returns the largest sum of absolute differences of a 4x4 block whose every coefficient is sure
// to quantize to zero. A coefficient is a sum of the differences weighted by one, two or four
// according to its position, so it cannot exceed that weight times their absolute sum.
func lossyZeroBound(qp: u32, rounding: s64)->u32
{
    let qmod  = cast(u64, qp % 6)
    let qbits = 15 + qp / 6
    let limit = (1_s64 << qbits) - ((rounding << qbits) >> 16) - 1
    var bound = Swag.S64.Max
    for class in 3_u64
    {
        bound = Math.min(bound, limit / (cast(s64, LossyQuantFactor[qmod, class]) << class))
    }

    return cast(u32, Math.max(bound, 0))
}

// Sum of the differences of a 4x4 block, which is its first coefficient, and of their absolute values.
#[Swag.Inline]
func lossySums4(a: [*] const u8, aStride: u64, b: [*] const u8, bStride: u64, sum: *s32)->u32
{
    var total    = 0_s32
    var absolute = 0_u32
    for row in 4_u64
    {
        let pa = a + row * aStride
        let pb = b + row * bStride
        for column in 4_u64
        {
            let delta = cast(s32, pa[column]) - cast(s32, pb[column])
            total    += delta
            absolute += cast(u32, Math.abs(delta))
        }
    }

    deref sum = total
    return absolute
}

// Rounding of intra and inter levels: a third and a sixth of a quantization step.
const LossyIntraRounding = 21_845_s64
const LossyInterRounding = 10_923_s64

// Returns what eliminating a block of levels would lose, nine or more when it must stay.
func lossyBlockScore(levels: [*] const s16, first: u64)->u32
{
    var score = 0_u32
    var run   = 0_u32
    for scan in first until 16
    {
        let level = levels[scan]
        if not level
        {
            run += 1
            continue
        }

        if level > 1 or level < -1
        {
            return 9
        }

        score += LossyRunScore[run]
        run   = 0
    }

    return score
}

// A chroma plane without AC has one flat correction per 4x4 block. Some DC levels only
// change fractions discarded by the inverse transform. Remove them without changing a sample.
func lossyOptimizeChromaDc(levels: [*] s16, scale: s64)
{
    // At this scale a one-level change moves at least one sample, beyond the rounding cell.
    if scale >= 2048
    {
        return
    }

    if levels[0] == 0 and levels[1] == 0 and levels[2] == 0 and levels[3] == 0
    {
        return
    }

    func samples(levels: [*] const s16, scale: s64)->[4] s32
    {
        let a = cast(s32, levels[0]) + cast(s32, levels[1])
        let b = cast(s32, levels[0]) - cast(s32, levels[1])
        let c = cast(s32, levels[2]) + cast(s32, levels[3])
        let d = cast(s32, levels[2]) - cast(s32, levels[3])
        var result:  #returntype
        let inverse: [4] s32 = [a + c, b + d, a - c, b - d]
        for block in 4_u64
        {
            result[block] = cast(s32, (((cast(s64, inverse[block]) * scale) >> 5) + 32) >> 6)
        }

        return result
    }

    let target = samples(levels, scale)

    // Later nonzero coefficients also cost zero-run syntax. Try those first.
    for index in 4_u64
    {
        let scan = 3 - index
        while levels[scan]
        {
            let saved = levels[scan]
            levels[scan] += saved < 0 ? 1_s16 : -1_s16
            let trial = samples(levels, scale)
            if trial[0] != target[0] or
               trial[1] != target[1] or
               trial[2] != target[2] or
               trial[3] != target[3]
            {
                levels[scan] = saved
                break
            }
        }
    }
}

impl LossyCoder
{
    // Codes the sixteen luma blocks of a macroblock whose prediction stands in the current
    // picture, and leaves the decoded samples in its place. Each block carries its own DC.
    mtd codeLumaBlocks(mbX, mbY: u32, rounding: s64, eliminate: bool, residual: *LossyResidual)
    {
        let frame  = .current()
        let stride = frame.strideLuma
        let pixels = frame.pixLuma(cast(s32, mbX) * 16, cast(s32, mbY) * 16)
        let source = .sourceY.storage() + cast(u64, mbY) * 16 * .lumaStride() + cast(u64, mbX) * 16
        var scaled: [256] s16
        var scores: [4] u32
        let quiet  = lossyZeroBound(.qp, rounding)

        for block in 16_u64
        {
            let bx = block & 3
            let by = block >> 2

            // Most blocks of a well predicted picture differ too little to leave a single level:
            // their transform is not worth computing.
            var first: s32
            if lossySums4(source + by * 4 * .lumaStride() + bx * 4, .lumaStride(), pixels + by * 4 * stride + bx * 4, stride, ref first) <= quiet
            {
                residual.lumaCount[block] = 0
                Memory.clear(residual.luma.buffer + block * 16, 16 * #sizeof(s16))
                continue
            }

            var coefficients: [16] s32
            lossyForward4x4(source + by * 4 * .lumaStride() + bx * 4, .lumaStride(), pixels + by * 4 * stride + bx * 4, stride, coefficients.buffer)
            let levels = residual.luma.buffer + block * 16
            residual.lumaCount[block] = cast(u8, lossyQuantize4x4(coefficients.buffer, false, .qp, rounding, levels, scaled.buffer + block * 16))
            if residual.lumaCount[block]
            {
                scores[(by >> 1) * 2 + (bx >> 1)] += lossyBlockScore(levels, 0)
            }
        }

        // A quadrant, or the whole macroblock, holding nothing but a few stray unit levels reads
        // the same without them and costs far fewer bits.
        var total = scores[0] + scores[1] + scores[2] + scores[3]
        residual.cbpLuma = 0
        for quad in 4_u64
        {
            let drop = eliminate and (scores[quad] < 4 or total < 6)
            for cell in 4_u64
            {
                let block = ((quad >> 1) * 2 + (cell >> 1)) * 4 + (quad & 1) * 2 + (cell & 1)
                if drop and residual.lumaCount[block]
                {
                    residual.lumaCount[block] = 0
                    for scan in 16_u64
                    {
                        residual.luma[block * 16 + scan] = 0
                    }
                }

                if residual.lumaCount[block]
                {
                    residual.cbpLuma |= 1_u32 << cast(u32, quad)
                }
            }
        }

        discard total
        for block in 16_u64 where residual.lumaCount[block]
        {
            let bx = block & 3
            let by = block >> 2
            addIdct4x4(pixels + by * 4 * stride + bx * 4, stride, scaled.buffer + block * 16)
        }
    }

    // Codes the luma of an Intra_16x16 macroblock: sixteen AC blocks around one shared DC block.
    mtd codeLuma16(mbX, mbY: u32, residual: *LossyResidual)
    {
        let frame  = .current()
        let stride = frame.strideLuma
        let pixels = frame.pixLuma(cast(s32, mbX) * 16, cast(s32, mbY) * 16)
        let source = .sourceY.storage() + cast(u64, mbY) * 16 * .lumaStride() + cast(u64, mbX) * 16
        var scaled: [256] s16
        var rawDc:  [16] s32

        residual.cbpLuma = 0
        for block in 16_u64
        {
            let bx = block & 3
            let by = block >> 2
            var coefficients: [16] s32
            lossyForward4x4(source + by * 4 * .lumaStride() + bx * 4, .lumaStride(), pixels + by * 4 * stride + bx * 4, stride, coefficients.buffer)
            rawDc[block] = coefficients[0]
            let levels = residual.luma.buffer + block * 16
            residual.lumaCount[block] = cast(u8, lossyQuantize4x4(coefficients.buffer, true, .qp, LossyIntraRounding, levels, scaled.buffer + block * 16))
            if residual.lumaCount[block]
            {
                residual.cbpLuma = 15
            }
        }

        let qmod   = cast(u64, .qp % 6)
        let qdiv   = .qp / 6
        let dcBits = 17 + qdiv
        var transformed: [16] s32
        forwardIntraDc4x4(rawDc.buffer, transformed.buffer)
        var inverse: [16] s16
        for scan in 16_u64
        {
            let raster      = cast(u64, Zigzag4[scan])
            let coefficient = transformed[raster]
            let magnitude   = (cast(s64, Math.abs(coefficient)) * cast(s64, LossyQuantFactor[qmod, 0]) + ((LossyIntraRounding << dcBits) >> 16)) >> dcBits
            residual.lumaDc[scan] = cast(s16, coefficient < 0 ? -magnitude : magnitude)
            inverse[raster]       = residual.lumaDc[scan]
        }

        hadamard4x4(inverse.buffer)
        let dcScale = cast(s64, Dequant4Scale[qmod * 3]) * 16 << qdiv
        for block in 16_u64
        {
            let dcValue = (cast(s64, inverse[block]) * dcScale + 32) >> 6
            scaled[block * 16] = cast(s16, Math.clamp(dcValue, -32768, 32767))
            if not scaled[block * 16] and not residual.lumaCount[block]
            {
                continue
            }

            let bx = block & 3
            let by = block >> 2
            addIdct4x4(pixels + by * 4 * stride + bx * 4, stride, scaled.buffer + block * 16)
        }
    }

    // Codes both chroma planes of a macroblock whose prediction stands in the current picture.
    mtd codeChroma(mbX, mbY: u32, rounding: s64, residual: *LossyResidual)
    {
        let frame  = .current()
        let stride = frame.strideChroma
        let qpc    = cast(u32, ChromaQp[.qp])
        let qmod   = cast(u64, qpc % 6)
        let qdiv   = qpc / 6
        let dcBits = 16 + qdiv
        var scaled: [128] s16
        var anyDc  = false
        var anyAc  = false
        let quiet  = lossyZeroBound(qpc, rounding)

        for plane in 2_u32
        {
            let pixels  = frame.pixChroma(plane, cast(s32, mbX) * 8, cast(s32, mbY) * 8)
            let plane64 = cast(u64, plane)
            let source  = (plane == 0 ? .sourceU.storage() : .sourceV.storage()) + cast(u64, mbY) * 8 * .chromaStride() + cast(u64, mbX) * 8
            var rawDc: [4] s32
            var planeAc = false
            for block in 4_u64
            {
                let bx     = block & 1
                let by     = block >> 1
                let at     = plane64 * 4 + block
                let levels = residual.chromaAc.buffer + at * 16
                if lossySums4(source + by * 4 * .chromaStride() + bx * 4, .chromaStride(), pixels + by * 4 * stride + bx * 4, stride, ref rawDc[block]) <= quiet
                {
                    residual.chromaCount[at] = 0
                    Memory.clear(levels, 16 * #sizeof(s16))
                    continue
                }

                var coefficients: [16] s32
                lossyForward4x4(source + by * 4 * .chromaStride() + bx * 4, .chromaStride(), pixels + by * 4 * stride + bx * 4, stride, coefficients.buffer)
                rawDc[block] = coefficients[0]
                residual.chromaCount[at] = cast(u8, lossyQuantize4x4(coefficients.buffer, true, qpc, rounding, levels, scaled.buffer + at * 16))
                if residual.chromaCount[at]
                {
                    planeAc = true
                }
            }

            let transformed: [4] s32 = [rawDc[0] + rawDc[1] + rawDc[2] + rawDc[3],
                                        rawDc[0] - rawDc[1] + rawDc[2] - rawDc[3],
                                        rawDc[0] + rawDc[1] - rawDc[2] - rawDc[3],
                                        rawDc[0] - rawDc[1] - rawDc[2] + rawDc[3]]
            var inverse: [4] s16
            for index in 4_u64
            {
                let coefficient = transformed[index]
                let magnitude   = (cast(s64, Math.abs(coefficient)) * cast(s64, LossyQuantFactor[qmod, 0]) + ((rounding << dcBits) >> 16)) >> dcBits
                let level       = cast(s16, coefficient < 0 ? -magnitude : magnitude)
                residual.chromaDc[plane64 * 4 + index] = level
            }

            let dcScale = cast(s64, Dequant4Scale[qmod * 3]) * 16 << qdiv
            let dc      = residual.chromaDc.buffer + plane64 * 4
            if not planeAc
            {
                lossyOptimizeChromaDc(dc, dcScale)
            }

            anyAc = anyAc or planeAc
            for index in 4_u64
            {
                inverse[index] = dc[index]
                anyDc = anyDc or dc[index] != 0
            }

            hadamard2x2(inverse.buffer)
            for block in 4_u64
            {
                let dcValue = (cast(s64, inverse[block]) * dcScale) >> 5
                scaled[(plane64 * 4 + block) * 16] = cast(s16, Math.clamp(dcValue, -32768, 32767))
            }
        }

        residual.cbpChroma = anyAc ? 2 : (anyDc ? 1 : 0)
        if not residual.cbpChroma
        {
            return
        }

        for plane in 2_u32
        {
            let pixels = frame.pixChroma(plane, cast(s32, mbX) * 8, cast(s32, mbY) * 8)
            for block in 4_u64
            {
                let at = cast(u64, plane) * 4 + block
                if not scaled[at * 16] and not residual.chromaCount[at]
                {
                    continue
                }

                addIdct4x4(pixels + (block >> 1) * 4 * stride + (block & 1) * 4, stride, scaled.buffer + at * 16)
            }
        }
    }
}

// ---------------------------------------------------------------------------------------------
// Residual syntax
// ---------------------------------------------------------------------------------------------

impl LossyCoder
{
    mtd const lumaCountAt(mbX, mbY, bx, by: u32)->u32 => .nonZero[.mbIndex(mbX, mbY) * 16 + by * 4 + bx]

    // Returns the CAVLC context of a luma block: the mean count of its left and top neighbours.
    mtd const lumaContext(mbX, mbY, bx, by, firstRow: u32)->u32
    {
        let hasLeft = bx > 0 or mbX > 0
        let hasTop  = by > 0 or mbY > firstRow
        var left    = 0_u32
        var top     = 0_u32
        if bx > 0
        {
            left = .lumaCountAt(mbX, mbY, bx - 1, by)
        }
        else if mbX > 0
        {
            left = .lumaCountAt(mbX - 1, mbY, 3, by)
        }

        if by > 0
        {
            top = .lumaCountAt(mbX, mbY, bx, by - 1)
        }
        else if mbY > firstRow
        {
            top = .lumaCountAt(mbX, mbY - 1, bx, 3)
        }

        return hasLeft and hasTop ? (left + top + 1) / 2 : left + top
    }

    mtd const chromaCountAt(mbX, mbY, plane, bx, by: u32)->u32 => .chromaNonZero[.mbIndex(mbX, mbY) * 8 + plane * 4 + by * 2 + bx]

    mtd const chromaContext(mbX, mbY, plane, bx, by, firstRow: u32)->u32
    {
        let hasLeft = bx > 0 or mbX > 0
        let hasTop  = by > 0 or mbY > firstRow
        var left    = 0_u32
        var top     = 0_u32
        if bx > 0
        {
            left = .chromaCountAt(mbX, mbY, plane, bx - 1, by)
        }
        else if mbX > 0
        {
            left = .chromaCountAt(mbX - 1, mbY, plane, 1, by)
        }

        if by > 0
        {
            top = .chromaCountAt(mbX, mbY, plane, bx, by - 1)
        }
        else if mbY > firstRow
        {
            top = .chromaCountAt(mbX, mbY - 1, plane, bx, 1)
        }

        return hasLeft and hasTop ? (left + top + 1) / 2 : left + top
    }

    // Writes the luma blocks the coded block pattern announces, each with its own DC.
    // Reports whether CAVLC could express every level.
    mtd writeLumaBlocks(bits: *EncoderBits, mbX, mbY, firstRow: u32, residual: *LossyResidual)->bool
    {
        var fits = true
        for index in 16_u32
        {
            let bx    = cast(u32, LossyBlockColumn[index])
            let by    = cast(u32, LossyBlockRow[index])
            let block = cast(u64, by * 4 + bx)
            let at    = .mbIndex(mbX, mbY) * 16 + block
            if residual.cbpLuma & (1_u32 << (index >> 2)) == 0
            {
                .nonZero[at] = 0
                continue
            }

            fits         = bits.residual4(residual.luma.buffer + block * 16, .lumaContext(mbX, mbY, bx, by, firstRow)) and fits
            .nonZero[at] = residual.lumaCount[block]
        }

        return fits
    }

    // Writes the DC block of an Intra_16x16 macroblock, then its AC blocks when any is coded.
    // Reports whether CAVLC could express every level.
    mtd writeLuma16(bits: *EncoderBits, mbX, mbY, firstRow: u32, residual: *LossyResidual)->bool
    {
        var fits = bits.residual4(residual.lumaDc.buffer, .lumaContext(mbX, mbY, 0, 0, firstRow))
        for index in 16_u32
        {
            let bx    = cast(u32, LossyBlockColumn[index])
            let by    = cast(u32, LossyBlockRow[index])
            let block = cast(u64, by * 4 + bx)
            let at    = .mbIndex(mbX, mbY) * 16 + block
            if not residual.cbpLuma
            {
                .nonZero[at] = 0
                continue
            }

            fits         = bits.residual15(residual.luma.buffer + block * 16 + 1, .lumaContext(mbX, mbY, bx, by, firstRow)) and fits
            .nonZero[at] = residual.lumaCount[block]
        }

        return fits
    }

    // Writes the chroma levels and reports whether CAVLC could express every one of them.
    mtd writeChroma(bits: *EncoderBits, mbX, mbY, firstRow: u32, residual: *LossyResidual)->bool
    {
        if not residual.cbpChroma
        {
            return true
        }

        var fits = true
        for plane in 2_u64
        {
            fits = bits.chromaDc(residual.chromaDc.buffer + plane * 4) and fits
        }

        if residual.cbpChroma < 2
        {
            return fits
        }

        for plane in 2_u32
        {
            for block in 4_u32
            {
                let at = cast(u64, plane * 4 + block)
                fits = bits.residual15(residual.chromaAc.buffer + at * 16 + 1, .chromaContext(mbX, mbY, plane, block & 1, block >> 1, firstRow)) and fits
                .chromaNonZero[.mbIndex(mbX, mbY) * 8 + at] = residual.chromaCount[at]
            }
        }

        return fits
    }

    // Replaces the macroblock written since `start` by its raw source samples. Coarse quantizers
    // never need this; a fine one meets levels CAVLC has no code for in this profile, and noise
    // that costs more coded than stored. `mbType` is the raw type in the numbering of the slice.
    mtd writeRawMb(bits: *EncoderBits, start: EncoderBitsMark, mbX, mbY, mbType: u32)
    {
        bits.rewind(start)
        bits.unsigned(mbType)
        bits.alignZero()

        let frame  = .current()
        let source = .sourceY.storage() + cast(u64, mbY) * 16 * .lumaStride() + cast(u64, mbX) * 16
        let target = frame.pixLuma(cast(s32, mbX) * 16, cast(s32, mbY) * 16)
        for row in 16_u64
        {
            let line = source + row * .lumaStride()
            Memory.copy(target + row * frame.strideLuma, line, 16)
            bits.alignedBytes(Swag.makeSlice(line, 16))
        }

        for plane in 2_u32
        {
            let chroma = (plane == 0 ? .sourceU.storage() : .sourceV.storage()) + cast(u64, mbY) * 8 * .chromaStride() + cast(u64, mbX) * 8
            let into   = frame.pixChroma(plane, cast(s32, mbX) * 8, cast(s32, mbY) * 8)
            for row in 8_u64
            {
                let line = chroma + row * .chromaStride()
                Memory.copy(into + row * frame.strideChroma, line, 8)
                bits.alignedBytes(Swag.makeSlice(line, 8))
            }
        }

        let index = .mbIndex(mbX, mbY)
        let mb    = ref .mbs[index]
        mb.mvX   = 0
        mb.mvY   = 0
        mb.inter = false
        mb.qp    = 0
        Memory.set(mb.modes.buffer, cast(u8, IntraDc), 16)
        Memory.set(.nonZero.storage() + index * 16, 16, 16)
        Memory.set(.chromaNonZero.storage() + index * 8, 16, 8)
    }
}

// ---------------------------------------------------------------------------------------------
// Deblocking
// ---------------------------------------------------------------------------------------------

// Filter thresholds of one edge, from the mean quantizer of the macroblocks on its two sides.
struct LossyEdgeLevel
{
    luma:        s32
    lumaAlpha:   s32
    lumaBeta:    s32
    chroma:      s32
    chromaAlpha: s32
    chromaBeta:  s32
}

impl LossyEdgeLevel
{
    func between(p, q: *const LossyMb)->LossyEdgeLevel
    {
        let luma   = (cast(u64, p.qp) + q.qp + 1) >> 1
        let chroma = (cast(u64, ChromaQp[p.qp]) + ChromaQp[q.qp] + 1) >> 1
        return {cast(s32, luma), cast(s32, DeblockAlpha[luma]), cast(s32, DeblockBeta[luma]),
                cast(s32, chroma), cast(s32, DeblockAlpha[chroma]), cast(s32, DeblockBeta[chroma])}
    }
}

impl LossyCoder
{
    // Returns the filter strength of the edge between two luma 4x4 blocks, section 8.7.2.1.
    mtd const edgeStrength(p, q: *const LossyMb, pCount, qCount: u8, mbEdge: bool)->u32
    {
        if not p.inter or not q.inter
        {
            return mbEdge ? 4 : 3
        }

        if pCount or qCount
        {
            return 2
        }

        if Math.abs(cast(s32, p.mvX) - cast(s32, q.mvX)) >= 4 or Math.abs(cast(s32, p.mvY) - cast(s32, q.mvY)) >= 4
        {
            return 1
        }

        return 0
    }

    // Smooths the block edges of one macroblock in place: the vertical ones, then the horizontal
    // ones, never across the first row of the slice.
    mtd deblockMb(mbX, mbY, firstRow: u32)
    {
        let frame  = .current()
        let index  = .mbIndex(mbX, mbY)
        let mb     = ref .mbs[index]
        let counts = .nonZero.storage() + index * 16
        let x      = cast(s32, mbX) * 16
        let y      = cast(s32, mbY) * 16

        for edge in 4_u32
        {
            if edge == 0 and mbX == 0
            {
                continue
            }

            let other       = edge == 0 ? ref .mbs[index - 1] : mb
            let level       = LossyEdgeLevel.between(other, mb)
            let otherCounts = edge == 0 ? .nonZero.storage() + (index - 1) * 16 : counts
            var strengths: EdgeStrength
            var filtered    = false
            for row in 4_u32
            {
                let q = counts[row * 4 + edge]
                let p = edge == 0 ? otherCounts[row * 4 + 3] : otherCounts[row * 4 + edge - 1]
                strengths.bs[row] = .edgeStrength(other, mb, p, q, edge == 0)
                filtered = filtered or strengths.bs[row] != 0
            }

            if not filtered
            {
                continue
            }

            if level.lumaAlpha and level.lumaBeta
            {
                filterLumaVertical(frame.pixLuma(x + cast(s32, edge) * 4, y), frame.strideLuma, ref strengths, level.luma, level.lumaAlpha, level.lumaBeta)
            }

            if (edge == 0 or edge == 2) and level.chromaAlpha and level.chromaBeta
            {
                let weak = strengths.bs[0] < 4 and
                           strengths.bs[1] < 4 and
                           strengths.bs[2] < 4 and
                           strengths.bs[3] < 4
                for plane in 2_u32
                {
                    let pix = frame.pixChroma(plane, x / 2 + cast(s32, edge) * 2, y / 2)
                    if weak
                    {
                        filterChromaWeakVertical(pix, frame.strideChroma, ref strengths, level.chroma, level.chromaAlpha, level.chromaBeta)
                    }
                    else
                    {
                        filterChromaStrongVertical(pix, frame.strideChroma, ref strengths, level.chroma, level.chromaAlpha, level.chromaBeta)
                    }
                }
            }
        }

        for edge in 4_u32
        {
            if edge == 0 and mbY == firstRow
            {
                continue
            }

            let above       = edge == 0 ? index - .mbWidth : index
            let other       = edge == 0 ? ref .mbs[above] : mb
            let level       = LossyEdgeLevel.between(other, mb)
            let otherCounts = edge == 0 ? .nonZero.storage() + above * 16 : counts
            var strengths: EdgeStrength
            var filtered    = false
            for column in 4_u32
            {
                let q = counts[edge * 4 + column]
                let p = edge == 0 ? otherCounts[12 + column] : otherCounts[(edge - 1) * 4 + column]
                strengths.bs[column] = .edgeStrength(other, mb, p, q, edge == 0)
                filtered = filtered or strengths.bs[column] != 0
            }

            if not filtered
            {
                continue
            }

            let weak = strengths.bs[0] < 4 and
                       strengths.bs[1] < 4 and
                       strengths.bs[2] < 4 and
                       strengths.bs[3] < 4
            if level.lumaAlpha and level.lumaBeta
            {
                let pix = frame.pixLuma(x, y + cast(s32, edge) * 4)
                if weak
                {
                    filterLumaWeakHorizontal(pix, frame.strideLuma, ref strengths, level.luma, level.lumaAlpha, level.lumaBeta)
                }
                else
                {
                    filterLumaStrongHorizontal(pix, frame.strideLuma, ref strengths, level.luma, level.lumaAlpha, level.lumaBeta)
                }
            }

            if (edge == 0 or edge == 2) and level.chromaAlpha and level.chromaBeta
            {
                for plane in 2_u32
                {
                    let pix = frame.pixChroma(plane, x / 2, y / 2 + cast(s32, edge) * 2)
                    if weak
                    {
                        filterChromaWeakHorizontal(pix, frame.strideChroma, ref strengths, level.chroma, level.chromaAlpha, level.chromaBeta)
                    }
                    else
                    {
                        filterChromaStrongHorizontal(pix, frame.strideChroma, ref strengths, level.chroma, level.chromaAlpha, level.chromaBeta)
                    }
                }
            }
        }
    }
}

// ---------------------------------------------------------------------------------------------
// Intra prediction
// ---------------------------------------------------------------------------------------------

// Sum of absolute differences of a 16-wide block.
func lossySad16(a: [*] const u8, aStride: u64, b: [*] const u8, bStride: u64, rows: u64)->u32
{
    var lanes: Simd.U64x2
    for row in rows
    {
        lanes += Swag.vecSumAbsDiff(Simd.load(a + row * aStride), Simd.load(b + row * bStride))
    }

    return cast(u32, Swag.vecReduceAdd(lanes))
}

// Exact SAD below a strict winner bound, or the bound itself when this candidate cannot win.
func lossySad16Below(a: [*] const u8, aStride: u64, b: [*] const u8, bStride: u64, rows: u64, bound: u32)->u32
{
    // Try the first row alone so a poor match can still stop after one vector load per block.
    var sum = Simd.sumAbsoluteDifferences(Simd.load(a), Simd.load(b))
    if sum >= bound
    {
        return bound
    }

    let aStep = 2 * aStride
    let bStep = 2 * bStride
    var aRow  = a + aStride
    var bRow  = b + bStride
    for (rows - 1) / 2
    {
        let diff0 = Swag.vecSumAbsDiff(Simd.load(aRow), Simd.load(bRow))
        let diff1 = Swag.vecSumAbsDiff(Simd.load(aRow + aStride), Simd.load(bRow + bStride))
        sum += cast(u32, Swag.vecReduceAdd(diff0 + diff1))
        if sum >= bound
        {
            return bound
        }

        aRow += aStep
        bRow += bStep
    }

    if rows % 2 == 0
    {
        sum += Simd.sumAbsoluteDifferences(Simd.load(aRow), Simd.load(bRow))
    }

    return Math.min(sum, bound)
}

// Sum of the absolute Hadamard coefficients of the difference of two 16x16 blocks, halved. It
// follows the bits a residual costs once transformed far closer than a plain difference does: a
// shift of brightness lands in one coefficient per block, and noise spreads over all of them.
func lossySatd16(a: [*] const u8, aStride: u64, b: [*] const u8, bStride: u64)->u32
{
    let ones: Simd.S16x8 = Simd.splat(1_s16)
    let alternate        = cast(Simd.S16x8, [1_s16, -1, 1, -1, 1, -1, 1, -1])
    var sum:  Simd.S32x4
    for band in 4_u64
    {
        // Four rows of differences, eight columns to a vector: the vertical half of the
        // transform is plain lane arithmetic.
        var delta: [8] Simd.S16x8
        for row in 4_u64
        {
            let va = Simd.load(a + (band * 4 + row) * aStride)
            let vb = Simd.load(b + (band * 4 + row) * bStride)
            delta[row]     = cast #bit(Simd.S16x8, Simd.widenLow(va)) - cast #bit(Simd.S16x8, Simd.widenLow(vb))
            delta[4 + row] = cast #bit(Simd.S16x8, Simd.widenHigh(va)) - cast #bit(Simd.S16x8, Simd.widenHigh(vb))
        }

        for half in 2_u64
        {
            let s0 = delta[half * 4] + delta[half * 4 + 1]
            let s1 = delta[half * 4] - delta[half * 4 + 1]
            let s2 = delta[half * 4 + 2] + delta[half * 4 + 3]
            let s3 = delta[half * 4 + 2] - delta[half * 4 + 3]
            let lines: [4] Simd.S16x8 = [s0 + s2, s1 + s3, s0 - s2, s1 - s3]
            for line in 4_u64
            {
                // The horizontal half: pair sums and pair differences, then |x + y| + |x - y|,
                // which is twice the larger of |x| and |y|.
                let sums  = cast #bit(Simd.U32x4, Math.abs(Simd.mulAddPairs(lines[line], ones)))
                let diffs = cast #bit(Simd.U32x4, Math.abs(Simd.mulAddPairs(lines[line], alternate)))
                let even  = cast #bit(Simd.S32x4, Simd.deinterleaveEven(sums, diffs))
                let odd   = cast #bit(Simd.S32x4, Simd.deinterleaveOdd(sums, diffs))
                sum += Math.max(even, odd)
            }
        }
    }

    return cast(u32, Simd.sum(sum))
}

#[Swag.Inline]
private func loadLossy4x4(source: [*] const u8, stride: u64)->Simd.U8x16
{
    var rows: Simd.U32x4
    rows[0] = cast([*] const u32, source)[0]
    rows[1] = cast([*] const u32, source + stride)[0]
    rows[2] = cast([*] const u32, source + stride * 2)[0]
    rows[3] = cast([*] const u32, source + stride * 3)[0]
    return cast #bit(Simd.U8x16, rows)
}

// Puts the sum and difference of two four-sample rows into the two halves of a vector.
#[Swag.Inline]
private func hadamardRowPair(rows: Simd.S16x8)->Simd.S16x8
{
    let bytes       = cast #bit(Simd.U8x16, rows)
    let other       = cast #bit(Simd.S16x8, Simd.align(bytes, bytes, 8))
    let sums        = cast #bit(Simd.U64x2, rows + other)
    let differences = cast #bit(Simd.U64x2, rows - other)
    return cast #bit(Simd.S16x8, Simd.interleaveLow(sums, differences))
}

// The horizontal Hadamard uses pair sums and differences. Each pair of final magnitudes
// sums to twice the larger intermediate magnitude.
#[Swag.Inline]
private func hadamardPairDistance(samples: Simd.S16x8)->Simd.S32x4
{
    const Signs = cast(Simd.S16x8, [1_s16, -1, 1, -1, 1, -1, 1, -1])
    let sums  = cast #bit(Simd.U32x4, Math.abs(Simd.mulAddPairs(samples, Simd.splat(1_s16))))
    let diffs = cast #bit(Simd.U32x4, Math.abs(Simd.mulAddPairs(samples, Signs)))
    let even  = cast #bit(Simd.S32x4, Simd.deinterleaveEven(sums, diffs))
    let odd   = cast #bit(Simd.S32x4, Simd.deinterleaveOdd(sums, diffs))
    return Math.max(even, odd)
}

// Sum of the absolute Hadamard coefficients of the difference of two 4x4 blocks, halved.
#[Swag.Inline]
private func lossySatd4(source, prediction: Simd.U8x16)->u32
{
    let top    = cast #bit(Simd.S16x8, Simd.widenLow(source)) - cast #bit(Simd.S16x8, Simd.widenLow(prediction))
    let bottom = cast #bit(Simd.S16x8, Simd.widenHigh(source)) - cast #bit(Simd.S16x8, Simd.widenHigh(prediction))
    let even   = hadamardPairDistance(hadamardRowPair(top + bottom))
    let odd    = hadamardPairDistance(hadamardRowPair(top - bottom))
    return cast(u32, Simd.sum(even + odd))
}

// Sum of absolute differences of a block narrower than a vector.
func lossySadSmall(a: [*] const u8, aStride: u64, b: [*] const u8, bStride: u64, width, rows: u64)->u32
{
    var sum = 0_u32
    for row in rows
    {
        let lineA = a + row * aStride
        let lineB = b + row * bStride
        for column in width
        {
            sum += cast(u32, Math.abs(cast(s32, lineA[column]) - cast(s32, lineB[column])))
        }
    }

    return sum
}

func lossySadSmallBelow(a: [*] const u8, aStride: u64, b: [*] const u8, bStride: u64, width, rows: u64, bound: u32)->u32
{
    var sum = 0_u32
    for row in rows
    {
        let lineA = a + row * aStride
        let lineB = b + row * bStride
        for column in width
        {
            sum += cast(u32, Math.abs(cast(s32, lineA[column]) - cast(s32, lineB[column])))
            if sum >= bound
            {
                return bound
            }
        }
    }

    return sum
}

impl LossyCoder
{
    // Predicts the luma of a macroblock in each Intra_16x16 mode its neighbours allow and leaves
    // the closest in the current picture. Returns its transformed distance to the source.
    mtd predictLuma16(mbX, mbY, firstRow: u32, bestMode: *u32)->u32
    {
        let frame   = .current()
        let pixels  = frame.pixLuma(cast(s32, mbX) * 16, cast(s32, mbY) * 16)
        let source  = .sourceY.storage() + cast(u64, mbY) * 16 * .lumaStride() + cast(u64, mbX) * 16
        let hasLeft = mbX > 0
        let hasTop  = mbY > firstRow
        var best    = Swag.U32.Max
        var last    = Intra16Dc
        deref bestMode = Intra16Dc
        for mode in [Intra16Dc, Intra16Vertical, Intra16Horizontal, Intra16Plane]
        {
            if (mode == Intra16Vertical and not hasTop) or
               (mode == Intra16Horizontal and not hasLeft) or
               (mode == Intra16Plane and not (hasTop and hasLeft))
            {
                continue
            }

            intraPredict16x16(mode, pixels, frame.strideLuma, hasLeft, hasTop)
            last = mode
            let distance = lossySatd16(source, .lumaStride(), pixels, frame.strideLuma)
            if distance < best
            {
                best = distance
                deref bestMode = mode
            }
        }

        if last != deref bestMode
        {
            intraPredict16x16(deref bestMode, pixels, frame.strideLuma, hasLeft, hasTop)
        }

        return best
    }

    // Predicts both chroma planes in the mode closest to the source and returns that mode.
    mtd predictChroma(mbX, mbY, firstRow: u32)->u32
    {
        let frame    = .current()
        let hasLeft  = mbX > 0
        let hasTop   = mbY > firstRow
        let offset   = cast(u64, mbY) * 8 * .chromaStride() + cast(u64, mbX) * 8
        var best     = Swag.U32.Max
        var bestMode = IntraChromaDc
        var last     = IntraChromaDc
        for mode in [IntraChromaDc, IntraChromaHorizontal, IntraChromaVertical, IntraChromaPlane]
        {
            if (mode == IntraChromaHorizontal and not hasLeft) or
               (mode == IntraChromaVertical and not hasTop) or
               (mode == IntraChromaPlane and not (hasTop and hasLeft))
            {
                continue
            }

            var distance = 0_u32
            for plane in 2_u32
            {
                let pixels = frame.pixChroma(plane, cast(s32, mbX) * 8, cast(s32, mbY) * 8)
                intraPredictChroma(mode, pixels, frame.strideChroma, hasLeft, hasTop)
                distance += lossySadSmall((plane == 0 ? .sourceU.storage() : .sourceV.storage()) + offset, .chromaStride(), pixels, frame.strideChroma, 8, 8)
            }

            last = mode
            if distance < best
            {
                best     = distance
                bestMode = mode
            }
        }

        if last != bestMode
        {
            for plane in 2_u32
            {
                intraPredictChroma(bestMode, frame.pixChroma(plane, cast(s32, mbX) * 8, cast(s32, mbY) * 8), frame.strideChroma, hasLeft, hasTop)
            }
        }

        return bestMode
    }

    // Returns the Intra_4x4 mode the syntax expects for a block: the smaller of its left and top
    // neighbours' modes, or DC when either stands outside the slice.
    mtd const predictedMode4(mbX, mbY, bx, by, firstRow: u32)->u32
    {
        if (bx == 0 and mbX == 0) or (by == 0 and mbY == firstRow)
        {
            return IntraDc
        }

        let left = bx > 0 ? .mbs[.mbIndex(mbX, mbY)].modes[by * 4 + bx - 1] : .mbs[.mbIndex(mbX - 1, mbY)].modes[by * 4 + 3]
        let top  = by > 0 ? .mbs[.mbIndex(mbX, mbY)].modes[(by - 1) * 4 + bx] : .mbs[.mbIndex(mbX, mbY - 1)].modes[12 + bx]
        return Math.min(cast(u32, left), cast(u32, top))
    }

    // Codes the luma of a macroblock as sixteen Intra_4x4 blocks, each predicted from the samples
    // already decoded around it. Returns the summed transformed distance of the predictions, mode
    // bits included.
    mtd codeLuma4(mbX, mbY, firstRow: u32, residual: *LossyResidual)->u32
    {
        let frame  = .current()
        let stride = frame.strideLuma
        let origin = frame.pixLuma(cast(s32, mbX) * 16, cast(s32, mbY) * 16)
        let source = .sourceY.storage() + cast(u64, mbY) * 16 * .lumaStride() + cast(u64, mbX) * 16
        let mb     = ref .mbs[.mbIndex(mbX, mbY)]
        var cost   = 0_u32

        residual.cbpLuma = 0
        for index in 16_u32
        {
            let bx        = cast(u32, LossyBlockColumn[index])
            let by        = cast(u32, LossyBlockRow[index])
            let block     = cast(u64, by * 4 + bx)
            let pixels    = origin + cast(u64, by) * 4 * stride + cast(u64, bx) * 4
            let from      = source + cast(u64, by) * 4 * .lumaStride() + cast(u64, bx) * 4
            let hasLeft   = bx > 0 or mbX > 0
            let hasTop    = by > 0 or mbY > firstRow
            let hasCorner = hasLeft and hasTop

            // Within the macroblock the 8x8 groups are scanned in raster order. An odd
            // block row can reach above-right only within its group, from an even column.
            let hasTopRight = by == 0 ? hasTop and (bx < 3 or mbX + 1 < .mbWidth) :
                              bx < 3 and (by & 1 == 0 or bx & 1 == 0)
            let edges = readIntra4Edges(pixels, stride, hasLeft, hasTop, hasCorner, hasTopRight)

            let original = loadLossy4x4(from, .lumaStride())
            let expected = .predictedMode4(mbX, mbY, bx, by, firstRow)
            var best     = Swag.U32.Max
            var bestMode = IntraDc
            var bestSamples: Simd.U8x16
            for mode in 9_u32
            {
                let needsTop  = mode == IntraVertical or mode == IntraDownLeft or mode == IntraVerticalLeft
                let needsLeft = mode == IntraHorizontal or mode == IntraHorizontalUp
                let needsAll  = mode == IntraDownRight or mode == IntraVerticalRight or mode == IntraHorizontalDown
                if (needsTop and not hasTop) or
                   (needsLeft and not hasLeft) or
                   (needsAll and not hasCorner)
                {
                    continue
                }

                let samples  = intra4Samples(mode, hasLeft, hasTop, edges)
                let distance = lossySatd4(original, samples) + cast(u32, .lambda) * (mode == expected ? 1 : 4)
                if distance < best
                {
                    best        = distance
                    bestMode    = mode
                    bestSamples = samples
                }
            }

            storeIntra4x4(pixels, stride, bestSamples)

            mb.modes[block] = cast(u8, bestMode)
            cost += best

            var coefficients: [16] s32
            var scaled:       [16] s16
            lossyForward4x4(from, .lumaStride(), pixels, stride, coefficients.buffer)
            let levels = residual.luma.buffer + block * 16
            residual.lumaCount[block] = cast(u8, lossyQuantize4x4(coefficients.buffer, false, .qp, LossyIntraRounding, levels, scaled.buffer))
            if residual.lumaCount[block]
            {
                residual.cbpLuma |= 1_u32 << (index >> 2)
                addIdct4x4(pixels, stride, scaled.buffer)
            }
        }

        return cost
    }

    // Codes one macroblock without the reference picture, as Intra_4x4 or Intra_16x16 whichever
    // predicts it closer. `inP` says the macroblock stands in a P slice. With `known`, the best
    // Intra_16x16 prediction already stands in the picture, in `knownMode` at `knownCost`.
    mtd encodeIntraMb(bits: *EncoderBits, mbX, mbY, firstRow: u32, inP: bool, known = false, knownMode = 0_u32, knownCost = 0_u32)
    {
        let frame  = .current()
        let pixels = frame.pixLuma(cast(s32, mbX) * 16, cast(s32, mbY) * 16)
        let mb     = ref .mbs[.mbIndex(mbX, mbY)]
        var residual: LossyResidual

        // The whole-block prediction is measured first, unless the caller already left the best
        // one in the picture with its mode and distance.
        var mode16 = knownMode
        var cost16 = knownCost
        if not known
        {
            cost16 = .predictLuma16(mbX, mbY, firstRow, ref mode16)
        }

        cost16 += cast(u32, .lambda) * 2

        // In a predicted picture an intra macroblock is nearly always a smooth area, which one
        // prediction fits: the sixteen small ones are not even tried when it already comes close.
        var use16 = inP and cost16 < LossySmoothCost
        if not use16
        {
            // Sixteen small predictions follow detail a single one cannot; they are kept unless
            // the whole-block prediction comes as close for fewer mode bits.
            let cost4 = .codeLuma4(mbX, mbY, firstRow, ref residual) + cast(u32, .lambda) * LossySmallBlocksBits
            use16 = cost16 <= cost4
            if use16
            {
                intraPredict16x16(mode16, pixels, frame.strideLuma, mbX > 0, mbY > firstRow)
            }
        }

        if use16
        {
            for ref mode in mb.modes
            {
                deref mode = cast(u8, IntraDc)
            }

            .codeLuma16(mbX, mbY, ref residual)
        }

        let chromaMode = .predictChroma(mbX, mbY, firstRow)
        .codeChroma(mbX, mbY, LossyIntraRounding, ref residual)

        mb.mvX   = 0
        mb.mvY   = 0
        mb.inter = false
        mb.coded = true

        let base  = inP ? 5_u32 : 0_u32
        let start = bits.mark()
        var fits: bool
        if use16
        {
            bits.unsigned(base + 1 + mode16 + residual.cbpChroma * 4 + (residual.cbpLuma ? 12_u32 : 0_u32))
            bits.unsigned(chromaMode)
            bits.signed(0)     // mb_qp_delta.
            fits = .writeLuma16(bits, mbX, mbY, firstRow, ref residual)
            fits = .writeChroma(bits, mbX, mbY, firstRow, ref residual) and fits
            if not fits or bits.bitCountSince(start) > LossyRawMbBits
            {
                .writeRawMb(bits, start, mbX, mbY, base + 25)
            }

            return
        }

        bits.unsigned(base)
        for index in 16_u32
        {
            let bx       = cast(u32, LossyBlockColumn[index])
            let by       = cast(u32, LossyBlockRow[index])
            let mode     = cast(u32, mb.modes[by * 4 + bx])
            let expected = .predictedMode4(mbX, mbY, bx, by, firstRow)
            if mode == expected
            {
                bits.bit(1)
            }
            else
            {
                bits.bit(0)
                bits.bits(mode < expected ? mode : mode - 1, 3)
            }
        }

        bits.unsigned(chromaMode)
        let pattern = residual.cbpLuma | (residual.cbpChroma << 4)
        bits.unsigned(cast(u32, .intraCbpCode[pattern]))
        if pattern
        {
            bits.signed(0)     // mb_qp_delta.
        }

        fits = .writeLumaBlocks(bits, mbX, mbY, firstRow, ref residual)
        fits = .writeChroma(bits, mbX, mbY, firstRow, ref residual) and fits
        if not fits or bits.bitCountSince(start) > LossyRawMbBits
        {
            .writeRawMb(bits, start, mbX, mbY, base + 25)
        }
    }
}

// ---------------------------------------------------------------------------------------------
// Inter prediction
// ---------------------------------------------------------------------------------------------

// A motion vector in quarter samples.
struct LossyVector
{
    x: s32
    y: s32
}

struct LossyRegionResult
{
    vector:         LossyVector
    fullyUnchanged: bool
}

struct LossyMotionWorkspace
{
    profile:       Array!{s32}
    before:        Array!{s32}
    columns:       Array!{u16}
    columnsBefore: Array!{u16}
}

// Returns the bit count of a signed Exp-Golomb code.
#[Swag.Inline]
func lossySignedBits(value: s32)->s32
{
    let code = cast(u32, value > 0 ? value * 2 - 1 : -value * 2) + 1
    return 63 - 2 * cast(s32, Swag.leadingZeros(code))
}

impl LossyCoder
{
    // Returns the motion a neighbour offers for prediction; nothing outside the slice.
    mtd const neighbourMotion(mbX, mbY: s32, firstRow: u32, inter: *bool)->LossyVector
    {
        deref inter = false
        if mbX < 0 or mbX >= cast(s32, .mbWidth) or mbY < cast(s32, firstRow)
        {
            return {}
        }

        let mb = ref .mbs[.mbIndex(cast(u32, mbX), cast(u32, mbY))]
        deref inter = mb.inter
        return {mb.mvX, mb.mvY}
    }

    // Section 8.4.1.3: the 16x16 vector predicted from the left, top and top-right neighbours.
    mtd const predictMotion(mbX, mbY, firstRow: u32)->LossyVector
    {
        let x = cast(s32, mbX)
        let y = cast(s32, mbY)
        var interA, interB, interC: bool
        let a = .neighbourMotion(x - 1, y, firstRow, ref interA)
        let b = .neighbourMotion(x, y - 1, firstRow, ref interB)

        // The top-right macroblock gives way to the top-left one where the picture ends.
        var c        = .neighbourMotion(x + 1, y - 1, firstRow, ref interC)
        let hasRight = mbY > firstRow and x + 1 < cast(s32, .mbWidth)
        if not hasRight
        {
            c = .neighbourMotion(x - 1, y - 1, firstRow, ref interC)
        }

        let availableB = mbY > firstRow
        let availableC = mbY > firstRow and (hasRight or x > 0)
        if x > 0 and not availableB and not availableC
        {
            return a
        }

        if interA and not interB and not interC
        {
            return a
        }

        if interB and not interA and not interC
        {
            return b
        }

        if interC and not interA and not interB
        {
            return c
        }

        return {Math.max(Math.min(a.x, b.x), Math.min(Math.max(a.x, b.x), c.x)),
                Math.max(Math.min(a.y, b.y), Math.min(Math.max(a.y, b.y), c.y))}
    }

    // Section 8.4.1.1: the vector a skipped macroblock takes without a single bit.
    mtd const skipMotion(mbX, mbY, firstRow: u32, predicted: LossyVector)->LossyVector
    {
        if mbX == 0 or mbY == firstRow
        {
            return {}
        }

        let left = ref .mbs[.mbIndex(mbX - 1, mbY)]
        let top  = ref .mbs[.mbIndex(mbX, mbY - 1)]
        if (left.inter and left.mvX == 0 and left.mvY == 0) or (top.inter and top.mvY == 0 and top.mvX == 0)
        {
            return {}
        }

        return predicted
    }

    // Returns the distance of the source macroblock to the reference displaced by `vector`.
    // An edge macroblock is measured over the samples the picture shows: what pads it to a whole
    // block is nobody's to match.
    mtd blockDistance(mbX, mbY: u32, vector: LossyVector, scratch: [*] u8)->u32
    {
        let source  = .sourceY.storage() + cast(u64, mbY) * 16 * .lumaStride() + cast(u64, mbX) * 16
        let x       = cast(s32, mbX) * 16 + (vector.x >> 2)
        let y       = cast(s32, mbY) * 16 + (vector.y >> 2)
        let frame   = .reference()
        let columns = cast(u64, Math.min(.width - cast(s32, mbX) * 16, 16))
        let rows    = cast(u64, Math.min(.height - cast(s32, mbY) * 16, 16))
        let whole   = vector.x & 3 == 0 and vector.y & 3 == 0
        if not whole
        {
            mcLuma(scratch, 16, frame, 0, x, y, vector.x & 3, vector.y & 3, 16, 16)
        }

        let other  = whole ? cast([*] const u8, frame.pixLuma(x, y)) : cast([*] const u8, scratch)
        let stride = whole ? frame.strideLuma : 16_u64
        if columns == 16
        {
            return lossySad16(source, .lumaStride(), other, stride, rows)
        }

        return lossySadSmall(source, .lumaStride(), other, stride, columns, rows)
    }

    mtd blockDistanceBelow(mbX, mbY: u32, vector: LossyVector, scratch: [*] u8, bound: u32)->u32
    {
        if bound == 0
        {
            return 0
        }

        let source  = .sourceY.storage() + cast(u64, mbY) * 16 * .lumaStride() + cast(u64, mbX) * 16
        let x       = cast(s32, mbX) * 16 + (vector.x >> 2)
        let y       = cast(s32, mbY) * 16 + (vector.y >> 2)
        let frame   = .reference()
        let columns = cast(u64, Math.min(.width - cast(s32, mbX) * 16, 16))
        let rows    = cast(u64, Math.min(.height - cast(s32, mbY) * 16, 16))
        let whole   = vector.x & 3 == 0 and vector.y & 3 == 0
        if not whole
        {
            mcLuma(scratch, 16, frame, 0, x, y, vector.x & 3, vector.y & 3, 16, 16)
        }

        let other  = whole ? cast([*] const u8, frame.pixLuma(x, y)) : cast([*] const u8, scratch)
        let stride = whole ? frame.strideLuma : 16_u64
        if columns == 16
        {
            return lossySad16Below(source, .lumaStride(), other, stride, rows, bound)
        }

        return lossySadSmallBelow(source, .lumaStride(), other, stride, columns, rows, bound)
    }

    mtd const vectorCost(vector, predicted: LossyVector)->u32
    {
        return cast(u32, .lambda * (lossySignedBits(vector.x - predicted.x) + lossySignedBits(vector.y - predicted.y)))
    }

    // Estimates the translation of one region of a slice since the previous picture, in whole
    // samples, from the sums of its rows and then of its columns. The estimate is only a
    // candidate: the search measures it like any other, so a wrong one costs one comparison.
    mtd const regionMotion(firstRow, lastRow: u32, region: u64, workspace: *LossyMotionWorkspace)->LossyRegionResult
    {
        if not .hasPrior
        {
            return {{}, false}
        }

        // Side of the cells a row or a column is summed in. One sum per whole row says little
        // about fine detail; a few sums along it tell two rows apart.
        const Cell = 32_s64

        let stride  = .lumaStride()
        let total   = cast(s64, stride)
        let height  = cast(s64, .mbHeight) * 16
        let left    = cast(s64, region * LossyRegionWidth)
        let width   = cast(s64, Math.min(LossyRegionWidth, stride - region * LossyRegionWidth))
        let top     = cast(s64, firstRow) * 16
        let rows    = cast(s64, lastRow - firstRow) * 16
        let range   = cast(s64, LossySearchRange)
        let current = .sourceY.storage()
        let prior   = .priorY.storage()

        var unchanged = true
        for row in rows where unchanged
        {
            let offset = cast(u64, top + row) * stride + cast(u64, left)
            if Memory.compare(current + offset, prior + offset, cast(u64, width)) != 0
            {
                unchanged = false
            }
        }

        if unchanged
        {
            let chromaStride = .chromaStride()
            let chromaLeft   = cast(u64, left / 2)
            let chromaTop    = cast(u64, top / 2)
            let chromaWidth  = cast(u64, width / 2)
            let chromaRows   = cast(u64, rows / 2)
            let currentU     = .sourceU.storage()
            let currentV     = .sourceV.storage()
            let priorU       = .priorU.storage()
            let priorV       = .priorV.storage()

            for row in chromaRows where unchanged
            {
                let offset = (chromaTop + row) * chromaStride + chromaLeft
                if Memory.compare(currentU + offset, priorU + offset, chromaWidth) != 0 or
                   Memory.compare(currentV + offset, priorV + offset, chromaWidth) != 0
                {
                    unchanged = false
                }
            }

            return {{}, unchanged}
        }

        // Row profiles: the sums of each row of the region, cell by cell, here and in the rows
        // of the previous picture a shift can reach.
        let cellsX = (width + Cell - 1) / Cell

        func rowCells(plane: [*] const u8, stride: u64, x, y, width: s64, cells: [*] s32)
        {
            var zero: Simd.U8x16
            let line   = plane + cast(u64, y) * stride + cast(u64, x)
            let groups = cast(u64, width) / 32
            for group in groups
            {
                let low  = Swag.vecSumAbsDiff(Simd.load(line + group * 32), zero)
                let high = Swag.vecSumAbsDiff(Simd.load(line + group * 32 + 16), zero)
                cells[group] = cast(s32, Swag.vecReduceAdd(low + high))
            }

            if width % 32
            {
                cells[groups] = cast(s32, Simd.sumAbsoluteDifferences(Simd.load(line + groups * 32), zero))
            }
        }

        workspace.profile.resize(cast(u64, rows * cellsX))
        workspace.before.resize(cast(u64, (rows + 2 * range) * cellsX))
        Memory.clear(workspace.before.storage(), workspace.before.count * #sizeof(s32))
        for row in rows
        {
            rowCells(current, stride, left, top + row, width, workspace.profile.storage() + cast(u64, row * cellsX))
        }

        for row in rows + 2 * range
        {
            let y = top - range + row
            if y >= 0 and y < height
            {
                rowCells(prior, stride, left, y, width, workspace.before.storage() + cast(u64, row * cellsX))
            }
        }

        var bestY     = 0_s64
        var bestScore = Swag.S64.Max
        for shift in -range to range
        {
            // Rows the shift takes outside the picture have nothing to be compared with; the
            // others must still be most of the region, and their score is scaled to all of it.
            var score = 0_s64
            var lanes: Simd.S32x4
            var valid = 0_s64
            for pair in rows / 2
            {
                let row = pair * 2
                let y   = top + row + shift
                if y < 0 or y >= height
                {
                    continue
                }

                let here   = workspace.profile.storage() + cast(u64, row * cellsX)
                let there  = workspace.before.storage() + cast(u64, (row + range + shift) * cellsX)
                let groups = cast(u64, cellsX) / 4
                for group in groups
                {
                    lanes += Math.abs(Simd.load(here + group * 4) - Simd.load(there + group * 4))
                }

                for cell in groups * 4 until cast(u64, cellsX)
                {
                    score += cast(s64, Math.abs(here[cell] - there[cell]))
                }

                valid += 1
            }

            if valid * 4 < rows
            {
                continue
            }

            score = (score + Simd.sumWide(lanes)) * rows / valid

            // Between equal scores the shorter vector wins, and no motion wins over all.
            if score < bestScore or (score == bestScore and Math.abs(shift) < Math.abs(bestY))
            {
                bestScore = score
                bestY     = shift
            }
        }

        if bestScore == 0 and bestY == 0
        {
            return {{}, false}
        }

        // Column profiles over the rows the vertical shift pairs up, in cells of rows. Each
        // cell sums at most eight samples per column, which fits in a 16-bit word.
        func addColumns(columns: [*] u16, line: [*] const u8, count: u64)
        {
            for offset in count / 16
            {
                let at      = offset * 16
                let samples = Simd.load(line + at)
                Simd.store(columns + at, Simd.load(columns + at) + Simd.widenLow(samples))
                Simd.store(columns + at + 8, Simd.load(columns + at + 8) + Simd.widenHigh(samples))
            }
        }

        let cellsY      = (rows + Cell - 1) / Cell
        let beforeWidth = width + 2 * range
        let beforeLeft  = Math.max(0, left - range)
        let beforeRight = Math.min(total, left + width + range)
        let beforeStart = beforeLeft - left + range
        let beforeCount = cast(u64, beforeRight - beforeLeft)
        workspace.columns.resize(cast(u64, width * cellsY))
        workspace.columnsBefore.resize(cast(u64, beforeWidth * cellsY))
        Memory.clear(workspace.columns.storage(), workspace.columns.count * #sizeof(u16))
        Memory.clear(workspace.columnsBefore.storage(), workspace.columnsBefore.count * #sizeof(u16))
        for sample in rows / 4
        {
            // One row in four tells the columns apart as well as all of them.
            let row = sample * 4
            let y   = top + row + bestY
            if y < 0 or y >= height
            {
                continue
            }

            let cell       = row / Cell
            let line       = current + cast(u64, top + row) * stride + cast(u64, left)
            let lineBefore = prior + cast(u64, y) * stride + cast(u64, beforeLeft)
            addColumns(workspace.columns.storage() + cast(u64, cell * width), line, cast(u64, width))
            addColumns(workspace.columnsBefore.storage() + cast(u64, cell * beforeWidth + beforeStart), lineBefore, beforeCount)
        }

        var bestX = 0_s64
        bestScore = Swag.S64.Max
        let mask = Simd.splat(0xFFFF_u32)
        for shift in -range to range
        {
            // Keep the even columns whose shifted coordinates are inside the picture.
            let first = Math.max(0, 1 - left - shift) / 2
            let end   = Math.min(width / 2, (total - left - shift + 1) / 2)
            let valid = end - first
            if valid * 4 < width
            {
                continue
            }

            var lanes: Simd.S32x4
            var score = 0_s64

            // The eighth word of each load is unused. Leave the last sample for the scalar tail
            // so a vector never reads beyond the final valid column.
            let groups = (valid - 1) / 4
            for cell in cellsY
            {
                let here  = workspace.columns.storage() + cast(u64, cell * width + first * 2)
                let there = workspace.columnsBefore.storage() + cast(u64, cell * beforeWidth + first * 2 + range + shift)
                for group in groups
                {
                    // Select every other column from each eight-word load, keeping four sums.
                    let column = cast(u64, group * 8)
                    let a      = cast #bit(Simd.U32x4, Simd.load(here + column)) & mask
                    let b      = cast #bit(Simd.U32x4, Simd.load(there + column)) & mask
                    lanes += Math.abs(cast #bit(Simd.S32x4, a) - cast #bit(Simd.S32x4, b))
                }

                for pair in groups * 4 until valid
                {
                    let column = cast(u64, pair * 2)
                    score += cast(s64, Math.abs(cast(s32, here[column]) - cast(s32, there[column])))
                }
            }

            score = (score + Simd.sumWide(lanes)) * width / valid
            if score < bestScore or (score == bestScore and Math.abs(shift) < Math.abs(bestX))
            {
                bestScore = score
                bestX     = shift
            }
        }

        return {{cast(s32, bestX) * 4, cast(s32, bestY) * 4}, false}
    }

    // Keeps a vector inside the samples the reference picture carries around itself.
    mtd const clampVector(mbX, mbY: u32, vector: LossyVector)->LossyVector
    {
        let x    = cast(s32, mbX) * 16
        let y    = cast(s32, mbY) * 16
        let minX = Math.max(-LossySearchRange, -x - 16) * 4
        let maxX = Math.min(LossySearchRange, cast(s32, .mbWidth) * 16 - x) * 4
        let minY = Math.max(-LossySearchRange, -y - 16) * 4
        let maxY = Math.min(LossySearchRange, cast(s32, .mbHeight) * 16 - y) * 4
        return {Math.clamp(vector.x, minX, maxX), Math.clamp(vector.y, minY, maxY)}
    }

    // Searches the reference picture for the closest 16x16 block: whole samples first, from the
    // vectors its neighbours suggest, then half and quarter samples around the best.
    mtd searchMotion(mbX, mbY, firstRow: u32, predicted, skip, region: LossyVector, bestCost: *u32)->LossyVector
    {
        var scratch: [16 * 16] u8
        var best = LossyVector{}
        var cost = Swag.U32.Max

        // A block the skip vector already predicts within the noise the quantizer discards needs
        // no search: its residual vanishes and it costs no bit at all.
        let quiet   = cast(u32, 96 + .lambda * 24)
        let resting = .blockDistance(mbX, mbY, {}, scratch.buffer)
        let skipped = .clampVector(mbX, mbY, skip)
        if skipped.x == skip.x and skipped.y == skip.y
        {
            // A block at rest stays at rest even when its neighbours drag the skip vector along.
            let trial = skip.x == 0 and skip.y == 0 ? resting : .blockDistance(mbX, mbY, skip, scratch.buffer)
            if trial < quiet and trial <= resting
            {
                deref bestCost = trial
                return skip
            }
        }

        func whole(vector: LossyVector)->LossyVector => {(vector.x + 2) & ~3, (vector.y + 2) & ~3}

        // Candidates: no motion, the predicted and skip vectors, the neighbours, and what this
        // macroblock did in the previous picture.
        var candidates: [9] LossyVector
        var count = 0_u64
        candidates[count] = {}
        count             += 1
        candidates[count] = region
        count             += 1
        candidates[count] = whole(predicted)
        count             += 1
        candidates[count] = whole(skip)
        count             += 1
        var inter: bool
        const Neighbours: [3, 2] s32 = [[-1, 0], [0, -1], [1, -1]]
        for side in 3_u64
        {
            let neighbour = .neighbourMotion(cast(s32, mbX) + Neighbours[side, 0], cast(s32, mbY) + Neighbours[side, 1], firstRow, ref inter)
            if inter
            {
                candidates[count] = whole(neighbour)
                count += 1
            }
        }

        let index = .mbIndex(mbX, mbY)
        candidates[count] = whole({.priorMotion[index * 2], .priorMotion[index * 2 + 1]})
        count += 1

        for candidate in count
        {
            let vector = .clampVector(mbX, mbY, candidates[candidate])
            var seen   = false
            for earlier in candidate where candidates[earlier].x == vector.x and candidates[earlier].y == vector.y
            {
                seen = true
            }

            candidates[candidate] = vector
            if seen
            {
                continue
            }

            let penalty = .vectorCost(vector, predicted)
            if penalty < cost
            {
                let distance = .blockDistanceBelow(mbX, mbY, vector, scratch.buffer, cost - penalty)
                let trial    = distance + penalty
                if trial < cost
                {
                    cost = trial
                    best = vector
                }
            }
        }

        // A block nothing explains so far may have jumped: a list scrolled by a few lines or a
        // window dragged by a round step lands far from every neighbour's vector, on detail too
        // fine for a search that walks downhill. The usual jumps are simply tried.
        if cost >= quiet * 4
        {
            const Jumps: [24, 2] s32 = [
                [0, -2], [0, 2], [0, -4], [0, 4], [0, -8], [0, 8], [0, -16], [0, 16],
                [0, -32], [0, 32], [0, -48], [0, 48], [0, -64], [0, 64],
                [-16, 0], [16, 0], [-32, 0], [32, 0], [-64, 0], [64, 0],
                [-16, -16], [16, 16], [-16, 16], [16, -16]]
            for jump in 24_u64
            {
                let vector  = .clampVector(mbX, mbY, {Jumps[jump, 0] * 4, Jumps[jump, 1] * 4})
                let penalty = .vectorCost(vector, predicted)
                if penalty < cost
                {
                    let distance = .blockDistanceBelow(mbX, mbY, vector, scratch.buffer, cost - penalty)
                    let trial    = distance + penalty
                    if trial < cost
                    {
                        cost = trial
                        best = vector
                    }
                }
            }
        }

        // Hexagon steps while they improve, then the four closest whole samples.
        const Hexagon: [6, 2] s32 = [[-8, 0], [8, 0], [-4, -8], [4, -8], [-4, 8], [4, 8]]

        // After an unclipped step, three of the next vertices have already been visited.
        // The score bound only decreases, so they cannot improve it on the next step.
        const UnvisitedAfter: [6] u32 = [0x15, 0x2A, 0xD, 0xE, 0x31, 0x32]
        const AllVertices = 0x3F_u32
        var vertices = AllVertices
        for 16
        {
            var moved        = best
            var nextVertices = AllVertices
            while vertices
            {
                let point = cast(u64, Swag.trailingZeros(vertices))
                vertices &= vertices - 1
                let target: LossyVector = {best.x + Hexagon[point, 0], best.y + Hexagon[point, 1]}
                let vector = .clampVector(mbX, mbY, target)
                if vector.x == best.x and vector.y == best.y
                {
                    continue
                }

                let penalty = .vectorCost(vector, predicted)
                if penalty < cost
                {
                    let distance = .blockDistanceBelow(mbX, mbY, vector, scratch.buffer, cost - penalty)
                    let trial    = distance + penalty
                    if trial < cost
                    {
                        cost         = trial
                        moved        = vector
                        nextVertices = vector.x == target.x and vector.y == target.y ? UnvisitedAfter[point] : AllVertices
                    }
                }
            }

            if moved.x == best.x and moved.y == best.y
            {
                break
            }

            best     = moved
            vertices = nextVertices
        }

        // Each refinement halves its step: whole, half, then quarter samples. All eight neighbours
        // are tried down to half samples; at quarter samples the four along the axes find nearly
        // all of what the diagonals would, for half the interpolations.
        const Around: [8, 2] s32 = [[-1, 0], [1, 0], [0, -1], [0, 1], [-1, -1], [1, -1], [-1, 1], [1, 1]]
        for step in [4_s32, 2, 1]
        {
            // A match already inside the quantizer's noise gains nothing from finer motion.
            if step < 4 and cost < quiet
            {
                break
            }

            let centre = best
            for point in (step == 1 ? 4_u64 : 8_u64)
            {
                let vector = .clampVector(mbX, mbY, {centre.x + Around[point, 0] * step, centre.y + Around[point, 1] * step})
                if vector.x == centre.x and vector.y == centre.y
                {
                    continue
                }

                let penalty = .vectorCost(vector, predicted)
                if penalty < cost
                {
                    let distance = .blockDistanceBelow(mbX, mbY, vector, scratch.buffer, cost - penalty)
                    let trial    = distance + penalty
                    if trial < cost
                    {
                        cost = trial
                        best = vector
                    }
                }
            }
        }

        deref bestCost = cost
        return best
    }

    // Builds the prediction of a macroblock displaced by `vector` in the current picture.
    mtd predictInter(mbX, mbY: u32, vector: LossyVector)
    {
        let frame     = .current()
        let reference = .reference()
        let x         = cast(s32, mbX) * 16
        let y         = cast(s32, mbY) * 16
        mcLuma(frame.pixLuma(x, y), frame.strideLuma, reference, 0, x + (vector.x >> 2), y + (vector.y >> 2), vector.x & 3, vector.y & 3, 16, 16)
        for plane in 2_u32
        {
            mcChroma(frame.pixChroma(plane, x / 2, y / 2), frame.strideChroma, reference, plane, x / 2 + (vector.x >> 3), y / 2 + (vector.y >> 3), vector.x & 7, vector.y & 7, 8, 8)
        }
    }

    // Gives the samples of an edge macroblock that lie outside the picture the value of their
    // prediction. Nobody sees them, so the cheapest residual there is none.
    mtd padSourceWithPrediction(mbX, mbY: u32)
    {
        let x        = cast(u64, mbX) * 16
        let y        = cast(u64, mbY) * 16
        let visibleX = Math.min(cast(u64, .width) - Math.min(x, cast(u64, .width)), 16_u64)
        let visibleY = Math.min(cast(u64, .height) - Math.min(y, cast(u64, .height)), 16_u64)
        if visibleX == 16 and visibleY == 16
        {
            return
        }

        let frame = .current()
        let luma  = frame.pixLuma(cast(s32, x), cast(s32, y))
        let into  = .sourceY.storage() + y * .lumaStride() + x
        for row in 16_u64
        {
            let first = row < visibleY ? visibleX : 0_u64
            for column in first until 16
            {
                into[row * .lumaStride() + column] = luma[row * frame.strideLuma + column]
            }
        }

        for plane in 2_u32
        {
            let chroma = frame.pixChroma(plane, cast(s32, x / 2), cast(s32, y / 2))
            let target = (plane == 0 ? .sourceU.storage() : .sourceV.storage()) + y / 2 * .chromaStride() + x / 2
            for row in 8_u64
            {
                let first = row < visibleY / 2 ? visibleX / 2 : 0_u64
                for column in first until 8
                {
                    target[row * .chromaStride() + column] = chroma[row * frame.strideChroma + column]
                }
            }
        }
    }

    // Reports whether the source macroblock repeats the one of the previous picture.
    mtd const repeatsPrior(mbX, mbY: u32)->bool
    {
        if not .hasPrior
        {
            return false
        }

        let luma = cast(u64, mbY) * 16 * .lumaStride() + cast(u64, mbX) * 16
        for row in 16_u64 where Memory.compare(.sourceY.storage() + luma + row * .lumaStride(), .priorY.storage() + luma + row * .lumaStride(), 16) != 0
        {
            return false
        }

        let chroma = cast(u64, mbY) * 8 * .chromaStride() + cast(u64, mbX) * 8
        for row in 8_u64
        {
            let at = chroma + row * .chromaStride()
            if Memory.compare(.sourceU.storage() + at, .priorU.storage() + at, 8) != 0 or
               Memory.compare(.sourceV.storage() + at, .priorV.storage() + at, 8) != 0
            {
                return false
            }
        }

        return true
    }

    // Codes one macroblock of a P slice: skipped, predicted from the reference, or intra when
    // nothing in the reference comes close.
    mtd encodeInterMb(bits: *EncoderBits, mbX, mbY, firstRow: u32, region: LossyRegionResult, skipRun: *u32)
    {
        let mb        = ref .mbs[.mbIndex(mbX, mbY)]
        let predicted = .predictMotion(mbX, mbY, firstRow)
        let skip      = .skipMotion(mbX, mbY, firstRow, predicted)
        var residual: LossyResidual

        // A source that did not change keeps what the decoder already shows: quantizing it again
        // would only move the picture around its own rounding.
        let still  = region.fullyUnchanged or .repeatsPrior(mbX, mbY)
        var vector = LossyVector{}
        var cost   = 0_u32
        if not still
        {
            vector = .searchMotion(mbX, mbY, firstRow, predicted, skip, region.vector, ref cost)

            // What the reference predicts is compared with what the neighbours do, both as the
            // transform will see them. A cut or an uncovered area has no reference to speak of,
            // and a smooth area whose light changed costs one coefficient predicted from its
            // neighbours, where its difference to the reference costs one in every block.
            if cost >= cast(u32, 96 + .lambda * 24)
            {
                var moved: [256] u8
                let source = .sourceY.storage() + cast(u64, mbY) * 16 * .lumaStride() + cast(u64, mbX) * 16
                mcLuma(moved.buffer, 16, .reference(), 0, cast(s32, mbX) * 16 + (vector.x >> 2), cast(s32, mbY) * 16 + (vector.y >> 2), vector.x & 3, vector.y & 3, 16, 16)
                let inter  = lossySatd16(source, .lumaStride(), moved.buffer, 16) + .vectorCost(vector, predicted)
                var mode16 = Intra16Dc
                let intra  = .predictLuma16(mbX, mbY, firstRow, ref mode16) + cast(u32, .lambda) * LossyIntraBits
                if intra < inter
                {
                    bits.unsigned(deref skipRun)
                    deref skipRun = 0
                    .encodeIntraMb(bits, mbX, mbY, firstRow, true, true, mode16, intra - cast(u32, .lambda) * LossyIntraBits)
                    return
                }
            }
        }

        .predictInter(mbX, mbY, vector)
        if not still
        {
            .padSourceWithPrediction(mbX, mbY)
            .codeLumaBlocks(mbX, mbY, LossyInterRounding, true, ref residual)
            .codeChroma(mbX, mbY, LossyInterRounding, ref residual)
        }

        mb.mvX   = cast(s16, vector.x)
        mb.mvY   = cast(s16, vector.y)
        mb.inter = true
        mb.coded = true

        let pattern = residual.cbpLuma | (residual.cbpChroma << 4)
        if not pattern and vector.x == skip.x and vector.y == skip.y
        {
            deref skipRun += 1
            return
        }

        bits.unsigned(deref skipRun)
        deref skipRun = 0
        let start = bits.mark()
        bits.unsigned(0)     // P_L0_16x16.
        bits.signed(vector.x - predicted.x)
        bits.signed(vector.y - predicted.y)
        bits.unsigned(cast(u32, InterCbpToGolomb[pattern]))
        if pattern
        {
            bits.signed(0)     // mb_qp_delta.
        }

        var fits = .writeLumaBlocks(bits, mbX, mbY, firstRow, ref residual)
        fits = .writeChroma(bits, mbX, mbY, firstRow, ref residual) and fits
        if not fits or bits.bitCountSince(start) > LossyRawMbBits
        {
            .writeRawMb(bits, start, mbX, mbY, 30)
        }
    }
}
