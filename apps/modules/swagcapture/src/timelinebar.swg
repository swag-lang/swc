using Core, Pixel, Audio, Video, Gui

// The timeline of a timed capture, on a floating panel under the canvas: play and pause, the time
// at the playhead against the length, and a track the playhead is dragged along. A picture has
// none.
const TimelineHeight     = 40.0      // Logical height of the bar.
const TimelinePadding    = 8.0       // Air inside the bar.
const TimelineButton     = 28.0      // Side of the play command.
const TimelineTextWidth  = 104.0     // Room for the time reading.
const TimelineGap        = 8.0       // Air between the bar and the hint line.
const TimelineThumbnails = 6         // Fixed decoding budget for the visible passage.

struct TimelineBar
{
    using wnd: Wnd

    late main:        *MainWnd
    late panel:       *FloatingPanel     // The floating ground the bar stands on, placed by the main window.
    late playButton:  *IconButton
    late cutButton:   *IconButton
    late trimMarks:   *StackLayoutCtrl
    late trimOutput:  *StackLayoutCtrl
    late trimStartButton, trimEndButton, exportButton, replaceButton, cancelExportButton: *IconButton
    late keptReading: *Label
    playTimer:        maybe *Gui.Timer
    seekTimer:        maybe *Gui.Timer
    playStart:        u64     // Monotonic time playback started, in microseconds.
    pinnedClock:      u64     // Nonzero replaces the monotonic clock of playback, for tests.
    playFrom:         u64     // Capture time playback started from, in microseconds.
    audioReader:      maybe *Video.Reader
    audioVoices:      [2] maybe *Voice
    audioVoiceCount:  u32
    audioPath:        String
    silentPath:       String     // The video last found to have no sound, until the audio is disposed.
    ownsAudioEngine:  bool
    audioClockLast:   f64 = -1
    isDragging:       bool
    dragEdge:         TimelineEdge
    trimDragTime:     u64
    dragFromStart:    u64     // Selected form's span when its end is dragged.
    dragFromEnd:      u64
    viewStart:        u64             // First time visible on the track.
    zoom:             f32 = 1         // One shows the whole recording.
    readingFont:      maybe *Font     // The font and duration `readingWidth` was measured for.
    readingDuration:  u64
    readingWidth:     f32
    viewCapture:      maybe *Capture
    thumbReader:      maybe *TimedReader
    thumbTextures:    [TimelineThumbnails] Texture
    thumbStart:       u64
    thumbSpan:        u64
    thumbsReady:      bool
    decoder:          TimelineVideoDecoder     // Decodes video pictures ahead of playback.
}

// What a press on the track drags.
enum TimelineEdge
{
    None          // The playhead.
    CutStart      // The first retained video frame.
    CutEnd        // The end of the retained video span.
    FormStart     // The selected form's first visible time.
    FormEnd       // The selected form's end.
}

// Distance at which a press takes a selected form edge rather than the playhead.
const TimelineEdgeReach = 6.0

impl IWnd for TimelineBar
{
    mtd impl onLayout() => .layoutTrimControls()

    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .stopTimer(ref .seekTimer)
        .decoder.close()
        .disposeAudio()
        .clearThumbnails()
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        let capture = .capture()
        if not capture or not capture.frames
        {
            return
        }

        let painter = evt.paintContext.painter
        let metrics = .themeMetrics()
        let colors  = .themeColors()
        painter.setParams(.Antialiased)

        // The time at the playhead, with tenths, against the length of the capture.
        let frames = capture.frames
        let time   = frames.timeOf(capture.playhead)
        var text   = Capture.clockText(time, tenths: true)
        text += " / "
        text += Capture.clockText(frames.endTime)
        let font  = .theme().createDefaultFontFs(metrics.defaultFontSize - 1)
        let textX = TimelinePadding + TimelineButton + TimelinePadding
        let track = .trackRect()
        painter.drawString(textX, font.opticalLineTop(track.vertCenter()), text, font, colors.softText)

        // The kept part sits on a compact rail. Its bounds mark the trim, while the playhead
        // shows progress through it; the recording outside it stays visibly muted.
        if .zoom > 1
        {
            .prepareThumbnails(capture)
        }

        for texture, slot in .thumbTextures where .zoom > 1 and texture.isValid()
        {
            let width = track.width / TimelineThumbnails
            painter.drawTexture({track.x + slot * width + 2, track.y + 2,
                                 Math.max(width - 4, 1), 12},
                                texture)
            painter.fillRect({track.x + (slot + 0.5) * width, track.vertCenter() - 4, 1, 8}, colors.faintText)
        }

        let played     = .trackX(time)
        let keepL      = .trackX(.dragEdge == .CutStart ? .trimDragTime : capture.trimStart())
        let keepR      = .trackX(.dragEdge == .CutEnd ? .trimDragTime : capture.trimEnd())
        let videoCut   = capture.media == .Video and capture.isTrimmed()
        let railHeight = track.height * 0.15
        let railRadius = railHeight * 0.5
        let railY      = track.y + track.height * 0.5
        if videoCut
        {
            .paintVideoCut(painter, track, keepL, keepR)
        }
        else
        {
            painter.fillRoundRect({track.x, railY - railRadius, track.width, railHeight}, railRadius, railRadius, colors.raised)
            let shownLeft  = Math.max(keepL, track.x)
            let shownRight = Math.min(Math.min(played, keepR), track.right())
            if shownRight > shownLeft
            {
                painter.fillRoundRect({shownLeft, railY - railRadius, shownRight - shownLeft, railHeight}, railRadius, railRadius, colors.arc)
            }
        }

        if capture.media != .Video and capture.isTrimmed()
        {
            let shade      = colors.disabled.withAlpha(72)
            let beforeEnd  = Math.clamp(keepL, track.x, track.right())
            let afterStart = Math.clamp(keepR, track.x, track.right())
            if beforeEnd > track.x
            {
                painter.fillRoundRect({track.x, railY - railRadius, beforeEnd - track.x, railHeight}, railRadius, railRadius, shade)
            }

            if afterStart < track.right()
            {
                painter.fillRoundRect({afterStart, railY - railRadius, track.right() - afterStart, railHeight}, railRadius, railRadius, shade)
            }
        }

        for bound in [keepL, keepR] where capture.media != .Video and bound >= track.x and bound <= track.right()
        {
            let boundWidth = railHeight / 3
            painter.fillRoundRect({bound - boundWidth * 0.5, railY - railHeight, boundWidth, railHeight * 2},
                                  boundWidth * 0.5,
                                  boundWidth * 0.5,
                                  colors.arc)
        }

        if played >= track.x and played <= track.right()
        {
            let playheadWidth = videoCut ? metrics.separator_HairlineSize : railHeight / 3
            painter.fillRoundRect({played - playheadWidth * 0.5, track.y + track.height * 0.15,
                                   playheadWidth, track.height * (videoCut ? 0.7 : 0.5)},
                                  playheadWidth * 0.5,
                                  playheadWidth * 0.5,
                                  colors.text)
        }

        // A selected form gets its own centered lane: a soft Arc segment with a fine Arc edge,
        // distinct from the filled playback rail above it.
        if not capture.selection.isEmpty()
        {
            let form: *BaseForm = capture.forms[capture.selection[0]]
            let finish = form.timeEnd ? form.timeEnd : frames.endTime
            let left   = Math.max(.trackX(form.timeStart), track.x)
            let right  = Math.min(.trackX(finish), track.right())
            if right > left
            {
                let laneY      = track.y + track.height * 0.8
                let laneHeight = track.height * 0.05
                let spanHeight = track.height * 0.2
                let spanWidth  = Math.min(Math.max(right - left, spanHeight), track.width)
                let spanLeft   = Math.clamp((left + right - spanWidth) * 0.5, track.x, track.right() - spanWidth)
                let lane: Math.Rectangle = {x: track.x, y: laneY - laneHeight * 0.5,
                                            width: track.width, height: laneHeight}
                let span: Math.Rectangle = {x: spanLeft, y: laneY - spanHeight * 0.5,
                                            width: spanWidth, height: spanHeight}
                painter.fillRoundRect(lane, laneHeight * 0.5, laneHeight * 0.5, colors.raised)
                painter.fillRoundRect(span, spanHeight * 0.5, spanHeight * 0.5, colors.selection)
                painter.drawRoundRect(span, spanHeight * 0.5, spanHeight * 0.5, colors.arc, metrics.separator_HairlineSize)
            }
        }
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        let position = .surfaceToLocal(evt.surfacePos)
        switch evt.kind
        {
        case .Pressed where evt.button == .Right:
            .showActions(evt.surfacePos)
            evt.accepted = true

        case .Wheel where .trackRect().contains(position):
            if evt.modifiers & .Shift
            {
                .pan(evt.delta.y > 0 ? -0.2 : 0.2)
            }
            else
            {
                .zoomAt(position.x, evt.delta.y > 0 ? 1.5 : 1.0 / 1.5)
            }

        case .Pressed where evt.button == .Left and .trackRect().contains(position):
            .isDragging = true
            .dragEdge   = .edgeAt(position.x, position.y)
            if let capture = .capture()
            {
                if capture.selection.count == 1
                {
                    let form: *BaseForm = capture.forms[capture.selection[0]]
                    .dragFromStart = form.timeStart
                    .dragFromEnd   = form.timeEnd
                }
            }

            .captureMouse()
            if .dragEdge == .CutStart or .dragEdge == .CutEnd
            {
                let capture = unwrap .capture()
                let frames  = unwrap capture.frames
                .trimDragTime = .dragEdge == .CutStart ? capture.trimStart() : capture.trimEnd()
                .stop(materialize: false)
                .seekFrame(capture, frames.frameAt(.trimDragTime))
            }
            else
            {
                .drag(position.x)
            }

        case .Move where .isDragging:
            .drag(position.x)

        case .Released where .isDragging:
            .isDragging = false
            .releaseMouse()
            .endEdgeDrag()

        default:
            break
        }
    }

    mtd impl onTimerEvent(evt: *TimerEvent)
    {
        if evt.timer == .seekTimer
        {
            let capture = .capture()
            if not capture or not capture.frames or .decoder.hasFailed()
            {
                .stopTimer(ref .seekTimer)
                return
            }

            if .decoder.present(capture, .decoder.firstFrame)
            {
                .stopTimer(ref .seekTimer)
                .revealTime(capture.frames.timeOf(capture.playhead))
                .invalidate()
            }

            return
        }

        if evt.timer != .playTimer
        {
            return
        }

        let capture = .capture()
        if not capture or not capture.frames
        {
            .stop()
            return
        }

        // Playback loops over the kept part, as the exported animation does.
        let frames = capture.frames
        if capture.media == .Video and not Swag.jit()
        {
            if .decoder.hasFailed()
            {
                .stop()
                .main.reportFailure(appStrings().msg_RecordingPlaybackFailed, Capture.clockText(.playFrom, tenths: true))
                return
            }

            if not .playStart
            {
                if not .decoder.isBuffered()
                {
                    return
                }

                catch .startAudio(.playFrom)
                .playStart = .playbackClock()
            }
        }

        let now  = .playbackClock()
        var time = .playFrom + (now - .playStart)
        if .audioVoiceCount and .audioVoices[0] and .audioReader
        {
            let sound   = unwrap .audioReader.audioTrack(0)
            let voice   = unwrap .audioVoices[0]
            let seconds = sound.timelineStartSeconds() + voice.playbackPositionSeconds()

            // An ended or stalled audio cursor cannot stop the video clock. Only a new,
            // audible position corrects drift; the monotonic clock advances between buffers.
            if seconds >= 0 and
               seconds != .audioClockLast and
               voice.playbackSampleFrame() < sound.sampleFrameCount()
            {
                .audioClockLast = seconds
                let audioTime = cast(u64, seconds * 1_000_000)
                if Math.abs(cast(f64, audioTime) - cast(f64, time)) > 80_000
                {
                    .playFrom  = audioTime
                    .playStart = now
                    time       = audioTime
                }
            }
        }

        if time >= capture.trimEnd() or time < capture.trimStart()
        {
            .playFrom = capture.trimStart()
            time      = .playFrom
            if capture.media == .Video and not Swag.jit()
            {
                .stopAudio()
                .decoder.request(capture, frames.frameAt(time))
                .playStart = 0
                return
            }

            catch .startAudio(time)
            .playStart = .playbackClock()
        }

        let frame = frames.frameAt(time)
        if capture.media == .Video and not Swag.jit()
        {
            if .decoder.present(capture, frame)
            {
                .revealTime(frames.timeOf(capture.playhead))
                .invalidate()
            }

            return
        }

        if frame != capture.playhead
        {
            catch capture.showPlaybackFrame(frame)
            {
                .stop()
                .main.reportFailure(appStrings().msg_RecordingPlaybackFailed, Capture.clockText(time, tenths: true))
                return
            }

            .revealTime(frames.timeOf(frame))
            .invalidate()
        }
    }
}

impl TimelineBar
{
    internal mtd const playbackClock()->u64 => .pinnedClock ? .pinnedClock : Time.monotonicMicroseconds()

    func create(main: *MainWnd, parent: *Wnd)->*TimelineBar
    {
        with let panel = FloatingPanel.create(parent)
        {
            .padding = {}
        }

        with let result = Wnd.create!{TimelineBar}(panel)
        {
            .main            = main
            .panel           = panel
            .backgroundStyle = .Transparent
            .dockStyle       = .Center
            .toolTip         = appStrings().tip_TimelineContext
        }

        with result.playButton = IconButton.create(result, result.theme().icon(.Play), {TimelinePadding, (TimelineHeight - TimelineButton) * 0.5, TimelineButton, TimelineButton}, flags: .Flat)
        {
            .toolTip    = appStrings().tip_PlayAnimation
            .sigPressed += func|bar = result|(_) { bar.main.sendCommandEvent(ActionTimeline.Play) }
        }

        with result.cutButton = IconButton.create(result, result.theme().icon(.Cut), flags: .Flat)
        {
            .toolTip     = appStrings().tip_MarkVideoCut
            .focusPolicy = .None
            .hide()
            .sigPressed += func|bar = result|(button)
            {
                bar.showActions(button.localToSurface(Math.Point{0, button.position.height}), cutOnly: true)
            }
        }

        result.createTrimControls()

        if not Swag.jit()
        {
            result.decoder.start(result.taskNotifier(ref result.decoder.task))
        }

        return result
    }

    private mtd createTrimControls()
    {
        with .trimMarks = StackLayoutCtrl.create(me, .Left)
        {
            .backgroundStyle = .Transparent
            .spacing         = me.themeMetrics().wnd_CaptionActionGap
            .hide()
        }

        with .trimOutput = StackLayoutCtrl.create(me, .Left)
        {
            .backgroundStyle = .Transparent
            .spacing         = me.themeMetrics().wnd_CaptionActionGap
            .hide()
        }

        .trimStartButton    = IconButton.createQuiet(.trimMarks, ActionTimeline.TrimStart, menu: false)
        .trimEndButton      = IconButton.createQuiet(.trimMarks, ActionTimeline.TrimEnd, menu: false)
        .exportButton       = IconButton.createQuiet(.trimOutput, ActionFile.SaveAsImage, menu: false)
        .replaceButton      = IconButton.createQuiet(.trimOutput, ActionFile.UpdateLinkedImage, menu: false)
        .cancelExportButton = IconButton.createQuiet(.trimOutput, ActionFile.CancelCutExport, menu: false)
        for button in [.trimStartButton, .trimEndButton, .exportButton, .replaceButton, .cancelExportButton]
        {
            button.owner       = .main
            button.focusPolicy = .None
            let glyph = .themeMetrics().toolDock_Glyph
            button.setIconSize(glyph, glyph)
            button.position.height = .themeMetrics().miniBar_ButtonSize
        }

        with .keptReading = Label.create(me, "", flags: .Ellipsis | .SecondaryText)
        {
            .setTextAlignment(.Center, .Center)
            .hide()
        }
    }

    private mtd cutControlsHeight()->f32 => .themeMetrics().miniBar_ButtonSize + 2 * .themeMetrics().miniBar_Padding

    private mtd const hasCutRow(capture: *const Capture)->bool => .main.mediaExportJob != null or (capture.media == .Video and capture.isTrimmed())

    mtd heightFor(capture: *const Capture)->f32 => TimelineHeight + (.hasCutRow(capture) ? .cutControlsHeight() : 0)

    mtd layoutTrimControls()
    {
        if .keptReading == null
        {
            return
        }

        let current = .capture()
        let video   = current and current.media == .Video and current.frames
        let cutRow  = current and current.frames and .hasCutRow(current)
        let cut     = video and current!.isTrimmed()
        let busy    = .main.mediaExportJob != null
        let row     = cutRow ? .cutControlsHeight() : 0
        let buttonY = row + (TimelineHeight - TimelineButton) * 0.5
        .toolTip = video ? appStrings().tip_VideoCutTimeline : appStrings().tip_TimelineContext
        .playButton.setPosition({TimelinePadding, buttonY, TimelineButton, TimelineButton}, computeLayout: false)
        .cutButton.show(video and not cutRow)
        .cutButton.setPosition({.clientRect().right() - TimelinePadding - TimelineButton, buttonY, TimelineButton, TimelineButton}, computeLayout: false)
        .trimMarks.show(cutRow and cut)
        .trimOutput.show(cutRow and (cut or busy))
        if not cutRow
        {
            .keptReading.hide()
            return
        }

        let capture = unwrap current
        .exportButton.show(cut and not busy)
        .replaceButton.show(cut and not busy and capture.canUpdateLinkedMedia())
        .cancelExportButton.show(busy)
        .keptReading.show(cut or busy)
        for button in [.trimStartButton, .trimEndButton, .exportButton, .replaceButton, .cancelExportButton]
        {
            if button.isLocallyVisible()
            {
                button.updateCommandState()
            }
        }

        let room   = .clientRect()
        let inset  = .themeMetrics().miniBar_Padding
        let height = .themeMetrics().miniBar_ButtonSize
        let left   = .trimMarks.itf.measureContent({}).x
        .replaceButton.updateFlags(remove: .IconOnly)
        var right = .trimOutput.itf.measureContent({}).x
        if left + right + 3 * TimelinePadding > room.width
        {
            .replaceButton.updateFlags(add: .IconOnly)
            right = .trimOutput.itf.measureContent({}).x
        }

        .replaceButton.toolTip = appStrings().act_ReplaceLinkedVideo
        .trimMarks.setPosition({TimelinePadding + inset, inset, left, height}, computeLayout: false)
        .trimOutput.setPosition({room.right() - TimelinePadding - inset - right, inset, right, height}, computeLayout: false)
        let statusWidth = Math.max(room.width - left - right - 3 * TimelinePadding, 0)
        .keptReading.setPosition({left + 1.5 * TimelinePadding, 0, statusWidth, row}, computeLayout: false)
        if .keptReading.isLocallyVisible()
        {
            let duration = Capture.clockText(capture.keptDuration(), tenths: true)
            var status: String
            if busy
            {
                if let job = .main.mediaExportJob
                {
                    let current = Atomic.get(ref job.progress.current)
                    let total   = Atomic.get(ref job.progress.total)
                    let mode    = Atomic.get(ref job.progress.mode)
                    if not total
                    {
                        status = appStrings().ui_ExportingCut
                    }
                    else if job.capture.media == .Animation
                    {
                        status = Format.toString(appStrings().ui_ExportingAnimation, current, total)
                    }
                    else if mode == cast(u32, CaptureVideoExportMode.Copying)
                    {
                        status = Format.toString(appStrings().ui_CopyingVideo, current, total)
                    }
                    else if mode == cast(u32, CaptureVideoExportMode.Preserving)
                    {
                        status = Format.toString(appStrings().ui_PreservingVideo, current, total)
                    }
                    else
                    {
                        status = Format.toString(appStrings().ui_ExportingVideo, current, total)
                    }
                }
            }
            else
            {
                status = Format.toString(appStrings().ui_KeptDuration, duration)
            }

            .keptReading.setText(status)
            .keptReading.toolTip = status
            if not busy and .keptReading.itf.measureContent({}).x > statusWidth
            {
                .keptReading.setText(duration)
            }
        }

        .trimMarks.applyLayout()
        .trimOutput.applyLayout()
    }

    private mtd paintVideoCut(painter: *Painter, track: Math.Rectangle, start, finish: f32)
    {
        let left    = Math.clamp(start, track.x, track.right())
        let right   = Math.clamp(finish, track.x, track.right())
        let top     = track.y + track.height * 0.12
        let height  = track.height * 0.76
        let colors  = .themeColors()
        let metrics = .themeMetrics()
        let corner  = metrics.corner_Control
        if right > left
        {
            let kept = Math.Rectangle{left, top, right - left, height}
            painter.fillRoundRect(kept, corner, corner, colors.selection.withAlpha(96))
            painter.drawRoundRect(kept, corner, corner, colors.arc, metrics.separator_HairlineSize)
        }

        for removed in [Math.Rectangle{track.x, top, left - track.x, height}, Math.Rectangle{right, top, track.right() - right, height}] where not removed.isEmpty()
        {
            painter.fillRoundRect(removed, corner, corner, colors.raised)
            painter.pushClippingRect(removed)
            let step = metrics.floating_Inset * 0.5
            var x    = removed.x - height
            while x < removed.right()
            {
                painter.drawLine(x, removed.bottom(), x + height, removed.y, colors.softText.withAlpha(100), metrics.separator_HairlineSize)
                x += step
            }

            painter.popClippingRect()
        }

        let grip = metrics.separator_HairlineSize * 3
        for edge in [start, finish] where edge >= track.x and edge <= track.right()
        {
            let x = Math.clamp(edge - grip * 0.5, track.x, Math.max(track.right() - grip, track.x))
            painter.fillRoundRect({x, top, grip, height}, grip * 0.5, grip * 0.5, colors.arc)
        }
    }

    // Opens the timeline commands at the pointer that requested its context menu.
    mtd showActions(surfacePos: Math.Point, cutOnly = false)
        where ends any SurfaceWnd
    {
        let main      = .main
        with let menu = MenuCtrl.createPopup(main, owner: main)
        {
            if not cutOnly
            {
                .addItem(ActionTimeline.Play)
                .addItem(ActionTimeline.PrevFrame)
                .addItem(ActionTimeline.NextFrame)
                .addSeparator()
            }

            .addItem(ActionTimeline.TrimStart)
            .addItem(ActionTimeline.TrimEnd)
            .addItem(ActionTimeline.KeepAll)
            if not cutOnly
            {
                .addSeparator()
                .addItem(ActionTimeline.ShowFrom)
                .addItem(ActionTimeline.ShowUntil)
                .addItem(ActionTimeline.ShowAlways)
            }
        }

        menu.updateState()
        discard menu.doModal(surfacePos, PopupPosition.TopLeft, autoDestroy: true)
    }

    // Returns the capture the bar shows the time of.
    mtd capture()->maybe *Capture
        where ends any TimedReader
    {
        let current = .main.getCapture()
        if current != .viewCapture
        {
            if .isDragging
            {
                .isDragging = false
                .dragEdge   = .None
                .releaseMouse()
            }

            if .viewCapture
            {
                .stop(materialize: false)
                .disposeAudio()
            }

            .clearThumbnails()
            .viewCapture = current
            .viewStart   = 0
            .zoom        = 1
        }

        return current
    }

    // Closes every reader of a capture before the library moves its media to the trash.
    mtd releaseCaptureMedia(file: string)
        where ends any TimedReader
    {
        let media     = Capture.mediaPathOf(file, .Video)
        let displayed = .viewCapture and .viewCapture.isStoredIn(file)
        if not displayed and not .decoder.isDecoding(media) and not Path.equals(.audioPath, media)
        {
            return
        }

        .stop(materialize: false)
        .disposeAudio()
        .clearThumbnails()
        .decoder.releaseReader()
        if displayed
        {
            .viewCapture = null
        }
    }

    mtd forgetPrivateCapture()
        where ends any TimedReader
    {
        .stop(materialize: false)
        .disposeAudio()
        .silentPath.clear()
        .clearThumbnails()
        .decoder.forgetPrivateFrames()
        .viewCapture = null
    }

    // Disposes the six visible thumbnails and their independent decoder.
    private mtd clearThumbnails()
    {
        for ref texture in .thumbTextures
        {
            if (deref texture).isValid()
            {
                .app().renderer.removeTexture(texture)
            }
        }

        if .thumbReader
        {
            Memory.delete(.thumbReader)
        }

        .thumbReader = null
        .thumbsReady = false
    }

    // Decodes only six points in the current visible time range. The separate reader does not
    // disturb the canvas playhead, and cached textures survive paints until the range changes.
    private mtd prepareThumbnails(capture: *Capture)
    {
        if capture.isPrivate()
        {
            return
        }

        let span = .visibleDuration()
        if .thumbsReady and .thumbStart == .viewStart and .thumbSpan == span
        {
            return
        }

        if not .thumbReader
        {
            let reader = catch TimedReader.open(Capture.mediaPathOf(capture.file, capture.media), capture.media)
            {
                return
            }
            .thumbReader       = Memory.new!{TimedReader}()
            deref .thumbReader = #move reader
        }

        for ref texture in .thumbTextures
        {
            if (deref texture).isValid()
            {
                .app().renderer.removeTexture(texture)
            }
        }

        let frames = .thumbReader
        for slot in 0_u64 until TimelineThumbnails
        {
            let at      = .viewStart + span * (2 * slot + 1) / (2 * TimelineThumbnails)
            let frame   = frames.frameAt(Math.min(at, capture.timeline.duration - 1))
            let picture = catch frames.read(frame) { continue }
            let image   = (deref picture).resized(48, 12, .Bilinear)
            .thumbTextures[slot] = .app().renderer.addImage(image)
        }

        .thumbStart  = .viewStart
        .thumbSpan   = span
        .thumbsReady = true
    }

    // Returns whether the animation is playing.
    mtd const isPlaying()->bool => .playTimer != null

    // Plays the animation from the playhead, or stops it.
    mtd togglePlay()
    {
        if .isPlaying()
        {
            .stop(materialize: false)
            .layoutTrimControls()
            return
        }

        let capture = .capture()
        if not capture or not capture.frames
        {
            return
        }

        let requested = .navigationFrame(capture)
        let time      = capture.frames.timeOf(requested)
        let frame     = time < capture.trimStart() or time >= capture.trimEnd() ? capture.frames.frameAt(capture.trimStart()) : requested
        .playFrom = capture.frames.timeOf(frame)
        if capture.media == .Video and not Swag.jit()
        {
            .stopTimer(ref .seekTimer)
            .decoder.request(capture, frame)
            .playStart = 0
        }
        else
        {
            catch .startAudio(.playFrom)
            .playStart = .playbackClock()
        }

        .playTimer = .addTimer(Time.Duration.fromSeconds(1.0 / 60))
        .playButton.setIcon(.theme().icon(.Pause))
        .playButton.toolTip = appStrings().tip_PauseAnimation
    }

    // Stops playback, leaving the playhead where it is.
    mtd stop(materialize = true)
    {
        .stopTimer(ref .playTimer)
        .stopTimer(ref .seekTimer)
        .stopAudio()
        .decoder.stop()
        let capture = .main.getCapture()
        if materialize and capture and capture == .viewCapture and capture.playbackPlanar
        {
            catch capture.showFrame(capture.playhead)
        }

        .playButton.setIcon(.theme().icon(.Play))
        .playButton.toolTip = appStrings().tip_PlayAnimation
    }

    // Opens the source MP4 lazily and plays its audio tracks alongside the decoded frames.
    // The reader owns the SoundFiles borrowed by the voices, so both stay alive for this bar's life.
    private mtd startAudio(time: u64) fail
    {
        .audioClockLast = -1
        let capture = .capture()
        if not capture or capture.media != .Video
        {
            return
        }

        let path = capture.mediaFile()
        if .audioReader and not Path.equals(.audioPath, path)
        {
            .disposeAudio()
        }

        // A video without sound is opened once: each later play or loop knows it has nothing to play.
        if not .audioReader
        {
            if Path.equals(.silentPath, path)
            {
                return
            }

            var reader = try Video.Mp4.openReader(path)
            if not reader.audioTrackCount()
            {
                .silentPath = path
                return
            }

            let stored = Memory.new!{Video.Reader}()
            deref stored = #move reader
            .audioReader = stored
            .audioPath   = path
        }

        let reader = .audioReader

        if not Audio.isEngineCreated()
        {
            try Audio.createEngine()
            .ownsAudioEngine = true
        }

        if not .audioVoiceCount
        {
            .audioVoiceCount = cast(u32, Math.min(reader.audioTrackCount(), .audioVoices.count))
            for index in .audioVoiceCount
            {
                let sound = unwrap reader.audioTrack(index)
                .audioVoices[index] = try Voice.create(sound)
            }
        }

        for index in .audioVoiceCount
        {
            let sound   = unwrap reader.audioTrack(index)
            let seconds = cast(f64, time) / 1_000_000 - sound.timelineStartSeconds()
            let sample  = seconds > 0 ? cast(u64, seconds * cast(f64, sound.sampleRateHz())) : 0
            let voice   = .audioVoices[index]
            if voice
            {
                try voice.seekSampleFrame(sample)
                try voice.play()
            }
        }
    }

    // Pauses audio while retaining the reader and voice for the next play command.
    private mtd stopAudio()
    {
        for index in .audioVoiceCount
        {
            let voice = .audioVoices[index]
            if voice
            {
                catch voice.pause()
            }
        }
    }

    // Stops audio and closes the reader only when the timeline bar itself is destroyed.
    private mtd disposeAudio()
    {
        for index in .audioVoiceCount
        {
            let voice = .audioVoices[index]
            if voice
            {
                catch voice.stop()
                voice.destroy()
                .audioVoices[index] = null
            }
        }

        .audioVoiceCount = 0

        // Destroying an engine drains voices that borrow the reader's sound before the reader closes.
        if .ownsAudioEngine
        {
            Audio.destroyEngine()
        }

        if .audioReader
        {
            .audioReader.close()
            Memory.delete(.audioReader)
            .audioReader = null
        }

        .audioPath.clear()
        .silentPath.clear()
        .ownsAudioEngine = false
    }

    // Returns the duration visible on the track, in microseconds.
    mtd visibleDuration()->u64
        where ends any TimedReader
    {
        let capture = unwrap .capture()
        return Math.max(cast(u64, cast(f64, capture.timeline.duration) / .zoom), 1_u64)
    }

    // Returns where `time`, in microseconds, lies on the track, in local coordinates.
    mtd trackX(time: u64)->f32
        where ends any TimedReader
    {
        let track  = .trackRect()
        let offset = cast(f64, time) - cast(f64, .viewStart)
        return track.x + track.width * cast(f32, offset / cast(f64, .visibleDuration()))
    }

    // Returns the time at `x`, in local coordinates on the track, in microseconds.
    mtd timeAt(x: f32)->u64
        where ends any TimedReader
    {
        let track = .trackRect()
        let ratio = Math.clamp((x - track.x) / Math.max(track.width, 1), 0, 1)
        return .viewStart + cast(u64, cast(f64, ratio) * cast(f64, .visibleDuration()))
    }

    // Zooms around the time under `x`, keeping that time under the pointer.
    mtd zoomAt(x, factor: f32)
        where ends any TimedReader
    {
        let capture = .capture()
        if not capture or not capture.frames
        {
            return
        }

        let anchor = .timeAt(x)
        let track  = .trackRect()
        let ratio  = Math.clamp((x - track.x) / Math.max(track.width, 1), 0, 1)
        .zoom = Math.clamp(.zoom * factor, 1, 1024)
        let span  = .visibleDuration()
        let shift = cast(u64, cast(f64, ratio) * cast(f64, span))
        .viewStart = anchor > shift ? anchor - shift : 0
        .viewStart = Math.min(.viewStart, capture.timeline.duration - span)
        .invalidate()
    }

    // Moves the visible range by a fraction of its duration.
    mtd pan(fraction: f32)
        where ends any TimedReader
    {
        let capture = .capture()
        if not capture or not capture.frames
        {
            return
        }

        let span   = .visibleDuration()
        let change = cast(s64, cast(f64, span) * fraction)
        .viewStart = cast(u64,
                          Math.clamp(cast(s64, .viewStart) + change,
                                     0,
                                     cast(s64, capture.timeline.duration - span)))
        .invalidate()
    }

    // Follows playback only after the playhead leaves the visible range.
    mtd revealTime(time: u64)
        where ends any TimedReader
    {
        let capture = .capture()
        if not capture or .zoom <= 1
        {
            return
        }

        let span = .visibleDuration()
        if time < .viewStart or time > .viewStart + span
        {
            .viewStart = Math.min(time > span / 2 ? time - span / 2 : 0,
                                  capture.timeline.duration - span)
        }
    }

    // Returns a selected form edge a press takes, or none for the playhead.
    mtd edgeAt(x, y: f32)->TimelineEdge
        where ends any TimedReader
    {
        let capture = unwrap .capture()
        let track   = .trackRect()
        if capture.selection.count == 1 and y >= track.y + track.height * 0.7
        {
            let form: *BaseForm = capture.forms[capture.selection[0]]
            let finish = form.timeEnd ? form.timeEnd : capture.timeline.duration
            let left   = .trackX(form.timeStart)
            let right  = .trackX(finish)
            if left >= track.x and left <= track.right() and Math.abs(x - left) <= TimelineEdgeReach
            {
                return .FormStart
            }

            if right >= track.x and right <= track.right() and Math.abs(x - right) <= TimelineEdgeReach
            {
                return .FormEnd
            }
        }

        if capture.media == .Video and capture.isTrimmed()
        {
            let left      = .trackX(capture.trimStart())
            let right     = .trackX(capture.trimEnd())
            let nearLeft  = left >= track.x and left <= track.right() and Math.abs(x - left) <= TimelineEdgeReach
            let nearRight = right >= track.x and right <= track.right() and Math.abs(x - right) <= TimelineEdgeReach
            if nearLeft or nearRight
            {
                return nearLeft and (not nearRight or Math.abs(x - left) <= Math.abs(x - right)) ? .CutStart : .CutEnd
            }
        }

        return .None
    }

    // Follows a drag on the track at `x`: an end of the kept part, or the playhead.
    mtd drag(x: f32)
        where ends any TimedReader
    {
        let capture = .capture()
        if not capture or not capture.frames
        {
            return
        }

        // A form edge follows the pointer without leaving an undo step at each move; the release
        // makes the whole drag one step. A video edge previews a frame without changing the saved span.
        switch .dragEdge
        {
        case .None:
            .seek(x)
            return

        case .CutStart, .CutEnd:
            let frames = capture.frames
            let time   = .timeAt(x)
            var frame  = frames.frameAt(time)
            if .dragEdge == .CutStart
            {
                frame         = Math.min(frame, frames.frameAt(capture.trimEnd() - 1))
                .trimDragTime = frames.timeOf(frame)
            }
            else
            {
                let count    = frames.frameCount()
                let earliest = frames.frameAt(capture.trimStart()) + 1
                frame         = Math.max(frame, Math.min(earliest, count - 1))
                .trimDragTime = time >= frames.endTime or earliest == count ? frames.endTime : frames.timeOf(frame)
            }

            if .isPlaying()
            {
                .stop(materialize: false)
            }

            if frame != .navigationFrame(capture)
            {
                .seekFrame(capture, frame)
            }

        case .FormStart:
            let form: *BaseForm = capture.forms[capture.selection[0]]
            let finish = form.timeEnd ? form.timeEnd : capture.timeline.duration
            form.timeStart = Math.min(.timeAt(x), Math.min(finish, capture.timeline.duration) - 1)

        case .FormEnd:
            let form: *BaseForm = capture.forms[capture.selection[0]]
            let start  = Math.min(form.timeStart, capture.timeline.duration - 1)
            let finish = Math.min(Math.max(.timeAt(x), start + 1), capture.timeline.duration)
            form.timeStart = start
            form.timeEnd   = finish >= capture.timeline.duration ? 0 : finish
        }

        .invalidate()
    }

    // Ends the drag of a selected form edge as one undoable edit.
    mtd endEdgeDrag()
        where ends any TimedReader
    {
        let edge = .dragEdge
        .dragEdge = .None
        let capture = .capture()
        if edge == .None or not capture
        {
            return
        }

        if edge == .CutStart or edge == .CutEnd
        {
            let start  = edge == .CutStart ? .trimDragTime : capture.trimStart()
            let finish = edge == .CutEnd ? .trimDragTime : capture.trimEnd()
            capture.setTrim(start, finish)
            .invalidate()
            return
        }

        if capture.selection.count != 1
        {
            return
        }

        // The drag moved the form live; put its span back so the edit is recorded from it.
        let form: *BaseForm = capture.forms[capture.selection[0]]
        let chosen = edge == .FormStart ? form.timeStart : form.timeEnd
        let old    = edge == .FormStart ? .dragFromStart : .dragFromEnd
        if chosen == old
        {
            return
        }

        form.timeStart = .dragFromStart
        form.timeEnd   = .dragFromEnd
        capture.setSelectionSpanAt(edge == .FormStart, chosen ? chosen : capture.timeline.duration)
        .invalidate()
    }

    // Moves the playhead to the frame shown at `x`, in local coordinates on the track.
    mtd seek(x: f32)
        where ends any TimedReader
    {
        let capture = .capture()
        if not capture or not capture.frames
        {
            return
        }

        .seekFrame(capture, capture.frames.frameAt(.timeAt(x)))
    }

    // Repeated keys accumulate from the last requested frame while the decoder catches up.
    mtd const navigationFrame(capture: *const Capture)->u64 =>
        capture == .viewCapture and (.seekTimer or (.playTimer and not .playStart)) ? .decoder.firstFrame : capture.playhead

    mtd seekVideoBy(offset: s64)
        where ends any TimedReader
    {
        let capture = .capture()
        if not capture or capture.media != .Video or not capture.frames
        {
            return
        }

        let frames = capture.frames
        let time   = cast(s64, frames.timeOf(.navigationFrame(capture)))
        let target = Math.clamp(time + offset, 0, cast(s64, frames.endTime))
        .seekFrame(capture, frames.frameAt(cast(u64, target)))
    }

    mtd stepVideoFrame(step: s64)
        where ends any TimedReader
    {
        let capture = .capture()
        if not capture or capture.media != .Video or not capture.frames
        {
            return
        }

        let frame  = cast(s64, .navigationFrame(capture))
        let last   = cast(s64, capture.frames.frameCount()) - 1
        let target = cast(u64, Math.clamp(frame + step, 0, last))
        .stop(materialize: false)
        .seekFrame(capture, target)
    }

    private mtd seekFrame(capture: *Capture, frame: u64)
    {
        let frames = unwrap capture.frames
        if capture.media == .Video and not Swag.jit()
        {
            .decoder.request(capture, frame)
            if .isPlaying()
            {
                .stopAudio()
                .playFrom  = frames.timeOf(frame)
                .playStart = 0
            }
            else if not .seekTimer
            {
                .seekTimer = .addTimer(10_ms)
            }

            .trimStartButton.updateCommandState()
            .trimEndButton.updateCommandState()
            .invalidate()
            return
        }

        catch capture.showFrame(frame)
        if .isPlaying()
        {
            .playFrom = frames.timeOf(frame)
            catch .startAudio(.playFrom)
            .playStart = .playbackClock()
        }

        .invalidate()
    }

    // Returns where the track lies, in local coordinates.
    mtd trackRect()->Math.Rectangle
    {
        let client    = .clientRect()
        var textWidth = TimelineTextWidth
        let capture   = .capture()
        if capture and capture.frames
        {
            // The longest reading changes only with the duration and the font. The track is
            // asked for several times per painted frame, so it is not rebuilt and measured each time.
            let duration = capture.timeline.duration
            let font     = .theme().createDefaultFontFs(.themeMetrics().defaultFontSize - 1)
            if font != .readingFont or duration != .readingDuration
            {
                var longest = Capture.clockText(duration, tenths: true)
                longest          += " / "
                longest          += Capture.clockText(duration)
                .readingWidth    = Painter.measureString(longest, font).width + TimelinePadding
                .readingFont     = font
                .readingDuration = duration
            }

            textWidth = Math.max(textWidth, .readingWidth)
        }

        let left  = TimelinePadding + TimelineButton + TimelinePadding + textWidth
        let row   = capture and .hasCutRow(capture) ? .cutControlsHeight() : 0
        let right = capture and capture.media == .Video and not row ? TimelinePadding + TimelineButton : 0
        return {left, client.y + row, Math.max(client.width - left - TimelinePadding - 6 - right, 0), Math.max(client.height - row, 0)}
    }
}
