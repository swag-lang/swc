//! Format: WAVE and QuickTime ADPCM block decoder component.
//! Supported: Microsoft ADPCM and IMA ADPCM blocks of one or two channels at four bits a sample, the coefficient table a Microsoft `fmt ` chunk carries, a shortened final block, and packets of consecutive QuickTime IMA blocks.
//! Not supported: IMA ADPCM at two, three, or five bits a sample, more than two channels, and other WAVE compression tags.
//! Role: This file owns ADPCM block syntax, predictor adaptation, and PCM output.
//
#global namespace Adpcm

using Core, Core.Errors

internal const MaxChannels = 2_u32

// Bytes every Microsoft ADPCM block spends on one channel: the predictor choice, the initial
// step, and the two seed samples.
private const MsHeaderBytes = 7_u64

// Bytes every IMA ADPCM block spends on one channel: the seed sample and the step index.
private const ImaHeaderBytes = 4_u64

// QuickTime stores 64 samples of one channel behind a two-byte seed, a block for each channel.
internal const ImaQtBlockBytes   = 34_u64
internal const ImaQtBlockSamples = 64_u64

// IMA nibbles are grouped four bytes a channel, eight samples a group.
private const ImaGroupBytes   = 4_u64
private const ImaGroupSamples = 8_u64

// The step scaling every Microsoft ADPCM nibble applies, indexed by the nibble itself.
private const MsAdaptation: [16] s32 = [230, 230, 230, 230, 307, 409, 512, 614, 768, 614, 512, 409, 307, 230, 230, 230]

// The seven predictor pairs the Microsoft format defines, in the 8.8 fixed point the `fmt `
// chunk carries them in. A file may state its own table; this is what it states by default.
private const MsCoefficients: [14] s32 = [
    256, 0,
    512, -256,
    0, 0,
    192, 64,
    240, 0,
    460, -208,
    392, -232]

// The IMA step table and the index adjustment every nibble applies, indexed by the nibble.
private const ImaSteps: [89] s32 = [
    7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31,
    34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88, 97, 107, 118, 130, 143,
    157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449, 494, 544, 598, 658,
    724, 796, 876, 963, 1_060, 1_166, 1_282, 1_411, 1_552, 1_707, 1_878, 2_066, 2_272, 2_499, 2_749, 3_024,
    3_327, 3_660, 4_026, 4_428, 4_871, 5_358, 5_894, 6_484, 7_132, 7_845, 8_630, 9_493, 10_442, 11_487, 12_635, 13_899,
    15_289, 16_818, 18_500, 20_350, 22_385, 24_623, 27_086, 29_794, 32_767]
private const ImaIndexSteps: [16] s32 = [-1, -1, -1, -1, 2, 4, 6, 8, -1, -1, -1, -1, 2, 4, 6, 8]

// Returns the number of sample frames a block of `blockBytes` decodes to, or zero for a block
// too short to hold its header.
//
// The count follows from the block's size alone, as FFmpeg computes it, so a file whose `fmt `
// chunk states a different samples-per-block value still decodes every nibble it carries, and a
// final block cut short by the writer decodes to what it holds.
internal func blockFrameCount(encoding: SoundFileEncoding, channels: u32, blockBytes: u64)->u64
{
    let channelCount = cast(u64, channels)
    switch encoding
    {
    case .AdpcmMs:
        if blockBytes < MsHeaderBytes * channelCount
        {
            return 0
        }

        return 2 + (blockBytes - MsHeaderBytes * channelCount) * 2 / channelCount

    case .AdpcmIma:
        if blockBytes < ImaHeaderBytes * channelCount
        {
            return 0
        }

        let payloadBytes      = blockBytes - ImaHeaderBytes * channelCount
        let completeGroups    = payloadBytes / (ImaGroupBytes * channelCount)
        let partialMonoFrames = channels == 1 ? payloadBytes % ImaGroupBytes * 2 : 0
        return 1 + completeGroups * ImaGroupSamples + partialMonoFrames

    case .AdpcmImaQt:
        return blockBytes / (ImaQtBlockBytes * channelCount) * ImaQtBlockSamples

    default:
        return 0
    }
}

private func readS16(bytes: [..] const u8, offset: u64)->s32
{
    let low  = bytes[offset]
    let high = bytes[offset + 1]
    let raw  = Math.make16(high, low)
    return cast(s32, cast #bit (s16, raw))
}

// The adaptive state of one Microsoft ADPCM channel inside a block.
private struct MsChannel
{
    previousCoefficient: s32
    olderCoefficient:    s32
    delta:               s32
    previousSample:      s32
    olderSample:         s32
}

private impl MsChannel
{
    // Reconstructs one sample from its nibble and adapts the step for the next one.
    //
    // The predictor divides toward zero, as the reference decoders do; a floor would differ by
    // one on negative products and the error would then feed every following sample.
    mtd expand(nibble: u32)->s16
    {
        let signedNibble = nibble & 8 ? cast(s32, nibble) - 16 : cast(s32, nibble)
        var predicted    = (cast(s64, .previousSample) * .previousCoefficient +
                            cast(s64, .olderSample) * .olderCoefficient) / 256
        predicted       += cast(s64, signedNibble) * .delta
        .olderSample    = .previousSample
        .previousSample = cast(s32, Math.clamp(predicted, -32_768_s64, 32_767_s64))

        // Adapt the next step after publishing the reconstructed sample.
        .delta = (MsAdaptation[nibble] * .delta) >> 8
        if .delta < 16
        {
            .delta = 16
        }
        else if .delta > Swag.S32.Max / 768
        {
            .delta = Swag.S32.Max / 768
        }

        return cast(s16, .previousSample)
    }
}

// The adaptive state of one IMA ADPCM channel inside a block.
private struct ImaChannel
{
    predictor: s32
    stepIndex: s32
}

private impl ImaChannel
{
    // Reconstructs one sample from its nibble and adapts the step for the next one.
    //
    // The difference is the reference implementation's sum of shifted step terms, not the
    // product `(2n + 1) * step / 8` some decoders use: the two round differently in the last
    // bit, and the sum is what the format's reference decoder and FFmpeg produce for WAVE.
    mtd expand(nibble: u32)->s16
    {
        let step       = ImaSteps[.stepIndex]
        var difference = step >> 3
        if nibble & 4
        {
            difference += step
        }

        if nibble & 2
        {
            difference += step >> 1
        }

        if nibble & 1
        {
            difference += step >> 2
        }

        let nextPredictor = nibble & 8 ? .predictor - difference : .predictor + difference
        .predictor = Math.clamp(nextPredictor, -32_768, 32_767)
        .stepIndex = Math.clamp(.stepIndex + ImaIndexSteps[nibble], 0, 88)
        return cast(s16, .predictor)
    }
}

// Decodes the ADPCM blocks a WAVE file indexes, one complete block per call.
//
// Every WAVE block restarts its predictors from the header it carries, so the codec keeps no state
// between calls beyond the coefficient table the container declared. A QuickTime block only states
// the high bits of its seed, and continues the previous block when both agree.
private struct Codec
{
    // Every registered codec starts with the registry's own header: a voice destroys one through
    // this, reading back the concrete type and the allocator the instance was made with.
    using base: Audio.Codec

    channels:     u32
    coefficients: Array!{s32}     // Microsoft predictor pairs, first then second coefficient of each.
    quickTime:    [MaxChannels] ImaChannel     // State the last QuickTime block ended on.
}

private impl Codec
{
    // Reads the predictor table a Microsoft `fmt ` chunk carries after its samples-per-block
    // field, or installs the format's own seven pairs when the chunk carries none.
    mtd readCoefficients(config: [..] const u8)
    {
        .coefficients.clear()
        if config.count >= 4
        {
            let count = cast(u64, config[2]) | (cast(u64, config[3]) << 8)
            if count and config.count >= 4 + count * 4
            {
                for index in count * 2
                {
                    .coefficients.add(readS16(config, 4 + index * 2))
                }

                return
            }
        }

        .coefficients.add(MsCoefficients)
    }

    mtd decodeMs(destination: [*] s16, packet: [..] const u8, frames: u64) fail
    {
        let channelCount = cast(u64, .channels)
        var states: [MaxChannels] MsChannel
        for channel in channelCount
        {
            let choice = cast(u64, packet[channel])
            if choice * 2 + 1 >= .coefficients.count
            {
                fail InvalidFormatError{"Microsoft ADPCM block selects a predictor outside its table"}
            }

            with let state = ref states[channel]
            {
                .previousCoefficient = me.coefficients[choice * 2]
                .olderCoefficient    = me.coefficients[choice * 2 + 1]
                .delta               = readS16(packet, channelCount + channel * 2)
                .previousSample      = readS16(packet, channelCount * 3 + channel * 2)
                .olderSample         = readS16(packet, channelCount * 5 + channel * 2)
            }
        }

        // The seed samples are output oldest first, then every byte carries one nibble for the
        // first channel and one for the last, which are the same channel in mono.
        for channel in channelCount
        {
            destination[channel] = cast(s16, states[channel].olderSample)
            destination[channelCount + channel] = cast(s16, states[channel].previousSample)
        }

        var writtenSamples = 2 * channelCount
        var offset         = MsHeaderBytes * channelCount
        let totalSamples   = frames * channelCount
        while writtenSamples < totalSamples
        {
            let byte = cast(u32, packet[offset])
            destination[writtenSamples]     = states[0].expand(byte >> 4)
            destination[writtenSamples + 1] = states[channelCount - 1].expand(byte & 15)
            writtenSamples                  += 2
            offset                          += 1
        }
    }

    mtd decodeIma(destination: [*] s16, packet: [..] const u8, frames: u64) fail
    {
        let channelCount = cast(u64, .channels)
        var states: [MaxChannels] ImaChannel
        for channel in channelCount
        {
            let headerOffset = channel * ImaHeaderBytes
            states[channel].predictor = readS16(packet, headerOffset)
            states[channel].stepIndex = cast(s32, packet[headerOffset + 2])
            if states[channel].stepIndex > 88
            {
                fail InvalidFormatError{"IMA ADPCM block states a step index outside its table"}
            }

            destination[channel] = cast(s16, states[channel].predictor)
        }

        // After the seed sample, full groups contain four bytes per channel. Mono also permits
        // a shortened final group, whose available bytes each carry two more samples.
        var offset = ImaHeaderBytes * channelCount
        var frame  = 1_u64
        while offset + ImaGroupBytes * channelCount <= packet.count
        {
            for channel in channelCount
            {
                for index in ImaGroupBytes
                {
                    let byte       = cast(u32, packet[offset])
                    let firstFrame = frame + index * 2
                    destination[firstFrame * channelCount + channel]       = states[channel].expand(byte & 15)
                    destination[(firstFrame + 1) * channelCount + channel] = states[channel].expand(byte >> 4)
                    offset += 1
                }
            }

            frame += ImaGroupSamples
        }

        if channelCount == 1
        {
            while offset < packet.count
            {
                let byte = cast(u32, packet[offset])
                destination[frame] = states[0].expand(byte & 15)
                frame += 1
                if frame < frames
                {
                    destination[frame] = states[0].expand(byte >> 4)
                    frame += 1
                }

                offset += 1
            }
        }
    }
}

private impl Codec
{
    // Decodes consecutive QuickTime blocks, one for each channel in turn.
    mtd decodeImaQt(destination: [*] s16, packet: [..] const u8, frames: u64) fail
    {
        for block in frames / ImaQtBlockSamples * .channels
        {
            let bytes   = packet[block * ImaQtBlockBytes until (block + 1) * ImaQtBlockBytes]
            let channel = block % .channels
            let state   = ref .quickTime[channel]
            let word    = Math.make16(bytes[0], bytes[1])
            let index   = cast(s32, word & 0x7F)
            let seed    = cast(s32, cast #bit(s16, cast(u16, word & 0xFF80)))
            if index > 88
            {
                fail InvalidFormatError{"QuickTime ADPCM block states an invalid step"}
            }

            // The seed drops the low bits of the predictor the encoder went on with.
            if state.stepIndex != index or Math.abs(seed - state.predictor) > 0x7F
            {
                state.predictor = seed
                state.stepIndex = index
            }

            let target = destination + block / .channels * ImaQtBlockSamples * .channels + channel
            for byte, at in bytes[2 until]
            {
                target[2 * at * .channels]       = state.expand(cast(u32, byte & 15))
                target[(2 * at + 1) * .channels] = state.expand(cast(u32, byte >> 4))
            }
        }
    }
}

impl IPacketCodec for Codec
{
    mtd impl canDecode(encoding: SoundFileEncoding)->bool => encoding == .AdpcmMs or encoding == .AdpcmIma or encoding == .AdpcmImaQt

    mtd impl initialize(config: [..] const u8, sampleRateHz, channels: u32) fail
    {
        if not sampleRateHz or not channels or channels > MaxChannels
        {
            fail BadParameterError{"ADPCM audio needs one or two channels and a non-zero sample rate"}
        }

        .channels = channels
        .reset()
        if .sourceEncoding == .AdpcmMs
        {
            .readCoefficients(config)
        }
    }

    mtd impl reset()
    {
        for ref state in .quickTime
        {
            deref state = {}
        }
    }

    mtd impl decodePacket(destination: [*] void, destinationSize: u64, packet: [..] const u8)->u64 fail
    {
        let frames = blockFrameCount(.sourceEncoding, .channels, packet.count)
        if not frames
        {
            fail InvalidFormatError{"ADPCM block is shorter than its header"}
        }

        let producedBytes = frames * .channels * #sizeof(s16)
        if destinationSize < producedBytes
        {
            fail BadParameterError{"ADPCM destination buffer is too small"}
        }

        let samples = cast([*] s16, destination)
        if .sourceEncoding == .AdpcmMs
        {
            try .decodeMs(samples, packet, frames)
        }
        else if .sourceEncoding == .AdpcmImaQt
        {
            try .decodeImaQt(samples, packet, frames)
        }
        else
        {
            try .decodeIma(samples, packet, frames)
        }

        return producedBytes
    }
}

internal func packetCodec()->PacketCodecDesc => describePacketCodec!{Codec}()
