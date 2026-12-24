//! Format: Pulse-code modulation conversion codec, to single precision.
//! Supported: Every fixed-width encoding, converted to interleaved Float32 without losing a bit of samples up to 24 bits.
//! Not supported: Packet codecs, channel remixing, and sample-rate conversion.
//! Role: This file owns the sample conversions behind the output that keeps the precision of a source.
//
using Core, Core.Errors

struct CodecPcmToFloat32
{
    using base: Codec
}

// Returns the value of one step of integer samples of `bits` bits, whose full scale is 1.
func sampleStep(bits: u32)->f32 => cast #bit(f32, (128 - bits) << 23)

// Returns `sample`, or silence when it is infinite or not a number.
#[Swag.Inline]
func finiteSample(sample: f32)->f32 => (cast #bit(u32, sample) & 0x7F80_0000) == 0x7F80_0000 ? 0 : sample

// Returns the integer nearest to `sample` where full scale is `peak`, a power of two.
//
// Samples beyond full scale saturate, and one that is infinite or not a number is silence.
#[Swag.Inline]
func quantizeSample(sample: f32, peak: f64)->s32
    => cast(s32, Math.clamp(Math.round(cast(f64, finiteSample(sample)) * peak), -peak, peak - 1))

func widenPcm16(destination: [*] f32, source: [..] const s16)
{
    let step = sampleStep(16)
    for sample, index in source
    {
        destination[index] = cast(f32, sample) * step
    }
}

// Places a sample at the top of 32 bits, where every width has the same scale.
#[Swag.Inline]
private func integerSample(b0, b1, b2, b3: u8)->f32 => cast(f32, cast #bit(s32, Math.make32(b0, b1, b2, b3))) * cast(f32, 1.0 / 2_147_483_648.0)

private func convertToFloat32!{SampleBytes: u64, SourceEncoding: SoundFileEncoding}(destination: [*] void,
                                                                                    destinationSize: u64,
                                                                                    source: [*] const void,
                                                                                    sourceSize: u64)->CodecProgress
{
    let output = cast([*] f32, destination)
    let count  = Math.min(sourceSize / SampleBytes, destinationSize / #sizeof(f32))
    var bytes  = cast([*] const u8, source)
    for index in count
    {
        #static switch SourceEncoding
        {
        case .Pcm8:       output[index] = integerSample(bytes[0] ^ 0x80, 0, 0, 0)
        case .Pcm8Signed: output[index] = integerSample(bytes[0], 0, 0, 0)
        case .ALaw:       output[index] = cast(f32, ALawSamples[bytes[0]]) * (1.0_f32 / 32_768)
        case .MuLaw:      output[index] = cast(f32, MuLawSamples[bytes[0]]) * (1.0_f32 / 32_768)
        case .Pcm16:      output[index] = integerSample(bytes[1], bytes[0], 0, 0)
        case .Pcm16Be:    output[index] = integerSample(bytes[0], bytes[1], 0, 0)
        case .Pcm24:      output[index] = integerSample(bytes[2], bytes[1], bytes[0], 0)
        case .Pcm24Be:    output[index] = integerSample(bytes[0], bytes[1], bytes[2], 0)
        case .Pcm32:      output[index] = integerSample(bytes[3], bytes[2], bytes[1], bytes[0])
        case .Pcm32Be:    output[index] = integerSample(bytes[0], bytes[1], bytes[2], bytes[3])
        case .Float32:    output[index] = finiteSample(cast([*] const f32, bytes)[0])
        case .Float32Be:  output[index] = finiteSample(cast #bit(f32, Math.byteSwap(cast([*] const u32, bytes)[0])))
        case .Float64:    output[index] = narrowSample(cast([*] const u64, bytes)[0])
        case .Float64Be:  output[index] = narrowSample(Math.byteSwap(cast([*] const u64, bytes)[0]))
        default:          #assert(false)
        }

        bytes += SampleBytes
    }

    return {count * #sizeof(f32), count * SampleBytes}
}

// A value beyond single precision is as good as infinite.
private func narrowSample(bits: u64)->f32
{
    const Largest = 3.4e38_f64
    let sample = cast #bit(f64, bits)
    return sample > -Largest and sample < Largest ? cast(f32, sample) : 0
}

impl ICodec for CodecPcmToFloat32
{
    mtd impl canEncode(encoding: SoundFileEncoding)->bool => encoding == .Float32

    mtd impl canDecode(encoding: SoundFileEncoding)->bool => pcmSampleBits(encoding) != 0

    mtd impl initialize(_: [*] const void, _: u64)->u64 fail => 0

    mtd impl decode(destination: [*] void, destinationSize: u64, source: [*] const void, sourceSize: u64)->CodecProgress fail
    {
        switch .sourceEncoding
        {
        case .Pcm8:       return convertToFloat32!{1, Pcm8}(destination, destinationSize, source, sourceSize)
        case .Pcm8Signed: return convertToFloat32!{1, Pcm8Signed}(destination, destinationSize, source, sourceSize)
        case .ALaw:       return convertToFloat32!{1, ALaw}(destination, destinationSize, source, sourceSize)
        case .MuLaw:      return convertToFloat32!{1, MuLaw}(destination, destinationSize, source, sourceSize)
        case .Pcm16:      return convertToFloat32!{2, Pcm16}(destination, destinationSize, source, sourceSize)
        case .Pcm16Be:    return convertToFloat32!{2, Pcm16Be}(destination, destinationSize, source, sourceSize)
        case .Pcm24:      return convertToFloat32!{3, Pcm24}(destination, destinationSize, source, sourceSize)
        case .Pcm24Be:    return convertToFloat32!{3, Pcm24Be}(destination, destinationSize, source, sourceSize)
        case .Pcm32:      return convertToFloat32!{4, Pcm32}(destination, destinationSize, source, sourceSize)
        case .Pcm32Be:    return convertToFloat32!{4, Pcm32Be}(destination, destinationSize, source, sourceSize)
        case .Float32:    return convertToFloat32!{4, Float32}(destination, destinationSize, source, sourceSize)
        case .Float32Be:  return convertToFloat32!{4, Float32Be}(destination, destinationSize, source, sourceSize)
        case .Float64:    return convertToFloat32!{8, Float64}(destination, destinationSize, source, sourceSize)
        case .Float64Be:  return convertToFloat32!{8, Float64Be}(destination, destinationSize, source, sourceSize)
        default:          fail UnsupportedFormatError{"invalid encoding"}
        }
    }
}
