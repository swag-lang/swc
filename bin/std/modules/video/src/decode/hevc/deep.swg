//! Format: H.265/HEVC decoder component.
//! Supported: Progressive YCbCr and monochrome pictures up to sixteen bits, I/P/B slices, tiles, wavefronts, dependent slice segments, PCM and lossless units, both in-loop filters, and the range extension tools.
//! Not supported: separate colour planes, and the multilayer, 3D, and screen content extensions.
//! Role: This file owns the arithmetic of samples and coefficients that do not fit sixteen-bit lanes.
//
#global namespace Hevc
#global internal

using Core

// Reports whether samples of a depth need the arithmetic of this file.
//
// The lanes of the other files hold eight to ten bits, or exactly twelve. The filters that only
// need a sample to fit fifteen signed bits also take eleven.
#[Swag.Inline]
func isDeepSample(bitDepth: u32)->bool => bitDepth > 12 or bitDepth == 11

// Scales a coefficient of any range, equation 8-309.
#[Swag.Inline]
private func scaleWideCoefficient(level, factor: s32, shift, bdShift, range: u32)->s32
{
    let limit  = 1_s64 << range
    let scaled = (((cast(s64, level) * factor) << shift) + (1_s64 << (bdShift - 1))) >> bdShift
    return cast(s32, Math.clamp(scaled, -limit, limit - 1))
}

// Sums one line of `size` samples of the inverse transform from the bases `active` names, clause
// 8.6.4.2. The coefficients are `step` entries apart.
//
// Mirrored samples share the even bases and negate the odd ones.
private func inverseWideLine(line: [*] s64, coefficients: [*] const s32, step: u64, size, active: u32)
{
    let half  = size / 2
    let scale = 32 / size
    for sample in half
    {
        var sums: [2] s64
        var pending = active
        while pending
        {
            let basis = Math.trailingZeros(pending)
            pending         &= pending - 1
            sums[basis & 1] += cast(s64, coefficients[basis * step]) * TransMatrix32[basis * scale, sample]
        }

        line[sample] = sums[0] + sums[1]
        line[size - 1 - sample] = sums[0] - sums[1]
    }
}

// Sums one line of the four-point sine transform, equation 8-316.
private func inverseWideSineLine(line: [*] s64, coefficients: [*] const s32, step: u64)
{
    let a = cast(s64, coefficients[0])
    let b = cast(s64, coefficients[step])
    let c = cast(s64, coefficients[2 * step])
    let d = cast(s64, coefficients[3 * step])
    line[0] = 29 * a + 74 * b + 84 * c + 55 * d
    line[1] = 55 * a + 74 * b - 29 * c - 84 * d
    line[2] = 74 * a - 74 * c + 74 * d
    line[3] = 84 * a - 74 * b + 55 * c - 29 * d
}

// Adds residual samples to predicted ones, equation 8-325. Both can be the same samples.
#[Swag.NoInline]
func addDeepResidual(destination: [*] u16, stride: u64, prediction: [*] const u16, predictionStride: u64, residual: [*] const s32, size: u32, maximum: s32)
{
    for row in cast(u64, size)
    {
        let out     = destination + row * stride
        let samples = prediction + row * predictionStride
        let added   = residual + row * size
        for column in cast(u64, size)
        {
            out[column] = cast(u16, Math.clamp(cast(s32, samples[column]) + added[column], 0, maximum))
        }
    }
}

// Predicts a directional block from its main reference, equations 8-57 and 8-65.
#[Swag.NoInline]
func predictDeepAngular(main: [*] const u16, destination: [*] u16, size: u32, angle: s32, vertical: bool)
{
    for line in size
    {
        let step   = cast(s32, line + 1) * angle
        let source = main + cast(s64, (step >> 5) + 1)
        let blend  = cast(u32, step & 31)
        for along in cast(u64, size)
        {
            var value = cast(u32, source[along])
            if blend
            {
                value = ((32 - blend) * value + blend * cast(u32, source[along + 1]) + 16) >> 5
            }

            let index = vertical ? line * size + along : along * size + line
            destination[index] = cast(u16, value)
        }
    }
}

// Blends the edge that a purely horizontal or vertical prediction did not read, equations 8-60 and
// 8-68.
func blendDeepEdge(reference: *const IntraReference, destination: [*] u16, size, mode: u32, maximum: s32)
{
    if mode != IntraAngular26 and mode != IntraAngular10
    {
        return
    }

    let vertical = mode == IntraAngular26
    let corner   = cast(s32, reference.corner())
    let start    = cast(s32, vertical ? reference.top(0) : reference.left(0))
    for index in size
    {
        let side  = cast(s32, vertical ? reference.left(index) : reference.top(index))
        let value = Math.clamp(start + ((side - corner) >> 1), 0, maximum)
        destination[vertical ? index * size : index] = cast(u16, value)
    }
}

// Filters the four lines of one luma edge, clauses 8.7.2.5.6 and 8.7.2.5.7.
#[Swag.NoInline]
func filterDeepLumaEdge(origin: [*] u16, lineStep, crossStep: s64, strong, filterP, filterQ: bool, tc, maximum: s32)
{
    for line in 4_s64
    {
        let samples = origin + line * lineStep
        let p3      = cast(s32, samples[-4 * crossStep])
        let p2      = cast(s32, samples[-3 * crossStep])
        let p1      = cast(s32, samples[-2 * crossStep])
        let p0      = cast(s32, samples[-crossStep])
        let q0      = cast(s32, samples[0])
        let q1      = cast(s32, samples[crossStep])
        let q2      = cast(s32, samples[2 * crossStep])
        let q3      = cast(s32, samples[3 * crossStep])
        if strong
        {
            let limit = 2 * tc
            samples[-crossStep]     = cast(u16, Math.clamp((p2 + 2 * p1 + 2 * p0 + 2 * q0 + q1 + 4) >> 3, p0 - limit, p0 + limit))
            samples[-2 * crossStep] = cast(u16, Math.clamp((p2 + p1 + p0 + q0 + 2) >> 2, p1 - limit, p1 + limit))
            samples[-3 * crossStep] = cast(u16, Math.clamp((2 * p3 + 3 * p2 + p1 + p0 + q0 + 4) >> 3, p2 - limit, p2 + limit))
            samples[0]              = cast(u16, Math.clamp((p1 + 2 * p0 + 2 * q0 + 2 * q1 + q2 + 4) >> 3, q0 - limit, q0 + limit))
            samples[crossStep]      = cast(u16, Math.clamp((p0 + q0 + q1 + q2 + 2) >> 2, q1 - limit, q1 + limit))
            samples[2 * crossStep]  = cast(u16, Math.clamp((p0 + q0 + q1 + 3 * q2 + 2 * q3 + 4) >> 3, q2 - limit, q2 + limit))
            continue
        }

        let step = (9 * (q0 - p0) - 3 * (q1 - p1) + 8) >> 4
        if Math.abs(step) >= tc * 10
        {
            continue
        }

        let delta = Math.clamp(step, -tc, tc)
        let half  = tc >> 1
        samples[-crossStep] = cast(u16, Math.clamp(p0 + delta, 0, maximum))
        samples[0] = cast(u16, Math.clamp(q0 - delta, 0, maximum))
        if filterP
        {
            let move = Math.clamp((((p2 + p0 + 1) >> 1) - p1 + delta) >> 1, -half, half)
            samples[-2 * crossStep] = cast(u16, Math.clamp(p1 + move, 0, maximum))
        }

        if filterQ
        {
            let move = Math.clamp((((q2 + q0 + 1) >> 1) - q1 - delta) >> 1, -half, half)
            samples[crossStep] = cast(u16, Math.clamp(q1 + move, 0, maximum))
        }
    }
}

// Filters the lines of one chroma edge, clause 8.7.2.5.8.
#[Swag.NoInline]
func filterDeepChromaEdge(origin: [*] u16, lineStep, crossStep: s64, count: u32, tc, maximum: s32)
{
    for line in cast(s64, count)
    {
        let samples = origin + line * lineStep
        let p1      = cast(s32, samples[-2 * crossStep])
        let p0      = cast(s32, samples[-crossStep])
        let q0      = cast(s32, samples[0])
        let q1      = cast(s32, samples[crossStep])
        let delta   = Math.clamp((((q0 - p0) << 2) + p1 - q1 + 4) >> 3, -tc, tc)
        samples[-crossStep] = cast(u16, Math.clamp(p0 + delta, 0, maximum))
        samples[0] = cast(u16, Math.clamp(q0 - delta, 0, maximum))
    }
}

// Applies a band offset to the samples of one line, from its saved copy.
#[Swag.NoInline]
func filterDeepSaoBand(destination: [*] u16, source: [*] const u16, count: u64, offsets: [*] const s16, band: u8, bitDepth: u32)
{
    let maximum = cast(s32, (1_u32 << bitDepth) - 1)
    for column in count
    {
        let sample = cast(s32, source[column])
        let entry  = ((sample >> (bitDepth - 5)) - cast(s32, band)) & 31
        let offset = entry < 4 ? cast(s32, offsets[entry + 1]) : 0
        destination[column] = cast(u16, Math.clamp(sample + offset, 0, maximum))
    }
}

// Applies an edge offset to the samples of one line whose two neighbours exist.
#[Swag.NoInline]
func filterDeepSaoEdge(destination: [*] u16, centre, first, second: [*] const u16, count: u64, offsets: [*] const s16, maximum: u16)
{
    // How many neighbours are above the sample, less how many are below, selects the offset.
    const Entries: [5] u8 = [4, 3, 0, 2, 1]
    for column in count
    {
        let sample = cast(s32, centre[column])
        let one    = cast(s32, first[column])
        let two    = cast(s32, second[column])
        let rank   = Math.sign(one - sample) + Math.sign(two - sample) + 2
        let value  = sample + cast(s32, offsets[Entries[rank]])
        destination[column] = cast(u16, Math.clamp(value, 0, cast(s32, maximum)))
    }
}

impl Decoder
{
    // Turns the coefficients of one block into residual samples, as `reconstructResidual` does, with
    // the ranges of clause 8.6.2 for extended precision and for any depth.
    #[Swag.NoInline]
    mtd reconstructWideResidual(block: *const TransformBlock)
    {
        let sps      = unwrap .activeSps
        let size     = block.size
        let count    = size * size
        let bitDepth = block.component ? sps.bitDepthChroma : sps.bitDepthLuma
        let range    = sps.log2TransformRange(block.component)
        if not block.bypass
        {
            .scaleWideCoefficients(block, bitDepth, range)
        }

        if block.bypass or block.transformSkip
        {
            // Half a turn of a small block is its samples in reverse order.
            let isRotated = size == 4 and block.isIntra and sps.transformSkipRotation
            let bdShift   = Math.max(20 - cast(s32, bitDepth), sps.extendedPrecision ? 11 : 0)
            let tsShift   = 5 + block.log2Size
            for index in count
            {
                let value = .wideCoefficients[isRotated ? count - 1 - index : index]
                if block.bypass
                {
                    .residual[index] = value
                }
                else
                {
                    .residual[index] = cast(s32, ((cast(s64, value) << tsShift) + (1_s64 << (bdShift - 1))) >> bdShift)
                }
            }

            if block.rdpcmMode != .None
            {
                restoreRdpcm(ref .residual[0], size, block.rdpcmMode)
            }

            return
        }

        // The columns come first, and what they leave is clipped to the range of a coefficient.
        let isSine  = block.isIntra and size == 4 and not block.component
        let limit   = 1_s64 << range
        var line: [32] s64
        var pending = .coefficientColumns
        while pending
        {
            let x = Math.trailingZeros(pending)
            pending &= pending - 1
            let column = cast([*] s32, ref .wideCoefficients[x])
            if isSine
            {
                inverseWideSineLine(ref line[0], column, size)
            }
            else
            {
                inverseWideLine(ref line[0], column, size, size, .coefficientRows[x])
            }

            for y in size
            {
                column[y * size] = cast(s32, Math.clamp((line[y] + 64) >> 7, -limit, limit - 1))
            }
        }

        let bdShift  = Math.max(20 - cast(s32, bitDepth), sps.extendedPrecision ? 11 : 0)
        let rounding = 1_s64 << (bdShift - 1)
        for y in size
        {
            let row = cast([*] const s32, ref .wideCoefficients[y * size])
            if isSine
            {
                inverseWideSineLine(ref line[0], row, 1)
            }
            else
            {
                inverseWideLine(ref line[0], row, 1, size, .coefficientColumns)
            }

            for x in size
            {
                .residual[y * size + x] = cast(s32, (line[x] + rounding) >> bdShift)
            }
        }
    }

    // Scales the parsed coefficients in place, clause 8.6.3.
    private mtd scaleWideCoefficients(block: *const TransformBlock, bitDepth, range: u32)
    {
        let sps        = unwrap .activeSps
        let pps        = unwrap .activePps
        let size       = block.size
        let bdShift    = bitDepth + block.log2Size + 10 - range
        let scale      = cast(s32, LevelScale[block.qp % 6])
        let shift      = cast(u32, block.qp / 6)
        let isFlat     = not sps.scalingListEnabled or (block.transformSkip and size > 4)
        let matrixId   = (block.isIntra ? 0_u32 : 3_u32) + block.component
        var columnMask = .coefficientColumns
        while columnMask
        {
            let x = Math.trailingZeros(columnMask)
            columnMask &= columnMask - 1
            var rowMask = .coefficientRows[x]
            while rowMask
            {
                let y = Math.trailingZeros(rowMask)
                rowMask &= rowMask - 1
                let index  = y * size + x
                let matrix = isFlat ? 16_s32 : cast(s32, .scalingFactor(ref pps.scalingLists, block.log2Size - 2, matrixId, x, y, size))
                .wideCoefficients[index] = scaleWideCoefficient(.wideCoefficients[index], scale * matrix, shift, bdShift, range)
            }
        }
    }

    // Predicts one component of an inter block, clauses 8.5.3.3.3 and 8.5.3.3.4.
    #[Swag.NoInline]
    mtd predictDeepInter(component: u32, x, y: s32, width, height: u32, motion: *const PuMotion, weighted: bool)
    {
        let sps         = unwrap .activeSps
        let frame       = unwrap .current
        let bitDepth    = component ? sps.bitDepthChroma : sps.bitDepthLuma
        let maximum     = cast(s32, (1_u32 << bitDepth) - 1)
        var predictions:      [ListCount, 64 * 64] s32
        var count       = 0_u32
        var weights, offsets: [ListCount] s32
        let denominator = component ? .header.chromaLog2WeightDenom : .header.lumaLog2WeightDenom
        for list in ListCount where (cast(u32, motion.predFlags) & (1_u32 << list)) != 0
        {
            let index     = cast(u32, motion.refIdx[list])
            let reference = .refList.frames[list, index]
            if not reference
            {
                return
            }

            .interpolateDeep(reference, component, x, y, width, height, motion.mv[list, 0], motion.mv[list, 1], ref predictions[count, 0])
            weights[count] = 1
            if weighted
            {
                let entry = ref .header.weights[list, index]
                let shift = sps.highPrecisionOffsets ? 0_u32 : bitDepth - 8
                weights[count] = component ? entry.chromaWeight[component - 1] : entry.lumaWeight
                offsets[count] = (component ? entry.chromaOffset[component - 1] : entry.lumaOffset) << shift
            }

            count += 1
        }

        // Without weights, the two lists are averaged as with weights of one and no denominator.
        let isPair   = count == 2
        let shift    = Math.max(2_u32, 14 - bitDepth) + (weighted ? denominator : 0_u32) + (isPair ? 1_u32 : 0_u32)
        let rounding = weighted and isPair ? (offsets[0] + offsets[1] + 1) << (shift - 1) : 1_s32 << (shift - 1)
        let added    = isPair ? 0 : offsets[0]
        let samples  = component ? frame.chromaAtMutable(component - 1, x, y) : frame.lumaAtMutable(x, y)
        let stride   = component ? frame.strideChroma : frame.strideLuma
        for row in height
        {
            let out = samples + cast(u64, row) * stride
            for column in width
            {
                let index = row * width + column
                var sum   = predictions[0, index] * weights[0]
                if isPair
                {
                    sum += predictions[1, index] * weights[1]
                }

                out[column] = cast(u16, Math.clamp(((sum + rounding) >> shift) + added, 0, maximum))
            }
        }
    }

    // Interpolates one block at the internal precision, clauses 8.5.3.3.3.2 and 8.5.3.3.3.3.
    private mtd interpolateDeep(reference: *Frame, component: u32, x, y: s32, width, height: u32, mvX, mvY: s16, out: [*] s32)
    {
        const Stride = 64_u32 + 7
        let sps       = unwrap .activeSps
        let bitDepth  = component ? sps.bitDepthChroma : sps.bitDepthLuma
        let shiftX    = component and sps.subWidthC == 2 ? 3_u32 : 2_u32
        let shiftY    = component and sps.subHeightC == 2 ? 3_u32 : 2_u32
        let fractionX = cast(u32, cast(s32, mvX) & ((1_s32 << shiftX) - 1))
        let fractionY = cast(u32, cast(s32, mvY) & ((1_s32 << shiftY) - 1))
        let taps      = component ? 4_u32 : 8_u32
        let before    = taps / 2 - 1
        var samples: [Stride * Stride] u16
        .gatherReference(reference, component, x + (cast(s32, mvX) >> shiftX), y + (cast(s32, mvY) >> shiftY), width, height, before, taps, ref samples[0], Stride)

        // The chroma filters are in eighths of a sample, and a full axis moves by quarters.
        var filterX, filterY: [8] s32
        for tap in taps
        {
            filterX[tap] = component ? ChromaFilter[fractionX << (3 - shiftX), tap] : LumaFilter[fractionX, tap]
            filterY[tap] = component ? ChromaFilter[fractionY << (3 - shiftY), tap] : LumaFilter[fractionY, tap]
        }

        // One axis alone keeps its whole samples at the same scale as a filtered one.
        let shift1 = Math.min(4_u32, bitDepth - 8)
        let shift3 = Math.max(2_u32, 14 - bitDepth)
        var lines: [Stride * 64] s32
        for row in height + taps - 1
        {
            for column in width
            {
                var sum = 0_s32
                for tap in taps
                {
                    sum += cast(s32, samples[row * Stride + column + tap]) * filterX[tap]
                }

                // The filter of a whole position is a single weight of 64.
                lines[row * 64 + column] = fractionX ? sum >> shift1 : sum >> 6
            }
        }

        for row in height
        {
            for column in width
            {
                if not fractionY
                {
                    let value = lines[(row + before) * 64 + column]
                    out[row * width + column] = fractionX ? value : value << shift3
                    continue
                }

                var sum = 0_s32
                for tap in taps
                {
                    sum += lines[(row + tap) * 64 + column] * filterY[tap]
                }

                out[row * width + column] = sum >> (fractionX ? 6_u32 : shift1)
            }
        }
    }
}
