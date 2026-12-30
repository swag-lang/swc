//! Format: Portable Network Graphics (PNG) encoder component.
//! Supported: 8-bit grayscale and RGB/BGR images with optional alpha, PNG filters, Deflate compression, and optional Adam7 interlacing.
//! Not supported: APNG animation, palette generation, and non-8-bit output.
//! Role: This file owns PNG encoder filter selection.
//
// @LICENCE: BSD-2-Clause
// @ORIGIN: libspng, https://github.com/randy408/libspng
// @MODIFIED: Ported and modified for Swag.
// @NOTICE: /THIRDPARTY.md#libspng

#global #[Swag.StrictSafety]
#global namespace Png

using Core, Core.Errors

// Scores one filtered byte: the closer to zero it encodes, the cheaper Deflate stores it.
//
// PNG writes the residual as a byte, so the score is read off that wrapped value and is never
// negative. Scoring the signed difference instead lets a noisy row cancel itself out and score
// as well as a flat one, which is how a bad filter gets chosen.
#[Swag.Inline]
func residualScore(value: u8)->s32 => Math.abs(cast(s32, cast #bit(s8, value)))

// The byte residual is signed for scoring. Reinterpret its absolute value as
// unsigned so -128 contributes 128, then sum into the two packed accumulators.
#[Swag.Inline]
func accumulateResidual(total: Math.Simd.U64x2, residual, zero: Math.Simd.U8x16)->Math.Simd.U64x2
{
    let magnitude = cast #bit(Math.Simd.U8x16, Math.abs(cast #bit(Math.Simd.S8x16, residual)))
    return total + Math.Simd.absoluteDifferences(magnitude, zero)
}

#[Swag.Inline]
func accumulateResidual(total: Math.Simd.U64x4, residual, zero: Math.Simd.U8x32)->Math.Simd.U64x4
{
    let magnitude = cast #bit(Math.Simd.U8x32, Math.abs(cast #bit(Math.Simd.S8x32, residual)))
    return total + Math.Simd.absoluteDifferences(magnitude, zero)
}

#[Swag.Inline]
private func storeFilterBytes!{Swap16: bool}(destination: [..] u8, offset: u64, residual: Math.Simd.U8x16)
{
    #static if Swap16
    {
        Slice.storeAt(destination, offset, Math.Simd.shuffle(residual, Swap16Bytes))
    }
    else
    {
        Slice.storeAt(destination, offset, residual)
    }
}

// The byte swap stays inside each word, so the wide shuffle repeats it in both halves.
#[Swag.Inline]
private func storeFilterBytes!{Swap16: bool}(destination: [..] u8, offset: u64, residual: Math.Simd.U8x32)
{
    #static if Swap16
    {
        Slice.storeAt(destination, offset, Math.Simd.shuffle(residual, Swap16BytesWide))
    }
    else
    {
        Slice.storeAt(destination, offset, residual)
    }
}

func filterUpRow!{Swap16: bool = false}(source, previous: [..] const u8, destination: [..] u8)
{
    let count = source.count
    const VectorBytes   = #sizeof(Math.Simd.U8x16)
    const WideBytes     = #sizeof(Math.Simd.U8x32)
    const BatchBytes    = 2 * WideBytes
    const OutputByteXor = Swap16 ? 1_u64 : 0_u64
    var offset = 0_u64
    while count - offset >= BatchBytes
    {
        storeFilterBytes!{Swap16}(destination, offset, Slice.loadAt!{Math.Simd.U8x32}(source, offset) - Slice.loadAt!{Math.Simd.U8x32}(previous, offset))
        storeFilterBytes!{Swap16}(destination, offset + WideBytes, Slice.loadAt!{Math.Simd.U8x32}(source, offset + WideBytes) - Slice.loadAt!{Math.Simd.U8x32}(previous, offset + WideBytes))
        offset += BatchBytes
    }

    while count - offset >= VectorBytes
    {
        storeFilterBytes!{Swap16}(destination, offset, Slice.loadAt!{Math.Simd.U8x16}(source, offset) - Slice.loadAt!{Math.Simd.U8x16}(previous, offset))
        offset += VectorBytes
    }

    while offset < count
    {
        destination[offset ^ OutputByteXor] = cast #bit(u8, (source[offset] - #wrap previous[offset]))
        offset += 1
    }
}

func filterSubRow!{Swap16: bool = false}(source: [..] const u8, destination: [..] u8, bytesPerPixel: u64)
{
    let count = source.count
    const VectorBytes   = #sizeof(Math.Simd.U8x16)
    const WideBytes     = #sizeof(Math.Simd.U8x32)
    const BatchBytes    = 2 * WideBytes
    const OutputByteXor = Swap16 ? 1_u64 : 0_u64
    var offset = 0_u64
    while offset < bytesPerPixel and offset < count
    {
        destination[offset ^ OutputByteXor] = source[offset]
        offset += 1
    }

    while count - offset >= BatchBytes
    {
        storeFilterBytes!{Swap16}(destination, offset, Slice.loadAt!{Math.Simd.U8x32}(source, offset) - Slice.loadAt!{Math.Simd.U8x32}(source, offset - bytesPerPixel))
        storeFilterBytes!{Swap16}(destination, offset + WideBytes, Slice.loadAt!{Math.Simd.U8x32}(source, offset + WideBytes) - Slice.loadAt!{Math.Simd.U8x32}(source, offset + WideBytes - bytesPerPixel))
        offset += BatchBytes
    }

    while count - offset >= VectorBytes
    {
        storeFilterBytes!{Swap16}(destination, offset, Slice.loadAt!{Math.Simd.U8x16}(source, offset) - Slice.loadAt!{Math.Simd.U8x16}(source, offset - bytesPerPixel))
        offset += VectorBytes
    }

    while offset < count
    {
        destination[offset ^ OutputByteXor] = cast #bit(u8, (source[offset] - #wrap source[offset - bytesPerPixel]))
        offset += 1
    }
}

private func filterPredictorRows!{Up: bool}(input: [..] const u8, output: [..] u8, rowBytes, pixelBytes: u64)->bool
{
    if not rowBytes or rowBytes == Swag.U64.Max or not pixelBytes or pixelBytes > rowBytes
    {
        return false
    }

    let stride = rowBytes + 1
    let count  = output.count / stride
    if output.count % stride or input.count != count * rowBytes
    {
        return false
    }

    for row in count
    {
        let source      = input[row * rowBytes until (row + 1) * rowBytes]
        let destination = output[row * stride until (row + 1) * stride]
        #static if Up
        {
            destination[0] = 2
            if row
            {
                filterUpRow(source, input[(row - 1) * rowBytes until row * rowBytes], destination[1 to])
            }
            else
            {
                Slice.copy(destination[1 to], source)
            }
        }
        else
        {
            destination[0] = 1
            filterSubRow(source, destination[1 to], pixelBytes)
        }
    }

    return true
}

// Writes PNG Sub residuals from packed scanlines into separate storage, with one filter
// byte before each output row. `pixelBytes` is the byte distance to the previous pixel.
// Returns false without writing if the row geometry or slice lengths are inconsistent.
public func filterSubPredictorRows(input: [..] const u8, output: [..] u8, rowBytes, pixelBytes: u64)->bool
{
    return filterPredictorRows!{false}(input, output, rowBytes, pixelBytes)
}

// Writes PNG Up residuals from packed scanlines into separate storage.
//
// Each output row starts with filter byte 2, followed by differences from the previous
// input row. The first row uses a zero predictor. `input` and `output` must be disjoint.
// Returns false without writing if the row size or slice lengths are inconsistent.
public func filterUpPredictorRows(input: [..] const u8, output: [..] u8, rowBytes: u64)->bool
{
    return filterPredictorRows!{true}(input, output, rowBytes, 1)
}

// Scores the None filter, or the Up filter when 'up' is set.
//
// Both read their predictor straight out of memory, which is what lets one loop serve them.
func filterSumIndependent(source, previous: [..] const u8, up: bool)->s32
{
    let count  = source.count
    let zero   = Math.Simd.splatWide(0_u8)
    var total  = Math.Simd.splatWide(0_u64)
    var offset = 0_u64
    if up
    {
        while count - offset >= 32
        {
            total  = accumulateResidual(total, Slice.loadAt!{Math.Simd.U8x32}(source, offset) - Slice.loadAt!{Math.Simd.U8x32}(previous, offset), zero)
            offset += 32
        }
    }
    else
    {
        while count - offset >= 32
        {
            total  = accumulateResidual(total, Slice.loadAt!{Math.Simd.U8x32}(source, offset), zero)
            offset += 32
        }
    }

    var sum = cast(s32, Math.Simd.sum(total))
    while offset < count
    {
        var residual = source[offset]
        if up
        {
            residual = cast #bit(u8, (residual - #wrap previous[offset]))
        }

        sum    += residualScore(residual)
        offset += 1
    }

    return sum
}

func filterSumSub(source: [..] const u8, bytesPerPixel: u64)->s32
{
    let count  = source.count
    let prefix = Math.min(count, bytesPerPixel)
    var sum    = 0_s32
    for i in prefix
    {
        sum += residualScore(source[i])
    }

    if count > prefix
    {
        sum += filterSumIndependent(source[prefix to], source[prefix - bytesPerPixel until count - bytesPerPixel], true)
    }

    return sum
}

// Averages the left and up bytes downward, the way the PNG predictor defines it.
//
// 'average' rounds up, so the carry has to come back out; both operands are bytes, so the
// correction is exactly the low bit of their difference.
#[Swag.Inline]
func averagePredictor(left, up: Math.Simd.U8x16)->Math.Simd.U8x16 => Math.Simd.average(left, up) - ((left ^ up) & 1_u8)
#[Swag.Inline]
func averagePredictor(left, up: Math.Simd.U8x32)->Math.Simd.U8x32 => Math.Simd.average(left, up) - ((left ^ up) & 1_u8)

func filterAverageRow(source, previous: [..] const u8, destination: [..] u8, bytesPerPixel: u64)
{
    let count = source.count
    const VectorBytes = #sizeof(Math.Simd.U8x16)
    const WideBytes   = #sizeof(Math.Simd.U8x32)
    const BatchBytes  = 2 * WideBytes
    var offset = 0_u64
    while offset < bytesPerPixel and offset < count
    {
        let average = cast(u16, previous[offset]) / 2
        destination[offset] = cast #bit(u8, (source[offset] - #wrap average))
        offset += 1
    }

    while count - offset >= BatchBytes
    {
        for batch in 2_u32
        {
            let index   = offset + batch * WideBytes
            let average = averagePredictor(Slice.loadAt!{Math.Simd.U8x32}(source, index - bytesPerPixel), Slice.loadAt!{Math.Simd.U8x32}(previous, index))
            Slice.storeAt(destination, index, Slice.loadAt!{Math.Simd.U8x32}(source, index) - average)
        }

        offset += BatchBytes
    }

    while count - offset >= VectorBytes
    {
        let average = averagePredictor(Slice.loadAt!{Math.Simd.U8x16}(source, offset - bytesPerPixel), Slice.loadAt!{Math.Simd.U8x16}(previous, offset))
        Slice.storeAt(destination, offset, Slice.loadAt!{Math.Simd.U8x16}(source, offset) - average)
        offset += VectorBytes
    }

    while offset < count
    {
        let average = (cast(u16, source[offset - bytesPerPixel]) + previous[offset]) / 2
        destination[offset] = cast #bit(u8, (source[offset] - #wrap average))
        offset += 1
    }
}

func filterSumAverage(source, previous: [..] const u8, bytesPerPixel: u64)->s32
{
    let count  = source.count
    let zero   = Math.Simd.splat(0_u8)
    let prefix = Math.min(count, bytesPerPixel)
    var sum    = 0_s32
    for i in prefix
    {
        let average = cast(u8, (cast(u16, previous[i]) / 2))
        sum += residualScore(cast #bit(u8, (source[i] - #wrap average)))
    }

    let zeroWide  = Math.Simd.splatWide(0_u8)
    var totalWide = Math.Simd.splatWide(0_u64)
    var offset    = prefix
    while count - offset >= 32
    {
        let average = averagePredictor(Slice.loadAt!{Math.Simd.U8x32}(source, offset - bytesPerPixel), Slice.loadAt!{Math.Simd.U8x32}(previous, offset))
        totalWide = accumulateResidual(totalWide, Slice.loadAt!{Math.Simd.U8x32}(source, offset) - average, zeroWide)
        offset    += 32
    }

    sum += cast(s32, Math.Simd.sum(totalWide))
    var total = Math.Simd.splat(0_u64)
    while count - offset >= 16
    {
        let average = averagePredictor(Slice.loadAt!{Math.Simd.U8x16}(source, offset - bytesPerPixel), Slice.loadAt!{Math.Simd.U8x16}(previous, offset))
        total  = accumulateResidual(total, Slice.loadAt!{Math.Simd.U8x16}(source, offset) - average, zero)
        offset += 16
    }

    sum += cast(s32, Math.Simd.sum(total))
    while offset < count
    {
        let average = cast(u8, ((cast(u16, source[offset - bytesPerPixel]) + previous[offset]) / 2))
        sum    += residualScore(cast #bit(u8, (source[offset] - #wrap average)))
        offset += 1
    }

    return sum
}

func paethScalar(a, b, c: s32)->s32
{
    let p  = cast(s16, (a + b - c))
    let pa = Math.abs(cast(s16, (p - a)))
    let pb = Math.abs(cast(s16, (p - b)))
    let pc = Math.abs(cast(s16, (p - c)))

    if pa <= pb and pa <= pc
    {
        return a
    }

    if pb <= pc
    {
        return b
    }

    return c
}

// Between the endpoints, Paeth chooses the farther endpoint when its distance
// is at least twice the nearer distance. Otherwise it chooses the corner.
// Outside the interval, clamping one distance to zero selects the farther endpoint.
#[Swag.Inline]
func paethPredictorBytes(left, up, upLeft: Math.Simd.U8x16)->Math.Simd.U8x16
{
    let low      = Math.min(left, up)
    let high     = Math.max(left, up)
    let fromLow  = Math.Simd.subSaturating(upLeft, low)
    let fromHigh = Math.Simd.subSaturating(high, upLeft)

    // The distances sum to at most 255. If doubling saturates, the distance
    // on the other side is already below the comparison threshold.
    let twiceLow  = Math.Simd.addSaturating(fromLow, fromLow)
    let twiceHigh = Math.Simd.addSaturating(fromHigh, fromHigh)
    let zero      = Math.Simd.splat(0_u8)
    let useHigh   = Math.Simd.subSaturating(twiceLow, fromHigh) == zero
    let useLow    = Math.Simd.subSaturating(twiceHigh, fromLow) == zero
    let farSide   = Math.Simd.select(useHigh, high, upLeft)
    return Math.Simd.select(useLow, low, farSide)
}

// The wide form of 'paethPredictorBytes'.
#[Swag.Inline]
func paethPredictorBytes(left, up, upLeft: Math.Simd.U8x32)->Math.Simd.U8x32
{
    let low       = Math.min(left, up)
    let high      = Math.max(left, up)
    let fromLow   = Math.Simd.subSaturating(upLeft, low)
    let fromHigh  = Math.Simd.subSaturating(high, upLeft)
    let twiceLow  = Math.Simd.addSaturating(fromLow, fromLow)
    let twiceHigh = Math.Simd.addSaturating(fromHigh, fromHigh)
    let zero      = Math.Simd.splatWide(0_u8)
    let useHigh   = Math.Simd.subSaturating(twiceLow, fromHigh) == zero
    let useLow    = Math.Simd.subSaturating(twiceHigh, fromLow) == zero
    let farSide   = Math.Simd.select(useHigh, high, upLeft)
    return Math.Simd.select(useLow, low, farSide)
}

func filterPaethRow(source, previous: [..] const u8, destination: [..] u8, bytesPerPixel: u64)
{
    let count  = source.count
    var offset = 0_u64
    while offset < bytesPerPixel and offset < count
    {
        destination[offset] = cast #bit(u8, (source[offset] - #wrap previous[offset]))
        offset += 1
    }

    while count - offset >= 32
    {
        let predictor = paethPredictorBytes(Slice.loadAt!{Math.Simd.U8x32}(source, offset - bytesPerPixel), Slice.loadAt!{Math.Simd.U8x32}(previous, offset), Slice.loadAt!{Math.Simd.U8x32}(previous, offset - bytesPerPixel))
        Slice.storeAt(destination, offset, Slice.loadAt!{Math.Simd.U8x32}(source, offset) - predictor)
        offset += 32
    }

    while count - offset >= 16
    {
        let predictor = paethPredictorBytes(Slice.loadAt!{Math.Simd.U8x16}(source, offset - bytesPerPixel), Slice.loadAt!{Math.Simd.U8x16}(previous, offset), Slice.loadAt!{Math.Simd.U8x16}(previous, offset - bytesPerPixel))
        Slice.storeAt(destination, offset, Slice.loadAt!{Math.Simd.U8x16}(source, offset) - predictor)
        offset += 16
    }

    while offset < count
    {
        let predictor = paethScalar(source[offset - bytesPerPixel], previous[offset], previous[offset - bytesPerPixel])
        destination[offset] = cast #bit(u8, (source[offset] - #wrap predictor))
        offset += 1
    }
}

func filterSumPaeth(source, previous: [..] const u8, bytesPerPixel: u64)->s32
{
    let count  = source.count
    let zero   = Math.Simd.splat(0_u8)
    let prefix = Math.min(count, bytesPerPixel)
    var sum    = 0_s32
    for i in prefix
    {
        sum += residualScore(cast #bit(u8, (source[i] - #wrap previous[i])))
    }

    let zeroWide  = Math.Simd.splatWide(0_u8)
    var totalWide = Math.Simd.splatWide(0_u64)
    var offset    = prefix
    while count - offset >= 32
    {
        let predictor = paethPredictorBytes(Slice.loadAt!{Math.Simd.U8x32}(source, offset - bytesPerPixel), Slice.loadAt!{Math.Simd.U8x32}(previous, offset), Slice.loadAt!{Math.Simd.U8x32}(previous, offset - bytesPerPixel))
        totalWide = accumulateResidual(totalWide, Slice.loadAt!{Math.Simd.U8x32}(source, offset) - predictor, zeroWide)
        offset    += 32
    }

    sum += cast(s32, Math.Simd.sum(totalWide))
    var total = Math.Simd.splat(0_u64)
    while count - offset >= 16
    {
        let predictor = paethPredictorBytes(Slice.loadAt!{Math.Simd.U8x16}(source, offset - bytesPerPixel), Slice.loadAt!{Math.Simd.U8x16}(previous, offset), Slice.loadAt!{Math.Simd.U8x16}(previous, offset - bytesPerPixel))
        total  = accumulateResidual(total, Slice.loadAt!{Math.Simd.U8x16}(source, offset) - predictor, zero)
        offset += 16
    }

    sum += cast(s32, Math.Simd.sum(total))
    while offset < count
    {
        let predictor = paethScalar(source[offset - bytesPerPixel], previous[offset], previous[offset - bytesPerPixel])
        sum    += residualScore(cast #bit(u8, (source[offset] - #wrap cast(u8, predictor))))
        offset += 1
    }

    return sum
}

// Adaptive scoring only needs the total for each predictor. Read the current,
// left and previous samples once per vector and reuse them across predictors.
func filterAllScores(source, previous: [..] const u8, bytesPerPixel: u64)->[5] s32
{
    let count = source.count
    const VectorBytes = #sizeof(Math.Simd.U8x16)
    let prefix = Math.min(count, bytesPerPixel)
    let zero   = Math.Simd.splat(0_u8)
    var none, sub, up, average, paeth: s32
    for i in prefix
    {
        let current   = source[i]
        let above     = previous[i]
        let predictor = cast(u8, (cast(u16, above) / 2))
        none    += residualScore(current)
        up      += residualScore(cast #bit(u8, (current - #wrap above)))
        average += residualScore(cast #bit(u8, (current - #wrap predictor)))
    }

    sub   = none
    paeth = up
    let zeroWide         = Math.Simd.splatWide(0_u8)
    var noneTotalWide    = Math.Simd.splatWide(0_u64)
    var subTotalWide     = Math.Simd.splatWide(0_u64)
    var upTotalWide      = Math.Simd.splatWide(0_u64)
    var averageTotalWide = Math.Simd.splatWide(0_u64)
    var paethTotalWide   = Math.Simd.splatWide(0_u64)
    var offset           = prefix
    while count - offset >= 32
    {
        let current   = Slice.loadAt!{Math.Simd.U8x32}(source, offset)
        let left      = Slice.loadAt!{Math.Simd.U8x32}(source, offset - bytesPerPixel)
        let above     = Slice.loadAt!{Math.Simd.U8x32}(previous, offset)
        let aboveLeft = Slice.loadAt!{Math.Simd.U8x32}(previous, offset - bytesPerPixel)
        noneTotalWide    = accumulateResidual(noneTotalWide, current, zeroWide)
        subTotalWide     = accumulateResidual(subTotalWide, current - left, zeroWide)
        upTotalWide      = accumulateResidual(upTotalWide, current - above, zeroWide)
        averageTotalWide = accumulateResidual(averageTotalWide, current - averagePredictor(left, above), zeroWide)
        paethTotalWide   = accumulateResidual(paethTotalWide, current - paethPredictorBytes(left, above, aboveLeft), zeroWide)
        offset           += 32
    }

    none    += cast(s32, Math.Simd.sum(noneTotalWide))
    sub     += cast(s32, Math.Simd.sum(subTotalWide))
    up      += cast(s32, Math.Simd.sum(upTotalWide))
    average += cast(s32, Math.Simd.sum(averageTotalWide))
    paeth   += cast(s32, Math.Simd.sum(paethTotalWide))

    var noneTotal    = Math.Simd.splat(0_u64)
    var subTotal     = Math.Simd.splat(0_u64)
    var upTotal      = Math.Simd.splat(0_u64)
    var averageTotal = Math.Simd.splat(0_u64)
    var paethTotal   = Math.Simd.splat(0_u64)
    while count - offset >= VectorBytes
    {
        let current   = Slice.loadAt!{Math.Simd.U8x16}(source, offset)
        let left      = Slice.loadAt!{Math.Simd.U8x16}(source, offset - bytesPerPixel)
        let above     = Slice.loadAt!{Math.Simd.U8x16}(previous, offset)
        let aboveLeft = Slice.loadAt!{Math.Simd.U8x16}(previous, offset - bytesPerPixel)
        noneTotal    = accumulateResidual(noneTotal, current, zero)
        subTotal     = accumulateResidual(subTotal, current - left, zero)
        upTotal      = accumulateResidual(upTotal, current - above, zero)
        averageTotal = accumulateResidual(averageTotal, current - averagePredictor(left, above), zero)
        paethTotal   = accumulateResidual(paethTotal, current - paethPredictorBytes(left, above, aboveLeft), zero)
        offset       += VectorBytes
    }

    none    += cast(s32, Math.Simd.sum(noneTotal))
    sub     += cast(s32, Math.Simd.sum(subTotal))
    up      += cast(s32, Math.Simd.sum(upTotal))
    average += cast(s32, Math.Simd.sum(averageTotal))
    paeth   += cast(s32, Math.Simd.sum(paethTotal))
    while offset < count
    {
        let current   = source[offset]
        let left      = source[offset - bytesPerPixel]
        let above     = previous[offset]
        let aboveLeft = previous[offset - bytesPerPixel]
        let avg       = cast(u8, ((cast(u16, left) + above) / 2))
        let paethByte = cast(u8, paethScalar(left, above, aboveLeft))
        none    += residualScore(current)
        sub     += residualScore(cast #bit(u8, (current - #wrap left)))
        up      += residualScore(cast #bit(u8, (current - #wrap above)))
        average += residualScore(cast #bit(u8, (current - #wrap avg)))
        paeth   += residualScore(cast #bit(u8, (current - #wrap paethByte)))
        offset  += 1
    }

    return [none, sub, up, average, paeth]
}

impl Encoder
{
    mtd filterFromIndex(index: s32)->Filter
    {
        switch index
        {
        case 0:  return .None
        case 1:  return .Sub
        case 2:  return .Up
        case 3:  return .Average
        case 4:  return .Paeth
        default: return .None
        }
    }

    // Chooses the predictor of a row from the bytes of the row and of the previous one.
    mtd getBestFilter(scanline, previous: [..] const u8)->Filter
    {
        let size = scanline.count
        if .encodeFlags.filterChoice == .Disabled
        {
            return .None
        }

        if .encodeFlags.filterChoice == .All and size <= Swag.S32.Max / 128
        {
            if Slice.equals(scanline, previous)
            {
                // All-zero rows tie at None. Other identical rows score zero
                // with Up, while the first nonzero byte rules out None and Sub.
                return isZeroScanline(scanline) ? .None : .Up
            }

            let scores = filterAllScores(scanline, previous, .bytesPerPixel)
            var best   = 0
            for i in 1 until scores.count
            {
                if scores[i] < scores[best]
                {
                    best = cast(s32, i)
                }
            }

            return .filterFromIndex(best)
        }

        let chl = cast(s32, .encodeFlags.filterChoice)
        if not (chl & (chl - 1))
        {
            for i in 5
            {
                if chl == 1 << (i + 3)
                {
                    return .filterFromIndex(i)
                }
            }
        }

        var bestFilter = 0
        var bestScore  = Swag.S32.Max
        for i in 5
        {
            let flag = 1 << (i + 3)
            if not (chl & flag)
            {
                continue
            }

            let score = .filterSum(scanline, previous, .filterFromIndex(i))
            if score < bestScore
            {
                bestScore  = score
                bestFilter = i
            }
        }

        return .filterFromIndex(bestFilter)
    }

    mtd filterSum(scanline, prevScanline: [..] const u8, filter: Filter)->s32
    {
        // A row this wide could overflow the running total, so refuse it instead of scoring it.
        if scanline.count > Swag.S32.Max / 128
        {
            return Swag.S32.Max
        }

        switch #complete filter
        {
        case .None:    return filterSumIndependent(scanline, prevScanline, false)
        case .Sub:     return filterSumSub(scanline, .bytesPerPixel)
        case .Up:      return filterSumIndependent(scanline, prevScanline, true)
        case .Average: return filterSumAverage(scanline, prevScanline, .bytesPerPixel)
        case .Paeth:   return filterSumPaeth(scanline, prevScanline, .bytesPerPixel)
        }
    }

    mtd filterScanline(filtered: [..] u8, scanline, prevScanline: [..] const u8, filter: Filter)
    {
        switch filter
        {
        case .None:    break
        case .Sub:     filterSubRow(scanline, filtered, .bytesPerPixel)
        case .Up:      filterUpRow(scanline, prevScanline, filtered)
        case .Average: filterAverageRow(scanline, prevScanline, filtered, .bytesPerPixel)
        case .Paeth:   filterPaethRow(scanline, prevScanline, filtered, .bytesPerPixel)
        }
    }
}
