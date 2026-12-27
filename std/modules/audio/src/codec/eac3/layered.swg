//! Format: Dolby Digital Plus (E-AC-3) sound made of several substreams.
//! Supported: An independent AC-3 or E-AC-3 frame, alone or followed by the dependent substreams that replace and add channels, through eight channels with a WAVE position.
//! Not supported: Channels without a WAVE position, such as wide and direct surround ones, whose substream is left out.
//! Role: This file finds the substreams of a packet, which can hold several short frames one after the other, decodes each with its own state, and puts their channels in WAVE order.
//
#global namespace Dolby
#global internal

using Core, Core.Errors

// Packets at the start of a sound that are searched for dependent substreams.
const ProbedPackets = 8_u64

// Output channels of a layered sound.
const MaxLayeredChannels = 8_u32

// Substreams that one independent frame can have.
private const MaxLayers = 8_u32

// WAVE positions of the bits of a channel map, table E2.5, from the highest one. A pair of positions stands
// for two channels, and zero for channels that WAVE does not place.
private const MapSpeakers: [16] [2] u32 = [
    [0x0001, 0],          // Left.
    [0x0004, 0],          // Center.
    [0x0002, 0],          // Right.
    [0x0200, 0],          // Left surround.
    [0x0400, 0],          // Right surround.
    [0x0040, 0x0080],     // Left and right of center.
    [0x0010, 0x0020],     // Left and right rear surround.
    [0x0100, 0],          // Center surround.
    [0x0800, 0],          // Top surround.
    [0, 0],               // Left and right surround direct.
    [0, 0],               // Left and right wide.
    [0x1000, 0x4000],     // Left and right vertical height.
    [0x2000, 0],          // Center vertical height.
    [0, 0],               // Left and right top surround.
    [0, 0],               // Second low frequency effects.
    [0x0008, 0]]          // Low frequency effects.

// One substream of a packet.
struct Substream
{
    offset:   u64
    byteSize: u64
    channels: u32
    speakers: [MaxChannels] u32     // WAVE position of each channel, in the order the decoder writes them.
}

// The substreams that make one sound together.
struct AccessUnit
{
    core:        Substream
    isEnhanced:  bool     // The core is an E-AC-3 frame.
    layers:      [MaxLayers] Substream
    layerCount:  u32
    sampleRate:  u32
    frames:      u32
    channels:    u32     // Channels of all the substreams, each position counted once.
    offset:      u64     // Where it is in its packet.
    byteSize:    u64
    speakerMask: u32
}

// Returns whether a frame of the first programme starts here, in E-AC-3 or in AC-3.
private func isMainFrame(bytes: [..] const u8)->bool
    => bytes.count >= 7 and
       bytes[0] == 0x0B and
       bytes[1] == 0x77 and
       (bytes[5] >> 3 <= 10 or (bytes[2] >> 6 != 1 and (bytes[2] & 0x38) == 0))

private func isDependentFrame(bytes: [..] const u8)->bool
    => bytes.count >= 6 and
       bytes[0] == 0x0B and
       bytes[1] == 0x77 and
       bytes[5] >> 3 > 10 and
       bytes[2] >> 6 == 1

// Side and back speakers of the left and the right. A sound with one of the two pairs calls it the back one
// in WAVE, while the surround channels of the format are at the sides.
private const SideSpeakers    = 0x0600_u32
private const BackSpeakers    = 0x0030_u32
private const SideToBackShift = 5_u32

private func besideListener(speaker: u32)->u32
    => speaker & BackSpeakers ? speaker << SideToBackShift : speaker

// Returns the place of a speaker in a sound that has the speakers of `mask`, or zero.
private func placeIn(mask, speaker: u32)->u32
{
    if mask & speaker
    {
        return speaker
    }

    return speaker & SideSpeakers and not (mask & SideSpeakers) ? mask & (speaker >> SideToBackShift) : 0
}

private impl Substream
{
    // Places the channels in the order that WAVE gives the ones of a coding mode.
    func create(offset: u64, info: FrameInfo)->Substream
    {
        var result = Substream{offset: offset, byteSize: info.frameBytes, channels: info.channels}
        var mask   = info.speakerMask
        for channel in result.channels
        {
            result.speakers[channel] = besideListener(mask & ~(mask - 1))
            mask &= mask - 1
        }

        return result
    }

    // Reads a dependent frame. The channels of its map come in the order of the coded ones.
    //
    // Fails when a channel has no position.
    func createDependent(offset: u64, frame: [..] const u8)->Substream fail
    {
        let info   = try eac3FrameInfo(frame)
        var result = create(offset, info)
        let map    = try eac3ChannelMap(frame)
        if not map
        {
            return result
        }

        var coded: [MaxChannels] u32
        var codedCount = 0_u32
        for position in 16_u32 where map & (0x8000_u32 >> position)
        {
            for speaker in MapSpeakers[position]
            {
                if speaker and codedCount < MaxChannels
                {
                    coded[codedCount] = speaker
                }

                codedCount += speaker ? 1 : 0
            }

            if not MapSpeakers[position][0]
            {
                fail UnsupportedFormatError{"E-AC-3 dependent substream has a channel without a speaker position"}
            }
        }

        if codedCount != info.channels
        {
            fail InvalidFormatError{"E-AC-3 channel map does not match the channels of its substream"}
        }

        let acmod = cast(u32, (frame[4] >> 1) & 7)
        let lfe   = (frame[4] & 1) != 0
        for channel in codedCount
        {
            let source = dolbySourceChannel(channel, acmod, codedCount - (lfe ? 1 : 0), lfe)
            result.speakers[channel] = coded[source]
        }

        return result
    }

    mtd const speakerMask()->u32
    {
        var result = 0_u32
        for channel in .channels
        {
            result |= .speakers[channel]
        }

        return result
    }
}

impl AccessUnit
{
    // Finds the substreams of a packet that starts with an independent frame.
    //
    // A dependent substream that cannot take part is left out, and the sound of the others plays without it.
    func read(packet: [..] const u8)->AccessUnit fail
    {
        if packet.count < 7
        {
            fail InvalidFormatError{"E-AC-3 packet is truncated"}
        }

        var result: #returntype
        result.isEnhanced = packet[5] >> 3 > 10
        let core = result.isEnhanced ? try eac3FrameInfo(packet) : try ac3FrameInfo(packet)
        if core.frameBytes > packet.count
        {
            fail InvalidFormatError{"E-AC-3 packet size does not match its sync-frame header"}
        }

        result.core        = Substream.create(0, core)
        result.sampleRate  = core.sampleRate
        result.frames      = core.frames
        result.speakerMask = result.core.speakerMask()

        var offset = core.frameBytes
        while offset < packet.count and isDependentFrame(packet[offset until])
        {
            let rest = packet[offset until]
            let info = catch eac3FrameInfo(rest) { break }
            if info.frameBytes > rest.count
            {
                break
            }

            let layer = catch Substream.createDependent(offset, rest[until info.frameBytes]) orelse Substream{}
            let mask  = result.speakerMask | layer.speakerMask()
            if layer.channels and
               result.layerCount < MaxLayers and
               info.sampleRate == result.sampleRate and
               info.frames == result.frames and
               Swag.countOnes(mask) <= MaxLayeredChannels
            {
                result.layers[result.layerCount] = layer
                result.layerCount  += 1
                result.speakerMask = mask
            }

            offset += info.frameBytes
        }

        result.byteSize = offset
        result.channels = Swag.countOnes(result.speakerMask)
        if not (result.speakerMask & BackSpeakers)
        {
            let sides = result.speakerMask & SideSpeakers
            result.speakerMask = result.speakerMask - sides + (sides >> SideToBackShift)
        }

        return result
    }

    // Finds the unit after this one in the same packet, past the frames of another programme. A container can
    // put the short frames that last as long as one of six blocks together.
    //
    // Returns false when no complete one is left.
    mtd next(packet: [..] const u8)->bool
    {
        var offset = .offset + .byteSize
        while offset < packet.count
        {
            let rest = packet[offset until]
            if isMainFrame(rest)
            {
                deref me = catch read(rest) { return false }
                .offset  = offset
                return true
            }

            let other = catch eac3FrameInfo(rest) { return false }
            if not other.frameBytes
            {
                return false
            }

            offset += other.frameBytes
        }

        return false
    }

    // Finds a packet with dependent substreams among the first ones of a sound.
    //
    // Without any, returns the first packet that can be read, whose core plays alone.
    func findLayered(source: *ByteSource, packets: [..] const SoundPacket)->AccessUnit
    {
        var result: #returntype
        const MaxPacketBytes = 64 * 1024_u32
        for packet in packets[until Math.min(ProbedPackets, packets.count)] where packet.byteSize <= MaxPacketBytes
        {
            catch source.seek(packet.sourceOffset) { continue }
            let bytes = catch source.peek(packet.byteSize) { continue }
            let unit  = catch read(bytes[until packet.byteSize]) { continue }
            if unit.layerCount
            {
                return unit
            }

            if not result.channels
            {
                result = unit
            }
        }

        return result
    }
}

// Returns the decoder configuration of a sound whose dependent substreams play: its speaker mask.
func layeredConfig(speakerMask: u32)->Array!{u8}
{
    var result: #returntype
    for index in #sizeof(u32)
    {
        result.add(Math.byteAt(speakerMask, index))
    }

    return result
}

// Decodes the packets of an E-AC-3 sound: the frame of its first programme, then any dependent ones.
//
// Without a configuration, only the core plays. Its sound is complete.
#[Swag.ReflectPublic]
private struct Eac3PacketCodec
{
    using base: Codec

    sampleRate:  u32
    channels:    u32
    core:        Eac3Decoder
    legacyCore:  Array!{Ac3DecodePipeline}     // Decoder of a core in AC-3, once there is one.
    dependents:  Array!{Eac3Decoder}           // Decoders of the layers, once there are some.
    speakerMask: u32                           // Positions of the output channels when the layers play.
    scratch:     Array!{f32}                   // Sound of one substream.
}

private impl Eac3PacketCodec
{
    mtd decodeCore!{T}(unit: *const AccessUnit, packet: [..] const u8, destination: [*] T) fail
    {
        let frame = packet[until unit.core.byteSize]
        if unit.isEnhanced
        {
            .core.configure(.sampleRate, unit.core.channels)
            try .core.decode(frame, destination)
            return
        }

        if .legacyCore.isEmpty()
        {
            .legacyCore.emplaceInitAddress().initialize(.sampleRate, unit.core.channels)
        }

        try .legacyCore[0].decode(frame, destination)
    }

    // Puts the channels of `substream` from the scratch buffer at their place in the output.
    mtd place!{T}(substream: Substream, frames: u32, destination: [*] T)
    {
        for channel in substream.channels
        {
            let speaker = placeIn(.speakerMask, substream.speakers[channel])
            if not speaker
            {
                continue
            }

            var target = destination + Swag.countOnes(.speakerMask & (speaker - 1))
            var source = cast([*] const T, .scratch.storage()) + channel
            for frames
            {
                target[0] = source[0]
                target    += .channels
                source    += substream.channels
            }
        }
    }

    // Decodes a packet whose dependent substreams add to the core.
    //
    // The channels that only they carry stay silent when they are missing or damaged, and the core still
    // plays in its own ones.
    mtd decodeLayers!{T}(unit: *const AccessUnit, packet: [..] const u8, destination: [*] T) fail
    {
        .scratch.resize(cast(u64, unit.frames) * MaxChannels)
        Memory.clear(destination, cast(u64, unit.frames) * .channels * #sizeof(T))
        try .decodeCore(unit, packet, cast([*] T, .scratch.storage()))
        .place(unit.core, unit.frames, destination)
        if .dependents.count < unit.layerCount
        {
            .dependents.resize(unit.layerCount)
        }

        for index in unit.layerCount
        {
            let layer = unit.layers[index]
            let state = ref .dependents[index]
            state.configure(.sampleRate, layer.channels)
            catch state.decode(packet[layer.offset until layer.offset + layer.byteSize], cast([*] T, .scratch.storage()))
            {
                state.resetState()
                continue
            }

            .place(layer, unit.frames, destination)
        }
    }

    // Decodes the unit that `bytes` starts with.
    mtd decodeUnit!{T}(unit: *const AccessUnit, bytes: [..] const u8, output: [*] T) fail
    {
        if unit.sampleRate != .sampleRate
        {
            fail InvalidFormatError{"E-AC-3 packet sample rate differs from its container track"}
        }

        if .speakerMask
        {
            try .decodeLayers(unit, bytes, output)
        }
        else if unit.core.channels == .channels
        {
            try .decodeCore(unit, bytes, output)
        }
        else
        {
            fail InvalidFormatError{"E-AC-3 packet channel layout differs from its container track"}
        }
    }
}

impl IPacketCodec for Eac3PacketCodec
{
    mtd impl canDecode(encoding: SoundFileEncoding)->bool => encoding == .Eac3

    mtd impl initialize(config: [..] const u8, sampleRateHz, channels: u32) fail
    {
        if not sampleRateHz or not channels or channels > MaxLayeredChannels
        {
            fail BadParameterError{"E-AC-3 audio needs one to eight channels and a non-zero sample rate"}
        }

        .sampleRate  = sampleRateHz
        .channels    = channels
        .speakerMask = config.count == #sizeof(u32) ? Math.readLittleEndian!{u32}(config, 0) : 0
        if .speakerMask ? Swag.countOnes(.speakerMask) != channels : channels > MaxChannels
        {
            fail BadParameterError{"E-AC-3 configuration does not match the channel count"}
        }

        .reset()
    }

    mtd impl reset()
    {
        .core.resetState()
        .legacyCore.clear()
        .dependents.clear()
    }

    mtd impl decodePacket(target: [..] u8, packet: [..] const u8)->u64 fail
    {
        let destination: [*] void = target.buffer
        let destinationSize = target.count
        var unit    = try AccessUnit.read(packet)
        var written = 0_u64
        while true
        {
            let size = cast(u64, unit.frames) * .channels * .base.sampleBytes()
            if size > destinationSize - written
            {
                fail BadParameterError{"E-AC-3 destination buffer is too small"}
            }

            let output = cast([*] u8, destination) + written
            if .base.writesFloat32()
            {
                try .decodeUnit(ref unit, packet[unit.offset until], cast([*] f32, output))
            }
            else
            {
                try .decodeUnit(ref unit, packet[unit.offset until], cast([*] s16, output))
            }

            written += size
            if not unit.next(packet)
            {
                break
            }
        }

        return written
    }
}

func eac3PacketCodec()->PacketCodecDesc => describePacketCodec!{Eac3PacketCodec}(canWriteFloat32: true)
