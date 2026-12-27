//! Format: software H.264 and AAC-LC recording into fragmented MP4.
//! Supported: sequential constant-rate frame slots and arbitrarily chunked mono/stereo PCM16.
//! Role: This file connects the portable encoders to a recoverable audiovisual container.
//
#global namespace Mp4
#global export

using Core, Core.Errors, Pixel, Audio

// Configures one separately retained AAC-LC sound track in a software recording.
struct SoftwareAudioConfig
{
    public sampleRate:   u32     // Input PCM16 frames per second; all tracks share one rate.
    public channelCount: u16     // One or two interleaved input channels.
    public bandwidth:    Aac.Bandwidth = .Full     // Full or voice-band encoding.
}

// Configures adaptive H.264 quantization against a target video bitrate.
//
// The controller adjusts the base QP from completed packet sizes and durations; it smooths
// average rate but cannot guarantee a bitrate or file size for individual pictures. A picture
// that shares nothing with the one before starts a new key frame, whatever the key interval.
struct SoftwareVideoRateControl
{
    public targetBitsPerSecond: u64          // Average compressed video rate in bits per second.
    public reservoirBits:       u64          // Virtual-buffer capacity used to smooth picture-size changes.
    public minQp:               u32 = 18     // Lowest base QP; rate-controlled encoding requires 1 through 51.
    public maxQp:               u32 = 42     // Highest base QP; must be at most 51 and no lower than minQp.
}

private struct SoftwareAudioTrack
{
    encoder: Aac.StreamEncoder
    packet:  Array!{u8}
}

// Records RGB pictures and PCM16 sound as a fragmented MP4 without codec libraries.
//
// The caller assigns video slots with [[Video.FramePacer]]. Every slot, including a repeated
// picture for a missed capture, must be submitted in order. Sound may arrive in arbitrary
// complete-frame chunks. With audio, the first video packet begins one AAC priming packet after
// sound. The live prefix lets [[Video.Reader]] derive the 1024-sample encoder delay; `end`
// publishes standard edit lists that align both tracks at zero and omit final AAC padding.
// It drains audio before finalizing the file. Internal
// picture, PCM and packet storage stays bounded as the recording grows. Up to four independent
// sound tracks share one sample rate; a capture source can be kept on each track for later mixing.
// A video-only recording starts at video time zero and needs no audio device.
// Video quantization parameter 0 preserves exact samples. Values 1 through 51 may quantize
// textured IDR and P pictures; this fixed setting does not target a bitrate.
// An optional [[Video.Mp4.SoftwareVideoRateControl]] adapts the per-picture QP against a target
// video rate; fixed `quantizationQp` must remain zero when it is supplied.
// An output failure ends the recording; later mutations re-raise that failure because codec state
// may have advanced beyond the completed file prefix.
// Each picture may use one through eight H.264 slices, up to its macroblock-row count.
// One video producer and one producer per audio track may encode concurrently. Container writes
// are serialized after encoding. Create and finish the recording with all producers stopped;
// query each encoder's counters only from its producer or after joining it.
#[Swag.NoCopy]
#[Swag.Opaque]
struct SoftwareRecording
{
    private
    {
        writer:           FragmentedWriter
        muxMutex:         Swag.Mutex
        video:            H264.Encoder
        tracks:           Array!{SoftwareAudioTrack}
        nv12:             Nv12Frame
        videoOffset:      u64
        nextVideoTime:    u64
        frameCount:       u64
        repeatedFrames:   u64
        droppedFrames:    u64
        encodeMicros:     u64     // Microseconds the last accepted slot took.
        encodePeakMicros: u64
        videoPacketBytes: u64
        rateControl:      H264.RateControl
        scenes:           H264.SceneCutDetector
        hasRateControl:   bool
        videoQp:          u32
        ended:            bool
        failed:           bool
        failureError:     Swag.Error
    }
}

impl SoftwareRecording
{
    // Creates a video-only recorder when no sound source is selected or available.
    //
    // Video dimensions must be positive and even, and the timescale must express each frame
    // duration. The resulting MP4 has one video track and no empty sound track.
    // `quantizationQp` defaults to exact mode at 0, accepts values through 51, and can make
    // textured IDR and P pictures lossy. `sliceCount` defaults to one and accepts up to eight
    // complete macroblock-row bands. A rate controller can replace fixed QP selection.
    func createVideoOnly(path: string, width, height: s32, videoTimescale: u32, keyInterval: u32 = 60, options: FragmentedOptions = {}, quantizationQp: u32 = 0, sliceCount: u32 = 1, rateControl: maybe *const SoftwareVideoRateControl = null)->SoftwareRecording fail
        where result from nothing
            => try createWithAudioTracks(path, width, height, videoTimescale, [], keyInterval, options, quantizationQp, sliceCount, rateControl)

    // Creates a software audiovisual recorder and writes the MP4 initialization movie.
    //
    // Video dimensions must be positive and even. The video timescale must express each
    // intended frame duration and distinguish AAC's 1024-frame priming boundary. AAC accepts
    // mono/stereo 44.1 or 48 kHz PCM16. The writer owns
    // the output path; completed fragments stay playable after an interrupted process.
    // `quantizationQp` defaults to exact mode at 0, accepts values through 51, and can make
    // textured IDR and P pictures lossy. `sliceCount` defaults to one and accepts up to eight
    // complete macroblock-row bands. A rate controller can replace fixed QP selection.
    func create(path: string, width, height: s32, videoTimescale: u32, audioRate: u32, audioChannels: u16, keyInterval: u32 = 60, bandwidth: Aac.Bandwidth = .Full, options: FragmentedOptions = {}, quantizationQp: u32 = 0, sliceCount: u32 = 1, rateControl: maybe *const SoftwareVideoRateControl = null)->SoftwareRecording fail
        where result from nothing
    {
        let configs: [1] SoftwareAudioConfig = [{audioRate, audioChannels, bandwidth}]
        return try createWithAudioTracks(path, width, height, videoTimescale, Swag.makeSlice(ref configs[0], configs.count), keyInterval, options, quantizationQp, sliceCount, rateControl)
    }

    // Creates a recorder with zero through four separately encoded AAC-LC sound tracks.
    //
    // Every track must have the same 44.1 or 48 kHz sample rate so one video preroll aligns
    // their AAC priming. Their channel counts and bandwidth profiles may differ. The writer
    // copies decoder configurations and owns the output path.
    // `quantizationQp` defaults to exact mode at 0, accepts values through 51, and can make
    // textured IDR and P pictures lossy. `sliceCount` defaults to one and accepts up to eight
    // complete macroblock-row bands. A rate controller can replace fixed QP selection.
    func createWithAudioTracks(path: string, width, height: s32, videoTimescale: u32, audioConfigs: [..] const SoftwareAudioConfig, keyInterval: u32 = 60, options: FragmentedOptions = {}, quantizationQp: u32 = 0, sliceCount: u32 = 1, rateControl: maybe *const SoftwareVideoRateControl = null)->SoftwareRecording fail
    {
        if audioConfigs.count > 4
        {
            fail BadParameterError{"software recording supports at most four audio tracks"}
        }

        if rateControl and quantizationQp
        {
            fail BadParameterError{"software recording cannot combine fixed QP and bitrate control"}
        }

        var result: #returntype
        if rateControl
        {
            let config = rateControl
            if not config.minQp or config.minQp > config.maxQp
            {
                fail BadParameterError{"software video rate control needs a QP range from 1 to 51"}
            }

            result.rateControl = try H264.RateControl.create(config.targetBitsPerSecond,
                                                             config.reservoirBits,
                                                             videoTimescale,
                                                             config.minQp,
                                                             config.maxQp)
            result.hasRateControl = true
            result.videoQp        = 0
            result.video          = try H264.Encoder.create(width, height, keyInterval, config.minQp, sliceCount)
        }
        else
        {
            result.videoQp = quantizationQp
            result.video   = try H264.Encoder.create(width, height, keyInterval, quantizationQp, sliceCount)
        }

        if not audioConfigs.count
        {
            result.writer = try FragmentedWriter.create(path, width, height, videoTimescale, result.video.decoderConfig(), options)
            return result
        }

        result.tracks.reserve(audioConfigs.count)
        for config in audioConfigs
        {
            if config.sampleRate != audioConfigs[0].sampleRate
            {
                fail BadParameterError{"software recording audio tracks need one sample rate"}
            }

            var track: SoftwareAudioTrack
            track.encoder = try Aac.StreamEncoder.create(config.sampleRate, config.channelCount, config.bandwidth)
            result.tracks.add(#move track)
        }

        let clock = try Timebase.create(videoTimescale)
        let delay = result.tracks[0].encoder.encoderDelayFrames()

        // A rounded offset can move video past the priming boundary: at 44.1 kHz and a
        // 90 kHz video clock, 2090 ticks would make Reader remove 1025 samples. Choose the
        // preceding tick and ensure it still maps to exactly `delay` trimmed samples.
        result.videoOffset = cast(u64, delay) * clock.ticksPerSecond() /
                             audioConfigs[0].sampleRate
        if delay and
           result.videoOffset * audioConfigs[0].sampleRate <=
           cast(u64, delay - 1) * clock.ticksPerSecond()
        {
            fail BadParameterError{"video timescale cannot express AAC priming to one sample"}
        }

        var mp4Configs: Array!{FragmentedAudioConfig}
        for index in audioConfigs.count
        {
            let config = audioConfigs[index]
            mp4Configs.add({config.sampleRate, config.channelCount,
                            result.tracks[index].encoder.decoderConfig()})
        }

        result.writer = try FragmentedWriter.createWithAudioTracks(path, width, height, videoTimescale, result.video.decoderConfig(), mp4Configs.toSlice(), options)
        return result
    }

    // Returns the AAC priming offset in video ticks, or zero for video-only recording.
    mtd const videoPrerollTicks()->u64 => .videoOffset

    // Returns the number of accepted video frames, including caller-supplied repeats.
    mtd const videoFrameCount()->u64 => .frameCount

    // Returns the number of frame slots filled by repeating the previous picture.
    mtd const repeatedFrameCount()->u64 => .repeatedFrames

    // Returns the number of frame slots missed by the capture.
    //
    // It adds up [[Video.FrameSlot.skippedFrames]] over the accepted pictures. The caller fills
    // those slots with [[Video.Mp4.SoftwareRecording.repeatLastFrame]], which also counts the
    // pictures held on purpose.
    mtd const droppedFrameCount()->u64 => .droppedFrames

    // Returns the time the most recent accepted slot took to convert, encode, and write.
    //
    // A recording keeps up with its source while this stays under the duration of a slot.
    mtd const videoEncodeLatency()->Time.Duration => Time.Duration.fromSeconds(cast(f64, .encodeMicros) / 1_000_000)

    // Returns the longest [[Video.Mp4.SoftwareRecording.videoEncodeLatency]] since the start.
    mtd const peakVideoEncodeLatency()->Time.Duration => Time.Duration.fromSeconds(cast(f64, .encodePeakMicros) / 1_000_000)

    // Returns the total accepted H.264 access-unit bytes, excluding MP4 and audio overhead.
    mtd const videoPacketByteCount()->u64 => .videoPacketBytes

    // Returns the base QP selected for the most recently submitted slot, or the configured fixed QP.
    //
    // Before the first slot, rate-controlled recordings return zero.
    mtd const videoQuantizationQp()->u32 => .videoQp

    // Returns the number of independent AAC-LC sound tracks.
    mtd const audioTrackCount()->u64 => .tracks.count

    // Returns source PCM16 frames consumed by the first track, or zero without audio.
    mtd const audioInputFrameCount()->u64 => .tracks.count ?
                                             .tracks[0].encoder.inputFrameCount() : 0

    // Returns AAC-LC packets on the first track, or zero without audio.
    mtd const audioPacketCount()->u64 => .tracks.count ?
                                         .tracks[0].encoder.packetCount() : 0

    // Returns source PCM16 frames consumed by the selected sound track.
    mtd const audioInputFrameCountOf(trackIndex: u32)->u64 fail
    {
        if trackIndex >= .tracks.count
        {
            fail BadParameterError{"software recording has no audio track at this index"}
        }

        return .tracks[trackIndex].encoder.inputFrameCount()
    }

    // Returns AAC-LC packets submitted on the selected track, including its drain packet.
    mtd const audioPacketCountOf(trackIndex: u32)->u64 fail
    {
        if trackIndex >= .tracks.count
        {
            fail BadParameterError{"software recording has no audio track at this index"}
        }

        return .tracks[trackIndex].encoder.packetCount()
    }

    // Returns bytes written through completed MP4 fragments and the initialization movie.
    mtd writtenByteCount()->u64
    {
        .muxMutex.lock()
        defer .muxMutex.unlock()
        return .writer.writtenByteCount()
    }

    // Converts and appends one video picture at the next exact frame slot.
    //
    // `slot` must start at index and decode time zero and then continue without gaps. Submit
    // the previous picture again for a dropped capture slot. Invalid slots and pictures leave
    // the video sequence count unchanged. Audio may be appended before or after a video call.
    mtd addFrame(image: *const Image, slot: FrameSlot) fail
        where ends any ConcatBuffer.firstBucket
        where ends .writer.sink
    {
        try .checkFailure()
        if .ended
        {
            fail BadParameterError{"cannot append to a finished software recording"}
        }

        if slot.index != .frameCount or slot.decodeTime != .nextVideoTime or not slot.duration
        {
            fail BadParameterError{"software recording needs consecutive video slots"}
        }

        if slot.decodeTime > Swag.U64.Max - .videoOffset or
           slot.duration > Swag.U64.Max - slot.decodeTime - .videoOffset
        {
            fail OverflowError{"software recording video time overflows"}
        }

        if .hasRateControl
        {
            try .rateControl.validateDuration(slot.duration)
        }

        if slot.skippedFrames > Swag.U64.Max - .droppedFrames
        {
            fail OverflowError{"software recording dropped frame count overflows"}
        }

        var watch: Time.Stopwatch
        watch.start()
        try .nv12.convertFrom(image)
        var packet: EncodedPacket
        if .hasRateControl
        {
            let sceneCut = .scenes.isCut(ref .nv12)
            if sceneCut
            {
                .video.startGroup()
            }

            .videoQp = .rateControl.chooseQp(.video.willEncodeKeyFrame(), sceneCut)
            packet   = try .video.encodeAtQp(ref .nv12, slot.decodeTime + .videoOffset, slot.duration, .videoQp)
        }
        else
        {
            packet = try .video.encode(ref .nv12, slot.decodeTime + .videoOffset, slot.duration)
        }

        if packet.bytes.count > Swag.U64.Max - .videoPacketBytes
        {
            fail OverflowError{"software recording video packet byte count overflows"}
        }

        .muxMutex.lock()
        defer .muxMutex.unlock()
        try .raiseFailure()
        var failure: Swag.Error
        catch .writer.addPacket(packet) into failure
        if not failure.isEmpty()
        {
            try .rememberFailure(failure)
        }

        if .hasRateControl
        {
            catch .rateControl.observe(packet.bytes.count, slot.duration, .videoQp, packet.isKeyFrame) into failure
            if not failure.isEmpty()
            {
                try .rememberFailure(failure)
            }
        }

        .encodeMicros     = watch.elapsedMicroseconds()
        .encodePeakMicros = Math.max(.encodePeakMicros, .encodeMicros)
        .videoPacketBytes += packet.bytes.count
        .frameCount       += 1
        .droppedFrames    += slot.skippedFrames
        .nextVideoTime    = slot.decodeTime + slot.duration
    }

    // Fills one missed capture slot with the last converted picture without reading the screen.
    //
    // The slot must directly follow the last written video slot. A recorder can call this once
    // for each gap reported by [[Video.FramePacer]] while a screen source is unavailable.
    mtd repeatLastFrame(slot: FrameSlot) fail
        where ends any ConcatBuffer.firstBucket
        where ends .writer.sink
    {
        try .checkFailure()
        if .ended or not .frameCount
        {
            fail BadParameterError{"software recording has no live picture to repeat"}
        }

        if slot.index != .frameCount or slot.decodeTime != .nextVideoTime or not slot.duration
        {
            fail BadParameterError{"software recording needs consecutive video slots"}
        }

        if slot.decodeTime > Swag.U64.Max - .videoOffset or
           slot.duration > Swag.U64.Max - slot.decodeTime - .videoOffset
        {
            fail OverflowError{"software recording video time overflows"}
        }

        if .hasRateControl
        {
            try .rateControl.validateDuration(slot.duration)
        }

        var watch: Time.Stopwatch
        watch.start()
        var packet: EncodedPacket
        if .hasRateControl and .video.willEncodeKeyFrame()
        {
            .videoQp = .rateControl.chooseQp(true, false)
            packet   = try .video.encodeAtQp(ref .nv12, slot.decodeTime + .videoOffset, slot.duration, .videoQp)
        }
        else
        {
            packet = try .video.repeatPrevious(slot.decodeTime + .videoOffset, slot.duration)
        }

        if packet.bytes.count > Swag.U64.Max - .videoPacketBytes
        {
            fail OverflowError{"software recording video packet byte count overflows"}
        }

        .muxMutex.lock()
        defer .muxMutex.unlock()
        try .raiseFailure()
        var failure: Swag.Error
        catch .writer.addPacket(packet) into failure
        if not failure.isEmpty()
        {
            try .rememberFailure(failure)
        }

        if .hasRateControl
        {
            catch .rateControl.observe(packet.bytes.count, slot.duration, .videoQp, packet.isKeyFrame) into failure
            if not failure.isEmpty()
            {
                try .rememberFailure(failure)
            }
        }

        .encodeMicros     = watch.elapsedMicroseconds()
        .encodePeakMicros = Math.max(.encodePeakMicros, .encodeMicros)
        .videoPacketBytes += packet.bytes.count
        .frameCount       += 1
        .repeatedFrames   += 1
        .nextVideoTime    = slot.decodeTime + slot.duration
    }

    // Encodes any number of complete interleaved PCM16 source frames into AAC packets.
    //
    // Input is consumed synchronously; the writer copies completed AAC packets before this
    // method returns. An invalid channel layout leaves the audio encoder unchanged.
    mtd addAudioFrames(samples: [..] const s16, trackIndex: u32 = 0) fail
        where ends any ConcatBuffer.firstBucket
        where ends .writer.sink
    {
        try .checkFailure()
        if .ended
        {
            fail BadParameterError{"cannot append to a finished software recording"}
        }

        if trackIndex >= .tracks.count
        {
            fail BadParameterError{"software recording has no audio track at this index"}
        }

        let track    = ref .tracks[trackIndex]
        let channels = track.encoder.channelCount()
        if samples.count % channels
        {
            fail BadParameterError{"software recording needs complete audio frames"}
        }

        var cursor = 0_u64
        while cursor < samples.count
        {
            let consumed = try track.encoder.push(samples[cursor until samples.count], ref track.packet)
            cursor += consumed * channels
            if track.packet.count
            {
                .muxMutex.lock()
                defer .muxMutex.unlock()
                try .raiseFailure()
                var failure: Swag.Error
                catch .writer.addAudioPacket(EncodedPacket{track.packet.toSlice(),
                                                           track.encoder.lastPacketStartSample(),
                                                           track.encoder.lastPacketStartSample(),
                                                           1_024, true},
                                             trackIndex) into failure
                if not failure.isEmpty()
                {
                    try .rememberFailure(failure)
                }
            }
        }
    }

    // Flushes completed fragments so an interrupted process leaves a playable media prefix.
    mtd flush() fail
        where ends any ConcatBuffer.firstBucket
        where ends .writer.sink
    {
        .muxMutex.lock()
        defer .muxMutex.unlock()
        try .raiseFailure()
        var failure: Swag.Error
        catch .writer.flush() into failure
        if not failure.isEmpty()
        {
            try .rememberFailure(failure)
        }
    }

    // Drains audio and finalizes the MP4 recording; repeated calls are harmless.
    //
    // At least one video frame must have been submitted. A short last audio block is padded
    // for AAC encoding; the final MP4 edit list omits that padding and encoder priming.
    // FFmpeg versions that ignore edit lists in fragmented MP4 may still expose the padding.
    mtd end() fail
        where ends any ConcatBuffer.firstBucket
        where ends .writer.sink
    {
        try .checkFailure()
        if .ended
        {
            return
        }

        if not .frameCount
        {
            fail BadParameterError{"software recording needs at least one video frame"}
        }

        for index in .tracks.count
        {
            let track = ref .tracks[index]
            while try track.encoder.finish(ref track.packet)
            {
                var failure: Swag.Error
                catch .writer.addAudioPacket(EncodedPacket{track.packet.toSlice(),
                                                           track.encoder.lastPacketStartSample(),
                                                           track.encoder.lastPacketStartSample(),
                                                           1_024, true},
                                             cast(u32, index)) into failure
                if not failure.isEmpty()
                {
                    try .rememberFailure(failure)
                }
            }
        }

        if .tracks.count
        {
            var frameCounts: Array!{u64}
            for ref track in .tracks
            {
                frameCounts.add(track.encoder.inputFrameCount())
            }

            var failure: Swag.Error
            catch .writer.setPresentationEdits(.videoOffset, frameCounts.toSlice()) into failure
            if not failure.isEmpty()
            {
                try .rememberFailure(failure)
            }
        }

        var failure: Swag.Error
        catch .writer.end() into failure
        if not failure.isEmpty()
        {
            try .rememberFailure(failure)
        }

        .ended = true
    }
}

private impl SoftwareRecording
{
    mtd checkFailure() fail
    {
        var failure: Swag.Error
        .muxMutex.lock()
        if .failed
        {
            failure = .failureError
        }

        .muxMutex.unlock()
        if not failure.isEmpty()
        {
            try failure.raise()
        }
    }

    mtd raiseFailure() fail
    {
        if .failed
        {
            try .failureError.raise()
        }
    }

    mtd rememberFailure(failure: Swag.Error) fail
    {
        .failureError = failure
        .failed       = true
        try .failureError.raise()
    }

    #[Swag.NoDoc]
    internal mtd closeSinkForTest() fail
    {
        try .writer.closeSinkForTest()
    }
}
