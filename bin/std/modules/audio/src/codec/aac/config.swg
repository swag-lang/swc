//! Format: MPEG-4 audio configurations of AAC streams.
//! Supported: `AudioSpecificConfig` records of AAC Low Complexity, alone or with the explicit signalling of HE-AAC, hierarchical or at the end, 960-sample frames, program configurations, and the HE-AAC tools that only the packets show.
//! Not supported: Other object types, 960-sample frames of HE-AAC, explicit core sample rates, core-coder dependencies, and extension flags.
//! Role: This file reads and writes the configuration, and finds the sound that a stream really decodes to.
//
#global namespace Aac
#global internal

using Core, Core.Errors

private const LowComplexity     = 2_u32
private const SpectralBandCodec = 5_u32
private const ParametricStereo  = 29_u32
private const ExplicitRate      = 15_u32

// Returns the channels of a configuration, or zero for one that is not supported.
//
// The standard gives configuration 7 two pairs in front. Nearly every encoder that writes it means the side and
// back pairs that configuration 12 later named, and it is read so.
func configuredChannels(channelIndex: u32)->u32
{
    switch channelIndex
    {
    case 1, 2, 3, 4, 5, 6: return channelIndex
    case 11:    return 7
    case 7, 12: return 8
    default:    return 0
    }
}

// What a configuration says about an HE-AAC tool.
enum ToolState: u8
{
    Unstated     // The packets decide.
    Absent
    Present
}

// The access units an `AudioSpecificConfig` describes.
struct AudioConfig
{
    rateIndex:        u32
    channelIndex:     u32
    frameSamples:     u32 = FrameSamples
    outputRate:       u32     // Rate the band replication ends at, or zero when it is not stated.
    bandReplication:  ToolState
    parametricStereo: ToolState
    program:          Program     // Elements of a stream whose channel configuration is zero.
}

impl AudioConfig
{
    mtd const coreRate()->u32 => AdtsRates[.rateIndex]

    mtd const coreChannels()->u32 => .channelIndex ? configuredChannels(.channelIndex) : .program.channels

    // Whether both code their channels the same way.
    mtd const matches(other: *const AudioConfig)->bool
    {
        return .rateIndex == other.rateIndex and
               .channelIndex == other.channelIndex and
               .frameSamples == other.frameSamples and
               .program.matches(ref other.program)
    }

    // Returns the coded channel for each one of the output.
    //
    // An access unit has the center, then the pairs from the front to the back, the single back channel, and the
    // low frequency effects. WAVE puts the back before the sides.
    mtd const outputSources()->[MaxChannels] u8
    {
        if not .channelIndex
        {
            return .program.sources
        }

        switch configuredChannels(.channelIndex)
        {
        case 3, 4, 5: return [1, 2, 0, 3, 4, 5, 6, 7]
        case 6:       return [1, 2, 0, 5, 3, 4, 6, 7]
        case 7:       return [1, 2, 0, 6, 5, 3, 4, 7]
        case 8:       return [1, 2, 0, 7, 5, 6, 3, 4]
        default:      return [0, 1, 2, 3, 4, 5, 6, 7]
        }
    }

    // Reads a configuration from the start of a record, table 1.15 of ISO/IEC 14496-3.
    func parse(record: [..] const u8)->AudioConfig fail
    {
        var reader = BitReader.create(record.buffer, record.count)
        var result = try read(ref reader)
        try result.readTrailer(ref reader)
        return result
    }

    // Reads a configuration up to the extension that can follow it in a record of known size.
    func read(reader: *BitReader)->AudioConfig fail
    {
        var result: #returntype
        let start      = reader.left()
        var objectType = reader.get(5)
        let rateIndex  = reader.get(4)
        let isStated   = objectType == SpectralBandCodec or objectType == ParametricStereo
        if not isStated and objectType != LowComplexity
        {
            fail UnsupportedFormatError{"audio decoder reads AAC Low Complexity and HE-AAC only"}
        }

        if rateIndex >= 12
        {
            fail UnsupportedFormatError{"AAC explicit and reserved sample rates are not supported"}
        }

        let channelIndex = reader.get(4)
        if channelIndex and not configuredChannels(channelIndex)
        {
            fail UnsupportedFormatError{"audio decoder supports AAC channel configurations 0 through 7, 11, and 12"}
        }

        result.rateIndex    = rateIndex
        result.channelIndex = channelIndex
        if isStated
        {
            result.bandReplication  = .Present
            result.parametricStereo = objectType == ParametricStereo ? .Present : .Unstated
            result.outputRate       = try readOutputRate(reader)
            objectType              = reader.get(5)
            if objectType != LowComplexity
            {
                fail UnsupportedFormatError{"audio decoder reads AAC Low Complexity and HE-AAC only"}
            }

            try result.checkOutputRate()
        }

        if reader.get1()
        {
            result.frameSamples = ShortFrameSamples
            try result.checkFrameSize()
        }

        if reader.get(2)
        {
            fail UnsupportedFormatError{"AAC core-coder dependencies and extension flags are not supported"}
        }

        if not channelIndex
        {
            result.program = try Program.read(reader, start)
        }

        if reader.overrun
        {
            fail InvalidFormatError{"AAC AudioSpecificConfig is truncated"}
        }

        return result
    }

    // Reads the extension that decoders of the Low Complexity profile alone pass over.
    private mtd readTrailer(reader: *BitReader) fail
    {
        const BandReplicationSync  = 0x2B7_u32
        const ParametricStereoSync = 0x548_u32
        if .bandReplication != .Unstated or
           reader.left() < 16 or
           reader.get(11) != BandReplicationSync or
           reader.get(5) != SpectralBandCodec
        {
            return
        }

        if not reader.get1()
        {
            .bandReplication = .Absent
            return
        }

        .bandReplication = .Present
        .outputRate      = try readOutputRate(reader)
        if reader.overrun
        {
            fail InvalidFormatError{"AAC AudioSpecificConfig is truncated"}
        }

        try .checkOutputRate()
        try .checkFrameSize()
        if reader.left() >= 12 and reader.get(11) == ParametricStereoSync
        {
            .parametricStereo = reader.get1() ? .Present : .Absent
        }
    }

    private func readOutputRate(reader: *BitReader)->u32 fail
    {
        let index = reader.get(4)
        if index == ExplicitRate
        {
            return reader.get(24)
        }

        if index >= 12
        {
            fail UnsupportedFormatError{"AAC explicit and reserved sample rates are not supported"}
        }

        return AdtsRates[index]
    }

    // Band replication keeps the rate of the coded channels or doubles it.
    private mtd const checkOutputRate() fail
    {
        if .outputRate != .coreRate() and .outputRate != 2 * .coreRate()
        {
            fail UnsupportedFormatError{"AAC band replication does not support this sample rate"}
        }
    }

    private mtd const checkFrameSize() fail
    {
        if .bandReplication == .Present and .frameSamples != FrameSamples
        {
            fail UnsupportedFormatError{"960-sample frames of HE-AAC are not supported"}
        }
    }

    // Returns the record that states this configuration.
    mtd const toRecord()->Array!{u8}
    {
        struct Bits
        {
            bytes: Array!{u8}
            used:  u64
        }

        func append(bits: *Bits, value, count: u32)
        {
            for index in count
            {
                if not (bits.used % 8)
                {
                    bits.bytes.add(0)
                }

                deref bits.bytes.backPtr() |= cast(u8, ((value >> (count - 1 - index)) & 1) << (7 - bits.used % 8))
                bits.used += 1
            }
        }

        func appendElements(bits: *Bits, elements: [..] const ChannelElement)
        {
            for element in elements
            {
                if element.kind != BassElement
                {
                    append(bits, element.kind == PairElement ? 1 : 0, 1)
                }

                append(bits, element.tag, 4)
            }
        }

        var bits: Bits
        let isStated = .bandReplication == .Present
        append(ref bits, not isStated ? LowComplexity : .parametricStereo == .Present ? ParametricStereo : SpectralBandCodec, 5)
        append(ref bits, .rateIndex, 4)
        append(ref bits, .channelIndex, 4)
        if isStated
        {
            append(ref bits, ExplicitRate, 4)
            append(ref bits, .outputRate != .coreRate() ? 2 * .coreRate() : .coreRate(), 24)
            append(ref bits, LowComplexity, 5)
        }

        append(ref bits, .frameSamples != FrameSamples ? 1 : 0, 1)
        append(ref bits, 0, 2)
        if not .channelIndex
        {
            append(ref bits, 0, 4)
            append(ref bits, 1, 2)
            append(ref bits, .rateIndex, 4)
            append(ref bits, .program.groups[0], 4)
            append(ref bits, .program.groups[1], 4)
            append(ref bits, .program.groups[2], 4)
            append(ref bits, .program.groups[3], 2)

            // No data, no coupling channels, no mixdown.
            append(ref bits, 0, 3 + 4 + 3)
            appendElements(ref bits, .program.elements[until .program.elementCount])
            append(ref bits, 0, cast(u32, (8 - bits.used % 8) % 8))
            append(ref bits, 0, 8)
        }

        return #move bits.bytes
    }
}

// Finds the sound that the packets of a stream decode to.
//
// Encoders may leave HE-AAC unstated, so that decoders of the Low Complexity profile alone still
// play the coded channels. The packets at the start of the stream then show the tools they use.
// `packets` are read from `source`, and an unreadable one shows nothing.
func streamFormat(record: [..] const u8, isLatm: bool, source: *ByteSource, packets: [..] const SoundPacket)->AacFormat fail
{
    // Packets state parametric stereo after a header only, which they repeat now and then.
    const BandReplicationProbe = 8_u64
    const HeaderProbe          = 8_u64
    const HeaderSearch         = 512_u64

    let config = try AudioConfig.parse(record)
    var result = AacFormat{
        coreSampleRate: config.coreRate(),
        coreChannels: config.coreChannels(),
        sampleRate: config.coreRate(),
        channels: config.coreChannels(),
        packetFrames: config.frameSamples,
        coreFrames: config.frameSamples}
    var usesReplication = config.bandReplication == .Present
    var usesStereo      = config.parametricStereo == .Present and config.coreChannels() == 1
    let mayReplicate    = config.bandReplication == .Unstated and
                          config.frameSamples == FrameSamples and
                          config.coreRate() <= 48_000 and
                          config.coreRate() >= 8_000
    let mayBeStereo = config.parametricStereo == .Unstated and config.coreChannels() == 1
    if mayReplicate or usesReplication and mayBeStereo
    {
        let probe = Memory.new!{AacCodec}()
        defer Memory.delete(probe)
        probe.configureProbe(config)
        var visited = 0_u64
        var headers = 0_u64
        for packet in packets where packet.byteSize
        {
            if visited == (usesReplication ? HeaderSearch : BandReplicationProbe) or headers == HeaderProbe
            {
                break
            }

            visited += 1
            if catch probe.inspect(source, packet, isLatm) orelse false
            {
                headers += 1
            }

            usesReplication = usesReplication or probe.sawReplication
            usesStereo      = mayBeStereo and probe.sawStereo
            if usesStereo or usesReplication and not mayBeStereo
            {
                break
            }
        }
    }

    if usesReplication
    {
        result.usesBandReplication = true
        if config.outputRate != config.coreRate()
        {
            result.sampleRate   = 2 * config.coreRate()
            result.packetFrames = 2 * FrameSamples
        }

        if usesStereo
        {
            result.channels = 2
        }
    }

    return result
}

// Returns the WAVE positions that the program of a configuration states for `channels` decoded channels.
//
// The result is empty when the channel count alone decides them.
func programLayout(record: [..] const u8, channels: u32)->{speakerMask: u32, isUnmapped: bool}
{
    let config = catch AudioConfig.parse(record) orelse {}
    if config.channelIndex or config.program.channels != channels
    {
        return {0, false}
    }

    return {config.program.speakerMask, not config.program.speakerMask}
}

// Returns whether a packet states the parameters of band replication, without which a decoder that
// starts there cannot use the ones of the packets that follow.
func startsReplication(record: [..] const u8, isLatm: bool, source: *ByteSource, packet: SoundPacket)->bool
{
    let config = catch AudioConfig.parse(record) orelse {}
    if not config.coreChannels()
    {
        return true
    }

    let probe = Memory.new!{AacCodec}()
    defer Memory.delete(probe)
    probe.configureProbe(config)
    return catch probe.inspect(source, packet, isLatm) orelse false
}
