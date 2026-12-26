//! Pack reconstructed JPEG XR samples into native-endian grayscale or RGB rows.
#global #[Swag.StrictSafety]
#global namespace Jxr

using Swag, Core, Core.Errors

internal func outputWidth(container: *const Container)->u32    => (container.orientation & 4) ? container.height : container.width
internal func outputHeight(container: *const Container)->u32   => (container.orientation & 4) ? container.width : container.height
internal func outputChannels(container: *const Container)->u32 => cast(u32, container.channels) + (container.hasAlpha ? 1 : 0)

internal func sampleSize(depth: ComponentDepth)->u32
{
    switch depth
    {
    case .Word, .Half, .Packed101010: return 2
    case .Float, .SignedWord, .SignedDword, .Rgbe: return 4
    default: return 1
    }
}

private func sampleHalf(value: s64, scaled: bool)->u16
{
    let sample = scaled ? (value + 3) >> 3 : value
    let sign   = sample < 0 ? 0x8000_u16 : 0_u16
    return sign | cast(u16, Math.min(Math.abs(sample), 32767_s64))
}

private func sampleFloat(value: s64, plane: *const PlaneHeader)->u32
{
    let sample    = plane.scaled ? (value + 3) >> 3 : value
    let sign      = sample < 0 ? 0x80000000_u32 : 0_u32
    let magnitude = cast(u64, Math.abs(sample))
    let unit      = 1_u64 << plane.mantissaBits
    let top       = magnitude >> plane.mantissaBits
    var exponent  = cast(s64, Math.max(top, 1_u64)) - plane.exponentBias + 127
    var fraction  = (magnitude & (unit - 1)) + (top ? unit : 0)
    while fraction and fraction < unit and exponent > 1
    {
        fraction <<= 1
        exponent -= 1
    }

    if fraction < unit
    {
        exponent = 0
    }
    else
    {
        fraction ^= unit
    }

    return sign |
           (cast(u32, Math.clamp(exponent, 0_s64, 255_s64)) << 23) |
           cast(u32, fraction << (23 - plane.mantissaBits))
}

private func sampleFixed(value: s64, plane: *const PlaneHeader, depth: ComponentDepth)->f32
{
    let sample    = plane.scaled ? (value + 3) >> 3 : value
    let wholeBits = depth == .SignedWord ? 15_u32 : 31_u32
    let lower     = -(1_s64 << wholeBits)
    let upper     = (1_s64 << wholeBits) - 1
    let shift     = plane.sampleShift
    let exact     = sample < (lower >> shift) ? lower : sample > (upper >> shift) ? upper : sample << shift
    let divisor   = depth == .SignedWord ? 8192_f32 : 16777216_f32
    return cast(f32, cast(s32, exact)) / divisor
}

private func storePacked(output: [..]u8, values: [3]s64, depth: ComponentDepth, scaled, swapRedBlue: bool)
{
    let scale = scaled ? 3_u32 : 0_u32
    let round = scaled ? 3_s64 : 0_s64
    for value, channel in values
    {
        let componentBits = depth == .Packed101010 ? 10_u32 : depth == .Packed565 and channel == 1 ? 6_u32 : 5_u32
        let biasBits      = depth == .Packed565 ? 5_u32 : componentBits - 1
        let shift         = scale + (depth == .Packed565 and channel != 1 ? 1_u32 : 0_u32)
        let maximum       = (1_s64 << componentBits) - 1
        let sample        = Math.clamp((value + (1_s64 << (scale + biasBits)) + round) >> shift, 0, maximum)
        let target        = swapRedBlue ? 2 - channel : channel
        if depth == .Packed101010
        {
            Slice.storeAt(output, target * 2, cast(u16, (sample * 65535 + 511) / 1023))
        }
        else
        {
            output[target] = cast(u8, (sample * 255 + maximum / 2) / maximum)
        }
    }
}

private func storeSample(output: [..]u8, value: s64, plane: *const PlaneHeader, depth: ComponentDepth)
{
    switch depth
    {
    case .Byte:
        output[0] = sampleByte(value, plane.scaled)

    case .Word:
        Slice.storeAt(output, 0, sampleWord(value, plane.sampleShift, plane.scaled))

    case .Half:
        Slice.storeAt(output, 0, sampleHalf(value, plane.scaled))

    case .Float:
        Slice.storeAt(output, 0, sampleFloat(value, plane))

    case .SignedWord, .SignedDword:
        Slice.storeAt(output, 0, sampleFixed(value, plane, depth))

    default:
        let sample = plane.scaled ? (value + 4) >> 3 : value
        output[0] = (sample > 0) != (depth == .BilevelInverted) ? 255 : 0
    }
}

private func storeRgbe(output: [..]u8, values: [3]s64, scaled: bool)
{
    var mantissa, exponent: [3]u32
    var shared: u32
    for value, channel in values
    {
        let sample = scaled ? (value + 3) >> 3 : value
        if sample <= 0
        {
            continue
        }

        let power = Math.min(255_s64, sample >> 7)
        mantissa[channel] = cast(u32, power > 1 ? (sample & 127) + 128 : sample)
        exponent[channel] = cast(u32, Math.max(power, 1))
        shared = Math.max(shared, exponent[channel])
    }

    let scaleBits = shared > 9 ? (shared - 9) << 23 : 1_u32 << (shared + 13)
    let scale     = cast #bit(f32, scaleBits)
    for channel in 3
    {
        let shift  = shared - exponent[channel]
        let sample = shift >= 9 ? 0_u32 : ((mantissa[channel] * 2 + 1) >> (shift + 1))
        Slice.storeAt(output, channel * 4, cast(f32, sample) * scale)
    }
}

internal func validatePlane(stream: *const StreamHeader, width, height: u32, depth: ComponentDepth, channels: u8, color = ContainerColor.Natural, encodedChannels = 0_u8) fail
{
    let mono = depth == .Bilevel and stream.depth == .BilevelInverted
    let rgbe = depth == .Rgbe and stream.depth == .Byte
    if stream.width != width or
       stream.height != height or
       (stream.depth != depth and not mono and not rgbe)
    {
        fail InvalidFormatError{"JPEG XR container and codestream sample descriptions differ"}
    }

    let model = stream.primary.model
    var compatible: bool
    switch color
    {
    case .Natural:     compatible = channels == 1 ? stream.outputModel == 0 and model == .Gray : (stream.outputModel == 7 or (rgbe and stream.outputModel == 8)) and (model == .Gray or model == .Yuv444 or subsampled(model))
    case .Independent: compatible = stream.outputModel == 6 and model == .Channels and stream.primary.channels == encodedChannels
    case .Ink:         compatible = (stream.outputModel == 4 or stream.outputModel == 5) and model == .Yuvk
    }

    if not compatible
    {
        fail UnsupportedFormatError{"unsupported JPEG XR color model"}
    }

    try validatePrecision(ref stream.primary, depth)
    if stream.alphaPlane
    {
        try validatePrecision(ref stream.alpha, depth)
    }
}

private func validatePrecision(plane: *const PlaneHeader, depth: ComponentDepth) fail
{
    if ((depth == .Word or depth == .SignedWord) and plane.sampleShift >= 16) or
       (depth == .Float and plane.mantissaBits > 23)
    {
        fail InvalidFormatError{"invalid JPEG XR output sample precision"}
    }
}

internal const MinimumVectorPixels = 1_000_000_u64

#[Swag.Inline]
private func narrowFourSamples(source: [..] const s64, overflow: *Math.Simd.U32x4)->Math.Simd.S32x4
{
    using Math.Simd
    let lowPair  = Slice.loadAt!{U32x4}(source, 0)
    let highPair = Slice.loadAt!{U32x4}(source, 2)
    let values   = cast #bit(S32x4, deinterleaveEven(lowPair, highPair))
    let sign     = cast #bit(U32x4, values >> 31)
    deref overflow |= deinterleaveOdd(lowPair, highPair) ^ sign
    return values
}

#[Swag.Inline]
internal func projectFourRgb8(output: [..]u8, luma, first, second: [..] const s64, scaled: bool)->bool
{
    using Math.Simd
    var overflow: U32x4
    let y         = narrowFourSamples(luma, ref overflow)
    let u         = narrowFourSamples(first, ref overflow)
    let v         = narrowFourSamples(second, ref overflow)
    let magnitude = cast #bit(U32x4, Math.abs(y) | Math.abs(u) | Math.abs(v))

    // Leave room for the additions and subtractions in the inverse color transform.
    if maximum(overflow | (magnitude >> 28))
    {
        return false
    }

    var g = y + ((u + 1) >> 1)
    var r = g - u - ((v + 1) >> 1)
    var b = r + v
    if scaled
    {
        r = (r + 3) >> 3
        g = (g + 3) >> 3
        b = (b + 3) >> 3
    }

    const Zero = cast(S32x4, [0_s32, 0, 0, 0])
    const Rgb  = cast(U8x16, [0_u8, 4, 8, 1, 5, 9, 2, 6, 10, 3, 7, 11, 0x80, 0x80, 0x80, 0x80])
    let colors = packUnsigned(packSigned(r + 128, g + 128), packSigned(b + 128, Zero))
    let packed = cast #bit(U32x4, shuffle(colors, Rgb))
    Slice.storeAt(output, 0, packed[0])
    Slice.storeAt(output, 4, packed[1])
    Slice.storeAt(output, 8, packed[2])
    return true
}

#[Swag.Inline]
internal func projectFourGrayAlpha!{Sample}(output: [..]u8, gray, opacity: [..] const s64, scaled, alphaScaled: bool, alphaBias: s64)->bool
{
    using Math.Simd
    const Wide  = Sample == u16
    const Round = Wide ? 4 : 3
    const Bias  = Wide ? 32768 : 128
    var overflow: U32x4
    var color     = narrowFourSamples(gray, ref overflow)
    var alpha     = narrowFourSamples(opacity, ref overflow)
    let magnitude = cast #bit(U32x4, Math.abs(color) | Math.abs(alpha))
    if maximum(overflow | (magnitude >> 28))
    {
        return false
    }

    if scaled
    {
        color = (color + Round) >> 3
    }

    if alphaScaled
    {
        alpha = (alpha + (Round + cast(s32, alphaBias))) >> 3
    }

    #static if Wide
    {
        const Lo = cast(U8x16, [0_u8, 1, 0, 1, 0, 1, 8, 9, 2, 3, 2, 3, 2, 3, 10, 11])
        const Hi = cast(U8x16, [4_u8, 5, 4, 5, 4, 5, 12, 13, 6, 7, 6, 7, 6, 7, 14, 15])
        let values = cast #bit(U8x16, packUnsigned(color + Bias, alpha + Bias))
        Slice.storeAt(output, 0, shuffle(values, Lo))
        Slice.storeAt(output, 16, shuffle(values, Hi))
    }
    else
    {
        const Zero = cast(S16x8, [0_s16, 0, 0, 0, 0, 0, 0, 0])
        const Rgba = cast(U8x16, [0_u8, 0, 0, 4, 1, 1, 1, 5, 2, 2, 2, 6, 3, 3, 3, 7])
        let values = packUnsigned(packSigned(color + Bias, alpha + Bias), Zero)
        Slice.storeAt(output, 0, shuffle(values, Rgba))
    }

    return true
}

private struct PackWork
{
    #[Swag.View]
    stream: *const StreamHeader

    #[Swag.View]
    planes: *const ([4]Array!{s64})

    #[Swag.View]
    alphaSamples: [..] const s64

    alphaColumns, alphaTop, alphaLeft: u64
    alphaShift: u32

    alphaBias: s64
    alphaScaled, bottomUp: bool
}

// Splits the rows of a large picture between workers. Every row has its own place in the output.
private func packRows(work: *const PackWork, output: [..]u8, step: func(*const PackWork, [..]u8, u64, u64))
    where lends output
{
    let height = cast(u64, work.stream.height)
    let count  = height * work.stream.width >= 262144 ? Math.min(cast(u64, Swag.workerCount()) + 1, 16_u64) : 1_u64
    if count == 1 or height < 2
    {
        step(work, output, 0, height)
        return
    }

    var parts = Swag.lanesOf(output, output.count / height, count)
    let mine  = parts.take()
    var jobs: Swag.TaskGroup
    for lane in 1 until parts.count()
    {
        let part  = parts.take()
        let first = parts.firstRow(lane)
        let last  = parts.firstRow(lane + 1)
        jobs.spawn(func|work, part, step, first, last|() { packLane(work, part, step, first, last); })
    }

    packLane(work, mine, step, 0, parts.firstRow(1))
}

// Writes the rows from `first` until `last` of the output, whose first row is the last one of the picture when it goes from the bottom to
// the top.
private func packLane(work: *const PackWork, output: [..]u8, step: func(*const PackWork, [..]u8, u64, u64), first, last: u64)
{
    let height = cast(u64, work.stream.height)
    if work.bottomUp
    {
        step(work, output, height - last, height - first)
    }
    else
    {
        step(work, output, first, last)
    }
}

// Returns the opacity of one row of the picture.
private func alphaRow(work: *const PackWork, y, stride, width: u64)->[..] const s64
    where result from work.alphaSamples
{
    let at = (work.alphaTop + y) * stride + work.alphaLeft
    return work.alphaSamples[at until at + width]
}

private func packGrayRgbRows!{IsWord: bool, Scaled: bool, HasAlpha: bool}(work: *const PackWork, output: [..]u8, firstRow, lastRow: u64)
{
    let stream       = work.stream
    let lumaSamples  = (deref work.planes)[0].toSlice()
    let alphaSamples = work.alphaSamples
    let alphaBias    = work.alphaBias
    let alphaScaled  = work.alphaScaled
    let bottomUp     = work.bottomUp
    const Channels = HasAlpha ? 4_u64 : 3_u64
    let stride       = cast(u64, stream.columns) * 16
    let alphaStride  = work.alphaColumns * 16
    let width        = cast(u64, stream.width)
    let height       = cast(u64, stream.height)
    let packedStride = width * Channels
    #static if IsWord and HasAlpha
    {
        let alphaShift = work.alphaShift
    }

    for y in firstRow until lastRow
    {
        let at   = (stream.top + y) * stride + stream.left
        let luma = lumaSamples[at until at + width]
        #static if HasAlpha
        {
            let a = alphaRow(work, y, alphaStride, width)
        }

        let row = (bottomUp ? lastRow - 1 - y : y - firstRow) * packedStride
        #static if IsWord
        {
            let target = output[row * 2 until (row + packedStride) * 2]
            for x in width
            {
                let gray = sampleWord(luma[x], stream.primary.sampleShift, Scaled)
                let dst  = target[x * Channels * 2 until (x + 1) * Channels * 2]
                Slice.storeAt(dst, 0, gray)
                Slice.storeAt(dst, 2, gray)
                Slice.storeAt(dst, 4, gray)
                #static if HasAlpha
                {
                    Slice.storeAt(dst, 6, sampleWord(a[x], alphaShift, alphaScaled))
                }
            }
        }
        else
        {
            let target = output[row until row + packedStride]
            for x in width
            {
                let gray = sampleByte(luma[x], Scaled)
                let dst  = target[x * Channels until (x + 1) * Channels]
                dst[0] = gray
                dst[1] = gray
                dst[2] = gray
                #static if HasAlpha
                {
                    dst[3] = sampleByte(a[x] + alphaBias, alphaScaled)
                }
            }
        }
    }
}

private func packGrayRgb!{IsWord: bool, Scaled: bool}(work: *const PackWork, output: [..]u8)
    where lends output
{
    if work.alphaSamples.count
    {
        packRows(work, output, func(input, rows, firstRow, lastRow) => packGrayRgbRows!{IsWord, Scaled, true}(input, rows, firstRow, lastRow))
    }
    else
    {
        packRows(work, output, func(input, rows, firstRow, lastRow) => packGrayRgbRows!{IsWord, Scaled, false}(input, rows, firstRow, lastRow))
    }
}

private func packByteRows!{Channels: u32, Scaled: bool}(work: *const PackWork, output: [..]u8, firstRow, lastRow: u64)
{
    let stream       = work.stream
    let planes       = work.planes
    let alphaSamples = work.alphaSamples
    let alphaBias    = work.alphaBias
    let alphaScaled  = work.alphaScaled
    let bottomUp     = work.bottomUp
    let stride       = cast(u64, stream.columns) * 16
    let alphaStride  = work.alphaColumns * 16
    let width        = cast(u64, stream.width)
    let height       = cast(u64, stream.height)
    let packedStride = width * Channels
    #static if Channels == 3
    {
        let useVectors = width * height >= MinimumVectorPixels
    }

    for y in firstRow until lastRow
    {
        let at     = (stream.top + y) * stride + stream.left
        let luma   = (deref planes)[0][at until at + width]
        let line   = (bottomUp ? lastRow - 1 - y : y - firstRow) * packedStride
        let target = output[line until line + packedStride]
        #static if Channels == 1
        {
            for x in width
            {
                target[x] = sampleByte(luma[x], Scaled)
            }
        }
        else
        {
            let first  = (deref planes)[1][at until at + width]
            let second = (deref planes)[2][at until at + width]
            #static if Channels == 4
            {
                let a = alphaRow(work, y, alphaStride, width)
            }

            var start: u64
            #static if Channels == 3
            {
                while useVectors and
                      start + 4 <= width and
                      projectFourRgb8(target[start * 3 until start * 3 + 12], luma[start until start + 4], first[start until start + 4], second[start until start + 4], Scaled)
                {
                    start += 4
                }
            }

            for x in start until width
            {
                let c1    = first[x]
                let c2    = second[x]
                let green = luma[x] - ((-c1) >> 1)
                let red   = green - c1 - ((c2 + 1) >> 1)
                let dst   = target[x * Channels until (x + 1) * Channels]
                dst[0] = sampleByte(red, Scaled)
                dst[1] = sampleByte(green, Scaled)
                dst[2] = sampleByte(red + c2, Scaled)
                #static if Channels == 4
                {
                    dst[3] = sampleByte(a[x] + alphaBias, alphaScaled)
                }
            }
        }
    }
}

private func packBytes!{Scaled: bool}(work: *const PackWork, output: [..]u8)
    where lends output
{
    if work.stream.outputModel == 0
    {
        packRows(work, output, func(input, rows, firstRow, lastRow) => packByteRows!{1, Scaled}(input, rows, firstRow, lastRow))
    }
    else if work.alphaSamples.count
    {
        packRows(work, output, func(input, rows, firstRow, lastRow) => packByteRows!{4, Scaled}(input, rows, firstRow, lastRow))
    }
    else
    {
        packRows(work, output, func(input, rows, firstRow, lastRow) => packByteRows!{3, Scaled}(input, rows, firstRow, lastRow))
    }
}

private func packWordRows!{Channels: u32, Scaled: bool}(work: *const PackWork, output: [..]u8, firstRow, lastRow: u64)
{
    let stream       = work.stream
    let planes       = work.planes
    let alphaSamples = work.alphaSamples
    let alphaScaled  = work.alphaScaled
    let bottomUp     = work.bottomUp
    let stride       = cast(u64, stream.columns) * 16
    let alphaStride  = work.alphaColumns * 16
    let width        = cast(u64, stream.width)
    let height       = cast(u64, stream.height)
    let packedStride = width * Channels
    for y in firstRow until lastRow
    {
        let at     = (stream.top + y) * stride + stream.left
        let luma   = (deref planes)[0][at until at + width]
        let line   = (bottomUp ? lastRow - 1 - y : y - firstRow) * packedStride * 2
        let target = output[line until line + packedStride * 2]
        #static if Channels == 1
        {
            for x in width
            {
                Slice.storeAt(target, x * 2, sampleWord(luma[x], 0, Scaled))
            }
        }
        else
        {
            let first  = (deref planes)[1][at until at + width]
            let second = (deref planes)[2][at until at + width]
            #static if Channels == 4
            {
                let a = alphaRow(work, y, alphaStride, width)
            }

            for x in width
            {
                let c1    = first[x]
                let c2    = second[x]
                let green = luma[x] - ((-c1) >> 1)
                let red   = green - c1 - ((c2 + 1) >> 1)
                let dst   = target[x * Channels * 2 until (x + 1) * Channels * 2]
                Slice.storeAt(dst, 0, sampleWord(red, 0, Scaled))
                Slice.storeAt(dst, 2, sampleWord(green, 0, Scaled))
                Slice.storeAt(dst, 4, sampleWord(red + c2, 0, Scaled))
                #static if Channels == 4
                {
                    Slice.storeAt(dst, 6, sampleWord(a[x], 0, alphaScaled))
                }
            }
        }
    }
}

private func packWords!{Scaled: bool}(work: *const PackWork, output: [..]u8)
    where lends output
{
    if work.stream.outputModel == 0
    {
        packRows(work, output, func(input, rows, firstRow, lastRow) => packWordRows!{1, Scaled}(input, rows, firstRow, lastRow))
    }
    else if work.alphaSamples.count
    {
        packRows(work, output, func(input, rows, firstRow, lastRow) => packWordRows!{4, Scaled}(input, rows, firstRow, lastRow))
    }
    else
    {
        packRows(work, output, func(input, rows, firstRow, lastRow) => packWordRows!{3, Scaled}(input, rows, firstRow, lastRow))
    }
}

#[Swag.Inline]
private func writeRgbByte!{Scaled: bool}(dst: [..]u8, luma, first, second: s64)
{
    let green = luma - ((-first) >> 1)
    let red   = green - first - ((second + 1) >> 1)
    dst[0] = sampleByte(red, Scaled)
    dst[1] = sampleByte(green, Scaled)
    dst[2] = sampleByte(red + second, Scaled)
}

private func packSubsampledByteRows!{Channels: u32, Scaled: bool}(work: *const PackWork, output: [..]u8, firstRow, lastRow: u64)
{
    let stream       = work.stream
    let planes       = work.planes
    let alphaSamples = work.alphaSamples
    let alphaBias    = work.alphaBias
    let alphaScaled  = work.alphaScaled
    let bottomUp     = work.bottomUp
    let stride       = cast(u64, stream.columns) * 16
    let chromaStride = stride / 2
    let vertical     = stream.primary.model == .Yuv420
    let chromaHeight = cast(u64, stream.rows) * (vertical ? 8 : 16)
    let alphaStride  = work.alphaColumns * 16
    let width        = cast(u64, stream.width)
    let height       = cast(u64, stream.height)
    let chromaColumn = cast(u64, stream.left / 2)
    let packedStride = width * Channels
    for y in firstRow until lastRow
    {
        let sourceY = stream.top + y
        let from    = sourceY * stride + stream.left
        let row     = (deref planes)[0][from until from + width]
        let line    = (bottomUp ? lastRow - 1 - y : y - firstRow) * packedStride
        let target  = output[line until line + packedStride]
        #static if Channels == 4
        {
            let a = alphaRow(work, y, alphaStride, width)
        }

        let chromaY = vertical ? sourceY / 2 : sourceY
        let nextY   = Math.min(chromaY + (vertical ? sourceY & 1 : 0), chromaHeight - 1)
        let at      = chromaY * chromaStride + chromaColumn
        let below   = nextY * chromaStride + chromaColumn
        let limit   = chromaStride - chromaColumn - 1
        let u0      = (deref planes)[1][at to at + limit]
        let v0      = (deref planes)[2][at to at + limit]
        let u1      = (deref planes)[1][below to below + limit]
        let v1      = (deref planes)[2][below to below + limit]
        var prevU   = (u0[0] + u1[0] + 1) >> 1
        var prevV   = (v0[0] + v1[0] + 1) >> 1
        for pair in width / 2
        {
            let next = Math.min(pair + 1, limit)
            let u    = (u0[next] + u1[next] + 1) >> 1
            let v    = (v0[next] + v1[next] + 1) >> 1
            let x    = pair * 2
            let dst  = target[x * Channels until (x + 2) * Channels]
            writeRgbByte!{Scaled}(dst, row[x], prevU, prevV)
            writeRgbByte!{Scaled}(dst[Channels to], row[x + 1], (prevU + u + 1) >> 1, (prevV + v + 1) >> 1)
            #static if Channels == 4
            {
                dst[3] = sampleByte(a[x] + alphaBias, alphaScaled)
                dst[7] = sampleByte(a[x + 1] + alphaBias, alphaScaled)
            }

            prevU = u
            prevV = v
        }

        if width & 1
        {
            let x   = width - 1
            let dst = target[x * Channels until (x + 1) * Channels]
            writeRgbByte!{Scaled}(dst, row[x], prevU, prevV)
            #static if Channels == 4
            {
                dst[3] = sampleByte(a[x] + alphaBias, alphaScaled)
            }
        }
    }
}

private func packSubsampledBytes!{Scaled: bool}(work: *const PackWork, output: [..]u8)
    where lends output
{
    if work.alphaSamples.count
    {
        packRows(work, output, func(input, rows, firstRow, lastRow) => packSubsampledByteRows!{4, Scaled}(input, rows, firstRow, lastRow))
    }
    else
    {
        packRows(work, output, func(input, rows, firstRow, lastRow) => packSubsampledByteRows!{3, Scaled}(input, rows, firstRow, lastRow))
    }
}

private func chromaSample(samples: [..] const s64, stream: *const StreamHeader, x, y: u64)->s64
{
    let width      = stream.columns * 8_u64
    let halfHeight = stream.primary.model == .Yuv420
    let height     = stream.rows * (halfHeight ? 8_u64 : 16_u64)
    let centerX    = cast(u64, stream.primary.centeringX <= 4 ? stream.primary.centeringX : 0)
    let centerY    = cast(u64, stream.primary.centeringY <= 4 ? stream.primary.centeringY : 0)
    let column     = x / 2
    let row        = halfHeight ? y / 2 : y
    let neighborX  = x & 1 ? Math.min(column + 1, width - 1) : column - (column ? 1 : 0)
    let weightX    = cast(s64, x & 1 ? (4 - centerX) : centerX)
    let at         = row * width
    var sample     = samples[at + column]
    var horizontal = samples[at + neighborX]
    if halfHeight
    {
        let neighborY = y & 1 ? Math.min(row + 1, height - 1) : row - (row ? 1 : 0)
        let weightY   = cast(s64, y & 1 ? (4 - centerY) : centerY)
        let vertical  = neighborY * width
        sample     = ((8 - weightY) * sample + weightY * samples[vertical + column] + 4) >> 3
        horizontal = ((8 - weightY) * horizontal + weightY * samples[vertical + neighborX] + 4) >> 3
    }

    return ((8 - weightX) * sample + weightX * horizontal + 4) >> 3
}

private func inverseInk(luma, first, second, black: s64, direct: bool)->[4]s64
{
    if direct
    {
        return [first, second, black, luma]
    }

    let key     = black + (luma >> 1)
    let magenta = key - luma - (first >> 1)
    let cyan    = first + magenta + (second >> 1)
    return [cyan, magenta, cyan - second, key]
}

private func storeInk(output: [..]u8, ink: [4]s64, plane: *const PlaneHeader, depth: ComponentDepth, direct: bool)
{
    let maximum = depth == .Byte ? 255_s64 : 65535_s64
    let shift   = depth == .Byte ? 0_u32 : plane.sampleShift
    let bias    = (maximum + 1) >> (shift + (direct ? 1 : 2))
    let round   = depth == .Byte ? 3_s64 : 4_s64
    var samples: [4]s64
    for value, channel in ink
    {
        let sample = plane.scaled ? (value + round) >> 3 : value
        let offset = not direct and channel == 3 ? -bias : bias
        samples[channel] = Math.clamp((sample + offset) << shift, 0, maximum)
    }

    let white = maximum - samples[3]
    for channel in 3
    {
        let converted = ((maximum - samples[channel]) * white + (maximum >> 1)) / maximum
        if depth == .Byte
        {
            output[channel] = cast(u8, converted)
        }
        else
        {
            Slice.storeAt(output, channel * 2, cast(u16, converted))
        }
    }
}

internal func renderBytes(container: *const Container, stream: *const StreamHeader, output: [..]u8, bottomUp: bool) fail
    where lends output
{
    try validatePlane(stream, container.width, container.height, container.depth, container.channels, container.color, container.encodedChannels)
    if stream.alphaPlane and (not container.hasAlpha or container.alpha.count)
    {
        fail InvalidFormatError{"inconsistent JPEG XR alpha plane declarations"}
    }

    let pixels     = cast(u64, stream.width) * stream.height
    let bilevel    = container.depth == .Bilevel
    let directGray = container.channels == 1 and pixels >= (bilevel ? 262144_u64 : 1_000_000_u64)
    let directRgb  = container.channels == 3 and stream.primary.model == .Yuv444 and pixels >= 262144
    if not stream.overlap and
       not stream.left and
       not stream.top and
       not container.orientation and
       not container.hasAlpha and
       (directGray or directRgb) and
       (bilevel or
        container.depth == .Byte or
        (container.depth == .Word and not stream.primary.sampleShift))
    {
        try projectSpatialFrame(stream, output, container.channels, bottomUp)
        return
    }

    if container.channels == 3 and
       stream.primary.model == .Gray and
       stream.alphaPlane and
       not stream.overlap and
       not stream.left and
       not stream.top and
       not container.orientation and
       pixels >= 262144 and
       (container.depth == .Byte or container.depth == .Word)
    {
        try projectSpatialFrame(stream, output, 4, bottomUp)
        return
    }

    var frame = try reconstructFrame(stream)
    var separate: StreamHeader
    if container.hasAlpha and not stream.alphaPlane
    {
        if not container.alpha.count
        {
            fail UnsupportedFormatError{"JPEG XR alpha data is absent"}
        }

        separate = try readStreamHeader(container.alpha)
        try validatePlane(ref separate, stream.width, stream.height, stream.depth, 1)
        if separate.alphaPlane
        {
            fail InvalidFormatError{"JPEG XR separate opacity stream also declares alpha"}
        }

        var opacity = try reconstructFrame(ref separate)
        frame.alpha = #move opacity.color[0]
    }

    let ownAlpha     = stream.alphaPlane
    let alphaPlane   = ownAlpha ? stream.alpha : separate.primary
    let alphaColumns = cast(u64, ownAlpha ? stream.columns : separate.columns)
    let alphaTop     = cast(u64, ownAlpha ? stream.top : separate.top)
    let alphaLeft    = cast(u64, ownAlpha ? stream.left : separate.left)
    let alphaSamples = frame.alpha.toSlice()
    let alphaScaled  = alphaPlane.scaled
    let alphaBias    = stream.alphaPlane and alphaScaled and container.depth != .Word ? 1_s64 : 0_s64
    let work         = PackWork{stream: stream, planes: ref frame.color, alphaSamples: alphaSamples, alphaColumns: alphaColumns, alphaTop: alphaTop, alphaLeft: alphaLeft, alphaShift: alphaPlane.sampleShift, alphaBias: alphaBias, alphaScaled: alphaScaled, bottomUp: bottomUp}
    if container.channels == 3 and stream.primary.model == .Gray and container.orientation == 0
    {
        if container.depth == .Byte
        {
            if stream.primary.scaled
            {
                packGrayRgb!{false, true}(ref work, output)
            }
            else
            {
                packGrayRgb!{false, false}(ref work, output)
            }

            return
        }

        if container.depth == .Word
        {
            if stream.primary.scaled
            {
                packGrayRgb!{true, true}(ref work, output)
            }
            else
            {
                packGrayRgb!{true, false}(ref work, output)
            }

            return
        }
    }

    if container.depth == .Byte and
       container.orientation == 0 and
       (container.channels == 1 or stream.primary.model == .Yuv444)
    {
        if stream.primary.scaled
        {
            packBytes!{true}(ref work, output)
        }
        else
        {
            packBytes!{false}(ref work, output)
        }

        return
    }

    if container.depth == .Byte and
       container.orientation == 0 and
       subsampled(stream.primary.model) and
       not stream.primary.centeringX and
       not stream.primary.centeringY and
       (stream.left & 1) == 0
    {
        if stream.primary.scaled
        {
            packSubsampledBytes!{true}(ref work, output)
        }
        else
        {
            packSubsampledBytes!{false}(ref work, output)
        }

        return
    }

    if container.depth == .Word and
       container.orientation == 0 and
       not stream.primary.sampleShift and
       not alphaPlane.sampleShift and
       (container.channels == 1 or stream.primary.model == .Yuv444)
    {
        if stream.primary.scaled
        {
            packWords!{true}(ref work, output)
        }
        else
        {
            packWords!{false}(ref work, output)
        }

        return
    }

    let channels    = outputChannels(container)
    let size        = sampleSize(container.depth)
    let stride      = cast(u64, stream.columns) * 16
    let alphaStride = alphaColumns * 16
    let width       = outputWidth(container)
    let height      = outputHeight(container)
    let orientation = container.orientation
    let rgb         = container.channels == 3
    let narrow      = subsampled(stream.primary.model)
    let packed      = container.depth == .Packed555 or
                      container.depth == .Packed565 or
                      container.depth == .Packed101010
    for y in height
    {
        let row = bottomUp ? height - 1 - y : y
        let yy  = (orientation & 1) ? height - 1 - y : y
        for x in width
        {
            let xx      = (orientation & 2) ? width - 1 - x : x
            let sourceX = (orientation & 4) ? yy : xx
            let sourceY = (orientation & 4) ? stream.height - 1 - xx : yy
            let at      = (stream.top + sourceY) * stride + stream.left + sourceX
            let luma    = frame.color[0][at]
            let place   = (row * width + x) * channels * size
            let dst     = output[place until place + channels * size]
            if container.color == .Ink
            {
                let direct = stream.outputModel == 5
                let inks   = inverseInk(luma, frame.color[1][at], frame.color[2][at], frame.color[3][at], direct)
                storeInk(dst, inks, ref stream.primary, container.depth, direct)
            }
            else if rgb
            {
                var components = [luma, luma, luma]
                if narrow
                {
                    let cx = cast(u64, stream.left) + sourceX
                    let cy = cast(u64, stream.top) + sourceY
                    components = inverseColor(luma, chromaSample(frame.color[1].toSlice(), stream, cx, cy), chromaSample(frame.color[2].toSlice(), stream, cx, cy))
                }
                else if container.color == .Independent
                {
                    components = [luma, frame.color[1][at], frame.color[2][at]]
                }
                else if stream.primary.model != .Gray
                {
                    components = inverseColor(luma, frame.color[1][at], frame.color[2][at])
                }

                if container.depth == .Rgbe
                {
                    storeRgbe(dst, components, stream.primary.scaled)
                }
                else if packed
                {
                    storePacked(dst, components, container.depth, stream.primary.scaled, stream.swapRedBlue)
                }
                else
                {
                    for component in 3
                    {
                        storeSample(dst[component * size to], components[component], ref stream.primary, container.depth)
                    }
                }
            }
            else
            {
                storeSample(dst, luma, ref stream.primary, stream.depth)
            }

            if container.hasAlpha
            {
                let alpha = (alphaTop + sourceY) * alphaStride + alphaLeft + sourceX
                storeSample(dst[container.channels * size to], alphaSamples[alpha] + alphaBias, ref alphaPlane, container.depth)
            }
        }
    }
}
