//! Format: H.264/AVC constrained-baseline quantized picture coding.
//! Supported: Progressive 8-bit 4:2:0 I and P pictures, quarter-sample motion of whole, halved and quartered macroblocks, P-skip, Intra_16x16 and Intra_4x4 prediction in both, CAVLC residuals at a QP of 1 through 51, key pictures three steps finer, and I_PCM for what CAVLC cannot hold.
//! Not supported: Partitions under 8x8, several references, B pictures, CABAC, the 8x8 transform, and rate control.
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

// A motion vector in quarter samples.
struct LossyVector
{
    x: s32
    y: s32
}

impl LossyVector
{
    #[Swag.Inline]
    mtd const opEquals(other: LossyVector)->bool => .x == other.x and .y == other.y
}

// The motion of a macroblock that has none.
const LossyAtRest: [4] LossyVector = [{}, {}, {}, {}]

// What a coded macroblock leaves for its neighbours to predict from.
struct LossyMb
{
    motion: [4] LossyVector     // Vector of each 8x8 quarter; zero for an intra macroblock.
    inter:  bool                // Predicted from the reference picture.
    coded:  bool                // Already coded in this picture.
    qp:     u8                  // Quantizer the loop filter weighs this macroblock with; zero for raw samples.
    modes:  [16] u8             // Intra_4x4 mode of each block by raster position; DC for any other type.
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

// Working storage a slice reuses from one macroblock to the next.
struct LossyScratch
{
    samples: [256] u8     // An interpolated block under search.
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
    halfPlanes:    [3] Array!{u8}     // Reference luma between samples: along rows, along columns, and both.
    mbs:           Array!{LossyMb}
    priorMotion:   Array!{LossyVector}     // First vector of each macroblock of the previous picture.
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

// Offset of a luma sample in a padded plane of the reference.
#[Swag.Inline]
func lossyPlaneOffset(x, y: s32, stride: u64)->u64 => cast(u64, y + FramePadding) * stride + cast(u64, x + FramePadding)

impl LossyCoder
{
    mtd create(width, height: s32, mbWidth, mbHeight, qp: u32)
        where ends .mbs
        where ends .priorMotion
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

        for ref plane in .halfPlanes
        {
            plane.resize(.frames[0].luma.count)
        }

        let count = cast(u64, mbWidth) * mbHeight
        .mbs.resize(count)
        .priorMotion.resize(count)
        .nonZero.resize(count * 16)
        .chromaNonZero.resize(count * 8)
        for code in 48_u64
        {
            .intraCbpCode[GolombToIntraCbp[code]] = cast(u8, code)
        }
    }

    // Sets the quantizer of the next picture and the weight of a bit against a unit of distance.
    // The weight was chosen by rate and distortion over camera, screen and synthetic pictures.
    mtd setPictureQp(qp: u32)
    {
        .qp     = qp
        .lambda = Math.max(1, cast(s32, Math.round(Math.pow(2.0, (cast(f64, qp) - 12) / 6) * 0.7)))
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
            mb.motion = LossyAtRest
            mb.inter  = false
            mb.coded  = false
            mb.qp     = cast(u8, .qp)
            for ref mode in mb.modes
            {
                deref mode = cast(u8, IntraDc)
            }
        }

        Memory.clear(.nonZero.storage(), .nonZero.count)
        Memory.clear(.chromaNonZero.storage(), .chromaNonZero.count)

        let coder = me
        if not key
        {
            // One band of macroblocks above and one below the picture may be predicted from.
            let bands = cast(u64, .mbHeight) + 2
            if sliceCount == 1
            {
                for band in bands
                {
                    coder.filterReference(cast(s32, band) - 1)
                }
            }
            else
            {
                parallel for |coder| band in bands
                {
                    coder.filterReference(cast(s32, band) - 1)
                }
            }
        }

        var slices: Array!{EncoderSlicePacket}
        slices.resize(sliceCount)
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
            .priorMotion[index] = mb.motion[0]
        }

        .currentIndex = 1 - .currentIndex
        Core.swap(ref .sourceY, ref .priorY)
        Core.swap(ref .sourceU, ref .priorU)
        Core.swap(ref .sourceV, ref .priorV)
        .hasPrior = true
    }

    // Returns whether any sample of a macroblock row differs from the previous source picture.
    mtd const rowChanged(mbY: u32)->bool
    {
        if not .hasPrior
        {
            return true
        }

        let luma   = .lumaStride() * 16
        let chroma = .chromaStride() * 8
        return Memory.compare(.sourceY.storage() + mbY * luma, .priorY.storage() + mbY * luma, luma) != 0 or
               Memory.compare(.sourceU.storage() + mbY * chroma, .priorU.storage() + mbY * chroma, chroma) != 0 or
               Memory.compare(.sourceV.storage() + mbY * chroma, .priorV.storage() + mbY * chroma, chroma) != 0
    }

    // Interpolates the half samples of one macroblock row of the reference. A motion search reads
    // the same ones many times over, so they are filtered once for the picture, except where every
    // macroblock in reach of them repeats the previous picture and searches nothing.
    mtd filterReference(mbY: s32)
    {
        const Reach = LossySearchRange / 16 + 1
        var needed = false
        for row in Math.max(mbY - Reach, 0) to Math.min(mbY + Reach, cast(s32, .mbHeight) - 1)
        {
            if .rowChanged(cast(u32, row))
            {
                needed = true
                break
            }
        }

        if not needed
        {
            return
        }

        let frame  = .reference()
        let stride = frame.strideLuma
        for mbX in -1 to cast(s32, .mbWidth)
        {
            let at = lossyPlaneOffset(mbX * 16, mbY * 16, stride)
            mcLuma((.halfPlanes[0].storage() + at)[0 until blockSpan(stride, 16, 16)], stride, frame, 0, mbX * 16, mbY * 16, 2, 0, 16, 16)
            mcLuma((.halfPlanes[1].storage() + at)[0 until blockSpan(stride, 16, 16)], stride, frame, 0, mbX * 16, mbY * 16, 0, 2, 16, 16)
            mcLuma((.halfPlanes[2].storage() + at)[0 until blockSpan(stride, 16, 16)], stride, frame, 0, mbX * 16, mbY * 16, 2, 2, 16, 16)
        }
    }

    // Returns the reference samples of a block at `x`, `y` displaced by `vector`, and their stride.
    // Whole and half samples stand in a plane; a quarter sample is the average of the two closest
    // of them, as section 8.4.2.2.1 defines it, built in `samples`, sixteen samples a row.
    #[Swag.Inline]
    mtd predictedLuma(x, y: s32, vector: LossyVector, width, height: s32, samples: [*] u8, stride: *u64)->[*] u8
        where result from me or samples
    {
        let pitch     = .reference().strideLuma
        let at        = lossyPlaneOffset(x + (vector.x >> 2), y + (vector.y >> 2), pitch)
        let fractionX = vector.x & 3
        let fractionY = vector.y & 3
        deref stride = pitch
        if not (fractionX & 1) and not (fractionY & 1)
        {
            if not fractionX and not fractionY
            {
                return .reference().luma.storage() + at
            }

            return .halfPlanes[fractionY ? (fractionX ? 2_u64 : 1_u64) : 0].storage() + at
        }

        // The sample right of or below the position is the closest one from three quarters on.
        let right = fractionX == 3 ? at + 1 : at
        let below = fractionY == 3 ? at + pitch : at
        let whole = .reference().luma.storage()
        let rows  = .halfPlanes[0].storage()
        let lines = .halfPlanes[1].storage()
        let both  = .halfPlanes[2].storage()
        var first:  [*] u8
        var second: [*] u8
        if not fractionY
        {
            first  = rows + at
            second = whole + right
        }
        else if not fractionX
        {
            first  = lines + at
            second = whole + below
        }
        else if fractionX == 2
        {
            first  = both + at
            second = rows + below
        }
        else if fractionY == 2
        {
            first  = both + at
            second = lines + right
        }
        else
        {
            first  = rows + below
            second = lines + right
        }

        averagePlanes(samples[0 until blockSpan(16, cast(u64, width), cast(u64, height))], 16, first[0 until blockSpan(pitch, cast(u64, width), cast(u64, height))], pitch, second[0 until blockSpan(pitch, cast(u64, width), cast(u64, height))], pitch, width, height)
        deref stride = 16
        return samples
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
        var scratch: LossyScratch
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
                    .encodeInterMb(ref bits, mbX, mbY, firstRow, regions[cast(u64, mbX) * 16 / LossyRegionWidth], ref skipRun, ref scratch)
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
    // One butterfly over four rows of words, two rows to a vector. The greatest coefficient is 36
    // times 255, so words hold every step.
    #[Swag.Inline]
    func butterfly(first, second: *Simd.S16x8)
    {
        const Weights = cast(Simd.S16x8, [1_s16, 1, 1, 1, 2, 2, 2, 2])
        let lower   = cast #bit(Simd.U64x2, deref second)
        let swapped = cast #bit(Simd.S16x8, Simd.interleaveLow(Simd.interleaveHigh(lower, lower), lower))
        let sums    = cast #bit(Simd.U64x2, deref first + swapped)
        let diffs   = cast #bit(Simd.U64x2, deref first - swapped)
        let outer   = cast #bit(Simd.S16x8, Simd.interleaveLow(sums, diffs))
        let inner   = cast #bit(Simd.S16x8, Simd.interleaveHigh(sums, diffs))
        deref first  = outer * Weights + inner
        deref second = outer - inner * Weights

        // Rows become columns for the other direction.
        let a    = cast #bit(Simd.U16x8, deref first)
        let b    = cast #bit(Simd.U16x8, deref second)
        let low  = Simd.interleaveLow(a, b)
        let high = Simd.interleaveHigh(a, b)
        deref first  = cast #bit(Simd.S16x8, Simd.interleaveLow(low, high))
        deref second = cast #bit(Simd.S16x8, Simd.interleaveHigh(low, high))
    }

    let block     = loadLossy4x4(source, sourceStride)
    let predicted = loadLossy4x4(prediction, predictionStride)
    var upper     = cast #bit(Simd.S16x8, Simd.widenLow(block)) - cast #bit(Simd.S16x8, Simd.widenLow(predicted))
    var lower     = cast #bit(Simd.S16x8, Simd.widenHigh(block)) - cast #bit(Simd.S16x8, Simd.widenHigh(predicted))
    butterfly(ref upper, ref lower)
    butterfly(ref upper, ref lower)
    Simd.store(coefficients, Simd.widenLow(upper))
    Simd.store(coefficients + 4, Simd.widenHigh(upper))
    Simd.store(coefficients + 8, Simd.widenLow(lower))
    Simd.store(coefficients + 12, Simd.widenHigh(lower))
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

// Quantizes a block like [[lossyQuantize4x4]], then lowers the levels whose bits weigh more than
// the precision they bring. `context` is the count CAVLC predicts from the neighbours. Returns the
// level count.
func lossyQuantizeTrimmed(coefficients: [*] const s32, acOnly: bool, qp, context: u32, levels, scaled: [*] s16)->u32
{
    var count = lossyQuantize4x4(coefficients, acOnly, qp, LossyTrimmedRounding, levels, scaled)
    if not count
    {
        return 0
    }

    let first = acOnly ? 1_u32 : 0_u32
    let qmod  = cast(u64, qp % 6)
    let step  = 1.0_f32 / cast(f32, 1_u32 << (15 + qp / 6))
    var bits  = EncoderBits.residualBitCount(levels, first, context)

    // The last levels go first: without them the zeros before them are not coded either.
    var left = EncoderBits.levelMask(levels, first)
    while left
    {
        let scan  = 31 - cast(u32, Swag.leadingZeros(left))
        let level = levels[scan]
        left ^= 1_u32 << scan

        let raster    = cast(u64, Zigzag4[scan])
        let class     = ((raster >> 2) & 1) + (raster & 1)
        let exact     = cast(f32, cast(s64, Math.abs(coefficients[raster])) * LossyQuantFactor[qmod, class]) * step
        let magnitude = cast(f32, Math.abs(cast(s32, level)))

        // Error added by a level one lower, in squared quantizer steps. A level that stays above
        // zero gives back two bits or so, too few to pay for more than a rounding up.
        let loss = (exact - magnitude) * 2 + 1
        if loss >= (magnitude > 1 ? LossyBitWeight * 3 : LossyBitWeight * 10)
        {
            continue
        }

        levels[scan] = cast(s16, level > 0 ? level - 1 : level + 1)
        let lowered = EncoderBits.residualBitCount(levels, first, context)
        if loss >= LossyBitWeight * (cast(f32, bits) - cast(f32, lowered))
        {
            levels[scan] = level
            continue
        }

        bits = lowered
        if not levels[scan]
        {
            count -= 1
        }

        let scale = cast(s32, Dequant4Scale[qmod * 3 + class]) << (qp / 6)
        scaled[(raster & 3) * 4 + (raster >> 2)] = cast(s16, Math.clamp(cast(s32, levels[scan]) * scale, -32768, 32767))
    }

    return count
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

// Rounding of the levels whose bits are then weighed one by one: near the closest level, so that
// the weighing decides which ones are worth keeping.
const LossyTrimmedRounding = 26_214_s64

// Squared error, in squared quantizer steps, one bit of coefficients is worth.
const LossyBitWeight = 0.15_f32

// Rounding of intra and inter levels coded without weighing: a third and a sixth of a quantization
// step. The latter also tells which differences are too small to survive the weighing.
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
    mtd codeLumaBlocks(mbX, mbY, firstRow: u32, residual: *LossyResidual)
    {
        let frame  = .current()
        let stride = frame.strideLuma
        let pixels = frame.pixLuma(cast(s32, mbX) * 16, cast(s32, mbY) * 16)
        let source = .sourceY.storage() + cast(u64, mbY) * 16 * .lumaStride() + cast(u64, mbX) * 16
        var scaled: [256] s16
        var scores: [4] u32
        let quiet  = lossyZeroBound(.qp, LossyInterRounding)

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
                .nonZero[.mbIndex(mbX, mbY) * 16 + block] = 0
                Memory.clear(residual.luma.buffer + block * 16, 16 * #sizeof(s16))
                continue
            }

            var coefficients: [16] s32
            lossyForward4x4(source + by * 4 * .lumaStride() + bx * 4, .lumaStride(), pixels + by * 4 * stride + bx * 4, stride, coefficients.buffer)
            let levels = residual.luma.buffer + block * 16
            residual.lumaCount[block] = cast(u8, lossyQuantizeTrimmed(coefficients.buffer, false, .qp, .lumaContext(mbX, mbY, cast(u32, bx), cast(u32, by), firstRow), levels, scaled.buffer + block * 16))
            .nonZero[.mbIndex(mbX, mbY) * 16 + block] = residual.lumaCount[block]
            if residual.lumaCount[block]
            {
                scores[(by >> 1) * 2 + (bx >> 1)] += lossyBlockScore(levels, 0)
            }
        }

        // A quadrant, or the whole macroblock, holding nothing but a few stray unit levels reads
        // the same without them and costs far fewer bits.
        let total = scores[0] + scores[1] + scores[2] + scores[3]
        residual.cbpLuma = 0
        for quad in 4_u64
        {
            let drop = scores[quad] < 4 or total < 6
            for cell in 4_u64
            {
                let block = ((quad >> 1) * 2 + (cell >> 1)) * 4 + (quad & 1) * 2 + (cell & 1)
                if drop and residual.lumaCount[block]
                {
                    residual.lumaCount[block] = 0
                    .nonZero[.mbIndex(mbX, mbY) * 16 + block] = 0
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

        for block in 16_u64 where residual.lumaCount[block]
        {
            let bx = block & 3
            let by = block >> 2
            addIdct4x4((pixels + by * 4 * stride + bx * 4)[0 until H264.blockSpan(stride, 4, 4)], stride, scaled[block * 16 until block * 16 + 16])
        }
    }

    // Codes the luma of an Intra_16x16 macroblock: sixteen AC blocks around one shared DC block.
    mtd codeLuma16(mbX, mbY, firstRow: u32, residual: *LossyResidual)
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
            residual.lumaCount[block] = cast(u8, lossyQuantizeTrimmed(coefficients.buffer, true, .qp, .lumaContext(mbX, mbY, cast(u32, bx), cast(u32, by), firstRow), levels, scaled.buffer + block * 16))
            .nonZero[.mbIndex(mbX, mbY) * 16 + block] = residual.lumaCount[block]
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

        hadamard4x4(inverse)
        let dcScale = (cast(s64, Dequant4Scale[qmod * 3]) * 16) << qdiv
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
            addIdct4x4((pixels + by * 4 * stride + bx * 4)[0 until H264.blockSpan(stride, 4, 4)], stride, scaled[block * 16 until block * 16 + 16])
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
                residual.chromaCount[at] = cast(u8, lossyQuantizeTrimmed(coefficients.buffer, true, qpc, 0, levels, scaled.buffer + at * 16))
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

            let dcScale = (cast(s64, Dequant4Scale[qmod * 3]) * 16) << qdiv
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

            hadamard2x2(inverse)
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

                addIdct4x4((pixels + (block >> 1) * 4 * stride + (block & 1) * 4)[0 until H264.blockSpan(stride, 4, 4)], stride, scaled[at * 16 until at * 16 + 16])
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
        mb.motion = LossyAtRest
        mb.inter  = false
        mb.qp     = 0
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
    mtd const edgeStrength(p, q: *const LossyMb, pQuarter, qQuarter: u32, pCount, qCount: u8, mbEdge: bool)->u32
    {
        if not p.inter or not q.inter
        {
            return mbEdge ? 4 : 3
        }

        if pCount or qCount
        {
            return 2
        }

        let a = p.motion[pQuarter]
        let b = q.motion[qQuarter]
        if Math.abs(a.x - b.x) >= 4 or Math.abs(a.y - b.y) >= 4
        {
            return 1
        }

        return 0
    }

    // Returns whether a macroblock is predicted with one vector and carries no luma level.
    mtd const isUniform(index: u64)->bool
    {
        let mb     = ref .mbs[index]
        let counts = cast([*] const u64, .nonZero.storage() + index * 16)
        return mb.inter and
               not (counts[0] | counts[1]) and
               mb.motion[0] == mb.motion[1] and
               mb.motion[0] == mb.motion[2] and
               mb.motion[0] == mb.motion[3]
    }

    // Returns whether `other` is as uniform as the uniform macroblock at `index` and moves with it.
    mtd const movesWith(index, other: u64)->bool
    {
        let a = .mbs[index].motion[0]
        let b = .mbs[other].motion[0]
        return Math.abs(a.x - b.x) < 4 and Math.abs(a.y - b.y) < 4 and .isUniform(other)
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

        let calm = .isUniform(index)

        for edge in 4_u32
        {
            // Nothing tells the two sides of an edge apart inside a macroblock moved as a whole
            // without residual, nor between two that moved together.
            if edge and calm
            {
                break
            }

            if edge == 0 and (mbX == 0 or (calm and .movesWith(index, index - 1)))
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
                let q        = counts[row * 4 + edge]
                let p        = edge == 0 ? otherCounts[row * 4 + 3] : otherCounts[row * 4 + edge - 1]
                let pQuarter = (row >> 1) * 2 + (edge == 0 ? 1_u32 : (edge - 1) >> 1)
                strengths.bs[row] = .edgeStrength(other, mb, pQuarter, (row >> 1) * 2 + (edge >> 1), p, q, edge == 0)
                filtered = filtered or strengths.bs[row] != 0
            }

            if not filtered
            {
                continue
            }

            if level.lumaAlpha and level.lumaBeta
            {
                filterLumaVertical(frame.planeEdge!{u8, true}(0, x + cast(s32, edge) * 4, y, 4, 16), frame.strideLuma, ref strengths, level.luma, level.lumaAlpha, level.lumaBeta)
            }

            if (edge == 0 or edge == 2) and level.chromaAlpha and level.chromaBeta
            {
                let weak = strengths.bs[0] < 4 and
                           strengths.bs[1] < 4 and
                           strengths.bs[2] < 4 and
                           strengths.bs[3] < 4
                for plane in 2_u32
                {
                    let pix = frame.planeEdge!{u8, true}(plane + 1, x / 2 + cast(s32, edge) * 2, y / 2, 2, 8)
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
            if edge and calm
            {
                break
            }

            if edge == 0 and (mbY == firstRow or (calm and .movesWith(index, index - .mbWidth)))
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
                let q        = counts[edge * 4 + column]
                let p        = edge == 0 ? otherCounts[12 + column] : otherCounts[(edge - 1) * 4 + column]
                let pQuarter = (edge == 0 ? 2_u32 : ((edge - 1) >> 1) * 2) + (column >> 1)
                strengths.bs[column] = .edgeStrength(other, mb, pQuarter, (edge >> 1) * 2 + (column >> 1), p, q, edge == 0)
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
                let pix = frame.planeEdge!{u8, false}(0, x, y + cast(s32, edge) * 4, 4, 16)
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
                    let pix = frame.planeEdge!{u8, false}(plane + 1, x / 2, y / 2 + cast(s32, edge) * 2, 2, 8)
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
    for _ in (rows - 1) / 2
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

// Sum of the absolute Hadamard coefficients of the difference of two blocks, halved. It
// follows the bits a residual costs once transformed far closer than a plain difference does: a
// shift of brightness lands in one coefficient per block, and noise spreads over all of them.
func lossySatd!{Width: u64}(a: [*] const u8, aStride: u64, b: [*] const u8, bStride: u64, rows: u64)->u32
    when Width == 8 or Width == 16
{
    // The pair of lines under transform, once in each order of the last butterfly. Every term is at
    // most 2040 and a block of sixteen rows adds sixteen to a lane, so words do not overflow.
    #[Swag.Inline]
    func halfDistance(first, second: Simd.S16x8)->Simd.S16x8
    {
        // Columns 0 and 1 of both lines against columns 2 and 3: how the results are laid out
        // does not matter to a sum of absolute values.
        let low   = cast #bit(Simd.U64x2, Simd.interleaveLow(cast #bit(Simd.U16x8, first), cast #bit(Simd.U16x8, second)))
        let high  = cast #bit(Simd.U64x2, Simd.interleaveHigh(cast #bit(Simd.U16x8, first), cast #bit(Simd.U16x8, second)))
        let left  = cast #bit(Simd.S16x8, Simd.interleaveLow(low, high))
        let right = cast #bit(Simd.S16x8, Simd.interleaveHigh(low, high))
        let sums  = cast #bit(Simd.U32x4, left + right)
        let diffs = cast #bit(Simd.U32x4, left - right)

        // |x + y| + |x - y| is twice the larger of |x| and |y|.
        let even = cast #bit(Simd.S16x8, Simd.interleaveLow(sums, diffs))
        let odd  = cast #bit(Simd.S16x8, Simd.interleaveHigh(sums, diffs))
        let a    = cast #bit(Simd.U64x2, even)
        let b    = cast #bit(Simd.U64x2, odd)
        return Math.max(cast #bit(Simd.S16x8, Math.abs(cast #bit(Simd.S16x8, Simd.interleaveLow(a, b)))),
                        cast #bit(Simd.S16x8, Math.abs(cast #bit(Simd.S16x8, Simd.interleaveHigh(a, b)))))
    }

    var sum: Simd.S16x8
    for band in rows / 4
    {
        // Four rows of differences, eight columns to a vector: the vertical half of the
        // transform is plain lane arithmetic.
        var delta: [8] Simd.S16x8
        for row in 4_u64
        {
            let lineA = a + (band * 4 + row) * aStride
            let lineB = b + (band * 4 + row) * bStride
            #static if Width == 16
            {
                let va = Simd.load(lineA)
                let vb = Simd.load(lineB)
                delta[row]     = cast #bit(Simd.S16x8, Simd.widenLow(va)) - cast #bit(Simd.S16x8, Simd.widenLow(vb))
                delta[4 + row] = cast #bit(Simd.S16x8, Simd.widenHigh(va)) - cast #bit(Simd.S16x8, Simd.widenHigh(vb))
            }
            else
            {
                delta[row] = cast #bit(Simd.S16x8, Simd.widenLow(loadLossyPair(lineA, lineA))) - cast #bit(Simd.S16x8, Simd.widenLow(loadLossyPair(lineB, lineB)))
            }
        }

        for half in Width / 8
        {
            let s0 = delta[half * 4] + delta[half * 4 + 1]
            let s1 = delta[half * 4] - delta[half * 4 + 1]
            let s2 = delta[half * 4 + 2] + delta[half * 4 + 3]
            let s3 = delta[half * 4 + 2] - delta[half * 4 + 3]
            sum += halfDistance(s0 + s2, s1 + s3) + halfDistance(s0 - s2, s1 - s3)
        }
    }

    return cast(u32, Simd.sum(Simd.mulAddPairs(sum, Simd.splat(1_s16))))
}

// Two eight-sample rows in one vector.
#[Swag.Inline]
func loadLossyPair(first, second: [*] const u8)->Simd.U8x16
{
    let low  = Simd.splat(cast([*] const u64, first)[0])
    let high = Simd.splat(cast([*] const u64, second)[0])
    return cast #bit(Simd.U8x16, Simd.interleaveLow(low, high))
}

// Exact SAD of an 8-wide block of a multiple of four rows below `bound`, or at least the bound.
func lossySad8Below(a: [*] const u8, aStride: u64, b: [*] const u8, bStride: u64, rows: u64, bound: u32)->u32
{
    var sum = 0_u32
    for band in rows / 4
    {
        let lineA = a + band * 4 * aStride
        let lineB = b + band * 4 * bStride
        let upper = Swag.vecSumAbsDiff(loadLossyPair(lineA, lineA + aStride), loadLossyPair(lineB, lineB + bStride))
        let lower = Swag.vecSumAbsDiff(loadLossyPair(lineA + 2 * aStride, lineA + 3 * aStride), loadLossyPair(lineB + 2 * bStride, lineB + 3 * bStride))
        sum += cast(u32, Swag.vecReduceAdd(upper + lower))
        if sum >= bound
        {
            return bound
        }
    }

    return sum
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

            intraPredict16x16(mode, H264.intraArea(pixels, frame.strideLuma, 16, 16), frame.strideLuma, hasLeft, hasTop)
            last = mode
            let distance = lossySatd!{16}(source, .lumaStride(), pixels, frame.strideLuma, 16)
            if distance < best
            {
                best = distance
                deref bestMode = mode
            }
        }

        if last != deref bestMode
        {
            intraPredict16x16(deref bestMode, H264.intraArea(pixels, frame.strideLuma, 16, 16), frame.strideLuma, hasLeft, hasTop)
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
                intraPredictChroma(mode, H264.intraArea(pixels, frame.strideChroma, 8, 8), frame.strideChroma, hasLeft, hasTop)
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
                intraPredictChroma(bestMode, H264.intraArea(frame.pixChroma(plane, cast(s32, mbX) * 8, cast(s32, mbY) * 8), frame.strideChroma, 8, 8), frame.strideChroma, hasLeft, hasTop)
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
            let edges = readIntra4Edges(H264.intraArea(pixels, stride, 4, 4), stride, hasLeft, hasTop, hasCorner, hasTopRight)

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

            storeIntra4x4(H264.intraArea(pixels, stride, 4, 4), stride, bestSamples)

            mb.modes[block] = cast(u8, bestMode)
            cost += best

            var coefficients: [16] s32
            var scaled:       [16] s16
            lossyForward4x4(from, .lumaStride(), pixels, stride, coefficients.buffer)
            let levels = residual.luma.buffer + block * 16
            residual.lumaCount[block] = cast(u8, lossyQuantizeTrimmed(coefficients.buffer, false, .qp, .lumaContext(mbX, mbY, bx, by, firstRow), levels, scaled.buffer))
            .nonZero[.mbIndex(mbX, mbY) * 16 + block] = residual.lumaCount[block]
            if residual.lumaCount[block]
            {
                residual.cbpLuma |= 1_u32 << (index >> 2)
                addIdct4x4(pixels[0 until H264.blockSpan(stride, 4, 4)], stride, scaled)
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
                intraPredict16x16(mode16, H264.intraArea(pixels, frame.strideLuma, 16, 16), frame.strideLuma, mbX > 0, mbY > firstRow)
            }
        }

        if use16
        {
            for ref mode in mb.modes
            {
                deref mode = cast(u8, IntraDc)
            }

            .codeLuma16(mbX, mbY, firstRow, ref residual)
        }

        let chromaMode = .predictChroma(mbX, mbY, firstRow)
        .codeChroma(mbX, mbY, LossyIntraRounding, ref residual)

        mb.motion = LossyAtRest
        mb.inter  = false
        mb.coded  = true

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

// The motion of an 8x8 quarter next to the part being predicted.
struct LossyNeighbour
{
    vector:    LossyVector
    inter:     bool     // Predicted from the reference picture.
    available: bool     // Inside the slice and already coded.
}

// How a macroblock is cut into parts with their own vector, numbered as `mb_type` numbers them.
enum LossyShape
{
    Whole
    Rows         // Two 16x8 halves.
    Columns      // Two 8x16 halves.
    Quarters     // Four 8x8 blocks.
}

// Bits announcing each shape, the four sub-macroblock types of quarters included.
const LossyShapeBits: [4] u32 = [1, 3, 3, 9]

// Position and size of a part, in 8x8 quarters.
struct LossyPart
{
    x:      s32
    y:      s32
    width:  s32
    height: s32
}

#[Swag.Inline]
func lossyPartCount(shape: LossyShape)->u64 => shape == .Whole ? 1 : (shape == .Quarters ? 4 : 2)

#[Swag.Inline]
func lossyPart(shape: LossyShape, index: u64)->LossyPart
{
    let at = cast(s32, index)
    switch #complete shape
    {
    case .Whole:    return {0, 0, 2, 2}
    case .Rows:     return {0, at, 2, 1}
    case .Columns:  return {at, 0, 1, 2}
    case .Quarters: return {at & 1, at >> 1, 1, 1}
    }
}

// A source block under search, with the vectors it may take.
struct LossyBlock
{
    source:    [*] const u8
    stride:    u64
    samples:   [*] u8     // Room for an interpolated 16x16 block.
    x:         s32
    y:         s32
    width:     u64     // Samples the picture shows of it.
    height:    u64
    low:       LossyVector
    high:      LossyVector
    predicted: LossyVector     // What the vector is coded against.
}

impl LossyBlock
{
    #[Swag.Inline]
    mtd const clamp(vector: LossyVector)->LossyVector => {Math.clamp(vector.x, .low.x, .high.x), Math.clamp(vector.y, .low.y, .high.y)}

    // Returns the plain distance to `other`, or at least `bound` when it reaches it.
    #[Swag.Inline]
    mtd const distance(other: [*] const u8, otherStride: u64, bound: u32)->u32
    {
        if .width == 16
        {
            return lossySad16Below(.source, .stride, other, otherStride, .height, bound)
        }

        if .width == 8 and .height & 3 == 0
        {
            return lossySad8Below(.source, .stride, other, otherStride, .height, bound)
        }

        return lossySadSmallBelow(.source, .stride, other, otherStride, .width, .height, bound)
    }

    // Returns the transformed distance to `other` of a block the picture shows whole.
    #[Swag.Inline]
    mtd const transformedDistance(other: [*] const u8, otherStride: u64)->u32
    {
        if .width == 16
        {
            return lossySatd!{16}(.source, .stride, other, otherStride, .height)
        }

        return lossySatd!{8}(.source, .stride, other, otherStride, .height)
    }
}

// A vector and the cost of coding with it: its distance to the source and the weight of its bits.
struct LossyMatch
{
    vector: LossyVector
    cost:   u32
}

// The chosen prediction of a macroblock.
struct LossyPlan
{
    shape:  LossyShape
    motion: [4] LossyVector     // Vector of each quarter.
    delta:  [4] LossyVector     // Coded difference of each part to its predicted vector.
    cost:   u32
}

// The eight closest positions, the four along the axes first.
const LossyAround: [8, 2] s32 = [[-1, 0], [1, 0], [0, -1], [0, 1], [-1, -1], [1, -1], [-1, 1], [1, 1]]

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
    // Returns the motion of the 8x8 quarter at column `x` and row `y`, counted in quarters from
    // the first one of a macroblock. A quarter outside the slice or not coded yet is absent.
    mtd const quarterAt(mbX, mbY: u32, x, y: s32, firstRow: u32)->LossyNeighbour
    {
        let column = cast(s32, mbX) * 2 + x
        let row    = cast(s32, mbY) * 2 + y
        if column < 0 or
           column >= cast(s32, .mbWidth) * 2 or
           row < cast(s32, firstRow) * 2 or
           (x > 1 and y >= 0)
        {
            return {}
        }

        let mb = ref .mbs[.mbIndex(cast(u32, column) >> 1, cast(u32, row) >> 1)]
        return {mb.motion[(row & 1) * 2 + (column & 1)], mb.inter, true}
    }

    // Section 8.4.1.3: the vector of a part predicted from the quarters left, above and above
    // right of it. The parts of the macroblock before this one must hold their motion.
    mtd const predictPart(mbX, mbY, firstRow: u32, part: LossyPart)->LossyVector
    {
        let a = .quarterAt(mbX, mbY, part.x - 1, part.y, firstRow)
        let b = .quarterAt(mbX, mbY, part.x, part.y - 1, firstRow)

        // The quarter above right gives way to the one above left where it does not exist.
        var c = .quarterAt(mbX, mbY, part.x + part.width, part.y - 1, firstRow)
        if not c.available
        {
            c = .quarterAt(mbX, mbY, part.x - 1, part.y - 1, firstRow)
        }

        // Half macroblocks look first at the neighbour they share their long side with.
        if part.width > part.height
        {
            let side = part.y == 0 ? b : a
            if side.inter
            {
                return side.vector
            }
        }
        else if part.height > part.width
        {
            let side = part.x == 0 ? a : c
            if side.inter
            {
                return side.vector
            }
        }

        if a.available and not b.available and not c.available
        {
            return a.vector
        }

        if a.inter and not b.inter and not c.inter
        {
            return a.vector
        }

        if b.inter and not a.inter and not c.inter
        {
            return b.vector
        }

        if c.inter and not a.inter and not b.inter
        {
            return c.vector
        }

        return {Math.median(a.vector.x, b.vector.x, c.vector.x), Math.median(a.vector.y, b.vector.y, c.vector.y)}
    }

    // Section 8.4.1.1: the vector a skipped macroblock takes without a single bit.
    mtd const skipMotion(mbX, mbY, firstRow: u32, predicted: LossyVector)->LossyVector
    {
        if mbX == 0 or mbY == firstRow
        {
            return {}
        }

        let left = .quarterAt(mbX, mbY, -1, 0, firstRow)
        let top  = .quarterAt(mbX, mbY, 0, -1, firstRow)
        if (left.inter and left.vector == {}) or (top.inter and top.vector == {})
        {
            return {}
        }

        return predicted
    }

    // Describes the part of a macroblock a search is about.
    mtd searchBlock(mbX, mbY: u32, part: LossyPart, predicted: LossyVector, samples: [*] u8)->LossyBlock
        where result from me or samples
    {
        // Vectors stay inside the samples the reference picture carries around itself.
        let mbLeft = cast(s32, mbX) * 16
        let mbTop  = cast(s32, mbY) * 16
        let x      = mbLeft + part.x * 8
        let y      = mbTop + part.y * 8
        return {source: .sourceY.storage() + cast(u64, y) * .lumaStride() + cast(u64, x),
                stride: .lumaStride(),
                samples: samples,
                x: x,
                y: y,
                width: cast(u64, Math.min(.width - x, part.width * 8)),
                height: cast(u64, Math.min(.height - y, part.height * 8)),
                low: {Math.max(-LossySearchRange, -mbLeft - 16) * 4, Math.max(-LossySearchRange, -mbTop - 16) * 4},
                high: {Math.min(LossySearchRange, cast(s32, .mbWidth) * 16 - mbLeft) * 4,
                       Math.min(LossySearchRange, cast(s32, .mbHeight) * 16 - mbTop) * 4},
                predicted: predicted}
    }

    // Returns the distance of a source block to the reference displaced by `vector`, or a value
    // no smaller than `bound` when it reaches it. An edge macroblock is measured over the samples
    // the picture shows: what pads it to a whole block is nobody's to match.
    mtd blockDistance(block: *const LossyBlock, vector: LossyVector, bound: u32)->u32
    {
        if bound == 0
        {
            return 0
        }

        var stride: u64
        let pixels = .predictedLuma(block.x, block.y, vector, block.width > 8 ? 16 : 8, block.height > 8 ? 16 : 8, block.samples, ref stride)
        return block.distance(pixels, stride, bound)
    }

    // Returns the transformed distance of a source block to the reference displaced by `vector`.
    mtd blockTransformedDistance(block: *const LossyBlock, vector: LossyVector)->u32
    {
        var stride: u64
        let pixels = .predictedLuma(block.x, block.y, vector, cast(s32, block.width), cast(s32, block.height), block.samples, ref stride)
        return block.transformedDistance(pixels, stride)
    }

    mtd const vectorCost(vector, predicted: LossyVector)->u32
    {
        return cast(u32, .lambda * (lossySignedBits(vector.x - predicted.x) + lossySignedBits(vector.y - predicted.y)))
    }

    // Measures one more vector, by plain distance, and keeps it when it beats `best`.
    mtd tryVector(block: *const LossyBlock, vector: LossyVector, best: *LossyMatch)->bool
    {
        let penalty = .vectorCost(vector, block.predicted)
        if penalty >= best.cost
        {
            return false
        }

        let cost = .blockDistance(block, vector, best.cost - penalty) + penalty
        if cost >= best.cost
        {
            return false
        }

        deref best = {vector, cost}
        return true
    }

    // Estimates the translation of one region of a slice since the previous picture, in whole
    // samples, from the sums of its rows and then of its columns. The estimate is only a
    // candidate: the search measures it like any other, so a wrong one costs one comparison.
    mtd const regionMotion(firstRow, lastRow: u32, region: u64, workspace: *LossyMotionWorkspace)->LossyRegionResult
        where ends workspace.before
        where ends workspace.columns
        where ends workspace.columnsBefore
        where ends workspace.profile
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

        // Shifts are tried from the shortest one up, so that among equal scores the shorter wins, and
        // no motion over all. At most every other row is compared and the score is scaled to all of
        // them: twice a partial sum is already a lower bound, and most shifts are dropped on it.
        var bestY     = 0_s64
        var bestScore = Swag.S64.Max
        for step in 2 * range + 1
        {
            let shift = step & 1 ? -(step + 1) / 2 : step / 2

            // Rows the shift takes outside the picture have nothing to be compared with; the
            // others must still be most of the region, and their score is scaled to all of it.
            var score  = 0_s64
            var lanes: Simd.S32x4
            var valid  = 0_s64
            var beaten = false
            for pair in rows / 2
            {
                if pair & 7 == 7 and (score + Simd.sumWide(lanes)) * 2 >= bestScore
                {
                    beaten = true
                    break
                }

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

            if beaten or valid * 4 < rows
            {
                continue
            }

            score = (score + Simd.sumWide(lanes)) * rows / valid

            if score < bestScore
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
        for step in 2 * range + 1
        {
            let shift = step & 1 ? -(step + 1) / 2 : step / 2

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
            var beaten = false
            for cell in cellsY
            {
                if (score + Simd.sumWide(lanes)) * 2 >= bestScore
                {
                    beaten = true
                    break
                }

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

            if beaten
            {
                continue
            }

            score = (score + Simd.sumWide(lanes)) * width / valid
            if score < bestScore
            {
                bestScore = score
                bestX     = shift
            }
        }

        return {{cast(s32, bestX) * 4, cast(s32, bestY) * 4}, false}
    }

    // Searches the reference picture for the closest 16x16 block in whole samples, from the vectors
    // its neighbours suggest. A block the skip vector predicts within `quiet` is not searched.
    mtd searchWhole(block: *const LossyBlock, mbX, mbY, firstRow: u32, skip, region: LossyVector, quiet: u32)->LossyMatch
    {
        // A block the skip vector already predicts within the noise the quantizer discards needs
        // no search: its residual vanishes and it costs no bit at all.
        let resting = .blockDistance(block, {}, Swag.U32.Max)
        if block.clamp(skip) == skip
        {
            // A block at rest stays at rest even when its neighbours drag the skip vector along.
            let trial = skip == {} ? resting : .blockDistance(block, skip, Swag.U32.Max)
            if trial < quiet and trial <= resting
            {
                return {skip, trial}
            }
        }

        #[Swag.Inline]
        func whole(vector: LossyVector)->LossyVector => {(vector.x + 2) & ~3, (vector.y + 2) & ~3}

        // Candidates: no motion, the predicted and skip vectors, the neighbours, and what this
        // macroblock did in the previous picture.
        var candidates: [8] LossyVector
        var count = 1_u64
        var best  = LossyMatch{{}, resting + .vectorCost({}, block.predicted)}

        #[Swag.Inline]
        func suggest(candidates: *[8] LossyVector, count: *u64, vector: LossyVector)
        {
            for earlier in deref count where (deref candidates)[earlier] == vector
            {
                return
            }

            (deref candidates)[deref count] = vector
            deref count += 1
        }

        suggest(ref candidates, ref count, block.clamp(region))
        suggest(ref candidates, ref count, block.clamp(whole(block.predicted)))
        suggest(ref candidates, ref count, block.clamp(whole(skip)))
        const Neighbours: [3, 2] s32 = [[-1, 0], [0, -1], [2, -1]]
        for side in 3_u64
        {
            let neighbour = .quarterAt(mbX, mbY, Neighbours[side, 0], Neighbours[side, 1], firstRow)
            if neighbour.inter
            {
                suggest(ref candidates, ref count, block.clamp(whole(neighbour.vector)))
            }
        }

        suggest(ref candidates, ref count, block.clamp(whole(.priorMotion[.mbIndex(mbX, mbY)])))
        for candidate in 1 until count
        {
            discard .tryVector(block, candidates[candidate], ref best)
        }

        // A block nothing explains so far may have jumped: a list scrolled by a few lines or a
        // window dragged by a round step lands far from every neighbour's vector, on detail too
        // fine for a search that walks downhill. The usual jumps are simply tried.
        if best.cost >= quiet * 4
        {
            const Jumps: [24, 2] s32 = [
                [0, -2], [0, 2], [0, -4], [0, 4], [0, -8], [0, 8], [0, -16], [0, 16],
                [0, -32], [0, 32], [0, -48], [0, 48], [0, -64], [0, 64],
                [-16, 0], [16, 0], [-32, 0], [32, 0], [-64, 0], [64, 0],
                [-16, -16], [16, 16], [-16, 16], [16, -16]]
            for jump in 24_u64
            {
                discard .tryVector(block, block.clamp({Jumps[jump, 0] * 4, Jumps[jump, 1] * 4}), ref best)
            }
        }

        // Hexagon steps while they improve.
        const Hexagon: [6, 2] s32 = [[-8, 0], [8, 0], [-4, -8], [4, -8], [-4, 8], [4, 8]]

        // After an unclipped step, three of the next vertices have already been visited.
        // The score bound only decreases, so they cannot improve it on the next step.
        const UnvisitedAfter: [6] u32 = [0x15, 0x2A, 0xD, 0xE, 0x31, 0x32]
        const AllVertices = 0x3F_u32
        var vertices = AllVertices
        for _ in 16
        {
            let centre       = best.vector
            var nextVertices = AllVertices
            while vertices
            {
                let point = cast(u64, Swag.trailingZeros(vertices))
                vertices &= vertices - 1
                let target: LossyVector = {centre.x + Hexagon[point, 0], centre.y + Hexagon[point, 1]}
                let vector = block.clamp(target)
                if vector != centre and .tryVector(block, vector, ref best)
                {
                    nextVertices = vector == target ? UnvisitedAfter[point] : AllVertices
                }
            }

            if best.vector == centre
            {
                break
            }

            vertices = nextVertices
        }

        // The hexagon skips the closest samples: all eight are tried once.
        let centre = best.vector
        for point in 8_u64
        {
            let vector = block.clamp({centre.x + LossyAround[point, 0] * 4, centre.y + LossyAround[point, 1] * 4})
            if vector != centre
            {
                discard .tryVector(block, vector, ref best)
            }
        }

        return best
    }

    // Refines a whole-sample match to half, then quarter samples, by transformed distance: it
    // follows the bits of the residual, where a plain distance favours the blur of interpolation.
    mtd refineMotion(block: *const LossyBlock, start: LossyVector)->LossyMatch
    {
        var best = LossyMatch{start, .blockTransformedDistance(block, start) + .vectorCost(start, block.predicted)}
        for step in [2_s32, 1]
        {
            // The four neighbours along the axes come first. Of the diagonals, only the one
            // between the better side of each axis can still win.
            let centre = best.vector
            var costs: [4] u32
            for point in 4_u64
            {
                costs[point] = .refineToward(block, {centre.x + LossyAround[point, 0] * step, centre.y + LossyAround[point, 1] * step}, ref best)
            }

            if best.vector != centre
            {
                let x = costs[0] < costs[1] ? -step : step
                let y = costs[2] < costs[3] ? -step : step
                discard .refineToward(block, {centre.x + x, centre.y + y}, ref best)
            }
        }

        return best
    }

    // Measures one more vector by transformed distance and keeps it when it beats `best`. Returns
    // its cost, or the greatest one when it is not measured.
    mtd refineToward(block: *const LossyBlock, target: LossyVector, best: *LossyMatch)->u32
    {
        let penalty = .vectorCost(target, block.predicted)
        if block.clamp(target) != target or penalty >= best.cost
        {
            return Swag.U32.Max
        }

        let cost = .blockTransformedDistance(block, target) + penalty
        if cost < best.cost
        {
            deref best = {target, cost}
        }

        return cost
    }

    // Refines the vector of an edge macroblock, which only shows some of its samples, by plain distance.
    mtd refineCropped(block: *const LossyBlock, start: LossyMatch)->LossyMatch
    {
        var best = start
        for step in [2_s32, 1]
        {
            let centre = best.vector
            for point in 8_u64
            {
                let vector = block.clamp({centre.x + LossyAround[point, 0] * step, centre.y + LossyAround[point, 1] * step})
                if vector != centre
                {
                    discard .tryVector(block, vector, ref best)
                }
            }
        }

        return best
    }

    // Moves each quarter of a macroblock on its own, in whole samples, away from the vector that
    // suits the whole best. Returns what the four cost together, and their vectors in `seeds`.
    mtd spreadQuarters(mbX, mbY, firstRow: u32, start: LossyVector, seeds: *[4] LossyVector, samples: [*] u8)->u32
    {
        #[Swag.Inline]
        func whole(vector: LossyVector)->LossyVector => {(vector.x + 2) & ~3, (vector.y + 2) & ~3}

        var total = cast(u32, .lambda) * LossyShapeBits[cast(u64, LossyShape.Quarters)]
        for index in 4_u64
        {
            let part  = lossyPart(.Quarters, index)
            let block = .searchBlock(mbX, mbY, part, start, samples)
            var best  = LossyMatch{start, .blockDistance(ref block, start, Swag.U32.Max) + .vectorCost(start, start)}

            // A quarter that moves apart usually follows the macroblock it touches.
            const Sides: [2, 2] s32 = [[-1, 0], [0, -1]]
            for side in 2_u64
            {
                let neighbour = .quarterAt(mbX, mbY, Sides[side, 0] < 0 ? -1 : part.x, Sides[side, 1] < 0 ? -1 : part.y, firstRow)
                if neighbour.inter
                {
                    discard .tryVector(ref block, block.clamp(whole(neighbour.vector)), ref best)
                }
            }

            for _ in 8
            {
                let centre = best.vector
                for point in 4_u64
                {
                    discard .tryVector(ref block, block.clamp({centre.x + LossyAround[point, 0] * 4, centre.y + LossyAround[point, 1] * 4}), ref best)
                }

                if best.vector == centre
                {
                    break
                }
            }

            (deref seeds)[index] = best.vector
            total += best.cost
        }

        return total
    }

    // Finds the vectors of a macroblock cut in the parts of `shape`, each starting from the vectors
    // `seeds` holds for its quarters, and gives up as soon as the parts cost more than `bound`.
    mtd searchParts(mbX, mbY, firstRow: u32, shape: LossyShape, seeds: [4] LossyVector, bound: u32, samples: [*] u8)->LossyPlan
    {
        let mb   = ref .mbs[.mbIndex(mbX, mbY)]
        var plan = LossyPlan{shape: shape, cost: cast(u32, .lambda) * LossyShapeBits[cast(u64, shape)]}
        mb.inter = true
        for index in lossyPartCount(shape) where plan.cost < bound
        {
            let part      = lossyPart(shape, index)
            let predicted = .predictPart(mbX, mbY, firstRow, part)
            let block     = .searchBlock(mbX, mbY, part, predicted, samples)

            #[Swag.Inline]
            func whole(vector: LossyVector)->LossyVector => {(vector.x + 2) & ~3, (vector.y + 2) & ~3}
            var best = LossyMatch{{}, Swag.U32.Max}
            discard .tryVector(ref block, block.clamp(whole(predicted)), ref best)
            for y in part.y until part.y + part.height
            {
                for x in part.x until part.x + part.width
                {
                    let seed = block.clamp(whole(seeds[y * 2 + x]))
                    if seed != best.vector
                    {
                        discard .tryVector(ref block, seed, ref best)
                    }
                }
            }

            best              = .refineMotion(ref block, best.vector)
            plan.cost         += best.cost
            plan.delta[index] = {best.vector.x - predicted.x, best.vector.y - predicted.y}
            for y in part.y until part.y + part.height
            {
                for x in part.x until part.x + part.width
                {
                    mb.motion[y * 2 + x]   = best.vector
                    plan.motion[y * 2 + x] = best.vector
                }
            }
        }

        return plan
    }

    // Chooses how a macroblock is predicted from the reference: whole, or cut in halves or quarters
    // that move apart.
    mtd planInter(mbX, mbY, firstRow: u32, predicted, skip, region: LossyVector, quiet: u32, samples: [*] u8)->LossyPlan
    {
        func wholePlan(match: LossyMatch, predicted: LossyVector)->LossyPlan
            =>
        {shape: .Whole,
         motion: [match.vector, match.vector, match.vector, match.vector],
         delta: [{match.vector.x - predicted.x, match.vector.y - predicted.y}, {}, {}, {}],
         cost: match.cost}

        // A match already inside the quantizer's noise gains nothing from finer motion.
        let block = .searchBlock(mbX, mbY, lossyPart(.Whole, 0), predicted, samples)
        let whole = .searchWhole(ref block, mbX, mbY, firstRow, skip, region, quiet)
        if whole.cost < quiet
        {
            return wholePlan(whole, predicted)
        }

        if block.width < 16 or block.height < 16
        {
            return wholePlan(.refineCropped(ref block, whole), predicted)
        }

        var best = wholePlan(.refineMotion(ref block, whole.vector), predicted)
        if best.cost < quiet
        {
            return best
        }

        // Finer parts are refined only when moving apart already helps in whole samples.
        var seeds: [4] LossyVector
        let spread = .spreadQuarters(mbX, mbY, firstRow, whole.vector, ref seeds, samples)
        if spread >= whole.cost
        {
            return best
        }

        let promising = best.cost + best.cost / 16
        let quarters  = .searchParts(mbX, mbY, firstRow, .Quarters, seeds, promising, samples)
        if quarters.cost < promising
        {
            // Halves are worth a try along the side where the quarters moved the most alike.
            #[Swag.Inline]
            func apart(a, b: LossyVector)->s32 => Math.abs(a.x - b.x) + Math.abs(a.y - b.y)
            let withinRows    = apart(seeds[0], seeds[1]) + apart(seeds[2], seeds[3])
            let withinColumns = apart(seeds[0], seeds[2]) + apart(seeds[1], seeds[3])
            for shape in [LossyShape.Rows, .Columns]
                where (shape == .Rows ? withinRows - withinColumns : withinColumns - withinRows) <= 0
            {
                let halves = .searchParts(mbX, mbY, firstRow, shape, quarters.motion, best.cost, samples)
                if halves.cost < best.cost
                {
                    best = halves
                }
            }
        }

        return quarters.cost < best.cost ? quarters : best
    }

    // Builds the prediction of a macroblock in the current picture, part by part.
    mtd predictInter(mbX, mbY: u32, plan: *const LossyPlan, samples: [*] u8)
    {
        let frame     = .current()
        let reference = .reference()
        for index in lossyPartCount(plan.shape)
        {
            let part   = lossyPart(plan.shape, index)
            let vector = plan.motion[part.y * 2 + part.x]
            let x      = cast(s32, mbX) * 16 + part.x * 8
            let y      = cast(s32, mbY) * 16 + part.y * 8
            var stride: u64
            let pixels = .predictedLuma(x, y, vector, part.width * 8, part.height * 8, samples, ref stride)
            copyPlane(frame.pixLuma(x, y)[0 until blockSpan(frame.strideLuma, cast(u64, part.width) * 8, cast(u64, part.height) * 8)], frame.strideLuma, pixels[0 until blockSpan(stride, cast(u64, part.width) * 8, cast(u64, part.height) * 8)], stride, part.width * 8, part.height * 8)
            for plane in 2_u32
            {
                mcChroma(frame.pixChroma(plane, x / 2, y / 2)[0 until blockSpan(frame.strideChroma, cast(u64, part.width) * 4, cast(u64, part.height) * 4)], frame.strideChroma, reference, plane, x / 2 + (vector.x >> 3), y / 2 + (vector.y >> 3), vector.x & 7, vector.y & 7, part.width * 4, part.height * 4)
            }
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
    mtd encodeInterMb(bits: *EncoderBits, mbX, mbY, firstRow: u32, region: LossyRegionResult, skipRun: *u32, scratch: *LossyScratch)
    {
        let mb        = ref .mbs[.mbIndex(mbX, mbY)]
        let predicted = .predictPart(mbX, mbY, firstRow, lossyPart(.Whole, 0))
        let skip      = .skipMotion(mbX, mbY, firstRow, predicted)
        var residual: LossyResidual

        // A source that did not change keeps what the decoder already shows: quantizing it again
        // would only move the picture around its own rounding.
        let still = region.fullyUnchanged or .repeatsPrior(mbX, mbY)
        var plan  = LossyPlan{delta: [{-predicted.x, -predicted.y}, {}, {}, {}]}
        if not still
        {
            let quiet = cast(u32, 48 + .lambda * 12)
            plan = .planInter(mbX, mbY, firstRow, predicted, skip, region.vector, quiet, scratch.samples.buffer)

            // What the reference predicts is compared with what the neighbours do, both as the
            // transform will see them. A cut or an uncovered area has no reference to speak of,
            // and a smooth area whose light changed costs one coefficient predicted from its
            // neighbours, where its difference to the reference costs one in every block.
            if plan.cost >= quiet
            {
                var mode16 = Intra16Dc
                let intra  = .predictLuma16(mbX, mbY, firstRow, ref mode16)
                if intra + cast(u32, .lambda) * LossyIntraBits < plan.cost
                {
                    bits.unsigned(deref skipRun)
                    deref skipRun = 0
                    .encodeIntraMb(bits, mbX, mbY, firstRow, true, true, mode16, intra)
                    return
                }
            }
        }

        .predictInter(mbX, mbY, ref plan, scratch.samples.buffer)
        if not still
        {
            .padSourceWithPrediction(mbX, mbY)
            .codeLumaBlocks(mbX, mbY, firstRow, ref residual)
            .codeChroma(mbX, mbY, LossyInterRounding, ref residual)
        }

        mb.motion = plan.motion
        mb.inter  = true
        mb.coded  = true

        let pattern = residual.cbpLuma | (residual.cbpChroma << 4)
        if not pattern and plan.shape == .Whole and plan.motion[0] == skip
        {
            deref skipRun += 1
            return
        }

        bits.unsigned(deref skipRun)
        deref skipRun = 0
        let start = bits.mark()
        bits.unsigned(cast(u32, plan.shape))     // P_L0_16x16, P_L0_L0_16x8, P_L0_L0_8x16 or P_8x8.
        if plan.shape == .Quarters
        {
            for _ in 4
            {
                bits.unsigned(0)     // P_L0_8x8.
            }
        }

        for index in lossyPartCount(plan.shape)
        {
            bits.signed(plan.delta[index].x)
            bits.signed(plan.delta[index].y)
        }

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
