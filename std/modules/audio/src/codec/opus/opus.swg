//! Format: Opus audio decoder.
//! Supported: RFC 6716 packets with every frame-packing code, the SILK, CELT, and hybrid modes at every bandwidth and frame size, mono and stereo streams on mono or stereo output, multistream packets of one to eight channels with the Vorbis channel order (mapping family 1) or none (family 255), redundant transition frames, the output gain of the Ogg header, packets handed over raw or inside runs of Ogg pages, and the trimming the Ogg granule positions ask for.
//! Not supported: Packet-loss concealment, so an empty frame plays as silence and a mode switch coded without redundancy joins its neighbours without a concealed crossfade; and ambisonic channel mappings.
//! Role: This file owns Opus packet syntax, mode dispatch and mixing, and PCM output.
//
#global #[Swag.StrictSafety]
#global namespace Opus

using Core, Core.Errors, Core.Math

// Every Opus decoder produces 48 kHz output, whatever rate the stream was encoded from.
internal const OutputRate = 48_000_u32

// The most a packet may play, RFC 6716 clause 3.2.
private const MaxPacketFrames    = 5_760_u64
private const MaxFrameBytes      = 1275_u32
private const MaxFramesPerPacket = 48_u32

private const ModeSilk             = 1_u32
private const ModeHybrid           = 2_u32
private const ModeCelt             = 3_u32
private const BandwidthNarrow      = 1_u32
private const BandwidthMedium      = 2_u32
private const BandwidthWide        = 3_u32
private const BandwidthSuperWide   = 4_u32
private const BandwidthFull        = 5_u32
private const Frame20Ms            = 960_u32
private const Frame5Ms             = 240_u32
private const Frame2Ms5            = 120_u32
private const SilenceFrame: [2] u8 = [0xFF, 0xFF]

// Returns one Opus frame's 48 kHz sample count from its configuration.
private func frameSampleCount(config: u32)->u32
{
    if config < 12
    {
        switch config & 3
        {
        case 0:  return 480
        case 1:  return 960
        case 2:  return 1_920
        default: return 2_880
        }
    }

    if config < 16
    {
        return 480_u32 << (config & 1)
    }

    return 120_u32 << (config & 3)
}

// Returns the number of 48 kHz sample frames a packet plays, or zero for an invalid packet.
//
// The count follows from the table of contents alone, so an index can be built without decoding.
internal func packetFrames(packet: [..] const u8)->u64
{
    if not packet.count
    {
        return 0
    }

    let toc    = cast(u32, packet[0])
    let config = toc >> 3
    let code   = toc & 3

    // Frame sizes in 48 kHz samples: 2.5, 5, 10, 20, 40, and 60 ms.
    let frameSize = cast(u64, frameSampleCount(config))

    var frames = 1_u64
    if code == 1 or code == 2
    {
        frames = 2
    }
    else if code == 3
    {
        if packet.count < 2
        {
            return 0
        }

        frames = cast(u64, packet[1]) & 63
        if not frames
        {
            return 0
        }
    }

    let total = frames * frameSize
    return total <= MaxPacketFrames ? total : 0
}

// What the table of contents byte says about every frame of a packet.
private struct FrameInfo
{
    mode:           u32
    bandwidth:      u32
    frameSize:      u32
    streamChannels: u32
}

private func frameInfo(toc: u8)->FrameInfo
{
    var result: #returntype
    let value  = cast(u32, toc)
    let config = value >> 3
    if value & 0x80
    {
        result.mode      = ModeCelt
        result.bandwidth = BandwidthMedium + ((value >> 5) & 3)
        if result.bandwidth == BandwidthMedium
        {
            result.bandwidth = BandwidthNarrow
        }

        result.frameSize = frameSampleCount(config)
    }
    else if (value & 0x60) == 0x60
    {
        result.mode      = ModeHybrid
        result.bandwidth = value & 0x10 ? BandwidthFull : BandwidthSuperWide
        result.frameSize = frameSampleCount(config)
    }
    else
    {
        result.mode      = ModeSilk
        result.bandwidth = BandwidthNarrow + ((value >> 5) & 3)
        result.frameSize = frameSampleCount(config)
    }

    result.streamChannels = value & 0x04 ? 2_u32 : 1
    return result
}

private func smoothFade(first, second: [..] const f32, out: [..] f32, channels: u32)
{
    for i in Frame2Ms5
    {
        let w = CeltWindow[i] * CeltWindow[i]
        for c in channels
        {
            out[i * channels + c] = w * second[i * channels + c] + (1.0 - w) * first[i * channels + c]
        }
    }
}

#[Swag.Inline]
internal func roundOpusPcm16(samples: Simd.F32x4)->Simd.S32x4
{
    let bounded = Math.max(Simd.splat(-32768.0_f32), Math.min(Simd.splat(32767.0_f32), samples))
    let whole   = Math.trunc(bounded)

    // Compare the fractional part so even values immediately below a half stay exact.
    let fraction     = bounded - whole
    let positiveHalf = cast #bit(Simd.S32x4, fraction >= Simd.splat(0.5_f32))
    let negativeHalf = cast #bit(Simd.S32x4, fraction <= Simd.splat(-0.5_f32))
    return Simd.truncateToS32(whole) - positiveHalf + negativeHalf
}

// Decodes the packets of one elementary stream, of one or two channels.
//
// The SILK and CELT states carry over from frame to frame.
private struct StreamDecoder
{
    channels:       u32
    gainQ8:         s32
    declipMem:      [2] f32
    silk:           SilkDecoder
    celt:           CeltDecoder
    prevMode:       u32
    prevRedundancy: bool
    pcm:            Array!{f32}     // One frame of mixed output, interleaved.
    silkPcm:        Array!{s16}     // One frame of SILK output at 48 kHz, interleaved.
    redundant:      Array!{f32}     // The 5 ms redundant CELT frame of a transition.
    output:         Array!{u8}      // Reusable storage for interleaved output, in PCM16 or Float32.
    isPrecise:      bool            // The output is Float32.
    outputCount:    u64             // Samples written in the current packet.
}

// How the frames of one packet lie in the bytes that hold it.
private struct PacketLayout
{
    info:       FrameInfo
    sizes:      [MaxFramesPerPacket] u32     // Size of every frame, in bytes.
    count:      u32
    dataOffset: u64     // Where the first frame starts.
    byteSize:   u64     // Bytes the packet occupies, padding included.
}

// Finds the frames of a packet, RFC 6716 clause 3.2.
//
// A self-delimited packet, appendix B, also states the size of its last frame, or of all of
// them when they are equal. Another packet can follow it in `packet`.
private func packetLayout(packet: [..] const u8, selfDelimited: bool)->PacketLayout fail
{
    if not packet.count
    {
        fail InvalidFormatError{"Opus packet is empty"}
    }

    var result: PacketLayout
    result.info = frameInfo(packet[0])
    let sizes   = result.sizes[to]
    var count   = 1_u32
    var pos     = 1_u64
    var len     = cast(s64, packet.count) - 1
    var padding = 0_u64
    switch cast(u32, packet[0]) & 3
    {
    case 0:
        sizes[0] = selfDelimited ? try parseFrameSize(packet, ref pos, ref len) : cast(u32, len)

    case 1:
        count = 2
        if selfDelimited
        {
            sizes[0] = try parseFrameSize(packet, ref pos, ref len)
        }
        else if len & 1
        {
            fail InvalidFormatError{"Opus packet splits an odd length into two equal frames"}
        }
        else
        {
            sizes[0] = cast(u32, (len / 2))
        }

        sizes[1] = sizes[0]

    case 2:
        count = 2
        let first = try parseFrameSize(packet, ref pos, ref len)
        sizes[0] = first
        sizes[1] = selfDelimited ? try parseFrameSize(packet, ref pos, ref len) : cast(u32, len) - first

    default:
        if len < 1
        {
            fail InvalidFormatError{"Opus packet is truncated"}
        }

        let flags = cast(u32, packet[pos])
        pos   += 1
        len   -= 1
        count = flags & 63
        if not count or cast(u64, result.info.frameSize) * count > MaxPacketFrames
        {
            fail InvalidFormatError{"Opus packet states an invalid frame count"}
        }

        if flags & 0x40
        {
            for
            {
                if len <= 0
                {
                    fail InvalidFormatError{"Opus packet padding is truncated"}
                }

                let p = cast(s64, packet[pos])
                pos += 1
                len -= 1
                let bytes = p == 255 ? 254_s64 : p
                len     -= bytes
                padding += cast(u64, bytes)
                if p != 255
                {
                    break
                }
            }

            if len < 0
            {
                fail InvalidFormatError{"Opus packet padding exceeds the packet"}
            }
        }

        if flags & 0x80
        {
            var stated = 0_s64
            for i in count - 1
            {
                sizes[i] = try parseFrameSize(packet, ref pos, ref len)
                stated   += cast(s64, sizes[i])
            }

            if selfDelimited
            {
                sizes[count - 1] = try parseFrameSize(packet, ref pos, ref len)
            }
            else if stated > len
            {
                fail InvalidFormatError{"Opus packet frame sizes exceed the packet"}
            }
            else
            {
                sizes[count - 1] = cast(u32, len - stated)
            }
        }
        else
        {
            let each = selfDelimited ? cast(s64, try parseFrameSize(packet, ref pos, ref len)) : len / count
            if not selfDelimited and each * count != len
            {
                fail InvalidFormatError{"Opus packet length is not a multiple of its frame count"}
            }

            for i in count
            {
                sizes[i] = cast(u32, each)
            }
        }
    }

    if sizes[count - 1] > MaxFrameBytes
    {
        fail InvalidFormatError{"Opus frame is larger than the format allows"}
    }

    var end = pos
    for i in count
    {
        end += sizes[i]
    }

    end += padding
    if end > packet.count
    {
        fail InvalidFormatError{"Opus frame runs past its packet"}
    }

    result.count      = count
    result.dataOffset = pos
    result.byteSize   = selfDelimited ? end : packet.count
    return result
}

private impl StreamDecoder
{
    // The output in PCM16.
    mtd pcm16()->[..] s16
        where result from .output => samplesOf!{s16}(.output.toSlice())

    // The output in Float32.
    mtd float32()->[..] f32
        where result from .output => samplesOf!{f32}(.output.toSlice())

    mtd initialize(channels: u32, gainQ8: s32)
    {
        .channels = channels
        .gainQ8   = gainQ8
        .silk     = SilkDecoder.create(channels)
        .celt     = CeltDecoder.create(channels)
        .pcm.resize(cast(u64, Frame20Ms) * 3 * channels)
        .silkPcm.resize(cast(u64, Frame20Ms) * 3 * channels)
        .redundant.resize(cast(u64, Frame5Ms) * channels)
    }

    mtd reset()
    {
        .silk.reset()
        .celt.reset()
        .prevMode       = 0
        .prevRedundancy = false
        .declipMem      = [0.0_f32, 0.0_f32]
    }

    // Decodes every frame of a packet and returns the number of sample frames it plays.
    mtd decodePacketFrames(packet: [..] const u8, selfDelimited: bool)->u64 fail
    {
        let layout = try packetLayout(packet, selfDelimited)
        var pos    = layout.dataOffset
        for size in layout.sizes[until layout.count]
        {
            try .decodeFrame(packet[pos until pos + size], layout.info)
            pos += size
        }

        return cast(u64, layout.info.frameSize) * layout.count
    }

    // Decodes one frame of a packet and appends its samples to `.output`.
    mtd decodeFrame(data: [..] const u8, info: FrameInfo) fail
    {
        let CC          = .channels
        let frameSize   = info.frameSize
        let mode        = info.mode
        let base        = .outputCount
        let sampleBytes = .isPrecise ? #sizeof(f32) : #sizeof(s16)
        .outputCount += cast(u64, frameSize) * CC
        .output.growResize(.outputCount * sampleBytes)

        // A frame of one byte or none is a request for concealment; a file plays it as silence.
        if data.count <= 1
        {
            Slice.clear(.output.toSlice()[base * sampleBytes until .outputCount * sampleBytes])

            .prevMode = mode
            return
        }

        let pcm = .pcm.toSlice()
        var dec = RangeDecoder.create(data)
        var len = cast(s32, data.count)

        if mode != ModeCelt
        {
            if .prevMode == ModeCelt
            {
                .silk.reset()
            }

            let payloadMs    = Math.max(10_u32, 1000 * frameSize / OutputRate)
            var internalRate = 16_000_u32
            if mode == ModeSilk
            {
                if info.bandwidth == BandwidthNarrow
                {
                    internalRate = 8_000
                }
                else if info.bandwidth == BandwidthMedium
                {
                    internalRate = 12_000
                }
            }

            var decoded = 0_u32
            let silkOut = .silkPcm.toSlice()
            while decoded < frameSize
            {
                let produced = try .silk.decode(ref dec, decoded == 0, payloadMs, internalRate, info.streamChannels, silkOut[decoded * CC to])
                if not produced
                {
                    fail InvalidFormatError{"Opus SILK frame decoded to nothing"}
                }

                decoded += produced
            }
        }

        var startBand       = 0_u32
        var redundancy      = false
        var celtToSilk      = false
        var redundancyBytes = 0_s32
        if mode != ModeCelt and dec.tell() + 17 + (mode == ModeHybrid ? 20 : 0) <= 8 * len
        {
            redundancy = mode == ModeHybrid ? dec.decodeBit(12) : true
            if redundancy
            {
                celtToSilk      = dec.decodeBit(1)
                redundancyBytes = mode == ModeHybrid ? cast(s32, dec.decodeUint(256)) + 2 : len - ((dec.tell() + 7) >> 3)
                len             -= redundancyBytes
                if len * 8 < dec.tell()
                {
                    len             = 0
                    redundancyBytes = 0
                    redundancy      = false
                }

                dec.storage -= cast(u32, redundancyBytes)
            }
        }

        if mode != ModeCelt
        {
            if mode == ModeSilk
            {
                // SILK has already produced PCM16. Skip the float round-trip when
                // the packet needs neither a CELT fade nor output gain.
                if not redundancy and not .gainQ8 and .prevMode != ModeHybrid and not .isPrecise
                {
                    Slice.copy(.pcm16()[base until .outputCount], .silkPcm.toSlice()[until frameSize * CC])
                    .prevMode       = mode
                    .prevRedundancy = false
                    return
                }

                Slice.clear(pcm[until cast(u64, frameSize) * CC])
            }

            startBand = 17
        }

        var endBand = CeltBandCount
        switch info.bandwidth
        {
        case BandwidthNarrow:    endBand = 13
        case BandwidthMedium, BandwidthWide: endBand = 17
        case BandwidthSuperWide: endBand = 19
        default: endBand = 21
        }

        .celt.streamChannels = info.streamChannels
        .celt.endBand        = endBand
        let usable    = cast(u64, len)
        let redundant = .redundant.toSlice()
        if redundancy and celtToSilk
        {
            .celt.startBand = 0
            let bytes = data[usable until usable + cast(u64, redundancyBytes)]
            var rdec  = RangeDecoder.create(bytes)
            try .celt.decodeFrame(bytes, ref rdec, Frame5Ms, redundant)
        }

        .celt.startBand = startBand
        if mode != ModeSilk
        {
            let celtFrameSize = Math.min(Frame20Ms, frameSize)
            if mode != .prevMode and .prevMode > 0 and not .prevRedundancy
            {
                .celt.reset()
            }

            if mode == ModeCelt and not .gainQ8 and not .isPrecise
            {
                try .celt.decodeFrame(data[0 until usable], ref dec, celtFrameSize, pcm, .pcm16()[base to])
                .prevMode       = mode
                .prevRedundancy = false
                return
            }

            try .celt.decodeFrame(data[0 until usable], ref dec, celtFrameSize, pcm)
        }
        else if .prevMode == ModeHybrid and not (redundancy and celtToSilk and .prevRedundancy)
        {
            // Let the CELT overlap fade out through a frame of silence.
            .celt.startBand = 0
            var sdec = RangeDecoder.create(SilenceFrame)
            try .celt.decodeFrame(SilenceFrame, ref sdec, Frame2Ms5, pcm)
        }

        if mode != ModeCelt
        {
            let silkOut = .silkPcm.toSlice()
            for i in frameSize * CC
            {
                pcm[i] += cast(f32, silkOut[i]) * (1.0 / 32768.0)
            }
        }

        if redundancy and not celtToSilk
        {
            .celt.reset()
            .celt.startBand = 0
            let bytes = data[usable until usable + cast(u64, redundancyBytes)]
            var rdec  = RangeDecoder.create(bytes)
            try .celt.decodeFrame(bytes, ref rdec, Frame5Ms, redundant)
            let tail = pcm[(frameSize - Frame2Ms5) * CC to]
            smoothFade(tail, redundant[Frame2Ms5 * CC to], tail, CC)
        }

        if redundancy and celtToSilk and (.prevMode != ModeSilk or .prevRedundancy)
        {
            for i in Frame2Ms5 * CC
            {
                pcm[i] = redundant[i]
            }

            smoothFade(redundant[Frame2Ms5 * CC to], pcm[Frame2Ms5 * CC to], pcm[Frame2Ms5 * CC to], CC)
        }

        if .gainQ8
        {
            let gainLog2 = cast(f32, 6.48814081e-4_f32 * cast(f32, .gainQ8))
            let integer  = cast(s32, Math.floor(cast(f64, gainLog2)))
            let fraction = gainLog2 - cast(f32, integer)
            var gain     = 0.99992522_f32 + fraction * (0.69583354_f32 + fraction * (0.22606716_f32 + 0.078024523_f32 * fraction))
            gain *= cast(f32, Math.pow(2.0_f64, cast(f64, integer)))
            for i in frameSize * CC
            {
                pcm[i] *= gain
            }

            if .isPrecise
            {
                Slice.copy(.float32()[base until .outputCount], pcm[until frameSize * CC])
            }
            else
            {
                .softClip(frameSize)
                .writePcm16Even(base, frameSize * CC)
            }

            .prevMode       = mode
            .prevRedundancy = redundancy and not celtToSilk
            return
        }

        .prevMode       = mode
        .prevRedundancy = redundancy and not celtToSilk
        if .isPrecise
        {
            Slice.copy(.float32()[base until .outputCount], pcm[until frameSize * CC])
            return
        }

        .writePcm16(base, frameSize * CC)
    }

    mtd writePcm16Even(base: u64, count: u32)
    {
        let source      = .pcm.toSlice()
        let destination = .pcm16()[base to]
        for i in count
        {
            let bounded  = Math.max(-32768.0_f32, Math.min(32767.0_f32, source[i] * 32768.0_f32))
            var value    = cast(s32, Math.trunc(bounded))
            let fraction = Math.abs(bounded - cast(f32, value))
            if fraction > 0.5_f32 or (fraction == 0.5_f32 and (value & 1) != 0)
            {
                value += bounded > 0.0_f32 ? 1 : -1
            }

            destination[i] = cast(s16, value)
        }
    }

    // Port of libopus 1.5.2 opus_pcm_soft_clip, which is part of its S16 decode path.
    mtd softClip(frames: u32)
    {
        let source   = .pcm.toSlice()
        let channels = .channels
        let count    = frames * channels
        for i in count
        {
            source[i] = Math.max(-2.0_f32, Math.min(2.0_f32, source[i]))
        }

        for channel in channels
        {
            var a = .declipMem[channel]
            for i in frames
            {
                let at = i * channels + channel
                if source[at] * a >= 0.0_f32
                {
                    break
                }

                source[at] += a * source[at] * source[at]
            }

            var current = 0_u32
            let x0      = source[channel]
            while current < frames
            {
                var i = current
                while i < frames
                {
                    let x = source[i * channels + channel]
                    if x > 1.0_f32 or x < -1.0_f32
                    {
                        break
                    }

                    i += 1
                }

                if i == frames
                {
                    a = 0.0_f32
                    break
                }

                var peak      = i
                var start     = i
                var end       = i
                var maxValue  = Math.abs(source[i * channels + channel])
                let signValue = source[i * channels + channel]
                while start > 0 and signValue * source[(start - 1) * channels + channel] >= 0.0_f32
                {
                    start -= 1
                }

                while end < frames and signValue * source[end * channels + channel] >= 0.0_f32
                {
                    let magnitude = Math.abs(source[end * channels + channel])
                    if magnitude > maxValue
                    {
                        maxValue = magnitude
                        peak     = end
                    }

                    end += 1
                }

                let special = start == 0 and signValue * x0 >= 0.0_f32
                a = (maxValue - 1.0_f32) / (maxValue * maxValue)
                a += a * 2.4e-7_f32
                if signValue > 0.0_f32
                {
                    a = -a
                }

                for sample in start until end
                {
                    let at = sample * channels + channel
                    source[at] += a * source[at] * source[at]
                }

                if special and peak >= 2
                {
                    var offset = x0 - source[channel]
                    let delta  = offset / cast(f32, peak)
                    for sample in current until peak
                    {
                        offset -= delta
                        let at = sample * channels + channel
                        source[at] += offset
                        source[at] = Math.max(-1.0_f32, Math.min(1.0_f32, source[at]))
                    }
                }

                current = end
            }

            .declipMem[channel] = a
        }
    }

    mtd writePcm16(base: u64, count: u32)
    {
        let source      = .pcm.toSlice()
        let destination = .pcm16()[base to]

        // Every Opus frame size is a multiple of eight samples.
        for block in count / 8
        {
            let i    = block * 8
            let low  = roundOpusPcm16(Slice.loadAt!{Simd.F32x4}(source, i) * 32768.0_f32)
            let high = roundOpusPcm16(Slice.loadAt!{Simd.F32x4}(source, i + 4) * 32768.0_f32)
            Slice.storeAt(destination, i, Simd.packSigned(low, high))
        }
    }
}

// The most channels that a stream plays.
internal const MaxChannels = 8_u32

// Marks an output channel that plays nothing, as a mapping table spells it.
private const SilentChannel = 255_u32

// How the channels of a sound map onto the elementary streams of its packets.
internal struct ChannelMapping
{
    channels:    u32
    streams:     u32     // Elementary streams of every packet.
    coupled:     u32     // Number of leading streams that decode to a stereo pair.
    speakerMask: u32     // WAVE speaker mask, or zero when the channels have no position.
    sources:     [MaxChannels] u32     // Decoded stream channel each output channel plays.
}

// Reads the channel mapping of an `OpusHead` packet, RFC 7845 clause 5.1.1.
//
// Family 1 orders the channels as Vorbis does; the output follows WAVE.
internal func readChannelMapping(head: [..] const u8)->ChannelMapping fail
{
    if head.count < 19
    {
        fail InvalidFormatError{"Opus identification header is truncated"}
    }

    var result: ChannelMapping
    let family = head[18]
    result.channels = cast(u32, head[9])
    if not family
    {
        if not result.channels or result.channels > 2
        {
            fail UnsupportedFormatError{"Opus stream needs one or two channels"}
        }

        result.streams     = 1
        result.coupled     = result.channels - 1
        result.speakerMask = Vorbis.speakerMask(result.channels)
        result.sources[1]  = 1
        return result
    }

    if family != 1 and family != 255
    {
        fail UnsupportedFormatError{"Opus stream uses an unsupported channel mapping family"}
    }

    if not result.channels or result.channels > MaxChannels
    {
        fail UnsupportedFormatError{"Opus stream needs one to eight channels"}
    }

    if head.count < 21 + cast(u64, result.channels)
    {
        fail InvalidFormatError{"Opus channel mapping table is truncated"}
    }

    result.streams     = cast(u32, head[19])
    result.coupled     = cast(u32, head[20])
    result.speakerMask = family == 1 ? Vorbis.speakerMask(result.channels) : 0
    if not result.streams or result.coupled > result.streams or result.streams + result.coupled > 255
    {
        fail InvalidFormatError{"Opus channel mapping states an invalid stream count"}
    }

    for channel in result.channels
    {
        let source = cast(u32, head[21 + cast(u64, channel)])
        if source != SilentChannel and source >= result.streams + result.coupled
        {
            fail InvalidFormatError{"Opus channel mapping names a missing stream"}
        }

        result.sources[family == 1 ? Vorbis.channelSlot(result.channels, channel) : channel] = source
    }

    return result
}

// The signature of a configuration that this module makes for packets whose streams are all mono, each after
// its size in two bytes. Apple's encoder writes them for channels without a place.
private const SizedStreams = "OpusSize"

// Returns the configuration of packets that hold one sized mono stream for each of `channels`.
internal func sizedStreamsConfig(channels: u32)->Array!{u8}
{
    var result: #returntype
    result.add(cast([..] const u8, SizedStreams))
    result.add(cast(u8, channels))
    return result
}

// Returns whether a packet holds exactly one sized mono stream for each of `channels`.
internal func isSizedStreams(packet: [..] const u8, channels: u32)->bool
{
    const StereoFlag = 0x04_u8
    var rest = packet
    for _ in channels
    {
        let size = rest.count > 2 ? cast(u64, Math.readBigEndian!{u16}(rest, 0)) : 0
        if not size or size > rest.count - 2 or rest[2] & StereoFlag
        {
            return false
        }

        rest = rest[2 + size until]
    }

    return not rest.count
}

// Decodes Opus packets, one run of Ogg pages or one raw packet per call.
//
// A packet of a multichannel sound holds one packet of every elementary stream, the stereo pairs
// first. The codec keeps the state of every stream and, when it decodes page runs, the granule
// position the last run ended on, which is what trims the first and last runs exactly as the
// container promised.
#[Swag.ReflectPublic]
private struct Decoder
{
    // Every registered codec starts with the registry's own header: a voice destroys one through
    // this, reading back the concrete type and the allocator the instance was made with.
    using base: Audio.Codec

    channels:   u32
    gainQ8:     s32
    streams:    Array!{StreamDecoder}     // Elementary streams in packet order.
    coupled:    u32                       // Number of leading streams that decode to a stereo pair.
    sources:    [MaxChannels] u32         // Decoded stream channel each output channel plays.
    direct:     bool                      // The only stream already holds the channels in output order.
    isSized:    bool                      // The size of each stream comes before it.
    mixed:      Array!{u8}                // Interleaved output of a multichannel packet.
    mixedCount: u64                       // Samples written in the current packet.
    packet:     Array!{u8}                // Packet being assembled across pages.

    serial:                   u32
    firstAudioSequence:       u32
    headerPacketsOnAudioPage: u32
    granule:                  u64
    granuleKnown:             bool
}

private impl Decoder
{
    mtd resetState()
    {
        for ref stream in .streams
        {
            stream.reset()
        }

        .granuleKnown = false
        .packet.clear()
    }

    // The samples of a sound of one stream are read where the stream wrote them.
    mtd interleaved()->[..] u8
        where result from me => .direct ? .streams[0].output.toSlice() : .mixed.toSlice()

    // Reads the identification header, from the Ogg header pages or from the bare header a
    // Matroska track carries.
    mtd readConfig(config: [..] const u8) fail
    {
        .isSized = config.count == SizedStreams.count + 1 and cast(string, config[until SizedStreams.count]) == SizedStreams
        if .isSized
        {
            .channels = cast(u32, config[config.count - 1])
            if not .channels or .channels > MaxChannels
            {
                fail UnsupportedFormatError{"Opus stream needs one to eight channels"}
            }

            .coupled = 0
            .gainQ8  = 0
            .direct  = false
            .streams.clear()
            .streams.resize(.channels)
            for channel in .channels
            {
                .sources[channel] = channel
            }

            return
        }

        var head: Array!{u8}
        if config.count >= 4 and
           config[0] == 'O' and
           config[1] == 'g' and
           config[2] == 'g' and
           config[3] == 'S'
        {
            var hasSerial = false
            var completed = 0_u32
            var offset    = 0_u64
            while offset < config.count and completed < 2
            {
                let page      = try Ogg.readPageHeader(config, offset)
                let pageBytes = page.totalBytes()
                if pageBytes > config.count - offset
                {
                    fail InvalidFormatError{"Opus header pages are truncated"}
                }

                let body = config[offset + page.headerBytes until offset + pageBytes]
                if not hasSerial and
                   (page.flags & Ogg.FirstPage) and
                   body.count >= 8 and
                   body[0] == 'O' and
                   body[1] == 'p' and
                   body[2] == 'u' and
                   body[3] == 's' and
                   body[4] == 'H' and
                   body[5] == 'e' and
                   body[6] == 'a' and
                   body[7] == 'd'
                {
                    .serial   = page.serial
                    hasSerial = true
                }

                if hasSerial and page.serial == .serial
                {
                    var at = 0_u64
                    var completedOnPage = 0_u32
                    for index in page.segments
                    {
                        let size = cast(u64, page.lacing[index])
                        if completed == 0
                        {
                            head.add(body[at until at + size])
                        }

                        at += size
                        if size < 255
                        {
                            completed       += 1
                            completedOnPage += 1
                            if completed == 2
                            {
                                if index + 1 < cast(u64, page.segments)
                                {
                                    .firstAudioSequence       = page.sequence
                                    .headerPacketsOnAudioPage = completedOnPage
                                }
                                else
                                {
                                    .firstAudioSequence       = page.sequence == Swag.U32.Max ? 0 : page.sequence + 1
                                    .headerPacketsOnAudioPage = 0
                                }

                                break
                            }
                        }
                    }
                }

                offset += pageBytes
            }

            if completed < 2
            {
                fail InvalidFormatError{"Opus stream ends inside its header packets"}
            }
        }
        else
        {
            head.add(config)
        }

        if head.count < 19 or
           head[0] != 'O' or
           head[1] != 'p' or
           head[2] != 'u' or
           head[3] != 's' or
           head[4] != 'H' or
           head[5] != 'e' or
           head[6] != 'a' or
           head[7] != 'd'
        {
            fail InvalidFormatError{"Opus identification header is missing"}
        }

        if (head[8] >> 4) != 0
        {
            fail UnsupportedFormatError{"Opus stream uses an unknown version"}
        }

        let mapping = try readChannelMapping(head.toSlice())
        .channels = mapping.channels
        .coupled  = mapping.coupled
        .sources  = mapping.sources
        .direct   = mapping.streams == 1 and
                    .channels == 1 + .coupled and
                    .sources[0] == 0 and
                    (.channels == 1 or .sources[1] == 1)
        .streams.clear()
        .streams.resize(mapping.streams)
        .gainQ8 = cast(s32, cast #bit (s16, (cast(u16, head[16]) | (cast(u16, head[17]) << 8))))
    }

    // Decodes the packet of every stream and puts their channels in output order.
    mtd decodePacketFrames(packet: [..] const u8)->u64 fail
    {
        if .direct
        {
            return try .streams[0].decodePacketFrames(packet, false)
        }

        // Every packet but the last one states its own length, RFC 6716 appendix B.
        var rest   = packet
        var frames = 0_u64
        for ref stream, index in .streams
        {
            let selfDelimited = not .isSized and index + 1 < .streams.count
            stream.outputCount = 0
            if .isSized
            {
                let size = rest.count > 2 ? cast(u64, Math.readBigEndian!{u16}(rest, 0)) : 0
                if not size or size > rest.count - 2
                {
                    fail InvalidFormatError{"Opus packet has an invalid stream size"}
                }

                let produced = try stream.decodePacketFrames(rest[2 until 2 + size], false)
                if index and produced != frames
                {
                    fail InvalidFormatError{"Opus packet mixes streams of different durations"}
                }

                frames = produced
                rest   = rest[2 + size until]
                continue
            }

            let used     = try packetLayout(rest, selfDelimited)
            let produced = try stream.decodePacketFrames(rest, selfDelimited)
            if index and produced != frames
            {
                fail InvalidFormatError{"Opus packet mixes streams of different durations"}
            }

            frames = produced
            rest   = rest[used.byteSize until]
        }

        let base = .mixedCount
        .mixedCount += frames * .channels
        .mixed.growResize(.mixedCount * .base.sampleBytes())
        if .base.writesFloat32()
        {
            .mix(samplesOf!{f32}(.mixed.toSlice()[base * #sizeof(f32) to]), frames)
        }
        else
        {
            .mix(samplesOf!{s16}(.mixed.toSlice()[base * #sizeof(s16) to]), frames)
        }

        return frames
    }

    // Puts the channels that the streams decoded in output order.
    mtd mix!{T}(output: [..] T, frames: u64)
    {
        for channel in .channels
        {
            let target = output[channel to]
            let source = .sources[channel]
            if source == SilentChannel
            {
                for frame in frames
                {
                    target[frame * .channels] = 0
                }

                continue
            }

            // Stereo pairs come first, two decoded channels each, then the single channels.
            let paired = source < 2 * .coupled
            let stream = ref .streams[paired ? source / 2 : source - .coupled]
            let input  = samplesOf!{T}(stream.output.toSlice())[paired ? source & 1 : 0 to]
            let stride = paired ? 2_u32 : 1_u32
            for frame in frames
            {
                target[frame * .channels] = input[frame * stride]
            }
        }
    }

    // Decodes every packet of one run of pages and returns the frames the run completes, after
    // the trimming its granule positions ask for.
    mtd decodeRun(run: [..] const u8)->u64 fail
    {
        var produced      = 0_u64
        var lastGranule   = Ogg.NoGranule
        var firstSequence = Swag.U32.Max
        var offset        = 0_u64
        .packet.clear()
        while offset < run.count
        {
            let page      = try Ogg.readPageHeader(run, offset)
            let pageBytes = page.totalBytes()
            if pageBytes > run.count - offset
            {
                fail InvalidFormatError{"Ogg page run is truncated"}
            }

            if page.serial == .serial
            {
                if firstSequence == Swag.U32.Max
                {
                    firstSequence = page.sequence
                }

                if page.granule != Ogg.NoGranule
                {
                    lastGranule = page.granule
                }

                let body          = run[offset + page.headerBytes until offset + pageBytes]
                var at            = 0_u64
                var start         = 0_u64
                var headersToSkip = page.sequence == .firstAudioSequence ? .headerPacketsOnAudioPage : 0_u32
                for size in page.lacing[until page.segments]
                {
                    at += size
                    if size == 255
                    {
                        continue
                    }

                    let payload = body[start until at]
                    if headersToSkip
                    {
                        headersToSkip -= 1
                    }
                    else if .packet.count
                    {
                        .packet.add(payload)
                        produced += try .decodePacketFrames(.packet.toSlice())
                    }
                    else if payload.count
                    {
                        produced += try .decodePacketFrames(payload)
                    }

                    .packet.clear()
                    start = at
                }

                // Only a packet that crosses pages needs a contiguous copy.
                if start < at
                {
                    .packet.add(body[start until at])
                }
            }

            offset += pageBytes
        }

        if lastGranule == Ogg.NoGranule
        {
            return produced
        }

        // The first run starts at position zero and the later ones where the previous one ended;
        // a run decoded fresh after a seek knows neither, and keeps what it produced.
        var expected = produced
        if firstSequence == .firstAudioSequence
        {
            expected = Math.min(produced, lastGranule)
        }
        else if .granuleKnown
        {
            if lastGranule < .granule
            {
                fail InvalidFormatError{"Ogg granule position runs backwards"}
            }

            expected = lastGranule - .granule
        }

        if produced < expected
        {
            let frameBytes = .channels * .base.sampleBytes()
            if .direct
            {
                .streams[0].output.growResize(expected * frameBytes)
            }
            else
            {
                .mixed.growResize(expected * frameBytes)
            }

            Slice.clear(.interleaved()[produced * frameBytes until expected * frameBytes])
        }

        .granule      = lastGranule
        .granuleKnown = true
        return expected
    }
}

impl IPacketCodec for Decoder
{
    mtd impl canDecode(encoding: SoundFileEncoding)->bool => encoding == .Opus

    mtd impl initialize(config: [..] const u8, sampleRateHz, channels: u32) fail
        where ends .streams
        where ends .packet
    {
        try .readConfig(config)
        if sampleRateHz != OutputRate or .channels != channels
        {
            fail InvalidFormatError{"Opus stream shape differs from its container track"}
        }

        for ref stream, index in .streams
        {
            stream.initialize(index < .coupled ? 2 : 1, .gainQ8)
            stream.isPrecise = .base.writesFloat32()
        }

        .resetState()
    }

    mtd impl reset()
        where ends me => .resetState()

    mtd impl decodePacket(destination: [..] u8, packet: [..] const u8)->u64 fail
        where ends .mixed
        where ends .packet
        where ends .streams
    {
        .streams[0].outputCount = 0
        .mixedCount = 0
        var frames: u64
        if packet.count >= 4 and
           packet[0] == 'O' and
           packet[1] == 'g' and
           packet[2] == 'g' and
           packet[3] == 'S'
        {
            frames = try .decodeRun(packet)
        }
        else
        {
            frames = try .decodePacketFrames(packet)
        }

        // A container's index is the authority on what a packet contributes: the discard padding
        // a Matroska block declares shortens the last packet below what its table of contents says.
        let produced = Math.min(frames * .channels * .base.sampleBytes(), destination.count)
        if produced
        {
            Slice.copy(destination[until produced], .interleaved()[until produced])
        }

        return produced
    }
}

// Reads one frame size of a code-3 packet: one byte below 252, two bytes otherwise.
private func parseFrameSize(packet: [..] const u8, pos: *u64, len: *s64)->u32 fail
{
    if deref len < 1
    {
        fail InvalidFormatError{"Opus packet frame size is truncated"}
    }

    let first = cast(u32, packet[deref pos])
    if first < 252
    {
        deref pos += 1
        deref len -= 1
        if cast(s64, first) > deref len
        {
            fail InvalidFormatError{"Opus frame size exceeds the packet"}
        }

        return first
    }

    if deref len < 2
    {
        fail InvalidFormatError{"Opus packet frame size is truncated"}
    }

    let size = 4 * cast(u32, packet[deref pos + 1]) + first
    deref pos += 2
    deref len -= 2
    if cast(s64, size) > deref len
    {
        fail InvalidFormatError{"Opus frame size exceeds the packet"}
    }

    return size
}

internal func packetCodec()->PacketCodecDesc => describePacketCodec!{Decoder}(canWriteFloat32: true)
