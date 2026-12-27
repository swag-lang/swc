//! Format: MPEG-4 AAC packet decoder component.
//! Supported: AAC-LC access units of 1024 or 960 samples, AAC Main and AAC LTP ones of 1024 with their prediction, any sample rate, channel configurations 1 through 7, 11, and 12, program configurations of up to eight channels, long/short windows, pulse data, TNS, intensity stereo, coupling channels, and perceptual noise substitution, with the spectral band replication and parametric stereo of HE-AAC. Data stream elements are skipped.
//! Not supported: Other AAC object types, gain control, core-coder dependencies, and extension flags.
//! Role: This file owns AAC syntax, scale factors, spectral decoding, stereo tools, IMDCT, overlap, and PCM output.
//
#global namespace Aac

using Core, Core.Errors, Core.Math

internal const FrameSamples = 1024
internal const MaxBands     = 8 * 52
internal const MaxChannels  = 8

// Place of a coupling channel while it is read, after the ones that are played.
private const CouplingChannel = MaxChannels
private const CodedChannels   = MaxChannels + 1

internal const MaxPacketBatchSize  = 512_u64
internal const MaxPacketBatchLanes = 4_u64

// The transforms work at the scale of PCM16.
private const Float32Step     = 1.0_f32 / 32_768
private const BatchStateCount = 64_u64

// A nonzero lookup entry packs four biased six-bit coefficients followed by the number
// of bits consumed. Long words, and prefixes near the end of the packet, use the tree.
private const SpectralPrefixBits = 11
private const SpectralValueBias  = 16
private const SpectralValueBits  = 6
private const SpectralValueMask  = (1_u32 << SpectralValueBits) - 1
private const SpectralCountShift = 4 * SpectralValueBits
private const EscapePrefixBits   = 14
private const EscapePrefixRows   = 256
private const EscapeSuffixBits   = EscapePrefixBits - SpectralPrefixBits
private const EscapeSuffixMask   = (1_u32 << EscapeSuffixBits) - 1
private const SecondaryEscape    = 1_u32 << 31

internal struct BitReader
{
    data:    [*] const u8
    length:  u64
    offset:  u64
    word:    u64
    valid:   s32
    overrun: bool
}

impl BitReader
{
    func create(data: [*] const u8, length: u64)->BitReader => BitReader{data, length}

    mtd const left()->u64 => (.length - .offset) * 8 + cast(u64, .valid)

    // The high .valid bits are available to readers. The remaining low bits can
    // already contain matching lookahead from the next refill.
    #[Swag.NoInline]
    mtd refill()
    {
        let bytes = .length - .offset
        if bytes >= 8
        {
            let next = Math.bigEndianToNative(cast([*] const u64, .data + .offset)[0])
            .word |= next >> .valid
            let count = (64 - .valid) / 8
            .valid  += 8 * count
            .offset += cast(u64, count)
            return
        }

        if bytes >= 4
        {
            let next = Math.bigEndianToNative(cast([*] const u32, .data + .offset)[0])
            .valid  += 32
            .word   |= cast(u64, next) << (64 - .valid)
            .offset += 4
            return
        }

        for bytes
        {
            .valid  += 8
            .word   |= cast(u64, .data[.offset]) << (64 - .valid)
            .offset += 1
        }
    }

    #[Swag.Inline]
    mtd ensure(count: s32)->bool
    {
        if .valid >= count
        {
            return true
        }

        .refill()
        return .valid >= count
    }

    #[Swag.Inline]
    mtd const peek(count: s32)->u32 => cast(u32, (.word >> (64 - count)))

    #[Swag.Inline]
    mtd consume(count: s32)
    {
        .word  <<= count
        .valid -= count
    }

    mtd get(count: s32)->u32
    {
        if not count
        {
            return 0
        }

        let enough = .ensure(count)
        let value  = .peek(count)
        if enough
        {
            .consume(count)
        }
        else
        {
            .word    = 0
            .valid   = 0
            .overrun = true
        }

        return value
    }

    mtd get1()->u32
    {
        if not .ensure(1)
        {
            .overrun = true
            return 0
        }

        let bit = cast(u32, (.word >> 63))
        .consume(1)
        return bit
    }

    mtd readEscapeMagnitude()->s32 fail
    {
        if .ensure(12)
        {
            let leading = cast(s32, Math.leadingZeros(~.word))
            if leading > 11
            {
                fail InvalidFormatError{"AAC escape coefficient is too large"}
            }

            let bits  = leading + 4
            let count = leading + 1 + bits
            if .valid >= count
            {
                let base   = 1_u32 << bits
                let suffix = .peek(count) & (base - 1)
                .consume(count)
                return cast(s32, base + suffix)
            }

            .consume(leading + 1)
            return (1 << bits) + cast(s32, .get(bits))
        }

        var leading = 0_s32
        while .get1()
        {
            leading += 1
        }

        if leading > 11
        {
            fail InvalidFormatError{"AAC escape coefficient is too large"}
        }

        let bits = leading + 4
        return (1 << bits) + cast(s32, .get(bits))
    }
}

internal const HuffPrefixBits = 8

internal struct HuffPrefix
{
    next: s16
    bits: u8
}

internal struct HuffTree
{
    child:    [600, 2] s32
    nodes:    s32 = 1
    prefixes: [1 << HuffPrefixBits] HuffPrefix
}

internal impl HuffTree
{
    // Builds the tree of the codes that [[HuffLengthShift]] describes.
    mtd build(codes: [..] const u32)
    {
        .reset()
        for code, index in codes
        {
            .insert(code & ((1_u32 << HuffLengthShift) - 1), cast(s32, code >> HuffLengthShift), cast(s32, index))
        }

        .buildPrefixes()
    }

    mtd reset()
    {
        .nodes = 1
        Memory.set(ref .child, 0, #sizeof(.child))
    }

    mtd insert(code: u32, bitCount, leaf: s32)
    {
        var at  = 0_s32
        var bit = bitCount - 1
        while bit >= 0
        {
            let branch = cast(s32, ((code >> cast(u32, bit)) & 1))
            if not bit
            {
                .child[at, branch] = ~leaf
                return
            }

            if .child[at, branch] <= 0
            {
                if .nodes >= 600
                {
                    return
                }

                .child[at, branch] = .nodes
                .child[.nodes, 0]  = 0
                .child[.nodes, 1]  = 0
                .nodes += 1
            }

            at  = .child[at, branch]
            bit -= 1
        }
    }

    mtd buildPrefixes()
    {
        for index in .prefixes.count
        {
            var next = 0_s32
            for bit in HuffPrefixBits
            {
                next = .child[next, (index >> (HuffPrefixBits - 1 - bit)) & 1]
                .prefixes[index] = {cast(s16, next), cast(u8, bit + 1)}
                if next <= 0
                {
                    break
                }
            }
        }
    }

    mtd const decode(reader: *BitReader)->s32
    {
        var at   = 0_s32
        var used = 0_s32
        if reader.ensure(HuffPrefixBits)
        {
            let prefix = .prefixes[reader.peek(HuffPrefixBits)]
            reader.consume(cast(s32, prefix.bits))
            at   = prefix.next
            used = prefix.bits
            if at <= 0
            {
                return ~at
            }
        }

        for used until 24
        {
            let next = .child[at, reader.get1()]
            if next <= 0
            {
                return ~next
            }

            at = next
        }

        return -1
    }
}

private struct ImdctOverlap
{
    leftWindow:  [*] const f32
    rightWindow: [*] const f32
    history:     [*] f32
}

private struct ImdctPlan
{
    reverse: [512] u32
    fftReal: [512] f32
    fftImag: [512] f32
    twReal:  [512] f32
    twImag:  [512] f32
}

private impl ImdctPlan
{
    mtd init(size: s32)
    {
        let quarter = cast(u32, size / 4)
        let shift   = Swag.leadingZeros(quarter) + 1
        for i in quarter
        {
            .reverse[i] = Math.reverse(cast(u32, i)) >> shift
        }

        // Each stage stores adjacent twiddle factors for contiguous SIMD loads.
        let pi        = Math.ConstF64.Pi
        var stride    = quarter / 2
        var butterfly = 1_u32
        while butterfly < quarter
        {
            for j in butterfly
            {
                let angle = 2.0 * pi * cast(f64, j * stride) / cast(f64, quarter)
                .fftReal[butterfly + j] = cast(f32, Math.cos(angle))
                .fftImag[butterfly + j] = cast(f32, Math.sin(angle))
            }

            stride    >>= 1
            butterfly <<= 1
        }

        let half = size / 2
        for i in cast(u64, quarter)
        {
            let angle = pi * (cast(f64, i) + 0.125) / cast(f64, half)
            .twReal[i] = cast(f32, Math.cos(angle))
            .twImag[i] = -cast(f32, Math.sin(angle))
        }
    }

    #[Swag.Inline]
    mtd const storeQuartets!{Quarter: u64}(destination: [*] f32, first: u32, a, b, c, d: Simd.F32x4)
    {
        let ai     = cast #bit(Simd.U32x4, a)
        let bi     = cast #bit(Simd.U32x4, b)
        let ci     = cast #bit(Simd.U32x4, c)
        let di     = cast #bit(Simd.U32x4, d)
        let lowAB  = cast #bit(Simd.U64x2, Simd.interleaveLow(ai, bi))
        let lowCD  = cast #bit(Simd.U64x2, Simd.interleaveLow(ci, di))
        let highAB = cast #bit(Simd.U64x2, Simd.interleaveHigh(ai, bi))
        let highCD = cast #bit(Simd.U64x2, Simd.interleaveHigh(ci, di))
        let output = destination + first
        Simd.store(output, cast #bit(Simd.F32x4, Simd.interleaveLow(lowAB, lowCD)))
        Simd.store(output + Quarter / 2, cast #bit(Simd.F32x4, Simd.interleaveHigh(lowAB, lowCD)))
        Simd.store(output + Quarter / 4, cast #bit(Simd.F32x4, Simd.interleaveLow(highAB, highCD)))
        Simd.store(output + 3 * Quarter / 4, cast #bit(Simd.F32x4, Simd.interleaveHigh(highAB, highCD)))
    }

    #[Swag.Inline]
    mtd const runFftPair!{Quarter: u64, Butterfly: u64}(re, im: [*] f32, cos, sin: [*] const f32)
    {
        for group in Quarter / (4 * Butterfly)
        {
            let base = 4 * Butterfly * group
            for block in Butterfly / 4
            {
                let j       = 4 * block
                let wr      = Simd.load(cos + Butterfly + j)
                let wi      = Simd.load(sin + Butterfly + j)
                let a0r     = Simd.load(re + base + j)
                let a0i     = Simd.load(im + base + j)
                let a1r     = Simd.load(re + base + Butterfly + j)
                let a1i     = Simd.load(im + base + Butterfly + j)
                let b0r     = Simd.load(re + base + 2 * Butterfly + j)
                let b0i     = Simd.load(im + base + 2 * Butterfly + j)
                let b1r     = Simd.load(re + base + 3 * Butterfly + j)
                let b1i     = Simd.load(im + base + 3 * Butterfly + j)
                let aRotR   = a1r * wr - a1i * wi
                let aRotI   = a1r * wi + a1i * wr
                let bRotR   = b1r * wr - b1i * wi
                let bRotI   = b1r * wi + b1i * wr
                let aSumR   = a0r + aRotR
                let aSumI   = a0i + aRotI
                let aDiffR  = a0r - aRotR
                let aDiffI  = a0i - aRotI
                let bSumR   = b0r + bRotR
                let bSumI   = b0i + bRotI
                let bDiffR  = b0r - bRotR
                let bDiffI  = b0i - bRotI
                let sumReal = Simd.load(cos + 2 * Butterfly + j)
                let sumImag = Simd.load(sin + 2 * Butterfly + j)
                let sumRotR = bSumR * sumReal - bSumI * sumImag
                let sumRotI = bSumR * sumImag + bSumI * sumReal
                Simd.store(re + base + j, aSumR + sumRotR)
                Simd.store(im + base + j, aSumI + sumRotI)
                Simd.store(re + base + 2 * Butterfly + j, aSumR - sumRotR)
                Simd.store(im + base + 2 * Butterfly + j, aSumI - sumRotI)
                let diffReal = Simd.load(cos + 3 * Butterfly + j)
                let diffImag = Simd.load(sin + 3 * Butterfly + j)
                let diffRotR = bDiffR * diffReal - bDiffI * diffImag
                let diffRotI = bDiffR * diffImag + bDiffI * diffReal
                Simd.store(re + base + Butterfly + j, aDiffR + diffRotR)
                Simd.store(im + base + Butterfly + j, aDiffI + diffRotI)
                Simd.store(re + base + 3 * Butterfly + j, aDiffR - diffRotR)
                Simd.store(im + base + 3 * Butterfly + j, aDiffI - diffRotI)
            }
        }
    }

    mtd const run!{Quarter: u64, Sparse: bool}(spectrum: [*] const f32, output: [*] f32, window: maybe *const ImdctOverlap = null)
    {
        const Half = 2 * Quarter
        var real: [Quarter] f32
        var imag: [Quarter] f32
        let re  = cast([*] f32, ref real[0])
        let im  = cast([*] f32, ref imag[0])
        let cos = cast([*] const f32, ref .fftReal[0])
        let sin = cast([*] const f32, ref .fftImag[0])

        // The first two FFT stages combine four equal offsets across the
        // input quarters. Rotate each quarter and merge in that same order.
        const EvenBins = cast(Simd.U32x4, [0_u32, 2, 4, 6])
        const OddBins  = cast(Simd.U32x4, [7_u32, 5, 3, 1])
        const Step     = Quarter / 4
        let twReal = cast([*] const f32, ref .twReal[0])
        let twImag = cast([*] const f32, ref .twImag[0])
        #static if Sparse
        {
            #assert(Quarter == 512)

            // With at most 16 coded lines, only the first even bins and the last
            // mirrored odd bins contribute to the pre-rotation.
            for group in 2
            {
                let k        = 4 * group
                let front    = spectrum + 2 * k
                let even     = Simd.permute2(Simd.load(front), Simd.load(front + 4), EvenBins) * 0.5
                let realPart = even * Simd.load(twReal + k)
                let imagPart = -even * Simd.load(twImag + k)
                let index    = .reverse[k]
                .storeQuartets!{Quarter}(re, index, realPart, realPart, realPart, realPart)
                .storeQuartets!{Quarter}(im, index, imagPart, imagPart, imagPart, imagPart)
            }

            for group in Quarter / 16 - 2 until Quarter / 16
            {
                let k        = 4 * group
                let mirror   = k + 3 * Step
                let back     = spectrum + Half - 8 - 2 * mirror
                let odd      = Simd.permute2(Simd.load(back), Simd.load(back + 4), OddBins) * -0.5
                let realPart = odd * Simd.load(twImag + mirror)
                let imagPart = odd * Simd.load(twReal + mirror)
                let index    = .reverse[k]
                .storeQuartets!{Quarter}(re, index, realPart, imagPart, -realPart, -imagPart)
                .storeQuartets!{Quarter}(im, index, imagPart, -realPart, -imagPart, realPart)
            }
        }
        else
        {
            for group in Quarter / 16
            {
                let k           = 4 * group
                let k0          = k + 0 * Step
                let lo0         = spectrum + 2 * k0
                let hi0         = spectrum + Half - 8 - 2 * k0
                let a0          = Simd.permute2(Simd.load(lo0), Simd.load(lo0 + 4), EvenBins) * 0.5
                let b0          = Simd.permute2(Simd.load(hi0), Simd.load(hi0 + 4), OddBins) * -0.5
                let c0          = Simd.load(twReal + k0)
                let s0          = Simd.load(twImag + k0)
                let r0          = a0 * c0 + b0 * s0
                let i0          = -a0 * s0 + b0 * c0
                let k2          = k + 2 * Step
                let lo2         = spectrum + 2 * k2
                let hi2         = spectrum + Half - 8 - 2 * k2
                let a2          = Simd.permute2(Simd.load(lo2), Simd.load(lo2 + 4), EvenBins) * 0.5
                let b2          = Simd.permute2(Simd.load(hi2), Simd.load(hi2 + 4), OddBins) * -0.5
                let c2          = Simd.load(twReal + k2)
                let s2          = Simd.load(twImag + k2)
                let r2          = a2 * c2 + b2 * s2
                let i2          = -a2 * s2 + b2 * c2
                let sumRe       = r0 + r2
                let sumIm       = i0 + i2
                let diffRe      = r0 - r2
                let diffIm      = i0 - i2
                let k1          = k + 1 * Step
                let lo1         = spectrum + 2 * k1
                let hi1         = spectrum + Half - 8 - 2 * k1
                let a1          = Simd.permute2(Simd.load(lo1), Simd.load(lo1 + 4), EvenBins) * 0.5
                let b1          = Simd.permute2(Simd.load(hi1), Simd.load(hi1 + 4), OddBins) * -0.5
                let c1          = Simd.load(twReal + k1)
                let s1          = Simd.load(twImag + k1)
                let r1          = a1 * c1 + b1 * s1
                let i1          = -a1 * s1 + b1 * c1
                let k3          = k + 3 * Step
                let lo3         = spectrum + 2 * k3
                let hi3         = spectrum + Half - 8 - 2 * k3
                let a3          = Simd.permute2(Simd.load(lo3), Simd.load(lo3 + 4), EvenBins) * 0.5
                let b3          = Simd.permute2(Simd.load(hi3), Simd.load(hi3 + 4), OddBins) * -0.5
                let c3          = Simd.load(twReal + k3)
                let s3          = Simd.load(twImag + k3)
                let r3          = a3 * c3 + b3 * s3
                let i3          = -a3 * s3 + b3 * c3
                let otherSumRe  = r1 + r3
                let otherSumIm  = i1 + i3
                let otherDiffRe = r1 - r3
                let otherDiffIm = i1 - i3
                let first       = .reverse[k]
                .storeQuartets!{Quarter}(re, first, sumRe + otherSumRe, diffRe - otherDiffIm, sumRe - otherSumRe, diffRe + otherDiffIm)
                .storeQuartets!{Quarter}(im, first, sumIm + otherSumIm, diffIm + otherDiffRe, sumIm - otherSumIm, diffIm - otherDiffRe)
            }
        }

        var butterfly = 4_u32
        #static if Quarter == 512 and not Sparse
        {
            .runFftPair!{Quarter, 4}(re, im, cos, sin)
            .runFftPair!{Quarter, 16}(re, im, cos, sin)
            .runFftPair!{Quarter, 64}(re, im, cos, sin)
            butterfly = 256
        }

        while butterfly < Quarter
        {
            let length = 2 * butterfly
            var base   = 0_u32
            while base < Quarter
            {
                #static if Sparse
                {
                    // The first two remaining FFT stages can skip empty groups. In each
                    // half-quarter the live quartets occupy its first and last four lanes.
                    let position = base & (Step / 2 - 1)
                    if length <= 16 and position and position != Step / 2 - length
                    {
                        base += length
                        continue
                    }
                }

                var j = 0_u32
                while j < butterfly
                {
                    let a  = base + j
                    let b  = a + butterfly
                    let wr = Simd.load(cos + butterfly + j)
                    let wi = Simd.load(sin + butterfly + j)
                    let ar = Simd.load(re + a)
                    let ai = Simd.load(im + a)
                    let br = Simd.load(re + b)
                    let bi = Simd.load(im + b)
                    let xr = br * wr - bi * wi
                    let xi = br * wi + bi * wr
                    Simd.store(re + b, ar - xr)
                    Simd.store(im + b, ai - xi)
                    Simd.store(re + a, ar + xr)
                    Simd.store(im + a, ai + xi)
                    j += 4
                }

                base += length
            }

            butterfly = length
        }

        let inv   = cast(f32, (1.0 / cast(f64, Quarter)))
        let rotRe = cast([*] const f32, ref .twReal[0])
        let rotIm = cast([*] const f32, ref .twImag[0])
        let span  = Quarter

        // The first half is antisymmetric and the second half is symmetric.
        // Expand each eight-sample group once and reflect it into its partner.
        const FirstTwo = cast(Simd.U32x4, [0_u32, 7, 1, 6])
        const LastTwo  = cast(Simd.U32x4, [2_u32, 5, 3, 4])
        const Reverse  = cast(Simd.U32x4, [3_u32, 2, 1, 0])
        for group in span / 8
        {
            let i              = 4 * group
            let high           = i + span / 2
            let lowMirror      = span / 2 - 4 - i
            let highC          = Simd.load(rotRe + high)
            let highS          = Simd.load(rotIm + high)
            let highRawRe      = Simd.load(re + high) * inv
            let highRawIm      = Simd.load(im + high) * inv
            let highRe         = highRawRe * highC + highRawIm * highS
            let highIm         = highRawIm * highC - highRawRe * highS
            let lowC           = Simd.load(rotRe + lowMirror)
            let lowS           = Simd.load(rotIm + lowMirror)
            let lowRawRe       = Simd.load(re + lowMirror) * inv
            let lowRawIm       = Simd.load(im + lowMirror) * inv
            let reverseLowRe   = lowRawRe * lowC + lowRawIm * lowS
            let reverseLowIm   = lowRawIm * lowC - lowRawRe * lowS
            let headLow        = Simd.permute2(highRe, reverseLowIm, FirstTwo)
            let headHigh       = Simd.permute2(highRe, reverseLowIm, LastTwo)
            let tailLow        = -Simd.permute2(highIm, reverseLowRe, FirstTwo)
            let tailHigh       = -Simd.permute2(highIm, reverseLowRe, LastTwo)
            let index          = 2 * i
            let mirror         = 2 * span - 8 - index
            let mirrorHeadLow  = -Simd.permute(headHigh, Reverse)
            let mirrorHeadHigh = -Simd.permute(headLow, Reverse)
            let mirrorTailLow  = Simd.permute(tailHigh, Reverse)
            let mirrorTailHigh = Simd.permute(tailLow, Reverse)
            #static if Quarter == 512
            {
                let leftWindow  = window!.leftWindow
                let rightWindow = window!.rightWindow
                let overlap     = window!.history

                // Round the window product before adding history, as batch merge does.
                Simd.store(output + index, Math.mulAdd(headLow, Simd.load(leftWindow + index), Simd.load(overlap + index)))
                Simd.store(output + index + 4, Math.mulAdd(headHigh, Simd.load(leftWindow + index + 4), Simd.load(overlap + index + 4)))
                Simd.store(output + mirror, Math.mulAdd(mirrorHeadLow, Simd.load(leftWindow + mirror), Simd.load(overlap + mirror)))
                Simd.store(output + mirror + 4, Math.mulAdd(mirrorHeadHigh, Simd.load(leftWindow + mirror + 4), Simd.load(overlap + mirror + 4)))
                Simd.store(overlap + index, tailLow * Simd.load(rightWindow + index))
                Simd.store(overlap + index + 4, tailHigh * Simd.load(rightWindow + index + 4))
                Simd.store(overlap + mirror, mirrorTailLow * Simd.load(rightWindow + mirror))
                Simd.store(overlap + mirror + 4, mirrorTailHigh * Simd.load(rightWindow + mirror + 4))
            }
            else
            {
                let tail = output + 2 * span
                Simd.store(output + index, headLow)
                Simd.store(output + index + 4, headHigh)
                Simd.store(output + mirror, mirrorHeadLow)
                Simd.store(output + mirror + 4, mirrorHeadHigh)
                Simd.store(tail + index, tailLow)
                Simd.store(tail + index + 4, tailHigh)
                Simd.store(tail + mirror, mirrorTailLow)
                Simd.store(tail + mirror + 4, mirrorTailHigh)
            }
        }
    }
}

private var g_SpectralTrees:          [11] HuffTree
private var g_SpectralPrefixes:       [11, 1 << SpectralPrefixBits] u32
private var g_EscapePrefixes:         [EscapePrefixRows, 1 << EscapeSuffixBits] u32
private var g_EscapePrefixCount:      u32
private var g_SignedPowers:           [2 * SpectralValueBias + 1] f64
private var g_SpectralValues:         [11, 289, 4] s32
internal var g_ScaleTree:             HuffTree
private var g_ImdctLong:              ImdctPlan
private var g_ImdctShort:             ImdctPlan
private var g_LongWindows:            [2, 1024] f32
private var g_TransitionWindows:      [2, 1024] f32
private var g_RightLongWindows:       [2, 1024] f32
private var g_RightTransitionWindows: [2, 1024] f32
private var g_ShortWindows:           [2, 128] f32
private var g_QuantizedPowers:        [1024] f64

// Codebook of the bands that hold noise instead of coded lines.
internal const NoiseBook = 13_s32

private const MaxTnsOrder = 20_s32     // Of the filters of AAC Main; the other object types stop at twelve.

// Limits of the noise scales, past which a stream is damaged.
private const MinNoiseScale = -100_s32
private const MaxNoiseScale = 155_s32

private const BandGainBias = 256
private var g_BandGains: [2 * BandGainBias] f64

private func bandGain(scale: s32)->f64
{
    let index = scale + BandGainBias
    return index >= 0 and index < g_BandGains.count ? g_BandGains[index] : Math.pow(2.0, 0.25 * cast(f64, scale))
}

private func requantize(value: s32, gain: f64)->f64
{
    let magnitude = Math.abs(value)
    let power     = magnitude < g_QuantizedPowers.count ? g_QuantizedPowers[magnitude] :
                    Math.pow(cast(f64, magnitude), 4.0 / 3.0)
    return (value < 0 ? -power : power) * gain
}

// A primary entry contains the entire tuple and consumes the codeword and its sign bits.
private func buildSpectralPrefixes(book: u64, code: u32, bits: u8, values: *const ([4] s32))
{
    let dimension = BookDim[book]
    let signed    = BookSigned[book] != 0
    var signCount = 0_u32
    if not signed
    {
        for item in dimension where (deref values)[item]
        {
            signCount += 1
        }
    }

    let bitCount = cast(u32, bits) + signCount
    if bitCount > SpectralPrefixBits and (book != 10 or bitCount > EscapePrefixBits)
    {
        return
    }

    for signs in 1_u32 << signCount
    {
        var at     = signCount
        var packed = bitCount << SpectralCountShift
        for item in dimension
        {
            var coefficient = (deref values)[item]
            if not signed and coefficient
            {
                at -= 1
                if (signs >> at) & 1
                {
                    coefficient = -coefficient
                }
            }

            packed |= cast(u32, coefficient + SpectralValueBias) << (item * SpectralValueBits)
        }

        let token = (code << signCount) | cast(u32, signs)
        if bitCount <= SpectralPrefixBits
        {
            let remaining = SpectralPrefixBits - bitCount
            let first     = token << remaining
            for suffix in 1_u32 << remaining
            {
                g_SpectralPrefixes[book, first + suffix] = packed
            }
        }
        else
        {
            let extra   = bitCount - SpectralPrefixBits
            let primary = ref g_SpectralPrefixes[book, token >> extra]
            if not deref primary
            {
                Swag.require(g_EscapePrefixCount < EscapePrefixRows)
                deref primary       = SecondaryEscape | g_EscapePrefixCount
                g_EscapePrefixCount += 1
            }

            let row       = deref primary & ~SecondaryEscape
            let remaining = EscapePrefixBits - bitCount
            let first     = (token & ((1_u32 << extra) - 1)) << remaining
            for suffix in 1_u32 << remaining
            {
                g_EscapePrefixes[row, first + suffix] = packed
            }
        }
    }
}

private func initializeTables()
{
    for book in 11
    {
        g_SpectralTrees[book].reset()
        let bits      = specBits(cast(u32, book))
        let codes     = specCodes(cast(u32, book))
        let dimension = cast(s32, BookDim[book])
        let largest   = cast(s32, BookLav[book])
        let signed    = BookSigned[book] != 0
        let bias      = signed ? largest : 0
        let radix     = signed ? 2 * largest + 1 : largest + 1
        for index in cast(u64, BookSize[book]) where bits[index] != 0
        {
            g_SpectralTrees[book].insert(codes[index], bits[index], cast(s32, index))

            var packed = cast(s32, index)
            for component in dimension
            {
                g_SpectralValues[book, index, dimension - 1 - component] = packed % radix - bias
                packed /= radix
            }

            buildSpectralPrefixes(book, codes[index], bits[index], ref g_SpectralValues[book, index])
        }

        g_SpectralTrees[book].buildPrefixes()
    }

    g_ScaleTree.reset()
    for index in 121 where ScfBits[index] != 0
    {
        g_ScaleTree.insert(ScfCodes[index], ScfBits[index], cast(s32, index))
    }

    g_ScaleTree.buildPrefixes()

    for magnitude in g_QuantizedPowers.count
    {
        g_QuantizedPowers[magnitude] = Math.pow(cast(f64, magnitude), 4.0 / 3.0)
    }

    for value in g_SignedPowers.count
    {
        g_SignedPowers[value] = requantize(cast(s32, value) - SpectralValueBias, 1.0)
    }

    for index in g_BandGains.count
    {
        g_BandGains[index] = Math.pow(2.0, 0.25 * cast(f64, (cast(s32, index) - BandGainBias)))
    }

    g_ImdctLong.init(2048)
    g_ImdctShort.init(256)

    initializeWindows(ref g_LongWindows[0, 0], ref g_LongWindows[1, 0], 4.0, 1024)
    initializeWindows(ref g_ShortWindows[0, 0], ref g_ShortWindows[1, 0], 6.0, 128)

    // The long-stop left window is also the long-start right window in reverse.
    for shape in 2
    {
        for index in 128
        {
            g_TransitionWindows[shape, 448 + index] = g_ShortWindows[shape, index]
        }

        for index in 576 until 1024
        {
            g_TransitionWindows[shape, index] = 1
        }

        for index in 1024
        {
            g_RightLongWindows[shape, index]       = g_LongWindows[shape, 1023 - index]
            g_RightTransitionWindows[shape, index] = g_TransitionWindows[shape, 1023 - index]
        }
    }
}

// Computes the rising halves of the two window shapes, sine and Kaiser-Bessel derived.
internal func initializeWindows(sine, window: [*] f32, alpha: f64, half: s32)
{
    for index in cast(u64, half)
    {
        sine[index] = cast(f32, Math.sin(Math.ConstF64.Pi / cast(f64, 2 * half) * (cast(f64, index) + 0.5)))
    }

    var cumulative: [1024] f64
    let scaled = alpha * Math.ConstF64.Pi / cast(f64, half)
    let factor = scaled * scaled
    var sum    = 0_f64
    for index in cast(u64, half)
    {
        let value = cast(f64, index) * cast(f64, (half - cast(s32, index))) * factor
        var b     = 1_f64
        var step  = 50_s32
        while step > 0
        {
            b    = b * value / cast(f64, (step * step)) + 1.0
            step -= 1
        }

        sum += b
        cumulative[index] = sum
    }

    sum += 1.0
    for index in cast(u64, half)
    {
        window[index] = cast(f32, Math.sqrt(cumulative[index] / sum))
    }
}

internal struct Ics
{
    windowSequence:  s32
    windowShape:     s32
    maxSfb:          s32
    numWindows:      s32
    numWindowGroups: s32
    groupLength:     [8] s32
}

// Returns the window of the first half of a frame that is not a sequence of short ones.
private func longLeftWindow(value: *const Ics, previousShape: s32)->[*] const f32
{
    return value.windowSequence == 3 ? cast([*] const f32, ref g_TransitionWindows[previousShape, 0]) :
           cast([*] const f32, ref g_LongWindows[previousShape, 0])
}

// Returns the window of the second half.
private func longRightWindow(value: *const Ics)->[*] const f32
{
    return value.windowSequence == 1 ? cast([*] const f32, ref g_RightTransitionWindows[value.windowShape, 0]) :
           cast([*] const f32, ref g_RightLongWindows[value.windowShape, 0])
}

private struct TnsFilter
{
    order:     s32
    length:    s32
    direction: s32
    lpc:       [MaxTnsOrder + 1] f64
}

// Skips a data stream element, table 4.10: broadcasters use it for ancillary data.
private func skipDataStream(reader: *BitReader)
{
    discard reader.get(4)
    let isAligned = reader.get1() != 0
    var count     = reader.get(8)
    if count == 0xFF
    {
        count += reader.get(8)
    }

    if isAligned
    {
        discard reader.get(cast(s32, reader.left() % 8))
    }

    for count
    {
        discard reader.get(8)
    }
}

// Corrections of the lines of a long block, table 4.7.
private struct PulseData
{
    count:      u32
    lines:      [4] s32
    amplitudes: [4] s32
}

// Memory of the HE-AAC tools that no packet hands to the next one.
private struct ReplicationWork
{
    scratch: SbrScratch
    samples: [MaxChannels, SbrFrameSamples] f32
}

#[Swag.ReflectPublic]
internal struct AacCodec
{
    using base: Codec

    sampleRateIndex: s32
    config:          AudioConfig
    frameSamples:    s32 = FrameSamples
    sources:         [MaxChannels] u8     // The coded channel for each one of the output.
    channels:        s32
    ics:             [CodedChannels] Ics
    books:           [CodedChannels, MaxBands] s32
    scaleFactors:    [CodedChannels, MaxBands] s32
    coefficients:    [CodedChannels, FrameSamples] f32
    tns:             [CodedChannels, 8, 3] TnsFilter
    tnsFilterCount:  [CodedChannels, 8] s32
    pairStart:       [MaxChannels] bool
    usesMs:          [MaxChannels] bool
    msUsed:          [MaxChannels, MaxBands] u8
    overlap:         [MaxChannels, FrameSamples] f32
    previousShape:   [MaxChannels] s32
    pnsState:        u32
    elements:        [MaxChannels] ChannelElement     // Elements of the last access unit, or of the program.
    elementCount:    s32
    couplings:       Array!{Coupling}
    isBatched:       bool     // Access units are decoded out of order.
    outputChannels:  s32
    isProbe:         bool                          // Packets are looked at, each on its own.
    isDownsampled:   bool                          // Band replication keeps the rate of the coded channels.
    sawReplication:  bool                          // The last access unit had an extension payload.
    sawStereo:       bool                          // It had parametric stereo.
    sawHeader:       bool                          // Its extension payloads can be read without the ones before.
    replications:    Array!{SbrElement}            // One for each element, or none for the Low Complexity profile alone.
    work:            Array!{ReplicationWork}       // One when HE-AAC is decoded.
    predictions:     Array!{PredictionData}        // One for each coded channel of AAC Main and AAC LTP.
    mainPredictors:  Array!{MainPredictor}         // One for each coded channel of AAC Main.
    longTerms:       Array!{LongTermPredictor}     // One for each channel of AAC LTP.
    analysis:        Array!{Mdct}                  // One for AAC LTP.
}

internal impl AacCodec
{
    mtd resetState()
    {
        for ref replication in .replications
        {
            replication.restart()
        }

        for ref predictor in .mainPredictors
        {
            deref predictor = {}
        }

        for ref predictor in .longTerms
        {
            deref predictor = {}
        }

        .couplings.clear()
        Memory.set(ref .overlap, 0, #sizeof(.overlap))
        Memory.set(ref .previousShape, 0, #sizeof(.previousShape))
        .pnsState = 0x01234567
    }

    // Takes the configuration of the stream.
    mtd configure(config: *const AudioConfig)
    {
        .config          = deref config
        .sampleRateIndex = cast(s32, config.rateIndex)
        .frameSamples    = cast(s32, config.frameSamples)
        .channels        = cast(s32, config.coreChannels())
        .sources         = config.outputSources()
        .predictions.clear()
        .mainPredictors.clear()
        .longTerms.clear()
        .analysis.clear()
        if config.objectType == .Main
        {
            .predictions.resize(CodedChannels)
            .mainPredictors.resize(CodedChannels)
        }
        else if config.objectType == .LongTermPrediction
        {
            .predictions.resize(CodedChannels)
            .longTerms.resize(cast(u64, .channels))
            .analysis.add(Mdct.create(2 * FrameSamples))
        }
    }

    // Whether access units need more of the ones before than their overlap.
    mtd const isPredicted()->bool => not .predictions.isEmpty()

    mtd const isShortFrame()->bool => .frameSamples != FrameSamples

    mtd const longOffsets()->[..] const u16 => .isShortFrame() ? shortFrameLongOffsets(.sampleRateIndex) : swbLong(.sampleRateIndex)

    mtd const shortOffsets()->[..] const u16 => .isShortFrame() ? shortFrameBlockOffsets(.sampleRateIndex) : swbShort(.sampleRateIndex)

    mtd const longBands()->s32 => .isShortFrame() ? cast(s32, shortFrameLongBands(.sampleRateIndex)) : NumSwbLong[.sampleRateIndex]

    // Reads the windows and the prediction that `channel` states, for `sharing` channels.
    mtd parseIcsInfo(reader: *BitReader, value: *Ics, channel, sharing: s32) fail
    {
        discard reader.get1()
        value.windowSequence = cast(s32, reader.get(2))
        value.windowShape    = cast(s32, reader.get1())
        if value.windowSequence == 2
        {
            value.maxSfb = cast(s32, reader.get(4))
            let grouping = reader.get(7)
            value.numWindows      = 8
            value.numWindowGroups = 1
            value.groupLength[0]  = 1
            for window in 1 until 8
            {
                let shares = (grouping >> cast(u32, (7 - window))) & 1
                if shares
                {
                    value.groupLength[value.numWindowGroups - 1] += 1
                }
                else
                {
                    value.groupLength[value.numWindowGroups] = 1
                    value.numWindowGroups += 1
                }
            }

            if value.maxSfb > NumSwbShort[.sampleRateIndex]
            {
                fail InvalidFormatError{"AAC short window exceeds its scalefactor bands"}
            }
        }
        else
        {
            value.maxSfb          = cast(s32, reader.get(6))
            value.numWindows      = 1
            value.numWindowGroups = 1
            value.groupLength[0]  = 1
            if value.maxSfb > .longBands()
            {
                fail InvalidFormatError{"AAC long window exceeds its scalefactor bands"}
            }

            if reader.get1()
            {
                try .readPrediction(reader, value.maxSfb, channel, sharing)
            }
        }
    }

    // Reads what follows the bit that announces prediction, table 4.6.
    #[Swag.NoInline]
    mtd readPrediction(reader: *BitReader, maxSfb, channel, sharing: s32) fail
    {
        if not .isPredicted()
        {
            fail InvalidFormatError{"AAC Low Complexity access unit uses prediction"}
        }

        if not .mainPredictors.isEmpty()
        {
            let data = try PredictionData.readMain(reader, .sampleRateIndex, maxSfb)
            for index in sharing
            {
                .predictions[channel + index] = data
            }

            return
        }

        for index in sharing where reader.get1()
        {
            .predictions[channel + index] = PredictionData.readLongTerm(reader, maxSfb)
        }
    }

    mtd randomNoise()->f64
    {
        .pnsState = nextNoiseState(.pnsState)
        return cast(f64, (.pnsState >> 8)) * (2.0 / 16777216.0) - 1.0
    }

    // Fills the lines of one band of one window with noise whose energy the scale states.
    mtd synthesizeNoiseBand(channel, scale, first, last: s32)
    {
        var energy = 0_f64
        for index in first until last
        {
            let noise = .randomNoise()
            .coefficients[channel, index] = cast(f32, noise)
            energy += noise * noise
        }

        // The scale is the energy of the whole band, without the offset of the scales of coded lines.
        let gain = energy > 0 ? bandGain(scale) / Math.sqrt(energy) : 0.0
        for index in first until last
        {
            .coefficients[channel, index] = cast(f32, cast(f64, .coefficients[channel, index]) * gain)
        }
    }

    // Repeats the noise of the left channel of a pair at the level of the right one.
    mtd repeatNoiseBand(right, scale, leftScale, first, last: s32)
    {
        let gain = cast(f32, bandGain(scale - leftScale))
        for index in first until last
        {
            .coefficients[right, index] = .coefficients[right - 1, index] * gain
        }
    }

    // Fills the bands that hold noise. `isRight` tells the second channel of a pair, whose left one is filled.
    mtd synthesizeNoise(channel: s32, isRight: bool)
    {
        let value     = ref .ics[channel]
        let isShort   = value.windowSequence == 2
        let offsets   = isShort ? .shortOffsets() : .longOffsets()
        var bandIndex = 0_s32
        var line      = 0_s32
        for group in value.numWindowGroups
        {
            let windows = value.groupLength[group]
            for band in value.maxSfb
            {
                let width = cast(s32, offsets[band + 1] - offsets[band])
                if .books[channel, bandIndex] == NoiseBook
                {
                    // Joint stereo between two bands of noise means that both have the same one.
                    let scale      = .scaleFactors[channel, bandIndex]
                    let isRepeated = isRight and
                                     .usesMs[channel - 1] and
                                     .msUsed[channel - 1, bandIndex] != 0 and
                                     .books[channel - 1, bandIndex] == NoiseBook
                    for window in windows
                    {
                        let first = line + window * width
                        if isRepeated
                        {
                            .repeatNoiseBand(channel, scale, .scaleFactors[channel - 1, bandIndex], first, first + width)
                        }
                        else
                        {
                            .synthesizeNoiseBand(channel, scale, first, first + width)
                        }
                    }
                }

                line      += width * windows
                bandIndex += 1
            }
        }
    }

    mtd deinterleaveShort(channel: s32)
    {
        let value = ref .ics[channel]
        if value.windowSequence != 2
        {
            return
        }

        var natural: [FrameSamples] f32
        let offsets    = .shortOffsets()
        var line       = 0_s32
        var windowBase = 0_s32
        for group in value.numWindowGroups
        {
            for band in value.maxSfb
            {
                for window in value.groupLength[group]
                {
                    let destination = .frameSamples / 8 * (windowBase + window)
                    for index in offsets[band] until offsets[band + 1]
                    {
                        natural[destination + index] = .coefficients[channel, line]
                        line += 1
                    }
                }
            }

            windowBase += value.groupLength[group]
        }

        Memory.copy(ref .coefficients[channel, 0], ref natural, #sizeof(natural))
    }

    // Undoes the filters that shaped the noise of `lines`, the spectrum of a channel, or applies them again with `Shapes`.
    mtd const applyTns!{Shapes: bool}(channel: s32, lines: [*] f32)
    {
        let value    = ref .ics[channel]
        let isShort  = value.windowSequence == 2
        let offsets  = isShort ? .shortOffsets() : .longOffsets()
        let numBands = isShort ? cast(s32, NumSwbShort[.sampleRateIndex]) : .longBands()
        var maximum  = isShort ? cast(s32, TnsMaxBandsShort[.sampleRateIndex]) :
                       cast(s32, TnsMaxBandsLong[.sampleRateIndex])
        maximum = Math.min(maximum, value.maxSfb, numBands)
        let windowCount = isShort ? 8 : 1
        for window in windowCount
        {
            var bottom = numBands
            let base   = isShort ? .frameSamples / 8 * window : 0
            for filterIndex in .tnsFilterCount[channel, window]
            {
                let filter = ref .tns[channel, window, filterIndex]
                let top    = bottom
                bottom = Math.max(top - filter.length, 0)
                if not filter.order
                {
                    continue
                }

                let start = cast(s32, offsets[Math.min(bottom, maximum)])
                let end   = cast(s32, offsets[Math.min(top, maximum)])
                if end <= start
                {
                    continue
                }

                let increment = filter.direction ? -1 : 1
                var line      = filter.direction ? end - 1 : start
                var history: [MaxTnsOrder + 1] f64
                for sample in end - start
                {
                    let input        = cast(f64, lines[base + line])
                    var valueAtLine  = input
                    let historyCount = Math.min(sample, filter.order)
                    for order in 1 until historyCount + 1
                    {
                        let past = filter.lpc[order] * history[order - 1]
                        valueAtLine += Shapes ? past : -past
                    }

                    var order = filter.order - 1
                    while order > 0
                    {
                        history[order] = history[order - 1]
                        order -= 1
                    }

                    history[0]         = Shapes ? input : valueAtLine
                    lines[base + line] = cast(f32, valueAtLine)
                    line               += increment
                }
            }
        }
    }

    mtd imdctChannel(channel: s32, output: [*] f32)
    {
        let value = ref .ics[channel]

        // A coupling channel can add lines after the last one this channel codes.
        let isSparse = .couplings.isEmpty() and
                       channel == 5 and
                       not .pairStart[4] and
                       .longOffsets()[value.maxSfb] <= 16
        .transform(value, .previousShape[channel], ref .coefficients[channel, 0], ref .overlap[channel, 0], output, isSparse)
        .previousShape[channel] = value.windowShape
    }

    // Transforms the lines of one channel, adds the end of its previous frame, and keeps its own end in `overlap`.
    // `isSparse` tells that no line after the sixteenth is coded.
    mtd const transform(value: *const Ics, previousShape: s32, spectrum: [*] const f32, overlap: [*] f32, output: [*] f32, isSparse = false)
    {
        if .isShortFrame()
        {
            transformShortFrame(value, previousShape, spectrum, overlap, output)
            return
        }

        if value.windowSequence != 2
        {
            let window: ImdctOverlap = {longLeftWindow(value, previousShape), longRightWindow(value), overlap}
            if isSparse
            {
                g_ImdctLong.run!{512, true}(spectrum, output, ref window)
            }
            else
            {
                g_ImdctLong.run!{512, false}(spectrum, output, ref window)
            }
        }
        else
        {
            var time: [2048] f32
            let currentShape = value.windowShape
            let buffer       = cast([*] f32, ref time[0])
            let rightWindow  = cast([*] const f32, ref g_ShortWindows[currentShape, 0])
            const Reverse = cast(Simd.U32x4, [3_u32, 2, 1, 0])
            for window in 8
            {
                var transformed: [256] f32
                g_ImdctShort.run!{64, false}(spectrum + 128 * window, ref transformed)
                let leftShape  = window == 0 ? previousShape : currentShape
                let leftWindow = cast([*] const f32, ref g_ShortWindows[leftShape, 0])
                let raw        = cast([*] const f32, ref transformed[0])
                let base       = buffer + 448 + 128 * window
                for group in 32
                {
                    let index = 4 * group
                    let left  = Simd.load(raw + index) * Simd.load(leftWindow + index)
                    let right = Simd.load(raw + 128 + index) * Simd.permute(Simd.load(rightWindow + 124 - index), Reverse)
                    Simd.store(base + index, Simd.load(base + index) + left)

                    // Only the next short window contributes to this segment.
                    Simd.store(base + 128 + index, right)
                }
            }

            for group in FrameSamples / 4
            {
                let index = 4 * group
                Simd.store(output + index, Simd.load(buffer + index) + Simd.load(overlap + index))
                Simd.store(overlap + index, Simd.load(buffer + FrameSamples + index))
            }
        }
    }

    mtd decodeScaleFactors(reader: *BitReader, channel, bandCount, globalGain: s32) fail
    {
        var scale       = globalGain
        var intensity   = 0_s32
        var noiseEnergy = globalGain - 90
        var firstNoise  = true
        for band in bandCount
        {
            let book = .books[channel, band]
            if not book
            {
                .scaleFactors[channel, band] = 0
                continue
            }

            if book == 14 or book == 15
            {
                let index = g_ScaleTree.decode(reader)
                if index < 0
                {
                    fail InvalidFormatError{"AAC intensity scalefactor code is invalid"}
                }

                intensity += index - 60
                .scaleFactors[channel, band] = intensity
            }
            else if book == NoiseBook
            {
                if firstNoise
                {
                    firstNoise  = false
                    noiseEnergy += cast(s32, reader.get(9)) - 256
                }
                else
                {
                    let index = g_ScaleTree.decode(reader)
                    if index < 0
                    {
                        fail InvalidFormatError{"AAC noise scalefactor code is invalid"}
                    }

                    noiseEnergy += index - 60
                }

                .scaleFactors[channel, band] = Math.clamp(noiseEnergy, MinNoiseScale, MaxNoiseScale)
            }
            else
            {
                let index = g_ScaleTree.decode(reader)
                if index < 0
                {
                    fail InvalidFormatError{"AAC scalefactor code is invalid"}
                }

                scale += index - 60
                .scaleFactors[channel, band] = scale
            }
        }
    }

    mtd decodeTns(reader: *BitReader, channel: s32) fail
    {
        Memory.set(ref .tnsFilterCount[channel, 0], 0, #sizeof(.tnsFilterCount[0]))
        let value       = ref .ics[channel]
        let windowCount = value.windowSequence == 2 ? 8 : 1
        let maxOrder    = value.windowSequence == 2 ? 7_s32 : .config.objectType == .Main ? MaxTnsOrder : 12
        for window in windowCount
        {
            let filterCount = cast(s32, reader.get(value.windowSequence == 2 ? 1 : 2))
            let coefficientResolution = filterCount ? cast(s32, reader.get1()) : 0
            for filterIndex in filterCount
            {
                let length = cast(s32, reader.get(value.windowSequence == 2 ? 4 : 6))
                let order  = cast(s32, reader.get(value.windowSequence == 2 ? 3 : 5))
                if order > maxOrder
                {
                    fail InvalidFormatError{"AAC noise shaping filter has too many coefficients"}
                }

                var direction = 0_s32
                var lpc: [MaxTnsOrder + 1] f64
                lpc[0] = 1
                if order
                {
                    direction = cast(s32, reader.get1())
                    let compress   = cast(s32, reader.get1())
                    let resolution = coefficientResolution + 3
                    let bitCount   = resolution - compress
                    let half       = cast(f64, (1 << (resolution - 1)))
                    let positive   = (half - 0.5) / Math.ConstF64.PiBy2
                    let negative   = (half + 0.5) / Math.ConstF64.PiBy2
                    var reflection: [MaxTnsOrder + 1] f64
                    for index in order
                    {
                        var raw  = cast(s32, reader.get(bitCount))
                        let sign = 1 << (bitCount - 1)
                        if raw & sign
                        {
                            raw -= sign << 1
                        }

                        reflection[index] = Math.sin(cast(f64, raw) / (raw >= 0 ? positive : negative))
                    }

                    for step in 1 until order + 1
                    {
                        let coefficient = reflection[step - 1]
                        let saved       = lpc
                        for index in 1 until step
                        {
                            lpc[index] = saved[index] + coefficient * saved[step - index]
                        }

                        lpc[step] = coefficient
                    }
                }

                if filterIndex < 3
                {
                    let filter = ref .tns[channel, window, filterIndex]
                    filter.length    = length
                    filter.order     = order
                    filter.direction = direction
                    filter.lpc       = lpc
                    .tnsFilterCount[channel, window] = filterIndex + 1
                }
            }
        }
    }

    mtd decodeSpectralBand!{Dimension: s32, Escape: bool}(reader: *BitReader, book: s32, dest: [*] f32, count: s32, gain: f64) fail
    {
        let prefixes = cast([*] const u32, ref g_SpectralPrefixes[book, 0])
        var index    = 0_s32
        while index < count
        {
            var packed = 0_u32
            if reader.ensure(SpectralPrefixBits)
            {
                packed = prefixes[reader.peek(SpectralPrefixBits)]
            }

            #static if Escape
            {
                if packed & SecondaryEscape
                {
                    let row = packed & ~SecondaryEscape
                    packed = reader.ensure(EscapePrefixBits) ? g_EscapePrefixes[row, reader.peek(EscapePrefixBits) & EscapeSuffixMask] : 0
                }
            }

            if packed
            {
                reader.consume(cast(s32, packed >> SpectralCountShift))
                for component in Dimension
                {
                    let value       = (packed >> (component * SpectralValueBits)) & SpectralValueMask
                    var samplePower = g_SignedPowers[value]
                    #static if Escape
                    {
                        // The two biased escape values, 0 and 32, have zero low five bits.
                        if not (value & (2 * SpectralValueBias - 1))
                        {
                            let magnitude = try reader.readEscapeMagnitude()
                            samplePower = requantize(value == 0 ? -magnitude : magnitude, 1.0)
                        }
                    }

                    dest[index + component] = cast(f32, samplePower * gain)
                }
            }
            else
            {
                let symbol = g_SpectralTrees[book].decode(reader)
                if symbol < 0 or reader.overrun
                {
                    fail InvalidFormatError{"AAC spectral Huffman code is invalid"}
                }

                var values = g_SpectralValues[book, symbol]
                if not BookSigned[book]
                {
                    for component in Dimension where values[component] != 0
                    {
                        if reader.get1()
                        {
                            values[component] = -values[component]
                        }
                    }
                }

                #static if Escape
                {
                    for component in Dimension where Math.abs(values[component]) == SpectralValueBias
                    {
                        let magnitude = try reader.readEscapeMagnitude()
                        values[component] = values[component] < 0 ? -magnitude : magnitude
                    }
                }

                for component in Dimension
                {
                    dest[index + component] = cast(f32, requantize(values[component], gain))
                }
            }

            index += Dimension
        }
    }

    mtd decodeSpectral(reader: *BitReader, channel: s32) fail
    {
        Memory.set(ref .coefficients[channel, 0], 0, #sizeof(.coefficients[0]))
        let value   = ref .ics[channel]
        let offsets = value.windowSequence == 2 ? .shortOffsets() : .longOffsets()
        var line    = 0_s32
        var band    = 0_s32
        for group in value.numWindowGroups
        {
            let windows = value.groupLength[group]
            for scaleBand in value.maxSfb
            {
                let book  = .books[channel, band]
                let width = cast(s32, offsets[scaleBand + 1] - offsets[scaleBand]) * windows
                if book and book < 12
                {
                    let gain = bandGain(.scaleFactors[channel, band] - 100)
                    let dest = cast([*] f32, ref .coefficients[channel, line])

                    // AAC's band boundaries are multiples of four for both window sizes.
                    if book <= 4
                    {
                        try .decodeSpectralBand!{4, false}(reader, book - 1, dest, width, gain)
                    }
                    else if book == 11
                    {
                        try .decodeSpectralBand!{2, true}(reader, book - 1, dest, width, gain)
                    }
                    else
                    {
                        try .decodeSpectralBand!{2, false}(reader, book - 1, dest, width, gain)
                    }
                }

                line += width
                band += 1
            }
        }
    }

    mtd decodeChannel(reader: *BitReader, channel: s32, commonWindow: bool) fail
    {
        let globalGain = cast(s32, reader.get(8))
        let value      = ref .ics[channel]
        if not commonWindow
        {
            try .parseIcsInfo(reader, value, channel, 1)
        }

        let bandCount = value.windowSequence == 2 ? value.numWindowGroups * value.maxSfb : value.maxSfb
        if bandCount > MaxBands
        {
            fail InvalidFormatError{"AAC scalefactor-band count is too large"}
        }

        let sectionBits   = value.windowSequence == 2 ? 3 : 5
        let sectionEscape = value.windowSequence == 2 ? 7 : 31
        var flatBand      = 0_s32
        for value.numWindowGroups
        {
            var filled = 0_s32
            while filled < value.maxSfb
            {
                let book = cast(s32, reader.get(4))
                if book == 12
                {
                    fail InvalidFormatError{"AAC section uses the reserved codebook"}
                }

                var length = 0_s32
                var increment: s32
                while true
                {
                    increment = cast(s32, reader.get(sectionBits))
                    length    += increment
                    if reader.overrun
                    {
                        fail InvalidFormatError{"AAC section data is truncated"}
                    }

                    if increment != sectionEscape
                    {
                        break
                    }
                }

                if not length or filled + length > value.maxSfb
                {
                    fail InvalidFormatError{"AAC section exceeds its window group"}
                }

                for index in length
                {
                    .books[channel, flatBand + index] = book
                }

                flatBand += length
                filled   += length
            }
        }

        try .decodeScaleFactors(reader, channel, bandCount, globalGain)
        var pulses: PulseData
        if reader.get1()
        {
            pulses = try .readPulses(reader, value)
        }

        if reader.get1()
        {
            try .decodeTns(reader, channel)
        }
        else
        {
            Memory.set(ref .tnsFilterCount[channel, 0], 0, #sizeof(.tnsFilterCount[0]))
        }

        if reader.get1()
        {
            fail InvalidFormatError{"AAC access unit uses gain control without its profile"}
        }

        try .decodeSpectral(reader, channel)
        .addPulses(channel, ref pulses)
    }

    mtd readPulses(reader: *BitReader, value: *const Ics)->PulseData fail
    {
        if value.windowSequence == 2
        {
            fail InvalidFormatError{"AAC short windows cannot have pulse data"}
        }

        var result: #returntype
        result.count = reader.get(2) + 1
        let band = cast(s32, reader.get(6))
        if band > .longBands()
        {
            fail InvalidFormatError{"AAC pulse data starts after the last band"}
        }

        var line = cast(s32, .longOffsets()[band])
        for index in result.count
        {
            line += cast(s32, reader.get(5))
            if line >= .frameSamples
            {
                fail InvalidFormatError{"AAC pulse data is outside its spectrum"}
            }

            result.lines[index]      = line
            result.amplitudes[index] = cast(s32, reader.get(4))
        }

        return result
    }

    // Moves the values of the lines that pulses name away from zero. A line that no band codes has no scale.
    mtd addPulses(channel: s32, pulses: *const PulseData)
    {
        let offsets = .longOffsets()
        for index in pulses.count
        {
            let line = pulses.lines[index]
            var band = 0_s32
            while offsets[band + 1] <= line
            {
                band += 1
            }

            let book = band < .ics[channel].maxSfb ? .books[channel, band] : 0
            if not book or book > 11
            {
                continue
            }

            // The lines are already scaled, so go back to the value the stream has.
            let gain   = bandGain(.scaleFactors[channel, band] - 100)
            let scaled = cast(f64, .coefficients[channel, line]) / gain
            let value  = cast(s32, Math.round(Math.pow(Math.abs(scaled), 0.75)))
            let moved  = value + pulses.amplitudes[index]
            .coefficients[channel, line] = cast(f32, requantize(scaled > 0 ? moved : -moved, gain))
        }
    }

    // Restores the channels that a pair codes together, those of `Intensity`, of `Sums`, or both.
    mtd applyStereoPair!{Sums: bool, Intensity: bool}(left: s32)
    {
        let right      = left + 1
        let value      = ref .ics[left]
        let offsets    = value.windowSequence == 2 ? .shortOffsets() : .longOffsets()
        let leftBands  = value.windowSequence == 2 ? value.numWindowGroups * value.maxSfb : value.maxSfb
        let rightIcs   = ref .ics[right]
        let rightBands = rightIcs.windowSequence == 2 ? rightIcs.numWindowGroups * rightIcs.maxSfb : rightIcs.maxSfb

        // Independently coded channels can signal different numbers of bands.
        let bandCount = Math.min(leftBands, rightBands)
        var line: s32
        for band in bandCount
        {
            var width: s32
            if value.windowSequence == 2
            {
                let group     = band / value.maxSfb
                let scaleBand = band % value.maxSfb
                width = cast(s32, (offsets[scaleBand + 1] - offsets[scaleBand])) * value.groupLength[group]
            }
            else
            {
                width = cast(s32, (offsets[band + 1] - offsets[band]))
            }

            let rightBook = .books[right, band]
            let intensity = rightBook == 14 or rightBook == 15
            let hasNoise  = .books[left, band] == NoiseBook or rightBook == NoiseBook
            if Sums and .usesMs[left] and .msUsed[left, band] and not intensity and not hasNoise
            {
                // AAC scalefactor band widths are multiples of four.
                let middleBand = cast([*] f32, ref .coefficients[left, line])
                let sideBand   = cast([*] f32, ref .coefficients[right, line])
                for group in cast(u64, width) / 4
                {
                    let index  = 4 * group
                    let middle = Simd.load(middleBand + index)
                    let side   = Simd.load(sideBand + index)
                    Simd.store(middleBand + index, middle + side)
                    Simd.store(sideBand + index, middle - side)
                }
            }

            if Intensity and intensity
            {
                var sign = rightBook == 15 ? 1_f64 : -1_f64
                if .usesMs[left] and .msUsed[left, band]
                {
                    sign = -sign
                }

                let scale = sign * bandGain(-.scaleFactors[right, band])
                for index in line until line + width
                {
                    .coefficients[right, index] = cast(f32, scale * cast(f64, .coefficients[left, index]))
                }
            }

            line += width
        }
    }

    mtd sourceChannel(destinationChannel: s32)->s32
    {
        if .channels <= 2
        {
            return destinationChannel
        }

        return .sources[destinationChannel]
    }

    mtd synthesizeChannel(channel: s32, output: [*] f32)
    {
        .deinterleaveShort(channel)
        if .couplings.isEmpty()
        {
            .applyTns!{false}(channel, ref .coefficients[channel, 0])
            .imdctChannel(channel, output)
            .rememberSamples(channel, output)
            return
        }

        .addCouplings(channel, .BeforeShaping, ref .coefficients[channel, 0])
        .applyTns!{false}(channel, ref .coefficients[channel, 0])
        .addCouplings(channel, .AfterShaping, ref .coefficients[channel, 0])
        .imdctChannel(channel, output)
        .rememberSamples(channel, output)
        .addCouplings(channel, .Samples, output)
    }

    mtd const addCouplings(channel: s32, stage: CouplingStage, target: [*] f32)
    {
        for element in .elements[until .elementCount] where channel >= element.first and channel < element.first + element.count
        {
            for ref coupling in .couplings where coupling.isUsed and coupling.stage == stage
            {
                let isShort = coupling.ics.windowSequence == 2
                coupling.add(element, channel != element.first, isShort ? .shortOffsets() : .longOffsets(), .frameSamples / 8, target)
            }
        }
    }

    mtd prepareSpectrum()
    {
        // Advance the noise generator only after the complete access unit has been validated.
        for channel in .channels
        {
            .synthesizeNoise(channel, channel > 0 and .pairStart[channel - 1])
        }

        if .isPredicted()
        {
            .predictPairs()
        }
        else
        {
            for channel in .channels where .pairStart[channel]
            {
                .applyStereoPair!{true, true}(channel)
            }
        }

        for ref coupling in .couplings where coupling.isUsed and coupling.stage == .Samples
        {
            .transform(ref coupling.ics, coupling.previousShape, ref coupling.lines[0], ref coupling.overlap[0], ref coupling.samples[0])
            coupling.previousShape = coupling.ics.windowShape
        }
    }

    // Restores the pairs and adds the prediction, which works on the channels without their sum and difference.
    //
    // The right channel takes its intensity bands from the left one with the prediction of AAC Main, but
    // without that of AAC LTP.
    #[Swag.NoInline]
    mtd predictPairs()
    {
        for channel in .channels where .pairStart[channel]
        {
            if .mainPredictors.isEmpty()
            {
                .applyStereoPair!{true, true}(channel)
            }
            else
            {
                .applyStereoPair!{true, false}(channel)
            }
        }

        for channel in .channels
        {
            .predict(channel)
        }

        for channel in .channels where .pairStart[channel] and not .mainPredictors.isEmpty()
        {
            .applyStereoPair!{false, true}(channel)
        }
    }

    // Adds the prediction to the lines of a channel, before their noise is shaped.
    mtd predict(channel: s32)
    {
        let data = ref .predictions[channel]
        if not .mainPredictors.isEmpty()
        {
            .mainPredictors[channel].process(data, ref .ics[channel], .sampleRateIndex, ref .books[channel, 0], ref .coefficients[channel, 0])
            return
        }

        if not data.isPresent
        {
            return
        }

        // The encoder predicts the spectrum with the windows and the filters that this frame has.
        let value = ref .ics[channel]
        let left  = longLeftWindow(value, .previousShape[channel])
        let right = longRightWindow(value)
        var time:     [2 * FrameSamples] f32
        var spectrum: [FrameSamples] f32
        .longTerms[channel].estimate(data, ref .overlap[channel, 0], ref time[0])
        for index in FrameSamples
        {
            time[index] *= left[index]
            time[FrameSamples + index] *= right[index]
        }

        .analysis[0].forward(ref time[0], ref spectrum[0])
        for index in FrameSamples
        {
            spectrum[index] *= 2
        }

        .applyTns!{true}(channel, ref spectrum[0])
        let offsets = .longOffsets()
        for band in Math.min(value.maxSfb, cast(s32, data.isUsed.count)) where data.isUsed[band]
        {
            for line in offsets[band] until offsets[band + 1]
            {
                .coefficients[channel, line] += spectrum[line]
            }
        }
    }

    mtd rememberSamples(channel: s32, samples: [*] const f32)
    {
        if not .longTerms.isEmpty()
        {
            .longTerms[channel].add(samples)
        }
    }

    #[Swag.NoInline]
    mtd reconstructMono(destination: [*] s16)
    {
        var pcm: [FrameSamples] f32
        .synthesizeChannel(0, ref pcm)
        let source = cast([*] const f32, ref pcm[0])
        for group in FrameSamples / 8
        {
            let index = 8 * group
            let low   = roundNonStereoPcm32(Simd.load(source + index))
            let high  = roundNonStereoPcm32(Simd.load(source + index + 4))
            Simd.store(destination + index, Simd.packSigned(low, high))
        }
    }

    #[Swag.NoInline]
    mtd reconstructSurround(destination: [*] s16)
    {
        for channel in 6
        {
            let input = .sourceChannel(cast(s32, channel))

            // The transform reads the full spectrum before storing any time samples.
            .synthesizeChannel(input, ref .coefficients[input, 0])
        }

        let left          = cast([*] const f32, ref .coefficients[.sourceChannel(0), 0])
        let right         = cast([*] const f32, ref .coefficients[.sourceChannel(1), 0])
        let center        = cast([*] const f32, ref .coefficients[.sourceChannel(2), 0])
        let lfe           = cast([*] const f32, ref .coefficients[.sourceChannel(3), 0])
        let surroundLeft  = cast([*] const f32, ref .coefficients[.sourceChannel(4), 0])
        let surroundRight = cast([*] const f32, ref .coefficients[.sourceChannel(5), 0])
        for group in FrameSamples / 4
        {
            let index  = 4 * group
            let first  = packSurroundPair(Simd.load(left + index), Simd.load(right + index))
            let second = packSurroundPair(Simd.load(center + index), Simd.load(lfe + index))
            let third  = packSurroundPair(Simd.load(surroundLeft + index), Simd.load(surroundRight + index))
            storeSurroundPcm16(destination + 6 * index, first, second, third)
        }
    }

    mtd reconstruct(destination: [*] s16)
    {
        .prepareSpectrum()
        if .isShortFrame()
        {
            .reconstructAny(destination)
            return
        }

        if .channels == 2
        {
            var left, right: [FrameSamples] f32
            .synthesizeChannel(0, ref left)
            .synthesizeChannel(1, ref right)
            let leftPcm  = cast([*] const f32, ref left[0])
            let rightPcm = cast([*] const f32, ref right[0])
            for group in FrameSamples / 4
            {
                let index = 4 * group
                let l     = Simd.load(leftPcm + index)
                let r     = Simd.load(rightPcm + index)
                Simd.store(destination + 2 * index, packStereoPcm16(l, r))
            }

            return
        }

        if .channels == 1
        {
            .reconstructMono(destination)
            return
        }

        if .channels == 6
        {
            .reconstructSurround(destination)
            return
        }

        .reconstructAny(destination)
    }

    mtd reconstructAny(destination: [*] s16)
    {
        for channel in .channels
        {
            var pcm: [FrameSamples] f32
            .synthesizeChannel(.sourceChannel(channel), ref pcm)
            let output = destination + channel
            for frame in .frameSamples
            {
                output[frame * .channels] = roundPcm16(pcm[frame])
            }
        }
    }

    mtd parseRaw(packet: [..] const u8) fail
        where ends .couplings
    {
        var reader = BitReader.create(packet.buffer, packet.count)
        .pnsState       = noiseSeed(packet)
        .elementCount   = 0
        .sawReplication = false
        .sawStereo      = false
        .sawHeader      = false
        for ref replication in .replications
        {
            replication.beginFrame()
        }

        // A program names its elements, which can come in any order. Without one, the order tells what they are.
        let hasProgram = .config.program.elementCount != 0
        if hasProgram
        {
            .elements     = .config.program.elements
            .elementCount = cast(s32, .config.program.elementCount)
        }

        for ref coupling in .couplings
        {
            coupling.isUsed = false
        }

        for ref prediction in .predictions
        {
            prediction.isPresent = false
        }

        var readElements    = 0_u32     // One bit for each element.
        var decodedChannels = 0_s32
        var lastElement     = 0_s32
        var replicates      = false     // The last element can have an extension payload.
        Memory.set(ref .pairStart, 0, #sizeof(.pairStart))
        Memory.set(ref .usesMs, 0, #sizeof(.usesMs))
        Memory.set(ref .msUsed, 0, #sizeof(.msUsed))

        for
        {
            if reader.overrun or reader.left() < 3
            {
                fail InvalidFormatError{"AAC access unit has no end element"}
            }

            let element = reader.get(3)
            if element == EndElement
            {
                break
            }

            if element == SingleElement or element == PairElement or element == BassElement
            {
                let isPair       = element == PairElement
                let elementCount = isPair ? 2 : 1
                let tag          = reader.get(4)
                var pair         = decodedChannels
                if hasProgram
                {
                    lastElement = .findElement(element, tag)
                    if lastElement == .elementCount or (readElements >> cast(u32, lastElement)) & 1
                    {
                        fail InvalidFormatError{"AAC access unit has an element that its program does not have"}
                    }

                    readElements |= 1_u32 << cast(u32, lastElement)
                    pair         = .elements[lastElement].first
                }
                else if decodedChannels + elementCount > .channels or decodedChannels + elementCount > MaxChannels
                {
                    fail UnsupportedFormatError{"AAC access unit carries more channels than its configuration"}
                }

                else
                {
                    lastElement   = .elementCount
                    .elements[lastElement] = {pair, elementCount, element, tag}
                    .elementCount += 1
                }

                let commonWindow = isPair and reader.get1() != 0
                if commonWindow
                {
                    var shared: Ics
                    try .parseIcsInfo(ref reader, ref shared, pair, 2)
                    let msMaskPresent = cast(s32, reader.get(2))
                    if msMaskPresent == 3
                    {
                        fail InvalidFormatError{"AAC M/S mask mode is reserved"}
                    }

                    .ics[pair]     = shared
                    .ics[pair + 1] = shared
                    let bandCount = shared.windowSequence == 2 ? shared.numWindowGroups * shared.maxSfb : shared.maxSfb
                    if msMaskPresent == 1
                    {
                        for band in bandCount
                        {
                            .msUsed[pair, band] = cast(u8, reader.get1())
                        }
                    }
                    else if msMaskPresent == 2
                    {
                        for band in bandCount
                        {
                            .msUsed[pair, band] = 1
                        }
                    }

                    .usesMs[pair] = msMaskPresent != 0
                }

                for channelOffset in elementCount
                {
                    try .decodeChannel(ref reader, pair + channelOffset, commonWindow)
                }

                if isPair
                {
                    .pairStart[pair] = true
                }

                decodedChannels += elementCount
                replicates      = element != BassElement
            }
            else if element == CouplingElement
            {
                try .readCoupling(ref reader)
                replicates = false
            }
            else if element == DataElement
            {
                skipDataStream(ref reader)
            }
            else if element == FillElement
            {
                .readFill(ref reader, replicates, lastElement)
            }
            else
            {
                // A stream repeats its program, and one that has a channel configuration follows that.
                let program = try Program.read(ref reader, 8 * packet.count)
                if hasProgram and not .config.program.matches(ref program)
                {
                    fail InvalidFormatError{"AAC stream changes its program configuration"}
                }
            }
        }

        if reader.overrun
        {
            fail InvalidFormatError{"AAC access unit is truncated"}
        }

        if decodedChannels != .channels
        {
            fail InvalidFormatError{"AAC access unit channel layout differs from its configuration"}
        }
    }

    // Returns the index of the element of the program that has a name, or the number of them.
    mtd const findElement(kind, tag: u32)->s32
    {
        for item, index in .elements[until .elementCount] where item.kind == kind and item.tag == tag
        {
            return cast(s32, index)
        }

        return .elementCount
    }

    // Reads a coupling channel, table 4.8, up to the lines or samples that are added to the other ones.
    mtd readCoupling(reader: *BitReader) fail
        where ends .couplings
    {
        if .isBatched
        {
            fail UnsupportedFormatError{"AAC coupling channels need the access units in their order"}
        }

        let tag  = reader.get(4)
        var slot = 0_u64
        while slot < .couplings.count and .couplings[slot].tag != tag
        {
            slot += 1
        }

        if slot == .couplings.count
        {
            .couplings.add({tag: tag})
        }

        let coupling = ref .couplings[slot]
        if coupling.isUsed
        {
            fail InvalidFormatError{"AAC access unit repeats a coupling channel"}
        }

        coupling.readTargets(reader)
        if coupling.stage == .Samples and .replications.count and not .isProbe
        {
            fail UnsupportedFormatError{"independent coupling channels of HE-AAC are not supported"}
        }

        try .decodeChannel(reader, CouplingChannel, false)
        let value = ref .ics[CouplingChannel]
        try coupling.readGains(reader, ref .books[CouplingChannel, 0], value.numWindowGroups * value.maxSfb)
        .synthesizeNoise(CouplingChannel, false)
        if not .mainPredictors.isEmpty()
        {
            .predict(CouplingChannel)
        }
        else if .isPredicted() and .predictions[CouplingChannel].isPresent
        {
            fail UnsupportedFormatError{"long-term prediction of AAC coupling channels is not supported"}
        }

        .deinterleaveShort(CouplingChannel)
        .applyTns!{false}(CouplingChannel, ref .coefficients[CouplingChannel, 0])
        coupling.ics    = deref value
        coupling.lines  = .coefficients[CouplingChannel]
        coupling.isUsed = true
    }

    // Skips a fill element, table 4.11, after reading the band replication it can carry for the
    // element before it.
    mtd readFill(reader: *BitReader, replicates: bool, index: s32)
    {
        const ReplicationData        = 13_u32
        const CheckedReplicationData = 14_u32

        var count = reader.get(4)
        if count == 15
        {
            count = 14 + reader.get(8)
        }

        if count and replicates and .replications.count and reader.left() >= 8 * count
        {
            var payload = deref reader
            let kind    = payload.get(4)
            if kind == ReplicationData or kind == CheckedReplicationData
            {
                let replication = ref .replications[index]
                let hadHeader   = replication.hasHeader
                replication.hasHeader = hadHeader and not .isProbe
                replication.read(ref payload, 8 * count - 4, kind == CheckedReplicationData, .elements[index].count == 2)
                .sawReplication = true
                .sawHeader      = .sawHeader or replication.frame.isPresent
                .sawStereo      = .sawStereo or replication.stereo.hasConfig
            }
        }

        for count
        {
            discard reader.get(8)
        }
    }

    // Decodes one access unit into `destination`, in the output format of this codec.
    mtd decodeRaw(packet: [..] const u8, destination: [*] void) fail
        where ends .couplings
    {
        try .parseRaw(packet)
        if .base.writesFloat32()
        {
            .reconstructFloat32(cast([*] f32, destination))
        }
        else if .replications.isEmpty()
        {
            .reconstruct(cast([*] s16, destination))
        }
        else
        {
            .reconstructReplicated(cast([*] s16, destination))
        }
    }

    // Reconstructs the parsed access unit without cutting its samples to 16 bits.
    #[Swag.NoInline]
    mtd reconstructFloat32(destination: [*] f32)
    {
        if .replications.isEmpty()
        {
            .prepareSpectrum()
        }
        else
        {
            .replicate()
        }

        let frames = .packetFrames()
        let stride = cast(u64, .outputChannels)
        for channel in .outputChannels
        {
            let input   = .sourceChannel(channel)
            var samples = cast([*] const f32, ref .coefficients[input, 0])
            if .replications.isEmpty()
            {
                // The transform reads the full spectrum before storing any time samples.
                .synthesizeChannel(input, ref .coefficients[input, 0])
            }
            else
            {
                samples = ref .work[0].samples[input, 0]
            }

            for frame in frames
            {
                destination[frame * stride + cast(u64, channel)] = samples[frame] * Float32Step
            }
        }
    }

    // Prepares this codec to look at packets rather than decode them.
    mtd configureProbe(config: AudioConfig)
        where ends .replications
    {
        .configure(ref config)
        .isProbe = true
        .enableReplication()
    }

    mtd enableReplication()
        where ends .replications
    {
        .replications.resize(cast(u64, .channels))
        for ref replication in .replications
        {
            replication.initialize(SampleRates[.sampleRateIndex], .frameSamples)
        }
    }

    // Reads a packet for the tools it uses, and returns whether it can start their decoding.
    mtd inspect(source: *ByteSource, packet: SoundPacket, isLatm: bool)->bool fail
        where ends .couplings
    {
        const MaxPacketSize = 64 * 1024
        if packet.byteSize > MaxPacketSize
        {
            return false
        }

        var bytes: Array!{u8}
        bytes.resize(packet.byteSize)
        try source.seek(packet.sourceOffset)
        try source.readExact(bytes.toSlice())
        if isLatm
        {
            let unit = try readLatmAccessUnit(bytes.toSlice(), ref .config)
            try .parseRaw(unit.toSlice())
        }
        else
        {
            try .parseRaw(bytes.toSlice())
        }

        return .sawHeader
    }

    // Decodes the coded channels into `.work`, with the bands and channels that HE-AAC adds to them.
    #[Swag.NoInline]
    mtd replicate()
    {
        .prepareSpectrum()
        let work = ref .work[0]
        for index in .elementCount
        {
            let element = .elements[index]
            let last    = element.first + element.count - 1
            for channel in element.first until last + 1
            {
                // The transform reads the full spectrum before storing any time samples.
                .synthesizeChannel(channel, ref .coefficients[channel, 0])
            }

            let outputCount = .outputChannels > .channels ? 2_s32 : element.count
            let inputs:  [2] [*] const f32 = [ref .coefficients[element.first, 0], ref .coefficients[last, 0]]
            let outputs: [2] [*] f32       = [ref work.samples[element.first, 0], ref work.samples[element.first + outputCount - 1, 0]]
            .replications[index].process(inputs[until element.count], outputs[until outputCount], ref work.scratch, .isDownsampled)
        }
    }

    #[Swag.NoInline]
    mtd reconstructReplicated(destination: [*] s16)
    {
        .replicate()
        let work   = ref .work[0]
        let frames = .packetFrames()
        if .outputChannels == 2
        {
            for group in frames / 4
            {
                let at = 4 * group
                Simd.store(destination + 2 * at, packStereoPcm16(Simd.load(ref work.samples[0, at]), Simd.load(ref work.samples[1, at])))
            }

            return
        }

        for channel in .outputChannels
        {
            let samples = cast([*] const f32, ref work.samples[.sourceChannel(channel), 0])
            let output  = destination + channel
            for frame in frames
            {
                output[frame * cast(u64, .outputChannels)] = roundPcm16(samples[frame])
            }
        }
    }

    // Returns the sample frames one packet decodes to.
    mtd const packetFrames()->u64 => not .replications.isEmpty() and not .isDownsampled ? cast(u64, 2 * .frameSamples) : cast(u64, .frameSamples)
}

#[Swag.Inline]
private func packStereoPcm16(left, right: Simd.F32x4)->Simd.S16x8
{
    let half = Simd.splat(0.5_f32)
    let li   = cast #bit (Simd.U32x4, Simd.truncateToS32(left + Math.copysign(half, left)))
    let ri   = cast #bit (Simd.U32x4, Simd.truncateToS32(right + Math.copysign(half, right)))
    let low  = cast #bit (Simd.S32x4, Simd.interleaveLow(li, ri))
    let high = cast #bit (Simd.S32x4, Simd.interleaveHigh(li, ri))
    return Simd.packSigned(low, high)
}

private const PcmSafety        = #run Swag.compiler().getBuildCfg()!.safetyGuards
private const GuardPcmOverflow = (PcmSafety & Swag.SafetyWhat.Overflow) != Swag.SafetyWhat.None

#[Swag.Inline]
private func roundNonStereoPcm32(samples: Simd.F32x4)->Simd.S32x4
{
    let roundedLanes = Simd.truncateToS32(samples + Math.copysign(Simd.splat(0.5_f32), samples))
    #static if GuardPcmOverflow
    {
        // The scalar nonstereo path checks the float-to-integer conversion.
        // Reuse that check only when SIMD reports a possibly out-of-range lane.
        if Simd.anyTrue(cast #bit(Simd.U32x4, roundedLanes) == Simd.splat(0x80000000_u32))
        {
            for lane in 4
            {
                discard roundPcm16(samples[lane])
            }
        }
    }

    return roundedLanes
}

#[Swag.Inline]
private func packSurroundPair(left, right: Simd.F32x4)->Simd.S16x8
{
    let li   = cast #bit (Simd.U32x4, roundNonStereoPcm32(left))
    let ri   = cast #bit (Simd.U32x4, roundNonStereoPcm32(right))
    let low  = cast #bit (Simd.S32x4, Simd.interleaveLow(li, ri))
    let high = cast #bit (Simd.S32x4, Simd.interleaveHigh(li, ri))
    return Simd.packSigned(low, high)
}

#[Swag.Inline]
private func storeSurroundPcm16(output: [*] s16, first, second, third: Simd.S16x8)
{
    // Each 32-bit lane is a channel pair for one frame.
    let a = cast #bit(Simd.U32x4, first)
    let b = cast #bit(Simd.U32x4, second)
    let c = cast #bit(Simd.U32x4, third)
    const StartAB  = cast(Simd.U32x4, [0_u32, 4, 0, 1])
    const StartC   = cast(Simd.U32x4, [0_u32, 1, 4, 3])
    const MiddleBC = cast(Simd.U32x4, [1_u32, 5, 2, 2])
    const MiddleA  = cast(Simd.U32x4, [0_u32, 1, 6, 3])
    const EndCA    = cast(Simd.U32x4, [2_u32, 7, 0, 3])
    const EndB     = cast(Simd.U32x4, [0_u32, 1, 7, 3])
    let start  = Simd.permute2(Simd.permute2(a, b, StartAB), c, StartC)
    let middle = Simd.permute2(Simd.permute2(b, c, MiddleBC), a, MiddleA)
    let end    = Simd.permute2(Simd.permute2(c, a, EndCA), b, EndB)
    Simd.store(output, cast #bit(Simd.S16x8, start))
    Simd.store(output + 8, cast #bit(Simd.S16x8, middle))
    Simd.store(output + 16, cast #bit(Simd.S16x8, end))
}

#[Swag.Inline]
private func roundPcm16(sample: f32)->s16
{
    let rounded = Math.trunc(sample + Math.copysign(0.5, sample))
    return cast(s16, Math.clamp(cast(s32, rounded), -32768, 32767))
}

#[Swag.Inline]
private func nextNoiseState(state: u32)->u32
{
    var value = state
    value ^= value << 13
    value ^= value >> 17
    value ^= value << 5
    return value
}

// Returns the state that the noise of a packet starts from.
//
// It depends on the packet alone, so that a packet sounds the same after a seek, and beside others that are decoded
// at the same time.
private func noiseSeed(packet: [..] const u8)->u32
{
    const HashedBytes = 64_u64
    var result = 0x811C_9DC5_u32 ^ cast(u32, packet.count & 0xFFFF)
    for byte in packet[until Math.min(packet.count, HashedBytes)]
    {
        result = (result ^ byte) * #wrap 0x0100_0193_u32
    }

    // The generator never leaves zero.
    return result ? result : 1
}

private func parseChunk(states: [*] AacCodec, packets: [..] const ([..] const u8), first, end: u64) fail
{
    for index in first until end
    {
        try states[index].parseRaw(packets[index])
    }
}

private func synthesizeChunk(states: [*] AacCodec, heads: [*] f32, initialShape: *const ([MaxChannels] s32), first, end, stride: u64)
{
    for index in first until end
    {
        let worker = states + index
        for channel in worker.channels
        {
            worker.previousShape[channel] = index ? states[index - 1].ics[channel].windowShape : (deref initialShape)[channel]
            Memory.clear(ref worker.overlap[channel, 0], FrameSamples * #sizeof(f32))
        }

        worker.prepareSpectrum()
        let head = heads + index * stride
        for channel in worker.channels
        {
            worker.synthesizeChannel(channel, head + channel * FrameSamples)
        }
    }
}

#[Swag.NoInline]
private func mergeMonoPcm16(head, tail: [*] const f32, packetOutput: [*] s16)
{
    for group in FrameSamples / 8
    {
        let index = 8 * group
        let low   = roundNonStereoPcm32(Simd.load(head + index) + Simd.load(tail + index))
        let high  = roundNonStereoPcm32(Simd.load(head + index + 4) + Simd.load(tail + index + 4))
        Simd.store(packetOutput + index, Simd.packSigned(low, high))
    }
}

#[Swag.NoInline]
private func mergeSurroundPcm16(worker: [*] AacCodec, head: [*] const f32, prev: *const ([MaxChannels, FrameSamples] f32), packetOutput: [*] s16)
{
    let channel0 = worker.sourceChannel(0)
    let channel1 = worker.sourceChannel(1)
    let channel2 = worker.sourceChannel(2)
    let channel3 = worker.sourceChannel(3)
    let channel4 = worker.sourceChannel(4)
    let channel5 = worker.sourceChannel(5)
    let inputs: [6] [*] const f32 = [head + channel0 * FrameSamples, head + channel1 * FrameSamples,
                                     head + channel2 * FrameSamples, head + channel3 * FrameSamples,
                                     head + channel4 * FrameSamples, head + channel5 * FrameSamples]
    let history: [6] [*] const f32 = [ref (deref prev)[channel0, 0], ref (deref prev)[channel1, 0], ref (deref prev)[channel2, 0],
                                      ref (deref prev)[channel3, 0], ref (deref prev)[channel4, 0], ref (deref prev)[channel5, 0]]

    for group in FrameSamples / 4
    {
        let frame = 4 * group
        let a     = Simd.load(inputs[0] + frame) + Simd.load(history[0] + frame)
        let b     = Simd.load(inputs[1] + frame) + Simd.load(history[1] + frame)
        let c     = Simd.load(inputs[2] + frame) + Simd.load(history[2] + frame)
        let d     = Simd.load(inputs[3] + frame) + Simd.load(history[3] + frame)
        let e     = Simd.load(inputs[4] + frame) + Simd.load(history[4] + frame)
        let f     = Simd.load(inputs[5] + frame) + Simd.load(history[5] + frame)
        storeSurroundPcm16(packetOutput + 6 * frame, packSurroundPair(a, b), packSurroundPair(c, d), packSurroundPair(e, f))
    }
}

private func mergeChunk!{T}(states: [*] AacCodec, heads: [*] const f32, initialOverlap: *const ([MaxChannels, FrameSamples] f32), first, end, stride: u64, output: [*] T)
{
    for index in first until end
    {
        let worker       = states + index
        let prev         = index ? ref states[index - 1].overlap : initialOverlap
        let head         = heads + index * stride
        let packetOutput = output + stride * index
        #static if #typeof(T) == f32
        {
            let channels = worker.channels
            if channels == 2
            {
                let right     = head + FrameSamples
                let leftTail  = cast([*] const f32, ref (deref prev)[0, 0])
                let rightTail = cast([*] const f32, ref (deref prev)[1, 0])
                let step      = Simd.splat(Float32Step)
                for group in FrameSamples / 4
                {
                    let frame     = 4 * group
                    let l         = (Simd.load(head + frame) + Simd.load(leftTail + frame)) * step
                    let r         = (Simd.load(right + frame) + Simd.load(rightTail + frame)) * step
                    let leftBits  = cast #bit(Simd.U32x4, l)
                    let rightBits = cast #bit(Simd.U32x4, r)
                    Simd.store(packetOutput + 2 * frame, cast #bit(Simd.F32x4, Simd.interleaveLow(leftBits, rightBits)))
                    Simd.store(packetOutput + 2 * frame + 4, cast #bit(Simd.F32x4, Simd.interleaveHigh(leftBits, rightBits)))
                }

                continue
            }

            for channel in channels
            {
                let source  = worker.sourceChannel(channel)
                let current = head + source * FrameSamples
                let tail    = cast([*] const f32, ref (deref prev)[source, 0])
                for frame in FrameSamples
                {
                    packetOutput[frame * channels + channel] = (current[frame] + tail[frame]) * Float32Step
                }
            }
        }
        else
        {
            if worker.channels == 2
            {
                let left      = head
                let right     = head + FrameSamples
                let leftTail  = cast([*] const f32, ref (deref prev)[0, 0])
                let rightTail = cast([*] const f32, ref (deref prev)[1, 0])
                for group in FrameSamples / 4
                {
                    let frame = 4 * group
                    let l     = Simd.load(left + frame) + Simd.load(leftTail + frame)
                    let r     = Simd.load(right + frame) + Simd.load(rightTail + frame)
                    Simd.store(packetOutput + 2 * frame, packStereoPcm16(l, r))
                }
            }
            else if worker.channels == 1
            {
                mergeMonoPcm16(head, ref (deref prev)[0, 0], packetOutput)
            }
            else if worker.channels == 6
            {
                mergeSurroundPcm16(worker, head, prev, packetOutput)
            }
            else
            {
                for channel in worker.channels
                {
                    let source  = worker.sourceChannel(channel)
                    let current = head + source * FrameSamples
                    let tail    = cast([*] const f32, ref (deref prev)[source, 0])
                    for frame in FrameSamples
                    {
                        packetOutput[frame * worker.channels + channel] = roundPcm16(current[frame] + tail[frame])
                    }
                }
            }
        }
    }
}

private func synthesizeMergeChunk!{T}(states: [*] AacCodec, heads: [*] f32, shape: *const ([MaxChannels] s32), history: *const ([MaxChannels, FrameSamples] f32), first, end, stride: u64, output: [*] T)
{
    for index in first until end
    {
        synthesizeChunk(states, heads, shape, index, index + 1, stride)

        // The first packet of a later lane still needs the adjacent lane's tail.
        if not first or index > first
        {
            mergeChunk!{T}(states, heads, history, index, index + 1, stride, output)
        }
    }
}

// Returns whether packets decode independently but for their overlap, as those of HE-AAC do not.
internal func canDecodePacketBatch(decoder: IPacketCodec)->bool
{
    let codec = catch cast(*AacCodec, decoder) { return false }
    return codec.replications.isEmpty() and
           codec.couplings.isEmpty() and
           not codec.isShortFrame() and
           not codec.isPredicted()
}

// Synthesizes bounded batches in packet order and publishes the decoder's history
// only when every packet succeeds. Discard partial PCM before replaying a failed batch.
internal func decodePacketBatch!{T}(decoder: IPacketCodec, packets: [..] const ([..] const u8), output: [..] T, laneCount: u64) fail
{
    let initial = try cast(*AacCodec, decoder)
    let stride  = cast(u64, initial.channels) * FrameSamples
    if packets.count > MaxPacketBatchSize or
       output.count != packets.count * stride or
       not laneCount or
       laneCount > MaxPacketBatchLanes
    {
        fail BadParameterError{"AAC packet batch dimensions are invalid"}
    }

    if not packets.count
    {
        return
    }

    let capacity = Math.min(packets.count, BatchStateCount)
    var scratch: Array!{AacCodec}
    scratch.resize(capacity)
    let states = scratch.storage()
    var samples: Array!{f32}
    samples.reserve(capacity * stride)
    let heads = samples.storage()
    for index in capacity
    {
        states[index].configure(ref initial.config)
        states[index].isBatched = true
    }

    var overlap       = initial.overlap
    var previousShape = initial.previousShape
    var position: u64
    while position < packets.count
    {
        let count  = Math.min(capacity, packets.count - position)
        let input  = packets[position until position + count]
        let target = output.buffer + stride * position
        let lanes  = Math.min(laneCount, count)
        var group: Swag.TaskGroup

        // Entropy parsing does not depend on the other packets.
        for lane in 1 until lanes
        {
            let first = count * lane / lanes
            let end   = count * (lane + 1) / lanes
            group.spawn(func|states, input, first, end|() fail { try parseChunk(states, input, first, end) })
        }

        try parseChunk(states, input, 0, count / lanes)
        try group.join()

        // Adjacent window shapes are now known.
        let shape   = ref previousShape
        let history = ref overlap
        if initial.channels == 6 and lanes > 1
        {
            // Convert each packet while its head and previous tail are local to its lane.
            for lane in 1 until lanes
            {
                let first = count * lane / lanes
                let end   = count * (lane + 1) / lanes
                group.spawn(func|states, heads, shape, history, first, end, stride, target|()
                {
                    synthesizeMergeChunk!{T}(states, heads, shape, history, first, end, stride, target)
                })
            }

            synthesizeMergeChunk!{T}(states, heads, shape, history, 0, count / lanes, stride, target)
            try group.join()

            for lane in 1 until lanes
            {
                let first = count * lane / lanes
                mergeChunk!{T}(states, heads, history, first, first + 1, stride, target)
            }
        }
        else
        {
            for lane in 1 until lanes
            {
                let first = count * lane / lanes
                let end   = count * (lane + 1) / lanes
                group.spawn(func|states, heads, shape, first, end, stride|() { synthesizeChunk(states, heads, shape, first, end, stride) })
            }

            synthesizeChunk(states, heads, shape, 0, count / lanes, stride)
            try group.join()
            mergeChunk!{T}(states, heads, history, 0, count, stride, target)
        }

        let final = states + count - 1
        overlap = final.overlap
        for channel in initial.channels
        {
            previousShape[channel] = final.ics[channel].windowShape
        }

        position += count
    }

    initial.previousShape = previousShape
    initial.overlap       = overlap
}

impl IPacketCodec for AacCodec
{
    mtd impl canDecode(encoding: SoundFileEncoding)->bool => encoding == .AacLc or encoding == .AacLatm

    mtd impl initialize(config: [..] const u8, sampleRateHz, channels: u32) fail
    {
        let audio     = try AudioConfig.parse(config)
        let isDoubled = sampleRateHz == 2 * audio.coreRate() and
                        audio.bandReplication != .Absent and
                        not audio.explicitRate
        let isSpread   = channels == 2 and audio.coreChannels() == 1 and audio.parametricStereo != .Absent
        let replicates = isDoubled or audio.bandReplication == .Present and audio.outputRate == sampleRateHz
        if not isDoubled and audio.coreRate() != sampleRateHz or audio.coreChannels() != channels and not (isSpread and replicates)
        {
            fail InvalidFormatError{"AAC configuration does not match its container track"}
        }

        .configure(ref audio)
        .outputChannels = cast(s32, channels)
        .isDownsampled  = not isDoubled
        .replications.clear()
        .work.clear()
        if replicates
        {
            .enableReplication()
            .work.resize(1)
        }

        .resetState()
    }

    mtd impl reset()
    {
        .resetState()
    }

    mtd impl decodePacket(target: [..] u8, packet: [..] const u8)->u64 fail
    {
        let destination: [*] void = target.buffer
        let destinationSize = target.count
        let required = .packetFrames() * cast(u64, .outputChannels) * .base.sampleBytes()
        if destinationSize < required
        {
            fail BadParameterError{"AAC destination buffer is too small"}
        }

        if .sourceEncoding == .AacLatm
        {
            let unit = try readLatmAccessUnit(packet, ref .config)
            try .decodeRaw(unit.toSlice(), destination)
        }
        else
        {
            try .decodeRaw(packet, destination)
        }

        return required
    }
}

#init
{
    initializeTables()
    initializeSbrTables()
    initializePsTables()
}

internal func packetCodec(_: SoundFileEncoding)->PacketCodecDesc => describePacketCodec!{AacCodec}(canWriteFloat32: true)

// Independently coded pairs must not reuse an unsignaled right-channel book.
#test
{
    var decoder: AacCodec
    decoder.sampleRateIndex        = 3
    decoder.channels               = 2
    decoder.ics[0].windowSequence  = 2
    decoder.ics[0].maxSfb          = 12
    decoder.ics[0].numWindowGroups = 4
    decoder.ics[0].groupLength     = [2, 2, 2, 2, 0, 0, 0, 0]
    decoder.ics[1].windowSequence  = 3
    decoder.ics[1].maxSfb          = 42
    decoder.books[1, 47]           = 15
    for index in FrameSamples
    {
        decoder.coefficients[0, index] = 1
        decoder.coefficients[1, index] = 2
    }

    decoder.applyStereoPair!{true, true}(0)
    for index in FrameSamples
    {
        Swag.require(decoder.coefficients[1, index] == 2)
    }
}

// Escape magnitudes consume the same unary and magnitude bits at any alignment.
#test
{
    for leading in 12
    {
        let bits  = leading + 4
        let mask  = (1_u64 << bits) - 1
        let unary = (((1_u64 << leading) - 1) << 1) << bits
        for skip in 8
        {
            for high in 2
            {
                let suffix    = high ? mask : 0_u64
                let consumed  = skip + leading + 1 + bits
                let byteCount = (consumed + 7) / 8
                let encoded   = Math.bigEndianToNative((unary | suffix) << (64 - consumed))
                let bytes     = cast([*] const u8, ref encoded)
                var reader    = BitReader.create(bytes, byteCount)
                discard reader.get(cast(s32, skip))
                let magnitude = expect reader.readEscapeMagnitude()
                Swag.require(magnitude == cast(s32, (1_u64 << bits) + suffix))
                Swag.require(reader.left() == byteCount * 8 - consumed)
                Swag.require(not reader.overrun)
            }
        }
    }

    let overlong: [2] u8 = [0xFF, 0xF0]
    var reader = BitReader.create(ref overlong, overlong.count)
    var error:    Swag.Error
    discard catch reader.readEscapeMagnitude() into error
    Swag.require(error.value() is InvalidFormatError)
}

// Refill must credit each byte once, including the short tail of a packet.
#test
{
    let data: [23] u8 = [0xAF, 0x13, 0x00, 0xD7, 0xFF, 0x32, 0x5C, 0x81,
                         0x1E, 0x69, 0xEF, 0x44, 0x29, 0x2B, 0xF5, 0x7F,
                         0x2D, 0x0A, 0x19, 0x64, 0x71, 0x9F, 0x80]
    for size in 1 until data.count + 1
    {
        for skip in 8
        {
            var reader = BitReader.create(ref data[0], size)
            discard reader.get(cast(s32, skip))
            let end = 8 * cast(u64, size)
            var position: u64 = skip
            while position < end
            {
                let count    = Math.min(end - position, (position % 16) + 1)
                var expected = 0_u32
                for offset in position until position + count
                {
                    expected = (expected << 1) | ((data[offset / 8] >> (7 - offset % 8)) & 1)
                }

                if position + count == end and count < 16 and skip & 1
                {
                    Swag.require(reader.get(16) == (expected << (16 - count)))
                    Swag.require(reader.overrun and not reader.left())
                    break
                }

                Swag.require(reader.get(cast(s32, count)) == expected)
                position += count
                Swag.require(reader.left() == end - position)
                Swag.require(not reader.overrun)
            }

            Swag.require(reader.get(1) == 0 and reader.overrun)
        }
    }
}

// The secondary escape lookup includes the sign bits of every extended tuple.
#test
{
    let lengths = specBits(10)
    let codes   = specCodes(10)
    for symbol in lengths.count
    {
        let first     = cast(s32, symbol / 17)
        let second    = cast(s32, symbol % 17)
        let signCount = cast(u32, first != 0) + cast(u32, second != 0)
        let length    = lengths[symbol] + signCount
        if length <= SpectralPrefixBits
        {
            continue
        }

        for signs in 1_u32 << signCount
        {
            let code       = (cast(u32, codes[symbol]) << signCount) | cast(u32, signs)
            let prefix     = code << (EscapePrefixBits - length)
            let firstEntry = g_SpectralPrefixes[10, prefix >> EscapeSuffixBits]
            Swag.require(firstEntry & SecondaryEscape)
            let signedFirst  = signs & (second ? 2 : 1) ? -first : first
            let signedSecond = signs & 1 ? -second : second
            let expected     = (length << SpectralCountShift) |
                               (cast(u32, signedSecond + SpectralValueBias) << SpectralValueBits) |
                               cast(u32, signedFirst + SpectralValueBias)
            Swag.require(g_EscapePrefixes[firstEntry & ~SecondaryEscape, prefix & EscapeSuffixMask] == expected)
        }
    }
}

// The scale of a band of noise is its energy in each window, and joint stereo gives both channels the same noise.
#test
{
    const Scale = 40_s32
    let decoder = Memory.new!{AacCodec}()
    defer Memory.delete(decoder)
    decoder.resetState()
    decoder.channels        = 2
    decoder.sampleRateIndex = 3
    decoder.pairStart[0]    = true
    decoder.usesMs[0]       = true
    decoder.msUsed[0, 1]    = 1
    for channel in 2
    {
        with ref decoder.ics[channel]
        {
            .windowSequence  = 2
            .numWindowGroups = 1
            .groupLength[0]  = 8
            .maxSfb          = 2
        }

        decoder.books[channel, 0]        = NoiseBook
        decoder.books[channel, 1]        = NoiseBook
        decoder.scaleFactors[channel, 0] = Scale
        decoder.scaleFactors[channel, 1] = Scale + 4 * channel
    }

    decoder.prepareSpectrum()
    let offsets = swbShort(3)
    let width   = cast(u64, offsets[1])
    for channel in 2
    {
        for window in 16
        {
            var energy = 0_f64
            for index in width
            {
                let line = cast(f64, decoder.coefficients[channel, window * width + index])
                energy += line * line
            }

            let level = bandGain(decoder.scaleFactors[channel, window / 8])
            Swag.require(Math.abs(Math.sqrt(energy) / level - 1) < 0.0001)
        }
    }

    var differences = 0_u64
    for index in 16 * width
    {
        let left  = decoder.coefficients[0, index]
        let right = decoder.coefficients[1, index]
        if index >= 8 * width
        {
            Swag.require(Math.abs(right - 2 * left) <= 0.0001 * Math.abs(left))
        }
        else if left != right
        {
            differences += 1
        }
    }

    Swag.require(differences == 8 * width)
}
