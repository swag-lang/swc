#global #[Swag.StrictSafety]
#global namespace Dts

using Core.Math, Core

// The synthesis filters produce the 24-bit scale defined by ETSI TS 102 114.
private const Pcm16Scale = 1.0 / 256.0

private struct SynthesisRotations
{
    cosine:    [16] f64
    sine:      [16] f64
    fftCosine: [8] f64
    fftSine:   [8] f64
}

private const Rotations = #run buildSynthesisRotations()

private func buildSynthesisRotations()->SynthesisRotations
{
    var result: #returntype
    for index in 16
    {
        let angle = ConstF64.Pi * (cast(f64, index) + 0.125) / 32.0
        result.cosine[index] = cos(angle)
        result.sine[index]   = sin(angle)
    }

    for index in 8
    {
        let angle = -2.0 * ConstF64.Pi * cast(f64, index) / 16.0
        result.fftCosine[index] = cos(angle)
        result.fftSine[index]   = sin(angle)
    }

    return result
}

// The synthesis matrix is a 32-point DCT-IV scaled by 1/4. Pairing even coefficients with
// reversed odd coefficients folds it into a 16-point complex FFT. The eighth-bin rotation
// before and after the FFT provides the half-sample offsets of the DCT-IV. Packed lanes
// keep separate transforms for consecutive blocks. In history mode, store each sum and
// difference together so both packed lanes reach the FIR in playback order.
func synthesisDct!{T, History: bool = false}(bands: [..] const f64, stride: u64, output: *[32] T)
{
    const BitReverse: [16] u32 = [0, 8, 4, 12, 2, 10, 6, 14, 1, 9, 5, 13, 3, 11, 7, 15]
    var real, imaginary: [16] T
    for index in 16_u32
    {
        let even     = Slice.loadAt!{T}(bands, 2 * index * stride)
        let odd      = Slice.loadAt!{T}(bands, (31 - 2 * index) * stride)
        let cosine   = Rotations.cosine[index]
        let sine     = Rotations.sine[index]
        let reversed = BitReverse[index]
        real[reversed]      = even * cosine + odd * sine
        imaginary[reversed] = odd * cosine - even * sine
    }

    fftStage!{T, 1}(ref real, ref imaginary)
    fftStage!{T, 2}(ref real, ref imaginary)
    fftStage!{T, 4}(ref real, ref imaginary)
    fftStage!{T, 8}(ref real, ref imaginary)

    for index in 16
    {
        let cosine = Rotations.cosine[index]
        let sine   = Rotations.sine[index]
        let even   = (real[index] * cosine + imaginary[index] * sine) * 0.25
        let odd    = (real[index] * sine - imaginary[index] * cosine) * 0.25
        #static if History
        {
            if index < 8
            {
                let band = 2 * index
                (deref output)[band]      = even - odd
                (deref output)[16 + band] = even + odd
            }
            else
            {
                let band = 31 - 2 * index
                (deref output)[band]      = odd - even
                (deref output)[16 + band] = odd + even
            }
        }
        else
        {
            (deref output)[2 * index]      = even
            (deref output)[31 - 2 * index] = odd
        }
    }
}

private func fftStage!{T, Half: u32}(real, imaginary: *[16] T)
{
    const Step = 8 / Half
    for group in Step
    {
        let start = group * 2 * Half
        for index in Half
        {
            let cosine    = Rotations.fftCosine[index * Step]
            let sine      = Rotations.fftSine[index * Step]
            let first     = start + index
            let second    = first + Half
            let rightReal = (deref real)[second] * cosine - (deref imaginary)[second] * sine
            let rightImag = (deref real)[second] * sine + (deref imaginary)[second] * cosine
            (deref real)[second]      = (deref real)[first] - rightReal
            (deref imaginary)[second] = (deref imaginary)[first] - rightImag
            (deref real)[first]       += rightReal
            (deref imaginary)[first]  += rightImag
        }
    }
}

// Both filter halves use the same history vector after reversing the second half.
private func buildPackedFilter(coefficients: [..] const f64)->[BandFirPerfect.count] f32
{
    var result: #returntype
    for phase in BandFirPerfect.count / 32
    {
        let offset = phase * 32
        for index in 16
        {
            result[offset + index]      = cast(f32, coefficients[offset + index])
            result[offset + 16 + index] = cast(f32, coefficients[offset + 31 - index])
        }
    }

    return result
}

private const PackedPerfectFilter    = #run buildPackedFilter(BandFirPerfect)
private const PackedNonPerfectFilter = #run buildPackedFilter(BandFirNonPerfect)

#[Swag.Inline]
private func pcmLanes(samples: Simd.F32x4)->Simd.S32x4
{
    let scaled = samples * cast(f32, Pcm16Scale)
    let biased = scaled + Math.copysign(Simd.splat(0.5_f32), scaled)
    return Simd.truncateToS32(Math.clamp(biased, Simd.splat(-32_768.0_f32), Simd.splat(32_767.0_f32)))
}

#[Swag.Inline]
private func writePcmLanes!{T}(output: [..] T, stride, index: u32, first, second: Simd.F32x4)
{
    #static if #typeof(T) == f32
    {
        for lane in 4
        {
            output[(index + lane) * stride]      = first[lane] * cast(f32, Pcm16Scale / 32_768)
            output[(31 - index - lane) * stride] = second[lane] * cast(f32, Pcm16Scale / 32_768)
        }
    }
    else
    {
        let front = pcmLanes(first)
        let rear  = pcmLanes(second)
        for lane in 4
        {
            output[(index + lane) * stride]      = cast(s16, front[lane])
            output[(31 - index - lane) * stride] = cast(s16, rear[lane])
        }
    }
}

func synthesisFilter(perfect: bool)->[..] const f32 => perfect ? PackedPerfectFilter : PackedNonPerfectFilter

// Accumulate eight independent lane groups over the difference history and then the
// sum history. This keeps the coefficient walks contiguous and hides add latency.
#[Swag.Inline]
func synthesisFir!{T}(history, filter: [..] const f32, output: [..] T, stride: u32)
{
    var first0, first1, first2, first3:     Simd.F32x4
    var second0, second1, second2, second3: Simd.F32x4
    for half in 2
    {
        let historyHalf = history[half * 48 to]
        let filterHalf  = filter[half * 32 to]
        for phase in 8
        {
            let tap      = phase * 64
            let samples0 = Slice.loadAt!{Simd.F32x4}(historyHalf, tap)
            let samples1 = Slice.loadAt!{Simd.F32x4}(historyHalf, tap + 4)
            let samples2 = Slice.loadAt!{Simd.F32x4}(historyHalf, tap + 8)
            let samples3 = Slice.loadAt!{Simd.F32x4}(historyHalf, tap + 12)
            first0  += samples0 * Slice.loadAt!{Simd.F32x4}(filterHalf, tap)
            first1  += samples1 * Slice.loadAt!{Simd.F32x4}(filterHalf, tap + 4)
            first2  += samples2 * Slice.loadAt!{Simd.F32x4}(filterHalf, tap + 8)
            first3  += samples3 * Slice.loadAt!{Simd.F32x4}(filterHalf, tap + 12)
            second0 += samples0 * Slice.loadAt!{Simd.F32x4}(filterHalf, tap + 16)
            second1 += samples1 * Slice.loadAt!{Simd.F32x4}(filterHalf, tap + 20)
            second2 += samples2 * Slice.loadAt!{Simd.F32x4}(filterHalf, tap + 24)
            second3 += samples3 * Slice.loadAt!{Simd.F32x4}(filterHalf, tap + 28)
        }
    }

    writePcmLanes(output, stride, 0, first0, second0)
    writePcmLanes(output, stride, 4, first1, second1)
    writePcmLanes(output, stride, 8, first2, second2)
    writePcmLanes(output, stride, 12, first3, second3)
}

// Bias the truncating conversion by half a sample to round ties away from zero.
#[Swag.Inline]
private func pcm16(sample: f64)->s16
{
    let scaled = sample * Pcm16Scale
    return cast(s16, Math.clamp(scaled + Math.copysign(0.5, scaled), -32_768.0, 32_767.0))
}

// Each row has a tap's coefficients in playback order, including the reversed half.
private func buildLfeCoefficients!{Factor: u32, Taps: u32}(coefficients: [256] const f64)->[Taps * Factor] f64
{
    var result: #returntype
    for tap in Taps
    {
        for phase in Factor / 2
        {
            result[tap * Factor + phase] = coefficients[phase * Taps + tap]
            result[tap * Factor + Factor / 2 + phase] = coefficients[255 - phase * Taps - tap]
        }
    }

    return result
}

func synthesisLfe!{Factor: u32, Taps: u32, T}(destination: [..] T, stride: u32, history: [..] const f64, sampleCount: u32)
{
    #static if Factor == 64
    {
        const Coefficients = #run buildLfeCoefficients!{64, 8}(LfeFir64)
    }
    else
    {
        const Coefficients = #run buildLfeCoefficients!{128, 4}(LfeFir128)
    }

    let table: [..] const f64 = Coefficients
    for sample in sampleCount
    {
        // Keep each history value broadcast across all interpolation phases.
        let input0 = Simd.splat(history[sample + 8])
        let input1 = Simd.splat(history[sample + 7])
        let input2 = Simd.splat(history[sample + 6])
        let input3 = Simd.splat(history[sample + 5])
        #static if Taps == 8
        {
            let input4 = Simd.splat(history[sample + 4])
            let input5 = Simd.splat(history[sample + 3])
            let input6 = Simd.splat(history[sample + 2])
            let input7 = Simd.splat(history[sample + 1])
        }

        let output = destination[sample * Factor * stride to]
        for pair in Factor / 2
        {
            let row = table[pair * 2 to]
            var sum: Simd.F64x2
            sum += input0 * Slice.loadAt!{Simd.F64x2}(row, 0)
            sum += input1 * Slice.loadAt!{Simd.F64x2}(row, Factor)
            sum += input2 * Slice.loadAt!{Simd.F64x2}(row, 2 * Factor)
            sum += input3 * Slice.loadAt!{Simd.F64x2}(row, 3 * Factor)
            #static if Taps == 8
            {
                sum += input4 * Slice.loadAt!{Simd.F64x2}(row, 4 * Factor)
                sum += input5 * Slice.loadAt!{Simd.F64x2}(row, 5 * Factor)
                sum += input6 * Slice.loadAt!{Simd.F64x2}(row, 6 * Factor)
                sum += input7 * Slice.loadAt!{Simd.F64x2}(row, 7 * Factor)
            }

            #static if #typeof(T) == s32
            {
                output[pair * 2 * stride]       = cast(s32, Math.round(sum[0]))
                output[(pair * 2 + 1) * stride] = cast(s32, Math.round(sum[1]))
            }
            else if #typeof(T) == f32
            {
                output[pair * 2 * stride]       = cast(f32, sum[0] * (Pcm16Scale / 32_768))
                output[(pair * 2 + 1) * stride] = cast(f32, sum[1] * (Pcm16Scale / 32_768))
            }
            else
            {
                output[pair * 2 * stride]       = pcm16(sum[0])
                output[(pair * 2 + 1) * stride] = pcm16(sum[1])
            }
        }
    }
}
