using Core, Core.Errors, Pixel, Video

impl Capture
{
    // Writes `time`, in microseconds, as minutes and two-digit seconds, with the hours in front past
    // an hour and the tenth of a second when `tenths` is set.
    func clockText(time: u64, tenths = false)->String
    {
        // A format has no zero padding: two-digit fields are written digit by digit, in place.
        // The timeline paints this reading for every frame it plays.
        func digit(result: *String, value: u64)
        {
            result.append(cast(u8, '0'_u8 + value % 10))
        }

        let seconds = time / 1_000_000
        var result: String
        if seconds >= 3600
        {
            result.appendFormat("%:", seconds / 3600)
            digit(ref result, (seconds / 600) % 6)
            digit(ref result, (seconds / 60) % 10)
        }
        else
        {
            result.appendFormat("%", seconds / 60)
        }

        result += ":"
        digit(ref result, (seconds % 60) / 10)
        digit(ref result, seconds % 10)
        if tenths
        {
            result += "."
            digit(ref result, time / 100_000)
        }

        return result
    }

    // Returns whether the capture has a duration, rather than one picture.
    mtd const isTimed()->bool => .media != .Picture

    mtd const isPrivate()->bool => .privateSource.privateMode

    mtd const canUpdateLinkedMedia()->bool
    {
        switch #complete .media
        {
        case .Picture:   return .linkedImage.isEmpty() or CaptureImages.canSave(.linkedImage)
        case .Animation: return not .mediaMissing and not .linkedImage.isEmpty() and Path.hasExtension(.linkedImage, ".gif")
        case .Video:     return not .mediaMissing and not .linkedImage.isEmpty() and isCaptureVideoFile(.linkedImage)
        }
    }

    mtd privateSourceAvailable()->bool
    {
        if .privateSourceLost
        {
            return false
        }

        .privateSourceLost = not isPrivateSourceLive(.linkedImage, .privateSource)
        return not .privateSourceLost
    }

    // Returns whether `path` is still there, on the very mount `policy` was read from.
    func isPrivateSourceLive(path: string, policy: File.MountPrivacy)->bool
    {
        let live = File.MountPrivacy.query(path)
        return live.channel == policy.channel and live.instance == policy.instance and File.exists(path)
    }

    // Private videos are read from their mount. Library captures keep their original media beside the SCC.
    mtd const mediaFile()->String => .isPrivate() ? .linkedImage : mediaPathOf(.file, .media)

    // Returns the file a capture is linked to, or empty for none.
    //
    // A picture is linked to the image it was saved as. A video is linked to the MP4 that stands
    // beside its document, as long as that file is there.
    mtd const linkedFile()->String
    {
        if .media != .Video or not .linkedImage.isEmpty()
        {
            return .linkedImage
        }

        if .mediaMissing
        {
            return {}
        }

        return mediaPathOf(.file, .Video)
    }

    // Returns the timed media path, accepting legacy videos with the document's exact stem.
    // New video names differ from SCC documents so players do not load them as SCC captions.
    func mediaPathOf(file: string, media: CaptureMedia = .Animation)->String
    {
        var name = String.from(Path.fileNameWithoutExtension(file) orelse "")
        if media == .Video
        {
            name += CaptureVideoExtension
            let current = Path.combine(Path.directoryName(file), Format.toString("video-%", name))
            if File.exists(current)
            {
                return current
            }

            let legacy = Path.combine(Path.directoryName(file), name)
            if File.exists(legacy)
            {
                return legacy
            }

            return current
        }

        name += CaptureMediaExtension
        return Path.combine(Path.directoryName(file), name)
    }

    // Lists the kinds of timed media standing beside `file`. Only a capture has companions: a
    // movie named like a picture is a file of its own, which neither follows nor dies with it.
    func companionKinds(file: string)->Array!{CaptureMedia}
    {
        var result: #returntype
        if not isFileName(file)
        {
            return result
        }

        for kind in [CaptureMedia.Animation, CaptureMedia.Video] where File.exists(mediaPathOf(file, kind))
        {
            result.add(kind)
        }

        return result
    }

    // Copies the frame and video files that stand beside the capture `source` to the names they
    // take beside `target`.
    func duplicateCompanions(target, source: string) fail
    {
        for kind in companionKinds(source)
        {
            try File.duplicate(mediaPathOf(target, kind), mediaPathOf(source, kind))
        }
    }

    // Deletes the frame and video files that stand beside the capture `file`.
    func deleteCompanions(file: string) fail
    {
        for kind in companionKinds(file)
        {
            try File.delete(mediaPathOf(file, kind))
        }
    }

    // Copies the capture file `source` to `target`, with its frame file when it has one. Nothing
    // is left at `target` when a copy fails.
    func duplicateFiles(target, source: string) fail
    {
        discard g_CaptureSaves.flush(source)
        try File.duplicate(target, source)
        defer #fail
        {
            discard catch deleteCompanions(target)
            discard catch File.delete(target)
        }

        try duplicateCompanions(target, source)
    }

    // Renames the capture or image `source` to `target`, with its frame file when it has one.
    // Everything is back at `source` when one of the files cannot follow, and a file already at
    // `target` is never replaced.
    func renameFiles(target, source: string) fail
    {
        discard g_CaptureSaves.flush(source)
        var origins, places: Array!{String}
        for kind in companionKinds(source)
        {
            origins.add(mediaPathOf(source, kind))
            places.add(mediaPathOf(target, kind))
        }

        // The recovery of interrupted recordings adopts a video of the library that has no
        // document, so the document enters the library first and leaves it last.
        let entersLibrary = Path.equals(Path.directoryName(target) orelse "", Library.getFolder())
        let documentAt    = entersLibrary ? 0_u64 : origins.count
        origins.insertAt(documentAt, String.from(source))
        places.insertAt(documentAt, String.from(target))

        var renamed: u64
        defer #fail
        {
            for i in renamed
            {
                discard catch File.move(origins[i], places[i], replace: false)
            }
        }

        for i in origins.count
        {
            try File.move(places[i], origins[i], replace: false)
            renamed += 1
        }
    }

    // Moves the capture or image `source` to `target` by copying it, for a target on another file
    // system. The document is deleted first: when it cannot be, the copy goes away and `source`
    // is still whole. Past that point the move holds, and a companion that stays behind costs its
    // space, never the capture.
    func transferFiles(target, source: string) fail
    {
        try duplicateFiles(target, source)
        catch File.delete(source) as err
        {
            discard catch deleteFiles(target)
            fail err
        }

        discard catch deleteCompanions(source)
    }

    // Deletes the capture file `file` and its frame file.
    func deleteFiles(file: string) fail
    {
        discard g_CaptureSaves.flush(file)
        try deleteCompanions(file)
        try File.delete(file)
    }

    // Makes a new animation capture in the library from the animated picture at `path`, its frames
    // written to a frame file; null when the picture holds fewer than two frames of animation.
    func importAnimation(path: string, privateSource: File.MountPrivacy = {})->maybe *Capture fail
    {
        var reader = try CaptureImages.openAnimation(path)
        let info   = ref reader.info

        var animated = 0
        for frame in info.frames where frame.kind == .Animation
        {
            animated += 1
        }

        if animated < 2 or info.canvasWidth <= 0 or info.canvasHeight <= 0
        {
            return null
        }

        if privateSource.privateMode
        {
            let result = Memory.new!{Capture}()
            defer #fail Memory.delete(result)
            result.privateSource = privateSource
            result.linkedImage   = path
            result.sourceKind    = .ImageFile
            result.capturedAt    = Time.DateTime.now()
            var frames = TimedReader.fromAnimation(#move reader)
            try result.adoptFrames(ref frames, .Animation, path)
            return result
        }

        // The frames are the composited canvas of each step, held for their encoded duration; an
        // unspecified one shows for a tenth of a second, as viewers do.
        let file   = Library.newFileName()
        let media  = mediaPathOf(file)
        var writer = try Frames.Writer.create(media, info.canvasWidth, info.canvasHeight, .RGBA8)
        defer #fail discard catch File.delete(media)

        let frameCount = info.frames.count
        var time       = 0_u64
        for index in frameCount where reader.info.frames[index].kind == .Animation
        {
            let seconds = reader.info.frames[index].durationSeconds
            var picture = try reader.read(cast(u32, index))
            if picture.pixelFormat != .RGBA8
            {
                picture.convertTo(.RGBA8)
            }

            try writer.add(picture, time)

            time += seconds > 0 ? cast(u64, seconds * 1_000_000) : 100_000
        }

        try writer.close(time)

        let result = Memory.new!{Capture}()
        defer #fail Memory.delete(result)
        result.file       = file
        result.sourceKind = .ImageFile
        result.capturedAt = Time.DateTime.now()
        try result.adoptRecording()
        return result
    }

    // Makes the capture an animation over the frame file recorded beside its file, and shows the
    // first frame.
    mtd adoptRecording() fail
        where ends any TimedReader => try .adoptMedia(.Animation)

    // Makes a newly completed MP4 the editable timed media of this capture.
    mtd adoptVideo() fail
        where ends any TimedReader => try .adoptMedia(.Video)

    // Imports a video with an independent library original unless it comes from a private mount.
    func importVideo(path: string, privateSource: File.MountPrivacy)->*Capture fail
    {
        let result = Memory.new!{Capture}()
        defer #fail Memory.delete(result)
        result.privateSource = privateSource
        result.linkedImage   = path
        result.sourceKind    = .ImageFile
        result.capturedAt    = Time.DateTime.now()
        defer #fail
        {
            result.closeMedia()
            if not result.file.isEmpty()
            {
                discard catch File.delete(mediaPathOf(result.file, .Video))
            }
        }

        if not result.isPrivate()
        {
            result.file = Library.newFileName()
            try File.duplicate(mediaPathOf(result.file, .Video), path)
        }

        try result.adoptVideo()
        return result
    }

    // Makes the `media` file beside the capture its timed media, sized after it, and shows the
    // first frame.
    private mtd adoptMedia(media: CaptureMedia) fail
    {
        .closeMedia()

        let path   = .isPrivate() ? .linkedImage : mediaPathOf(.file, media)
        var frames = try TimedReader.open(path, media)
        try .adoptFrames(ref frames, media, path)
    }

    private mtd adoptFrames(frames: *TimedReader, media: CaptureMedia, path: string) fail
    {
        if not frames.frameCount()
        {
            fail Errors.InvalidFormatError{}
        }

        .media               = media
        .timeline.frameCount = frames.frameCount()
        .timeline.duration   = frames.endTime
        .timeline.mediaSize  = (try File.info(path)).size
        .width, .widthOrg    = frames.width
        .height, .heightOrg  = frames.height
        .playhead            = 0
        .mediaMissing        = false

        .takeFrames(frames)
        try .showFrame(0)
    }

    // Opens the frame file of a timed capture and shows the frame at the playhead. A file that is
    // missing, unreadable or was replaced since the recording marks the media missing.
    mtd openMedia()
        where ends any TimedReader
    {
        .closeMedia()
        .mediaMissing = true

        let path = .mediaFile()
        let info = catch File.info(path)
        {
            return
        }
        if info.size != .timeline.mediaSize
        {
            return
        }

        func openSource(path: string, media: CaptureMedia, privateMode: bool)->TimedReader fail
        {
            if privateMode and media == .Animation
            {
                var reader = try CaptureImages.openAnimation(path)
                return TimedReader.fromAnimation(#move reader)
            }

            return try TimedReader.open(path, media)
        }

        var frames = catch openSource(path, .media, .isPrivate())
        {
            return
        }
        if frames.frameCount() != .timeline.frameCount or frames.frameCount() == 0
        {
            return
        }

        .takeFrames(ref frames)
        catch .showFrame(Math.min(.playhead, .timeline.frameCount - 1))
        {
            return
        }

        .mediaMissing = false
    }

    // Returns the time of the frame at the playhead, in microseconds; zero for a picture.
    mtd const playheadTime()->u64
    {
        if not .isTimed()
        {
            return 0
        }

        let frames = .frames
        if not frames
        {
            return 0
        }

        return frames.timeOf(.playhead)
    }

    // Returns whether `itf` shows at the playhead: always on a picture, inside its time span on a
    // timed capture.
    mtd const isFormShown(itf: IForm)->bool
    {
        if .inPlaceEdit and g_CaptureMedia != .Picture
        {
            return false
        }

        if not .isTimed()
        {
            return true
        }

        let form: *BaseForm = itf
        let time = .playheadTime()
        return time >= form.timeStart and (form.timeEnd == 0 or time < form.timeEnd)
    }

    // Returns where the kept part of a timed capture starts, in microseconds.
    mtd const trimStart()->u64 => .timeline.inPoint

    // Returns where the kept part of a timed capture ends, in microseconds.
    mtd const trimEnd()->u64 => .timeline.outPoint ? .timeline.outPoint : .timeline.duration

    // Returns the length of the kept part, in microseconds; zero for a picture.
    mtd const keptDuration()->u64 => .isTimed() ? .trimEnd() - .trimStart() : 0

    // Returns whether the capture keeps less than its whole recording.
    mtd const isTrimmed()->bool => .timeline.inPoint != 0 or .timeline.outPoint != 0

    // Keeps a non-empty part of the recording from `inPoint` until `outPoint`, in microseconds,
    // as one undoable edit. An `outPoint` of zero, or at the end, keeps it to its end.
    mtd setTrim(inPoint, outPoint: u64)
    {
        if not .isTimed()
        {
            return
        }

        let duration = .timeline.duration
        if duration == 0
        {
            return
        }

        let finish        = outPoint == 0 or outPoint >= duration ? duration : Math.max(outPoint, 1)
        let start         = Math.min(inPoint, finish - 1)
        let trimmedFinish = finish >= duration ? 0 : finish
        if start == .timeline.inPoint and trimmedFinish == .timeline.outPoint
        {
            return
        }

        with let undo = .newUndo(.SetTrim)
        {
            .trimIn  = start
            .trimOut = trimmedFinish
        }

        .pushUndo(undo)
        .hasChanged()
    }

    // Moves the playhead by `step` frames, within the capture.
    mtd stepFrame(step: s64) fail
    {
        let frames = .frames
        if not frames
        {
            return
        }

        let last   = cast(s64, frames.frameCount()) - 1
        let target = Math.clamp(cast(s64, .playhead) + step, 0, last)
        try .showFrame(cast(u64, target))
    }

    // Makes the selected forms start, or end, at the playhead, as one undoable edit. A boundary
    // that would cross the other one stops one microsecond before or after it.
    mtd setSelectionSpan(start: bool)
    {
        .setSelectionSpanAt(start, .playheadTime())
    }

    // Places the selected forms' start or end at `time` as one undoable edit. Zero as an end
    // means that the forms continue to the end of the recording.
    mtd setSelectionSpanAt(start: bool, time: u64)
    {
        if not .isTimed() or .selection.isEmpty()
        {
            return
        }

        with let undo = .newUndo(.SetTimeSpan)
        {
            .spanTime  = Math.min(time, me.timeline.duration)
            .spanStart = start
        }

        .pushUndo(undo)
        .hasChanged()
    }

    // Shows the selected forms for the whole capture again, as one undoable edit.
    mtd clearSelectionSpan()
    {
        if not .isTimed() or .selection.isEmpty()
        {
            return
        }

        with let undo = .newUndo(.SetTimeSpan)
        {
            .spanClear = true
        }

        .pushUndo(undo)
        .hasChanged()
    }

    // Returns whether this capture is the one stored in `file`.
    mtd const isStoredIn(file: string)->bool => not .file.isEmpty() and Path.equals(.file, file)

    // Closes the frame file of a timed capture.
    mtd closeMedia()
        where ends any TimedReader
    {
        if not .frames
        {
            return
        }

        Memory.delete(.frames)
        .frames = null
    }

    // Shows frame `frame` on the canvas.
    mtd showFrame(frame: u64) fail
    {
        if .media == .Video
        {
            try .frames!.readVideoInto(ref .backImg, frame)
        }
        else
        {
            let picture = try .frames!.read(frame)
            .backImg = deref picture
        }

        .playbackPlanar = false
        .playhead       = frame
        .backgroundChanged()
        .editView?.invalidate()
    }

    // Presents video without converting its decoded YUV planes to RGB on the interface thread.
    // The editable RGB image is restored when an edit or an explicit seek needs it.
    mtd showPlaybackFrame(frame: u64) fail
        where ends any TimedReader.video
    {
        if .media != .Video or not .frames!.video.hasPlanarFrames()
        {
            try .showFrame(frame)
            return
        }

        try .frames!.readVideoPlanesInto(ref .playbackPlanes, frame)
        .playbackPlanar = true
        .playhead       = frame
        .backgroundChanged()
        .editView?.invalidate()
    }

    // Takes a decoded playback picture without copying its full-resolution planes.
    mtd presentPlaybackFrame(planes: *PlanarFrame, frame: u64)
        where .playbackPlanes.luma keeps planes
        where planes.luma keeps me
    {
        var spare = #move .playbackPlanes
        .playbackPlanes = #move deref planes
        deref planes    = #move spare
        .playbackPlanar = true
        .playhead       = frame
        .backgroundChanged()
        .editView?.invalidate()
    }

    // Writes the animation, with its annotations, as an animated GIF at `path`.
    //
    // Each frame is shown on the canvas in turn to be rendered; the frame at the playhead is
    // shown again afterwards. The interface thread can export a capture it shows. Another thread
    // exports a copy of its own, and gives the `exchange` that composes its annotated frames.
    mtd exportAnimation(path: string, progress: maybe *CaptureVideoExportProgress = null, exchange: maybe *CaptureFrameExchange = null) fail
    {
        if .mediaMissing or not .frames
        {
            fail InvalidFormatError{"the capture has no animation to export"}
        }

        let frames   = .frames
        let playhead = .playhead
        defer catch .showFrame(playhead)

        var writer = try Gif.AnimationWriter.create(path, .width, .height)
        defer #fail discard catch File.delete(path)

        // Only the kept part is written: each frame is held for the time it shows inside it.
        let start  = .trimStart()
        let finish = .trimEnd()
        let count  = frames.frameCount()
        let first  = frames.frameAt(start)
        let total  = Math.max(frames.frameAt(finish) - first, 1)
        for frame in first until count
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

            let next = frame + 1 < count ? frames.timeOf(frame + 1) : frames.endTime
            try .showFrame(frame)
            var composed: Image
            let picture = try .exportedFrame(ref composed, exchange)
            try writer.addFrame(deref picture, Math.min(next, finish) - shown)
            if progress
            {
                setVideoExportProgress(progress, .Converting, Math.min(frame - first + 1, total), total)
            }
        }

        try writer.end()
    }

    // Keeps `frames` open as the frames of the capture.
    private mtd takeFrames(frames: *TimedReader)
    {
        let owned = Memory.new!{TimedReader}()
        deref owned = #move deref frames
        .frames     = owned
    }
}
