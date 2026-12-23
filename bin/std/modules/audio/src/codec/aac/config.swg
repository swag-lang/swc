//! Format: MPEG-4 audio configurations of AAC streams.
//! Supported: `AudioSpecificConfig` records of AAC Low Complexity, alone or with the explicit signalling of HE-AAC, hierarchical or at the end, and the HE-AAC tools that only the packets show.
//! Not supported: Other object types, 960-sample frames, explicit core sample rates, core-coder dependencies, and extension flags.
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
    outputRate:       u32     // Rate the band replication ends at, or zero when it is not stated.
    bandReplication:  ToolState
    parametricStereo: ToolState
}

impl AudioConfig
{
    mtd const coreRate()->u32 => AdtsRates[.rateIndex]

    mtd const coreChannels()->u32 => configuredChannels(.channelIndex)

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
        if not configuredChannels(channelIndex)
        {
            fail UnsupportedFormatError{"audio decoder supports AAC channel configurations 1 through 7, 11, and 12"}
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

        if reader.get(3)
        {
            fail UnsupportedFormatError{"AAC 960-sample frames, core-coder dependencies, and extension flags are not supported"}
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

    // Returns the record that states this configuration.
    mtd const toRecord()->Array!{u8}
    {
        func append(bits: *u64, used: *u32, value, count: u32)
        {
            deref used += count
            deref bits |= cast(u64, value) << (64 - deref used)
        }

        var bits: u64
        var used: u32
        let isStated = .bandReplication == .Present
        if isStated
        {
            let isDoubled = .outputRate != .coreRate()
            append(ref bits, ref used, .parametricStereo == .Present ? ParametricStereo : SpectralBandCodec, 5)
            append(ref bits, ref used, .rateIndex, 4)
            append(ref bits, ref used, .channelIndex, 4)
            append(ref bits, ref used, ExplicitRate, 4)
            append(ref bits, ref used, isDoubled ? 2 * .coreRate() : .coreRate(), 24)
            append(ref bits, ref used, LowComplexity, 5)
        }
        else
        {
            append(ref bits, ref used, LowComplexity, 5)
            append(ref bits, ref used, .rateIndex, 4)
            append(ref bits, ref used, .channelIndex, 4)
        }

        append(ref bits, ref used, 0, 3)
        var result: #returntype
        for index in (used + 7) / 8
        {
            result.add(cast(u8, (bits >> (56 - 8 * index)) & 0xFF))
        }

        return result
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
        packetFrames: FrameSamples}
    var usesReplication = config.bandReplication == .Present
    var usesStereo      = config.parametricStereo == .Present and config.coreChannels() == 1
    let mayReplicate    = config.bandReplication == .Unstated and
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

// Returns whether a packet states the parameters of band replication, without which a decoder that
// starts there cannot use the ones of the packets that follow.
func startsReplication(record: [..] const u8, isLatm: bool, source: *ByteSource, packet: SoundPacket)->bool
{
    let config = catch AudioConfig.parse(record) orelse {}
    if not config.channelIndex
    {
        return true
    }

    let probe = Memory.new!{AacCodec}()
    defer Memory.delete(probe)
    probe.configureProbe(config)
    return catch probe.inspect(source, packet, isLatm) orelse false
}
