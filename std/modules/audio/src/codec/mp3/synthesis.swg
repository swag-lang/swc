//! Format: MPEG-1, MPEG-2, and MPEG-2.5 Layer III packet decoder component.
//! Supported: Layer III at every sampling frequency and bit rate of the three versions, mono, dual channel, joint stereo with mid/side and intensity coupling, long, short and mixed blocks, and the bit reservoir.
//! Not supported: Layer I, free-format streams, and the CRC the frame header may carry.
//! Role: This file owns what turns spectral lines back into samples: reordering, alias reduction, the inverse transform, and the polyphase filter bank.
//
#global #[Swag.StrictSafety]
#global namespace Mp3
#global internal

using Core

// Spectral lines of one granule of one channel.
//
// The 576 lines of a granule are 32 subbands of 18, in that order: line `band * 18 + index`.
alias Granule576     = [576] f32
alias SubbandOverlap = [18, 32] f32

private const FilterHistory = 32_u64
private const FilterMask    = FilterHistory - 1

// Four windows can start three rows apart and read fifteen more rows each.
private const FilterMirrorRows = 18_u64
private const FilterRows       = FilterHistory + FilterMirrorRows

// What one channel carries from one granule to the next.
//
// The inverse transform of a granule overlaps the one before it, and the filter bank looks back
// over the last sixteen blocks it produced, so a channel cannot be decoded from its own granule
// alone. A seek resets both.
struct ChannelState
{
    overlap:      SubbandOverlap              // Second half of the previous inverse transform, grouped by time slot.
    filter:       [FilterRows * 32] f32       // Even and odd bins for paired samples.
    firstHistory: [FilterHistory * 2] f32     // Two copies let one load cross the history wrap.
    overlapEnd:   u32                         // Exclusive upper bound of the saved overlap.
    filterAt:     u64                         // Newest block of the delay line.
}

impl ChannelState
{
    // Restores the state a decode starts from, which is what a seek needs.
    mtd reset()
    {
        for slot in 18_u64
        {
            Slice.clear(.overlap[slot])
        }

        Slice.clear(.filter)
        Slice.clear(.firstHistory)
        .overlapEnd = 0
        .filterAt   = 0
    }
}

// Puts the lines of the short-block region back in subband order.
//
// Inside one scalefactor band a short block stores its three windows one after another, which is
// the order the entropy coder wants; the transform wants the three interleaved. `bands` lists the
// width of each window of each band, three entries per band, and `firstBand` is where the short
// region starts — nonzero only for a mixed block, whose first bands stay long.
func reorderShortBlocks(lines: [..] f32, bands: [..] const u8, firstBand, firstLine: u32)
{
    var scratch: Granule576
    var source  = firstLine
    var band    = cast(u64, firstBand)
    var written = 0_u64

    while band < bands.count
    {
        let width = cast(u32, bands[band])
        if not width
        {
            break
        }

        band += 3

        if source + width * 3 > 576
        {
            break
        }

        for index in width
        {
            for window in 3_u32
            {
                scratch[written + cast(u64, (index * 3 + window))] = lines[source + window * width + index]
            }
        }

        written += cast(u64, width) * 3
        source  += width * 3
    }

    for index in written
    {
        lines[cast(u64, firstLine) + index] = scratch[index]
    }
}

// Undoes the aliasing the encoder's polyphase analysis left between neighbouring subbands.
//
// The eight samples on each side of a subband boundary are rotated back by the normative
// coefficients. A short block was never aliased this way, so `subbandCount` stops before its
// first subband.
func reduceAlias(lines: [..] f32, subbandCount: u32)
{
    using Math.Simd
    const Reverse = cast(U32x4, [3_u32, 2, 1, 0])
    for subband in 1 until subbandCount
    {
        let boundary = cast(u64, subband) * 18
        for group in 2_u64
        {
            let i     = group * 4
            let below = boundary - i - 4
            let above = boundary + i
            let a     = permute(Slice.loadAt!{F32x4}(lines, below), Reverse)
            let b     = Slice.loadAt!{F32x4}(lines, above)
            let cs    = Slice.loadAt!{F32x4}(AliasCs, i)
            let ca    = Slice.loadAt!{F32x4}(AliasCa, i)
            Slice.storeAt(lines, below, permute(a * cs - b * ca, Reverse))
            Slice.storeAt(lines, above, b * cs + a * ca)
        }
    }
}

// Reciprocals for a cosine half-angle split. A DCT-II uses angle pi*(i+1/2)/N,
// and a DCT-IV reduces to a DCT-II with half that angle.
private func buildCosineReciprocals!{N: u64}(divisor: f64)->[N] f32
{
    var factors: #returntype
    for i in N
    {
        let angle = Math.ConstF64.Pi * (cast(f64, i) + 0.5) / divisor
        factors[i] = cast(f32, (0.5 / Math.cos(angle)))
    }

    return factors
}

private func buildDct9Matrix()->[9, 4] f32
{
    var matrix: #returntype
    for k in 9_u64
    {
        for i in 4_u64
        {
            let angle = Math.ConstF64.Pi * (cast(f64, i) + 0.5) * cast(f64, k) / 9.0
            matrix[k, i] = cast(f32, Math.cos(angle))
        }
    }

    return matrix
}

private const Dct9Matrix = #run buildDct9Matrix()

#[Swag.Inline]
private func dct9Bin!{T, K: u64}(pairs: [..] const T, middle: T)->T
{
    var sum: T
    #static if (K & 1) == 0
    {
        #static if (K & 2) == 0
        {
            sum = middle
        }
        else
        {
            sum = -middle
        }
    }

    sum += pairs[0] * Dct9Matrix[K, 0]
    sum += pairs[1] * Dct9Matrix[K, 1]
    sum += pairs[2] * Dct9Matrix[K, 2]
    sum += pairs[3] * Dct9Matrix[K, 3]
    return sum
}

// The outer pairs form independent even and odd cosine sums. Finish the
// even outputs before loading the odd differences to limit live vectors.
#[Swag.Inline]
private func factoredDct9!{T}(input: [..] const T, output: [..] T)
{
    scope
    {
        let s0     = input[0] + input[8]
        let s1     = input[1] + input[7]
        let s2     = input[2] + input[6]
        let s3     = input[3] + input[5]
        let middle = input[4]

        const C20  = 0.939692621_f32
        const C100 = -0.173648178_f32
        const C140 = -0.766044443_f32
        let u       = s0 - s3
        let v       = s2 - s3
        let even0   = u * C20 + v * C100
        let even1   = u * C100 + v * C140
        let balance = s1 * 0.5 - middle
        let sides   = s0 + s2 + s3
        output[0] = middle + s1 + sides
        output[2] = even0 + balance
        output[4] = even0 + even1 - balance
        output[6] = sides * 0.5 - s1 - middle
        output[8] = -even1 - balance
    }

    scope
    {
        let d0 = input[0] - input[8]
        let d1 = input[1] - input[7]
        let d2 = input[2] - input[6]
        let d3 = input[3] - input[5]

        const C30 = 0.866025404_f32
        const C50 = 0.642787610_f32
        const C70 = 0.342020143_f32
        let difference = d3 - d2
        let odd0       = (d0 + d3) * C50 + difference * C70
        let odd1       = (d0 + d2) * C70 - difference * C50
        let middle     = d1 * C30
        output[1] = odd0 + odd1 + middle
        output[3] = (d0 - d2 - d3) * C30
        output[5] = odd0 - middle
        output[7] = odd1 - middle
    }
}

// Lee's even half supplies even indices. Each odd bin adds its next neighbor.
#[Swag.Inline]
private func mergeDctHalves!{N: u64, T}(input: [..] const T, output: [..] T)
{
    const Half = N / 2
    for i in Half - 1
    {
        output[2 * i]     = input[i]
        output[2 * i + 1] = input[Half + i] + input[Half + i + 1]
    }

    output[N - 2] = input[Half - 1]
    output[N - 1] = input[N - 1]
}

#[Swag.Inline]
private func writeDct4!{T, Step: u64, AddOddNeighbors: bool}(a, b, c, d: T, output: [..] T)
{
    const Factors = #run buildCosineReciprocals!{2}(4_f64)
    let evenLo = a + d
    let evenHi = b + c
    let oddLo  = (a - d) * Factors[0]
    let oddHi  = (b - c) * Factors[1]
    let last   = (oddLo - oddHi) * 0.707106781
    let bin0   = evenLo + evenHi
    let bin1   = (oddLo + oddHi) + last
    let bin2   = (evenLo - evenHi) * 0.707106781
    #static if AddOddNeighbors
    {
        output[0]        = bin0 + bin1
        output[Step]     = bin1 + bin2
        output[2 * Step] = bin2 + last
        output[3 * Step] = last
    }
    else
    {
        output[0]        = bin0
        output[Step]     = bin1
        output[2 * Step] = bin2
        output[3 * Step] = last
    }
}

#[Swag.Inline]
private func writeDct8!{T, Step: u64}(input: [..] const T, output: [..] T)
{
    const Factors = #run buildCosineReciprocals!{4}(8_f64)
    let a = input[0]
    let b = input[1]
    let c = input[2]
    let d = input[3]
    let e = input[4]
    let f = input[5]
    let g = input[6]
    let h = input[7]
    writeDct4!{T, 2 * Step, false}(a + h, b + g, c + f, d + e, output)
    writeDct4!{T, 2 * Step, true}((a - h) * Factors[0], (b - g) * Factors[1],
                                  (c - f) * Factors[2], (d - e) * Factors[3], output[Step to])
}

// Unnormalized DCT-II: X[k] = sum_i x[i] cos(pi*(i+1/2)*k/N).
//
// Pairing opposite input samples separates even and odd outputs. Lee's half-angle factor
// reduces each half to a DCT-II again. The only odd lengths reached are the MP3 IMDCT
// leaves of three and nine points. Each layer exchanges the input and output buffers,
// so recursion needs no separate arrays for its even and odd branches.
#[Swag.Inline]
private func dct!{N: u64, T}(input: [..] T, output: [..] T)
{
    #static if N == 2
    {
        output[0] = input[0] + input[1]
        output[1] = (input[0] - input[1]) * 0.707106781
    }
    else if N == 4
    {
        writeDct4!{T, 1, false}(input[0], input[1], input[2], input[3], output)
    }
    else if N == 8
    {
        writeDct8!{T, 1}(input, output)
    }
    else if N == 3
    {
        let ends = input[0] + input[2]
        output[0] = ends + input[1]
        output[1] = (input[0] - input[2]) * 0.866025404
        output[2] = ends * 0.5 - input[1]
    }
    else if N == 9 and T == Math.Simd.F32x4
    {
        factoredDct9!{T}(input, output)
    }
    else if N == 9
    {
        const Half = N / 2
        var sums, differences: [Half] T
        for i in Half
        {
            let first = input[i]
            let last  = input[N - 1 - i]
            sums[i]        = first + last
            differences[i] = first - last
        }

        output[0] = dct9Bin!{T, 0}(sums, input[Half])
        output[1] = dct9Bin!{T, 1}(differences, input[Half])
        output[2] = dct9Bin!{T, 2}(sums, input[Half])
        output[3] = dct9Bin!{T, 3}(differences, input[Half])
        output[4] = dct9Bin!{T, 4}(sums, input[Half])
        output[5] = dct9Bin!{T, 5}(differences, input[Half])
        output[6] = dct9Bin!{T, 6}(sums, input[Half])
        output[7] = dct9Bin!{T, 7}(differences, input[Half])
        output[8] = dct9Bin!{T, 8}(sums, input[Half])
    }
    else
    {
        const Half    = N / 2
        const Factors = #run buildCosineReciprocals!{Half}(cast(f64, N))
        for i in Half
        {
            let first = input[i]
            let last  = input[N - 1 - i]
            output[i]        = first + last
            output[Half + i] = (first - last) * Factors[i]
        }

        dct!{Half, T}(output, input)
        dct!{Half, T}(output[Half to], input[Half to])

        mergeDctHalves!{N, T}(input, output)
    }
}

// The inverse MDCT is a DCT-IV shifted by N/2 bins. The cosine sum identity gives each
// DCT-IV bin by adding adjacent DCT-II bins of the scaled input, with bin N equal to zero.
#[Swag.Inline]
private func scaledCosineTransform!{N: u64, T}(input: [..] const T, stride: u64, bins: [..] T)
{
    const Factors = #run buildCosineReciprocals!{N}(cast(f64, 2 * N))
    #static if N == 18
    {
        // Apply the input scaling while forming the first DCT-II butterfly.
        const Half  = N / 2
        const Pairs = #run buildCosineReciprocals!{Half}(cast(f64, N))
        var work: [N] T
        for i in Half
        {
            let first = input[i * stride] * Factors[i]
            let j     = N - 1 - i
            let last  = input[j * stride] * Factors[j]
            bins[i]        = first + last
            bins[Half + i] = (first - last) * Pairs[i]
        }

        dct!{Half, T}(bins, work)
        dct!{Half, T}(bins[Half to], work[Half to])
        mergeDctHalves!{N, T}(work, bins)
    }
    else
    {
        var scaled: [N] T
        for i in N
        {
            scaled[i] = input[i * stride] * Factors[i]
        }

        dct!{N, T}(scaled, bins)
    }
}

// A short block combines three overlapping windows.
private func transformShort!{T}(input: [..] const T, raw: [..] T)
{
    for window in 3_u64
    {
        var bins: [7] T     // Last bin is the zero sentinel.
        scaledCosineTransform!{6, T}(input[window to], 3, bins)

        let start = 6 * window + 6
        for i in 3_u64
        {
            let first = bins[i + 3] + bins[i + 4]
            let last  = -(bins[2 - i] + bins[3 - i])
            raw[start + i]      += first * BlockWindow[2, i]
            raw[start + 5 - i]  += -first * BlockWindow[2, 5 - i]
            raw[start + 6 + i]  += last * BlockWindow[2, 6 + i]
            raw[start + 11 - i] += last * BlockWindow[2, 11 - i]
        }
    }
}

// Produce the current block and its saved overlap directly from the long transform's
// symmetric bins. The short transform accumulates its three windows before adding overlap.
//
// 'overlap' holds a row of 32 subbands for each time slot, and 'subband' is the first one of 'T'.
private func transformOverlap!{T}(input: [..] T, overlap: [..] [32] f32, subband, blockType: u32)
{
    if blockType == 2
    {
        var raw: [36] T
        transformShort!{T}(input, raw)
        for i in 18_u64
        {
            input[i] = raw[i] + Slice.loadAt!{T}(overlap[i], subband)
            Slice.storeAt(overlap[i], subband, raw[18 + i])
        }

        return
    }

    // The extra zero bin completes the adjacent-bin sum at the end of the DCT-II.
    var bins: [19] T
    scaledCosineTransform!{18, T}(input, 1, bins)
    for i in 9_u64
    {
        let first  = bins[9 + i] + bins[10 + i]
        let last   = -(bins[8 - i] + bins[9 - i])
        let mirror = 17 - i
        input[i]      = first * BlockWindow[blockType, i] + Slice.loadAt!{T}(overlap[i], subband)
        input[mirror] = -first * BlockWindow[blockType, mirror] + Slice.loadAt!{T}(overlap[mirror], subband)
        Slice.storeAt(overlap[i], subband, last * BlockWindow[blockType, 18 + i])
        Slice.storeAt(overlap[mirror], subband, last * BlockWindow[blockType, 18 + mirror])
    }
}

private func inverseTransform(lines: [..] f32, overlap: [..] [32] f32, subband: u32, blockType: u32)
{
    let base = cast(u64, subband) * 18
    transformOverlap!{f32}(lines[base to], overlap, subband, blockType)
}

// Vector lanes hold the same time or frequency slot in four adjacent subbands.
// Their overlap is already contiguous. Each subband's time samples remain contiguous
// for the polyphase pass that follows.
private func inverseTransform4(lines: [..] f32, overlap: [..] [32] f32, subband, blockType: u32)
{
    using Math.Simd
    let base = cast(u64, subband) * 18
    var input: [18] F32x4

    // Four contiguous time slots per subband form a tile to transpose into SIMD lanes.
    for group in 4_u64
    {
        let slot = group * 4
        let at   = base + slot
        var rows: [4] U32x4 = [
            cast #bit(U32x4, Slice.loadAt!{F32x4}(lines, at)),
            cast #bit(U32x4, Slice.loadAt!{F32x4}(lines, at + 18)),
            cast #bit(U32x4, Slice.loadAt!{F32x4}(lines, at + 36)),
            cast #bit(U32x4, Slice.loadAt!{F32x4}(lines, at + 54))]
        transpose4x4(ref rows)
        for lane in 4_u64
        {
            input[slot + lane] = cast #bit(F32x4, rows[lane])
        }
    }

    // Read slots 14 to 17 together and use only the last two columns.
    let tail   = base + 14
    let row0   = cast #bit(U32x4, Slice.loadAt!{F32x4}(lines, tail))
    let row1   = cast #bit(U32x4, Slice.loadAt!{F32x4}(lines, tail + 18))
    let row2   = cast #bit(U32x4, Slice.loadAt!{F32x4}(lines, tail + 36))
    let row3   = cast #bit(U32x4, Slice.loadAt!{F32x4}(lines, tail + 54))
    let pair01 = cast #bit(U64x2, Swag.vecInterleaveHi(row0, row1))
    let pair23 = cast #bit(U64x2, Swag.vecInterleaveHi(row2, row3))
    input[16] = cast #bit(F32x4, Swag.vecInterleaveLo(pair01, pair23))
    input[17] = cast #bit(F32x4, Swag.vecInterleaveHi(pair01, pair23))

    transformOverlap!{F32x4}(input, overlap, subband, blockType)

    // Transpose back after windowing and overlap so synthesis can read continuous time slots.
    for group in 4_u64
    {
        let slot = group * 4
        let at   = base + slot
        var rows: [4] U32x4 = [
            cast #bit(U32x4, input[slot]), cast #bit(U32x4, input[slot + 1]),
            cast #bit(U32x4, input[slot + 2]), cast #bit(U32x4, input[slot + 3])]
        transpose4x4(ref rows)
        Slice.storeAt(lines, at, cast #bit(F32x4, rows[0]))
        Slice.storeAt(lines, at + 18, cast #bit(F32x4, rows[1]))
        Slice.storeAt(lines, at + 36, cast #bit(F32x4, rows[2]))
        Slice.storeAt(lines, at + 54, cast #bit(F32x4, rows[3]))
    }

    let slot16     = cast #bit(U32x4, input[16])
    let slot17     = cast #bit(U32x4, input[17])
    let subbands01 = cast #bit(U64x2, Swag.vecInterleaveLo(slot16, slot17))
    let subbands23 = cast #bit(U64x2, Swag.vecInterleaveHi(slot16, slot17))
    let output     = base + 16
    Slice.storeAt(lines, output, subbands01[0])
    Slice.storeAt(lines, output + 18, subbands01[1])
    Slice.storeAt(lines, output + 36, subbands23[0])
    Slice.storeAt(lines, output + 54, subbands23[1])
}

// Encoder low-pass filters often leave the top subbands identically zero. Only
// the preceding window contributes there, up to the previous overlap bound.
// Return the exclusive upper bound of the current spectrum for the next granule.
func inverseTransformBands(lines: [..] f32, overlap: [..] [32] f32, start, end, blockType: u32, overlapEnd = 32_u32)->u32
{
    using Math.Simd
    var active = end
    while active > start
    {
        let base = cast(u64, (active - 1)) * 18
        let bits = (cast #bit(U32x4, Slice.loadAt!{F32x4}(lines, base)) |
                    cast #bit(U32x4, Slice.loadAt!{F32x4}(lines, base + 4)) |
                    cast #bit(U32x4, Slice.loadAt!{F32x4}(lines, base + 8)) |
                    cast #bit(U32x4, Slice.loadAt!{F32x4}(lines, base + 12))) & 0x7FFFFFFF_u32
        if anyTrue(bits != splat(0_u32)) or
           lines[base + 16] != 0 or
           lines[base + 17] != 0
        {
            break
        }

        active -= 1
    }

    var subband = start
    while subband + 4 <= end and subband < active
    {
        inverseTransform4(lines, overlap, subband, blockType)
        subband += 4
    }

    while subband < active
    {
        inverseTransform(lines, overlap, subband, blockType)
        subband += 1
    }

    // Above the previous overlap bound the untouched spectral lines are already zero.
    let drainEnd = Math.min(end, overlapEnd)
    while subband < drainEnd
    {
        let base = cast(u64, subband) * 18
        for i in 18_u64
        {
            lines[base + i]     = overlap[i][subband]
            overlap[i][subband] = 0
        }

        subband += 1
    }

    return active > start ? active : 0
}

// Negates every second sample of every second subband, which is what puts the filter bank input
// back in phase after the inverse transform.
func invertFrequencies(lines: [..] f32, end: u32)
{
    var subband = 1_u64
    while subband < end
    {
        let base  = subband * 18
        var index = 1_u64
        while index < 18
        {
            lines[base + index] = -lines[base + index]
            index += 2
        }

        subband += 2
    }
}

// Samples i and 32-i use the same DCT bins. Fold the reflection and the sign
// of the odd-delay history bins into their window coefficients once.
private func buildMirroredWeights()->[2, 16, 4] Math.Simd.F32x4
{
    var weights: #returntype
    for tap in 16_u64
    {
        let oddSign = (tap & 1) == 0 ? 1_f32 : -1_f32
        for group in 4_u64
        {
            var left, right: [4] f32
            for lane in 4_u64
            {
                let i = group * 4 + lane + 1
                left[lane]  = SynthesisWindow[tap * 32 + i] * oddSign
                right[lane] = -SynthesisWindow[tap * 32 + 32 - i]
            }

            weights[0, tap, group] = cast(Math.Simd.F32x4, left)
            weights[1, tap, group] = cast(Math.Simd.F32x4, right)
        }
    }

    return weights
}

private const MirroredWeights = #run buildMirroredWeights()

#[Swag.Inline]
private func addMirroredPair!{Tap: u64}(history: [..] const f32, group: u64, left, right: *Math.Simd.F32x4)
{
    const Even = 2 * Tap * 32
    const Odd  = Even + 32 + 16
    let lane   = group * 4
    let first  = Slice.loadAt!{Math.Simd.F32x4}(history, Even + lane)
    let second = Slice.loadAt!{Math.Simd.F32x4}(history, Odd + lane)
    deref left  += first * MirroredWeights[0, 2 * Tap, group]
    deref left  += second * MirroredWeights[0, 2 * Tap + 1, group]
    deref right += first * MirroredWeights[1, 2 * Tap, group]
    deref right += second * MirroredWeights[1, 2 * Tap + 1, group]
}

// Repeats a row of the delay line past its end, for the windows that read across the wrap.
#[Swag.Inline]
private func mirrorFilterRow(state: *ChannelState, row: u64)
{
    let from = row * 32
    let last = from + FilterHistory * 32
    for lane in 8_u64
    {
        Slice.storeAt(state.filter, last + 4 * lane, Slice.loadAt!{Math.Simd.F32x4}(state.filter, from + 4 * lane))
    }
}

// Store each DCT bin once for the reflected windows that read this history row.
// The time slot is the lane of each vector.
private func saveSynthesisBins!{Lane: u64}(state: *ChannelState, halves: [..] const Math.Simd.F32x4)
{
    state.filterAt = (state.filterAt + FilterMask) & FilterMask
    let newest = state.filter[state.filterAt * 32 until state.filterAt * 32 + 32]

    // The DCT's even and odd results stay separate until the history write.
    let even = halves
    let odd  = halves[16 to]
    for i in 7_u64
    {
        newest[2 * i]     = odd[8 + i][Lane]
        newest[2 * i + 1] = even[9 + i][Lane]
    }

    newest[14] = odd[15][Lane]
    newest[15] = 0
    for i in 8_u64
    {
        newest[16 + 2 * i] = odd[7 - i][Lane]
        newest[17 + 2 * i] = even[7 - i][Lane]
    }

    // The mirrored rows let each 16-tap window read across the wrap.
    if state.filterAt < FilterMirrorRows
    {
        mirrorFilterRow(state, state.filterAt)
    }

    let first = even[8][Lane]
    state.firstHistory[state.filterAt] = first
    state.firstHistory[state.filterAt + FilterHistory] = first
}

// Write the same four adjacent history bins for four consecutive time slots.
#[Swag.Inline]
private func storeHistoryTile(filter: [..] f32, first, second, third, fourth, offset: u64, a, b, c, d: Math.Simd.F32x4)
{
    using Math.Simd
    let x   = cast #bit(U32x4, a)
    let y   = cast #bit(U32x4, b)
    let z   = cast #bit(U32x4, c)
    let w   = cast #bit(U32x4, d)
    let xy0 = cast #bit(U64x2, interleaveLow(x, y))
    let xy1 = cast #bit(U64x2, interleaveHigh(x, y))
    let zw0 = cast #bit(U64x2, interleaveLow(z, w))
    let zw1 = cast #bit(U64x2, interleaveHigh(z, w))
    Slice.storeAt(filter, first + offset, cast #bit(F32x4, interleaveLow(xy0, zw0)))
    Slice.storeAt(filter, second + offset, cast #bit(F32x4, interleaveHigh(xy0, zw0)))
    Slice.storeAt(filter, third + offset, cast #bit(F32x4, interleaveLow(xy1, zw1)))
    Slice.storeAt(filter, fourth + offset, cast #bit(F32x4, interleaveHigh(xy1, zw1)))
}

private func saveSynthesisBins4(state: *ChannelState, halves: [..] const Math.Simd.F32x4)
{
    using Math.Simd
    let oldest = (state.filterAt + FilterMask) & FilterMask
    let first  = oldest * 32
    let second = ((oldest + FilterHistory - 1) & FilterMask) * 32
    let third  = ((oldest + FilterHistory - 2) & FilterMask) * 32
    let fourth = ((oldest + FilterHistory - 3) & FilterMask) * 32
    let even   = halves
    let odd    = halves[16 to]
    for group in 3_u64
    {
        let bin = 8 + 2 * group
        storeHistoryTile(state.filter, first, second, third, fourth, group * 4, odd[bin], even[bin + 1], odd[bin + 1], even[bin + 2])
    }

    storeHistoryTile(state.filter, first, second, third, fourth, 12, odd[14], even[15], odd[15], splat(0_f32))
    for group in 4_u64
    {
        let bin = 7 - 2 * group
        storeHistoryTile(state.filter, first, second, third, fourth, 16 + group * 4, odd[bin], even[bin], odd[bin - 1], even[bin - 1])
    }

    let starts = even[8]
    for lane in 4_u64
    {
        let at = (oldest + FilterHistory - lane) & FilterMask
        if at < FilterMirrorRows
        {
            mirrorFilterRow(state, at)
        }

        state.firstHistory[at] = starts[lane]
        state.firstHistory[at + FilterHistory] = starts[lane]
    }

    state.filterAt = (oldest + FilterHistory - 3) & FilterMask
}

private func buildFirstSampleWeights()->[16] f32
{
    var weights: #returntype
    for tap in 16_u64
    {
        weights[tap] = (tap & 1) == 0 ? SynthesisWindow[tap * 32] : -SynthesisWindow[tap * 32]
    }

    return weights
}

private const FirstSampleWeights = #run buildFirstSampleWeights()

// Each lane is the first sample of one time slot, ordered newest to oldest.
private func synthesizeFirstSamples(state: *const ChannelState, at: u64)->Math.Simd.F32x4
{
    using Math.Simd
    let newest = state.firstHistory[at to]
    var samples: F32x4
    for tap in 16_u64
    {
        samples += Slice.loadAt!{F32x4}(newest, tap) * FirstSampleWeights[tap]
    }

    return samples
}

private func synthesizeBlock(state: *const ChannelState, at: u64, destination: [..] f32)
{
    using Math.Simd
    const Reverse = cast(U32x4, [3_u32, 2, 1, 0])
    let history = state.filter[at * 32 to]
    for group in 4_u64
    {
        var left, right: F32x4
        addMirroredPair!{0}(history, group, ref left, ref right)
        addMirroredPair!{1}(history, group, ref left, ref right)
        addMirroredPair!{2}(history, group, ref left, ref right)
        addMirroredPair!{3}(history, group, ref left, ref right)
        addMirroredPair!{4}(history, group, ref left, ref right)
        addMirroredPair!{5}(history, group, ref left, ref right)
        addMirroredPair!{6}(history, group, ref left, ref right)
        addMirroredPair!{7}(history, group, ref left, ref right)

        // The final stores meet at sample 16. Its even-delay bin is zero,
        // so both lanes produce the same sample.
        Slice.storeAt(destination, 1 + group * 4, left)
        Slice.storeAt(destination, 28 - group * 4, permute(right, Reverse))
    }
}

// The four slots use the same window coefficients with consecutive history rows.
private func synthesizeBlockFour(state: *const ChannelState, at: u64, destination: [..] f32)
{
    using Math.Simd
    const Reverse = cast(U32x4, [3_u32, 2, 1, 0])
    let history = state.filter[at * 32 to]
    for group in 4_u64
    {
        var aLeft, bLeft, cLeft, dLeft:     F32x4
        var aRight, bRight, cRight, dRight: F32x4
        let lane      = group * 4
        let column    = history[lane to]
        var evenOlder = Slice.loadAt!{F32x4}(column, 32)
        var evenNewer = Slice.loadAt!{F32x4}(column, 0)
        var oddOlder  = Slice.loadAt!{F32x4}(column, 80)
        var oddNewer  = Slice.loadAt!{F32x4}(column, 48)
        for pair in 8_u64
        {
            let tap  = 2 * pair
            let even = pair * 64
            let odd  = even + 48

            // This tap's later two slots were the first two two taps earlier.
            let leftEven  = MirroredWeights[0, tap, group]
            let rightEven = MirroredWeights[1, tap, group]
            cLeft     += evenOlder * leftEven
            cRight    += evenOlder * rightEven
            dLeft     += evenNewer * leftEven
            dRight    += evenNewer * rightEven
            evenOlder = Slice.loadAt!{F32x4}(column, even + 96)
            evenNewer = Slice.loadAt!{F32x4}(column, even + 64)
            aLeft     += evenOlder * leftEven
            aRight    += evenOlder * rightEven
            bLeft     += evenNewer * leftEven
            bRight    += evenNewer * rightEven

            let leftOdd  = MirroredWeights[0, tap + 1, group]
            let rightOdd = MirroredWeights[1, tap + 1, group]
            cLeft    += oddOlder * leftOdd
            cRight   += oddOlder * rightOdd
            dLeft    += oddNewer * leftOdd
            dRight   += oddNewer * rightOdd
            oddOlder = Slice.loadAt!{F32x4}(column, odd + 96)
            oddNewer = Slice.loadAt!{F32x4}(column, odd + 64)
            aLeft    += oddOlder * leftOdd
            aRight   += oddOlder * rightOdd
            bLeft    += oddNewer * leftOdd
            bRight   += oddNewer * rightOdd
        }

        let left  = 1 + lane
        let right = 28 - lane
        Slice.storeAt(destination, left, aLeft)
        Slice.storeAt(destination, right, permute(aRight, Reverse))
        Slice.storeAt(destination, left + 32, bLeft)
        Slice.storeAt(destination, right + 32, permute(bRight, Reverse))
        Slice.storeAt(destination, left + 64, cLeft)
        Slice.storeAt(destination, right + 64, permute(cRight, Reverse))
        Slice.storeAt(destination, left + 96, dLeft)
        Slice.storeAt(destination, right + 96, permute(dRight, Reverse))
    }
}

// The opposite subbands form the first DCT-II butterfly. Load them directly into
// the two half-size transforms instead of staging a copy of all 32 subbands.
#[Swag.Inline]
private func polyphaseHalves(lines: [..] const f32, start: u64, halves: [..] Math.Simd.F32x4)
{
    using Math.Simd
    const Outer = #run buildCosineReciprocals!{16}(32_f64)
    const Inner = #run buildCosineReciprocals!{8}(16_f64)
    var quarters: [4, 8] F32x4
    for i in 8_u64
    {
        let j         = 15 - i
        let low       = Slice.loadAt!{F32x4}(lines, i * 18 + start)
        let high      = Slice.loadAt!{F32x4}(lines, (31 - i) * 18 + start)
        let otherLow  = Slice.loadAt!{F32x4}(lines, j * 18 + start)
        let otherHigh = Slice.loadAt!{F32x4}(lines, (31 - j) * 18 + start)
        let even      = low + high
        let odd       = (low - high) * Outer[i]
        let evenPair  = otherLow + otherHigh
        let oddPair   = (otherLow - otherHigh) * Outer[j]
        quarters[0, i] = even + evenPair
        quarters[1, i] = (even - evenPair) * Inner[i]
        quarters[2, i] = odd + oddPair
        quarters[3, i] = (odd - oddPair) * Inner[i]
    }

    var partial: [8] F32x4
    writeDct8!{F32x4, 2}(quarters[0], halves)
    writeDct8!{F32x4, 1}(quarters[1], partial)
    for i in 7_u64
    {
        halves[2 * i + 1] = partial[i] + partial[i + 1]
    }

    halves[15] = partial[7]

    // The following window reads neighboring sums of the odd half. Combine
    // them directly from its two DCT-II branches after computing both.
    writeDct8!{F32x4, 1}(quarters[2], quarters[0])
    writeDct8!{F32x4, 1}(quarters[3], partial)
    for i in 7_u64
    {
        let odd = partial[i] + partial[i + 1]
        halves[16 + 2 * i] = quarters[0, i] + odd
        halves[17 + 2 * i] = odd + quarters[0, i + 1]
    }

    halves[30] = quarters[0, 7] + partial[7]
    halves[31] = partial[7]
}

// Turns the 32 by 18 subband samples of one granule into 576 output samples.
//
// Each vector lane holds a different time slot. The last four-slot input overlaps
// the previous group by two slots, so the widest read ends at the last sample.
func synthesizeGranule(state: *ChannelState, lines: [..] const f32, destination: [..] f32)
{
    for group in 5_u64
    {
        let first = group * 4
        let start = Math.min(first, 14)
        var halves: [32] Math.Simd.F32x4
        polyphaseHalves(lines, start, halves)

        if first == start
        {
            saveSynthesisBins4(state, halves)
        }
        else
        {
            saveSynthesisBins!{2}(state, halves)
            saveSynthesisBins!{3}(state, halves)
        }

        // Keep all sixteen taps of the earliest slot after saving the later three.
        let at     = state.filterAt
        let starts = synthesizeFirstSamples(state, at)
        let pcm    = destination[first * 32 to]
        if first == start
        {
            pcm[0]  = starts[3]
            pcm[32] = starts[2]
            pcm[64] = starts[1]
            pcm[96] = starts[0]
            synthesizeBlockFour(state, at, pcm)
        }
        else
        {
            pcm[0]  = starts[1]
            pcm[32] = starts[0]
            synthesizeBlock(state, (at + 1) & FilterMask, pcm)
            synthesizeBlock(state, at, pcm[32 to])
        }
    }
}
