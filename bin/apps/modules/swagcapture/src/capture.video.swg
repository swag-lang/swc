using Core, Core.Errors, Gui, Pixel, Audio, Video

func captureExportTemporaryPath(target: string)->String
{
    let name = Format.toString(".swag-export-%.tmp", Guid128.random())
    return Path.combine(Path.directoryName(target), name)
}

// Copies an unchanged recording without decoding it, then publishes it atomically.
internal func exportOriginalVideo(source: string, path: string, progress: maybe *CaptureVideoExportProgress = null) fail
{
    let targetPath = try Path.absolute(path)
    let sourcePath = try Path.absolute(source)
    if Path.equals(targetPath, sourcePath)
    {
        fail BadParameterError{"choose another file for the exported video"}
    }

    let temporary = captureExportTemporaryPath(targetPath)
    defer #fail discard catch File.delete(temporary)

    let total  = (try File.info(source)).size
    var input  = try File.openRead(source)
    var output = try File.openWrite(temporary)
    defer
    {
        input.close()
        output.close()
    }

    var buffer: Array!{u8}
    buffer.resize(1_048_576)
    var completed = 0_u64
    if progress
    {
        setVideoExportProgress(progress, .Copying, 0, total)
    }

    while true
    {
        if Swag.isCancelled()
        {
            fail Mp4.SoftwareTrimCancelledError{}
        }

        let count = try input.read(ref buffer[0], buffer.count)
        if not count
        {
            break
        }

        try output.writeAll(Swag.makeSlice(ref buffer[0], count))
        completed += count
        if progress
        {
            setVideoExportProgress(progress, .Copying, completed, total)
        }
    }

    output.close()
    try File.move(path, temporary)
}

internal func setVideoExportProgress(progress: *CaptureVideoExportProgress, mode: CaptureVideoExportMode, current, total: u64)
{
    Atomic.exchange(ref progress.mode, cast(u32, mode))
    Atomic.exchange(ref progress.current, current)
    Atomic.exchange(ref progress.total, total)
}

impl Capture
{
    mtd const hasOriginalVideoPixels()->bool => .frames and
                                                .forms.isEmpty() and
                                                .width == .frames.width and
                                                .height == .frames.height and
                                                .backImagePos == {}

    mtd const canExportVideoOnWorker()->bool => .media == .Video and not .mediaMissing and .hasOriginalVideoPixels()

    internal mtd videoExportSnapshot()->CaptureVideoExportSnapshot
    {
        return CaptureVideoExportSnapshot{.file, .linkedImage, .timeline, .width, .height,
                                          .privateSource, .isPrivate()}
    }

    mtd const canCopyOriginalVideo()->bool
    {
        if .media != .Video or .mediaMissing or not .frames
        {
            return false
        }

        return not .isTrimmed() and .hasOriginalVideoPixels()
    }

    // Places a standalone MP4 on the clipboard with the kept span and annotations.
    mtd copyVideo() fail
    {
        let folder = Path.combine(Env.getSpecialDirectory(.Temp).toString(), "Swag Capture")
        try Directory.create(folder, recurse: true)

        let name = Format.toString("%-%.mp4",
                                   Path.fileNameWithoutExtension(.file) orelse "video",
                                   Guid128.random())
        let path = Path.combine(folder, name)
        try .exportVideo(path)

        var files: Array!{String}
        files.add(path)
        Clipboard.setFiles(files.toSlice())
    }

    // Writes the kept video span with its visible annotations and separate sound tracks.
    // The MP4 beside the capture document remains the unmodified recording. Conversion uses `quality`;
    // copies and source-preserving trims keep the source's encoded quality.
    mtd exportVideo(path: string, quality: VideoQuality = .Balanced) fail
    {
        try .exportVideoImpl(path, quality)
    }

    internal mtd exportVideoOnWorker(path: string, quality: VideoQuality, progress: *CaptureVideoExportProgress) fail
    {
        try .exportVideoImpl(path, quality, progress)
    }

    private mtd exportVideoImpl(path: string, quality: VideoQuality, progress: maybe *CaptureVideoExportProgress = null) fail
    {
        if .media != .Video or .mediaMissing or not .frames
        {
            fail InvalidFormatError{"the capture has no video to export"}
        }

        let source     = .mediaFile()
        let targetPath = try Path.absolute(path)
        let sourcePath = try Path.absolute(source)
        if Path.equals(targetPath, sourcePath)
        {
            fail BadParameterError{"choose another file for the exported video"}
        }

        let frames = .frames
        let start  = .trimStart()
        let finish = .trimEnd()
        if finish <= start
        {
            fail BadParameterError{"the kept video span is empty"}
        }

        // A capture without edits keeps the original encoded picture and sound bytes.
        if .canCopyOriginalVideo()
        {
            if progress
            {
                try exportOriginalVideo(source, path, progress)
            }
            else
            {
                try exportOriginalVideo(source, path)
            }

            return
        }

        // Publish only a complete MP4. A failed export leaves an earlier destination intact.
        let temporary = captureExportTemporaryPath(targetPath)
        defer #fail discard catch File.delete(temporary)

        // Precise trims and timed annotations keep every unaffected compressed passage.
        // Unsupported imported formats retain the rendering path below; I/O errors do not.
        if .width == frames.width and .height == frames.height
        {
            let first = frames.frameAt(start)
            let after = finish >= frames.endTime ? frames.frameCount() : frames.frameAt(finish)
            if frames.timeOf(first) == start and
               (finish == frames.endTime or frames.timeOf(after) == finish)
            {
                var ranges: Array!{Mp4.SoftwareRenderRange}
                for form in .forms
                {
                    let begins = Math.max(start, form.timeStart)
                    let ends   = Math.min(finish, form.timeEnd ? form.timeEnd : frames.endTime)
                    if begins >= ends
                    {
                        continue
                    }

                    var left = frames.frameAt(begins)
                    if frames.timeOf(left) < begins
                    {
                        left += 1
                    }

                    var right = ends >= frames.endTime ? frames.frameCount() : frames.frameAt(ends)
                    if right < frames.frameCount() and frames.timeOf(right) < ends
                    {
                        right += 1
                    }

                    if left < right
                    {
                        ranges.add({left, right})
                    }
                }

                let renderer: Mp4.SoftwareFrameRenderer = func|capture = me|(frameIndex: u64, image: *Image) fail
                {
                    try capture.showFrame(frameIndex)
                    var edited = capture.toImage()
                    if not edited.isValid()
                    {
                        fail InvalidFormatError{"the video frame could not be rendered"}
                    }

                    deref image = #move edited
                }

                let playhead = .playhead
                defer
                {
                    if ranges.count
                    {
                        catch .showFrame(playhead)
                    }
                }

                var report: maybe Mp4.SoftwareTrimProgress
                if let reporter = progress
                {
                    report = func|reporter|(completed, total: u64)
                    {
                        setVideoExportProgress(unwrap reporter, .Preserving, completed, total)
                    }
                }

                var copied = false
                catch
                {
                    discard try Mp4.trimSoftwareRecording(source, temporary, first, after, edits: Mp4.SoftwareTrimEdits{ranges.toSlice(), renderer}, progress: report)
                    copied = true
                } as e
                {
                    if not (e is UnsupportedFormatError)
                    {
                        fail e
                    }
                }

                if copied
                {
                    try File.move(path, temporary)
                    return
                }
            }
        }

        var input = try Video.Mp4.openReader(source)
        defer input.close()
        var audioConfigs: Array!{Mp4.SoftwareAudioConfig}
        for index in cast(u64, input.audioTrackCount())
        {
            let sound     = unwrap input.audioTrack(cast(u32, index))
            let bandwidth = sound.numChannels() == 1 ? Aac.Bandwidth.Voice : Aac.Bandwidth.Full
            audioConfigs.add({sound.sampleRateHz(), cast(u16, sound.numChannels()), bandwidth})
        }

        let width       = .width + (.width % 2)
        let height      = .height + (.height % 2)
        let videoFrames = Math.max(frames.frameAt(finish) - frames.frameAt(start), 1)
        let totalWork   = videoFrames + 1
        if progress
        {
            setVideoExportProgress(progress, .Converting, 0, totalWork)
        }

        var recording = try Mp4.SoftwareRecording.createWithAudioTracks(temporary,
                                                                        width,
                                                                        height,
                                                                        1_000_000,
                                                                        audioConfigs.toSlice(),
                                                                        quantizationQp: quality.quantizationQp())
        let playhead = .playhead
        defer catch .showFrame(playhead)

        // An odd-sided capture is framed in an even picture whose extra column or row stays white:
        // that picture is made once, and only the capture's rows are copied into it per frame.
        var padded:      Image
        var outputFrame: u64
        var outputTime:  u64
        for frame in frames.frameAt(start) until frames.frameCount()
        {
            if Swag.isCancelled()
            {
                fail Mp4.SoftwareTrimCancelledError{}
            }

            let shown = Math.max(frames.timeOf(frame), start)
            if shown >= finish
            {
                break
            }

            let next = frame + 1 < frames.frameCount() ? frames.timeOf(frame + 1) : frames.endTime
            if next <= shown
            {
                continue
            }

            var remaining = Math.min(next, finish) - shown
            if not remaining
            {
                continue
            }

            try .showFrame(frame)
            var edited: Image
            var picture = ref .backImg
            if not .hasOriginalVideoPixels()
            {
                edited  = .toImage()
                picture = ref edited
            }

            if not picture.isValid()
            {
                fail InvalidFormatError{"the video frame could not be rendered"}
            }

            if picture.width != width or picture.height != height
            {
                if not padded.isValid()
                {
                    padded = Image.create(width, height, .BGRA8)
                    padded.fill(Argb.White)
                }

                for row in cast(u64, picture.height)
                {
                    Memory.copy(padded.pixels.storage() + row * cast(u64, padded.rowStride),
                                picture.pixels.storage() + row * cast(u64, picture.rowStride),
                                cast(u64, picture.width) * 4)
                }

                picture = ref padded
            }

            while remaining
            {
                let duration = cast(u32, Math.min(remaining, cast(u64, Swag.U32.Max)))
                try recording.addFrame(picture, FrameSlot{outputFrame, outputTime, duration, 0})
                outputFrame += 1
                outputTime  += duration
                remaining   -= duration
            }

            if progress
            {
                setVideoExportProgress(progress, .Converting, frame - frames.frameAt(start) + 1, totalWork)
            }
        }

        if not outputFrame
        {
            fail InvalidFormatError{"the kept video span has no frame"}
        }

        for index in cast(u64, input.audioTrackCount())
        {
            let trackIndex = cast(u32, index)
            let sound      = unwrap input.audioTrack(trackIndex)
            try exportVideoSound(ref recording, sound, start, finish, trackIndex)
        }

        try recording.end()
        if Swag.isCancelled()
        {
            fail Mp4.SoftwareTrimCancelledError{}
        }

        if progress
        {
            setVideoExportProgress(progress, .Converting, totalWork, totalWork)
        }

        try File.move(path, temporary)
    }
}

// Streams only the kept sample range into one output AAC track, without retaining the sound in
// memory. A source ending before the video span leaves silence to its end.
private func exportVideoSound(recording: *Mp4.SoftwareRecording, sound: *const SoundFile, start, finish: u64, trackIndex: u32) fail
{
    let rate        = cast(u64, sound.sampleRateHz())
    let channels    = cast(u64, sound.numChannels())
    let sourceStart = cast(u64, Math.round(Math.max(sound.timelineStartSeconds(), 0) * 1_000_000))
    let from        = start > sourceStart ? (start - sourceStart) * rate / 1_000_000 : 0
    let wanted      = (finish - start) * rate / 1_000_000
    let leading     = sourceStart > start ? Math.min(wanted, (sourceStart - start) * rate / 1_000_000) : 0
    var written     = leading
    var failure: Swag.Error

    func writeSilence(recording: *Mp4.SoftwareRecording, track: u32, channels, count: u64) fail
    {
        var zeros: [2 * 1_024] s16
        var remaining = count
        while remaining
        {
            if Swag.isCancelled()
            {
                fail Mp4.SoftwareTrimCancelledError{}
            }

            let frames = Math.min(remaining, 1_024_u64)
            try recording.addAudioFrames(Swag.makeSlice(ref zeros[0], frames * channels), track)
            remaining -= frames
        }
    }

    try writeSilence(recording, trackIndex, channels, leading)
    if from < sound.sampleFrameCount() and written < wanted
    {
        let count  = Math.min(wanted - written, sound.sampleFrameCount() - from)
        let append = func|recording, trackIndex, channels, written = ref written,
            failure = ref failure|(part: [..] const s16)->bool
        {
            if Swag.isCancelled()
            {
                return false
            }

            catch recording.addAudioFrames(part, trackIndex) as e
            {
                failure.capture(e)
                return false
            }

            deref written += part.count / channels
            return true
        }

        try sound.decodePcm16(from, count, append)
        if failure.value()
        {
            try failure.raise()
        }

        if Swag.isCancelled()
        {
            fail Mp4.SoftwareTrimCancelledError{}
        }
    }

    try writeSilence(recording, trackIndex, channels, wanted - written)
}
