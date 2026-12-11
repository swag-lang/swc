//! Format: Precise trimming of software H.264/AAC fragmented recordings.
//! Supported: Closed progressive GOPs matching the portable H.264 encoder and frame-aligned cuts.
//! Not supported: Reordered pictures, geometry/codec conversion, or late-starting sound at a cut.
//! Role: Encodes dependent boundaries and edited spans; copies unaffected video and AAC payloads.
//
#global namespace Mp4
#global export

using Core, Core.Errors, Pixel

// Reports work performed by [[Video.Mp4.trimSoftwareRecording]].
struct SoftwareTrimResult
{
    public copiedVideoFrames:  u64     // Retained original H.264 access units.
    public encodedVideoFrames: u64     // Pictures encoded for the first GOP, pixel edits and dependent tails.
    public copiedAudioPackets: u64     // Retained original AAC access units, including hidden decode preroll.
}

// The calling task was cancelled before a trimmed MP4 could be published.
struct SoftwareTrimCancelledError {}

// Selects source pictures whose pixels must be rendered during a trim.
struct SoftwareRenderRange
{
    public firstFrame:     u64     // Zero-based first edited picture, inclusive.
    public afterLastFrame: u64     // First unedited picture after the range, exclusive.
}

// Replaces one decoded picture with its edited pixels; the image and index are borrowed.
//
// The callback runs synchronously on the calling thread and may fail. Keep the original geometry.
alias SoftwareFrameRenderer = func||(frameIndex: u64, image: *Image) fail

// Supplies timed pixel edits without forcing a full-recording transcode.
//
// Ranges may overlap and need not be ordered. They and the callback are borrowed for the call to
// [[Video.Mp4.trimSoftwareRecording]]. Each edited span starts an independently encoded passage;
// copying resumes at the next original IDR after the span ends.
struct SoftwareTrimEdits
{
    public ranges: [..] const SoftwareRenderRange = []     // Edited source-frame intervals.
    public render: maybe SoftwareFrameRenderer             // Required when at least one range is supplied.
}

// Reports retained pictures processed while [[Video.Mp4.trimSoftwareRecording]] scans and writes.
alias SoftwareTrimProgress = func||(u64, u64)

private struct SoftwareTrimAudio
{
    firstTime:    u64
    endTime:      u64
    firstCopy:    u64
    afterCopy:    u64
    presentation: AudioPresentationRange
}

private struct SoftwareTrimPlan
{
    sourceStart:      u64
    sourceEnd:        u64
    firstVideoTime:   u64
    firstCopiedFrame: u64
    audio:            Array!{SoftwareTrimAudio}
}

// Trims a software H.264 recording precisely, copying its unchanged compressed interior.
//
// Keeps zero-based pictures in `[firstFrame, afterLastFrame)`. Their original durations and
// every available AAC track are retained. At most the dependent first GOP is decoded/encoded;
// copying resumes at its next IDR. `edits` also re-encodes only passages affected by pixel changes
// and their dependent tails. Audio packets include transform history, hidden by exact
// presentation edits. Players must honor those edits for sample-accurate sound boundaries.
//
// The AVC configuration must match [[Video.H264.Encoder]] and pictures must have equal decode
// and presentation times. Unsupported sources fail with [[Core.Errors.UnsupportedFormatError]];
// no approximate key-frame snapping is performed. Memory holds one GOP picture, bounded mux
// groups, the reader's indexes and one encoded packet, not all retained media.
// The destination is replaced atomically after completion; the original and a previous target
// survive failure. The source and target may name the same file.
// A cancelled calling task fails with [[Video.Mp4.SoftwareTrimCancelledError]].
// `progress`, when supplied, reports the retained picture count through the plan scan and packet
// write. Its callback runs on the calling thread and must not block.
//
// ## Example
//
// ```swag
// let work = try Video.Mp4.trimSoftwareRecording("recording.mp4", "excerpt.mp4", 31, 215_969)
// Core.Console.println("Pictures copied: ", work.copiedVideoFrames)
// ```
func trimSoftwareRecording(sourceFileName, targetFileName: string, firstFrame, afterLastFrame: u64, options: FragmentedOptions = {60, 4 * 1024 * 1024, 100, true}, edits: SoftwareTrimEdits = {}, progress: maybe SoftwareTrimProgress = null)->SoftwareTrimResult fail
{
    if firstFrame >= afterLastFrame
    {
        fail BadParameterError{"software video trim needs a nonempty frame range"}
    }

    var source = try FragmentedPacketCursor.open(sourceFileName)
    defer source.close()
    var encoder = try H264.Encoder.create(source.width(), source.height())
    if not Slice.equals(encoder.decoderConfig(), source.avcConfig())
    {
        fail UnsupportedFormatError{"software video trim needs a compatible AVC configuration"}
    }

    let frames = afterLastFrame - firstFrame
    if progress
    {
        progress(0, frames * 2)
    }

    var plan   = try SoftwareTrimPlan.create(sourceFileName, firstFrame, afterLastFrame, progress)
    var reader = try openReader(sourceFileName)
    defer reader.close()
    if edits.ranges.count and not edits.render
    {
        fail BadParameterError{"software video edits need a frame renderer"}
    }

    for range in edits.ranges where range.firstFrame >= range.afterLastFrame or
                                    range.afterLastFrame > reader.frameCount()
    {
        fail BadParameterError{"software video edit range is outside the source"}
    }

    var audioPlan = #move plan.audio
    var configs: Array!{FragmentedAudioConfig}
    for index in source.audioTrackCount()
    {
        let config = try source.audioTrack(index)
        configs.add({config.sampleRate, config.channelCount, config.decoderConfig})
        let track = ref audioPlan[index]
        if not track.endTime
        {
            continue
        }

        let clock = try Timebase.create(config.sampleRate)
        var start = try clock.convertFrom(plan.sourceStart, source.timescale())
        var end   = try clock.convertFrom(plan.sourceEnd, source.timescale())
        if start < track.firstTime
        {
            fail UnsupportedFormatError{"software video trim cannot rebase a late-starting audio track"}
        }

        let sound = reader.audioTrack(cast(u32, index))
        if not sound
        {
            continue
        }

        var available = track.endTime
        var edit: AudioPresentationRange
        if try source.tryAudioPresentationRange(index, ref edit)
        {
            let relativeStart = try clock.convertFrom(plan.sourceStart - plan.firstVideoTime, source.timescale())
            let relativeEnd   = try clock.convertFrom(plan.sourceEnd - plan.firstVideoTime, source.timescale())
            if edit.firstSample > Swag.U64.Max - Math.max(relativeEnd, edit.sampleCount)
            {
                fail OverflowError{"software video trim audio range overflows"}
            }

            start     = edit.firstSample + relativeStart
            end       = edit.firstSample + relativeEnd
            available = edit.firstSample + edit.sampleCount
        }
        else
        {
            let origin = try clock.convertFrom(plan.firstVideoTime, source.timescale())
            let delay  = cast(u64, Math.round(sound.timelineStartSeconds() * config.sampleRate))
            if origin > Swag.U64.Max - delay or origin + delay > Swag.U64.Max - sound.sampleFrameCount()
            {
                fail OverflowError{"software video trim audio range overflows"}
            }

            available = origin + delay + sound.sampleFrameCount()
        }

        let finish = Math.min(Math.min(end, available), track.endTime)
        if start >= finish
        {
            continue
        }

        let packet = (start - track.firstTime) / 1_024
        track.firstCopy = track.firstTime + (packet ? packet - 1 : 0) * 1_024
        let remaining = finish - track.firstTime
        let packets   = remaining / 1_024 + cast(u64, remaining % 1_024 != 0)
        track.afterCopy    = track.firstTime + packets * 1_024
        track.presentation = {start - track.firstCopy, finish - start}
    }

    // The target may already be a temporary file belonging to the caller.
    let targetPath    = try Path.absolute(targetFileName)
    let temporaryName = Format.toString(".swag-trim-%.tmp", Guid128.random())
    let temporary     = Path.combine(Path.directoryName(targetPath), temporaryName)
    var ownsTemporary = true
    defer
    {
        if ownsTemporary
        {
            discard catch File.delete(temporary)
        }
    }

    var result: #returntype
    scope
    {
        var writer: FragmentedWriter
        if configs.count
        {
            writer = try FragmentedWriter.createWithAudioTracks(temporary,
                                                                source.width(),
                                                                source.height(),
                                                                source.timescale(),
                                                                source.avcConfig(),
                                                                configs.toSlice(),
                                                                options)
        }
        else
        {
            writer = try FragmentedWriter.create(temporary, source.width(), source.height(), source.timescale(), source.avcConfig(), options)
        }

        var packet:  FragmentedCursorPacket
        var bytes:   Array!{u8}
        var picture: Image
        var nv12:    Nv12Frame
        var videoIndex   = 0_u64
        var pendingAudio = 0_u64
        for ref track in audioPlan where track.presentation.sampleCount
        {
            pendingAudio += 1
        }

        var encoding = firstFrame < plan.firstCopiedFrame
        while (videoIndex < afterLastFrame or pendingAudio) and try source.nextPacket(ref packet)
        {
            if Swag.isCancelled()
            {
                fail SoftwareTrimCancelledError{}
            }

            if packet.isVideo
            {
                let index = videoIndex
                videoIndex += 1
                if progress and index >= firstFrame and index < afterLastFrame
                {
                    progress(frames + index - firstFrame + 1, frames * 2)
                }

                if index < firstFrame or index >= afterLastFrame
                {
                    continue
                }

                let time   = packet.info.decodeTime - plan.sourceStart
                var edited = false
                for range in edits.ranges where index >= range.firstFrame and index < range.afterLastFrame
                {
                    edited = true
                    break
                }

                if packet.info.isKeyFrame and not edited
                {
                    encoding = false
                }

                if edited and not encoding
                {
                    encoder  = try H264.Encoder.create(source.width(), source.height())
                    encoding = true
                }

                if encoding
                {
                    try reader.decodeFrameInto(ref picture, index)
                    if edited
                    {
                        let render = unwrap edits.render
                        try render(index, ref picture)
                    }

                    try nv12.convertFrom(ref picture)
                    try writer.addPacket(try encoder.encode(ref nv12, time, packet.info.duration))
                    result.encodedVideoFrames += 1
                }
                else
                {
                    try source.readPayload(packet, ref bytes)
                    try writer.addPacket({bytes.toSlice(), time, time, packet.info.duration, packet.info.isKeyFrame})
                    result.copiedVideoFrames += 1
                }
            }
            else
            {
                let track = ref audioPlan[packet.trackIndex]
                let time  = packet.info.decodeTime
                if not track.presentation.sampleCount or
                   time < track.firstCopy or
                   time >= track.afterCopy
                {
                    continue
                }

                try source.readPayload(packet, ref bytes)
                try writer.addAudioPacket({bytes.toSlice(), time - track.firstCopy, time - track.firstCopy,
                                           packet.info.duration, true},
                                          packet.trackIndex)
                result.copiedAudioPackets += 1
                if packet.info.duration >= track.afterCopy - time
                {
                    track.afterCopy = 0
                    pendingAudio    -= 1
                }
            }
        }

        var ranges: Array!{AudioPresentationRange}
        for track in audioPlan
        {
            ranges.add(track.presentation)
        }

        try writer.setPresentationEdits(0, ranges.toSlice())
        try writer.end()
    }

    reader.close()
    source.close()
    if progress
    {
        progress(frames * 2, frames * 2)
    }

    if Swag.isCancelled()
    {
        fail SoftwareTrimCancelledError{}
    }

    try File.move(targetPath, temporary)
    ownsTemporary = false
    return result
}

private impl SoftwareTrimPlan
{
    func create(path: string, firstFrame, afterLastFrame: u64, progress: maybe SoftwareTrimProgress)->SoftwareTrimPlan fail
    {
        var source = try FragmentedPacketCursor.open(path)
        var result: #returntype
        result.audio.resize(source.audioTrackCount())
        result.firstCopiedFrame = afterLastFrame
        var packet: FragmentedCursorPacket
        var index = 0_u64
        while try source.nextPacket(ref packet)
        {
            if Swag.isCancelled()
            {
                fail SoftwareTrimCancelledError{}
            }

            if packet.isVideo
            {
                if progress and index >= firstFrame and index < afterLastFrame
                {
                    progress(index - firstFrame + 1, (afterLastFrame - firstFrame) * 2)
                }

                if packet.info.presentationTime < 0 or
                   cast(u64, packet.info.presentationTime) != packet.info.decodeTime
                {
                    fail UnsupportedFormatError{"software video trim does not support reordered pictures"}
                }

                if index == 0
                {
                    result.firstVideoTime = packet.info.decodeTime
                }

                if index == firstFrame
                {
                    result.sourceStart = packet.info.decodeTime
                }

                if index >= firstFrame and index < result.firstCopiedFrame and packet.info.isKeyFrame
                {
                    result.firstCopiedFrame = index
                }

                if index + 1 == afterLastFrame
                {
                    result.sourceEnd = packet.info.decodeTime + packet.info.duration
                }

                index += 1
            }
            else
            {
                let track = ref result.audio[packet.trackIndex]
                if not track.endTime
                {
                    track.firstTime = packet.info.decodeTime
                }

                track.endTime = packet.info.decodeTime + packet.info.duration
            }
        }

        if afterLastFrame > index or not result.sourceEnd
        {
            fail BadParameterError{"software video trim frame range is outside the source"}
        }

        return result
    }
}
