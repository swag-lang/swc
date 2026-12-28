//! Format: WavPack 4 and 5 sound.
//! Supported: Lossless and hybrid blocks of integer samples up to 32 bits and of floating-point samples, mono, stereo, false stereo, and up to eight channels in blocks of one or two, with every checksum verified.
//! Not supported: DSD sound, and the correction file of a hybrid file, without which its sound is the lossy one.
//! Role: This file owns the decoder state of a block, its prediction, and the PCM16 or Float32 output.
//
#global #[Swag.StrictSafety]
#global namespace WavPack
#global internal

using Core, Core.Errors, Swag

private const MaxTerms = 16_u32
private const MaxLag   = 8_s32

// One pass of the predictor. A lag from 1 to 8 predicts a sample from the one that many frames before,
// 17 and 18 from a line through the last two, and a negative lag from the other channel.
private struct Term
{
    lag:     s32
    delta:   s32
    weights: [2] s32
    history: [2, 8] s32
}

private struct Codec
{
    // Every registered codec starts with the registry's own header: a voice destroys one through
    // this, reading back the concrete type and the allocator the instance was made with.
    using base: Audio.Codec

    channels: u32
    version:  u32     // Version of the blocks of a Matroska track, and zero for whole blocks.
    samples:  Array!{s32}

    // What the chunks of the block being decoded state.
    flags:        u32
    isMono:       bool
    isHybridOld:  bool     // A hybrid block of the first version, which also states its last errors.
    terms:        [16] Term
    termCount:    u32
    extensionCrc: u32
    hasExtension: bool
    floatFlags:   u32
    floatShift:   u32
    floatMaxExp:  s32
    floatNormExp: s32 = 127
    lostBits:     u32     // Low bits left out of 32-bit samples, or equal in all of them.
    lostZeros:    u32
    lostOnes:     u32
    lostRepeats:  u32
}

private const FloatShiftOnes = 0x01_u32
private const FloatShiftSame = 0x02_u32
private const FloatShiftSent = 0x04_u32
private const FloatZerosSent = 0x08_u32
private const FloatNegZeros  = 0x10_u32

#[Swag.Inline, Swag.Safety(.Overflow, false)]
private func weigh(weight, sample: s32)->s32 => cast #wrap(s32, (cast(s64, weight) * sample + 512) >> 10)

// Moves a weight towards what would have predicted the sample.
#[Swag.Inline, Swag.Safety(.Overflow, false)]
private func adapt(weight, delta, source, residual: s32)->s32
{
    if not source or not residual
    {
        return weight
    }

    return (source ^ residual) < 0 ? weight - delta : weight + delta
}

// The same for a weight on the other channel, which stays between -1 and 1.
#[Swag.Inline, Swag.Safety(.Overflow, false)]
private func adaptClamped(weight, delta, source, residual: s32)->s32
{
    if not source or not residual
    {
        return weight
    }

    return (source ^ residual) < 0 ? Math.max(weight - delta, -1024) : Math.min(weight + delta, 1024)
}

private impl Codec
{
    mtd readTerms(data: [..] const u8) fail
    {
        if data.count > MaxTerms
        {
            fail InvalidFormatError{"WavPack block has too many prediction terms"}
        }

        .termCount = cast(u32, data.count)
        for value, index in data
        {
            // The last term comes first.
            let term = ref .terms[.termCount - 1 - index]
            deref term = {}
            term.lag   = cast(s32, value & 0x1F) - 5
            term.delta = cast(s32, value >> 5)
            if not term.lag or
               term.lag < -3 or
               (term.lag > MaxLag and term.lag < 17) or
               term.lag > 18 or
               (.isMono and term.lag < 0)
            {
                fail InvalidFormatError{"WavPack block has an invalid prediction term"}
            }
        }
    }

    mtd readWeights(data: [..] const u8) fail
    {
        let channels = .isMono ? 1_u64 : 2
        if data.count > .termCount * channels or data.count % channels
        {
            fail InvalidFormatError{"WavPack block has too many prediction weights"}
        }

        for value, index in data
        {
            let weight = cast(s32, cast #bit(s8, value)) * 8
            .terms[.termCount - 1 - index / channels].weights[index % channels] = weight > 0 ? weight + ((weight + 64) >> 7) : weight
        }
    }

    mtd readHistory(data: [..] const u8) fail
    {
        let channels = .isMono ? 1_u64 : 2
        var offset   = 0_u64
        if .isHybridOld
        {
            offset = channels
        }

        // Only the terms used first need the samples before the block.
        for index in reversed(.termCount)
        {
            if offset * 2 >= data.count
            {
                break
            }

            let term  = ref .terms[index]
            let count = term.lag > MaxLag ? 2_u64 : term.lag < 0 ? 1 : cast(u64, term.lag)
            if (offset + count * channels) * 2 > data.count
            {
                fail InvalidFormatError{"WavPack block has incomplete prediction samples"}
            }

            for slot in count
            {
                for channel in channels
                {
                    // A line needs both samples of one channel together.
                    let at = term.lag > MaxLag ? channel * 2 + slot : slot * channels + channel
                    term.history[channel, slot] = expSigned(readSigned16(data, offset + at))
                }
            }

            offset += count * channels
        }
    }

    // Reads what the chunks of a block state. `words` then reads its samples, and `extension` the bits that
    // a sample has beyond those the predictor sees.
    mtd readChunks(block: *const Block, words: *WordReader, extension: *BitReader) fail
        where words keeps block
        where extension keeps block
    {
        .flags        = block.header.flags
        .isMono       = block.header.codesOneChannel()
        .termCount    = 0
        .hasExtension = false
        .floatFlags   = 0
        .floatShift   = 0
        .floatMaxExp  = 0
        .floatNormExp = 127
        .lostBits     = 0
        .lostZeros    = 0
        .lostOnes     = 0
        .lostRepeats  = 0
        .isHybridOld  = block.header.version == 0x402 and (.flags & FlagHybrid) != 0
        deref words   = WordReader{flags: .flags, isMono: .isMono, isHybridOld: .isHybridOld}

        var rest = block.chunks
        var hasBits: bool
        while rest.count
        {
            let chunk = try takeChunk(ref rest)
            let data  = chunk.data
            switch chunk.id
            {
            case ChunkDecorrelationTerms:
                try .readTerms(data)

            case ChunkDecorrelationWeights:
                try .readWeights(data)

            case ChunkDecorrelationSamples:
                try .readHistory(data)

            case ChunkEntropy:
                try words.readMedians(data)

            case ChunkHybridProfile:
                try words.readProfile(data)

            case ChunkFloatInfo:
                if data.count != 4
                {
                    fail InvalidFormatError{"WavPack floating-point description has an invalid size"}
                }

                .floatFlags   = data[0]
                .floatShift   = data[1]
                .floatMaxExp  = data[2]
                .floatNormExp = data[3]

            case ChunkInt32Info:
                if data.count != 4
                {
                    fail InvalidFormatError{"WavPack 32-bit description has an invalid size"}
                }

                .lostBits    = data[0]
                .lostZeros   = data[1]
                .lostOnes    = data[2]
                .lostRepeats = data[3]

            case ChunkBitstream:
                words.bits = BitReader.open(data)
                hasBits    = true

            case ChunkExtension:
                if data.count < 4
                {
                    fail InvalidFormatError{"WavPack extension bits are truncated"}
                }

                .extensionCrc   = Math.make32(data[3], data[2], data[1], data[0])
                .hasExtension   = true
                deref extension = BitReader.open(data[4 until data.count])
            }
        }

        if not hasBits
        {
            fail InvalidFormatError{"WavPack block has no sound data"}
        }

        if .floatShift > 31 or .lostBits > 31 or .lostZeros > 31 or .lostOnes > 31 or .lostRepeats > 31
        {
            fail InvalidFormatError{"WavPack block shifts its samples out of range"}
        }
    }

    #[Swag.Safety(.Overflow, false)]
    mtd predictMono(term: *Term, values: [..] s32, count: u64)
    {
        let delta  = term.delta
        var weight = term.weights[0]
        if term.lag > MaxLag
        {
            var last   = term.history[0, 0]
            var before = term.history[0, 1]
            for index in count
            {
                let source   = term.lag == 17 ? 2 * last - before : (3 * last - before) >> 1
                let residual = values[index]
                before        = last
                last          = weigh(weight, source) + residual
                weight        = adapt(weight, delta, source, residual)
                values[index] = last
            }

            return
        }

        let history = term.history[0][to]
        let lag     = cast(u64, term.lag)
        for index in count
        {
            let source   = history[index & 7]
            let residual = values[index]
            let value    = weigh(weight, source) + residual
            weight        = adapt(weight, delta, source, residual)
            values[index] = value
            history[(index + lag) & 7] = value
        }
    }

    #[Swag.Safety(.Overflow, false)]
    mtd predictStereo(term: *Term, values: [..] s32, count: u64)
    {
        let delta   = term.delta
        let lag     = term.lag
        let left    = term.history[0][to]
        let right   = term.history[1][to]
        var weightA = term.weights[0]
        var weightB = term.weights[1]
        for index in count
        {
            let pair      = values[index * 2 to]
            let residualA = pair[0]
            let residualB = pair[1]
            if lag > MaxLag
            {
                let sourceA = lag == 17 ? 2 * left[0] - left[1] : (3 * left[0] - left[1]) >> 1
                let sourceB = lag == 17 ? 2 * right[0] - right[1] : (3 * right[0] - right[1]) >> 1
                left[1]  = left[0]
                right[1] = right[0]
                left[0]  = weigh(weightA, sourceA) + residualA
                right[0] = weigh(weightB, sourceB) + residualB
                weightA  = adapt(weightA, delta, sourceA, residualA)
                weightB  = adapt(weightB, delta, sourceB, residualB)
                pair[0]  = left[0]
                pair[1]  = right[0]
            }
            else if lag > 0
            {
                let from    = index & 7
                let into    = (index + cast(u64, lag)) & 7
                let sourceA = left[from]
                let sourceB = right[from]
                let valueA  = weigh(weightA, sourceA) + residualA
                let valueB  = weigh(weightB, sourceB) + residualB
                weightA     = adapt(weightA, delta, sourceA, residualA)
                weightB     = adapt(weightB, delta, sourceB, residualB)
                left[into]  = valueA
                right[into] = valueB
                pair[0]     = valueA
                pair[1]     = valueB
            }
            else if lag == -1
            {
                let valueA = residualA + weigh(weightA, left[0])
                let valueB = residualB + weigh(weightB, valueA)
                weightA = adaptClamped(weightA, delta, left[0], residualA)
                weightB = adaptClamped(weightB, delta, valueA, residualB)
                left[0] = valueB
                pair[0] = valueA
                pair[1] = valueB
            }
            else if lag == -2
            {
                let valueB = residualB + weigh(weightB, right[0])
                let valueA = residualA + weigh(weightA, valueB)
                weightB  = adaptClamped(weightB, delta, right[0], residualB)
                weightA  = adaptClamped(weightA, delta, valueB, residualA)
                right[0] = valueA
                pair[0]  = valueA
                pair[1]  = valueB
            }
            else
            {
                let valueA = residualA + weigh(weightA, left[0])
                let valueB = residualB + weigh(weightB, right[0])
                weightA  = adaptClamped(weightA, delta, left[0], residualA)
                weightB  = adaptClamped(weightB, delta, right[0], residualB)
                left[0]  = valueB
                right[0] = valueA
                pair[0]  = valueA
                pair[1]  = valueB
            }
        }
    }

    // Restores the bits of 32-bit samples that are stored apart. PCM16 has no room for them.
    #[Swag.Safety(.Overflow, false)]
    mtd restoreLostBits(values: [..] s32, count: u64, extension: *BitReader) fail
    {
        var crc = 0xFFFF_FFFF_u32
        for index in count
        {
            var value = (values[index] << .lostBits) | cast #bit(s32, extension.get(.lostBits))
            if .lostZeros
            {
                value <<= .lostZeros
            }
            else if .lostOnes
            {
                value = ((value + 1) << .lostOnes) - 1
            }
            else if .lostRepeats
            {
                value = ((value + (value & 1)) << .lostRepeats) - (value & 1)
            }

            let bits = cast #bit(u32, value)
            crc = crc * 9 + (bits & 0xFFFF) * 3 + (bits >> 16)
            values[index] = value
        }

        if crc != .extensionCrc or extension.overrun()
        {
            fail InvalidFormatError{"WavPack block does not match the checksum of its extension bits"}
        }
    }

    // Restores the bits of 32-bit samples that the predictor did not see, and shifts all samples back.
    #[Swag.Safety(.Overflow, false)]
    mtd finishIntegers(values: [..] s32, count: u64, extension: *BitReader) fail
    {
        let bits  = 8 * ((.flags & FlagBytesStored) + 1)
        var shift = (.flags >> ShiftPosition) & 31
        if (.flags & FlagInt32) != 0 and .hasExtension and .base.writesFloat32()
        {
            try .restoreLostBits(values, count, extension)
        }
        else if (.flags & FlagInt32) != 0
        {
            // The bits left out lie below the ones that are played.
            shift += .lostBits
            for index in count
            {
                let value = values[index]
                if .lostZeros
                {
                    values[index] = value << .lostZeros
                }
                else if .lostOnes
                {
                    values[index] = ((value + 1) << .lostOnes) - 1
                }
                else if .lostRepeats
                {
                    values[index] = ((value + (value & 1)) << .lostRepeats) - (value & 1)
                }
            }
        }

        shift = Math.min(shift, 31)
        let isLossy = (.flags & FlagHybrid) != 0
        let largest = cast(s32, (1_u32 << (bits - 1)) - 1) >> shift
        for index in count
        {
            // What a hybrid block loses can take a sample out of range.
            let value = isLossy ? Math.clamp(values[index], -largest - 1, largest) : values[index]
            values[index] = value << shift
        }
    }

    // Turns the samples of a floating-point block into the bits of single-precision numbers.
    #[Swag.Safety(.Overflow, false)]
    mtd finishFloats(values: [..] s32, count: u64, extension: *BitReader) fail
    {
        let isWhole = .hasExtension
        var crc     = 0xFFFF_FFFF_u32
        for index in count
        {
            let stored = values[index] << .floatShift
            var mantissa:   u32
            var exponent:   u32
            var isNegative: bool
            if not stored
            {
                if isWhole and (.floatFlags & FloatZerosSent) != 0
                {
                    if extension.get(1)
                    {
                        mantissa   = extension.get(23)
                        exponent   = .floatMaxExp >= 25 ? extension.get(8) : 0
                        isNegative = extension.get(1) != 0
                    }
                    else if (.floatFlags & FloatNegZeros) != 0
                    {
                        isNegative = extension.get(1) != 0
                    }
                }
            }
            else
            {
                isNegative = stored < 0
                mantissa   = cast #bit(u32, isNegative ? -stored : stored)
                var scale = .floatMaxExp
                if isWhole and mantissa == 0x100_0000
                {
                    // Infinities and what is not a number.
                    mantissa = extension.get(1) ? extension.get(23) : 0
                    exponent = 255
                }
                else
                {
                    // Only a lossy block goes past the largest sample.
                    while mantissa >= 0x100_0000
                    {
                        mantissa >>= 1
                        scale    += 1
                    }

                    var lost = 0_u32
                    while scale and (mantissa & 0x80_0000) == 0
                    {
                        scale -= 1
                        if not scale
                        {
                            break
                        }

                        mantissa <<= 1
                        lost     += 1
                    }

                    if lost
                    {
                        if (.floatFlags & FloatShiftOnes) != 0 or
                           (isWhole and (.floatFlags & FloatShiftSame) != 0 and extension.get(1) != 0)
                        {
                            mantissa |= (1_u32 << lost) - 1
                        }
                        else if isWhole and (.floatFlags & FloatShiftSent) != 0
                        {
                            mantissa |= extension.get(lost)
                        }
                    }

                    mantissa &= 0x7F_FFFF
                    exponent = cast(u32, Math.min(scale, 254))
                }
            }

            let sign = isNegative ? 1_u32 : 0
            crc = crc * 27 + mantissa * 9 + exponent * 3 + sign
            values[index] = cast #bit(s32, (sign << 31) | (exponent << 23) | mantissa)
        }

        if isWhole and (crc != .extensionCrc or extension.overrun())
        {
            fail InvalidFormatError{"WavPack block does not match the checksum of its extension bits"}
        }
    }

    // Decodes the coded samples of a block into `.samples`.
    #[Swag.Safety(.Overflow, false)]
    mtd decodeBlock(block: *const Block, frames: u32) fail
    {
        var words:     WordReader
        var extension: BitReader
        try .readChunks(block, ref words, ref extension)
        let channels = .isMono ? 1_u32 : 2
        let count    = cast(u64, frames) * channels
        .samples.resize(count)
        let values = .samples.toSlice()
        for index in count
        {
            values[index] = words.next(channels == 2 ? cast(u32, index & 1) : 0)
        }

        if words.isBroken or words.bits.overrun()
        {
            fail InvalidFormatError{"WavPack block ends inside its samples"}
        }

        for index in .termCount
        {
            let term = ref .terms[index]
            if .isMono
            {
                .predictMono(term, values, frames)
            }
            else
            {
                .predictStereo(term, values, frames)
            }
        }

        var crc = 0xFFFF_FFFF_u32
        if .isMono
        {
            for index in count
            {
                crc = crc * 3 + cast #bit(u32, values[index])
            }
        }
        else
        {
            let isJoint = (.flags & FlagJointStereo) != 0
            for index in frames
            {
                let pair = values[cast(u64, index) * 2 to]
                if isJoint
                {
                    pair[1] -= pair[0] >> 1
                    pair[0] += pair[1]
                }

                crc = crc * 9 + cast #bit(u32, pair[0]) * 3 + cast #bit(u32, pair[1])
            }
        }

        if crc != block.header.crc
        {
            fail InvalidFormatError{"WavPack block does not match its checksum"}
        }

        if (.flags & FlagFloat) != 0
        {
            try .finishFloats(values, count, ref extension)
        }
        else
        {
            try .finishIntegers(values, count, ref extension)
        }
    }

    mtd const toFloat32(value: s32, normalizer: f32)->f32
    {
        if (.flags & FlagFloat) != 0
        {
            return finiteSample(cast #bit(f32, value) * normalizer)
        }

        return cast(f32, value) * sampleStep(8 * ((.flags & FlagBytesStored) + 1))
    }

    mtd const toPcm16(value: s32, normalizer: f32)->s16
    {
        if (.flags & FlagFloat) != 0
        {
            let sample = cast #bit(f32, value) * normalizer
            return float32ToPcm16(cast #bit(u32, sample))
        }

        switch .flags & FlagBytesStored
        {
        case 0:  return cast #wrap(s16, value << 8)
        case 1:  return cast #wrap(s16, value)
        case 2:  return cast #wrap(s16, value >> 8)
        default: return cast #wrap(s16, value >> 16)
        }
    }
}

private impl IPacketCodec for Codec
{
    mtd impl canDecode(encoding: SoundFileEncoding)->bool => encoding == .WavPack

    mtd impl initialize(config: [..] const u8, _: u32, channels: u32) fail
    {
        .channels = channels
        .version  = configVersion(config)
    }

    mtd impl reset()
        where ends me {}

    mtd impl decodePacket(destination: [..] u8, packet: [..] const u8)->u64 fail
        where ends .samples
    {
        let output = samplesOf!{s16}(destination)
        let total  = .channels
        var rest   = packet
        var filled: u32
        var frames: u32
        while filled < total
        {
            let block = try takeBlock(ref rest, .version, not filled)
            if (block.header.flags & FlagDsd) != 0
            {
                fail UnsupportedFormatError{"WavPack DSD sound is not supported"}
            }

            if not filled
            {
                frames = block.header.frames
                if destination.count < cast(u64, frames) * total * .base.sampleBytes()
                {
                    fail BadParameterError{"WavPack destination buffer is too small"}
                }
            }
            else if not .version and block.header.frames != frames
            {
                fail InvalidFormatError{"WavPack packet mixes channels of different durations"}
            }

            let channels = block.header.channels()
            if filled + channels > total
            {
                fail InvalidFormatError{"WavPack packet holds more channels than its file"}
            }

            try .decodeBlock(ref block, frames)
            let coded  = .isMono ? 1_u32 : 2
            let values = .samples.toSlice()

            // Floating-point files state the exponent of full scale.
            let isScaled   = .floatNormExp != 127 and .floatNormExp > 0 and .floatNormExp < 254
            let normalizer = isScaled ? cast #bit(f32, cast(u32, 254 - .floatNormExp) << 23) : 1.0_f32
            for channel in channels
            {
                let source = values[channel < coded ? channel : 0 to]
                if .base.writesFloat32()
                {
                    let precise = samplesOf!{f32}(destination)[filled + channel to]
                    for frame in cast(u64, frames)
                    {
                        precise[frame * total] = .toFloat32(source[frame * coded], normalizer)
                    }

                    continue
                }

                let target = output[filled + channel to]
                for frame in cast(u64, frames)
                {
                    target[frame * total] = .toPcm16(source[frame * coded], normalizer)
                }
            }

            filled += channels
        }

        return cast(u64, frames) * total * .base.sampleBytes()
    }
}

func packetCodec()->PacketCodecDesc => describePacketCodec!{Codec}(independentFrames: true, canWriteFloat32: true)
