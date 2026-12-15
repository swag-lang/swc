//! Format: Opus audio decoder.
//! Supported: RFC 6716 packets with every frame-packing code, the SILK, CELT, and hybrid modes at every bandwidth and frame size, mono and stereo streams on mono or stereo output, redundant transition frames, the output gain of the Ogg header, packets handed over raw or inside runs of Ogg pages, and the trimming the Ogg granule positions ask for.
//! Not supported: Packet-loss concealment, so an empty frame plays as silence and a mode switch coded without redundancy joins its neighbours without a concealed crossfade; and multistream channel mappings.
//! Role: This file owns Opus packet syntax, mode dispatch and mixing, and PCM output.
//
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

private func smoothFade(first, second: [*] const f32, out: [*] f32, channels: u32)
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

// Decodes Opus packets, one run of Ogg pages or one raw packet per call.
//
// The codec keeps the SILK and CELT states across frames and, when it decodes page runs, the
// granule position the last run ended on, which is what trims the first and last runs exactly as
// the container promised.
#[Swag.ReflectPublic]
private struct Decoder
{
    // Every registered codec starts with the registry's own header: a voice destroys one through
    // this, reading back the concrete type and the allocator the instance was made with.
    using base: Audio.Codec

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
    output:         Array!{s16}     // Reusable storage for interleaved output.
    outputCount:    u64             // Samples written in the current packet.
    packet:         Array!{u8}      // Packet being assembled across pages.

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
        .silk.reset()
        .celt.reset()
        .prevMode       = 0
        .prevRedundancy = false
        .granuleKnown   = false
        .declipMem      = [0.0_f32, 0.0_f32]
        .packet.clear()
    }

    // Reads the identification header, from the Ogg header pages or from the bare header a
    // Matroska track carries.
    mtd readConfig(config: [..] const u8) fail
    {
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

        .channels = cast(u32, head[9])
        if not .channels or .channels > 2
        {
            fail UnsupportedFormatError{"Opus stream needs one or two channels"}
        }

        .gainQ8 = cast(s32, cast #bit (s16, (cast(u16, head[16]) | (cast(u16, head[17]) << 8))))
        if head[18] != 0
        {
            fail UnsupportedFormatError{"Opus stream uses a multistream channel mapping"}
        }
    }

    // Decodes one frame of a packet and appends its samples to `.output`.
    mtd decodeFrame(data: [..] const u8, info: FrameInfo) fail
    {
        let CC        = .channels
        let frameSize = info.frameSize
        let mode      = info.mode
        let base      = .outputCount
        .outputCount += cast(u64, frameSize) * CC
        .output.growResize(.outputCount)

        // A frame of one byte or none is a request for concealment; a file plays it as silence.
        if data.count <= 1
        {
            for i in frameSize * CC
            {
                .output[base + i] = 0
            }

            .prevMode = mode
            return
        }

        let pcm = .pcm.storage()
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
            let silkOut = .silkPcm.storage()
            while decoded < frameSize
            {
                let produced = try .silk.decode(ref dec, decoded == 0, payloadMs, internalRate, info.streamChannels, silkOut + decoded * CC)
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
                if not redundancy and not .gainQ8 and .prevMode != ModeHybrid
                {
                    Memory.copy(.output.storage() + base,
                                .silkPcm.storage(),
                                cast(u64, frameSize) * CC * #sizeof(s16))
                    .prevMode       = mode
                    .prevRedundancy = false
                    return
                }

                Memory.clear(pcm, cast(u64, frameSize) * CC * #sizeof(f32))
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
        let redundant = .redundant.storage()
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

            if mode == ModeCelt and not .gainQ8
            {
                try .celt.decodeFrame(data[0 until usable], ref dec, celtFrameSize, pcm, .output.storage() + base)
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
            let silkOut = .silkPcm.storage()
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
            let tail = pcm + (frameSize - Frame2Ms5) * CC
            smoothFade(tail, redundant + Frame2Ms5 * CC, tail, CC)
        }

        if redundancy and celtToSilk and (.prevMode != ModeSilk or .prevRedundancy)
        {
            for i in Frame2Ms5 * CC
            {
                pcm[i] = redundant[i]
            }

            smoothFade(redundant + Frame2Ms5 * CC, pcm + Frame2Ms5 * CC, pcm + Frame2Ms5 * CC, CC)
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

            .softClip(frameSize)
            .writePcm16Even(base, frameSize * CC)
            .prevMode       = mode
            .prevRedundancy = redundancy and not celtToSilk
            return
        }

        .prevMode       = mode
        .prevRedundancy = redundancy and not celtToSilk
        .writePcm16(base, frameSize * CC)
    }

    mtd writePcm16Even(base: u64, count: u32)
    {
        let source = .pcm.storage()
        for i in count
        {
            let bounded  = Math.max(-32768.0_f32, Math.min(32767.0_f32, source[i] * 32768.0_f32))
            var value    = cast(s32, Math.trunc(bounded))
            let fraction = Math.abs(bounded - cast(f32, value))
            if fraction > 0.5_f32 or (fraction == 0.5_f32 and (value & 1) != 0)
            {
                value += bounded > 0.0_f32 ? 1 : -1
            }

            .output[base + i] = cast(s16, value)
        }
    }

    // Port of libopus 1.5.2 opus_pcm_soft_clip, which is part of its S16 decode path.
    mtd softClip(frames: u32)
    {
        let source   = .pcm.storage()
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
        let source      = .pcm.storage()
        let destination = .output.storage() + base

        // Every Opus frame size is a multiple of eight samples.
        for block in count / 8
        {
            let i    = block * 8
            let low  = roundOpusPcm16(Simd.load(source + i) * 32768.0_f32)
            let high = roundOpusPcm16(Simd.load(source + i + 4) * 32768.0_f32)
            Simd.store(destination + i, Simd.packSigned(low, high))
        }
    }

    // Splits a packet into its frames, RFC 6716 clause 3.2, and decodes each of them.
    mtd decodePacketFrames(packet: [..] const u8)->u64 fail
    {
        if not packet.count
        {
            fail InvalidFormatError{"Opus packet is empty"}
        }

        let info  = frameInfo(packet[0])
        var sizes: [MaxFramesPerPacket] u32
        var count = 1_u32
        var pos   = 1_u64
        var len   = cast(s64, packet.count) - 1
        switch cast(u32, packet[0]) & 3
        {
        case 0:
            sizes[0] = cast(u32, len)

        case 1:
            if len & 1
            {
                fail InvalidFormatError{"Opus packet splits an odd length into two equal frames"}
            }

            count    = 2
            sizes[0] = cast(u32, (len / 2))
            sizes[1] = sizes[0]

        case 2:
            count = 2
            let first = try parseFrameSize(packet, ref pos, ref len)
            sizes[0] = first
            sizes[1] = cast(u32, len) - first

        default:
            if len < 1
            {
                fail InvalidFormatError{"Opus packet is truncated"}
            }

            let flags = cast(u32, packet[pos])
            pos   += 1
            len   -= 1
            count = flags & 63
            if not count or cast(u64, info.frameSize) * count > MaxPacketFrames
            {
                fail InvalidFormatError{"Opus packet states an invalid frame count"}
            }

            if flags & 0x40
            {
                while true
                {
                    if len <= 0
                    {
                        fail InvalidFormatError{"Opus packet padding is truncated"}
                    }

                    let p = cast(s64, packet[pos])
                    pos += 1
                    len -= 1
                    len -= p == 255 ? 254 : p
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
                var last = len
                for i in count - 1
                {
                    let before = len
                    sizes[i] = try parseFrameSize(packet, ref pos, ref len)
                    last     -= (before - len) + cast(s64, sizes[i])
                }

                if last < 0
                {
                    fail InvalidFormatError{"Opus packet frame sizes exceed the packet"}
                }

                sizes[count - 1] = cast(u32, last)
            }
            else
            {
                let each = len / count
                if each * count != len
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

        for i in count
        {
            if pos + sizes[i] > packet.count
            {
                fail InvalidFormatError{"Opus frame runs past its packet"}
            }

            try .decodeFrame(packet[pos until pos + sizes[i]], info)
            pos += sizes[i]
        }

        return cast(u64, info.frameSize) * count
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
            .output.growResize(expected * .channels)
            let padding = .output.storage() + produced * .channels
            Memory.clear(padding, (expected - produced) * .channels * #sizeof(s16))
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
    {
        try .readConfig(config)
        if sampleRateHz != OutputRate or .channels != channels
        {
            fail InvalidFormatError{"Opus stream shape differs from its container track"}
        }

        .silk = SilkDecoder.create(.channels)
        .celt = CeltDecoder.create(.channels)
        .pcm.resize(cast(u64, Frame20Ms) * 3 * .channels)
        .silkPcm.resize(cast(u64, Frame20Ms) * 3 * .channels)
        .redundant.resize(cast(u64, Frame5Ms) * .channels)
        .resetState()
    }

    mtd impl reset() => .resetState()

    mtd impl decodePacket(destination: [*] void, destinationSize: u64, packet: [..] const u8)->u64 fail
    {
        .outputCount = 0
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
        let produced = Math.min(frames * .channels * #sizeof(s16), destinationSize)
        if produced
        {
            Memory.copy(destination, .output.storage(), produced)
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

internal func packetCodec()->PacketCodecDesc => describePacketCodec!{Decoder}()
