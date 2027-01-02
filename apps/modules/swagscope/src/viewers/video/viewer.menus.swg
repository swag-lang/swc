#global internal
#global namespace Viewers.Film

using Core, Pixel, Gui, Video, Audio, Core.Errors

// How far subtitles may be shifted either way, in seconds.
const MaxSubtitleDelay = 60.0

struct FrameAction {}

impl FrameAction
{
    const Copy    = "scope.video.copyFrame"
    const Save    = "scope.video.saveFrame"
    const Time    = "scope.video.copyTime"
    const Inspect = "scope.video.inspectFrame"
}

impl Panel
{
    // Builds the pointer menu from the same save-frame applicability as the named action.
    mtd createFrameMenu(time: string)->*MenuCtrl
        where ends any SurfaceWnd.children
        where ends any Wnd
    {
        let timeText  = Format.toString(appStrings().cmd_CopyTime, time)
        let theme     = .theme()
        let copyIcon  = theme.icon(.Copy, theme.metrics.menuPopup_IconSize)
        with let menu = MenuCtrl.createPopup(me, owner: me)
        {
            .addItem(texts().cmd_CopyFrame, FrameAction.Copy, copyIcon, shortcut: me.keyShortcutName("scope.video.copyFrame", Input.formatKeyShortcut(.Control, .C)), disabled: not me.canCopyFrame())
            .addItem(texts().cmd_SaveFrame, FrameAction.Save, theme.icon(.SaveAs, theme.metrics.menuPopup_IconSize), disabled: not me.canSaveFrame())
            .addSeparator()
            .addItem(texts().cmd_InspectFrame, FrameAction.Inspect, theme.icon(.Information, theme.metrics.menuPopup_IconSize), disabled: not me.hasFrame)
            .addItem(timeText, FrameAction.Time, copyIcon)
        }

        return menu
    }

    mtd showFrameMenu(surfacePos: Math.Point)
        where ends any SurfaceWnd.children
        where ends any Wnd
    {
        let time = Viewer.timeText(.currentSeconds())
        let menu = .createFrameMenu(time)
        discard menu.doModal(surfacePos, autoDestroy: true)
    }

    // Describes the last picture published to the display, independently of the transport clock.
    mtd displayedFrameDetails()->String
    {
        let strings = texts()
        var result  = Format.toString(strings.ui_FrameRank, .frameIndex + 1)
        let frame   = .video.frameDiagnostics(.frameIndex)
        if not frame.isValid()
        {
            result += Format.toString("\n\n%", strings.ui_FrameTimingUnavailable)
            return result
        }

        let playbackSeconds = cast(f64, frame.playback.ticks) / frame.playback.timescale
        let mediaSeconds    = cast(f64, frame.media.ticks) / frame.media.timescale
        result += Format.toString("\n\n%", Format.toString(strings.ui_FramePlaybackPts, playbackSeconds, frame.playback.ticks, frame.playback.timescale))
        result += Format.toString("\n%", Format.toString(strings.ui_FrameMediaPts, mediaSeconds, frame.media.ticks, frame.media.timescale))
        if frame.syncSample != .Unavailable
        {
            let value = frame.syncSample == .Sync ? Gui.strings().dlg_Yes : Gui.strings().dlg_No
            result += Format.toString("\n%", Format.toString(strings.ui_FrameSyncSample, value))
        }

        return result
    }

    mtd inspectDisplayedFrame()
    {
        if .hasFrame and .surface
        {
            MessageDlg.ok(.surface, .displayedFrameDetails(), {title: texts().cmd_InspectFrame})
        }
    }

    // The old selection remains active until the worker has decoded a complete replacement.
    mtd loadSubtitle(fileName: string)
    {
        if .subtitleLoad.started
        {
            .pendingSubtitle = fileName
            return
        }

        .subtitleLoad.start(fileName, ref LoadedSubtitle.load, me)
    }

    mtd finishSubtitleLoad()
    {
        if not .subtitleLoad.isDone()
        {
            return
        }

        var loaded: LoadedSubtitle
        let failure = .subtitleLoad.finish(ref loaded)
        if not failure.isEmpty()
        {
            if not .subtitleToast
            {
                .subtitleToast = Toast.create(me)
            }

            .subtitleToast.show(texts().ui_SubtitleLoadFailed, failure, .Failure)
            return
        }

        if .manualSubtitleIndex < .subtitleOverlay.sidecars.count
        {
            Subtitle.Track.destroy(.subtitleOverlay.sidecars[.manualSubtitleIndex])
            .subtitleOverlay.sidecars[.manualSubtitleIndex] = unwrap loaded.track
        }
        else
        {
            .manualSubtitleIndex = cast(u32, .subtitleOverlay.sidecars.count)
            .subtitleOverlay.sidecars.add(unwrap loaded.track)
        }

        loaded.track   = null
        .subtitleReady = true
        .selectSubtitle(.Sidecar, .manualSubtitleIndex)

        // A replacement leaves as many attached files as before, so the sheet's snapshot is
        // rebuilt rather than compared.
        .informationReady = false
        .refreshInformation()
        .notePlaybackGesture()
    }

    mtd promptSubtitle()
    {
        if not .surface or not .hasFrame
        {
            return
        }

        .pointerMoved()
        with var options: FileDlgOptions
        {
            .title = texts().cmd_LoadSubtitles
            .filters.add({texts().ui_OptionSubtitles, ".srt;.vtt;.ass;.ssa;.lrc;.sub"})
        }

        let dialog = FileDlg.create(.surface, options)
        if dialog.doModal() == Dialog.BtnOk
        {
            .loadSubtitle(dialog.selectedPath())
        }
    }

    // Capture the relative origin before opening the modal: playback may continue behind it.
    mtd createTimeDialog()->*EditDlg
        where ends any Surface
    {
        let strings = texts()
        return Viewer.createTimeDialog(me, .currentSeconds(), .video.durationInSeconds(), strings.cmd_GoToTime, strings.ui_TimeHelp, strings.ui_TimeError, strings.ui_Go, func(view, target)
        {
            view.jumpTo(target)
            view.notePlaybackGesture()
        })
    }

    mtd promptGoToTime()
        where ends any Surface
    {
        if not .surface or not .hasFrame
        {
            return
        }

        .pointerMoved()
        discard .createTimeDialog().doModal()
    }

    mtd canEditLoopRange()->bool
    {
        let duration = .video.durationInSeconds()
        return .hasFrame and duration > 0 and Math.isFinite(duration)
    }

    // Keeps relative addresses anchored to the playhead at the moment the form opens.
    mtd createLoopRangeDialog()->struct {dialog: *FormDlg, start: *EditBox, end: *EditBox, span: *Label}
    {
        let strings = texts()
        let origin  = .currentSeconds()
        let length  = .video.durationInSeconds()
        let first   = .loopStart >= 0 and .loopStart < length ? .loopStart : (origin < length ? origin : 0)
        let last    = .loopEnd > first ? .loopEnd : length
        let dialog  = FormDlg.create(unwrap .surface, {title: strings.cmd_EditLoopRange, confirmButtonText: strings.ui_SetLoopRange})
        let start   = dialog.form.addTextField(strings.ui_LoopRangeStart, Format.toString("%", first), help: strings.ui_LoopRangeStartHelp)
        let end     = dialog.form.addTextField(strings.ui_LoopRangeEnd, Format.toString("%", last), help: strings.ui_LoopRangeEndHelp)
        let span    = Label.create(dialog.form, "", flags: .SecondaryText)
        span.setTextAlignment(.Left, .Center)
        discard dialog.form.addField(strings.ui_LoopRangeDuration, span)

        start.setValidator(func|origin, length|(field)->EditBoxCheckResult
        {
            return Viewer.parseTimeAddress(field.text(), origin, length) >= 0 ? .Valid : .InvalidVisible
        })
        end.setValidator(func|start, origin, length|(field)->EditBoxCheckResult
        {
            let first = Viewer.parseTimeAddress(start.text(), origin, length)
            let last  = Viewer.parseTimeAddress(field.text(), origin, length)
            return first >= 0 and last > first ? .Valid : .InvalidVisible
        })
        let refreshSpan = func|start, end, span, origin, length|(field: *Wnd)
        {
            if field == start
            {
                discard end.revalidate()
            }

            let first = Viewer.parseTimeAddress(start.text(), origin, length)
            let last  = Viewer.parseTimeAddress(end.text(), origin, length)
            span.setText(first >= 0 and last > first ? Format.toString(texts().ui_LoopRangeSeconds, last - first).toString() : "—")
        }

        start.sigTextChanged += refreshSpan
        end.sigTextChanged   += refreshSpan
        refreshSpan(start)
        dialog.form.computeLayout()

        dialog.validateResult = func|view = me, start, end, origin, length|(_, result)->bool
        {
            if result != Dialog.BtnOk
            {
                return true
            }

            if start.revalidate() != .Valid
            {
                start.setFocus()
                return false
            }

            if end.revalidate() != .Valid
            {
                end.setFocus()
                return false
            }

            let first = Viewer.parseTimeAddress(start.text(), origin, length)
            let last  = Viewer.parseTimeAddress(end.text(), origin, length)
            return view.setLoopRange(first, last)
        }

        start.selectAll()
        start.setFocus()
        return {dialog, start, end, span}
    }

    mtd promptLoopRange()
    {
        if .surface and .canEditLoopRange()
        {
            discard .createLoopRangeDialog().dialog.doModal()
        }
    }

    // A one-based address is available only when the reader can bound the presentation index.
    mtd canGoToFrame()->bool => .hasFrame and .frameIndex < .video.frameCount()

    mtd createFrameDialog()->*EditDlg
        where ends any Surface
    {
        let strings = texts()
        let count   = .video.frameCount()
        let initial = Format.toString("%", .frameIndex + 1)
        let help    = Format.toString(strings.ui_FrameRange, count)
        with var options: EditDlgOptions
        {
            .title   = strings.cmd_GoToFrame
            .message = help
            .text    = initial
            .confirmButtonText = strings.ui_Go
        }

        let dialog = EditDlg.createSingleLine(unwrap .surface, options)
        dialog.edit!.setValidator(func|count|(field)->EditBoxCheckResult
        {
            return Viewer.numberedPage(field.text(), count) < count ? .Valid : .InvalidVisible
        })

        dialog.validateResult = func|view = me, dialog, count|(_, result)->bool
        {
            if result != Dialog.BtnOk
            {
                return true
            }

            let index = Viewer.numberedPage(dialog.text(), count)
            if index >= count
            {
                discard dialog.edit!.revalidate()
                return false
            }

            view.goToFrame(index)
            return true
        }

        return dialog
    }

    mtd goToFrame(index: u64)
        where ends .seekHistory.backVisits
    {
        .seekHistory.visit(.currentSeconds())
        .seekFrame(index)
        if .sceneSeek
        {
            .sceneSeek(.frameSeconds(index))
        }

        .notePlaybackGesture()
    }

    mtd promptGoToFrame()
        where ends any Surface
    {
        if not .surface or not .canGoToFrame()
        {
            return
        }

        .pointerMoved()
        discard .createFrameDialog().doModal()
    }

    mtd showPlaybackHelp()
    {
        .pointerMoved()
        g_PlaybackHintUses = 0
        .refreshHelp()
        catch g_App.saveState()
    }

    mtd notePlaybackGesture()
    {
        if g_PlaybackHintUses >= 3
        {
            return
        }

        g_PlaybackHintUses += 1
        .refreshHelp()
        catch g_App.saveState()
    }

    mtd refreshHelp()
    {
        if .thumbnail or .sceneViewport != {} or not .veilsShown or g_PlaybackHintUses >= 3
        {
            .helpLine?.hide()
            return
        }

        if not .helpLine
        {
            .helpLine = HintLine.create(me)
            .helpLine.setGrounded(true)
            .helpLine.margin.w = .subtitleOverlay.bottomObstruction
        }

        .helpLine.clearHints()
        .helpLine.addHint(Input.formatKeyShortcut(.None, .Space), texts().hint_Pause)
        .helpLine.addHint("← →", texts().hint_Seek)
        .helpLine.addHint(Input.formatKeyShortcut(.Control, .Space), appStrings().ui_HintLens)
        if not .helpLine.isLocallyVisible()
        {
            discard .app().animator.fadeIn(.helpLine, Time.Duration.fromSeconds(.themeMetrics().motion_QuickSeconds))
        }
    }

    // Keeps bottom subtitles and the playback hint above the floating transport.
    mtd layoutAroundTransport(height: f32)
        where ends any Application.animator
    {
        let inset = height > 0 ? height + .themeMetrics().miniBar_Distance : 0
        if .transportInset == inset
        {
            return
        }

        .transportInset = inset
        let overlay  = .subtitleOverlay
        let animator = ref .app().animator
        if .subtitleSource == .Off
        {
            animator.cancel(.subtitleInsetMotion)
            overlay.setBottomObstruction(inset)
        }
        else
        {
            let metrics = .themeMetrics()
            let seconds = inset > overlay.bottomObstruction ? metrics.motion_PageSeconds : metrics.motion_LeaveSeconds
            var motion: AnimationOptions
            motion.duration      = Time.Duration.fromSeconds(seconds)
            motion.easing        = .EaseOut
            .subtitleInsetMotion = animator.animateF32(overlay,
                                                       AnimationChannel.from("Scope.Film.SubtitleInset"),
                                                       overlay.bottomObstruction,
                                                       inset,
                                                       func|overlay|(_, value) { overlay.setBottomObstruction(value) },
                                                       motion)
        }

        if .helpLine and .helpLine.margin.w != inset
        {
            .helpLine.margin.w = inset
            .helpLine.itf.onLayout()
        }
    }

    // Replaces the active sound track without disturbing picture transport state.
    //
    // The new voice is fully positioned and configured before the old one is released, so an
    // unsupported track cannot turn a playing video silent halfway through the operation.
    mtd selectAudioTrack(index: u32) fail
    {
        if index >= .video.audioTrackCount()
        {
            fail BadParameterError{texts().err_AudioTrack}
        }

        let sound = unwrap .video.audioTrack(index)
        if .voice and index == .audioTrackIndex and .audio == sound
        {
            return
        }

        if .voice and
           index == .audioTrackIndex and
           not .audioRangePending and
           not .resumeAudioAfterSeek and
           .continueAudio(sound)
        {
            return
        }

        let position      = .currentSeconds()
        let wasPlaying    = .playing
        let coversRange   = soundCovers(sound, position)
        let shouldPlay    = not .sceneSilent and wasPlaying and coversRange and not .resumeAudioAfterSeek
        let restoreOld    = wasPlaying and .voice != null and not .audioRangePending and not .resumeAudioAfterSeek
        let newVoice      = try Voice.create(sound)
        let oldVoice      = .voice
        var restoreNeeded = restoreOld
        defer #fail
        {
            newVoice.destroy()
            if restoreNeeded
            {
                catch oldVoice!.play()
            }
        }

        try newVoice.setVolume(.muted or .sceneSilent ? 0 : .volume)
        if .playbackRate != 1
        {
            catch newVoice.setFrequencyRatio(cast(f32, .playbackRate))
        }

        if coversRange
        {
            try newVoice.seekSampleFrame(soundSample(sound, position))
        }

        if oldVoice
        {
            try oldVoice.pause()
        }

        if shouldPlay
        {
            try newVoice.play()
        }

        restoreNeeded = false
        if oldVoice
        {
            // A voice that could not stop may read its track until the audio engine destroys it.
            var failure: Swag.Error
            catch oldVoice.stop() into failure
            .keepsReplacedTracks = .keepsReplacedTracks or failure.value() != null
            oldVoice.destroy()
        }

        .audio             = sound
        .voice             = newVoice
        .audioTrackIndex   = index
        .audioRangePending = not coversRange
        .audioClockLast    = -1
        if shouldPlay
        {
            .elapsed = position
            .clock.restart()
        }
        else if .resumeAudioAfterSeek and coversRange
        {
            .resumeAudio()
        }

        .refreshDetails()
        .refreshControls()
    }

    // Goes on with `sound`, a later index of the track that plays, without interrupting the voice. Returns
    // false when it does not hold what the voice plays next.
    private mtd continueAudio(sound: *const SoundFile)->bool
    {
        var failure: Swag.Error
        catch .voice!.continueWith(sound) into failure
        if failure.value() != null
        {
            return false
        }

        .audio = sound
        .refreshDetails()
        .refreshControls()
        return true
    }

    mtd const subtitleTrack()->maybe *const Subtitle.Track
    {
        switch #complete .subtitleSource
        {
        case .Embedded: return .video.subtitleTrack(.subtitleTrackIndex)
        case .Sidecar:  return .subtitleTrackIndex < .subtitleOverlay.sidecars.count ? .subtitleOverlay.sidecars[.subtitleTrackIndex] : null
        case .Off:      return null
        }
    }

    // Returns how many subtitle tracks the film carries. Those stored as text come first.
    mtd const embeddedSubtitleCount()->u32 => .video.subtitleTrackCount() + .video.pictureSubtitleTrackCount()

    // Returns what the film calls one of these tracks and its language, both possibly empty.
    mtd const embeddedSubtitleTags(index: u32)->struct { name, language: string }
    {
        if let track = .video.subtitleTrack(index)
        {
            return {track.displayName(), track.languageTag()}
        }

        let textCount = .video.subtitleTrackCount()
        if index >= textCount
        {
            if let track = .video.pictureSubtitleTrack(index - textCount)
            {
                return {track.displayName(), track.languageTag()}
            }
        }

        return {"", ""}
    }

    // Returns the selected track when it is stored as pictures.
    mtd const pictureSubtitleTrack()->maybe *const Subtitle.PictureTrack
    {
        let textCount = .video.subtitleTrackCount()
        return .subtitleSource == .Embedded and
               .subtitleTrackIndex != NoSubtitle and
               .subtitleTrackIndex >= textCount ? .video.pictureSubtitleTrack(.subtitleTrackIndex - textCount) : null
    }

    mtd selectSubtitle(source: SubtitleSource, index: u32 = NoSubtitle)
    {
        .subtitleSource      = source
        .subtitleTrackIndex  = index
        .subtitleTextCount   = .video.subtitleTrackCount()
        .subtitleLastSeconds = -1
        .subtitleNextChange  = 0
        .refreshSubtitle()
        .refreshControls()
    }

    // Keeps the selected track of pictures when the film turns out to have more tracks of text, which come
    // first: a long recording is still being read while it plays.
    private mtd followSubtitleTrack()
    {
        let count = .video.subtitleTrackCount()
        if count == .subtitleTextCount
        {
            return
        }

        if .subtitleSource == .Embedded and
           .subtitleTrackIndex != NoSubtitle and
           .subtitleTrackIndex >= .subtitleTextCount
        {
            .subtitleTrackIndex = count + (.subtitleTrackIndex - .subtitleTextCount)
        }

        .subtitleTextCount = count
    }

    // Shows the subtitle for the current position shifted by the user's delay, recomputing it only
    // when the position leaves the span over which the text stays the same.
    mtd refreshSubtitle()
    {
        .followSubtitleTrack()
        .refreshPictureSubtitle()
        let track = .subtitleTrack()
        if not track
        {
            .subtitleOverlay.setSubtitle("")
            return
        }

        let seconds = .currentSeconds() + .subtitleDelay
        if .subtitleLastSeconds >= 0 and
           seconds >= .subtitleLastSeconds and
           seconds < .subtitleNextChange
        {
            return
        }

        var text: String
        .subtitleLastSeconds = seconds
        .subtitleNextChange  = subtitlePresentationAt(track, seconds, ref text)
        .subtitleOverlay.setSubtitle(text)
    }

    // Shows the subtitle picture for the current position. It is read from the film on a worker, and
    // the last one stays until then.
    private mtd refreshPictureSubtitle()
    {
        let track = .pictureSubtitleTrack()
        let cue   = track ? track.cueAtTime(.currentSeconds() + .subtitleDelay) : Swag.U64.Max
        let isSet = track == .pictureTrack and cue == .pictureCue
        if .pictureLoad.isDone()
        {
            var picture: Subtitle.Picture
            discard .pictureLoad.finish(ref picture)
            if isSet
            {
                .subtitleOverlay.setPicture(#move picture)
                return
            }
        }

        if isSet
        {
            return
        }

        if not track or cue == Swag.U64.Max
        {
            .pictureTrack = null
            .pictureCue   = Swag.U64.Max
            .subtitleOverlay.setPicture({})
            return
        }

        if not .pictureLoad.started
        {
            let shown: *const Subtitle.PictureTrack = track
            .pictureTrack = shown
            .pictureCue   = cue
            .pictureLoad.start(func|shown, cue|()->Subtitle.Picture fail => try shown.decode(cue), me)
        }
    }

    mtd subtitleSettingsChanged()
    {
        .subtitleLastSeconds = -1
        .subtitleOverlay.applySettings()
        .refreshSubtitle()
        catch g_App.saveState()
    }

    // Opens playback options above their button: play mode and speed.
    mtd showOptions(anchor: maybe *IconButton = null)
        where ends anchor
        where ends any IconButton
        where ends any SurfaceWnd
        where ends any Wnd
        where ends me
    {
        .pointerMoved()
        .showChoices(anchor orelse .optionsButton, func|view = me|(page) { view.describeOptions(page) })
    }

    // Opens the sound and subtitle choices above their button.
    mtd showTracks(anchor: maybe *IconButton = null)
        where ends anchor
        where ends any IconButton
        where ends any SurfaceWnd
        where ends any Wnd
        where ends me
    {
        .pointerMoved()
        .showChoices(anchor orelse .tracksButton, func|view = me|(page) { view.describeTracks(page) })
    }

    // Describes the playback options: one row per setting, with the value in force.
    mtd describeOptions(page: *OptionSheet.Page)
    {
        let strings  = texts()
        let theme    = .theme()
        let iconSize = themeRowIconSize(.themeMetrics())

        .volumeControl.addOptionRows(page)
        .services.playback.addOptionRows(page, me)
        page.addLink(strings.ui_OptionSpeed, Viewer.playbackRateText(.playbackRate), func|view = me|(speeds) { view.describeSpeeds(speeds) }, theme.icon(.PlaybackSpeed, iconSize))
        if .chapters.list().count
        {
            page.addLink(strings.ui_OptionChapters, .bottomVeil.chapter, func|view = me|(chapters) { view.describeChapters(chapters) }, theme.icon(.Rows, iconSize))
        }

        page.addAction(strings.cmd_GoToTime, func|view = me|() { view.sendCommandEvent("scope.video.goToTime") }, disabled: not .hasFrame, closesSheet: true, icon: theme.icon(.GoTo, iconSize))
        page.addAction(strings.cmd_GoToFrame, func|view = me|() { view.sendCommandEvent("scope.video.goToFrame") }, disabled: not .canGoToFrame(), closesSheet: true, icon: theme.icon(.GoTo, iconSize))
        page.addAction(strings.cmd_UndoSeek, func|view = me|() { view.sendCommandEvent("scope.video.undoSeek") }, disabled: not .seekHistory.canGoBack(), icon: theme.icon(.Undo, iconSize))
        if .seekHistory.canGoForward()
        {
            page.addAction(strings.cmd_RedoSeek, func|view = me|() { view.sendCommandEvent(FilmCommands.RedoSeek) }, icon: theme.icon(.Redo, iconSize))
        }

        page.addAction(strings.cmd_PlaybackHelp, func|view = me|() { view.sendCommandEvent("scope.video.playbackHelp") }, closesSheet: true, icon: theme.icon(.Information, iconSize))
    }

    // Describes the available sound track and subtitle choices.
    mtd describeTracks(page: *OptionSheet.Page)
    {
        if .playablePrograms().count > 1
        {
            let icon = .theme().icon(.Rows, themeRowIconSize(.themeMetrics()))
            page.addLink(texts().ui_OptionProgram, programTitle(.video.programNumber()), func|view = me|(programs) { view.describePrograms(programs) }, icon)
        }

        if .video.audioTrackCount() > 1 and .audio
        {
            let current = audioTrackName(.audioTrackIndex, .audio)
            let icon    = .theme().icon(.AudioTracks, themeRowIconSize(.themeMetrics()))
            page.addLink(texts().ui_OptionAudio, current, func|view = me|(tracks) { view.describeAudioTracks(tracks) }, icon)
        }

        .describeSubtitles(page)
    }

    mtd describePrograms(page: *OptionSheet.Page)
    {
        for program in .playablePrograms()
        {
            page.addChoice(programTitle(program.number),
                           program.number == .video.programNumber(),
                           func|view = me, number = program.number|()
                           {
                               view.sendCommand!{ProgramOptions}(FilmCommands.Program, {program: number})
                           },
                           detail: Format.toString(texts().ui_ProgramSounds, program.soundTrackCount))
        }
    }

    mtd describeSpeeds(page: *OptionSheet.Page)
    {
        for rate in Viewer.PlaybackRates
        {
            page.addChoice(Viewer.playbackRateText(rate), rate == .playbackRate, func|view = me, rate|() { view.sendCommand!{SpeedOptions}(FilmCommands.Speed, {rate: Format.toString("%{f2}", rate).toString()}) })
        }
    }

    mtd describeAudioTracks(page: *OptionSheet.Page)
    {
        for index in .video.audioTrackCount()
        {
            let sound = unwrap .video.audioTrack(index)
            page.addChoice(audioTrackTitle(index, sound),
                           index == .audioTrackIndex,
                           func|view = me, index|()
                           {
                               view.sendCommand!{AudioOptions}(FilmCommands.Audio, {track: index + 1})
                           },
                           detail: audioDetailsText(sound),
                           note: audioTrackLanguage(sound))
        }
    }

    // Describes the subtitles: the tracks to choose from, then how they are drawn and when.
    mtd describeSubtitles(page: *OptionSheet.Page)
    {
        let strings = texts()
        page.addHeading(strings.ui_OptionSubtitles)
        page.addAction(strings.cmd_LoadSubtitles, func|view = me|() { view.sendCommandEvent("scope.video.loadSubtitles") }, disabled: .subtitleLoad.started, closesSheet: true, icon: .theme().icon(.OpenFile, themeRowIconSize(.themeMetrics())))
        page.addChoice(strings.ui_SubtitleOff, .subtitleSource == .Off, func|view = me|() { view.sendCommand!{SubtitleOptions}(FilmCommands.Subtitle, {source: "Off"}) })
        for index in .embeddedSubtitleCount()
        {
            let {name, language} = .embeddedSubtitleTags(index)
            let on = .subtitleSource == .Embedded and .subtitleTrackIndex == index
            page.addChoice(subtitleTrackTitle(index, name),
                           on,
                           func|view = me, index|() { view.sendCommand!{SubtitleOptions}(FilmCommands.Subtitle, {source: "Embedded", track: index + 1}) },
                           detail: strings.ui_SubtitleEmbedded,
                           note: subtitleTrackLanguage(language))
        }

        for track, index in .subtitleOverlay.sidecars
        {
            let on = .subtitleSource == .Sidecar and .subtitleTrackIndex == index
            page.addChoice(subtitleTrackTitle(cast(u32, index), track.displayName()),
                           on,
                           func|view = me, index|()
                           {
                               view.sendCommand!{SubtitleOptions}(FilmCommands.Subtitle, {source: "Sidecar", track: index + 1})
                           },
                           detail: strings.ui_SubtitleSidecar,
                           note: subtitleTrackLanguage(track.languageTag()))
        }

        // Positive values present cues earlier; the wording makes the direction explicit.
        page.addStepper(strings.ui_SubtitleDelay,
                        Format.toString("%{f2} s", .subtitleDelay),
                        func|view = me|(step)
                        {
                            let delay = Math.clamp(view.subtitleDelay + step * 0.05, -MaxSubtitleDelay, MaxSubtitleDelay)
                            view.sendCommand!{SubtitleStyleOptions}(FilmCommands.SubtitleStyle, {delay: Format.toString("%{f2}", delay).toString()})
                        },
                        canDecrease: .subtitleDelay > -MaxSubtitleDelay,
                        canIncrease: .subtitleDelay < MaxSubtitleDelay)
        if .subtitleDelay != 0
        {
            page.addAction(strings.ui_SubtitleDelayReset, func|view = me|() { view.sendCommand!{SubtitleStyleOptions}(FilmCommands.SubtitleStyle, {delay: 0}) }, icon: .theme().icon(.Update, themeRowIconSize(.themeMetrics())))
        }

        page.addLink(strings.ui_SubtitleAppearance, "", func|view = me|(appearance) { view.describeSubtitleAppearance(appearance) }, .theme().icon(.Appearance, themeRowIconSize(.themeMetrics())))
    }

    // Shared appearance stays one page away so attachment and timing fit a short window.
    mtd describeSubtitleAppearance(page: *OptionSheet.Page)
    {
        let strings = texts()
        let style   = ref g_SubtitleSettings
        page.addLink(strings.ui_SubtitleFont,
                     subtitleFontText(style.font),
                     func|view = me|(fonts)
                     {
                         for font in [SubtitleFont.Sans, .Monospace]
                         {
                             fonts.addChoice(subtitleFontText(font), g_SubtitleSettings.font == font, func|view, font|() { view.sendCommand!{SubtitleStyleOptions}(FilmCommands.SubtitleStyle, {font: font}) })
                         }
                     },
                     icon: .theme().icon(.MatchCase, themeRowIconSize(.themeMetrics())))

        page.addLink(strings.ui_SubtitleSize,
                     subtitleSizeText(style.size),
                     func|view = me|(sizes)
                     {
                         for size in [SubtitleSize.Small, .Normal, .Large, .VeryLarge]
                         {
                             sizes.addChoice(subtitleSizeText(size), g_SubtitleSettings.size == size, func|view, size|() { view.sendCommand!{SubtitleStyleOptions}(FilmCommands.SubtitleStyle, {size: size}) })
                         }
                     },
                     icon: .theme().icon(.ZoomIn, themeRowIconSize(.themeMetrics())))

        page.addLink(strings.ui_SubtitleEffect,
                     subtitleEffectText(style.effect),
                     func|view = me|(effects)
                     {
                         for effect in [SubtitleEffect.Outline, .Shadow, .Background, .None]
                         {
                             effects.addChoice(subtitleEffectText(effect), g_SubtitleSettings.effect == effect, func|view, effect|() { view.sendCommand!{SubtitleStyleOptions}(FilmCommands.SubtitleStyle, {effect: effect}) })
                         }
                     },
                     icon: .theme().icon(.Appearance, themeRowIconSize(.themeMetrics())))

        page.addLink(strings.ui_SubtitlePosition,
                     subtitlePositionText(style.position),
                     func|view = me|(positions)
                     {
                         for position in [SubtitlePosition.Bottom, .Center, .Top]
                         {
                             positions.addChoice(subtitlePositionText(position), g_SubtitleSettings.position == position, func|view, position|() { view.sendCommand!{SubtitleStyleOptions}(FilmCommands.SubtitleStyle, {position: position}) })
                         }
                     },
                     icon: .theme().icon(.Rows, themeRowIconSize(.themeMetrics())))

        page.addLink(strings.ui_SubtitleColor,
                     subtitleColorText(style.color),
                     func|view = me|(colors)
                     {
                         for color in [SubtitleColor.White, .Yellow]
                         {
                             colors.addChoice(subtitleColorText(color), g_SubtitleSettings.color == color, func|view, color|() { view.sendCommand!{SubtitleStyleOptions}(FilmCommands.SubtitleStyle, {color: color}) })
                         }
                     },
                     icon: .theme().icon(.Picker, themeRowIconSize(.themeMetrics())))
    }
}
