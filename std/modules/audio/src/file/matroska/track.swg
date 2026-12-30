//! Format: Track entries of Matroska files.
//! Supported: The properties every track has, header stripping, zlib compression of sound, and the sound of AAC-LC, HE-AAC, AC-3, independent E-AC-3, DTS Core, FLAC, MPEG Layer II and III, Vorbis, Opus, and PCM tracks, with codec delay, discard padding, and silence in gaps.
//! Not supported: Other compressions, any compression of PCM, encrypted sound, and dependent E-AC-3 substreams.
//! Role: This file maps a Matroska track to a sound, and turns its blocks into a packet index. The video module extends the track with pictures and subtitles, so the type is public and left out of the documentation.
//
#global #[Swag.StrictSafety]
#global namespace Matroska
#global public

using Core, Core.Errors

#[Swag.NoDoc]
const AudioTrackType = 2_u64

private const AacCodecId       = "A_AAC"
private const Ac3CodecId       = "A_AC3"
private const Eac3CodecId      = "A_EAC3"
private const DtsCodecId       = "A_DTS"
private const FlacCodecId      = "A_FLAC"
private const Mp3CodecId       = "A_MPEG/L3"
private const Mp2CodecId       = "A_MPEG/L2"
private const VorbisCodecId    = "A_VORBIS"
private const OpusCodecId      = "A_OPUS"
private const WavPackCodecId   = "A_WAVPACK4"
private const PcmLittleCodecId = "A_PCM/INT/LIT"
private const PcmBigCodecId    = "A_PCM/INT/BIG"
private const PcmFloatCodecId  = "A_PCM/FLOAT/IEEE"

// Compression algorithm zero of the container.
private const ZlibAlgorithm = 0_u64

// The one compression a stored frame can carry that this reader undoes, clause 12.3 of the
// Matroska specification: the bytes every frame began with, taken off and stated once.
private const HeaderStrippingAlgorithm = 3_u64

// An Opus decoder produces 48 kHz whatever rate the track states it was encoded from.
private const OpusOutputRate = 48_000.0

// A sound block that starts this much later than the sound before it ends leaves a gap, filled
// with silence so later sound stays on its timestamps. Smaller differences are timestamp rounding.
private const AudioGapNanoseconds = 100_000_000.0

// The same limit once the container has asked for samples to be left out: the time they took stays
// in the timestamps of the sound after them.
private const TrimmedGapNanoseconds = 2_000_000.0

// The largest sound packet a compressed one can restore to.
private const MaxInflatedBytes = 16 * 1024 * 1024_u64

// What the container states about a track, and the packets of a sound track indexed so far.
#[Swag.NoDoc]
struct Track
{
    public
    {
        number:          u64
        kind:            u64
        uid:             u64     // Identity the track keeps when it is copied into another file.
        name:            String
        language:        String
        codecId:         String
        codecPrivate:    Array!{u8}
        defaultDuration: u64
        codecDelay:      u64
        seekPreRoll:     u64
        isEnabled:       bool = true
        isDefault:       bool = true
        isForced:        bool
        hasEncodings:    bool           // The track states an encoding this reader does not undo.
        isZlib:          bool           // It is the compression of every frame with zlib, which is undone all the same.
        headerStrip:     Array!{u8}     // Bytes a writer took off the front of every frame.

        sampleRate:      f64 = 8_000
        channels:        u32 = 1
        bitsPerSample:   u32
        audioPackets:    Array!{SoundPacket}
        inflatedSizes:   Array!{u32}             // Size of every audio packet once inflated, for a compressed track.
        durationProbe:   PacketDurationProbe     // Measures audio packets once the first arrives.
        hasProbe:        bool
        audioFrameCount: u64
        hasOmittedSound: bool     // Whether samples were left out since the last filled gap.
        audioStart:      s64
        hasAudioStart:   bool
    }
}

#[Swag.NoDoc]
impl Track
{
    // Reads a whole track entry, for a reader interested in nothing but sound.
    mtd read(cursor: *Cursor, entry: Element) fail
        where ends me
    {
        try cursor.seek(entry.data)
        while cursor.position < entry.end
        {
            let element = try cursor.readElement(entry.end)
            try .readField(cursor, element)
            try cursor.seek(element.end)
        }

        try .closeEntry()
    }

    // Reads one element of the track entry, and ignores those that do not describe a track or its sound.
    mtd readField(cursor: *Cursor, element: Element) fail
        where ends me
    {
        switch element.id
        {
        case TrackNumberId:              .number = try cursor.readUnsigned(element)
        case TrackTypeId:                .kind = try cursor.readUnsigned(element)
        case TrackUidId:                 .uid = try cursor.readUnsigned(element)
        case FlagEnabledId:              .isEnabled = (try cursor.readUnsigned(element)) != 0
        case FlagDefaultId:              .isDefault = (try cursor.readUnsigned(element)) != 0
        case FlagForcedId:               .isForced = (try cursor.readUnsigned(element)) != 0
        case DefaultDurationId:          .defaultDuration = try cursor.readUnsigned(element)
        case NameId:                     .name = try cursor.readString(element)
        case LanguageId, LanguageIetfId: .language = try cursor.readString(element)
        case CodecIdId:                  .codecId = try cursor.readString(element)
        case CodecPrivateId:             .codecPrivate = try cursor.readBytes(element)
        case CodecDelayId:               .codecDelay = try cursor.readUnsigned(element)
        case SeekPreRollId:              .seekPreRoll = try cursor.readUnsigned(element)
        case ContentEncodingsId:         try .readContentEncodings(cursor, element)
        case AudioId:                    try .readAudio(cursor, element)
        }
    }

    // Checks and completes the track once its entry is read.
    mtd closeEntry() fail
    {
        if not .number
        {
            fail InvalidFormatError{"Matroska track has no positive track number"}
        }

        if .codecId.isEmpty()
        {
            fail InvalidFormatError{"Matroska track has no codec identifier"}
        }

        // Packets are timed with the coded channels of HE-AAC, which writers describe or not.
        if .soundEncoding() == .AacLc
        {
            var unread: ByteSource
            let format = catch Audio.aacFormat(.codecPrivate.toSlice(), ref unread, []) orelse {}
            if format.coreSampleRate
            {
                .sampleRate = format.coreSampleRate
                .channels   = format.coreChannels
            }
        }
    }

    // Reads what was done to the frames of a track before they were stored.
    //
    // The one thing done to them that this reader undoes is header stripping: a writer that knows
    // every frame of a track begins with the same bytes stores them once and takes them off, which
    // is what mkvmerge does by default to several codecs. Anything else — a compressed or an
    // encrypted track — is recorded as an encoding this reader cannot undo, and the track is not
    // offered rather than offered wrong. Frames compressed one by one with zlib are the exception.
    // Sound and pictures are restored when they are decoded, and subtitles, whose packets are few,
    // when the index reads them.
    private mtd readContentEncodings(cursor: *Cursor, encodings: Element) fail
    {
        var count = 0_u32
        while not cursor.atEnd(encodings.end)
        {
            let element = try cursor.readElement(encodings.end)
            if element.id == ContentEncodingId
            {
                count += 1
                if count > 1 or not try .readContentEncoding(cursor, element)
                {
                    .hasEncodings = true
                    .isZlib       = .isZlib and count == 1
                }
            }

            try cursor.seek(element.end)
        }

        if not count
        {
            .hasEncodings = true
        }
    }

    // Reads one encoding and answers whether it is one this reader undoes.
    private mtd readContentEncoding(cursor: *Cursor, encoding: Element)->bool fail
    {
        var encodingScope = 1_u64
        var kind          = 0_u64
        var algorithm     = Swag.U64.Max
        var stripped: Array!{u8}
        while not cursor.atEnd(encoding.end)
        {
            let element = try cursor.readElement(encoding.end)
            switch element.id
            {
            case ContentEncodingScopeId:
                encodingScope = try cursor.readUnsigned(element)

            case ContentEncodingTypeId:
                kind = try cursor.readUnsigned(element)

            case ContentCompressionId:

                // A compression that names no algorithm is zlib.
                algorithm = ZlibAlgorithm
                while not cursor.atEnd(element.end)
                {
                    let field = try cursor.readElement(element.end)
                    switch field.id
                    {
                    case ContentCompAlgoId:     algorithm = try cursor.readUnsigned(field)
                    case ContentCompSettingsId: stripped = try cursor.readBytes(field)
                    }

                    try cursor.seek(field.end)
                }
            }

            try cursor.seek(element.end)
        }

        // Scope one is the frames themselves; the other scopes describe what was done to the
        // private data or to a later encoding, and neither is a thing this reader undoes.
        if encodingScope != 1 or kind != 0 or algorithm != HeaderStrippingAlgorithm
        {
            .isZlib = encodingScope == 1 and kind == 0 and algorithm == ZlibAlgorithm
            return false
        }

        .headerStrip = #move stripped
        return true
    }

    private mtd readAudio(cursor: *Cursor, audio: Element) fail
    {
        try cursor.seek(audio.data)
        while cursor.position < audio.end
        {
            let element = try cursor.readElement(audio.end)
            switch element.id
            {
            case SamplingFrequencyId, OutputSamplingFreqId:
                .sampleRate = try cursor.readFloat(element)

            case ChannelsId:
                let channels = try cursor.readUnsigned(element)
                if channels > Swag.U32.Max
                {
                    fail InvalidFormatError{"Matroska audio channel count exceeds the supported range"}
                }

                .channels = cast(u32, channels)

            case BitDepthId:
                let bits = try cursor.readUnsigned(element)
                if bits > Swag.U32.Max
                {
                    fail InvalidFormatError{"Matroska audio bit depth exceeds the supported range"}
                }

                .bitsPerSample = cast(u32, bits)
            }

            try cursor.seek(element.end)
        }
    }

    mtd const soundEncoding()->SoundFileEncoding
    {
        if .codecId == AacCodecId
        {
            return .AacLc
        }

        if .codecId == Ac3CodecId
        {
            return .Ac3
        }

        if .codecId == Eac3CodecId
        {
            return .Eac3
        }

        if .codecId == DtsCodecId
        {
            return .Dts
        }

        if .codecId == FlacCodecId
        {
            return .Flac
        }

        if .codecId == Mp3CodecId
        {
            return .Mp3
        }

        if .codecId == Mp2CodecId
        {
            return .Mp2
        }

        if .codecId == VorbisCodecId
        {
            return .Vorbis
        }

        if .codecId == OpusCodecId
        {
            return .Opus
        }

        if .codecId == WavPackCodecId
        {
            return .WavPack
        }

        // Samples of 8 bits are unsigned in both byte orders.
        let isBig = .codecId == PcmBigCodecId
        if isBig or .codecId == PcmLittleCodecId
        {
            switch .bitsPerSample
            {
            case 8:  return .Pcm8
            case 16: return isBig ? .Pcm16Be : .Pcm16
            case 24: return isBig ? .Pcm24Be : .Pcm24
            case 32: return isBig ? .Pcm32Be : .Pcm32
            }
        }

        if .codecId == PcmFloatCodecId
        {
            return .bitsPerSample == 32 ? .Float32 : .bitsPerSample == 64 ? .Float64 : .Unknown
        }

        return .Unknown
    }

    // The bytes of one sample frame of a PCM track, or zero for a coded one.
    private mtd const pcmFrameBytes()->u32 => .channels * Audio.pcmSampleBits(.soundEncoding()) / 8

    // The rate the decoded samples come out at, which for Opus is not the one the track states.
    mtd const decodedSampleRate()->f64 => .soundEncoding() == .Opus ? OpusOutputRate : .sampleRate

    mtd const isPlayableAudio()->bool
    {
        let encoding = .soundEncoding()
        if not .isEnabled or
           (.hasEncodings and not .isZlib) or
           .kind != AudioTrackType or
           encoding == .Unknown
        {
            return false
        }

        if .sampleRate <= 0 or .sampleRate > cast(f64, Swag.U32.Max) or not .channels or .channels > 8
        {
            return false
        }

        // The bytes of a PCM track are played from the file as they are.
        if Audio.pcmSampleBits(encoding) and (.isZlib or not .headerStrip.isEmpty())
        {
            return false
        }

        return not Audio.packetEncodingNeedsConfig(encoding) or not .codecPrivate.isEmpty()
    }

    private mtd const leadingTrimFrames()->u64 fail
    {
        // The first packet of a Vorbis track, which decodes to nothing, is its whole delay.
        if not .codecDelay or .soundEncoding() == .Vorbis
        {
            return 0
        }

        let frames = cast(f64, .codecDelay) * .decodedSampleRate() / 1_000_000_000.0
        if frames > cast(f64, Swag.U32.Max)
        {
            fail UnsupportedFormatError{"Matroska audio codec delay exceeds the supported range"}
        }

        return cast(u64, Math.round(frames))
    }

    // Adds the packets of one block to the sound. `declared` is the time the container gives the block, in
    // nanoseconds, and `laceSizes` cuts it from `payload` on into packets.
    mtd addSoundBlock(bytes: [..] const u8, payload: u64, laceSizes: [..] const u64, declared, discardPadding: s64) fail
        where ends .audioPackets
        where ends .durationProbe
        where ends .inflatedSizes
    {
        // The timestamp is the one of the first sample of the block, before any is left out.
        var timestamp = declared - Math.min(discardPadding, 0)
        .hasOmittedSound = .hasOmittedSound or discardPadding < 0
        let isVorbis = .soundEncoding() == .Vorbis
        if isVorbis
        {
            // Nothing in a Vorbis track is left out for its delay: the time of its blocks counts it.
            timestamp -= cast(s64, Math.min(.codecDelay, cast(u64, Swag.S32.Max)))
            if timestamp < 0 and timestamp > -TrimmedGapNanoseconds
            {
                timestamp = 0
            }
        }

        // The first Vorbis packet decodes to nothing, and the sound starts with the one after it.
        if not .hasAudioStart or (isVorbis and not .audioFrameCount)
        {
            .audioStart    = timestamp
            .hasAudioStart = true
        }
        else
        {
            try .fillAudioGap(timestamp)
        }

        if not .hasProbe
        {
            try .durationProbe.initialize(.soundEncoding(), .codecPrivate.toSlice())
            .hasProbe = true
        }

        let firstPacket = .audioPackets.count
        var offset      = payload
        for size in laceSizes
        {
            if size > Swag.U32.Max
            {
                fail InvalidFormatError{"Matroska audio packet exceeds the supported size"}
            }

            if offset > bytes.count or size > bytes.count - offset
            {
                fail InvalidFormatError{"Matroska audio packet is truncated"}
            }

            let frameCount = try .packetFrames(bytes[offset until offset + size])
            .audioPackets.add(SoundPacket{offset, cast(u32, size), frameCount})
            if .audioFrameCount > Swag.U64.Max - frameCount
            {
                fail OverflowError{"Matroska audio packet table is too large"}
            }

            .audioFrameCount += frameCount
            offset += size
        }

        .applyDiscardPadding(firstPacket, discardPadding)
    }

    // Returns the duration of a packet, and records its size when the container compressed it.
    private mtd packetFrames(stored: [..] const u8)->u32 fail
    {
        let frameBytes = .pcmFrameBytes()
        if frameBytes
        {
            if stored.count % frameBytes
            {
                fail InvalidFormatError{"Matroska PCM packet does not hold complete sample frames"}
            }

            return cast(u32, stored.count / frameBytes)
        }

        if not .isZlib and .headerStrip.isEmpty()
        {
            return try .durationProbe.frames(stored)
        }

        let packet = try .restoreSound(stored)
        if .isZlib
        {
            .inflatedSizes.add(cast(u32, packet.count))
        }

        return try .durationProbe.frames(packet.toSlice())
    }

    // Returns a sound packet as its decoder reads it.
    private mtd const restoreSound(stored: [..] const u8)->Array!{u8} fail
    {
        if .isZlib
        {
            return try inflateSoundPacket(stored, MaxInflatedBytes)
        }

        var result: #returntype
        result.reserve(.headerStrip.count + stored.count)
        result.add(.headerStrip.toSlice())
        result.add(stored)
        return result
    }

    // Forgets the packets indexed so far, for a reader that starts over from another place.
    mtd clearSound()
        where ends .audioPackets
        where ends .inflatedSizes
    {
        .audioPackets.clear()
        .inflatedSizes.clear()
        .hasOmittedSound = false
        .audioFrameCount = 0
        .audioStart      = 0
        .hasAudioStart   = false

        // The duration of a Vorbis packet depends on the one before it, which the new place does not have.
        .durationProbe.vorbis.previous = 0
    }

    // Adds the silence between the end of the sound indexed so far and a block starting at
    // `timestamp`, when the two are further apart than rounding explains.
    //
    // Sound packets play back to back, so without it every gap in a track shifts the sound after
    // it earlier on the timeline, and a track with regular gaps ends long before the picture.
    private mtd fillAudioGap(timestamp: s64) fail
    {
        let rate = .decodedSampleRate()
        let end  = cast(f64, .audioStart) + cast(f64, .audioFrameCount) * 1_000_000_000.0 / rate
        let gap  = cast(f64, timestamp) - end
        if gap <= (.hasOmittedSound ? TrimmedGapNanoseconds : AudioGapNanoseconds)
        {
            return
        }

        .hasOmittedSound = false
        var frames = cast(u64, Math.round(gap * rate / 1_000_000_000.0))
        if .audioFrameCount > Swag.U64.Max - frames
        {
            fail OverflowError{"Matroska audio packet table is too large"}
        }

        .audioFrameCount += frames
        while frames
        {
            let part = Math.min(frames, cast(u64, SilencePacketFrames))
            .audioPackets.add(SoundPacket{0, 0, cast(u32, part)})
            if .isZlib
            {
                .inflatedSizes.add(0)
            }

            frames -= part
        }
    }

    // Leaves out the samples a block declares as padding: at the end of the block for a positive
    // duration, and at its beginning for a negative one. A duration longer than one packet goes on
    // into the next ones of the block, which starts at packet `first`.
    private mtd applyDiscardPadding(first: u64, nanoseconds: s64)
    {
        let count  = .audioPackets.count - first
        let stated = Math.abs(cast(f64, nanoseconds)) * .decodedSampleRate() / 1_000_000_000.0
        var frames = cast(u64, Math.min(Math.round(stated), cast(f64, Swag.U32.Max)))
        for step in count
        {
            let packet = ref .audioPackets[first + (nanoseconds < 0 ? step : count - 1 - step)]
            let part   = cast(u32, Math.min(frames, cast(u64, packet.sampleFrameCount)))
            if nanoseconds < 0
            {
                packet.omittedBefore = part
            }
            else
            {
                packet.omittedAfter = part
            }

            packet.sampleFrameCount -= part
            .audioFrameCount        -= part
            frames -= part
            .hasOmittedSound        = .hasOmittedSound or part != 0
        }
    }

    // Returns the PCM packets without the frames left out of them, nor the first `leadingTrim` ones.
    private mtd const audiblePcmPackets(leadingTrim: u64)->Array!{SoundPacket}
    {
        let frameBytes = .pcmFrameBytes()
        var unheard    = leadingTrim
        var result: #returntype
        result.reserve(.audioPackets.count)
        for stored in .audioPackets
        {
            let cut   = cast(u32, Math.min(unheard, cast(u64, stored.sampleFrameCount)))
            let count = stored.sampleFrameCount - cut
            unheard -= cut
            if not count
            {
                continue
            }

            if not stored.byteSize
            {
                result.add({sampleFrameCount: count})
                continue
            }

            let skipped = cast(u64, stored.omittedBefore) + cut
            result.add({stored.sourceOffset + skipped * frameBytes, count * frameBytes, count})
        }

        return result
    }

    // Opens the sound indexed so far. `origin` is the segment time the timeline of the sound starts at;
    // sound from before it is not heard.
    mtd const openSound(path: string, bytes: [..] const u8, origin: s64)->SoundFile fail
    {
        // The time of a block does not count the codec delay, which comes on top of the time before the first
        // picture. A block that states a time before the segment can already count it.
        const Second = 1_000_000_000.0
        let rate      = .decodedSampleRate()
        let isEarly   = .audioStart < 0
        let beforeAll = isEarly ? Math.ceil(cast(f64, -.audioStart) * rate / Second) : 0.0
        let skipped   = Math.ceil(cast(f64, origin - Math.max(.audioStart, 0)) * rate / Second)
        let delay     = cast(f64, try .leadingTrimFrames())
        let unheard   = Math.max(delay, beforeAll) + skipped

        var timelineStart = cast(f64, .audioStart - origin) / Second
        var leadingTrim   = 0_u64
        if unheard < 0
        {
            timelineStart -= delay / rate
        }
        else
        {
            if unheard > cast(f64, Swag.U32.Max)
            {
                fail UnsupportedFormatError{"Matroska audio lead-in exceeds the supported trim range"}
            }

            // A track that ends before the first picture keeps its place in the list, and is silent.
            leadingTrim   = Math.min(cast(u64, Math.max(unheard, 0)), Math.max(.audioFrameCount, 1) - 1)
            timelineStart = isEarly ? Math.max(timelineStart + cast(f64, leadingTrim) / rate, 0) : 0
        }

        let sampleRate = cast(u32, Math.round(rate))
        if .pcmFrameBytes()
        {
            let packets = .audiblePcmPackets(leadingTrim)
            return try SoundFile.openPcmPacketStream(path, .soundEncoding(), sampleRate, .channels, packets.toSlice(), {
                timelineStartSeconds: timelineStart,
                displayName: .name.toString(),
                language: .language.toString()})
        }

        // AAC states its channel configuration in the decoder setup, and FLAC in its stream
        // information; Dolby and DTS hide it in the first packet.
        let encoding = .soundEncoding()
        let first    = .audioPackets[0]
        let packet   = try .restoreSound(bytes[first.sourceOffset until first.sourceOffset + first.byteSize])
        let header   = packet.toSlice()[until Math.min(packet.count, ElementaryFrameHeaderBytes)]

        // The first frame of a layered packet can have fewer speakers than the track has channels.
        let speakers = packetSpeakerMask(encoding, header)
        with var options: PacketStreamOptions
        {
            .leadingTrimFrames    = leadingTrim
            .speakerMask          = Swag.countOnes(speakers) == me.channels ? speakers : 0
            .timelineStartSeconds = timelineStart
            .displayName          = me.name.toString()
            .language             = me.language.toString()
            .packetPrefix         = me.headerStrip.toSlice()
            .inflatedSizes        = me.inflatedSizes.toSlice()
        }

        return try SoundFile.openPacketStream(path, encoding, sampleRate, .channels, .audioFrameCount, .audioPackets.toSlice(), .codecPrivate.toSlice(), options)
    }
}
