//! Format: ALAC (Apple Lossless Audio Codec).
//! Supported: Compressed and verbatim elements, adaptive Golomb-Rice residuals, adaptive linear prediction with the second-order pass, mixed stereo, shifted low bits, shortened final packets, one to eight channels delivered in WAVE order, and 16, 20, 24, and 32 bits a sample.
//! Not supported: Coupling and program-configuration elements. Sample widths above sixteen bits are reduced to PCM16.
//! Role: This file owns the ALAC configuration, packet syntax, residual decoding, prediction, and PCM output.
//
#global namespace Alac

using Core, Core.Errors, Core.Math, Swag

// The configuration an `alac` box carries after its version and flags.
internal const ConfigSize      = 24_u64
private const MaxChannels      = 8_u32
private const MaxFrameSamples  = 65_536_u32
private const MaxOrder         = 31_u32
private const FirstOrderOnly   = 31_u32      // The order that means "add to the previous sample".
private const EscapePrefix     = 9_u32       // Leading ones that announce a verbatim residual.
private const SilenceThreshold = 128_u32     // Below this history a run of zeros may be coded.

private const ElementSingle       = 0_u32
private const ElementPair         = 1_u32
private const ElementCoupling     = 2_u32
private const ElementLowFrequency = 3_u32
private const ElementData         = 4_u32
private const ElementProgram      = 5_u32
private const ElementFill         = 6_u32
private const ElementEnd          = 7_u32

// Where each decoded channel lands in the WAVE order of the same speakers: the center comes first
// and the low-frequency channel last.
private const ChannelSlots: [9, 8] u32 = [
    [0, 0, 0, 0, 0, 0, 0, 0],
    [0, 0, 0, 0, 0, 0, 0, 0],
    [0, 1, 0, 0, 0, 0, 0, 0],
    [2, 0, 1, 0, 0, 0, 0, 0],
    [2, 0, 1, 3, 0, 0, 0, 0],
    [2, 0, 1, 3, 4, 0, 0, 0],
    [2, 0, 1, 4, 5, 3, 0, 0],
    [2, 0, 1, 4, 5, 6, 3, 0],
    [2, 6, 7, 0, 1, 4, 5, 3]]

// What the configuration states about every packet of a stream.
internal struct StreamConfig
{
    frameSamples:   u32     // Sample frames of a complete packet.
    sampleBits:     u32     // Width of one channel sample, in bits.
    historyScale:   u32     // Weight of a new residual in the running mean.
    initialHistory: u32
    parameterLimit: u32     // Largest Rice parameter.
    channels:       u32
    sampleRate:     u32
}

// Returns the configuration inside a record that QuickTime can put in `frma` and `alac` atoms.
internal func findConfig(record: [..] const u8)->[..] const u8 fail
{
    var start = 0_u64
    if record.count >= 12 and record[4 until 8] == cast([..] const u8, "frma")
    {
        start = 12
    }

    if record.count >= start + 12 and record[start + 4 until start + 8] == cast([..] const u8, "alac")
    {
        start += 12
    }

    if record.count - start < ConfigSize
    {
        fail InvalidFormatError{"ALAC configuration is truncated"}
    }

    return record[start until start + ConfigSize]
}

internal func readConfig(config: [..] const u8)->StreamConfig fail
{
    if config.count < ConfigSize
    {
        fail InvalidFormatError{"ALAC configuration is truncated"}
    }

    if config[4]
    {
        fail UnsupportedFormatError{"ALAC stream needs a later decoder version"}
    }

    var result: StreamConfig
    result.frameSamples   = Math.make32(config[0], config[1], config[2], config[3])
    result.sampleBits     = cast(u32, config[5])
    result.historyScale   = cast(u32, config[6])
    result.initialHistory = cast(u32, config[7])
    result.parameterLimit = cast(u32, config[8])
    result.channels       = cast(u32, config[9])
    result.sampleRate     = Math.make32(config[20], config[21], config[22], config[23])
    switch result.sampleBits
    {
    case 16, 20, 24, 32: break
    default: fail UnsupportedFormatError{"ALAC stream uses an unsupported sample width"}
    }

    if not result.frameSamples or result.frameSamples > MaxFrameSamples
    {
        fail UnsupportedFormatError{"ALAC stream states an unsupported packet duration"}
    }

    if not result.channels or result.channels > MaxChannels
    {
        fail UnsupportedFormatError{"ALAC stream needs one to eight channels"}
    }

    if not result.sampleRate or not result.parameterLimit or result.parameterLimit > 16
    {
        fail InvalidFormatError{"ALAC configuration states an invalid rate or Rice limit"}
    }

    return result
}

// Returns the number of sample frames a packet decodes to: a full packet, unless its first element
// states another length.
internal func packetFrameCount(config: StreamConfig, packet: [..] const u8)->u32 fail
{
    var reader  = Aac.BitReader.create(packet.buffer, packet.count)
    let element = reader.get(3)
    var result  = config.frameSamples
    if element == ElementSingle or element == ElementPair or element == ElementLowFrequency
    {
        discard reader.get(4 + 12)
        let shortened = reader.get1()
        discard reader.get(3)
        if shortened
        {
            result = reader.get(32)
        }
    }

    if reader.overrun
    {
        fail InvalidFormatError{"ALAC packet header is truncated"}
    }

    if not result or result > config.frameSamples
    {
        fail InvalidFormatError{"ALAC packet states an invalid duration"}
    }

    return result
}

// Reads one Rice code: up to eight leading ones, a zero, then `parameter` bits of which the last is
// left out when the others are zero. Nine ones announce `escapeBits` verbatim bits.
#[Swag.Inline]
private func readScalar(reader: *Aac.BitReader, parameter, escapeBits: u32)->u32
{
    // The longest prefix and parameter fit one refill.
    discard reader.ensure(cast(s32, EscapePrefix + 16))
    let ones   = ~reader.peek(cast(s32, EscapePrefix)) & 0x1FF
    let prefix = ones ? cast(u32, Swag.leadingZeros(ones)) - (32 - EscapePrefix) : EscapePrefix
    if prefix == EscapePrefix
    {
        discard reader.get(cast(s32, EscapePrefix))
        return reader.get(cast(s32, escapeBits))
    }

    discard reader.get(cast(s32, prefix + 1))
    if parameter == 1
    {
        return prefix
    }

    let base = (prefix << parameter) - prefix
    let tail = reader.peek(cast(s32, parameter))
    if tail > 1
    {
        discard reader.get(cast(s32, parameter))
        return base + tail - 1
    }

    discard reader.get(cast(s32, parameter - 1))
    return base
}

#[Swag.Inline]
private func log2(value: u32)->u32 => value ? Math.bitWidth(value) - 1 : 0

// Keeps the low `bits` bits of a wrapped sum as a signed sample.
#[Swag.Inline]
private func wrapSample(value: s32, bits: u32)->s32 => (value << (32 - bits)) >> (32 - bits)

private struct Predictor
{
    mode:         u32
    shift:        u32
    scale:        u32     // Quarters of the stream's history weight.
    order:        u32
    coefficients: [MaxOrder] s32
}

private struct Codec
{
    // Every registered codec starts with the registry's own header: a voice destroys one through
    // this, reading back the concrete type and the allocator the instance was made with.
    using base: Audio.Codec

    config:    StreamConfig
    residuals: [2] Array!{s32}
    samples:   [2] Array!{s32}
    lowBits:   [2] Array!{s32}     // Low bits sent beside the predicted samples.
}

private impl Codec
{
    #[Swag.Safety(.Overflow, false)]
    mtd readResiduals(reader: *Aac.BitReader, output: [*] s32, count, bits, scale: u32) fail
    {
        var history = .config.initialHistory
        let limit   = .config.parameterLimit
        var notZero = 0_u32
        var index   = 0_u32
        while index < count
        {
            let parameter = Math.min(log2((history >> 9) + 3), limit)
            let value     = readScalar(reader, parameter, bits) + notZero
            notZero       = 0
            output[index] = cast #bit(s32, (value >> 1) ^ (0 - (value & 1)))
            index         += 1
            history       = value > 0xFFFF ? 0xFFFF : history + value * scale - ((history * scale) >> 9)
            if history >= SilenceThreshold or index >= count
            {
                continue
            }

            // A quiet signal states how many zeros follow.
            let runParameter = Math.min(7 - log2(history) + ((history + 16) >> 6), limit)
            let zeros        = readScalar(reader, runParameter, 16)
            if zeros > count - index
            {
                fail InvalidFormatError{"ALAC zero run exceeds its packet"}
            }

            Memory.clear(output + index, cast(u64, zeros) * #sizeof(s32))
            index   += zeros
            notZero = zeros <= 0xFFFF ? 1 : 0
            history = 0
        }

        if reader.overrun
        {
            fail InvalidFormatError{"ALAC packet ends inside its residuals"}
        }
    }

    // Rebuilds the samples of one channel from its residuals, adapting the coefficients to the sign
    // of every residual. Sums wrap to 32 bits, then to the width of the channel.
    #[Swag.Safety(.Overflow, false)]
    mtd predict(input, output: [*] s32, count, bits: u32, predictor: *Predictor, order: u32)
    {
        output[0] = input[0]
        if not order
        {
            Memory.copy(output, input, cast(u64, count) * #sizeof(s32))
            return
        }

        let warmup = order == FirstOrderOnly ? count : Math.min(order + 1, count)
        for index in 1 until warmup
        {
            output[index] = wrapSample(output[index - 1] + input[index], bits)
        }

        let coefficients = cast([*] s32, ref predictor.coefficients[0])
        let shift        = predictor.shift
        let half         = 1_s32 << (shift - 1)
        for index in warmup until count
        {
            let past = output + (index - order)
            let base = output[index - order - 1]
            var sum  = half
            for lag in order
            {
                sum += (past[lag] - base) * coefficients[lag]
            }

            var residual = input[index]
            output[index] = wrapSample((sum >> shift) + base + residual, bits)

            // Move the coefficients until the residual is used up, oldest sample first.
            let sign = residual > 0 ? 1_s32 : residual < 0 ? -1_s32 : 0
            for lag in order
            {
                if residual * sign <= 0
                {
                    break
                }

                let difference = base - past[lag]
                let step       = difference > 0 ? sign : difference < 0 ? -sign : 0
                coefficients[lag] -= step
                residual -= ((difference * step) >> shift) * cast(s32, lag + 1)
            }
        }
    }

    // Decodes a single channel or a pair into `.samples`, and returns its sample frames.
    #[Swag.Safety(.Overflow, false)]
    mtd decodeElement(reader: *Aac.BitReader, channels: u32)->u32 fail
    {
        discard reader.get(4)
        if reader.get(12)
        {
            fail InvalidFormatError{"ALAC element sets reserved header bits"}
        }

        let shortened = reader.get1()
        let lowWidth  = 8 * reader.get(2)
        let verbatim  = reader.get1()
        let count     = shortened ? reader.get(32) : .config.frameSamples
        if not count or count > .config.frameSamples
        {
            fail InvalidFormatError{"ALAC packet states an invalid duration"}
        }

        if verbatim
        {
            for frame in count
            {
                for channel in channels
                {
                    let raw = cast #bit(s32, reader.get(cast(s32, .config.sampleBits)))
                    .samples[channel][frame] = wrapSample(raw, .config.sampleBits)
                }
            }

            return count
        }

        // The difference channel of a pair takes one more bit.
        if lowWidth >= .config.sampleBits or .config.sampleBits - lowWidth + channels - 1 > 32
        {
            fail InvalidFormatError{"ALAC element states an invalid sample width"}
        }

        let bits      = .config.sampleBits - lowWidth + channels - 1
        let mixShift  = reader.get(8)
        let mixWeight = cast(s32, cast #bit(s8, cast(u8, reader.get(8))))
        if mixShift > 31
        {
            fail InvalidFormatError{"ALAC element states an invalid stereo mix"}
        }

        var predictors: [2] Predictor
        for channel in channels
        {
            with ref predictors[channel]
            {
                .mode  = reader.get(4)
                .shift = reader.get(4)
                .scale = reader.get(3)
                .order = reader.get(5)
                if .order and .order != FirstOrderOnly and not .shift
                {
                    fail InvalidFormatError{"ALAC predictor states no coefficient scale"}
                }

                // Coefficients are sent for the newest sample first.
                for lag in reversed(.order)
                {
                    .coefficients[lag] = cast(s32, cast #bit(s16, cast(u16, reader.get(16))))
                }
            }
        }

        if lowWidth
        {
            for frame in count
            {
                for channel in channels
                {
                    .lowBits[channel][frame] = cast #bit(s32, reader.get(cast(s32, lowWidth)))
                }
            }
        }

        for channel in channels
        {
            let predictor = ref predictors[channel]
            let residuals = .residuals[channel].storage()
            let samples   = .samples[channel].storage()
            try .readResiduals(reader, residuals, count, bits, predictor.scale * .config.historyScale / 4)

            // The long mode integrates the residuals once more before the adaptive predictor.
            if predictor.mode == 15
            {
                .predict(residuals, residuals, count, bits, predictor, FirstOrderOnly)
            }
            else if predictor.mode
            {
                fail UnsupportedFormatError{"ALAC element uses a reserved prediction mode"}
            }

            .predict(residuals, samples, count, bits, predictor, predictor.order)
        }

        if channels == 2 and mixWeight
        {
            let first  = .samples[0].storage()
            let second = .samples[1].storage()
            for frame in count
            {
                let right = first[frame] - ((second[frame] * mixWeight) >> mixShift)
                first[frame]  = second[frame] + right
                second[frame] = right
            }
        }

        if lowWidth
        {
            for channel in channels
            {
                let samples = .samples[channel].storage()
                for frame in count
                {
                    samples[frame] = (samples[frame] << lowWidth) | .lowBits[channel][frame]
                }
            }
        }

        return count
    }
}

impl IPacketCodec for Codec
{
    mtd impl canDecode(encoding: SoundFileEncoding)->bool => encoding == .Alac

    mtd impl initialize(config: [..] const u8, sampleRateHz, channels: u32) fail
    {
        .config = try readConfig(config)
        if .config.sampleRate != sampleRateHz or .config.channels != channels
        {
            fail InvalidFormatError{"ALAC configuration does not match its container track"}
        }

        for channel in 2
        {
            .residuals[channel].resize(.config.frameSamples)
            .samples[channel].resize(.config.frameSamples)
            .lowBits[channel].resize(.config.frameSamples)
        }
    }

    mtd impl reset() {}

    mtd impl decodePacket(target: [..] u8, packet: [..] const u8)->u64 fail
    {
        let destination: [*] void = target.buffer
        let destinationSize = target.count
        let output  = cast([*] s16, destination)
        let precise = cast([*] f32, destination)
        let step    = sampleStep(.config.sampleBits)
        let total   = .config.channels
        let toPcm16 = .config.sampleBits - 16
        var reader  = Aac.BitReader.create(packet.buffer, packet.count)
        var frames  = 0_u32
        var decoded = 0_u32
        for
        {
            let element = reader.get(3)
            if reader.overrun
            {
                fail InvalidFormatError{"ALAC packet has no end element"}
            }

            switch element
            {
            case ElementSingle, ElementLowFrequency, ElementPair:
                let channels = element == ElementPair ? 2_u32 : 1_u32
                if decoded + channels > total
                {
                    fail InvalidFormatError{"ALAC packet holds more channels than its configuration"}
                }

                let count = try .decodeElement(ref reader, channels)
                if reader.overrun
                {
                    fail InvalidFormatError{"ALAC packet is truncated"}
                }

                if decoded and count != frames
                {
                    fail InvalidFormatError{"ALAC packet mixes channels of different durations"}
                }

                frames = count
                if destinationSize < cast(u64, frames) * total * .base.sampleBytes()
                {
                    fail BadParameterError{"ALAC destination buffer is too small"}
                }

                for channel in channels
                {
                    let samples = .samples[channel].storage()
                    let slot    = ChannelSlots[total, decoded + channel]
                    if .base.writesFloat32()
                    {
                        let target = precise + slot
                        for frame in count
                        {
                            target[frame * total] = cast(f32, samples[frame]) * step
                        }

                        continue
                    }

                    let target = output + slot
                    for frame in count
                    {
                        target[frame * total] = cast #wrap(s16, samples[frame] >> toPcm16)
                    }
                }

                decoded += channels

            case ElementData:
                discard reader.get(4)
                let aligned = reader.get1()
                var bytes   = reader.get(8)
                if bytes == 255
                {
                    bytes += reader.get(8)
                }

                if aligned
                {
                    discard reader.get(cast(s32, reader.left() & 7))
                }

                for bytes
                {
                    discard reader.get(8)
                }

            case ElementFill:
                var bytes = reader.get(4)
                if bytes == 15
                {
                    bytes += reader.get(8) - 1
                }

                for bytes
                {
                    discard reader.get(8)
                }

            case ElementEnd:
                if decoded != total
                {
                    fail InvalidFormatError{"ALAC packet holds fewer channels than its configuration"}
                }

                return cast(u64, frames) * total * .base.sampleBytes()

            default:
                fail UnsupportedFormatError{"ALAC coupling and program elements are not supported"}
            }
        }
    }
}

internal func packetCodec()->PacketCodecDesc => describePacketCodec!{Codec}(independentFrames: true, canWriteFloat32: true)
