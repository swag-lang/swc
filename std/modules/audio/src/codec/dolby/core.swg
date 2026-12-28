//! Format: Shared AC-3/E-AC-3 decoder support.
//! Supported: Common bit reading, channel layouts, exponents, bit allocation, transforms, windows, dither, and normative tables used by both Dolby packet decoders.
//! Not supported: This directory does not select or decode a complete packet format by itself.
//! Role: This file owns shared Dolby bit allocation, exponents, transforms, channel mapping, and PCM output.
//
#global #[Swag.StrictSafety]
#global namespace Dolby

using Core, Core.Errors, Core.Math

internal const MaxChannels              = 6
internal const MaxFullBandwidthChannels = 5
internal const SamplesPerBlock          = 256
internal const BlocksPerAc3Frame        = 6

internal func dolbySpeakerMask(acmod: u32, lfe: bool)->u32
{
    var mask: u32
    switch acmod
    {
    case 0, 2:
        mask = 0x0003     // Dual mono or stereo.

    case 1:
        mask = 0x0004     // Center.

    case 3:
        mask = 0x0007     // Left, center, right.

    case 4:
        mask = 0x0103     // Left, right, back center.

    case 5:
        mask = 0x0107     // Left, center, right, back center.

    case 6:
        mask = 0x0603     // Left, right, side left, side right.

    case 7:
        mask = 0x0607     // Left, center, right, side left, side right.
    }

    return mask | (lfe ? 0x0008 : 0)
}

// Maps AC-3 bit-stream channel order to ascending WAVE speaker-mask order.
internal func dolbySourceChannel(destination, acmod, nfchans: u32, lfeon: bool)->u32
{
    switch acmod
    {
    case 3, 5, 7:
        if destination == 0
        {
            return 0
        }

        if destination == 1
        {
            return 2
        }

        if destination == 2
        {
            return 1
        }

        if lfeon and destination == 3
        {
            return nfchans
        }

        if destination >= (lfeon ? 4 : 3)
        {
            return destination - (lfeon ? 1 : 0)
        }

    case 4:
        if lfeon and destination == 2
        {
            return nfchans
        }

        if lfeon and destination == 3
        {
            return 2
        }

    case 6:
        if lfeon and destination == 2
        {
            return nfchans
        }

        if lfeon and destination >= 3
        {
            return destination - 1
        }
    }

    return destination
}

// At the start of mantissas, the cursor is still within the packet. A block
// can read up to 256 16-bit mantissas per channel plus shared coupling.
// Leave four more bytes for the last unaligned word.
internal const MantissaReadPadding = (MaxChannels + 1) * SamplesPerBlock * 2 + 4

// The coefficients of one channel in one block.
internal alias Spectrum = [SamplesPerBlock] f64

internal struct BitReader
{
    #[Swag.View]
    data:    [..] const u8     // The bytes that can be read, which go on past the end of the frame for wide loads.
    size:    u64     // Bytes of the frame.
    bitPos:  u64
    overrun: bool
}

private impl BitReader
{
    internal func create(data: [..] const u8, size: u64)->BitReader => BitReader{data, size}

    // Dolby syntax fields and mantissas use at most 16 bits.
    #[Swag.Inline]
    internal mtd read(count: u32)->u32
    {
        if not count
        {
            return 0
        }

        return cast(u32, (.readAligned!{true}(count) >> (32 - count)))
    }

    #[Swag.Inline]
    mtd readAligned!{Guarded: bool}(count: u32)->u32
    {
        let start     = .bitPos
        let byteStart = start >> 3
        .bitPos = start + count
        var word: u32
        #static if Guarded
        {
            if byteStart + 4 <= .size
            {
                word = Math.readBigEndian!{u32}(.data, byteStart)
            }
            else
            {
                if .bitPos > .size * 8
                {
                    .overrun = true
                }

                word = .readTail(byteStart)
            }
        }
        else
        {
            word = Math.readBigEndian!{u32}(.data, byteStart)
        }

        return word << cast(u32, (start & 7))
    }

    // The wide-load guard leaves at most three physical bytes here.
    mtd readTail(byteStart: u64)->u32
    {
        if byteStart >= .size
        {
            return 0
        }

        var word: u32
        for byte in .size - byteStart
        {
            word |= cast(u32, .data[byteStart + byte]) << cast(u32, (24 - 8 * byte))
        }

        return word
    }

    #[Swag.Inline]
    internal mtd readSigned(count: u32)->s32
    {
        if not count
        {
            return 0
        }

        return cast(s32, (cast #bit(s32, .readAligned!{true}(count)) >> (32 - count)))
    }

    #[Swag.Inline]
    internal mtd readBit()->u32
    {
        let at        = .bitPos
        let byteStart = at >> 3
        .bitPos = at + 1
        if byteStart >= .size
        {
            .overrun = true
            return 0
        }

        return (cast(u32, .data[byteStart]) >> (7 - cast(u32, (at & 7)))) & 1
    }

    #[Swag.Inline]
    mtd readMantissa!{Guarded: bool}(count: u32)->u32
        => .readAligned!{Guarded}(count) >> (32 - count)

    #[Swag.Inline]
    mtd readSignedMantissa!{Guarded: bool}(count: u32)->s32
        => cast #bit(s32, .readAligned!{Guarded}(count)) >> (32 - count)

    // Adjacent signed quantizers can share a single aligned word load when
    // they fit in the bits remaining in that word.
    #[Swag.Inline]
    mtd readSignedPair!{Guarded: bool}(first, second: u32)->[2] s32
    {
        let packed = .readAligned!{Guarded}(first + second)
        var result: [2] s32
        result[0] = cast #bit(s32, (packed >> (32 - first)) << (32 - first)) >> (32 - first)
        let next = packed << first
        result[1] = cast #bit(s32, (next >> (32 - second)) << (32 - second)) >> (32 - second)
        return result
    }

    internal mtd skip(count: u64)
    {
        .bitPos += count
        if .bitPos > .size * 8
        {
            .overrun = true
        }
    }
}

internal struct Imdct
{
    delay: [SamplesPerBlock] f64
}

private var g_MonoWindow: [SamplesPerBlock] f64
private var g_LongCos:    [128] f64
private var g_LongSin:    [128] f64
private var g_ShortCos:   [64] f64
private var g_ShortSin:   [64] f64

// The 64- and 128-point transforms share all FFT stages up through length 64.
private var g_FftReverse:     [128] u8
private var g_FftTwiddleReal: [128] f64
private var g_FftTwiddleImag: [128] f64

// The two supported transform sizes have fixed butterfly strides.
#[Swag.Inline]
private func inverseFftStage!{Size: u64, Half: u64}(real, imaginary: [..] f64)
{
    const Width = Half * 2
    for group in Size / Width
    {
        let base = group * Width
        for pair in Half / 2
        {
            let offset      = pair * 2
            let left        = base + offset
            let right       = left + Half
            let twiddleReal = Slice.loadAt!{Simd.F64x2}(g_FftTwiddleReal, Half + offset)
            let twiddleImag = Slice.loadAt!{Simd.F64x2}(g_FftTwiddleImag, Half + offset)
            let rightReal   = Slice.loadAt!{Simd.F64x2}(real, right)
            let rightImag   = Slice.loadAt!{Simd.F64x2}(imaginary, right)
            let productReal = twiddleReal * rightReal - twiddleImag * rightImag
            let productImag = twiddleReal * rightImag + twiddleImag * rightReal
            let leftReal    = Slice.loadAt!{Simd.F64x2}(real, left)
            let leftImag    = Slice.loadAt!{Simd.F64x2}(imaginary, left)
            Slice.storeAt(real, right, leftReal - productReal)
            Slice.storeAt(imaginary, right, leftImag - productImag)
            Slice.storeAt(real, left, leftReal + productReal)
            Slice.storeAt(imaginary, left, leftImag + productImag)
        }
    }
}

private func inverseFft!{Size: u64, FirstStageDone: bool = false}(real, imaginary: [..] f64)
{
    #static if not FirstStageDone
    {
        // The first stage has a unit twiddle and one butterfly per block.
        for pair in Size / 2
        {
            let left      = pair * 2
            let right     = left + 1
            let leftReal  = real[left]
            let leftImag  = imaginary[left]
            let rightReal = real[right]
            let rightImag = imaginary[right]
            real[left]       = leftReal + rightReal
            imaginary[left]  = leftImag + rightImag
            real[right]      = leftReal - rightReal
            imaginary[right] = leftImag - rightImag
        }
    }

    inverseFftStage!{Size, 2}(real, imaginary)
    inverseFftStage!{Size, 4}(real, imaginary)
    inverseFftStage!{Size, 8}(real, imaginary)
    inverseFftStage!{Size, 16}(real, imaginary)
    inverseFftStage!{Size, 32}(real, imaginary)
    if Size == 128
    {
        inverseFftStage!{Size, 64}(real, imaginary)
    }
}

#[Swag.Inline]
private func writeSynthesisSample!{T}(output: [..] T, offset: u64, value, window, previous: f64)
{
    let sample = 2.0 * (value * window + previous)
    #static if #typeof(T) == f32
    {
        output[offset] = cast(f32, sample)
    }
    else
    {
        output[offset] = cast(s16, Math.clamp(sample * 32767.0, -32768.0, 32767.0))
    }
}

// Carry two consecutive radix-two stages through each four-way group.
#[Swag.Inline]
private func inverseFftPair!{Half: u64}(real, imaginary: [..] f64)
{
    const Width = 4 * Half
    for group in 128 / Width
    {
        let base = group * Width
        for row in Half / 2
        {
            let offset = row * 2
            let a      = base + offset
            let b      = a + Half
            let c      = a + 2 * Half
            let d      = a + 3 * Half

            let firstC    = Slice.loadAt!{Simd.F64x2}(g_FftTwiddleReal, Half + offset)
            let firstS    = Slice.loadAt!{Simd.F64x2}(g_FftTwiddleImag, Half + offset)
            let br        = Slice.loadAt!{Simd.F64x2}(real, b)
            let bi        = Slice.loadAt!{Simd.F64x2}(imaginary, b)
            let dr        = Slice.loadAt!{Simd.F64x2}(real, d)
            let di        = Slice.loadAt!{Simd.F64x2}(imaginary, d)
            let brRotated = firstC * br - firstS * bi
            let biRotated = firstC * bi + firstS * br
            let drRotated = firstC * dr - firstS * di
            let diRotated = firstC * di + firstS * dr

            let cr            = Slice.loadAt!{Simd.F64x2}(real, c)
            let ci            = Slice.loadAt!{Simd.F64x2}(imaginary, c)
            let upperEvenReal = cr + drRotated
            let upperEvenImag = ci + diRotated
            let upperOddReal  = cr - drRotated
            let upperOddImag  = ci - diRotated
            let cEven         = Slice.loadAt!{Simd.F64x2}(g_FftTwiddleReal, 2 * Half + offset)
            let sEven         = Slice.loadAt!{Simd.F64x2}(g_FftTwiddleImag, 2 * Half + offset)
            let evenReal      = cEven * upperEvenReal - sEven * upperEvenImag
            let evenImag      = cEven * upperEvenImag + sEven * upperEvenReal
            let ar            = Slice.loadAt!{Simd.F64x2}(real, a)
            let ai            = Slice.loadAt!{Simd.F64x2}(imaginary, a)
            let firstReal     = ar + brRotated
            let firstImag     = ai + biRotated
            Slice.storeAt(real, a, firstReal + evenReal)
            Slice.storeAt(imaginary, a, firstImag + evenImag)
            Slice.storeAt(real, c, firstReal - evenReal)
            Slice.storeAt(imaginary, c, firstImag - evenImag)

            let cOdd       = Slice.loadAt!{Simd.F64x2}(g_FftTwiddleReal, 3 * Half + offset)
            let sOdd       = Slice.loadAt!{Simd.F64x2}(g_FftTwiddleImag, 3 * Half + offset)
            let oddReal    = cOdd * upperOddReal - sOdd * upperOddImag
            let oddImag    = cOdd * upperOddImag + sOdd * upperOddReal
            let secondReal = ar - brRotated
            let secondImag = ai - biRotated
            Slice.storeAt(real, b, secondReal + oddReal)
            Slice.storeAt(imaginary, b, secondImag + oddImag)
            Slice.storeAt(real, d, secondReal - oddReal)
            Slice.storeAt(imaginary, d, secondImag - oddImag)
        }
    }
}

#[Swag.Inline]
private func writeMonoHalf!{Upper: bool, T}(real, imaginary, delay: [..] f64, destination: [..] T)
{
    const Reverse  = cast(Simd.U64x2, [1_u64, 0])
    const MixA     = cast(Simd.U64x2, [0_u64, 2])
    const MixB     = cast(Simd.U64x2, [1_u64, 3])
    const Twice    = cast(Simd.F64x2, [2.0_f64, 2.0])
    const Gain     = cast(Simd.F64x2, [32_767.0_f64, 32_767.0])
    const Bias     = cast(Simd.F64x2, [6_755_399_441_055_744.0_f64, 6_755_399_441_055_744.0])
    const MinPcm   = cast(Simd.F64x2, [-32_768.0_f64, -32_768.0])
    const MaxPcm   = cast(Simd.F64x2, [32_767.0_f64, 32_767.0])
    const PcmWords = cast(Simd.U32x4, [0_u32, 2, 4, 6])
    for group in 32
    {
        let bin    = 2 * group
        let mirror = 62 - bin
        let offset = 2 * bin + (Upper ? 128 : 0)
        var even, odd, futureEven, futureOdd: Simd.F64x2
        #static if Upper
        {
            even       = -Slice.loadAt!{Simd.F64x2}(real, bin)
            odd        = Simd.permute(Slice.loadAt!{Simd.F64x2}(imaginary, 64 + mirror), Reverse)
            futureEven = Slice.loadAt!{Simd.F64x2}(imaginary, bin)
            futureOdd  = -Simd.permute(Slice.loadAt!{Simd.F64x2}(real, 64 + mirror), Reverse)
        }
        else
        {
            even       = -Slice.loadAt!{Simd.F64x2}(imaginary, 64 + bin)
            odd        = Simd.permute(Slice.loadAt!{Simd.F64x2}(real, mirror), Reverse)
            futureEven = -Slice.loadAt!{Simd.F64x2}(real, 64 + bin)
            futureOdd  = Simd.permute(Slice.loadAt!{Simd.F64x2}(imaginary, mirror), Reverse)
        }

        let a      = Simd.permute2(even, odd, MixA)
        let b      = Simd.permute2(even, odd, MixB)
        let soundA = Twice * (a * Slice.loadAt!{Simd.F64x2}(g_MonoWindow, offset) + Slice.loadAt!{Simd.F64x2}(delay, offset))
        let soundB = Twice * (b * Slice.loadAt!{Simd.F64x2}(g_MonoWindow, offset + 2) + Slice.loadAt!{Simd.F64x2}(delay, offset + 2))
        #static if #typeof(T) == f32
        {
            for lane in 2
            {
                destination[offset + lane]     = cast(f32, soundA[lane])
                destination[offset + 2 + lane] = cast(f32, soundB[lane])
            }
        }
        else
        {
            let pcmA = soundA * Gain
            let pcmB = soundB * Gain

            // Above 2^52, adjacent double values differ by one. The offset of
            // 1.5 * 2^52 leaves room for both signs and has low 32 bits zero.
            let wordsA = cast #bit(Simd.S32x4, Math.trunc(Math.clamp(pcmA, MinPcm, MaxPcm)) + Bias)
            let wordsB = cast #bit(Simd.S32x4, Math.trunc(Math.clamp(pcmB, MinPcm, MaxPcm)) + Bias)
            let pcm    = Simd.permute2(wordsA, wordsB, PcmWords)
            Slice.storeAt(destination, offset, cast #bit(Simd.U64x2, Simd.packSigned(pcm, pcm))[0])
        }

        var nextA = Simd.permute2(futureEven, futureOdd, MixA)
        var nextB = Simd.permute2(futureEven, futureOdd, MixB)
        nextA *= Simd.permute(Slice.loadAt!{Simd.F64x2}(g_MonoWindow, 254 - offset), Reverse)
        nextB *= Simd.permute(Slice.loadAt!{Simd.F64x2}(g_MonoWindow, 252 - offset), Reverse)
        Slice.storeAt(delay, offset, nextA)
        Slice.storeAt(delay, offset + 2, nextB)
    }
}

private func imdctLong!{T}(coefficients: [..] const f64, output: [..] T, stride: u32, delay: [..] f64)
{
    var real, imaginary: [128] f64
    for k in 64
    {
        // The high bit of the coefficient index becomes the low bit in FFT order.
        // Build the first butterfly directly while the two rotated inputs are live.
        let j     = k + 64
        let a0    = coefficients[255 - 2 * k]
        let b0    = coefficients[2 * k]
        let a1    = coefficients[255 - 2 * j]
        let b1    = coefficients[2 * j]
        let r0    = a0 * g_LongCos[k] - b0 * g_LongSin[k]
        let i0    = b0 * g_LongCos[k] + a0 * g_LongSin[k]
        let r1    = a1 * g_LongCos[j] - b1 * g_LongSin[j]
        let i1    = b1 * g_LongCos[j] + a1 * g_LongSin[j]
        let index = g_FftReverse[k]
        real[index]          = r0 + r1
        real[index + 1]      = r0 - r1
        imaginary[index]     = i0 + i1
        imaginary[index + 1] = i0 - i1
    }

    inverseFft!{128, true}(real, imaginary)

    for index in 64
    {
        let upperIndex = index + 64
        let lowReal    = real[index] * g_LongCos[index] - imaginary[index] * g_LongSin[index]
        let lowImag    = imaginary[index] * g_LongCos[index] + real[index] * g_LongSin[index]
        let highReal   = real[upperIndex] * g_LongCos[upperIndex] - imaginary[upperIndex] * g_LongSin[upperIndex]
        let highImag   = imaginary[upperIndex] * g_LongCos[upperIndex] + real[upperIndex] * g_LongSin[upperIndex]

        let lowEven  = 2 * index
        let lowOdd   = 127 - lowEven
        let highEven = 128 + lowEven
        let highOdd  = 128 + lowOdd
        writeSynthesisSample(output, lowEven * stride, -highImag, WINDOW[lowEven], delay[lowEven])
        writeSynthesisSample(output, lowOdd * stride, lowReal, WINDOW[lowOdd], delay[lowOdd])
        writeSynthesisSample(output, highEven * stride, -lowReal, WINDOW[highEven], delay[highEven])
        writeSynthesisSample(output, highOdd * stride, highImag, WINDOW[highOdd], delay[highOdd])

        // The overlap goes through the mirrored window.
        delay[lowEven]  = -highReal * WINDOW[highOdd]
        delay[lowOdd]   = lowImag * WINDOW[highEven]
        delay[highEven] = lowImag * WINDOW[lowOdd]
        delay[highOdd]  = -highReal * WINDOW[lowEven]
    }
}

private func imdctMonoLong!{T}(coefficients: [..] const f64, output: [..] T, delay: [..] f64)
{
    var real, imaginary: [128] f64

    // Rotate two bins together, then place their first butterflies in FFT order.
    const Even = cast(Simd.U64x2, [0_u64, 2])
    const Odd  = cast(Simd.U64x2, [1_u64, 3])
    for pair in 32
    {
        let k   = pair * 2
        let low = 2 * k
        let hi  = 254 - low
        let a0  = Simd.permute2(Slice.loadAt!{Simd.F64x2}(coefficients, hi), Slice.loadAt!{Simd.F64x2}(coefficients, hi - 2), Odd)
        let b0  = Simd.permute2(Slice.loadAt!{Simd.F64x2}(coefficients, low), Slice.loadAt!{Simd.F64x2}(coefficients, low + 2), Even)
        let a1  = Simd.permute2(Slice.loadAt!{Simd.F64x2}(coefficients, hi - 128), Slice.loadAt!{Simd.F64x2}(coefficients, hi - 130), Odd)
        let b1  = Simd.permute2(Slice.loadAt!{Simd.F64x2}(coefficients, low + 128), Slice.loadAt!{Simd.F64x2}(coefficients, low + 130), Even)
        let c0  = Slice.loadAt!{Simd.F64x2}(g_LongCos, k)
        let s0  = Slice.loadAt!{Simd.F64x2}(g_LongSin, k)
        let c1  = Slice.loadAt!{Simd.F64x2}(g_LongCos, k + 64)
        let s1  = Slice.loadAt!{Simd.F64x2}(g_LongSin, k + 64)
        let r0  = a0 * c0 - b0 * s0
        let i0  = b0 * c0 + a0 * s0
        let r1  = a1 * c1 - b1 * s1
        let i1  = b1 * c1 + a1 * s1

        let first  = g_FftReverse[k]
        let second = g_FftReverse[k + 1]
        Slice.storeAt(real, first, Simd.permute2(r0 + r1, r0 - r1, Even))
        Slice.storeAt(real, second, Simd.permute2(r0 + r1, r0 - r1, Odd))
        Slice.storeAt(imaginary, first, Simd.permute2(i0 + i1, i0 - i1, Even))
        Slice.storeAt(imaginary, second, Simd.permute2(i0 + i1, i0 - i1, Odd))
    }

    inverseFftPair!{2}(real, imaginary)
    inverseFftPair!{8}(real, imaginary)
    inverseFftPair!{32}(real, imaginary)

    for pair in 64
    {
        let bin = 2 * pair
        let r   = Slice.loadAt!{Simd.F64x2}(real, bin)
        let i   = Slice.loadAt!{Simd.F64x2}(imaginary, bin)
        let c   = Slice.loadAt!{Simd.F64x2}(g_LongCos, bin)
        let s   = Slice.loadAt!{Simd.F64x2}(g_LongSin, bin)
        Slice.storeAt(real, bin, r * c - i * s)
        Slice.storeAt(imaginary, bin, i * c + r * s)
    }

    writeMonoHalf!{false, T}(real, imaginary, delay, output)
    writeMonoHalf!{true, T}(real, imaginary, delay, output)
}

private func imdctShort(coefficients: [..] const f64, output: [..] f64)
{
    // The even coefficients form the first of the two transforms and the odd ones the second.
    var realA, imagA, realB, imagB: [64] f64
    for k in 64
    {
        let a1    = coefficients[2 * (127 - 2 * k)]
        let b1    = coefficients[4 * k]
        let a2    = coefficients[2 * (127 - 2 * k) + 1]
        let b2    = coefficients[4 * k + 1]
        let index = g_FftReverse[k] >> 1
        realA[index] = a1 * g_ShortCos[k] - b1 * g_ShortSin[k]
        imagA[index] = b1 * g_ShortCos[k] + a1 * g_ShortSin[k]
        realB[index] = a2 * g_ShortCos[k] - b2 * g_ShortSin[k]
        imagB[index] = b2 * g_ShortCos[k] + a2 * g_ShortSin[k]
    }

    inverseFft!{64}(realA, imagA)
    inverseFft!{64}(realB, imagB)
    var postRealA, postImagA, postRealB, postImagB: [64] f64
    for index in 64
    {
        postRealA[index] = realA[index] * g_ShortCos[index] - imagA[index] * g_ShortSin[index]
        postImagA[index] = imagA[index] * g_ShortCos[index] + realA[index] * g_ShortSin[index]
        postRealB[index] = realB[index] * g_ShortCos[index] - imagB[index] * g_ShortSin[index]
        postImagB[index] = imagB[index] * g_ShortCos[index] + realB[index] * g_ShortSin[index]
    }

    for index in 64
    {
        output[2 * index]       = -postImagA[index]
        output[2 * index + 1]   = postRealA[63 - index]
        output[128 + 2 * index] = -postRealA[index]
        output[129 + 2 * index] = postImagA[63 - index]
        output[256 + 2 * index] = -postRealB[index]
        output[257 + 2 * index] = postImagB[63 - index]
        output[384 + 2 * index] = postImagB[index]
        output[385 + 2 * index] = -postRealB[63 - index]
    }
}

// The long stereo kernel keeps its overlap in PCM channel order.
// Stereo, dual mono, and mono with LFE already have that order in the bitstream.
internal struct StereoImdct
{
    delay:  [2 * SamplesPerBlock] f32
    active: bool
}

private struct StereoSpectrum
{
    real, imaginary: [256] f32
}

private var g_StereoCos, g_StereoSin: [256] f32
private var g_StereoTwiddleReal, g_StereoTwiddleImag: [256] f32
private var g_StereoWindow: [512] f32

#[Swag.Inline]
private func fftStereoStage!{Half: u64}(fft: *StereoSpectrum)
{
    const Width = 2 * Half
    for group in 128 / Width
    {
        let base = group * Width * 2
        for row in Half / 2
        {
            let offset      = row * 4
            let left        = base + offset
            let right       = left + 2 * Half
            let r           = Slice.loadAt!{Simd.F32x4}(fft.real, right)
            let i           = Slice.loadAt!{Simd.F32x4}(fft.imaginary, right)
            let c           = Slice.loadAt!{Simd.F32x4}(g_StereoTwiddleReal, 2 * Half + offset)
            let w           = Slice.loadAt!{Simd.F32x4}(g_StereoTwiddleImag, 2 * Half + offset)
            let productReal = r * c - i * w
            let productImag = i * c + r * w
            let leftReal    = Slice.loadAt!{Simd.F32x4}(fft.real, left)
            let leftImag    = Slice.loadAt!{Simd.F32x4}(fft.imaginary, left)
            Slice.storeAt(fft.real, left, leftReal + productReal)
            Slice.storeAt(fft.imaginary, left, leftImag + productImag)
            Slice.storeAt(fft.real, right, leftReal - productReal)
            Slice.storeAt(fft.imaginary, right, leftImag - productImag)
        }
    }
}

private func prepareStereoSpectrum(fft: *StereoSpectrum, left, right: [..] const f64)
{
    for k in 128
    {
        let hi     = 255 - 2 * k
        let lo     = 2 * k
        let a      = cast(f32, left[hi])
        let b      = cast(f32, left[lo])
        let c      = cast(f32, right[hi])
        let d      = cast(f32, right[lo])
        let index  = 2 * cast(u32, g_FftReverse[k])
        let cosine = g_StereoCos[lo]
        let sine   = g_StereoSin[lo]
        fft.real[index]          = a * cosine - b * sine
        fft.imaginary[index]     = b * cosine + a * sine
        fft.real[index + 1]      = c * cosine - d * sine
        fft.imaginary[index + 1] = d * cosine + c * sine
    }

    // Each vector holds one complex component for two bins in both channels.
    const DuplicateFirst   = cast(Simd.U32x4, [0_u32, 1, 0, 1])
    const DuplicateLast    = cast(Simd.U32x4, [2_u32, 3, 2, 3])
    const SumAndDifference = cast(Simd.F32x4, [1.0_f32, 1, -1, -1])
    for group in 64
    {
        let index = 4 * group
        let r     = Slice.loadAt!{Simd.F32x4}(fft.real, index)
        let i     = Slice.loadAt!{Simd.F32x4}(fft.imaginary, index)
        let r0    = Simd.permute(r, DuplicateFirst)
        let i0    = Simd.permute(i, DuplicateFirst)
        let r1    = Simd.permute(r, DuplicateLast)
        let i1    = Simd.permute(i, DuplicateLast)
        Slice.storeAt(fft.real, index, r0 + r1 * SumAndDifference)
        Slice.storeAt(fft.imaginary, index, i0 + i1 * SumAndDifference)
    }

    fftStereoStage!{2}(fft)
    fftStereoStage!{4}(fft)
    fftStereoStage!{8}(fft)
    fftStereoStage!{16}(fft)
    fftStereoStage!{32}(fft)
    fftStereoStage!{64}(fft)

    for group in 64
    {
        let index = group * 4
        let r     = Slice.loadAt!{Simd.F32x4}(fft.real, index)
        let i     = Slice.loadAt!{Simd.F32x4}(fft.imaginary, index)
        let c     = Slice.loadAt!{Simd.F32x4}(g_StereoCos, index)
        let w     = Slice.loadAt!{Simd.F32x4}(g_StereoSin, index)
        Slice.storeAt(fft.real, index, r * c - i * w)
        Slice.storeAt(fft.imaginary, index, i * c + r * w)
    }
}

#[Swag.Inline]
private func writeStereoHalf!{Upper: bool, Stride: u32, T}(fft: *const StereoSpectrum, delay: [..] f32, destination: [..] T)
{
    // Reverse the time samples and keep the two channel lanes in order.
    const ReverseFrames = cast(Simd.U32x4, [2_u32, 3, 0, 1])
    const MixFirst      = cast(Simd.U32x4, [0_u32, 1, 4, 5])
    const MixLast       = cast(Simd.U32x4, [2_u32, 3, 6, 7])
    const Gain          = cast(Simd.F32x4, [65_534.0_f32, 65_534.0, 65_534.0, 65_534.0])
    const High          = cast(Simd.F32x4, [32_767.0_f32, 32_767.0, 32_767.0, 32_767.0])
    const Low           = cast(Simd.F32x4, [-32_768.0_f32, -32_768.0, -32_768.0, -32_768.0])
    for group in 32
    {
        let bin    = 4 * group
        let mirror = 124 - bin
        var offset = 2 * bin
        var even, odd, futureEven, futureOdd: Simd.F32x4
        if Upper
        {
            offset     += 256
            even       = -Slice.loadAt!{Simd.F32x4}(fft.real, bin)
            odd        = Simd.permute(Slice.loadAt!{Simd.F32x4}(fft.imaginary, 128 + mirror), ReverseFrames)
            futureEven = Slice.loadAt!{Simd.F32x4}(fft.imaginary, bin)
            futureOdd  = -Simd.permute(Slice.loadAt!{Simd.F32x4}(fft.real, 128 + mirror), ReverseFrames)
        }
        else
        {
            even       = -Slice.loadAt!{Simd.F32x4}(fft.imaginary, 128 + bin)
            odd        = Simd.permute(Slice.loadAt!{Simd.F32x4}(fft.real, mirror), ReverseFrames)
            futureEven = -Slice.loadAt!{Simd.F32x4}(fft.real, 128 + bin)
            futureOdd  = Simd.permute(Slice.loadAt!{Simd.F32x4}(fft.imaginary, mirror), ReverseFrames)
        }

        let a      = Simd.permute2(even, odd, MixFirst)
        let b      = Simd.permute2(even, odd, MixLast)
        let soundA = a * Slice.loadAt!{Simd.F32x4}(g_StereoWindow, offset) + Slice.loadAt!{Simd.F32x4}(delay, offset)
        let soundB = b * Slice.loadAt!{Simd.F32x4}(g_StereoWindow, offset + 4) + Slice.loadAt!{Simd.F32x4}(delay, offset + 4)
        #static if #typeof(T) == f32
        {
            let output = destination[(offset / 2) * Stride to]
            for lane in 2
            {
                output[lane * Stride]           = 2 * soundA[2 * lane]
                output[lane * Stride + 1]       = 2 * soundA[2 * lane + 1]
                output[(lane + 2) * Stride]     = 2 * soundB[2 * lane]
                output[(lane + 2) * Stride + 1] = 2 * soundB[2 * lane + 1]
            }
        }
        else
        {
            let sampleA = soundA * Gain
            let sampleB = soundB * Gain
            let pcmA    = Simd.truncateToS32(Swag.min(Swag.max(sampleA, Low), High))
            let pcmB    = Simd.truncateToS32(Swag.min(Swag.max(sampleB, Low), High))
            let packed  = Simd.packSigned(pcmA, pcmB)
            if Stride == 2
            {
                Slice.storeAt(destination, offset, packed)
            }
            else
            {
                let frames = cast #bit(Simd.U32x4, packed)
                let output = destination[(offset / 2) * Stride to]
                for lane in 4
                {
                    Slice.storeAt(output, lane * Stride, frames[lane])
                }
            }
        }

        var nextA = Simd.permute2(futureEven, futureOdd, MixFirst)
        var nextB = Simd.permute2(futureEven, futureOdd, MixLast)
        nextA *= Simd.permute(Slice.loadAt!{Simd.F32x4}(g_StereoWindow, 508 - offset), ReverseFrames)
        nextB *= Simd.permute(Slice.loadAt!{Simd.F32x4}(g_StereoWindow, 504 - offset), ReverseFrames)
        Slice.storeAt(delay, offset, nextA)
        Slice.storeAt(delay, offset + 4, nextB)
    }
}

impl StereoImdct
{
    // Hand the previous block's delay back to the scalar path on a window switch.
    mtd restorePair(left, right: *Imdct)
    {
        if not .active
        {
            return
        }

        for index in SamplesPerBlock
        {
            left.delay[index]  = cast(f64, .delay[2 * index])
            right.delay[index] = cast(f64, .delay[2 * index + 1])
        }

        .active = false
    }

    mtd processPair!{Stride: u32, T}(left, right: *Imdct, leftSpectrum, rightSpectrum: [..] const f64, output: [..] T)
    {
        if not .active
        {
            for index in SamplesPerBlock
            {
                .delay[2 * index]     = cast(f32, left.delay[index])
                .delay[2 * index + 1] = cast(f32, right.delay[index])
            }

            .active = true
        }

        var fft: StereoSpectrum
        prepareStereoSpectrum(ref fft, leftSpectrum, rightSpectrum)
        writeStereoHalf!{false, Stride, T}(ref fft, .delay, output)
        writeStereoHalf!{true, Stride, T}(ref fft, .delay, output)
    }

    mtd restore(states: *[MaxChannels] Imdct)
        => .restorePair(ref (deref states)[0], ref (deref states)[1])

    mtd process!{T}(states: *[MaxChannels] Imdct, coefficients: [..] const Spectrum, output: [..] T)
        => .processPair!{2, T}(ref (deref states)[0], ref (deref states)[1], coefficients[0], coefficients[1], output)
}

// Six decoded channels imply the 3/2 layout with LFE.
private const SurroundWaveChannels: [MaxChannels] u32 = #run
{
    var result: [MaxChannels] u32
    for output in result.count
    {
        result[output] = dolbySourceChannel(cast(u32, output), 7, MaxFullBandwidthChannels, true)
    }

    return result
}

internal struct SurroundImdct
{
    pairs:          [MaxChannels / 2] StereoImdct
    sourceChannels: [MaxChannels] u32
    layout:         u32 = Swag.U32.Max
}

impl SurroundImdct
{
    mtd reset()
    {
        .layout = Swag.U32.Max
        for index in .pairs.count
        {
            .pairs[index].active = false
        }
    }

    mtd process!{T}(states: *[MaxChannels] Imdct, coefficients: [..] const Spectrum, shortBlocks: *const ([MaxFullBandwidthChannels] bool), destination: [..] T)
    {
        for pair in .pairs.count
        {
            let output     = 2 * pair
            let left       = SurroundWaveChannels[output]
            let right      = SurroundWaveChannels[output + 1]
            let leftShort  = left < MaxFullBandwidthChannels and (deref shortBlocks)[left]
            let rightShort = right < MaxFullBandwidthChannels and (deref shortBlocks)[right]
            let state      = ref .pairs[pair]
            if not leftShort and not rightShort
            {
                state.processPairFused!{MaxChannels, T}(ref (deref states)[left], ref (deref states)[right], coefficients[left], coefficients[right], destination[output to])
            }
            else
            {
                state.restorePair(ref (deref states)[left], ref (deref states)[right])
                (deref states)[left].process(coefficients[left], leftShort, destination[output to], MaxChannels)
                (deref states)[right].process(coefficients[right], rightShort, destination[output + 1 to], MaxChannels)
            }
        }
    }

    mtd processMapped!{Stride: u32, T}(states: *[MaxChannels] Imdct, coefficients: [..] const Spectrum, shortBlocks: *const ([MaxFullBandwidthChannels] bool), acmod, nfchans: u32, lfe: bool, destination: [..] T)
    {
        let layout = 2 * acmod + (lfe ? 1 : 0)
        if layout != .layout
        {
            // The public packet decoder permits different layouts with the same
            // channel count. Restore each old pair before assigning its buffers.
            for pair in Stride / 2
            {
                .pairs[pair].restorePair(ref (deref states)[.sourceChannels[2 * pair]], ref (deref states)[.sourceChannels[2 * pair + 1]])
            }

            for channel in Stride
            {
                .sourceChannels[channel] = dolbySourceChannel(cast(u32, channel), acmod, nfchans, lfe)
            }

            .layout = layout
        }

        for pair in Stride / 2
        {
            let output        = 2 * pair
            let left          = .sourceChannels[output]
            let right         = .sourceChannels[output + 1]
            let leftShort     = left < nfchans and (deref shortBlocks)[left]
            let rightShort    = right < nfchans and (deref shortBlocks)[right]
            let leftSpectrum  = coefficients[left][to]
            let rightSpectrum = coefficients[right][to]
            let pairState     = ref .pairs[pair]
            if not leftShort and not rightShort
            {
                pairState.processPairFused!{Stride, T}(ref (deref states)[left], ref (deref states)[right], leftSpectrum, rightSpectrum, destination[output to])
            }
            else
            {
                pairState.restorePair(ref (deref states)[left], ref (deref states)[right])
                (deref states)[left].process(leftSpectrum, leftShort, destination[output to], Stride)
                (deref states)[right].process(rightSpectrum, rightShort, destination[output + 1 to], Stride)
            }
        }

        if Stride & 1
        {
            let source     = .sourceChannels[Stride - 1]
            let shortBlock = source < nfchans and (deref shortBlocks)[source]
            (deref states)[source].process(coefficients[source], shortBlock, destination[Stride - 1 to], Stride)
        }
    }
}

impl Imdct
{
    mtd reset() => Slice.clear(Slice.asMutableBytes(.delay))

    // Write the channel at its interleaved stride after applying the synthesis window.
    mtd process!{T}(coefficients: [..] const f64, shortBlocks: bool, output: [..] T, stride: u32)
    {
        if not shortBlocks
        {
            if stride == 1
            {
                imdctMonoLong(coefficients, output, .delay)
                return
            }

            imdctLong(coefficients, output, stride, .delay)
            return
        }

        var time: [512] f64
        imdctShort(coefficients, time)
        for index in 256
        {
            writeSynthesisSample(output, index * stride, time[index], WINDOW[index], .delay[index])
            .delay[index] = time[256 + index] * WINDOW[255 - index]
        }
    }
}

internal struct DeltaAllocation
{
    mode:   u32
    count:  u32
    offset: [8] u32
    length: [8] u32
    value:  [8] u32
}

private func logarithmicAdd(a, b: s32)->s32
{
    let difference = a - b
    let address    = Math.min(Math.abs(difference) >> 1, 255)
    return Math.max(a, b) + LATAB[address]
}

private func lowCompensation(value, first, second, bin: s32)->s32
{
    if bin < 7
    {
        if first + 256 == second
        {
            return 384
        }

        if first > second
        {
            return Math.max(0, value - 64)
        }

        return value
    }

    if bin < 20
    {
        if first + 256 == second
        {
            return 320
        }

        if first > second
        {
            return Math.max(0, value - 64)
        }

        return value
    }

    return Math.max(0, value - 128)
}

private const DitherMultiplier = 1_664_525_u32
private const DitherIncrement  = 1_013_904_223_u32

private struct DitherSteps
{
    multipliers: [4] u32
    increments:  [4] u32
}

private const DitherQuads: [3] DitherSteps = #run
{
    var result: [3] DitherSteps
    var multiplier = 1_u32
    var increment  = 0_u32
    for quad in 3
    {
        for lane in 4
        {
            multiplier                     *= #wrap DitherMultiplier
            increment                      *= #wrap DitherMultiplier
            increment                      += #wrap DitherIncrement
            result[quad].multipliers[lane] = multiplier
            result[quad].increments[lane]  = increment
        }
    }

    return result
}

// A block reusing its bit allocation also reuses the matching dequantization gains.
internal struct PreparedMantissaGains
{
    channel:  [MaxFullBandwidthChannels, SamplesPerBlock] f64
    coupling: [SamplesPerBlock] f64
    lfe:      [7] f64
}

internal struct DitherGenerator
{
    state: u32
}

private impl DitherGenerator
{
    #[Swag.Inline]
    internal mtd get(gain: f64)->f64
    {
        .state *= #wrap DitherMultiplier
        .state += #wrap DitherIncrement
        return cast(f64, cast(s32, (.state >> 8)) - 8_388_608) * gain
    }

    // Four consecutive BAP-zero bins consume four dither states in order.
    #[Swag.Inline]
    mtd writeDitherGroup!{Scaled: bool, Quad: u64}(seed: Simd.U32x4, destination: [..] f64, gains: [..] const f64, couplingScale: f64)->u32
    {
        const Advance   = cast(Simd.U32x4, DitherQuads[Quad].multipliers)
        const Increment = cast(Simd.U32x4, DitherQuads[Quad].increments)
        const Bias      = cast(Simd.U32x4, [0x4330_0000_u32, 0x4330_0000, 0x4330_0000, 0x4330_0000])
        const Center    = cast(Simd.F64x2, [4_503_599_635_759_104.0_f64, 4_503_599_635_759_104.0])
        let states = seed * Advance + Increment

        // Put the 24-bit integer beside the exponent for 2^52, then subtract
        // 2^52 + 2^23 to recover the exact centered dither integers.
        let fractions = states >> 8
        let low       = cast #bit(Simd.F64x2, Simd.interleaveLow(fractions, Bias))
        let high      = cast #bit(Simd.F64x2, Simd.interleaveHigh(fractions, Bias))
        var first     = (low - Center) * Slice.loadAt!{Simd.F64x2}(gains, 0)
        var second    = (high - Center) * Slice.loadAt!{Simd.F64x2}(gains, 2)
        if Scaled
        {
            let scale = Simd.splat(couplingScale)
            first  *= scale
            second *= scale
        }

        Slice.storeAt(destination, 0, first)
        Slice.storeAt(destination, 2, second)
        return states[3]
    }

    #[Swag.Inline]
    mtd writeQuad!{Scaled: bool}(destination: [..] f64, gains: [..] const f64, couplingScale: f64)
    {
        .state = .writeDitherGroup!{Scaled, 0}(Simd.splat(.state), destination, gains, couplingScale)
    }

    // Compute adjacent groups directly from their shared starting state.
    #[Swag.Inline]
    mtd writeDitherRun!{Scaled: bool, Quads: u64}(destination: [..] f64, gains: [..] const f64, couplingScale: f64)
    {
        let seed = Simd.splat(.state)
        discard .writeDitherGroup!{Scaled, 0}(seed, destination, gains, couplingScale)
        if Quads == 2
        {
            .state = .writeDitherGroup!{Scaled, 1}(seed, destination[4 to], gains[4 to], couplingScale)
        }
        else
        {
            discard .writeDitherGroup!{Scaled, 1}(seed, destination[4 to], gains[4 to], couplingScale)
            .state = .writeDitherGroup!{Scaled, 2}(seed, destination[8 to], gains[8 to], couplingScale)
        }
    }
}

private const PreparedMantissaWidth: [16] u32 = [0, 0, 0, 0, 0, 0, 5, 6, 7, 8, 9, 10, 11, 12, 14, 16]

// Keep group codes 0 through 5 and encode signed quantizers by width plus one.
#[Swag.Inline]
private func preparedMantissaCode(bap: s32)->s32
    => bap >= 6 ? cast(s32, PreparedMantissaWidth[bap] + 1) : bap

internal const PreparedMantissaGain: [16 * 32] f64 = #run
{
    const Levels: [6] f64 = [1.0, 3.0, 5.0, 7.0, 11.0, 15.0]
    var result: [16 * 32] f64
    for bap in 16
    {
        var gain = 1.4142135623730951 / 16_777_216.0
        if bap >= 6
        {
            gain = 1.0 / cast(f64, 1_u32 << (PreparedMantissaWidth[bap] - 1))
        }
        else if bap
        {
            gain = 2.0 / Levels[bap]
        }

        for exponent in 32
        {
            result[32 * bap + exponent] = gain
            gain *= 0.5
        }
    }

    return result
}

// Resolve each possible allocation address without a branch on the quantizer.
private const PreparedMantissaAddress: [64] u32 = #run
{
    var result: [64] u32
    for index in result.count
    {
        let bap = BAPTAB[index]
        result[index] = cast(u32, (bap << 10) | preparedMantissaCode(bap))
    }

    return result
}

// The value that zero coarse and fine signal-to-noise offsets give.
private const NoMantissaOffset = -960_s32

#[Swag.Inline]
private func psychoacousticMask(psd, excitation, knee, hearingThreshold: s32)->s32
    => Math.max(excitation + (Math.max(knee - psd, 0) >> 2), hearingThreshold)

// Legacy AC-3 bitstream identifiers 9 and 10 divide the sample rate by two and four.
private const AllocationHearingThresholds: [9, 50] s32 = #run
{
    var result: [9, 50] s32
    for shift in 3
    {
        for rate in 3
        {
            for band in 50
            {
                result[3 * shift + rate, band] = HTH[rate, band >> shift]
            }
        }
    }

    return result
}

// `Hybrid` selects the quantizers of the E-AC-3 hybrid transform. Their gains are the bare exponents,
// except for a bin without bits, which keeps the gain of its dither.
internal func bitAllocation!{Hybrid: bool}(rateIndex: u32, start, end: s32, exponents: [..] const s32, fastGain, slowGain, fastDecay, slowDecay, dbKnee, floor, snrOffset, fastLeak, slowLeak: s32, delta: maybe *const DeltaAllocation, result: [..] s32, gains: [..] f64) fail
{
    if start < 0 or end <= start or end > 253
    {
        fail InvalidFormatError{"Dolby bit-allocation range is invalid"}
    }

    // The lowest offset stands for a channel without a single mantissa bit.
    if snrOffset == NoMantissaOffset
    {
        for index in cast(u64, end - start)
        {
            result[index] = 0
            gains[index]  = PreparedMantissaGain[exponents[index]]
        }

        return
    }

    var currentFastLeak = fastLeak
    var currentSlowLeak = slowLeak
    let bandStart       = MASKTAB[start]
    let bandEnd         = MASKTAB[end - 1] + 1
    var bandPsd, mask: [50] s32
    if bandStart < 0 or bandEnd <= bandStart or bandEnd > mask.count
    {
        fail InvalidFormatError{"Dolby bit-allocation bands exceed the core limit"}
    }

    var index = 0_s32
    var band  = bandStart
    while band < bandEnd
    {
        let last = Math.min(BNDTAB[band] + BNDSZ[band], end) - start
        var sum  = 3072 - (exponents[index] << 7)
        index += 1
        while index < last
        {
            sum   = logarithmicAdd(sum, 3072 - (exponents[index] << 7))
            index += 1
        }

        bandPsd[band] = sum
        band += 1
    }

    var begin   = bandStart
    var lowComp = 0_s32
    if not bandStart
    {
        lowComp = lowCompensation(lowComp, bandPsd[0], bandPsd[1], 0)
        mask[0] = psychoacousticMask(bandPsd[0], bandPsd[0] - fastGain - lowComp, dbKnee, AllocationHearingThresholds[rateIndex, 0])
        lowComp = lowCompensation(lowComp, bandPsd[1], bandPsd[2], 1)
        mask[1] = psychoacousticMask(bandPsd[1], bandPsd[1] - fastGain - lowComp, dbKnee, AllocationHearingThresholds[rateIndex, 1])
        begin   = 7
        var current = 2_s32
        while current < 7
        {
            if bandEnd != 7 or current != 6
            {
                lowComp = lowCompensation(lowComp, bandPsd[current], bandPsd[current + 1], current)
            }

            currentFastLeak = bandPsd[current] - fastGain
            currentSlowLeak = bandPsd[current] - slowGain
            mask[current]   = psychoacousticMask(bandPsd[current], currentFastLeak - lowComp, dbKnee, AllocationHearingThresholds[rateIndex, current])
            if (bandEnd != 7 or current != 6) and bandPsd[current] <= bandPsd[current + 1]
            {
                begin = current + 1
                break
            }

            current += 1
        }

        current = begin
        while current < Math.min(bandEnd, 22)
        {
            if bandEnd != 7 or current != 6
            {
                lowComp = lowCompensation(lowComp, bandPsd[current], bandPsd[current + 1], current)
            }

            currentFastLeak = Math.max(currentFastLeak - fastDecay, bandPsd[current] - fastGain)
            currentSlowLeak = Math.max(currentSlowLeak - slowDecay, bandPsd[current] - slowGain)
            mask[current]   = psychoacousticMask(bandPsd[current], Math.max(currentFastLeak - lowComp, currentSlowLeak), dbKnee, AllocationHearingThresholds[rateIndex, current])
            current         += 1
        }

        begin = 22
    }

    var current = begin
    while current < bandEnd
    {
        currentFastLeak = Math.max(currentFastLeak - fastDecay, bandPsd[current] - fastGain)
        currentSlowLeak = Math.max(currentSlowLeak - slowDecay, bandPsd[current] - slowGain)
        mask[current]   = psychoacousticMask(bandPsd[current], Math.max(currentFastLeak, currentSlowLeak), dbKnee, AllocationHearingThresholds[rateIndex, current])
        current         += 1
    }

    if delta and (delta.mode == 0 or delta.mode == 1)
    {
        if delta.count > delta.offset.count
        {
            fail InvalidFormatError{"Dolby delta allocation has too many segments"}
        }

        band = 0
        for segment in cast(u64, delta.count)
        {
            band += cast(s32, delta.offset[segment])
            let segmentEnd = band + cast(s32, delta.length[segment])
            if band < 0 or segmentEnd > bandEnd or segmentEnd > mask.count
            {
                fail InvalidFormatError{"Dolby delta allocation segment exceeds the channel bands"}
            }

            let code   = cast(s32, delta.value[segment])
            let amount = (code >= 4 ? code - 3 : code - 4) << 7
            for _ in cast(u64, delta.length[segment])
            {
                mask[band] += amount
                band       += 1
            }
        }
    }

    index = 0
    band  = bandStart
    while index < end - start
    {
        let last   = Math.min(BNDTAB[band] + BNDSZ[band], end) - start
        var masked = mask[band] - snrOffset - floor
        if masked < 0
        {
            masked = 0
        }

        masked = (masked & 0x1FE0) + floor

        // One exponent step removes 128 PSD units, or four address units.
        let addressBase = (3072 - masked) >> 5
        while index < last
        {
            let exponent = exponents[index]
            let address  = Math.clamp(addressBase - (exponent << 2), 0, 63)
            if Hybrid
            {
                let quantizer = HybridAllocation[address]
                result[index] = quantizer
                gains[index]  = quantizer ? mantissaScale(exponent) : PreparedMantissaGain[exponent]
                index         += 1
                continue
            }

            let prepared = PreparedMantissaAddress[address]
            result[index] = cast(s32, prepared & 31)
            gains[index]  = PreparedMantissaGain[(prepared >> 5) + cast(u32, exponent)]
            index         += 1
        }

        band += 1
    }
}

// Dolby mantissa exponents are small integers, so their powers of two are exact.
internal func mantissaScale(exponent: s32)->f64 => cast #bit (f64, cast(u64, (1023 - exponent)) << 52)

// Shift out one signed digit at a time. The trailing 1 marks the empty group.
// Reserved codes retain the full group length with zero-valued digits.
private func packedMantissaCodes!{Bits: u32, Levels: u32, Digits: u32}()->[1 << Bits] u32
{
    var result: [1 << Bits] u32
    var validCodes = 1_u32
    for _ in Digits
    {
        validCodes *= Levels
    }

    for code in result.count
    {
        var packed = 1_u32 << (8 * Digits)
        if code < validCodes
        {
            var remaining = cast(u32, code)
            for digit in Digits
            {
                let centered = cast(s32, remaining % Levels) - cast(s32, Levels / 2)
                packed    |= cast(u32, cast #wrap(u8, centered)) << (8 * (Digits - 1 - digit))
                remaining /= Levels
            }
        }

        result[code] = packed
    }

    return result
}

private const LowMantissaWidths: [5] u32      = [5, 7, 3, 7, 4]
private const LowMantissaValues: [5, 128] u32 = #run
{
    let table1 = packedMantissaCodes!{5, 3, 3}()
    let table2 = packedMantissaCodes!{7, 5, 3}()
    let table3 = packedMantissaCodes!{3, 7, 1}()
    let table4 = packedMantissaCodes!{7, 11, 2}()
    let table5 = packedMantissaCodes!{4, 15, 1}()
    var result: [5, 128] u32
    for i in table1.count
    {
        result[0, i] = table1[i]
    }

    for i in table2.count
    {
        result[1, i] = table2[i]
    }

    for i in table3.count
    {
        result[2, i] = table3[i]
    }

    for i in table4.count
    {
        result[3, i] = table4[i]
    }

    for i in table5.count
    {
        result[4, i] = table5[i]
    }

    return result
}

internal struct MantissaReader
{
    #[Swag.View]
    reader: *BitReader
    packed: [5] u32 = [1, 1, 1, 1, 1]
}

impl MantissaReader
{
    func create(reader: *BitReader)->MantissaReader => MantissaReader{reader}

    #[Swag.Inline]
    mtd readSignedPair!{Guarded: bool}(first, second: u32)->[2] s32
        => .reader.readSignedPair!{Guarded}(first, second)

    #[Swag.Inline]
    mtd getPrepared!{Guarded: bool, NonZero: bool}(code: s32, gain: f64)->f64
    {
        if code >= 6
        {
            return cast(f64, .reader.readSignedMantissa!{Guarded}(cast(u32, code - 1))) * gain
        }

        if not NonZero and not code
        {
            return 0
        }

        let index = code - 1
        var group = .packed[index]
        if group == 1
        {
            group = LowMantissaValues[index, .reader.readMantissa!{Guarded}(LowMantissaWidths[index])]
        }

        .packed[index] = group >> 8
        return cast(f64, cast #wrap(s8, group)) * gain
    }
}

#[Swag.Inline]
internal func readChannelMantissas!{Guarded: bool, WideDither: bool, Dither: bool}(mantissas: *MantissaReader, noise: *DitherGenerator, output: [..] f64, codes: [..] const s32, gains: [..] const f64, end: u64, zero: Simd.S32x4)
{
    // Dither assigns every otherwise-zero coefficient in the coded range.
    let clearFrom = Dither ? end : 0_u64
    Slice.clear(output[clearFrom until clearFrom + (SamplesPerBlock - clearFrom)])
    var bin = 0_u64
    while bin < end
    {
        let code = codes[bin]
        if code >= 6 and bin + 1 < end and codes[bin + 1] >= 6
        {
            let firstBits  = cast(u32, code - 1)
            let secondBits = cast(u32, codes[bin + 1] - 1)
            if ((mantissas.reader.bitPos & 7) + firstBits + secondBits) <= 32
            {
                let values = mantissas.readSignedPair!{Guarded}(firstBits, secondBits)
                output[bin]     = cast(f64, values[0]) * gains[bin]
                output[bin + 1] = cast(f64, values[1]) * gains[bin + 1]
                bin             += 2
                continue
            }
        }

        if code
        {
            output[bin] = mantissas.getPrepared!{Guarded, true}(code, gains[bin])
        }
        else if Dither
        {
            if bin + 4 <= end and Simd.allTrue(Slice.loadAt!{Simd.S32x4}(codes, bin) == zero)
            {
                if WideDither and
                   bin + 8 <= end and
                   Simd.allTrue(Slice.loadAt!{Simd.S32x4}(codes, bin + 4) == zero)
                {
                    noise.writeDitherRun!{false, 2}(output[bin to], gains[bin to], 1.0)
                    bin += 8
                    continue
                }

                noise.writeQuad!{false}(output[bin to], gains[bin to], 1.0)
                bin += 4
                continue
            }

            output[bin] = noise.get(gains[bin])
        }

        bin += 1
    }
}

internal func readPreparedMantissas!{Guarded: bool, WideDither: bool}(reader: *BitReader, block: *const Ac3Block, channelCount: u32, lfe: bool, coefficients: [..] Spectrum, prepared: *const PreparedMantissaGains, noise: *DitherGenerator)
{
    var mantissas    = MantissaReader.create(reader)
    var couplingRead = false
    var zeroedQuads:       u64
    var couplingMantissas: [216] f64
    for channel in channelCount
    {
        let output = coefficients[channel][to]
        let codes  = block.channelBap[channel][to]
        let gains  = prepared.channel[channel][to]
        let end    = cast(u64, block.channelEnd[channel])
        let dither = block.dither[channel]
        let zero   = Simd.splat(0_s32)

        if dither
        {
            readChannelMantissas!{Guarded, WideDither, true}(ref mantissas, noise, output, codes, gains, end, zero)
        }
        else
        {
            readChannelMantissas!{Guarded, WideDither, false}(ref mantissas, noise, output, codes, gains, end, zero)
        }

        if block.coupling and block.channelCoupled[channel] and not couplingRead
        {
            let codes = block.couplingBap[to]
            for quad in block.couplingSubbands * 3
            {
                let first = quad * 4
                if Simd.allTrue(Slice.loadAt!{Simd.S32x4}(codes, first) == zero)
                {
                    zeroedQuads |= 1_u64 << cast(u32, quad)
                    continue
                }

                for offset in 4
                {
                    let bin  = first + offset
                    let code = codes[bin]
                    if code
                    {
                        couplingMantissas[bin] = mantissas.getPrepared!{Guarded, true}(code, prepared.coupling[bin])
                    }
                }
            }

            couplingRead = true
        }
    }

    if lfe
    {
        let output = coefficients[channelCount][to]
        Slice.clear(output[until SamplesPerBlock])
        for bin in 7
        {
            output[bin] = mantissas.getPrepared!{Guarded, false}(block.lfeBap[bin], prepared.lfe[bin])
        }
    }

    if block.coupling
    {
        for channel in channelCount where block.channelCoupled[channel]
        {
            let dither      = block.dither[channel]
            let destination = coefficients[channel][block.couplingStart to]
            for subband in block.couplingSubbands
            {
                let scale     = block.couplingCoord[channel, subband] * 8.0
                let firstQuad = subband * 3
                if WideDither and dither and ((zeroedQuads >> cast(u32, firstQuad)) & 7) == 7
                {
                    let offset = firstQuad * 4
                    noise.writeDitherRun!{true, 3}(destination[offset to], prepared.coupling[offset to], scale)
                    continue
                }

                for quad in 3
                {
                    let group  = subband * 3 + quad
                    let source = group * 4
                    if dither and (zeroedQuads & (1_u64 << cast(u32, group)))
                    {
                        noise.writeQuad!{true}(destination[source to], prepared.coupling[source to], scale)
                    }
                    else
                    {
                        for offset in 4
                        {
                            let index = source + offset
                            var value = couplingMantissas[index]
                            if dither and not block.couplingBap[index]
                            {
                                value = noise.get(PreparedMantissaGain[block.couplingExponents[index]])
                            }

                            destination[index] = value * scale
                        }
                    }
                }
            }
        }
    }
}

// Restores the left and right coefficients of the bands that hold their sum and difference.
internal func applyRematrix(block: *const Ac3Block, coefficients: [..] Spectrum)
{
    let coded = Math.min(block.channelEnd[0], block.channelEnd[1])
    for band in block.rematrixCount where block.rematrix[band]
    {
        for bin in REMATRIX_BANDS[band] until Math.max(Math.min(REMATRIX_BANDS[band + 1], coded), REMATRIX_BANDS[band])
        {
            let left  = coefficients[0][bin]
            let right = coefficients[1][bin]
            coefficients[0][bin] = left + right
            coefficients[1][bin] = left - right
        }
    }
}

#init
{
    for index in g_FftReverse.count
    {
        g_FftReverse[index] = Math.reverse(cast(u8, index)) >> 1
    }

    var half = 1_u64
    while half < g_FftTwiddleReal.count
    {
        let angle    = Math.ConstF64.Pi / cast(f64, half)
        let stepReal = Math.cos(angle)
        let stepImag = Math.sin(angle)
        var real     = 1_f64
        var imag     = 0_f64
        for offset in half
        {
            g_FftTwiddleReal[half + offset] = real
            g_FftTwiddleImag[half + offset] = imag
            let nextReal = real * stepReal - imag * stepImag
            imag = real * stepImag + imag * stepReal
            real = nextReal
        }

        half *= 2
    }

    for index in 128
    {
        let angle = 2.0 * Math.ConstF64.Pi * (8.0 * cast(f64, index) + 1.0) / (8.0 * 512.0)
        g_LongCos[index] = -Math.cos(angle)
        g_LongSin[index] = -Math.sin(angle)
    }

    for index in 256
    {
        let bin = index / 2
        g_StereoCos[index]         = cast(f32, g_LongCos[bin])
        g_StereoSin[index]         = cast(f32, g_LongSin[bin])
        g_StereoTwiddleReal[index] = cast(f32, g_FftTwiddleReal[bin])
        g_StereoTwiddleImag[index] = cast(f32, g_FftTwiddleImag[bin])
    }

    for index in SamplesPerBlock
    {
        g_MonoWindow[index] = WINDOW[index]
    }

    for index in 512
    {
        g_StereoWindow[index] = cast(f32, WINDOW[index / 2])
    }

    for index in 64
    {
        let angle = 2.0 * Math.ConstF64.Pi * (8.0 * cast(f64, index) + 1.0) / (4.0 * 512.0)
        g_ShortCos[index] = -Math.cos(angle)
        g_ShortSin[index] = -Math.sin(angle)
    }
}

// Carry two consecutive radix-two stages through each four-way group.
#[Swag.Inline]
private func fftStereoPair!{Half: u64}(fft: *StereoSpectrum)
{
    const Width = 4 * Half
    for group in 128 / Width
    {
        let base = group * Width * 2
        for row in Half / 2
        {
            let offset = row * 4
            let a      = base + offset
            let b      = a + 2 * Half
            let c      = a + 4 * Half
            let d      = a + 6 * Half

            let firstC    = Slice.loadAt!{Simd.F32x4}(g_StereoTwiddleReal, 2 * Half + offset)
            let firstS    = Slice.loadAt!{Simd.F32x4}(g_StereoTwiddleImag, 2 * Half + offset)
            let br        = Slice.loadAt!{Simd.F32x4}(fft.real, b)
            let bi        = Slice.loadAt!{Simd.F32x4}(fft.imaginary, b)
            let dr        = Slice.loadAt!{Simd.F32x4}(fft.real, d)
            let di        = Slice.loadAt!{Simd.F32x4}(fft.imaginary, d)
            let brRotated = br * firstC - bi * firstS
            let biRotated = bi * firstC + br * firstS
            let drRotated = dr * firstC - di * firstS
            let diRotated = di * firstC + dr * firstS

            let cr            = Slice.loadAt!{Simd.F32x4}(fft.real, c)
            let ci            = Slice.loadAt!{Simd.F32x4}(fft.imaginary, c)
            let upperEvenReal = cr + drRotated
            let upperEvenImag = ci + diRotated
            let upperOddReal  = cr - drRotated
            let upperOddImag  = ci - diRotated
            let cEven         = Slice.loadAt!{Simd.F32x4}(g_StereoTwiddleReal, 4 * Half + offset)
            let sEven         = Slice.loadAt!{Simd.F32x4}(g_StereoTwiddleImag, 4 * Half + offset)
            let evenReal      = upperEvenReal * cEven - upperEvenImag * sEven
            let evenImag      = upperEvenImag * cEven + upperEvenReal * sEven
            let ar            = Slice.loadAt!{Simd.F32x4}(fft.real, a)
            let ai            = Slice.loadAt!{Simd.F32x4}(fft.imaginary, a)
            let firstReal     = ar + brRotated
            let firstImag     = ai + biRotated
            Slice.storeAt(fft.real, a, firstReal + evenReal)
            Slice.storeAt(fft.imaginary, a, firstImag + evenImag)
            Slice.storeAt(fft.real, c, firstReal - evenReal)
            Slice.storeAt(fft.imaginary, c, firstImag - evenImag)

            let cOdd       = Slice.loadAt!{Simd.F32x4}(g_StereoTwiddleReal, 6 * Half + offset)
            let sOdd       = Slice.loadAt!{Simd.F32x4}(g_StereoTwiddleImag, 6 * Half + offset)
            let oddReal    = upperOddReal * cOdd - upperOddImag * sOdd
            let oddImag    = upperOddImag * cOdd + upperOddReal * sOdd
            let secondReal = ar - brRotated
            let secondImag = ai - biRotated
            Slice.storeAt(fft.real, b, secondReal + oddReal)
            Slice.storeAt(fft.imaginary, b, secondImag + oddImag)
            Slice.storeAt(fft.real, d, secondReal - oddReal)
            Slice.storeAt(fft.imaginary, d, secondImag - oddImag)
        }
    }
}

private func prepareStereoSpectrumFused(fft: *StereoSpectrum, left, right: [..] const f64)
{
    for k in 128
    {
        let hi     = 255 - 2 * k
        let lo     = 2 * k
        let a      = cast(f32, left[hi])
        let b      = cast(f32, left[lo])
        let c      = cast(f32, right[hi])
        let d      = cast(f32, right[lo])
        let index  = 2 * cast(u32, g_FftReverse[k])
        let cosine = g_StereoCos[lo]
        let sine   = g_StereoSin[lo]
        fft.real[index]          = a * cosine - b * sine
        fft.imaginary[index]     = b * cosine + a * sine
        fft.real[index + 1]      = c * cosine - d * sine
        fft.imaginary[index + 1] = d * cosine + c * sine
    }

    // Each vector holds one complex component for two bins in both channels.
    const DuplicateFirst   = cast(Simd.U32x4, [0_u32, 1, 0, 1])
    const DuplicateLast    = cast(Simd.U32x4, [2_u32, 3, 2, 3])
    const SumAndDifference = cast(Simd.F32x4, [1.0_f32, 1, -1, -1])
    for group in 64
    {
        let index = 4 * group
        let r     = Slice.loadAt!{Simd.F32x4}(fft.real, index)
        let i     = Slice.loadAt!{Simd.F32x4}(fft.imaginary, index)
        let r0    = Simd.permute(r, DuplicateFirst)
        let i0    = Simd.permute(i, DuplicateFirst)
        let r1    = Simd.permute(r, DuplicateLast)
        let i1    = Simd.permute(i, DuplicateLast)
        Slice.storeAt(fft.real, index, r0 + r1 * SumAndDifference)
        Slice.storeAt(fft.imaginary, index, i0 + i1 * SumAndDifference)
    }

    fftStereoPair!{2}(fft)
    fftStereoPair!{8}(fft)
    fftStereoPair!{32}(fft)

    for group in 64
    {
        let index = group * 4
        let r     = Slice.loadAt!{Simd.F32x4}(fft.real, index)
        let i     = Slice.loadAt!{Simd.F32x4}(fft.imaginary, index)
        let c     = Slice.loadAt!{Simd.F32x4}(g_StereoCos, index)
        let w     = Slice.loadAt!{Simd.F32x4}(g_StereoSin, index)
        Slice.storeAt(fft.real, index, r * c - i * w)
        Slice.storeAt(fft.imaginary, index, i * c + r * w)
    }
}

impl StereoImdct
{
    mtd processPairFused!{Stride: u32, T}(left, right: *Imdct, leftSpectrum, rightSpectrum: [..] const f64, output: [..] T)
    {
        if not .active
        {
            for index in SamplesPerBlock
            {
                .delay[2 * index]     = cast(f32, left.delay[index])
                .delay[2 * index + 1] = cast(f32, right.delay[index])
            }

            .active = true
        }

        var fft: StereoSpectrum
        prepareStereoSpectrumFused(ref fft, leftSpectrum, rightSpectrum)
        writeStereoHalf!{false, Stride, T}(ref fft, .delay, output)
        writeStereoHalf!{true, Stride, T}(ref fft, .delay, output)
    }

    mtd processFused!{T}(states: *[MaxChannels] Imdct, coefficients: [..] const Spectrum, output: [..] T)
    {
        .processPairFused!{2, T}(ref (deref states)[0], ref (deref states)[1], coefficients[0], coefficients[1], output)
    }
}
