//! Format: Pulse-code modulation conversion codec.
//! Supported: Unsigned and signed PCM8, signed PCM16/24/32 and IEEE Float32/64 in both byte orders, and G.711 converted to interleaved PCM16.
//! Not supported: Packet codecs, channel remixing, and sample-rate conversion.
//! Role: This file owns SIMD/scalar sample conversion and streaming progress accounting.
//
#global #[Swag.StrictSafety]

using Core, Core.Errors, Core.Math

struct CodecPcmToPcm16
{
    using base: Codec
}

// G.711 alternates the bits of the A-law code and complements the mu-law code on the wire.
const ALawSamples: [256] s16 = #run
{
    var result: [256] s16
    for index in result.count
    {
        let code      = cast(u32, index) ^ 0x55
        let segment   = (code >> 4) & 7
        let quantized = cast(s32, code & 15) << 4
        let magnitude = segment == 0 ? quantized + 8 : (quantized + 264) << (segment - 1)
        result[index] = cast(s16, code & 0x80 ? magnitude : -magnitude)
    }

    return result
}

const MuLawSamples: [256] s16 = #run
{
    var result: [256] s16
    for index in result.count
    {
        let code      = cast(u32, index) ^ 0xFF
        let segment   = (code >> 4) & 7
        let magnitude = (((cast(s32, code & 15) << 3) + 132) << segment) - 132
        result[index] = cast(s16, code & 0x80 ? -magnitude : magnitude)
    }

    return result
}

// Classify the bits before floating-point arithmetic so guarded builds treat NaNs the same way.
private const Float64MagnitudeMask = 0x7FFF_FFFF_FFFF_FFFF_u64
private const Float64InfinityBits  = 0x7FF0_0000_0000_0000_u64
private const Float64UnityBits     = 0x3FF0_0000_0000_0000_u64

private func float64ToPcm16(bits: u64)->s16
{
    let magnitude = bits & Float64MagnitudeMask
    if magnitude >= Float64UnityBits
    {
        if magnitude > Float64InfinityBits
        {
            return 0
        }

        return bits >> 63 ? Swag.S16.Min : Swag.S16.Max
    }

    let sample = cast #bit(f64, bits) * 32768.0_f64
    return cast(s16, cast #wrap(s32, sample))
}

// A NaN is silence; whatever lies outside the range of PCM16 saturates.
internal func float32ToPcm16(bits: u32)->s16
{
    let sample = cast #bit(f32, bits)
    if sample != sample
    {
        return 0
    }

    return cast(s16, cast #wrap (s32, Math.clamp(sample * 32768.0, -32768.0, 32767.0)))
}

private func convertSamples!{SampleBytes: u64, SourceEncoding: SoundFileEncoding}(destination: [..] u8, source: [..] const u8)->CodecProgress
{
    let count  = Math.min(source.count / SampleBytes, destination.count / #sizeof(s16))
    let output = samplesOf!{s16}(destination)
    var done   = 0_u64

    #static switch SourceEncoding
    {
    case .Pcm8:
        let bias = Simd.splat(128_s16)
        while count - done >= 16
        {
            let bytes = Slice.loadAt!{Simd.U8x16}(source, done)
            Slice.storeAt(output, done, (cast #bit(Simd.S16x8, Simd.widenLow(bytes)) - bias) << 8)
            Slice.storeAt(output, done + 8, (cast #bit(Simd.S16x8, Simd.widenHigh(bytes)) - bias) << 8)
            done += 16
        }

    case .Pcm24:
        const KeepHighBytes = cast(Simd.U8x16, [1_u8, 2, 4, 5, 7, 8, 10, 11, 128, 128, 128, 128, 128, 128, 128, 128])

        // A 16-byte load needs six available samples; the shuffle converts four.
        while count - done >= 6
        {
            let packed = Simd.shuffle(Slice.loadAt!{Simd.U8x16}(source, done * SampleBytes), KeepHighBytes)
            Slice.storeAt(output, done, cast #bit(Simd.U64x2, packed)[0])
            done += 4
        }

    case .Pcm32:
        while count - done >= 8
        {
            let low  = Slice.loadAt!{Simd.S32x4}(source, done * SampleBytes) >> 16
            let high = Slice.loadAt!{Simd.S32x4}(source, done * SampleBytes + 16) >> 16
            Slice.storeAt(output, done, Simd.packSigned(low, high))
            done += 8
        }

    case .Float32:
        let scale    = Simd.splat(32768.0_f32)
        let minValue = Simd.splat(-32768.0_f32)
        let maxValue = Simd.splat(32767.0_f32)
        while count - done >= 8
        {
            let lowSource   = Slice.loadAt!{Simd.F32x4}(source, done * SampleBytes)
            let highSource  = Slice.loadAt!{Simd.F32x4}(source, done * SampleBytes + 16)
            let lowSamples  = Math.min(Math.max(lowSource * scale, minValue), maxValue)
            let highSamples = Math.min(Math.max(highSource * scale, minValue), maxValue)
            let low         = Simd.truncateToS32(lowSamples)
            let high        = Simd.truncateToS32(highSamples)
            Slice.storeAt(output, done, Simd.packSigned(low, high))
            done += 8
        }

    case .Float64:
        let unityMagnitude = Simd.splat(Float64UnityBits)
        let magnitudeMask  = Simd.splat(Float64MagnitudeMask)
        while count - done >= 2
        {
            let words      = Slice.loadAt!{Simd.U64x2}(source, done * SampleBytes)
            let magnitudes = words & magnitudeMask
            if Simd.countTrue(magnitudes < unityMagnitude) == 2
            {
                let scaled = cast #bit(Simd.F64x2, words) * 32768.0_f64
                let pair   = cast #bit([2] f64, scaled)
                output[done]     = cast(s16, cast #wrap(s32, pair[0]))
                output[done + 1] = cast(s16, cast #wrap(s32, pair[1]))
            }
            else
            {
                output[done]     = float64ToPcm16(words[0])
                output[done + 1] = float64ToPcm16(words[1])
            }

            done += 2
        }
    }

    // Finish the samples that do not fit a complete SIMD load.
    for index in done until count
    {
        let at = index * SampleBytes
        #static switch SourceEncoding
        {
        case .Pcm8:
            output[index] = cast(s16, ((cast(s32, source[at]) - 128) << 8))

        case .ALaw:
            output[index] = ALawSamples[source[at]]

        case .MuLaw:
            output[index] = MuLawSamples[source[at]]

        case .Pcm8Signed:
            output[index] = cast #wrap(s16, Math.make16(source[at], 0))

        case .Pcm16Be, .Pcm24Be, .Pcm32Be:

            // The first two bytes hold the signed high 16 bits in every width.
            output[index] = cast #wrap(s16, Math.make16(source[at], source[at + 1]))

        case .Pcm24:

            // The last two bytes hold the signed high 16 bits.
            output[index] = cast #wrap(s16, Math.make16(source[at + 2], source[at + 1]))

        case .Pcm32:
            output[index] = cast(s16, Slice.loadAt!{s32}(source, at) >> 16)

        case .Float32:
            let sample = Math.clamp(Slice.loadAt!{f32}(source, at) * 32768.0, -32768.0, 32767.0)
            output[index] = cast(s16, cast #wrap(s32, sample))

        case .Float32Be:
            output[index] = float32ToPcm16(Math.readBigEndian!{u32}(source, at))

        case .Float64:
            output[index] = float64ToPcm16(Slice.loadAt!{u64}(source, at))

        case .Float64Be:
            output[index] = float64ToPcm16(Math.readBigEndian!{u64}(source, at))

        default:
            #assert(false)
        }
    }

    return CodecProgress{count * #sizeof(s16), count * SampleBytes}
}

impl ICodec for CodecPcmToPcm16
{
    mtd impl canEncode(encoding: SoundFileEncoding)->bool
    {
        return encoding == .Pcm16
    }

    mtd impl canDecode(encoding: SoundFileEncoding)->bool => pcmSampleBits(encoding) != 0

    mtd impl initialize(_: [..] const u8)->u64 fail => 0

    mtd impl decode(destination: [..] u8, source: [..] const u8)->CodecProgress fail
    {
        if .sourceEncoding == .destinationEncoding
        {
            let length = Math.min(source.count, destination.count)
            Slice.copy(destination[until length], source[until length])
            return CodecProgress{length, length}
        }

        switch .sourceEncoding
        {
        case .Pcm8:       return convertSamples!{1, Pcm8}(destination, source)
        case .Pcm8Signed: return convertSamples!{1, Pcm8Signed}(destination, source)
        case .ALaw:       return convertSamples!{1, ALaw}(destination, source)
        case .MuLaw:      return convertSamples!{1, MuLaw}(destination, source)
        case .Pcm24:      return convertSamples!{3, Pcm24}(destination, source)
        case .Pcm16Be:    return convertSamples!{2, Pcm16Be}(destination, source)
        case .Pcm24Be:    return convertSamples!{3, Pcm24Be}(destination, source)
        case .Pcm32Be:    return convertSamples!{4, Pcm32Be}(destination, source)
        case .Pcm32:      return convertSamples!{4, Pcm32}(destination, source)
        case .Float32:    return convertSamples!{4, Float32}(destination, source)
        case .Float64:    return convertSamples!{8, Float64}(destination, source)
        case .Float32Be:  return convertSamples!{4, Float32Be}(destination, source)
        case .Float64Be:  return convertSamples!{8, Float64Be}(destination, source)
        default:          fail UnsupportedFormatError{"invalid encoding"}
        }
    }
}
