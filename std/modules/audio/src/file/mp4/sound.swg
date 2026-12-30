//! Format: Sound tracks of ISO Base Media files, MP4 and QuickTime.
//! Supported: PCM, G.711, ADPCM, AAC-LC, HE-AAC, ALAC, FLAC, Opus, Vorbis, AC-3, E-AC-3, DTS core, and MPEG Layers II and III, in the sample entries of MP4 and QuickTime, with edit lists, the priming that iTunes states, and the gaps between fragments.
//! Not supported: Encrypted sound, and MPEG frames that a QuickTime table cuts into samples of one frame each.
//! Role: This file maps a track to a sound, and turns its samples into a packet index.
//
#global #[Swag.StrictSafety]
#global namespace Mp4
#global public

using Core, Core.Errors

private const AlacAudioId  = fourCc('a'_u32, 'l'_u32, 'a'_u32, 'c'_u32)
private const Ac3AudioId   = fourCc('a'_u32, 'c'_u32, '-'_u32, '3'_u32)
private const Eac3AudioId  = fourCc('e'_u32, 'c'_u32, '-'_u32, '3'_u32)
private const Ac3ConfigId  = fourCc('d'_u32, 'a'_u32, 'c'_u32, '3'_u32)
private const OpusAudioId  = fourCc('O'_u32, 'p'_u32, 'u'_u32, 's'_u32)
private const OpusConfigId = fourCc('d'_u32, 'O'_u32, 'p'_u32, 's'_u32)
private const XiphAudioId  = fourCc('v'_u32, 'o'_u32, 'r'_u32, 'b'_u32)
private const MsVorbisId   = fourCc('m'_u32, 's'_u32, 'V'_u32, 'o'_u32)
private const FlacAudioId  = fourCc('f'_u32, 'L'_u32, 'a'_u32, 'C'_u32)
private const FlacConfigId = fourCc('d'_u32, 'f'_u32, 'L'_u32, 'a'_u32)

// Some writers put the private data of a codec here, whatever the codec.
private const GlobalConfigId = fourCc('g'_u32, 'l'_u32, 'b'_u32, 'l'_u32)

// QuickTime keeps the configuration of a sound in this box, below its sample entry.
private const WaveId = fourCc('w'_u32, 'a'_u32, 'v'_u32, 'e'_u32)

// The names of DTS streams that have a core, and of lossless ones that can have none.
private const DtsCodecIds: [3] u32 = [
    fourCc('d'_u32, 't'_u32, 's'_u32, 'l'_u32),
    fourCc('d'_u32, 't'_u32, 's'_u32, 'c'_u32),
    fourCc('d'_u32, 't'_u32, 's'_u32, 'h'_u32)]

// QuickTime names MPEG audio directly, or by its number in WAVE files.
private const MpegCodecIds: [3] u32 = [
    fourCc('.'_u32, 'm'_u32, 'p'_u32, '3'_u32),
    fourCc('m'_u32, 's'_u32, 0, 0x55),
    fourCc('m'_u32, 's'_u32, 0, 0x50)]

// Elementary-stream descriptors contain only a few nested headers and the codec configuration.
private const MaxSoundConfigBytes = 64 * 1024_u64

// The smallest MPEG audio frame is longer than this.
private const MpegHeaderBytes = 4_u32

// Where a packet that shares its sample with others is.
#[Swag.NoDoc]
struct PacketPlace
{
    public
    {
        sample:       u32
        framesBefore: u32     // Sample frames of the packets before it in the sample.
    }
}

// The packets of a sound track in decoding order.
#[Swag.NoDoc]
struct SoundPackets
{
    public
    {
        packets:         Array!{SoundPacket}
        places:          Array!{PacketPlace}     // By packet, or empty when each sample is one packet.
        frameCount:      u64     // Sample frames that all of them decode to.
        maxPacketFrames: u32
        firstSample:     u32     // The first sample that decodes to sound. Vorbis starts with one that only prepares it.
    }
}

// Turns the Opus configuration of MP4 into the header of an Ogg stream, which the decoder takes.
private func opusHeader(config: [..] const u8)->Array!{u8}
{
    const FixedSize = 11_u64
    var result: #returntype
    if config.count < FixedSize or config[0] != 0
    {
        return result
    }

    result.add(cast([..] const u8, "OpusHead"))
    result.add([1_u8, config[1], config[3], config[2], config[7], config[6], config[5], config[4], config[9], config[8]])
    result.add(config[FixedSize - 1 until])
    return result
}

#[Swag.NoDoc]
impl ITrackReader for Track
{
    mtd impl readChild(source: *ByteSource, parent: u32, box: Box) fail
        where ends me
        where ends source.window
    {
        // Only sound is played, and the tables of the other tracks can be long.
        if box.kind == MediaInfoId and .handler != AudioHandlerId
        {
            return
        }

        if try .readBox(source, parent, box)
        {
            try readTrackBoxes(source, box.kind, box.end, me)
        }
    }
}

#[Swag.NoDoc]
impl Track
{
    // Returns whether the track holds a sound that this module decodes.
    mtd const isDecodedSound()->bool
    {
        if .encoding == .Unknown or packetEncodingNeedsConfig(.encoding) and .soundConfig.isEmpty()
        {
            return false
        }

        // QuickTime can count one sample for each instant, whatever frame holds it.
        return .encoding != .Mp3 or not .hasTooManySamples and (.sizes.isEmpty() or .sizes[0] > MpegHeaderBytes)
    }

    // Reads the first sample entry of a sound track. The samples that use another one are refused later.
    mtd parseSoundDescription(source: *ByteSource, end: u64) fail
        where ends .soundConfig
        where ends source.window
        where ends .channelOrder
    {
        if 8 > end - source.position()
        {
            fail InvalidFormatError{"MP4 sample-description box is truncated"}
        }

        discard try readFullBox(source)
        if not (try source.readBigEndian!{u32}())
        {
            fail InvalidFormatError{"MP4 track has no sample description"}
        }

        try .parseAudioDescription(source, try readBox(source, end))
    }

    // Returns the encoding that the name of a sample entry states. `mp4a` leaves it to its descriptor.
    private mtd const namedEncoding()->SoundFileEncoding
    {
        switch .codec
        {
        case Ac3AudioId:  return .Ac3
        case Eac3AudioId: return .Eac3
        case AlacAudioId: return .Alac
        case OpusAudioId: return .Opus
        case FlacAudioId: return .Flac
        case XiphAudioId, MsVorbisId: return .Vorbis
        }

        if Slice.contains(DtsCodecIds, .codec)
        {
            return .Dts
        }

        return Slice.contains(MpegCodecIds, .codec) ? .Mp3 : .Unknown
    }

    // Reads an audio sample entry and locates the configuration of its decoder.
    mtd parseAudioDescription(source: *ByteSource, entry: Box) fail
        where ends .soundConfig
        where ends .channelOrder
        where ends source.window
    {
        const AudioSampleEntrySize = 28_u64
        if AudioSampleEntrySize > entry.end - entry.data
        {
            fail InvalidFormatError{"MP4 audio sample entry is truncated"}
        }

        .codec = entry.kind
        try source.seek(entry.data + 8)
        let version = try source.readBigEndian!{u16}()
        try source.skip(6)
        .channelCount = try source.readBigEndian!{u16}()
        .sampleBits   = try source.readBigEndian!{u16}()
        try source.skip(4)

        // The field cannot hold a rate above 65,535 Hz. Writers put zero there, and the first packet has the rate.
        .sampleRate     = try source.readBigEndian!{u32}() >> 16
        .hasDescription = true
        if .codec != AlacAudioId and .codec != FlacAudioId and not .channelCount
        {
            fail InvalidFormatError{"MP4 audio track needs channels"}
        }

        // Other sound is left out, and the tracks beside it stay readable.
        let encoding = .namedEncoding()
        if .codec != Mpeg4AudioId and encoding == .Unknown and not .isNamedChunked()
        {
            return
        }

        var childStart = entry.data + AudioSampleEntrySize
        switch version
        {
        case 0:
            break

        case 1:

            // A later edition of MP4 reuses this number, and adds no field.
            childStart += .isIsoPcm() ? 0_u64 : 16_u64

        case 2:

            // QuickTime puts fixed values in the fields above, and the real ones after them.
            const LongEntrySize = 64_u64
            if LongEntrySize > entry.end - entry.data
            {
                fail InvalidFormatError{"MP4 audio sample entry is truncated"}
            }

            let size     = try source.readBigEndian!{u32}()
            let rate     = cast #bit(f64, try source.readBigEndian!{u64}())
            let channels = try source.readBigEndian!{u32}()
            if size < BoxHeaderSize + LongEntrySize or
               not (rate >= 1 and rate <= cast(f64, Swag.S32.Max)) or
               not channels
            {
                fail InvalidFormatError{"MP4 audio track needs channels and a sample rate"}
            }

            .sampleRate   = cast(u32, Math.round(rate))
            .channelCount = channels
            childStart    = entry.data + size - BoxHeaderSize

        default:
            fail UnsupportedFormatError{"MP4 audio sample-entry version is unsupported"}
        }

        if childStart > entry.end
        {
            fail InvalidFormatError{"MP4 audio sample entry is truncated"}
        }

        if .isNamedChunked()
        {
            try .parseChunkedDescription(source, version, entry.data + AudioSampleEntrySize, childStart, entry.end)
            return
        }

        switch encoding
        {
        case .Ac3:
            try .parseAc3Description(source, childStart, entry.end)

        case .Alac:
            try .parseAlacDescription(source, childStart, entry.end)

        case .Opus:
            try .parseOpusDescription(source, childStart, entry.end)

        case .Flac:
            try .parseFlacDescription(source, childStart, entry.end)

        case .Vorbis:
            try .parseVorbisDescription(source, childStart, entry.end)

        case .Unknown:
            let config = try findSoundBox(source, childStart, entry.end, ElementaryStreamId)
            if config.kind
            {
                try .parseSoundDescriptor(source, config.end)
            }

        default:
            .encoding = encoding
        }
    }

    // Reads the configuration of an ALAC track, which QuickTime keeps in a `wave` box, alone or in boxes.
    //
    // The entry cannot state a rate above 65,535 Hz, and names 16 bits for any width, so the
    // configuration replaces what it says.
    mtd parseAlacDescription(source: *ByteSource, start, end: u64) fail
        where ends .soundConfig
        where ends source.window
    {
        var position = start
        while position + BoxHeaderSize <= end
        {
            try source.seek(position)
            let child = try readBox(source, end)
            position = child.end
            if child.kind != WaveId and child.kind != AlacAudioId
            {
                continue
            }

            if child.kind == AlacAudioId
            {
                if FullBoxSize > child.end - child.data
                {
                    fail InvalidFormatError{"MP4 ALAC configuration is truncated"}
                }

                discard try readFullBox(source)
            }

            var record: Array!{u8}
            record.resize(Math.min(child.end - source.position(), MaxSoundConfigBytes))
            try source.readExact(record.toSlice())
            var format = try alacFormat(record.toSlice())
            .sampleRate   = format.sampleRate
            .channelCount = format.channels
            .sampleBits   = format.sampleBits
            .soundConfig  = #move format.decoderConfig
            .encoding     = .Alac
            return
        }
    }

    // Reads the entry of an AC-3 track. Its frames carry their own decoder state.
    private mtd parseAc3Description(source: *ByteSource, start, end: u64) fail
    {
        let config = try findSoundBox(source, start, end, Ac3ConfigId)
        if not config.kind
        {
            fail InvalidFormatError{"MP4 AC-3 sample entry has no decoder configuration"}
        }

        if config.end - config.data != 3
        {
            fail InvalidFormatError{"MP4 AC-3 decoder configuration must contain three bytes"}
        }

        .encoding = .Ac3
    }

    // Reads the entry of an Opus track, which decodes to 48 kHz whatever rate it states.
    private mtd parseOpusDescription(source: *ByteSource, start, end: u64) fail
    {
        const ChannelsAt = 9_u64
        const PreSkipAt  = 10_u64
        var header = opusHeader((try readSoundConfig(source, start, end, OpusConfigId)).toSlice())
        if header.isEmpty()
        {
            return
        }

        .encoding     = .Opus
        .sampleRate   = 48_000
        .channelCount = header[ChannelsAt]
        .preSkip      = cast(u32, header[PreSkipAt]) | (cast(u32, header[PreSkipAt + 1]) << 8)
        .soundConfig  = #move header
    }

    // Reads the entry of a FLAC track, whose rate and width come from the stream information.
    private mtd parseFlacDescription(source: *ByteSource, start, end: u64) fail
    {
        var config = try readSoundConfig(source, start, end, FlacConfigId)
        if config.count <= FullBoxSize
        {
            return
        }

        config.remove(0, FullBoxSize)
        let info = try Flac.streamInfo(config.toSlice())
        .encoding     = .Flac
        .sampleRate   = info.sampleRate
        .channelCount = info.channels
        .sampleBits   = info.bitsPerSample
        .soundConfig  = #move config
    }

    // Reads the entry of a Vorbis track of QuickTime. Its three headers fill a box of their own, or the `wave` box.
    private mtd parseVorbisDescription(source: *ByteSource, start, end: u64) fail
    {
        // Two sizes come before the headers. The first byte of a `wave` box that holds boxes is a zero.
        const HeaderSizes = 2_u8
        var config = try readSoundConfig(source, start, end, WaveId)
        if config.isEmpty() or config[0] != HeaderSizes
        {
            config = try readSoundConfig(source, start, end, GlobalConfigId)
        }

        if not config.isEmpty() and config[0] == HeaderSizes
        {
            .encoding    = .Vorbis
            .soundConfig = #move config
        }
    }

    // Reads an MPEG-4 systems descriptor, which names the codec and can hold its configuration.
    #[Swag.Propagate]
    mtd parseSoundDescriptor(source: *ByteSource, end: u64) fail
        where ends .soundConfig
        where ends source.window
    {
        if FullBoxSize > end - source.position()
        {
            fail InvalidFormatError{"MP4 elementary-stream box is truncated"}
        }

        discard readFullBox(source)
        var bytes: Array!{u8}
        bytes.resize(Math.min(end - source.position(), MaxSoundConfigBytes))
        source.readExact(bytes.toSlice())
        var descriptor = readElementaryStreamDescriptor(bytes.toSlice())
        switch descriptor.objectType
        {
        case Mpeg4AudioObjectType:  .encoding = .AacLc
        case VorbisAudioObjectType: .encoding = .Vorbis
        case Mpeg2AudioObjectType, Mpeg1AudioObjectType: .encoding = .Mp3
        case Ac3AudioObjectType:    .encoding = .Ac3
        case Eac3AudioObjectType:   .encoding = .Eac3
        case DtsAudioObjectType:    .encoding = .Dts
        }

        if packetEncodingNeedsConfig(.encoding)
        {
            .soundConfig = #move descriptor.decoderConfig
        }
    }

    // Expands this track like [[buildSoundPackets]], and states the rate and the channels it decodes to.
    //
    // The sample entry of an HE-AAC track describes the coded channels in some files and the decoded
    // sound in others.
    mtd describeSound(source: *ByteSource)->SoundPackets fail
        where ends source.window
    {
        if .packetBytes
        {
            return try .buildChunkedPackets(source)
        }

        let coded = catch aacFormat(.soundConfig.toSlice(), source, []) orelse {}
        if .encoding != .AacLc or not coded.coreSampleRate
        {
            return try .buildSoundPackets(source)
        }

        // The packet durations are those of the coded channels at first.
        .sampleRate   = coded.coreSampleRate
        .channelCount = coded.coreChannels
        var result  = try .buildSoundPackets(source)
        let decoded = try aacFormat(.soundConfig.toSlice(), source, result.packets.toSlice())
        let scale   = decoded.packetFrames / decoded.coreFrames
        .sampleRate   = decoded.sampleRate
        .channelCount = decoded.channels
        .isHeAac      = decoded.usesBandReplication
        for ref packet in result.packets
        {
            packet.sampleFrameCount *= scale
        }

        result.frameCount      *= scale
        result.maxPacketFrames *= scale
        return result
    }

    // Measures the packets of this track and adds them to the index that std/audio plays from.
    //
    // The duration a sample table states is a presentation time, and a writer is free to spread it
    // across packets so that a track's total lands on a clock it cares about. What a packet decodes
    // to is the codec's business, not the container's: AAC access units have a fixed duration,
    // and the packets of the other codecs state theirs. The table is still required to
    // describe every packet, because a table that does not is a broken one.
    private mtd buildSoundPackets(source: *ByteSource)->SoundPackets fail
    {
        let frames = try .buildFrames(source.size())
        var result: #returntype
        result.packets.reserve(frames.count)

        var timed = 0_u64
        for timing in .times
        {
            timed += timing.sampleCount
        }

        if timed != frames.count
        {
            fail InvalidFormatError{"MP4 audio timing does not describe every packet"}
        }

        let coded     = catch aacFormat(.soundConfig.toSlice(), source, []) orelse {}
        let aacFrames = coded.coreFrames ? coded.coreFrames : AacFrameSamples
        var durations: PacketDurationProbe
        for frame, index in frames
        {
            var frameSamples = aacFrames
            if .encoding != .AacLc
            {
                try source.seek(frame.offset)
                let size   = Math.min(frame.size, ElementaryFrameHeaderBytes)
                let header = (try source.peek(size))[until size]
                if not index
                {
                    try .readFirstPacket(header)
                    try durations.initialize(.encoding, .soundConfig.toSlice())
                }

                frameSamples = try durations.frames(header)
            }

            if not result.frameCount
            {
                result.firstSample = cast(u32, index)
            }
            else if .fragments.count
            {
                try .fillGap(ref result, index, frameSamples)
            }

            if .encoding == .Eac3
            {
                try .addEnhancedPackets(source, frame, cast(u32, index), ref result)
            }
            else
            {
                .addPacket(ref result, SoundPacket{frame.offset, cast(u32, frame.size), frameSamples})
            }
        }

        return result
    }

    mtd addPacket(result: *SoundPackets, packet: SoundPacket)
        where ends result.packets
    {
        result.packets.add(packet)
        result.frameCount      += packet.sampleFrameCount
        result.maxPacketFrames = Math.max(result.maxPacketFrames, packet.sampleFrameCount)
    }

    // Takes the layer, the rate and the channels from the first packet, for the codecs that state them there.
    // The sample entry often counts two channels for any sound.
    private mtd readFirstPacket(header: [..] const u8) fail
    {
        if .encoding == .Mp3
        {
            .encoding = mpegAudioEncoding(header)
        }

        switch .encoding
        {
        case .Mp3, .Mp2, .Ac3, .Eac3, .Dts:
            let frame = try elementaryFrame(.encoding, header)
            .sampleRate   = frame.sampleRate
            .channelCount = frame.channels
            .speakerMask  = packetSpeakerMask(.encoding, header)

        default:
            break
        }
    }

    // Adds silence for what the fragments leave out before sample `index`, since they state the time of each one.
    mtd fillGap(result: *SoundPackets, index: u64, frameSamples: u32) fail
        where ends result.packets
        where ends result.places
    {
        let elapsed = cast(f64, .fragments[index].decodeTime - .fragments[result.firstSample].decodeTime) * .sampleRate / .timescale
        let missing = elapsed - cast(f64, result.frameCount)
        if missing < frameSamples
        {
            return
        }

        if missing > Swag.U32.Max
        {
            fail UnsupportedFormatError{"MP4 fragments leave a gap in the sound longer than 32 bits of samples"}
        }

        var silence = cast(u32, missing)
        result.frameCount += silence
        while silence
        {
            let part = Math.min(silence, SilencePacketFrames)
            result.packets.add({0, 0, part})
            if .encoding == .Eac3 or .packetBytes
            {
                result.places.add({cast(u32, index), 0})
            }

            silence -= part
        }
    }

    // Adds the packets of one E-AC-3 sample. It lasts six blocks, which short frames divide, and each packet
    // is a frame of the first programme with the dependent ones after it.
    private mtd addEnhancedPackets(source: *ByteSource, sample: FrameEntry, index: u32, result: *SoundPackets) fail
        where ends source.window
        where ends result.packets
        where ends result.places
        where result.packets apart from source
        where result.places apart from source
    {
        var offset       = 0_u64
        var framesBefore = 0_u32
        while offset < sample.size
        {
            try source.seek(sample.offset + offset)
            let size  = Math.min(sample.size - offset, ElementaryFrameHeaderBytes)
            let frame = try elementaryFrame(.Eac3, (try source.peek(size))[until size])
            if not frame.byteSize or frame.byteSize > sample.size - offset
            {
                fail InvalidFormatError{"MP4 E-AC-3 sample ends inside a frame"}
            }

            if frame.sampleFrames
            {
                .addPacket(result, SoundPacket{sample.offset + offset, frame.byteSize, frame.sampleFrames})
                result.places.add({index, framesBefore})
                framesBefore += frame.sampleFrames
            }
            else if offset
            {
                result.packets.backPtr().byteSize += frame.byteSize
            }
            else
            {
                fail InvalidFormatError{"MP4 E-AC-3 sample starts with a dependent frame"}
            }

            offset += frame.byteSize
        }
    }

    // Returns the media time of the last packet, in ticks.
    private mtd const packetTime(packets: *const SoundPackets, times: [..] const s64)->f64
    {
        let last = packets.packets.count - 1
        if packets.places.isEmpty()
        {
            return cast(f64, times[last])
        }

        let place = packets.places[last]
        return cast(f64, times[place.sample]) + cast(f64, place.framesBefore) * .timescale / .sampleRate
    }

    // Places the decoded sound of the track on the timeline of the reader.
    //
    // `movieOrigin` is the reader's time at the start of the movie timeline, in seconds. Returns
    // false when all of the sound comes before that timeline starts. Packets after the end of the
    // edit list leave `packets`.
    private mtd placeSound(source: *ByteSource, movieTimescale: u32, movieOrigin: f64, packets: *SoundPackets, options: *PacketStreamOptions)->bool fail
    {
        const FrameTolerance = 0.001_f64
        if not .timescale
        {
            fail InvalidFormatError{"MP4 audio track has no media timescale"}
        }

        let times      = try .sampleTimes()
        let mediaStart = cast(f64, times[packets.firstSample]) / .timescale
        var start      = movieOrigin + mediaStart
        let edits      = catch readEditSegments(source, .editList, movieTimescale, .timescale) orelse {}
        if edits.isEmpty()
        {
            // An edit list leaves out the frames that an Opus stream starts with. Without one, its own header does.
            start -= cast(f64, .preSkip) / .sampleRate
        }

        for edit in edits where not edit.isEmpty
        {
            start += edit.movieStart - edit.mediaStart

            // Packets that start after the edit are left out. The header of a fragmented movie does
            // not tell where its sound ends.
            if edits.count == 1 and edit.duration > 0 and .fragments.isEmpty()
            {
                let mediaEnd = (edit.mediaStart + edit.duration) * .timescale
                while packets.packets.count > 1 and .packetTime(packets, times.toSlice()) >= mediaEnd
                {
                    packets.frameCount -= packets.packets.back().sampleFrameCount
                    packets.packets.removeBack()
                    if packets.places.count
                    {
                        packets.places.removeBack()
                    }
                }
            }

            // The padding of the last packet is left out too.
            let audible   = edit.duration * .sampleRate
            let remaining = cast(f64, packets.frameCount) - (edit.mediaStart - mediaStart) * .sampleRate
            if edits.count == 1 and
               audible > 0 and
               audible <= remaining and
               remaining - audible < packets.maxPacketFrames
            {
                options.trailingTrimFrames = cast(u64, remaining - Math.ceil(audible - FrameTolerance) + FrameTolerance)
            }

            break
        }

        // What comes before the timeline is decoded and left out. Times are fractions of a clock,
        // so a frame boundary computed from them can miss by less than the tolerance.
        if start < 0
        {
            let leading = Math.ceil(-start * .sampleRate - FrameTolerance)
            if leading >= packets.frameCount - options.trailingTrimFrames
            {
                return false
            }

            options.leadingTrimFrames = cast(u64, leading)
            start += leading / .sampleRate
        }

        options.timelineStartSeconds = Math.max(start, 0.0)
        return true
    }

    // Opens the sound of this track, which starts `movieOrigin` seconds after the timeline of the reader.
    //
    // `isOpen` is false when all of the sound comes before that timeline, and there is no sound then.
    //
    // `gapless` is the priming that a tag states. It applies to a track without an edit list.
    mtd openSound(source: *ByteSource, movieTimescale: u32, movieOrigin: f64, gapless: GaplessTag = {})->struct { isOpen: bool, sound: SoundFile } fail
        where result from nothing
        where ends source.window
    {
        var packets = try .describeSound(source)
        if not .sampleRate
        {
            fail InvalidFormatError{"MP4 audio track needs a sample rate"}
        }

        var options = PacketStreamOptions{speakerMask: .speakerMask,
                                          channelOrder: .channelOrder.toSlice(),
                                          hasUnmappedLayout: .isUnmapped}
        if not try .placeSound(source, movieTimescale, movieOrigin, ref packets, ref options)
        {
            return {false, {}}
        }

        if not .editList.kind
        {
            gapless.trim(ref packets, ref options)
        }

        var sound: SoundFile
        if .packetBytes and pcmSampleBits(.encoding)
        {
            sound = try .openChunkedPcm(source.path(), ref packets, ref options)
        }
        else
        {
            sound = try SoundFile.openPacketStream(source.path(), .encoding, .sampleRate, .channelCount, packets.frameCount, packets.packets.toSlice(), .soundConfig.toSlice(), options)
        }

        sound.incomplete = .isCut
        return {true, #move sound}
    }
}

// Finds a box below a sound sample entry, inside the `wave` box of QuickTime too, and seeks its data.
//
// The box is empty when there is none.
private func findSoundBox(source: *ByteSource, start, end: u64, kind: u32)->Box fail
{
    var position = start
    while position + BoxHeaderSize <= end
    {
        try source.seek(position)
        let child = try readBox(source, end)
        if child.kind == kind
        {
            return child
        }

        // The children of a `wave` box come next, and then the boxes after it.
        position = child.kind == WaveId ? child.data : child.end
    }

    return {}
}

// Reads the content of a configuration box, which is empty when the entry has none.
#[Swag.NoDoc]
func readSoundConfig(source: *ByteSource, start, end: u64, kind: u32)->Array!{u8} fail
    where ends source.window
{
    var result: #returntype
    let box = try findSoundBox(source, start, end, kind)
    if box.kind
    {
        result.resize(Math.min(box.end - box.data, MaxSoundConfigBytes))
        try source.readExact(result.toSlice())
    }

    return result
}
