#global internal
#global namespace Viewers.Midi

using Core, Pixel, Gui

// Offers the score surface for a Standard MIDI File, whatever it is called.
private func pluginProbe(content: Viewer.ProbeContent)->bool => content.startsWith("MThd")

private func loadThumbnail(fileName: string, maxSide: u32)->Image fail
{
    var colors: ThemeColors
    colors.setLight()
    return try renderThumbnail(fileName, maxSide, ref colors)
}

// Draws the reader's opening track lanes fitted to the thumbnail.
func renderThumbnail(fileName: string, maxSide: u32, colors: *const ThemeColors)->Image fail
{
    var document = try readDocument(fileName, keepsPerformance: false)
    if not maxSide or document.notes.isEmpty() or not document.durationTicks or Swag.isCancelled()
    {
        return {}
    }

    const Width  = 480
    const Height = 360
    const Left   = 128.0
    const Room   = Math.Rectangle{0, 44, Width, Height - 60}
    var roll: RollView
    roll.document      = #move document
    roll.beatTicks     = documentBeatTicks(ref roll.document)
    roll.pixelsPerTick = (Room.width - Left - 18) / cast(f32, roll.document.durationTicks)
    roll.collectLanes()

    var canvas = try ImageCanvas.create(Width, Height)
    canvas.clear(colors.ground)
    let painter = ref canvas.painter
    painter.setParams(.Antialiased)
    let fonts = painter.renderer().fontCache()
    let mono  = try embeddedTypeFace(true, .Regular)
    let face  = try embeddedTypeFace(false, .Regular)
    roll.paintTrackLanes(painter, colors, fonts.createFont(face, 16, .Bitmap), fonts.createFont(mono, 12, .Bitmap), Room, Left, 25, compact: true)

    return try finishReaderThumbnail(ref canvas, maxSide)
}

// Describes the MIDI viewer to the host.
func viewerPlugin()->Viewer.Plugin
{
    with var result: #returntype
    {
        .key          = "midi"
        .staticName   = "MIDI"
        .attach       = ref registerTexts
        .iconAtlas    = viewerIcons()
        .iconIndex    = cast(s32, ViewerIcons.Midi)
        .create       = ref createViewer
        .realtime     = true
        .options      = ref addViewerOptions
        .probe        = ref pluginProbe
        .thumbnail    = ref loadThumbnail
        .smokeFixture = "mid/sample.mid"
        .addSelectors(".mid;.midi")
    }

    return result
}

// Display preferences of the MIDI viewer, persisted with the main window.
struct ViewerSettings
{
    #[Properties.Name("Pitch Labels")]
    pitchLabelMode: PitchLabelMode = .Scientific
    #[Properties.Name("Keyboard Width"), Properties.MinMax(0, 2)]
    keyboardWidthMode: u32 = 1
    #[Properties.Name("Key Signature Highlight")]
    scaleHighlight: bool = false
    #[Properties.Name("Follow Playback")]
    followPlayback: bool = true
}

impl ViewerSettings
{
    mtd sanitize()
    {
        if cast(u32, .pitchLabelMode) > cast(u32, PitchLabelMode.MidiNumber)
        {
            .pitchLabelMode = .Scientific
        }

        .keyboardWidthMode = Math.min(.keyboardWidthMode, 2)
    }
}

var g_ViewerSettings: ViewerSettings

// Widths of the piano keyboard, in pixels, for each `keyboardWidthMode`: compact, standard, wide.
internal const KeyboardWidths: [3] f32 = [56, 72, 112]

private func addViewerOptions(grid: *PropertiesCtrl, section: string) => grid.addStruct(g_ViewerSettings, section)

// Presents a Standard MIDI File as a piano roll, with a track filter and a zoom menu.
#[Swag.ReflectPublic]
struct Panel
{
    using wnd: Wnd

    late
    {
        info:          *Wnd
        optionsButton: *IconButton
        zoomLabel:     *IconButton
        roll:          *RollView
    }

    details:           String
    pitchLabelMode:    PitchLabelMode = .Scientific
    keyboardWidthMode: u32  = 1
    scaleHighlight:    bool = false
    transport:         Transport
    playback:          ScorePlayback
    load:              Viewer.BackgroundLoad!{Document}
    services:          Viewer.HostServices
    failure:           Viewer.FailureDiagnostic
}

private impl Panel
{
    // Returns the horizontal scale of the roll in percent, as the zoom readout shows it: 100 % is
    // the timeline at its natural width, which a whole score fitted to the window never exceeds.
    mtd zoomPercent()->u32 => cast(u32, Math.round(.roll.zoom * 100))

    // Writes the horizontal scale, as a number even while the score is fitted, as every other
    // viewer's readout does.
    mtd refreshZoom()
    {
        .zoomLabel.setText(Viewer.zoomText(.zoomPercent()))
    }

    mtd retranslate()
    {
        .optionsButton.toolTip = appStrings().ui_Options
        .zoomLabel.toolTip     = texts().ui_ZoomMenu
        .refreshTransport()
        if .hasRoll()
        {
            .roll.invalidate()
        }
    }

    mtd publishDocument(document: *Document)
    {
        .playback.load(document)
        .roll      = RollView.create(me, #move deref document)
        .roll.mode = .Tracks
        .roll.setPitchLabelMode(.pitchLabelMode)
        .roll.setKeyboardWidth(KeyboardWidths[.keyboardWidthMode])
        .roll.setScaleHighlight(.scaleHighlight)
        .roll.playhead.isFollowed = g_ViewerSettings.followPlayback
        .roll.canScrub            = .playback.isReady
        .roll.sigZoomChanged      += func|view = me|(_) { view.refreshZoom() }
        .roll.sigScrubbed         += func|view = me|(_) { view.jumpTo(view.roll.document.secondsAtTick(view.roll.playhead.tick)) }
        .applyLayout()
        .roll.refreshLayout()
        .refreshZoom()
        .refreshDetails()
        .refreshTransport()
    }

    // Rebuilds the host summary in the active language and reports it.
    mtd refreshDetails()
    {
        .details = Format.toString(texts().ui_Details, trackCountText(.roll.lanes.count), .roll.document.meterText(), noteCountText(.roll.document.notes.count), Viewer.durationText(.roll.document.durationSeconds))
        .services.showDetails(me, .details)
    }

    // Offers the zoom presets and the fit, with the level in use and the fit checked, as the lens
    // checks them. A score is often far wider than the window, so the levels reach down to 25 %, as
    // a picture's do.
    mtd showZoomMenu()
    {
        if not .hasRoll()
        {
            return
        }

        let menu    = MenuCtrl.createPopup(me, owner: me)
        let percent = .zoomPercent()
        menu.onPrepareItem = func(_, item)
        {
            if Utf8.startsWith(item.id orelse "", "scope.midi.zoom")
            {
                item.icon = {}
            }
        }

        menu.addItem("25 %", "scope.midi.zoom25", checked: percent == 25)
        menu.addItem("50 %", "scope.midi.zoom50", checked: percent == 50)
        menu.addItem("100 %", "scope.midi.zoom100", checked: percent == 100)
        menu.addItem("200 %", "scope.midi.zoom200", checked: percent == 200)
        menu.addSeparator()
        menu.addItem(texts().ui_Fit,
                     "scope.midi.fit",
                     .theme().icon(.FitView, themeRowIconSize(.themeMetrics())),
                     shortcut: .keyShortcutName("scope.midi.fit", "F"),
                     checked: .roll.fit)
        discard menu.doModal(.zoomLabel, autoDestroy: true)
    }

    // Reports whether the document is still being read in the background.
    mtd isLoading()->bool => .load.isPending()

    // Reports whether the piano roll exists, which it does once the document has been read without
    // failure; until then everything that shows or zooms the score has nothing to act on.
    mtd hasRoll()->bool => not .isLoading() and .failure.kind == .None

    // Lets go of the audio output and of the timer.
    mtd stopPlaying()
    {
        .stopTimer(ref .transport.timer)
        .playback.isPlaying = false
        .playback.disconnect()
    }

    // Requests teardown, and reports whether deferred GUI destruction may release this view.
    mtd retire()->bool
    {
        .stopPlaying()
        return .load.retire()
    }
}

private impl IWnd for Panel
{
    mtd impl onCommandEvent(evt: *CommandEvent)
    {
        evt.accepted = Utf8.startsWith(evt.id, "scope.midi.") and
                       Viewer.executeCommand(func|view = me|(entries) { view.describeLens(entries) }, .theme(), evt)
    }

    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        if not .load.claim(evt)
        {
            evt.accepted = false
            return
        }

        var document: Document
        .failure = .load.finishDiagnostic(ref document)
        if .failure.kind != .None
        {
            .services.failed(me, ref .failure)
            return
        }

        .publishDocument(ref document)
        .services.loadingChanged(me)
    }

    mtd impl onTimerEvent(evt: *TimerEvent)
    {
        evt.accepted = .transport.timer != null and evt.timer == .transport.timer
        if evt.accepted
        {
            .tickPlayback()
        }
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        let command = evt.kind == .Pressed ? transportCommand(evt) : ""
        evt.accepted = command.count != 0
        if evt.accepted
        {
            .sendCommandEvent(command)
        }
    }

    // The host keeps a viewer the reader switched away from, so a hidden score pauses.
    mtd impl onStateEvent(evt: *StateEvent)
    {
        if evt.kind == .Hide and .playback.isPlaying
        {
            .togglePlayback()
        }
    }

    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .stopPlaying()
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .LanguageChanged
        {
            .retranslate()
        }
        else
        {
            evt.accepted = false
        }
    }
}

impl Panel
{
    // Gives the lens the options and the zoom of the score; the zoom waits for the roll.
    mtd describeLens(entries: *Viewer.LensEntries)
        where entries.invoke keeps me
        where entries.positionInvoke keeps me
    {
        .describeOptionCommands(entries)
        .describeTransportCommands(entries)
        const levels = [25, 50, 100, 200]
        const ids    = ["scope.midi.zoom25", "scope.midi.zoom50", "scope.midi.zoom100", "scope.midi.zoom200"]
        for level, index in levels
        {
            entries.add(Viewer.zoomText(cast(u32, level)),
                        .ZoomLevels,
                        func|view = me, level|() { view.roll.applyZoom(cast(f32, level) / 100) },
                        checked: .hasRoll() and .zoomPercent() == level,
                        disabled: not .hasRoll(),
                        bindId: ids[index])
        }

        let missing = not .hasRoll()
        let strings = texts()
        entries.add(appStrings().cmd_Options, .Options, func|view = me|() { view.showOptions() }, bindId: "scope.midi.options")
        describeScoreZoomCommands(entries, missing ? null : .roll)
        entries.add(appStrings().cmd_ZoomMenu, .ZoomLevels, func|view = me|() { view.showZoomMenu() }, disabled: missing, bindId: "scope.midi.zoomMenu")
        if not missing and not .roll.document.tempos.isEmpty()
        {
            let roll = .roll
            entries.add(roll.tempoRuler.visible ? strings.cmd_HideTempoMarks : strings.cmd_ShowTempoMarks,
                        .LineNumbers,
                        func|roll|() { roll.tempoRuler.toggle(roll) },
                        checked: roll.tempoRuler.visible,
                        bindId: "scope.midi.tempoMarks")
            if roll.tempoRuler.visible
            {
                entries.add(strings.cmd_PreviousTempoMark, .ChevronLeft, func|roll|() { roll.tempoRuler.step(roll, false) }, disabled: not roll.tempoRuler.canStep(roll, false), bindId: "scope.midi.previousTempoMark")
                entries.add(strings.cmd_NextTempoMark, .ChevronRight, func|roll|() { roll.tempoRuler.step(roll, true) }, disabled: not roll.tempoRuler.canStep(roll, true), bindId: "scope.midi.nextTempoMark")
            }
        }
    }

    // Opens what the roll shows and how: the track, the presentation, the names of the pitches,
    // the keyboard width.
    mtd showOptions()
        where ends any IconButton
        where ends any SurfaceWnd
        where ends me
    {
        let sheet = OptionSheet.View.create(.optionsButton, func|view = me|(page) { view.describeOptions(page) }, owner: me)
        sheet.doModal(.optionsButton, autoDestroy: true)
    }

    mtd describeOptions(page: *OptionSheet.Page)
    {
        let strings = texts()
        if .hasRoll()
        {
            let selected = .roll.selectedTrack
            let current  = selected == Swag.U32.Max ? strings.ui_AllTracks : .roll.document.tracks[selected].name.toString()
            page.addLink(strings.ui_Track,
                         current,
                         func|view = me|(tracks)
                         {
                             tracks.addChoice(texts().ui_AllTracks, view.roll.selectedTrack == Swag.U32.Max, func|view|() { view.sendCommand!{MidiOptions}(Configure, {track: "all"}) })
                             for track, index in view.roll.document.tracks
                             {
                                 tracks.addChoice(track.name,
                                                  view.roll.selectedTrack == index,
                                                  func|view, index|()
                                                  {
                                                      view.sendCommand!{MidiOptions}(Configure, {track: index + 1})
                                                  },
                                                  detail: noteCountText(track.noteCount))
                             }
                         },
                         icon: .theme().icon(.AudioTracks, themeRowIconSize(.themeMetrics())))

            page.addHeading(strings.ui_Presentation)
            page.addChoice(strings.ui_ByTrack, .roll.mode == .Tracks, func|view = me|() { view.sendCommand!{MidiOptions}(Configure, {mode: "Tracks"}) })
            page.addChoice(strings.ui_ByPitch, .roll.mode == .Pitches, func|view = me|() { view.sendCommand!{MidiOptions}(Configure, {mode: "Pitches"}) })
        }

        page.addLink(strings.ui_PitchLabels,
                     pitchLabelText(.pitchLabelMode),
                     func|view = me|(labels)
                     {
                         for mode in [PitchLabelMode.Scientific, .MidiNumber]
                         {
                             labels.addChoice(pitchLabelText(mode), mode == view.pitchLabelMode, func|view, mode|() { view.sendCommand!{MidiOptions}(Configure, {pitchLabels: mode}) }, detail: texts().ui_PitchReference)
                         }
                     },
                     icon: .theme().icon(.MatchCase, themeRowIconSize(.themeMetrics())))

        page.addLink(strings.ui_KeyboardWidth,
                     keyboardWidthText(.keyboardWidthMode),
                     func|view = me|(widths)
                     {
                         for index in 3_u32
                         {
                             widths.addChoice(keyboardWidthText(index), index == view.keyboardWidthMode, func|view, index|() { view.sendCommand!{MidiOptions}(Configure, {keyboardWidth: index}) })
                         }
                     },
                     icon: .theme().icon(.FitWidth, themeRowIconSize(.themeMetrics())))

        page.addLink(strings.ui_ScaleHighlight,
                     .scaleHighlight ? strings.ui_On : strings.ui_Off,
                     func|view = me|(choices)
                     {
                         choices.addChoice(texts().ui_Off,
                                           not view.scaleHighlight,
                                           func|view|() { view.sendCommand!{MidiOptions}(Configure, {scaleHighlight: false}) })
                         choices.addChoice(texts().ui_On,
                                           view.scaleHighlight,
                                           func|view|() { view.sendCommand!{MidiOptions}(Configure, {scaleHighlight: true}) },
                                           detail: texts().ui_ScaleHighlightDetail)
                     },
                     icon: .theme().icon(.Appearance, themeRowIconSize(.themeMetrics())))

        .describePlaybackOptions(page)
    }

    // Names each pitch by its note and octave, or by its MIDI number; the choice is remembered.
    mtd setPitchLabelMode(mode: PitchLabelMode)
    {
        .pitchLabelMode = mode
        g_ViewerSettings.pitchLabelMode = mode
        if .hasRoll()
        {
            .roll.setPitchLabelMode(mode)
        }
    }

    // Draws the piano keyboard compact, standard or wide; the choice is remembered.
    mtd setKeyboardWidthMode(index: u32)
    {
        Swag.assert(index < 3)
        .keyboardWidthMode = index
        g_ViewerSettings.keyboardWidthMode = index
        if .hasRoll()
        {
            .roll.setKeyboardWidth(KeyboardWidths[index])
        }
    }

    // Enables or disables key-signature pitch highlighting and remembers the choice.
    mtd setScaleHighlight(enabled: bool)
    {
        .scaleHighlight = enabled
        g_ViewerSettings.scaleHighlight = enabled
        if .hasRoll()
        {
            .roll.setScaleHighlight(enabled)
        }
    }

    // Builds the MIDI panel: the options button and the zoom button. Loads the file in the
    // background; the piano roll is created when the document arrives.
    func create(host: Viewer.Host)->*Panel
    {
        let services    = host.services()
        let info        = host.createInfoGroup(Viewer.InfoOptionsWidth + Viewer.ZoomSlotWidth)
        with let result = Wnd.create!{Panel}(host.contentParent(), "scope.midi")
        {
            .backgroundStyle   = .View
            .services          = services
            .info              = info
            .pitchLabelMode    = g_ViewerSettings.pitchLabelMode
            .keyboardWidthMode = g_ViewerSettings.keyboardWidthMode
            .scaleHighlight    = g_ViewerSettings.scaleHighlight
        }

        with result.optionsButton = Viewer.createInfoOptionsButton(result.info)
        {
            .sigPressed += func|view = result|(_) { view.sendCommandEvent("scope.midi.options") }
        }

        with result.zoomLabel = Viewer.createZoomButton(result.info, "scope.midi.zoom", texts().ui_ZoomMenu)
        {
            .dockStyle  = .Right
            .sigPressed += func|view = result|(_) { view.sendCommandEvent("scope.midi.zoomMenu") }
        }

        result.createTransport(host)
        result.applyLayout()
        result.load.start(host.fileName(), ref loadDocument, result)
        return result
    }
}

impl Panel
{
    // Describes the score in the information sheet: its length, tracks and notes, then its meter.
    // A score still loading, or one that failed to load, has nothing to describe yet.
    mtd describeInformation(sheet: *InfoSheet)
        where ends sheet
    {
        if not .hasRoll()
        {
            return
        }

        var data: MediaInfoData
        data.addFigure(.Duration, Viewer.durationText(.roll.document.durationSeconds))
        data.addFigure(.Custom, trackCountText(.roll.lanes.count))
        data.addFigure(.Custom, noteCountText(.roll.document.notes.count))

        // The tempo, the meter and the key, each with how often it changes.
        data.add(.Music, group: true)
        data.add(.Tempo, .roll.document.tempoText())
        data.add(.Meter, .roll.document.meterChangesText())
        data.add(.KeySignature, .roll.document.keyChangesText())

        // The events the notes could not be paired from as written, only when there are any.
        func addFinding(data: *MediaInfoData, label: string, count: u64)
        {
            if count
            {
                var row = MediaInfoRow{field: .Custom}
                row.name  = label
                row.value = Format.toString("%", count)
                data.rows.add(#move row)
            }
        }

        addFinding(ref data, texts().ui_UnmatchedNoteOffs, .roll.document.unmatchedNoteOffs)
        addFinding(ref data, texts().ui_RetriggeredNotes, .roll.document.retriggeredNotes)
        addFinding(ref data, texts().ui_UnreleasedNotes, .roll.document.unreleasedNotes)

        // Each lane of the roll: its track, its channel, the instrument the track selects and the
        // notes the lane draws. The tenth channel is the drum kit whatever its program says.
        if .roll.lanes.count
        {
            data.add(.Tracks, Format.toString("%", .roll.lanes.count), group: true)
            for ref lane, index in .roll.lanes
            {
                let track    = ref .roll.document.tracks[lane.track]
                let name     = track.name.isEmpty() ? Format.toString(texts().ui_TrackName, lane.track + 1) : String.from(track.name)
                var measures = Format.toString(texts().ui_Channel, cast(u32, lane.channel) + 1)
                if lane.channel == 9
                {
                    measures += Format.toString(" · %", texts().ui_Percussion)
                }
                else if track.program >= 0
                {
                    measures += Format.toString(" · %", instrumentName(cast(u8, track.program)))
                }

                measures += Format.toString(" · %", noteCountText(lane.noteCount))
                data.addTrack(index + 1, name, measures)
            }
        }

        data.describe(sheet)
    }
}

// Creates the integrated MIDI score view and connects it to the host.
func createViewer(host: Viewer.Host)
{
    let view = Panel.create(host)
    host.attachView(view)
    host.setLensSource(func|view|(entries) { view.describeLens(entries) })
    host.setInformation(func|view|(sheet) { view.describeInformation(sheet) })

    with var lifecycle: Viewer.LifecycleApi
    {
        .isLoading           = func|view|()->bool => view.isLoading()
        .needsLoadingOverlay = func|view|()->bool => view.isLoading()
        .readLoadingProgress = func|view|()->Viewer.LoadingProgress => view.isLoading() ? {phase: .IndexingDocument} : {}
        .retire              = func|view|()->bool => view.retire()
    }

    host.setLifecycle(lifecycle)
}
