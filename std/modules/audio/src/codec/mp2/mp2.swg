//! Format: MPEG-1 and MPEG-2 Layer II packet decoder component.
//! Supported: Layer II at every sampling frequency and bit rate of the two versions, mono, dual channel, stereo, and intensity stereo.
//! Not supported: Layer I, free-format streams, multichannel extensions, whose stereo base plays alone, and the CRC the frame header may carry.
//! Role: This file owns frame headers, bit allocation, scalefactors, and requantization. The polyphase filter bank is the one of Layer III.
//
#global namespace Mp2
#global internal

using Core, Core.Errors

const FrameSamples = 1152_u32

private const Subbands = 32_u64

// A frame has three parts of four groups of three samples, each part with its own scalefactors.
private const PartCount     = 3_u64
private const GroupsPerPart = 4_u64
private const GroupSlots    = 3_u64

// Time slots the filter bank takes at once.
private const GranuleSlots   = 18_u64
private const GranuleSamples = GranuleSlots * Subbands

// Bit rates in kilobits per second, by the header's own index, clauses 2.4.2.3 of both standards.
private const BitRates: [2, 15] u32 = [
    [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160],          // MPEG-2
    [0, 32, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384]]     // MPEG-1

// What the four bytes of a frame header say.
struct FrameHeader
{
    sampleRate:   u32
    channels:     u32
    frameBytes:   u64     // Whole frame, header included.
    hasCrc:       bool
    subbandLimit: u64     // Subbands the frame codes. The ones above are silent.
    sharedFrom:   u64     // First subband whose samples both channels share.
    allocation:   [..] const Allocation     // How the subbands state their quantizer.
}

// Reads the four header bytes of a frame, or says why they are not one.
func readHeader(bytes: [..] const u8)->FrameHeader fail
{
    if bytes.count < 4
    {
        fail InvalidFormatError{"MPEG Layer II frame header is truncated"}
    }

    // Layer II has no version 2.5, so the sync word is twelve bits long.
    if bytes[0] != 0xFF or (bytes[1] & 0xF0) != 0xF0
    {
        fail InvalidFormatError{"MPEG Layer II frame has no sync word"}
    }

    if (bytes[1] & 0x06) != 0x04
    {
        fail InvalidFormatError{"MPEG audio frame is not Layer II"}
    }

    let rate = cast(u64, bytes[2] >> 2) & 3
    if rate == 3
    {
        fail InvalidFormatError{"MPEG Layer II frame states the reserved sampling frequency"}
    }

    let bitrateIndex = cast(u64, bytes[2] >> 4)
    if not bitrateIndex
    {
        fail UnsupportedFormatError{"audio decoder does not read free-format MPEG Layer II"}
    }

    if bitrateIndex == 15
    {
        fail InvalidFormatError{"MPEG Layer II frame states the reserved bit rate"}
    }

    let isMpeg1 = (bytes[1] & 0x08) != 0
    let version = isMpeg1 ? 1_u64 : 0
    let kbits   = BitRates[version, bitrateIndex]
    let mode    = bytes[3] >> 6

    var result: #returntype
    result.sampleRate = Mp3.SampleRates[version + 1, rate]
    result.channels   = mode == 3 ? 1 : 2
    result.hasCrc     = (bytes[1] & 1) == 0
    result.frameBytes = cast(u64, 144_000 * kbits / result.sampleRate) + ((bytes[2] >> 1) & 1)

    // The bit rate each channel gets decides how many subbands are worth coding.
    let channelKbits = kbits / result.channels
    if not isMpeg1
    {
        result.allocation   = LowFrequencyAllocation
        result.subbandLimit = 30
    }
    else if channelKbits < 56
    {
        result.allocation   = LowRateAllocation
        result.subbandLimit = result.sampleRate == 32_000 ? 12 : 8
    }
    else
    {
        result.allocation   = HighRateAllocation
        result.subbandLimit = channelKbits >= 96 and result.sampleRate != 48_000 ? 30 : 27
    }

    let sharedFrom = mode == 1 ? (cast(u64, bytes[3] >> 4) & 3) * 4 + 4 : Subbands
    result.sharedFrom = Math.min(sharedFrom, result.subbandLimit)
    return result
}

// Decodes Layer II frames to interleaved PCM16.
#[Swag.ReflectPublic]
struct Codec
{
    // Every registered codec starts with the registry's own header.
    using base: Audio.Codec

    sampleRate: u32
    channels:   u32
    lines:      [2, 2] Mp3.Granule576     // Subband samples of each half frame of each channel.
    output:     Mp3.FrameSamples
    state:      [2] Mp3.ChannelState
}

// One subband of one channel, from the side information of the frame.
private struct Subband
{
    quantizer:    u8     // Entry of the quantizer table, or zero for a silent subband.
    selection:    u8     // Which parts share a scalefactor.
    scalefactors: [PartCount] f32
}

private alias SubbandTable = [32, 2] Subband

impl Codec
{
    mtd resetState()
    {
        for ref state in .state
        {
            state.reset()
        }
    }

    // Decodes the subband samples of a validated frame, then turns them into sound.
    mtd decodeFrame(header: *const FrameHeader, payload: [..] const u8)
    {
        // A damaged frame can ask for more bits than it has. The reader then returns zeros.
        var reader = Mp3.BitReader.create(payload)
        var bands: SubbandTable
        readSideInfo(header, ref reader, ref bands)
        .readSamples(header, ref reader, ref bands)

        for channel in cast(u64, header.channels)
        {
            for half in 2_u64
            {
                Mp3.synthesizeGranule(ref .state[channel], ref .lines[channel, half], ref .output[channel, half * GranuleSamples])
            }
        }
    }

    private mtd readSamples(header: *const FrameHeader, reader: *Mp3.BitReader, bands: *const SubbandTable)
    {
        Memory.clear(ref .lines[0, 0], #sizeof([2, 2] Mp3.Granule576))
        for group in PartCount * GroupsPerPart
        {
            let part = group / GroupsPerPart
            let half = group * GroupSlots / GranuleSlots
            let slot = group * GroupSlots % GranuleSlots
            for band in header.subbandLimit
            {
                let coded = band < header.sharedFrom ? cast(u64, header.channels) : 1
                for channel in coded
                {
                    let source = ref (deref bands)[band, channel]
                    if not source.quantizer
                    {
                        continue
                    }

                    let samples = readGroup(reader, source.quantizer)
                    for index in GroupSlots
                    {
                        .lines[channel, half][band * GranuleSlots + slot + index] = samples[index] * source.scalefactors[part]
                    }

                    // Shared samples keep the level of each channel.
                    if band >= header.sharedFrom and header.channels == 2
                    {
                        let other = ref (deref bands)[band, 1]
                        for index in GroupSlots
                        {
                            .lines[1, half][band * GranuleSlots + slot + index] = samples[index] * other.scalefactors[part]
                        }
                    }
                }
            }
        }
    }
}

private func readSideInfo(header: *const FrameHeader, reader: *Mp3.BitReader, bands: *SubbandTable)
{
    let channels = cast(u64, header.channels)
    var band     = 0_u64
    for run in header.allocation
    {
        let end = Math.min(band + run.subbands, header.subbandLimit)
        while band < end
        {
            for channel in channels
            {
                // Both channels of a shared subband have one quantizer.
                let isShared = channel == 1 and band >= header.sharedFrom
                (deref bands)[band, channel].quantizer = isShared ?
                                                         (deref bands)[band, 0].quantizer :
                                                         run.quantizers[reader.read(run.bits)]
            }

            band += 1
        }
    }

    for at in header.subbandLimit
    {
        for channel in channels where (deref bands)[at, channel].quantizer
        {
            (deref bands)[at, channel].selection = cast(u8, reader.read(2))
        }
    }

    for at in header.subbandLimit
    {
        for channel in channels
        {
            let entry = ref (deref bands)[at, channel]
            if not entry.quantizer
            {
                continue
            }

            // The parts that state no scalefactor repeat one of their neighbors.
            let first = Scalefactors[reader.read(6)]
            var second, third: f32
            switch entry.selection
            {
            case 0:
                second = Scalefactors[reader.read(6)]
                third  = Scalefactors[reader.read(6)]

            case 1:
                second = first
                third  = Scalefactors[reader.read(6)]

            case 2:
                second = first
                third  = first

            default:
                second = Scalefactors[reader.read(6)]
                third  = second
            }

            entry.scalefactors = [first, second, third]
        }
    }
}

// Reads three successive samples of one subband, between minus one and one.
#[Swag.Inline]
private func readGroup(reader: *Mp3.BitReader, quantizer: u8)->[3] f32
{
    let shape = ref Quantizers[quantizer]
    var codes: [3] u32
    if shape.isGrouped
    {
        // The three samples are the digits of one number.
        let code = reader.read(shape.bits)
        codes = [code % shape.levels, code / shape.levels % shape.levels, code / (shape.levels * shape.levels) % shape.levels]
    }
    else
    {
        codes = [reader.read(shape.bits), reader.read(shape.bits), reader.read(shape.bits)]
    }

    // The levels are evenly spaced around zero.
    let step   = 2 / cast(f32, shape.levels)
    let middle = cast(f32, (shape.levels - 1)) / cast(f32, shape.levels)
    return [cast(f32, codes[0]) * step - middle,
            cast(f32, codes[1]) * step - middle,
            cast(f32, codes[2]) * step - middle]
}

impl IPacketCodec for Codec
{
    mtd impl canDecode(encoding: SoundFileEncoding)->bool => encoding == .Mp2

    mtd impl initialize(_: [..] const u8, sampleRateHz, channels: u32) fail
    {
        if channels < 1 or channels > 2
        {
            fail UnsupportedFormatError{"MPEG Layer II carries one or two channels"}
        }

        .sampleRate = sampleRateHz
        .channels   = channels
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
        let header = try readHeader(packet)
        if header.sampleRate != .sampleRate or header.channels != .channels
        {
            fail InvalidFormatError{"MPEG Layer II frame differs from its track sample rate or channel count"}
        }

        if header.frameBytes > packet.count
        {
            fail InvalidFormatError{"MPEG Layer II frame is truncated"}
        }

        let bytes = cast(u64, FrameSamples) * .channels * .base.sampleBytes()
        if destinationSize < bytes
        {
            fail BadParameterError{"MPEG Layer II decoder destination is too small"}
        }

        .decodeFrame(ref header, packet[4 + (header.hasCrc ? 2_u64 : 0) until header.frameBytes])
        if .base.writesFloat32()
        {
            Mp3.writeFloat32(ref .output, .channels, cast([*] f32, destination), FrameSamples)
        }
        else
        {
            Mp3.writePcm16(ref .output, .channels, cast([*] s16, destination), FrameSamples)
        }

        return bytes
    }
}

internal func packetCodec()->PacketCodecDesc => describePacketCodec!{Codec}(canWriteFloat32: true)
