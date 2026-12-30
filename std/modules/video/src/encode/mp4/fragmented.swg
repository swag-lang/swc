//! Format: ISO Base Media File Format (MP4) fragmented writer.
//! Supported: H.264 video with up to four AAC-LC audio tracks, bounded packet groups, an optional final video key-frame index, and interruption-safe completed fragments.
//! Not supported: Timed metadata and encryption.
//! Role: This file writes an initialization movie followed by bounded `moof`/`mdat` pairs.
//
#global namespace Mp4
#global export

using Core, Core.Errors, Audio.Mp4

private const MovieExtendsId                    = fourCc('m'_u32, 'v'_u32, 'e'_u32, 'x'_u32)
private const TrackExtendsId                    = fourCc('t'_u32, 'r'_u32, 'e'_u32, 'x'_u32)
private const MovieFragmentId                   = fourCc('m'_u32, 'o'_u32, 'o'_u32, 'f'_u32)
private const MovieFragmentHeaderId             = fourCc('m'_u32, 'f'_u32, 'h'_u32, 'd'_u32)
private const TrackFragmentId                   = fourCc('t'_u32, 'r'_u32, 'a'_u32, 'f'_u32)
private const TrackFragmentHeaderId             = fourCc('t'_u32, 'f'_u32, 'h'_u32, 'd'_u32)
private const DecodeTimeId                      = fourCc('t'_u32, 'f'_u32, 'd'_u32, 't'_u32)
private const TrackRunId                        = fourCc('t'_u32, 'r'_u32, 'u'_u32, 'n'_u32)
private const AvcSampleEntryId                  = fourCc('a'_u32, 'v'_u32, 'c'_u32, '1'_u32)
private const Iso6BrandId                       = fourCc('i'_u32, 's'_u32, 'o'_u32, '6'_u32)
private const SoundMediaHeaderId                = fourCc('s'_u32, 'm'_u32, 'h'_u32, 'd'_u32)
private const MovieFragmentRandomAccessId       = fourCc('m'_u32, 'f'_u32, 'r'_u32, 'a'_u32)
private const TrackFragmentRandomAccessId       = fourCc('t'_u32, 'f'_u32, 'r'_u32, 'a'_u32)
private const MovieFragmentRandomAccessOffsetId = fourCc('m'_u32, 'f'_u32, 'r'_u32, 'o'_u32)
private const EditContainerId                   = fourCc('e'_u32, 'd'_u32, 't'_u32, 's'_u32)
private const EditListId                        = fourCc('e'_u32, 'l'_u32, 's'_u32, 't'_u32)
private const FreeBoxId                         = fourCc('f'_u32, 'r'_u32, 'e'_u32, 'e'_u32)

// Samples that every AAC-LC access unit of this writer decodes to.
private const AacPacketFrames = 1_024_u32

private struct BufferedPacket
{
    size:              u32
    decodeTime:        u64
    duration:          u32
    compositionOffset: s32
    isKeyFrame:        bool
}

internal struct RandomAccessEntry
{
    time:         u64
    moofOffset:   u64
    sampleNumber: u64
}

// Controls how encoded packets are grouped into MP4 fragments.
struct FragmentedOptions
{
    public maxPacketsPerFragment:      u32  = 1         // Video packets per fragment, at most 1024.
    public maxBufferedBytes:           u32  = 4 * 1024 * 1024     // Buffered payload limit per track.
    public maxAudioPacketsPerFragment: u32  = 1         // AAC packets per fragment, at most 1024.
    public writeRandomAccessIndex:     bool = false     // Append a video key-frame index at end(); temporary disk space grows with its entries.
}

// Describes one AAC-LC sound track to add when the fragmented MP4 file is created.
//
// `decoderConfig` is a borrowed two-byte MPEG-4 AudioSpecificConfig. Its sample rate and channel
// configuration must match `sampleRate` and `channelCount`; the writer copies it before returning.
struct FragmentedAudioConfig
{
    public sampleRate:    u32     // Sound sample frames per second, matching the AAC configuration.
    public channelCount:  u16     // One or two channels.
    public decoderConfig: [..] const u8 = []     // Borrowed AAC-LC AudioSpecificConfig.
}

// Selects the audible part of one decoded AAC track, in its sample-rate clock.
//
// Encoded packets may retain preceding transform history and a padded final packet. These
// samples remain in the file but are omitted from the track's presentation edit. The end must
// lie within its last encoded packet; extra trailing packets must be removed before publication.
struct AudioPresentationRange
{
    public firstSample: u64     // First decoded sample frame to present, on the track's media clock.
    public sampleCount: u64     // Audible sample frames; zero requires an empty track.
}

private struct FragmentedAudioTrack
{
    config:         Array!{u8}
    pendingPackets: Array!{BufferedPacket}
    pendingData:    Array!{u8}
    packetCount:    u64
    sampleRate:     u32
    channels:       u16
    nextTime:       u64
    hasPackets:     bool
    editOffset:     u64
}

// Writes H.264 and optional AAC-LC access units to a fragmented MP4 file.
//
// The caller supplies an AVC decoder configuration (`avcC`) with four-byte NAL lengths and submits
// access units in decode order through [[Video.Mp4.FragmentedWriter.addPacket]]. By default every
// call writes and flushes one `moof`/`mdat` pair. [[Video.Mp4.FragmentedOptions]] can group video
// and AAC packets per track within fixed byte and count limits. [[Video.Mp4.FragmentedWriter.flush]]
// completes all pending groups. The first video packet must be a key frame. Video timestamps use
// the `timescale` given at creation.
//
// [[Video.Mp4.FragmentedWriter.createWithAudioTracks]] adds up to four AAC-LC tracks. Audio packets
// are submitted separately and may be interleaved with video calls. A final key-frame index can
// be requested in the options; sequential playback and recovery of complete fragments work before
// [[Video.Mp4.FragmentedWriter.end]]. [[Video.Reader]] scans fragment headers and ignores a partial
// final fragment or index after at least one complete video fragment. A failed output operation
// ends the writer; later mutations re-raise the original failure rather than appending to partial
// output.
#[Swag.NoCopy]
struct FragmentedWriter
{
    private
    {
        sink:            ByteSink
        indexStream:     File.FileStream
        indexPath:       String
        indexCount:      u32
        config:          Array!{u8}
        audioTracks:     Array!{FragmentedAudioTrack}
        pendingPackets:  Array!{BufferedPacket}
        pendingData:     Array!{u8}
        options:         FragmentedOptions
        width:           u16
        height:          u16
        timescale:       u32
        movieTimescale:  u32
        videoEditOffset: u64
        sequence:        u32
        videoPackets:    u64
        nextDecodeTime:  u64
        hasPackets:      bool
        isEnded:         bool
        isFailed:        bool
        failureError:    Swag.Error
    }
}

impl FragmentedWriter
{
    // Returns bytes accepted by the output sink so far.
    //
    // This includes the initialization movie, completed fragments, an optional final index, and
    // existing bytes when a recording was resumed.
    // Pending video and AAC groups are excluded. Call `flush` first to include every submitted
    // packet and obtain the current complete file size.
    mtd const writtenByteCount()->u64 => .sink.position()

    // Returns the decode-time end of the last submitted video packet in video timescale ticks.
    //
    // The value is zero before the first video packet. It advances even when that packet is still
    // in a pending group, so a recorder can check its time threshold before flushing or splitting.
    mtd const videoEndTime()->u64 => .nextDecodeTime

    // Returns the number of video packets successfully submitted, including pending packets.
    mtd const videoPacketCount()->u64 => .videoPackets

    // Returns the number of packets submitted to an AAC track, including pending packets.
    mtd const audioPacketCount(trackIndex: u32)->u64 fail
    {
        if trackIndex >= .audioTracks.count
        {
            fail BadParameterError{"fragmented MP4 has no audio track at this index"}
        }

        return .audioTracks[trackIndex].packetCount
    }

    // Returns the decode-time end of an AAC track in its own sample-rate ticks.
    //
    // An empty track returns zero. This includes submitted packets still in a pending group.
    mtd const audioEndTime(trackIndex: u32)->u64 fail
    {
        if trackIndex >= .audioTracks.count
        {
            fail BadParameterError{"fragmented MP4 has no audio track at this index"}
        }

        return .audioTracks[trackIndex].nextTime
    }

    // Creates a fragmented H.264 MP4 file and writes its initialization movie.
    //
    // `avcConfig` is a complete AVCDecoderConfigurationRecord with four-byte NAL lengths and is
    // copied. `timescale` is positive ticks per second. Width and height must fit a visual sample
    // entry. `options` limits a group to at most 1024 packets and bounds buffered payload bytes.
    // A packet above the byte bound is written alone. An indexed file uses temporary disk storage
    // for key-frame entries until `end` and keeps writer memory bounded. Failure may leave a partial
    // destination file.
    func create(fileName: string, width, height: s32, timescale: u32, avcConfig: [..] const u8, options: FragmentedOptions = {})->FragmentedWriter fail
        where result from nothing
            => try createConfigured(fileName, width, height, timescale, avcConfig, [], options)

    // Creates a fragmented MP4 file with H.264 video and one AAC-LC sound track.
    //
    // Audio packets use `audio.sampleRate` ticks per second and carry 1024 samples each. The
    // `avcConfig` and `audio.decoderConfig` slices are copied. Submit sound through
    // [[Video.Mp4.FragmentedWriter.addAudioPacket]] after creation.
    func createWithAudio(fileName: string, width, height: s32, timescale: u32, avcConfig: [..] const u8, audio: FragmentedAudioConfig, options: FragmentedOptions = {})->FragmentedWriter fail
        where result from nothing
    {
        if not audio.decoderConfig.count
        {
            fail BadParameterError{"fragmented MP4 AAC configuration is empty"}
        }

        let tracks: [1] FragmentedAudioConfig = [audio]
        return try createWithAudioTracks(fileName, width, height, timescale, avcConfig, Swag.makeSlice(ref tracks[0], 1), options)
    }

    // Creates a fragmented H.264 MP4 file with up to four independent AAC-LC sound tracks.
    //
    // Each track has its own sample-rate timescale and packet sequence. The configurations are
    // copied before returning. Use the zero-based `trackIndex` in
    // [[Video.Mp4.FragmentedWriter.addAudioPacket]] to select the destination track.
    func createWithAudioTracks(fileName: string, width, height: s32, timescale: u32, avcConfig: [..] const u8, audioTracks: [..] const FragmentedAudioConfig, options: FragmentedOptions = {})->FragmentedWriter fail
        where result from nothing
    {
        if not audioTracks.count or audioTracks.count > 4
        {
            fail BadParameterError{"fragmented MP4 needs one to four AAC tracks"}
        }

        return try createConfigured(fileName, width, height, timescale, avcConfig, audioTracks, options)
    }

    // Resumes a stopped file produced by this writer after its last complete fragment.
    //
    // Complete video and AAC packets remain in place. An incomplete final box or an existing
    // `mfra` index is removed; completed presentation edits are reverted to reserved `free`
    // boxes so newly appended packets cannot inherit a stale end time. A new index is written
    // at `end` when requested in `options`.
    // The scan and optional key-frame spool use bounded memory. The file must stay unchanged
    // during the scan. At least one complete video fragment is required. Validation happens
    // before truncation; an I/O failure after truncation may leave a playable media prefix.
    func resume(fileName: string, options: FragmentedOptions = {})->FragmentedWriter fail
    {
        try validateOptions(options)
        let originalSize = (try File.info(fileName)).size
        var cursor       = try FragmentedPacketCursor.open(fileName)
        defer cursor.close()
        try validateAvcConfig(cursor.avcConfig())

        with var result: #returntype
        {
            .width           = cast(u16, cursor.width())
            .height          = cast(u16, cursor.height())
            .timescale       = cursor.timescale()
            .movieTimescale  = cursor.movieTimescale()
            .videoEditOffset = cursor.videoEditOffset()
            .options         = options
            .config.add(cursor.avcConfig())
            .audioTracks.reserve(cursor.audioTrackCount())
            for index in cursor.audioTrackCount()
            {
                let audio = try cursor.audioTrack(index)
                try validateAudioConfig(audio)
                var track: FragmentedAudioTrack
                track.sampleRate = audio.sampleRate
                track.channels   = audio.channelCount
                track.editOffset = cursor.audioEditOffset(index)
                track.config.add(audio.decoderConfig)
                .audioTracks.add(#move track)
            }

            if options.writeRandomAccessIndex
            {
                .indexPath = Path.combine(Env.getSpecialDirectory(.Temp),
                                          Format.toString("swag-mp4-index-%.tmp", Guid128.random()))
                .indexStream = try File.open(.indexPath.toString(), .CreateNew, .ReadWrite, .Zero)
            }
        }

        var packet: FragmentedCursorPacket
        var lastFragment = Swag.U64.Max
        while try cursor.nextPacket(ref packet)
        {
            if packet.fragmentOffset != lastFragment
            {
                if result.sequence == Swag.U32.Max
                {
                    fail OverflowError{"fragmented MP4 sequence number is exhausted"}
                }

                result.sequence += 1
                lastFragment    = packet.fragmentOffset
            }

            if packet.isVideo
            {
                result.hasPackets     = true
                result.videoPackets   += 1
                result.nextDecodeTime = packet.info.decodeTime + packet.info.duration
                if options.writeRandomAccessIndex and packet.info.isKeyFrame
                {
                    if result.indexCount >= (Swag.U32.Max - 48) / 20
                    {
                        fail OverflowError{"fragmented MP4 random-access index exceeds a compact box"}
                    }

                    let entry = RandomAccessEntry{packet.info.decodeTime, packet.fragmentOffset,
                                                  packet.sampleNumber}
                    try result.indexStream.writeAll(Swag.makeSlice(cast([*] const u8, ref entry), #sizeof(RandomAccessEntry)))
                    result.indexCount += 1
                }
            }
            else
            {
                let track = ref result.audioTracks[packet.trackIndex]
                track.hasPackets  = true
                track.packetCount += 1
                track.nextTime    = packet.info.decodeTime + packet.info.duration
            }
        }

        let mediaEnd = cursor.completeMediaByteCount()
        cursor.close()
        if not result.hasPackets or not mediaEnd
        {
            fail InvalidFormatError{"fragmented MP4 resume found no complete video fragment"}
        }

        scope
        {
            var file = try File.open(fileName, .Open, .ReadWrite, .Zero)
            if try file.size() != originalSize or mediaEnd > originalSize
            {
                fail InvalidFormatError{"fragmented MP4 changed during resume"}
            }

            try file.resize(mediaEnd)
            file.close()
        }

        result.sink = try ByteSink.openAppendFile(fileName, .Read)
        if result.videoEditOffset
        {
            try patchU32(ref result.sink, result.videoEditOffset + 4, FreeBoxId)
        }

        for ref track in result.audioTracks where track.editOffset
        {
            try patchU32(ref result.sink, track.editOffset + 4, FreeBoxId)
        }

        return result
    }

    // Appends one H.264 access unit, flushing a complete fragment when its limits are reached.
    //
    // `packet.bytes` contains four-byte-length-prefixed NAL units, not Annex B start codes.
    // Decode times must not overlap. The signed composition offset must fit 32 bits, and one
    // packet plus its media-data header must fit a compact MP4 box. A grouped packet is copied
    // until its fragment is flushed; a packet larger than `maxBufferedBytes` is written alone.
    mtd addPacket(packet: EncodedPacket) fail
        where ends .pendingPackets
        where ends any ConcatBuffer.firstBucket
        where ends .sink
        where .pendingPackets apart from packet
        where .sink apart from packet
    {
        try .raiseOutputFailure()
        if .isEnded
        {
            fail BadParameterError{"cannot append to an ended fragmented MP4"}
        }

        if not packet.bytes.count or packet.bytes.count > Swag.U32.Max - 8
        {
            fail BadParameterError{"fragmented MP4 packet size is outside the supported range"}
        }

        if not packet.duration
        {
            fail BadParameterError{"fragmented MP4 packet duration must be positive"}
        }

        if .hasPackets and packet.decodeTime < .nextDecodeTime
        {
            fail BadParameterError{"fragmented MP4 decode times overlap"}
        }

        if not .hasPackets and not packet.isKeyFrame
        {
            fail BadParameterError{"fragmented MP4 must start with a key frame"}
        }

        if .sequence == Swag.U32.Max
        {
            fail OverflowError{"fragmented MP4 sequence number is exhausted"}
        }

        if packet.decodeTime > cast(u64, Swag.S64.Max) or packet.presentationTime > cast(u64, Swag.S64.Max)
        {
            fail OverflowError{"fragmented MP4 timestamp exceeds the signed composition range"}
        }

        if packet.duration > Swag.U64.Max - packet.decodeTime
        {
            fail OverflowError{"fragmented MP4 decode time overflows"}
        }

        let compositionOffset = cast(s64, packet.presentationTime) - cast(s64, packet.decodeTime)
        if compositionOffset < Swag.S32.Min or compositionOffset > Swag.S32.Max
        {
            fail UnsupportedFormatError{"fragmented MP4 composition offset exceeds 32 bits"}
        }

        try validateAvcPacket(packet.bytes)

        if .pendingPackets.count and
           (packet.isKeyFrame or
            packet.decodeTime != .nextDecodeTime or
            .pendingPackets.count >= .options.maxPacketsPerFragment or
            packet.bytes.count > .options.maxBufferedBytes - .pendingData.count)
        {
            try .flushVideo()
        }

        let sample = BufferedPacket{cast(u32, packet.bytes.count), packet.decodeTime, packet.duration,
                                    cast(s32, compositionOffset), packet.isKeyFrame}
        if .options.maxPacketsPerFragment == 1 or packet.bytes.count > .options.maxBufferedBytes
        {
            let one:     [1] BufferedPacket = [sample]
            var failure: Swag.Error
            catch .writeFragment(Swag.makeSlice(ref one[0], 1), packet.bytes) into failure
            if not failure.isEmpty()
            {
                try .rememberOutputFailure(failure)
            }

            catch .sink.flush() into failure
            if not failure.isEmpty()
            {
                try .rememberOutputFailure(failure)
            }

            .sequence += 1
        }
        else
        {
            .pendingPackets.add(sample)
            .pendingData.add(packet.bytes)
            if .pendingPackets.count == .options.maxPacketsPerFragment or
               .pendingData.count == .options.maxBufferedBytes
            {
                try .flushVideo()
            }
        }

        .nextDecodeTime = packet.decodeTime + packet.duration
        .videoPackets   += 1
        .hasPackets     = true
    }

    // Appends one 1024-sample AAC-LC access unit to sound track `trackIndex`.
    //
    // `packet.bytes` is raw AAC payload without an ADTS header. Index zero is the default. Decode
    // and presentation times are equal and use the audio sample rate as their timescale. Audio
    // packets must be continuous; the caller can interleave them with video in recording order.
    // The key-frame flag is ignored because every AAC-LC access unit is independently decodable.
    // Grouped payload is copied until the count or byte limit, or an explicit flush. An oversized
    // packet is written alone.
    mtd addAudioPacket(packet: EncodedPacket, trackIndex: u32 = 0) fail
        where ends any ConcatBuffer.firstBucket
        where ends .sink
        where .sink apart from packet
    {
        try .raiseOutputFailure()
        if .isEnded or trackIndex >= .audioTracks.count
        {
            fail BadParameterError{"fragmented MP4 has no open audio track at this index"}
        }

        if not packet.bytes.count or
           packet.bytes.count > Swag.U32.Max - 8 or
           packet.duration != AacPacketFrames or
           packet.presentationTime != packet.decodeTime or
           (.audioTracks[trackIndex].hasPackets and packet.decodeTime != .audioTracks[trackIndex].nextTime)
        {
            fail BadParameterError{"fragmented MP4 AAC packet size or timing is invalid"}
        }

        if .sequence == Swag.U32.Max
        {
            fail OverflowError{"fragmented MP4 sequence number is exhausted"}
        }

        if packet.decodeTime > cast(u64, Swag.S64.Max) - AacPacketFrames
        {
            fail OverflowError{"fragmented MP4 AAC timestamp exceeds the supported range"}
        }

        let sample = BufferedPacket{cast(u32, packet.bytes.count), packet.decodeTime,
                                    packet.duration, 0, true}
        if .audioTracks[trackIndex].pendingPackets.count and
           packet.bytes.count > .options.maxBufferedBytes - .audioTracks[trackIndex].pendingData.count
        {
            try .flushAudioTrack(trackIndex)
        }

        if .options.maxAudioPacketsPerFragment == 1 or packet.bytes.count > .options.maxBufferedBytes
        {
            try .flush()
            let one:     [1] BufferedPacket = [sample]
            var failure: Swag.Error
            catch .writeFragment(Swag.makeSlice(ref one[0], 1), packet.bytes, 2 + trackIndex) into failure
            if not failure.isEmpty()
            {
                try .rememberOutputFailure(failure)
            }

            catch .sink.flush() into failure
            if not failure.isEmpty()
            {
                try .rememberOutputFailure(failure)
            }

            .sequence += 1
        }
        else
        {
            .audioTracks[trackIndex].pendingPackets.add(sample)
            .audioTracks[trackIndex].pendingData.add(packet.bytes)
            if .audioTracks[trackIndex].pendingPackets.count == .options.maxAudioPacketsPerFragment or
               .audioTracks[trackIndex].pendingData.count == .options.maxBufferedBytes
            {
                try .flushAudioTrack(trackIndex)
            }
        }

        .audioTracks[trackIndex].nextTime    = packet.decodeTime + packet.duration
        .audioTracks[trackIndex].packetCount += 1
        .audioTracks[trackIndex].hasPackets  = true
    }

    // Writes and flushes pending video and audio groups, making their packets recoverable.
    mtd flush() fail
        where ends any ConcatBuffer.firstBucket
        where ends .sink
    {
        try .raiseOutputFailure()
        if .isEnded
        {
            fail BadParameterError{"cannot flush an ended fragmented MP4"}
        }

        try .flushVideo()

        for index in .audioTracks.count
        {
            try .flushAudioTrack(cast(u32, index))
        }

        var failure: Swag.Error
        catch .sink.flush() into failure
        if not failure.isEmpty()
        {
            try .rememberOutputFailure(failure)
        }
    }

    // Publishes sample-accurate presentation ranges for the video and AAC tracks.
    //
    // `videoMediaStart` is in video track ticks. `audioFrameCounts` gives the audible sample
    // frames of each AAC track in track order; pass zero for an empty track. This flushes
    // pending fragments and patches edit lists in place before [[Video.Mp4.FragmentedWriter.end]].
    // Invalid counts fail without changing the presentation ranges.
    mtd setPresentationEdits(videoMediaStart: u64, audioFrameCounts: [..] const u64) fail
        where ends any ConcatBuffer.firstBucket
        where ends .sink
    {
        try .raiseOutputFailure()
        if .isEnded or
           not .movieTimescale or
           not .videoEditOffset or
           audioFrameCounts.count != .audioTracks.count or
           videoMediaStart >= .nextDecodeTime
        {
            fail BadParameterError{"fragmented MP4 presentation edits do not match its tracks"}
        }

        for index in audioFrameCounts.count
        {
            let track  = ref .audioTracks[index]
            let frames = audioFrameCounts[index]
            if frames > Swag.U64.Max / .movieTimescale or
               (not frames and track.hasPackets)
            {
                fail BadParameterError{"fragmented MP4 audio edit exceeds its decoded packets"}
            }

            if frames
            {
                if not track.hasPackets or track.nextTime < 2_048
                {
                    fail BadParameterError{"fragmented MP4 audio edit needs a priming and a drain packet"}
                }

                let audibleCapacity = track.nextTime - AacPacketFrames
                if frames > audibleCapacity or audibleCapacity - frames >= AacPacketFrames
                {
                    fail BadParameterError{"fragmented MP4 audio edit needs one priming packet and less than one padding packet"}
                }
            }
        }

        var ranges: Array!{AudioPresentationRange}
        for count in audioFrameCounts
        {
            ranges.add({AacPacketFrames, count})
        }

        try .setPresentationEdits(videoMediaStart, ranges.toSlice())
    }

    // Publishes audio trims with caller-selected decode preroll and exact audible lengths.
    //
    // `videoMediaStart` is in video ticks. Each range uses its audio track's sample-rate clock
    // and must fit submitted packets with less than one packet of trailing padding. This flushes
    // and patches edits before `end`; packet bytes
    // stay unchanged. Use this overload for packet-copy cuts that retain AAC transform history.
    mtd setPresentationEdits(videoMediaStart: u64, audioRanges: [..] const AudioPresentationRange) fail
        where ends any ConcatBuffer.firstBucket
        where ends .sink
    {
        try .raiseOutputFailure()
        if .isEnded or
           not .movieTimescale or
           not .videoEditOffset or
           audioRanges.count != .audioTracks.count or
           videoMediaStart >= .nextDecodeTime
        {
            fail BadParameterError{"fragmented MP4 presentation edits do not match its tracks"}
        }

        for range, index in audioRanges
        {
            let track = ref .audioTracks[index]
            if range.firstSample > cast(u64, Swag.S64.Max) or
               range.sampleCount > Swag.U64.Max / .movieTimescale or
               (not range.sampleCount and track.hasPackets) or
               (range.sampleCount and
                (not track.hasPackets or
                 range.firstSample >= track.nextTime or
                 range.sampleCount > track.nextTime - range.firstSample or
                 track.nextTime - range.firstSample - range.sampleCount >= AacPacketFrames))
            {
                fail BadParameterError{"fragmented MP4 audio presentation range exceeds its decoded packets"}
            }
        }

        if .nextDecodeTime - videoMediaStart > Swag.U64.Max / .movieTimescale
        {
            fail OverflowError{"fragmented MP4 video presentation duration overflows"}
        }

        try .flush()
        let videoDuration = (.nextDecodeTime - videoMediaStart) * .movieTimescale / .timescale
        var failure: Swag.Error
        catch .publishEdit(.videoEditOffset, videoDuration, videoMediaStart) into failure
        if not failure.isEmpty()
        {
            try .rememberOutputFailure(failure)
        }

        for range, index in audioRanges
        {
            if not range.sampleCount
            {
                continue
            }

            let track = ref .audioTracks[index]

            // The movie clock is at least as fine as this sample clock. Flooring here and
            // ceiling the inverse in Reader recovers `frames` exactly, including 44.1 kHz.
            let duration = range.sampleCount * .movieTimescale / track.sampleRate
            catch .publishEdit(track.editOffset, duration, range.firstSample) into failure
            if not failure.isEmpty()
            {
                try .rememberOutputFailure(failure)
            }
        }

        catch .sink.flush() into failure
        if not failure.isEmpty()
        {
            try .rememberOutputFailure(failure)
        }
    }

    // Flushes, optionally appends the random-access index, and closes the stream; repeated calls do nothing.
    mtd end() fail
        where ends any ConcatBuffer.firstBucket
        where ends .sink
    {
        try .raiseOutputFailure()
        if .isEnded
        {
            return
        }

        try .flush()
        if .options.writeRandomAccessIndex
        {
            var failure: Swag.Error
            catch .writeRandomAccessIndex() into failure
            if not failure.isEmpty()
            {
                try .rememberOutputFailure(failure)
            }
        }

        .isEnded = true
        var failure: Swag.Error
        catch .sink.close() into failure
        if not failure.isEmpty()
        {
            try .rememberOutputFailure(failure)
        }

        .closeIndex()
    }

    // Removes the temporary key-frame entries if a writer is discarded before `end`.
    mtd opDrop()
    {
        .closeIndex()
    }
}

// Emits the same bounded-memory final index for a live writer or a recovered recording.
#[Swag.Propagate]
internal func writeFragmentRandomAccessIndex(sink: *ByteSink, entries: *File.FileStream, count: u32) fail
{
    if not count
    {
        return
    }

    if count > (Swag.U32.Max - 48) / 20
    {
        fail OverflowError{"fragmented MP4 random-access index exceeds a compact box"}
    }

    entries.seek(.Begin, 0)
    let randomAccess = beginBox(sink, MovieFragmentRandomAccessId)
    let trackAccess  = beginBox(sink, TrackFragmentRandomAccessId)
    writeFullBox(sink, 1, 0)
    writeU32(sink, 1)
    writeU32(sink, 1)     // One-byte traf/trun numbers and a two-byte sample number.
    writeU32(sink, count)
    for _ in count
    {
        var entry: RandomAccessEntry
        let bytes = Swag.makeSlice(cast([*] u8, ref entry), #sizeof(RandomAccessEntry))
        if not entries.readExact(bytes)
        {
            fail InvalidFormatError{"fragmented MP4 random-access entries are truncated"}
        }

        writeU64(sink, entry.time)
        writeU64(sink, entry.moofOffset)
        writeU8(sink, 1)
        writeU8(sink, 1)
        writeU16(sink, cast(u16, entry.sampleNumber))
    }

    endBox(sink, trackAccess)
    let offset = beginBox(sink, MovieFragmentRandomAccessOffsetId)
    writeFullBox(sink, 0, 0)
    writeU32(sink, cast(u32, sink.position() - randomAccess + 4))
    endBox(sink, offset)
    endBox(sink, randomAccess)
}

private impl FragmentedWriter
{
    mtd raiseOutputFailure() fail
    {
        if .isFailed
        {
            try .failureError.raise()
        }
    }

    mtd rememberOutputFailure(failure: Swag.Error) fail
    {
        .failureError = failure
        .isFailed     = true
        try .failureError.raise()
    }

    mtd closeIndex()
    {
        .indexStream.close()
        if not .indexPath.isEmpty()
        {
            discard catch File.delete(.indexPath.toString())
            .indexPath.clear()
        }
    }

    #[Swag.Propagate]
    mtd writeRandomAccessIndex() fail
    {
        writeFragmentRandomAccessIndex(ref .sink, ref .indexStream, .indexCount)
    }

    mtd flushVideo() fail
    {
        if not .pendingPackets.count
        {
            return
        }

        if .sequence == Swag.U32.Max
        {
            fail OverflowError{"fragmented MP4 sequence number is exhausted"}
        }

        var failure: Swag.Error
        catch .writeFragment(.pendingPackets.toSlice(), .pendingData.toSlice()) into failure
        if not failure.isEmpty()
        {
            try .rememberOutputFailure(failure)
        }

        catch .sink.flush() into failure
        if not failure.isEmpty()
        {
            try .rememberOutputFailure(failure)
        }

        .pendingPackets.clear()
        .pendingData.clear()
        .sequence += 1
    }

    mtd flushAudioTrack(index: u32) fail
    {
        if not .audioTracks[index].pendingPackets.count
        {
            return
        }

        var failure: Swag.Error
        catch .writeFragment(.audioTracks[index].pendingPackets.toSlice(),
                             .audioTracks[index].pendingData.toSlice(),
                             2 + index) into failure
        if not failure.isEmpty()
        {
            try .rememberOutputFailure(failure)
        }

        catch .sink.flush() into failure
        if not failure.isEmpty()
        {
            try .rememberOutputFailure(failure)
        }

        .audioTracks[index].pendingPackets.clear()
        .audioTracks[index].pendingData.clear()
        .sequence += 1
    }

    #[Swag.NoDoc]
    internal mtd closeSinkForTest() fail
    {
        try .sink.close()
    }

    #[Swag.NoDoc]
    internal mtd requireMissingIndexEntryForTest()
    {
        .indexCount += 1
    }

    func createConfigured(fileName: string, width, height: s32, timescale: u32, avcConfig: [..] const u8, audioTracks: [..] const FragmentedAudioConfig, options: FragmentedOptions)->FragmentedWriter fail
    {
        if width <= 0 or width > Swag.U16.Max or height <= 0 or height > Swag.U16.Max
        {
            fail BadParameterError{"fragmented MP4 needs dimensions in the range 1 to 65535"}
        }

        if not timescale
        {
            fail BadParameterError{"fragmented MP4 needs a positive timescale"}
        }

        try validateOptions(options)
        try validateAvcConfig(avcConfig)
        for audio in audioTracks
        {
            try validateAudioConfig(audio)
        }

        with var result: #returntype
        {
            .sink = try ByteSink.createFile(fileName, .Read)
            if options.writeRandomAccessIndex
            {
                .indexPath = Path.combine(Env.getSpecialDirectory(.Temp),
                                          Format.toString("swag-mp4-index-%.tmp", Guid128.random()))
                .indexStream = try File.open(.indexPath.toString(), .CreateNew, .ReadWrite, .Zero)
            }

            .width          = cast(u16, width)
            .height         = cast(u16, height)
            .timescale      = timescale
            .movieTimescale = timescale
            .options        = options
            .config.add(avcConfig)
            .audioTracks.reserve(audioTracks.count)
            for audio in audioTracks
            {
                var track: FragmentedAudioTrack
                track.sampleRate = audio.sampleRate
                track.channels   = audio.channelCount
                track.config.add(audio.decoderConfig)
                .audioTracks.add(#move track)
                result.movieTimescale = Math.max(result.movieTimescale, audio.sampleRate)
            }
        }

        try result.writeInitialization()
        try result.sink.flush()
        return result
    }

    func validateOptions(options: FragmentedOptions) fail
    {
        if not options.maxPacketsPerFragment or
           options.maxPacketsPerFragment > 1_024 or
           not options.maxAudioPacketsPerFragment or
           options.maxAudioPacketsPerFragment > 1_024 or
           not options.maxBufferedBytes or
           options.maxBufferedBytes > Swag.U32.Max - 8
        {
            fail BadParameterError{"fragmented MP4 grouping limits are outside the supported range"}
        }
    }

    func validateAudioConfig(audio: FragmentedAudioConfig) fail
    {
        const LowComplexity = 2
        let config = audio.decoderConfig
        if config.count != 2 or config[0] >> 3 != LowComplexity
        {
            fail UnsupportedFormatError{"fragmented MP4 needs a two-byte AAC-LC AudioSpecificConfig"}
        }

        // Without packets to look into, the format is what the configuration alone states.
        var noPackets = ByteSource.openMemory([])
        let format    = catch Audio.aacFormat(config, ref noPackets, []) orelse {}
        if format.coreSampleRate != audio.sampleRate or
           format.coreChannels != audio.channelCount or
           format.coreFrames != AacPacketFrames or
           audio.sampleRate > Swag.U16.Max or
           audio.channelCount > 2
        {
            fail BadParameterError{"fragmented MP4 AAC configuration does not match its sample rate or channels"}
        }
    }

    // Reject incomplete parameter sets before opening the destination file.
    func validateAvcConfig(bytes: [..] const u8) fail
    {
        if bytes.count < 7 or bytes.count > Swag.U32.Max - 8 or bytes[0] != 1 or (bytes[4] & 3) != 3
        {
            fail InvalidFormatError{"fragmented MP4 needs AVC configuration with four-byte NAL lengths"}
        }

        let sequenceCount = bytes[5] & 31
        if not sequenceCount
        {
            fail InvalidFormatError{"AVC configuration has no sequence parameter set"}
        }

        var offset = 6_u64
        for _ in sequenceCount
        {
            if bytes.count - offset < 2
            {
                fail InvalidFormatError{"AVC sequence parameter set length is missing"}
            }

            let size = Math.make16(bytes[offset], bytes[offset + 1])
            offset += 2
            if not size or size > bytes.count - offset
            {
                fail InvalidFormatError{"AVC sequence parameter set is truncated"}
            }

            offset += size
        }

        if offset == bytes.count or not bytes[offset]
        {
            fail InvalidFormatError{"AVC configuration has no picture parameter set"}
        }

        let pictureCount = bytes[offset]
        offset += 1
        for _ in pictureCount
        {
            if bytes.count - offset < 2
            {
                fail InvalidFormatError{"AVC picture parameter set length is missing"}
            }

            let size = Math.make16(bytes[offset], bytes[offset + 1])
            offset += 2
            if not size or size > bytes.count - offset
            {
                fail InvalidFormatError{"AVC picture parameter set is truncated"}
            }

            offset += size
        }
    }

    // Checks the complete length-prefixed access unit before writing any part of its fragment.
    func validateAvcPacket(bytes: [..] const u8) fail
    {
        var offset = 0_u64
        while offset < bytes.count
        {
            if bytes.count - offset < 5
            {
                fail InvalidFormatError{"AVC packet ends before a complete NAL unit"}
            }

            let size = Math.make32(bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3])
            offset += 4
            if not size or size > bytes.count - offset
            {
                fail InvalidFormatError{"AVC NAL unit length exceeds the packet"}
            }

            offset += size
        }
    }

    #[Swag.Propagate]
    mtd writeInitialization() fail
    {
        let fileType = beginBox(ref .sink, FileTypeId)
        writeU32(ref .sink, IsomBrandId)
        writeU32(ref .sink, 0x0000_0200)
        writeU32(ref .sink, IsomBrandId)
        writeU32(ref .sink, Iso6BrandId)
        writeU32(ref .sink, AvcSampleEntryId)
        endBox(ref .sink, fileType)

        let movie = beginBox(ref .sink, MovieId)
        .writeMovieHeader()
        .writeTrack()
        for index in .audioTracks.count
        {
            .writeAudioTrack(cast(u32, index))
        }

        .writeMovieExtends()
        endBox(ref .sink, movie)
    }

    // A 44-byte edit list sits inside an ignored `free` box until the completed stream
    // publishes it. The box type is patched last, so a partly finalized file remains readable.
    #[Swag.Propagate]
    mtd writeEditPlaceholder()->u64 fail
    {
        let start = beginBox(ref .sink, FreeBoxId)
        let list  = beginBox(ref .sink, EditListId)
        writeFullBox(ref .sink, 1, 0)
        writeU32(ref .sink, 1)
        writeU64(ref .sink, 0)
        writeU64(ref .sink, 0)
        writeU16(ref .sink, 1)
        writeU16(ref .sink, 0)
        endBox(ref .sink, list)
        endBox(ref .sink, start)
        return start
    }

    mtd publishEdit(offset, duration, mediaTime: u64) fail
    {
        try patchU64(ref .sink, offset + 24, duration)
        try patchU64(ref .sink, offset + 32, mediaTime)
        try patchU32(ref .sink, offset + 4, EditContainerId)
    }

    #[Swag.Propagate]
    mtd writeMovieHeader() fail
    {
        let box = beginBox(ref .sink, MovieHeaderId)
        writeFullBox(ref .sink, 1, 0)
        writeU64(ref .sink, 0)
        writeU64(ref .sink, 0)
        writeU32(ref .sink, .movieTimescale)
        writeU64(ref .sink, 0)
        writeU32(ref .sink, 0x0001_0000)
        writeU16(ref .sink, 0x0100)
        writeU16(ref .sink, 0)
        writeU32(ref .sink, 0)
        writeU32(ref .sink, 0)
        writeIdentityMatrix(ref .sink)
        for _ in 6
        {
            writeU32(ref .sink, 0)
        }

        writeU32(ref .sink, cast(u32, .audioTracks.count + 2))
        endBox(ref .sink, box)
    }

    #[Swag.Propagate]
    mtd writeTrack() fail
    {
        let track  = beginBox(ref .sink, TrackId)
        let header = beginBox(ref .sink, TrackHeaderId)
        writeFullBox(ref .sink, 1, 7)
        writeU64(ref .sink, 0)
        writeU64(ref .sink, 0)
        writeU32(ref .sink, 1)
        writeU32(ref .sink, 0)
        writeU64(ref .sink, 0)
        writeU32(ref .sink, 0)
        writeU32(ref .sink, 0)
        for _ in 4
        {
            writeU16(ref .sink, 0)
        }

        writeIdentityMatrix(ref .sink)
        writeU32(ref .sink, cast(u32, .width) << 16)
        writeU32(ref .sink, cast(u32, .height) << 16)
        endBox(ref .sink, header)

        .videoEditOffset = .writeEditPlaceholder()

        let media = beginBox(ref .sink, MediaId)
        .writeMediaHeader()
        .writeHandler()
        .writeMediaInfo()
        endBox(ref .sink, media)
        endBox(ref .sink, track)
    }

    #[Swag.Propagate]
    mtd writeMediaHeader() fail
    {
        let box = beginBox(ref .sink, MediaHeaderId)
        writeFullBox(ref .sink, 1, 0)
        writeU64(ref .sink, 0)
        writeU64(ref .sink, 0)
        writeU32(ref .sink, .timescale)
        writeU64(ref .sink, 0)
        writeU16(ref .sink, UndLanguage)
        writeU16(ref .sink, 0)
        endBox(ref .sink, box)
    }

    #[Swag.Propagate]
    mtd writeHandler() fail
    {
        let box = beginBox(ref .sink, HandlerId)
        writeFullBox(ref .sink, 0, 0)
        writeU32(ref .sink, 0)
        writeU32(ref .sink, VideoHandlerId)
        for _ in 3
        {
            writeU32(ref .sink, 0)
        }

        .sink.writeText("Swag H.264\x00")
        endBox(ref .sink, box)
    }

    #[Swag.Propagate]
    mtd writeMediaInfo() fail
    {
        let mediaInfo   = beginBox(ref .sink, MediaInfoId)
        let videoHeader = beginBox(ref .sink, VideoMediaHeaderId)
        writeFullBox(ref .sink, 0, 1)
        for _ in 4
        {
            writeU16(ref .sink, 0)
        }

        endBox(ref .sink, videoHeader)

        .writeDataInfo()
        .writeSampleTable()
        endBox(ref .sink, mediaInfo)
    }

    #[Swag.Propagate]
    mtd writeDataInfo() fail
    {
        let dataInfo  = beginBox(ref .sink, DataInfoId)
        let reference = beginBox(ref .sink, DataReferenceId)
        writeFullBox(ref .sink, 0, 0)
        writeU32(ref .sink, 1)
        let url = beginBox(ref .sink, DataEntryUrlId)
        writeFullBox(ref .sink, 0, 1)
        endBox(ref .sink, url)
        endBox(ref .sink, reference)
        endBox(ref .sink, dataInfo)
    }

    #[Swag.Propagate]
    mtd writeSampleTable() fail
    {
        let table        = beginBox(ref .sink, SampleTableId)
        let descriptions = beginBox(ref .sink, SampleDescriptionId)
        writeFullBox(ref .sink, 0, 0)
        writeU32(ref .sink, 1)
        .writeAvcSampleEntry()
        endBox(ref .sink, descriptions)
        .writeEmptySampleTables()
        endBox(ref .sink, table)
    }

    #[Swag.Propagate]
    mtd writeEmptySampleTables() fail
    {
        const EmptyTables: [3] u32 = [TimeToSampleId, SampleToChunkId, ChunkOffsetId]
        for kind in EmptyTables
        {
            let box = beginBox(ref .sink, kind)
            writeFullBox(ref .sink, 0, 0)
            writeU32(ref .sink, 0)
            endBox(ref .sink, box)
        }

        let sizes = beginBox(ref .sink, SampleSizeId)
        writeFullBox(ref .sink, 0, 0)
        writeU32(ref .sink, 0)
        writeU32(ref .sink, 0)
        endBox(ref .sink, sizes)
    }

    #[Swag.Propagate]
    mtd writeAvcSampleEntry() fail
    {
        let entry = beginBox(ref .sink, AvcSampleEntryId)
        writeU32(ref .sink, 0)
        writeU16(ref .sink, 0)
        writeU16(ref .sink, 1)
        for _ in 4
        {
            writeU32(ref .sink, 0)
        }

        writeU16(ref .sink, .width)
        writeU16(ref .sink, .height)
        writeU32(ref .sink, 72 << 16)
        writeU32(ref .sink, 72 << 16)
        writeU32(ref .sink, 0)
        writeU16(ref .sink, 1)
        for _ in 32
        {
            writeU8(ref .sink, 0)
        }

        writeU16(ref .sink, 24)
        writeU16(ref .sink, 0xFFFF)

        let configBox = beginBox(ref .sink, AvcConfigId)
        .sink.write(.config.toSlice())
        endBox(ref .sink, configBox)
        endBox(ref .sink, entry)
    }

    #[Swag.Propagate]
    mtd writeAudioTrack(index: u32) fail
    {
        let track  = beginBox(ref .sink, TrackId)
        let header = beginBox(ref .sink, TrackHeaderId)
        writeFullBox(ref .sink, 1, 7)
        writeU64(ref .sink, 0)
        writeU64(ref .sink, 0)
        writeU32(ref .sink, 2 + index)
        writeU32(ref .sink, 0)
        writeU64(ref .sink, 0)
        writeU32(ref .sink, 0)
        writeU32(ref .sink, 0)
        writeU16(ref .sink, 0)
        writeU16(ref .sink, 0)
        writeU16(ref .sink, 0x0100)
        writeU16(ref .sink, 0)
        writeIdentityMatrix(ref .sink)
        writeU32(ref .sink, 0)
        writeU32(ref .sink, 0)
        endBox(ref .sink, header)

        .audioTracks[index].editOffset = .writeEditPlaceholder()

        let media  = beginBox(ref .sink, MediaId)
        let timing = beginBox(ref .sink, MediaHeaderId)
        writeFullBox(ref .sink, 1, 0)
        writeU64(ref .sink, 0)
        writeU64(ref .sink, 0)
        writeU32(ref .sink, .audioTracks[index].sampleRate)
        writeU64(ref .sink, 0)
        writeU16(ref .sink, UndLanguage)
        writeU16(ref .sink, 0)
        endBox(ref .sink, timing)

        let handler = beginBox(ref .sink, HandlerId)
        writeFullBox(ref .sink, 0, 0)
        writeU32(ref .sink, 0)
        writeU32(ref .sink, AudioHandlerId)
        for _ in 3
        {
            writeU32(ref .sink, 0)
        }

        .sink.writeText("Swag AAC-LC\x00")
        endBox(ref .sink, handler)

        let mediaInfo   = beginBox(ref .sink, MediaInfoId)
        let soundHeader = beginBox(ref .sink, SoundMediaHeaderId)
        writeFullBox(ref .sink, 0, 0)
        writeU16(ref .sink, 0)
        writeU16(ref .sink, 0)
        endBox(ref .sink, soundHeader)
        .writeDataInfo()
        .writeAudioSampleTable(index)
        endBox(ref .sink, mediaInfo)
        endBox(ref .sink, media)
        endBox(ref .sink, track)
    }

    #[Swag.Propagate]
    mtd writeAudioSampleTable(index: u32) fail
    {
        let table        = beginBox(ref .sink, SampleTableId)
        let descriptions = beginBox(ref .sink, SampleDescriptionId)
        writeFullBox(ref .sink, 0, 0)
        writeU32(ref .sink, 1)
        .writeAudioSampleEntry(index)
        endBox(ref .sink, descriptions)
        .writeEmptySampleTables()
        endBox(ref .sink, table)
    }

    #[Swag.Propagate]
    mtd writeAudioSampleEntry(index: u32) fail
    {
        let entry = beginBox(ref .sink, Mpeg4AudioId)
        for _ in 6
        {
            writeU8(ref .sink, 0)
        }

        writeU16(ref .sink, 1)
        writeU16(ref .sink, 0)
        writeU16(ref .sink, 0)
        writeU32(ref .sink, 0)
        writeU16(ref .sink, .audioTracks[index].channels)
        writeU16(ref .sink, 16)
        writeU16(ref .sink, 0)
        writeU16(ref .sink, 0)
        writeU32(ref .sink, .audioTracks[index].sampleRate << 16)

        let descriptor = beginBox(ref .sink, ElementaryStreamId)
        writeFullBox(ref .sink, 0, 0)

        // ES_ID matches this track, followed by the MPEG-4 Audio decoder and its ASC.
        writeU8(ref .sink, 0x03)
        writeU8(ref .sink, 0x19)
        writeU16(ref .sink, cast(u16, 2 + index))
        const Decoder: [18] u8 = [0, 0x04, 0x11, 0x40, 0x15, 0, 0, 0,
                                  0, 0, 0, 0, 0, 0, 0, 0, 0x05, 0x02]
        .sink.write(Swag.makeSlice(ref Decoder[0], Decoder.count))
        .sink.write(.audioTracks[index].config.toSlice())
        const Suffix: [3] u8 = [0x06, 0x01, 0x02]
        .sink.write(Swag.makeSlice(ref Suffix[0], Suffix.count))
        endBox(ref .sink, descriptor)
        endBox(ref .sink, entry)
    }

    #[Swag.Propagate]
    mtd writeMovieExtends() fail
    {
        let extends = beginBox(ref .sink, MovieExtendsId)
        let track   = beginBox(ref .sink, TrackExtendsId)
        writeFullBox(ref .sink, 0, 0)
        writeU32(ref .sink, 1)
        writeU32(ref .sink, 1)
        for _ in 3
        {
            writeU32(ref .sink, 0)
        }

        endBox(ref .sink, track)
        for index in .audioTracks.count
        {
            let audio = beginBox(ref .sink, TrackExtendsId)
            writeFullBox(ref .sink, 0, 0)
            writeU32(ref .sink, cast(u32, 2 + index))
            writeU32(ref .sink, 1)
            for _ in 3
            {
                writeU32(ref .sink, 0)
            }

            endBox(ref .sink, audio)
        }

        endBox(ref .sink, extends)
    }

    #[Swag.Propagate]
    mtd writeFragment(samples: [..] const BufferedPacket, bytes: [..] const u8, trackId: u32 = 1) fail
    {
        if .sequence == Swag.U32.Max
        {
            fail OverflowError{"fragmented MP4 sequence number is exhausted"}
        }

        let fragment = beginBox(ref .sink, MovieFragmentId)
        let header   = beginBox(ref .sink, MovieFragmentHeaderId)
        writeFullBox(ref .sink, 0, 0)
        writeU32(ref .sink, .sequence + 1)
        endBox(ref .sink, header)

        let track       = beginBox(ref .sink, TrackFragmentId)
        let trackHeader = beginBox(ref .sink, TrackFragmentHeaderId)
        writeFullBox(ref .sink, 0, 0x020000)
        writeU32(ref .sink, trackId)
        endBox(ref .sink, trackHeader)

        let decodeTime = beginBox(ref .sink, DecodeTimeId)
        writeFullBox(ref .sink, 1, 0)
        writeU64(ref .sink, samples[0].decodeTime)
        endBox(ref .sink, decodeTime)

        let run = beginBox(ref .sink, TrackRunId)
        writeFullBox(ref .sink, 1, 0x000F01)
        writeU32(ref .sink, cast(u32, samples.count))
        let dataOffset = .sink.position()
        writeU32(ref .sink, 0)
        var described = 0_u64
        for sample in samples
        {
            writeU32(ref .sink, sample.duration)
            writeU32(ref .sink, sample.size)
            writeU32(ref .sink, sample.isKeyFrame ? 0x02000000 : 0x01010000)
            writeU32(ref .sink, cast #bit(u32, sample.compositionOffset))
            described += sample.size
        }

        endBox(ref .sink, run)
        endBox(ref .sink, track)
        endBox(ref .sink, fragment)

        Swag.assert(described == bytes.count)
        patchU32(ref .sink, dataOffset, cast(u32, .sink.position() - fragment + 8))
        writeU32(ref .sink, cast(u32, bytes.count + 8))
        writeU32(ref .sink, MediaDataId)
        .sink.write(bytes)
        if trackId == 1 and .options.writeRandomAccessIndex
        {
            for index in samples.count where samples[index].isKeyFrame
            {
                if .indexCount == Swag.U32.Max
                {
                    fail OverflowError{"fragmented MP4 random-access index has too many entries"}
                }

                let entry = RandomAccessEntry{samples[index].decodeTime, fragment, index + 1}
                .indexStream.writeAll(Swag.makeSlice(cast([*] const u8, ref entry), #sizeof(RandomAccessEntry)))
                .indexCount += 1
            }
        }
    }
}
