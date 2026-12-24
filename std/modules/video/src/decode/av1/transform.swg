//! Format: AV1 inverse transforms.
//! Role: Turns dequantized coefficients into a residual and adds it to the prediction.
//
#global namespace Av1
#global internal

using Core, Core.Math

// Width by height, numbered as in the format.
enum TransformSize: u8
{
    Size4x4
    Size8x8
    Size16x16
    Size32x32
    Size64x64
    Size4x8
    Size8x4
    Size8x16
    Size16x8
    Size16x32
    Size32x16
    Size32x64
    Size64x32
    Size4x16
    Size16x4
    Size8x32
    Size32x8
    Size16x64
    Size64x16
}

// The transform down the columns, then the one along the rows, numbered as in the format.
enum TransformType: u8
{
    DctDct
    AdstDct
    DctAdst
    AdstAdst
    FlipAdstDct
    DctFlipAdst
    FlipAdstFlipAdst
    AdstFlipAdst
    FlipAdstAdst
    Identity
    DctIdentity
    IdentityDct
    AdstIdentity
    IdentityAdst
    FlipAdstIdentity
    IdentityFlipAdst
}

const TransformWidthLog2:  [19] u8 = [2, 3, 4, 5, 6, 2, 3, 3, 4, 4, 5, 5, 6, 2, 4, 3, 5, 4, 6]
const TransformHeightLog2: [19] u8 = [2, 3, 4, 5, 6, 3, 2, 4, 3, 5, 4, 6, 5, 4, 2, 5, 3, 6, 4]

private enum LineTransform: u8
{
    Dct
    Adst
    FlipAdst
    Identity
}

private const ColumnTransforms: [16] LineTransform = [
    .Dct, .Adst, .Dct, .Adst, .FlipAdst, .Dct, .FlipAdst, .Adst, .FlipAdst, .Identity,
    .Dct, .Identity, .Adst, .Identity, .FlipAdst, .Identity]
private const RowTransforms: [16] LineTransform = [
    .Dct, .Dct, .Adst, .Adst, .Dct, .FlipAdst, .FlipAdst, .FlipAdst, .Adst, .Identity,
    .Identity, .Dct, .Identity, .Adst, .Identity, .FlipAdst]

// Bits dropped between the two passes, by transform size.
private const RowShifts: [19] u8 = [0, 1, 2, 2, 2, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1, 2, 2, 2, 2]

// Transforms a side of four lines by the asymmetric sine.
private func inverseAdst4!{V}(at: [*] const V)->[4] V
{
    // 4096 times the sines of the format.
    const Sin1 = 1321_s32
    const Sin2 = 2482_s32
    const Sin3 = 3344_s32
    const Sin4 = 3803_s32
    #static if V == Simd.S32x8
    {
        let first  = at[0] * Sin1 + at[2] * Sin4 + at[3] * Sin2
        let second = at[0] * Sin2 - at[2] * Sin1 - at[3] * Sin4
        let middle = at[1] * Sin3
        let third  = (at[0] - at[2] + at[3]) * Sin3
        return [(first + middle + 2048) >> 12, (second + middle + 2048) >> 12, (third + 2048) >> 12, (first + second - middle + 2048) >> 12]
    }
    else
    {
        return [
            sumFour!{V, Sin1, Sin3, Sin4, Sin2}(at), sumFour!{V, Sin2, Sin3, -Sin1, -Sin4}(at),
            sumFour!{V, Sin3, 0, -Sin3, Sin3}(at), sumFour!{V, Sin4, -Sin3, Sin2, -Sin1}(at)]
    }
}

// Rounds the sum of four lines of words weighed by factors in units of 1 / 4096.
#[Swag.Inline]
private func sumFour!{V, A: s32, B: s32, C: s32, D: s32}(at: [*] const V)->V
{
    const Outer = (A & 0xFFFF) | (B << 16)
    const Inner = (C & 0xFFFF) | (D << 16)
    #static if V == Simd.S16x16
    {
        let outer = cast #bit(V, Simd.splatWide(Outer))
        let inner = cast #bit(V, Simd.splatWide(Inner))
        let half  = Simd.splatWide(2048_s32)
        let zero  = cast #bit(Simd.U16x16, at[0])
        let one   = cast #bit(Simd.U16x16, at[1])
        let two   = cast #bit(Simd.U16x16, at[2])
        let three = cast #bit(Simd.U16x16, at[3])
        let low   = Simd.mulAddPairs(cast #bit(V, Simd.interleaveLow(zero, one)), outer) + Simd.mulAddPairs(cast #bit(V, Simd.interleaveLow(two, three)), inner)
        let high  = Simd.mulAddPairs(cast #bit(V, Simd.interleaveHigh(zero, one)), outer) + Simd.mulAddPairs(cast #bit(V, Simd.interleaveHigh(two, three)), inner)
        return Simd.packSigned((low + half) >> 12, (high + half) >> 12)
    }
    else
    {
        let outer = cast #bit(V, Simd.splat(Outer))
        let inner = cast #bit(V, Simd.splat(Inner))
        let half  = Simd.splat(2048_s32)
        let zero  = cast #bit(Simd.U16x8, at[0])
        let one   = cast #bit(Simd.U16x8, at[1])
        let two   = cast #bit(Simd.U16x8, at[2])
        let three = cast #bit(Simd.U16x8, at[3])
        let low   = Simd.mulAddPairs(cast #bit(V, Simd.interleaveLow(zero, one)), outer) + Simd.mulAddPairs(cast #bit(V, Simd.interleaveLow(two, three)), inner)
        let high  = Simd.mulAddPairs(cast #bit(V, Simd.interleaveHigh(zero, one)), outer) + Simd.mulAddPairs(cast #bit(V, Simd.interleaveHigh(two, three)), inner)
        return Simd.packSigned((low + half) >> 12, (high + half) >> 12)
    }
}

// Adds a line to itself. Words saturate.
#[Swag.Inline]
private func doubleLanes!{V}(value: V)->V
{
    #static if V == Simd.S32x8
    {
        return value + value
    }
    else
    {
        return Simd.addSaturating(value, value)
    }
}

#[Swag.Inline]
private func copyLines!{V, Size: u32}(at: [*] V, lines: [Size] V)
{
    for index in Size
    {
        at[index] = lines[index]
    }
}

private func transformLines!{V, Size: u32}(at: [*] V, kind: LineTransform, active: u32, limits: *const LaneLimits)
{
    switch kind
    {
    case .Dct:
        #static if Size == 4
        {
            copyLines!{V, 4}(at, inverseDct!{V, 4, 4}(at, 1, limits))
        }
        else if Size == 8
        {
            copyLines!{V, 8}(at, inverseDct!{V, 8, 8}(at, 1, limits))
        }
        else
        {
            if active <= 8
            {
                copyLines!{V, Size}(at, inverseDct!{V, Size, 8}(at, 1, limits))
            }
            else if Size == 16 or active <= 16
            {
                copyLines!{V, Size}(at, inverseDct!{V, Size, 16}(at, 1, limits))
            }
            else
            {
                #static if Size >= 32
                {
                    copyLines!{V, Size}(at, inverseDct!{V, Size, 32}(at, 1, limits))
                }
            }
        }

    case .Adst, .FlipAdst:
        #static if Size == 4
        {
            copyLines!{V, 4}(at, inverseAdst4!{V}(at))
        }
        else if Size == 8
        {
            copyLines!{V, 8}(at, adstLines8Of8!{V}(at, limits))
        }
        else if Size == 16
        {
            copyLines!{V, 16}(at, active <= 8 ? adstLines16Of8!{V}(at, limits) : adstLines16Of16!{V}(at, limits))
        }

    case .Identity:
        for index in active
        {
            let value = at[index]
            #static if Size == 4
            {
                at[index] = value + scaleLanes!{V, 1697}(value)
            }
            else if Size == 8
            {
                at[index] = doubleLanes!{V}(value)
            }
            else if Size == 16
            {
                at[index] = doubleLanes!{V}(value) + scaleLanes!{V, 3394}(value)
            }
            else
            {
                at[index] = doubleLanes!{V}(doubleLanes!{V}(value))
            }
        }
    }
}

// Replaces lines by their transform. Only the first `active` ones may differ from zero. `Side` is the
// longest side of the block rounded to 8, 16 or 64, which limits the storage and the code of small ones.
private func transformSide!{V, Side: u32}(at: [*] V, kind: LineTransform, sizeLog2, active: u32, limits: *const LaneLimits)
{
    #static if Side == 8
    {
        if sizeLog2 == 2
        {
            transformLines!{V, 4}(at, kind, active, limits)
        }
        else
        {
            transformLines!{V, 8}(at, kind, active, limits)
        }
    }
    else if Side == 16
    {
        switch sizeLog2
        {
        case 2:  transformLines!{V, 4}(at, kind, active, limits)
        case 3:  transformLines!{V, 8}(at, kind, active, limits)
        default: transformLines!{V, 16}(at, kind, active, limits)
        }
    }
    else
    {
        switch sizeLog2
        {
        case 3:  transformLines!{V, 8}(at, kind, active, limits)
        case 4:  transformLines!{V, 16}(at, kind, active, limits)
        case 5:  transformLines!{V, 32}(at, kind, active, limits)
        default: transformLines!{V, 64}(at, kind, active, limits)
        }
    }
}

// Exchanges the rows and columns of eight by eight words or double words.
#[Swag.Inline]
private func turnLanes!{V}(lines: *[8] V)
{
    #static if V == Simd.S16x8
    {
        Simd.transpose8x8(cast(*[8] Simd.U16x8, lines))
    }
    else
    {
        var pairs: [8] Simd.U64x4
        for index in 4_u32
        {
            let first  = cast #bit(Simd.U32x8, (deref lines)[2 * index])
            let second = cast #bit(Simd.U32x8, (deref lines)[2 * index + 1])
            pairs[2 * index]     = cast #bit(Simd.U64x4, Simd.interleaveLow(first, second))
            pairs[2 * index + 1] = cast #bit(Simd.U64x4, Simd.interleaveHigh(first, second))
        }

        // Each half holds rows 0 to 3, then 4 to 7, of the columns `index` and `index` + 4.
        const Lows:  Simd.U64x4 = [0, 1, 4, 5]
        const Highs: Simd.U64x4 = [2, 3, 6, 7]
        for index in 2_u32
        {
            let topLow     = Simd.interleaveLow(pairs[index], pairs[index + 2])
            let topHigh    = Simd.interleaveHigh(pairs[index], pairs[index + 2])
            let bottomLow  = Simd.interleaveLow(pairs[index + 4], pairs[index + 6])
            let bottomHigh = Simd.interleaveHigh(pairs[index + 4], pairs[index + 6])
            (deref lines)[2 * index]     = cast #bit(V, Simd.permute2(topLow, bottomLow, Lows))
            (deref lines)[2 * index + 1] = cast #bit(V, Simd.permute2(topHigh, bottomHigh, Lows))
            (deref lines)[2 * index + 4] = cast #bit(V, Simd.permute2(topLow, bottomLow, Highs))
            (deref lines)[2 * index + 5] = cast #bit(V, Simd.permute2(topHigh, bottomHigh, Highs))
        }
    }
}

// The shape of one block for both passes.
private struct TransformJob
{
    widthLog2:  u32
    heightLog2: u32
    columns:    u32     // The leading ones that may differ from zero, a multiple of 8 or the whole side.
    rows:       u32
    rowShift:   u32
    rowKind:    LineTransform
    columnKind: LineTransform
    bitDepth:   u32
}

private func laneLimits(bits: u32)->LaneLimits
{
    return {Simd.splatWide(-(1_s32 << (bits - 1))), Simd.splatWide((1_s32 << (bits - 1)) - 1)}
}

// Transforms the rows of a block, eight at a time as `V`, into the `C` values the columns start with.
private func transformRows!{V, C, Side: u32}(passed: [*] C, coefficients: [*] s32, job: TransformJob)
{
    let width      = 1_u32 << job.widthLog2
    let codedWidth = min(width, 32_u32)
    let skewed     = job.widthLog2 + 1 == job.heightLog2 or job.heightLog2 + 1 == job.widthLog2
    let limits     = laneLimits(job.bitDepth + 8)
    let limits2    = laneLimits(max(job.bitDepth + 6, 16_u32))
    let codedRows  = min(1_u32 << job.heightLog2, 8_u32)
    var at: [Side] V
    for group in (job.rows + 7) / 8
    {
        let source = coefficients + group * 8 * codedWidth
        var start  = 0_u32
        while start < job.columns
        {
            var lines: [8] V
            for row in codedRows
            {
                let line = source + row * codedWidth + start
                var values: Simd.S32x8
                if codedWidth == 4
                {
                    values = Simd.join(Simd.load(line), Simd.splat(0_s32))
                }
                else
                {
                    values = Simd.loadWide(line)
                }

                #static if V == Simd.S16x8
                {
                    lines[row] = Simd.packSigned(values)
                }
                else
                {
                    lines[row] = values
                }
            }

            turnLanes!{V}(ref lines)
            for index in min(width, 8_u32)
            {
                at[start + index] = skewed ? scaleLanes!{V, 2896}(lines[index]) : lines[index]
            }

            start += 8
        }

        for index in job.columns until codedWidth
        {
            at[index] = splatLanes!{V}(0)
        }

        transformSide!{V, Side}(at.buffer, job.rowKind, job.widthLog2, job.columns, ref limits)

        // A flipped transform stores its results backwards.
        let half = splatLanes!{V}(job.rowShift ? 1_s32 << (job.rowShift - 1) : 0_s32)
        start = 0
        while start < width
        {
            var lines: [8] C
            for index in min(width, 8_u32)
            {
                let value = at[job.rowKind == .FlipAdst ? width - 1 - start - index : start + index]
                #static if V == Simd.S16x8
                {
                    lines[index] = Simd.addSaturating(value, half) >> job.rowShift
                }
                else if C == Simd.S16x8
                {
                    lines[index] = Simd.packSigned((value + half) >> job.rowShift)
                }
                else
                {
                    lines[index] = max(min((value + half) >> job.rowShift, limits2.high), limits2.low)
                }
            }

            turnLanes!{C}(ref lines)
            for row in codedRows
            {
                passed[(group * 8 + row) * (Side / 8) + start / 8] = lines[row]
            }

            start += 8
        }
    }
}

// Transforms the columns of a block, as many as `V` holds at a time, and adds them to the samples.
private func transformColumns!{T, V, Side: u32}(destination: [*] T, stride: u32, passed: [*] const u8, job: TransformJob)
{
    const Lanes = V == Simd.S16x16 ? 16_u32 : 8_u32
    const Bytes = V == Simd.S32x8 ? 4_u32 : 2_u32     // Those of one value of `passed`.
    let width   = 1_u32 << job.widthLog2
    let height  = 1_u32 << job.heightLog2
    let limits  = laneLimits(max(job.bitDepth + 6, 16_u32))
    let maximum = maximumSample!{T}(job.bitDepth)
    var at: [Side] V
    var start   = 0_u32
    while start < width
    {
        let input = passed + start * Bytes
        for row in job.rows
        {
            at[row] = cast([*] const V, input + row * Side * Bytes)[0]
        }

        for row in job.rows until min(height, 32_u32)
        {
            at[row] = splatLanes!{V}(0)
        }

        transformSide!{V, Side}(at.buffer, job.columnKind, job.heightLog2, job.rows, ref limits)
        for row in height
        {
            let line  = destination + cast(u64, row) * stride + start
            let value = at[job.columnKind == .FlipAdst ? height - 1 - row : row]
            #static if V == Simd.S16x16
            {
                addResidual!{T}(line, Simd.addSaturating(value, Simd.splatWide(8_s16)) >> 4, 16, maximum)
            }
            else if V == Simd.S16x8
            {
                addResidual!{T}(line, Simd.addSaturating(value, Simd.splat(8_s16)) >> 4, min(width, 8_u32), maximum)
            }
            else
            {
                addResidual!{T}(line, Simd.packSigned((value + 8) >> 4), min(width, 8_u32), maximum)
            }
        }

        start += Lanes
    }
}

// Adds `count` differences to samples: 4 or 8.
#[Swag.Inline]
private func addResidual!{T}(line: [*] T, residual: Simd.S16x8, count: u32, maximum: s32)
{
    #static if T == u8
    {
        if count == 4
        {
            let before = cast #bit(Simd.U8x16, Simd.splat(cast([*] const u32, line)[0]))
            let sum    = Simd.addSaturating(cast #bit(Simd.S16x8, Simd.widenLow(before)), residual)
            Simd.storeLow4(line, Simd.packUnsigned(sum, sum))
        }
        else
        {
            let before = cast #bit(Simd.U8x16, Simd.splat(cast([*] const u64, line)[0]))
            let sum    = Simd.addSaturating(cast #bit(Simd.S16x8, Simd.widenLow(before)), residual)
            Simd.storeLow8(line, Simd.packUnsigned(sum, sum))
        }
    }
    else
    {
        let before = count == 4 ? cast #bit(Simd.S16x8, Simd.splat(cast([*] const u64, line)[0])) : cast #bit(Simd.S16x8, Simd.load(line))
        let sum    = max(min(Simd.addSaturating(before, residual), Simd.splat(cast(s16, maximum))), Simd.splat(0_s16))
        if count == 4
        {
            Simd.storeLow8(cast([*] u8, line), cast #bit(Simd.U8x16, sum))
        }
        else
        {
            Simd.store(line, cast #bit(Simd.U16x8, sum))
        }
    }
}

// Adds sixteen differences to samples.
#[Swag.Inline]
private func addResidual!{T}(line: [*] T, residual: Simd.S16x16, count: u32, maximum: s32)
{
    #static if T == u8
    {
        let before = cast #bit(Simd.S16x16, Simd.widen(Simd.load(line)))
        Simd.store(line, Simd.packUnsigned(Simd.addSaturating(before, residual)))
    }
    else
    {
        let before = cast #bit(Simd.S16x16, Simd.loadWide(line))
        let sum    = max(min(Simd.addSaturating(before, residual), Simd.splatWide(cast(s16, maximum))), Simd.splatWide(0_s16))
        Simd.store(line, cast #bit(Simd.U16x16, sum))
    }
}

// Adds the transform of a lone first coefficient, the same difference for the whole block.
private func addFlatTransform!{T}(destination: [*] T, stride: u32, coefficient: s32, job: TransformJob)
{
    #[Swag.Inline]
    func scale(value: s32)->s32 => cast(s32, (cast(s64, value) * 2896 + 2048) >> 12)

    let bits    = max(job.bitDepth + 6, 16_u32)
    let maximum = maximumSample!{T}(job.bitDepth)
    let width   = 1_u32 << job.widthLog2
    let height  = 1_u32 << job.heightLog2
    let skewed  = job.widthLog2 + 1 == job.heightLog2 or job.heightLog2 + 1 == job.widthLog2
    let across  = roundShift(scale(skewed ? scale(coefficient) : coefficient), job.rowShift)
    let value   = roundShift(scale(clamp(across, -(1_s32 << (bits - 1)), (1_s32 << (bits - 1)) - 1)), 4)
    let wide    = Simd.splatWide(cast(s16, clamp(value, -32768, 32767)))
    for row in height
    {
        let line = destination + cast(u64, row) * stride
        if width <= 8
        {
            addResidual!{T}(line, Simd.lowHalf(wide), width, maximum)
            continue
        }

        for group in width / 16
        {
            addResidual!{T}(line + group * 16, wide, 16, maximum)
        }
    }
}

// Adds the residual of a lossless block, which goes through a Hadamard transform.
private func addLosslessTransform!{T}(destination: [*] T, stride: u32, coefficients: [*] const s32, bitDepth: u32)
{
    #[Swag.Inline]
    func turn(values: [4] s32, shift: u32)->[4] s32
    {
        var a = values[0] >> shift
        var c = values[1] >> shift
        var d = values[2] >> shift
        var b = values[3] >> shift
        a += c
        d -= b
        let e = (a - d) >> 1
        b = e - b
        c = e - c
        return [a - b, b, c, d + c]
    }

    var rows: [4, 4] s32
    for row in 4_u32
    {
        let line = coefficients + row * 4
        rows[row] = turn([line[0], line[1], line[2], line[3]], 2)
    }

    let maximum = maximumSample!{T}(bitDepth)
    for column in 4_u32
    {
        let values = turn([rows[0, column], rows[1, column], rows[2, column], rows[3, column]], 0)
        for row in 4_u32
        {
            let output = destination + cast(u64, row) * stride + column
            output[0] = cast(T, clamp(cast(s32, output[0]) + values[row], 0, maximum))
        }
    }
}

// Adds the inverse transform of a block to its prediction, and clears the coefficients it read.
//
// `coefficients` holds the dequantized block row by row, each limited to `bitDepth` + 8 signed bits.
// A row holds min(32, width) of them, as sides of 64 samples only code their first 32.
// `columns` and `rows` count the leading ones that may differ from zero, from 1 to 32: the smaller,
// the faster. A lossless block is always 4x4 and ignores `kind`.
//
// Blocks whose sums between two steps leave the range the format allows saturate in some way.
func addInverseTransform!{T}(destination: [*] T, stride: u32, coefficients: [*] s32, size: TransformSize, kind: TransformType, lossless: bool, columns, rows, bitDepth: u32)
{
    let widthLog2  = cast(u32, TransformWidthLog2[cast(u32, size)])
    let heightLog2 = cast(u32, TransformHeightLog2[cast(u32, size)])
    let codedWidth = min(1_u32 << widthLog2, 32_u32)
    let codedRows  = min((rows + 7) & ~7_u32, 1_u32 << heightLog2)
    if lossless
    {
        addLosslessTransform!{T}(destination, stride, coefficients, bitDepth)
        Memory.clear(coefficients, 16 * #sizeof(s32))
        return
    }

    let job = TransformJob{
        widthLog2: widthLog2, heightLog2: heightLog2, columns: min((columns + 7) & ~7_u32, codedWidth), rows: codedRows,
        rowShift: RowShifts[cast(u32, size)], rowKind: RowTransforms[cast(u32, kind)], columnKind: ColumnTransforms[cast(u32, kind)], bitDepth: bitDepth}
    if columns == 1 and rows == 1 and kind == .DctDct
    {
        addFlatTransform!{T}(destination, stride, coefficients[0], job)
        coefficients[0] = 0
        return
    }

    let side = max(widthLog2, heightLog2)
    if side <= 3
    {
        addShapedTransform!{T, 8}(destination, stride, coefficients, job)
    }
    else if side == 4
    {
        addShapedTransform!{T, 16}(destination, stride, coefficients, job)
    }
    else
    {
        addShapedTransform!{T, 64}(destination, stride, coefficients, job)
    }

    Memory.clear(coefficients, codedRows * codedWidth * #sizeof(s32))
}

private func addShapedTransform!{T, Side: u32}(destination: [*] T, stride: u32, coefficients: [*] s32, job: TransformJob)
{
    // Between both passes a row holds `Side` values, as whole vectors for the columns.
    const Vectors = min(Side, 32_u32) * Side / 8
    #static if T == u16
    {
        if job.bitDepth > 10
        {
            var deep: [Vectors] Simd.S32x8
            transformRows!{Simd.S32x8, Simd.S32x8, Side}(deep.buffer, coefficients, job)
            transformColumns!{T, Simd.S32x8, Side}(destination, stride, cast([*] const u8, deep.buffer), job)
            return
        }
    }

    var passed: [Vectors] Simd.S16x8
    #static if T == u8
    {
        transformRows!{Simd.S16x8, Simd.S16x8, Side}(passed.buffer, coefficients, job)
    }
    else
    {
        transformRows!{Simd.S32x8, Simd.S16x8, Side}(passed.buffer, coefficients, job)
    }

    if job.widthLog2 <= 3
    {
        transformColumns!{T, Simd.S16x8, Side}(destination, stride, cast([*] const u8, passed.buffer), job)
        return
    }

    #static if Side > 8
    {
        transformColumns!{T, Simd.S16x16, Side}(destination, stride, cast([*] const u8, passed.buffer), job)
    }
}
