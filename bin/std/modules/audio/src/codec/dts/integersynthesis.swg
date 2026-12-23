//! Format: Integer synthesis filters of the DTS core.
//! Supported: Banks of 32 and 64 bands with both filters of the core, in the rounding that a lossless extension completes.
//! Not supported: Faster playback of a core alone, which `synthesis.swg` does in floating point.
//! Role: This file turns subbands into 24-bit samples that are the same on every machine.
//
#global namespace Dts

using Core

// The transform is the one of ETSI TS 102 114, clause C.3.6. An encoder of lossless sound codes its
// difference to the core that an integer decoder gives, so every rounding is part of the format:
// products lose 23 bits after each stage, and constants have 23 significant bits.
private const FractionBits     = 23_u32
private const LoudSubbands     = 4_194_304_s64     // Above it, the transform works on quarters.
private const SynthesisHistory = 16_u32            // Transformed blocks that a sample depends on.

struct IntegerSynthesis
{
    history: [SynthesisHistory, 64] s32
    next:    u32
}

impl IntegerSynthesis
{
    mtd reset() => Memory.clear(me, #sizeof(IntegerSynthesis))

    // Turns blocks of subbands into `Bands` samples each. The samples of one band are together,
    // `stride` values after the ones of the band before. Bands from `count` on are silent.
    mtd run!{Bands: u32}(subbands: [*] const f64, stride, count, blocks: u32, isPerfect: bool, output: [*] s32)
    {
        #static if Bands == 32
        {
            const Shift      = 21_u32
            const Perfect    = #run buildFilter32(true)
            const NonPerfect = #run buildFilter32(false)
            let table: [..] const s32 = isPerfect ? Perfect : NonPerfect
        }
        else
        {
            const Shift  = 20_u32
            const Filter = #run buildFilter64()
            let table: [..] const s32 = Filter
            discard isPerfect
        }

        const Mask = SynthesisHistory - 1
        const Half = 1_s64 << (Shift - 1)
        let filter = table.buffer
        for block in blocks
        {
            var bands: [Bands] s64
            var total: s64
            for band in Math.min(count, Bands)
            {
                bands[band] = cast(s64, subbands[band * stride + block])
                total       += Math.abs(bands[band])
            }

            let isLoud = total > LoudSubbands
            if isLoud
            {
                for ref value in bands
                {
                    deref value = (deref value + 2) >> 2
                }
            }

            let transformed = cosineOdd!{Bands, true}(ref bands)
            for value, band in transformed
            {
                .history[.next, band] = cast #wrap(s32, isLoud ? value << 2 : value)
            }

            for index in Bands
            {
                let mirror = Bands - 1 - index
                var even, odd: s64
                for phase in SynthesisHistory / 2
                {
                    let first  = (.next + SynthesisHistory - 2 * phase) & Mask
                    let second = (.next + SynthesisHistory - 2 * phase - 1) & Mask
                    let row    = filter + 2 * Bands * phase + index
                    even += cast(s64, row[0]) * (cast(s64, .history[first, index]) - .history[first, mirror])
                    odd  += cast(s64, row[Bands]) * (-cast(s64, .history[second, index]) - .history[second, mirror])
                }

                let sample = ((even + Half) >> Shift) + ((odd + Half) >> Shift)
                output[block * Bands + index] = cast(s32, Math.clamp(sample, -8_388_608, 8_388_607))
            }

            .next = (.next + 1) & Mask
        }
    }
}

#[Swag.Inline]
private func roundProduct(value: s64)->s64 => (value + (1_s64 << (FractionBits - 1))) >> FractionBits

// Returns a constant of a transform stage: 23 fractional bits, and as many significant ones.
private func stageConstant(value: f64)->s32
{
    const Unit = 8_388_608.0_f64
    var step = 1.0_f64
    while Math.abs(value * Unit) / step >= Unit
    {
        step *= 2
    }

    return cast(s32, Math.floor(value * Unit / step + 0.5) * step)
}

private func buildCosines(isOdd: bool)->[8, 8] s32
{
    var result: #returntype
    for row in 8
    {
        for column in 8
        {
            let turn = isOdd ? (2 * column + 1) * (2 * row + 1) : 2 * column * (2 * row + 1)
            result[row, column] = stageConstant(Math.cos(cast(f64, turn) * Math.ConstF64.Pi / 32.0))
        }
    }

    return result
}

private func buildSecants(count: u32, scale: f64, turns: f64, isSine: bool)->[32] s32
{
    var result: #returntype
    for index in count
    {
        let angle = cast(f64, 2 * index + 1) * Math.ConstF64.Pi / turns
        result[index] = stageConstant(scale / (isSine ? Math.sin(angle) : Math.cos(angle)))
    }

    return result
}

// The transform of type IV of `Count` values, by halves. The last stage has the scale of the filter.
private func cosineOdd!{Count: u32, IsLast: bool = false}(input: *[Count] s64)->[Count] s64
{
    var result: #returntype
    #static if Count == 8
    {
        const Cosines = #run buildCosines(true)
        for row in 8
        {
            var sum: s64
            for column in 8
            {
                sum += (deref input)[column] * Cosines[row, column]
            }

            result[row] = roundProduct(sum)
        }
    }
    else
    {
        const Half    = Count / 2
        const Scale   = not IsLast ? 0.5_f64 : Count == 64 ? 0.08838834764831845 : 0.125
        const Rising  = #run buildSecants(Half, Scale, cast(f64, 4 * Count), false)
        const Falling = #run buildSecants(Half, Scale, cast(f64, 4 * Count), true)
        var sums, differences: [Half] s64
        for index in Half
        {
            sums[index]        = (deref input)[2 * index] + (deref input)[2 * index + 1]
            differences[index] = (deref input)[2 * index] + (index ? (deref input)[2 * index - 1] : 0)
        }

        let first  = cosineOdd!{Half}(ref sums)
        let second = cosineEven!{Half}(ref differences)
        for index in Half
        {
            result[index] = roundProduct((first[index] + second[index]) * Rising[index])
            result[Count - 1 - index] = roundProduct((second[index] - first[index]) * Falling[index])
        }
    }

    return result
}

// The transform of type III of `Count` values, by halves.
private func cosineEven!{Count: u32}(input: *[Count] s64)->[Count] s64
{
    var result: #returntype
    #static if Count == 8
    {
        const Cosines = #run buildCosines(false)
        for row in 8
        {
            var sum: s64
            for column in 8
            {
                sum += (deref input)[column] * Cosines[row, column]
            }

            result[row] = roundProduct(sum)
        }
    }
    else
    {
        const Half   = Count / 2
        const Rising = #run buildSecants(Half, 0.5, cast(f64, 2 * Count), false)
        var evens, odds: [Half] s64
        for index in Half
        {
            evens[index] = (deref input)[2 * index]
            odds[index]  = (deref input)[2 * index + 1] + (index ? (deref input)[2 * index - 1] : 0)
        }

        let first  = cosineEven!{Half}(ref evens)
        let second = cosineEven!{Half}(ref odds)
        for index in Half
        {
            let turned = roundProduct(second[index] * Rising[index])
            result[index] = first[index] + turned
            result[Count - 1 - index] = first[index] - turned
        }
    }

    return result
}

// `tables.swg` has the filters of clause D.8 in the order and scale of its own transform.
private func buildFilter32(isPerfect: bool)->[512] s32
{
    const Unit = 268_435_456.0_f64 / (128.0 * 1.4142135623730951) * (11_863_283.0 / 8_388_608.0)
    let coefficients: [..] const f64 = isPerfect ? BandFirPerfect : BandFirNonPerfect
    var result:       #returntype
    for index in 512
    {
        // Two pairs of taps end one unit higher in the integers that streams are coded against.
        let value     = coefficients[index] * Unit
        let magnitude = Math.floor(Math.abs(value) + 0.5)
        let isRaised  = isPerfect and (magnitude == 5_820_299.0 or magnitude == 6_885_167.0)
        let sign      = (index >> 4) & 3 ? -1.0_f64 : 1.0
        result[index] = cast(s32, Math.copysign(isRaised ? magnitude + 1.0 : magnitude, value) * sign)
    }

    return result
}

private func buildFilter64()->[1024] s32
{
    const Unit = 536_870_912.0_f64
    var result: #returntype
    for index in 512
    {
        let value = BandFir64[index] * Unit
        let whole = cast(s32, Math.copysign(Math.floor(Math.abs(value) + 0.5), value))
        result[index]        = whole
        result[1023 - index] = -whole
    }

    return result
}
