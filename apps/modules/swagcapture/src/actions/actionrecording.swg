using Core, Gui

// Controls the recording already in progress, including the preparation before it starts.
struct ActionRecording {}

impl ActionRecording
{
    const Start        = "capture.recording.start"
    const Pause        = "capture.recording.pause"
    const Stop         = "capture.recording.stop"
    const ScreenMenu   = "capture.recording.screenMenu"
    const SelectScreen = "capture.recording.selectScreen"
    const Configure    = "capture.recording.configure"

    const Ids = [Start, Pause, Stop, ScreenMenu]
}

struct RecordingScreenOptions
{
    screen: u64
    all:    bool
}

private func commandRecorder(cxt: ActionContext)->maybe *Recorder
{
    if cxt.wnd is RecordHud as hud
    {
        return hud.recorder
    }

    return g_Recorder
}

impl IActionUI for ActionRecording
{
    mtd impl accept(cxt: ActionContext)->bool
    {
        return cxt.id == ActionCapture.CancelRecording or
               cxt.id == SelectScreen or
               cxt.id == Configure or
               Slice.contains(Ids, cxt.id)
    }

    mtd impl update(cxt: ActionContext, evt: *CommandStateEvent)->bool
    {
        let recorder = commandRecorder(cxt)
        let texts    = appStrings()
        let prepared = recorder and recorder.state == .Preparing
        var icon: ThemeIcons
        switch cxt.id
        {
        case .Configure:
            evt.name         = texts.ui_MenuCaptureSetup
            evt.argumentType = #typeof(RecordingArguments)
            icon             = .Options
            evt.hidden       = not prepared and not (cxt.wnd is InPlaceEditWnd and g_CaptureMedia != .Picture)

        case .Start:
            evt.name   = texts.ui_AimRecord
            icon       = .Play
            evt.hidden = not prepared

        case .Pause:
            let paused = recorder and recorder.state == .Paused
            evt.name     = paused ? texts.tip_ResumeRecording : texts.tip_PauseRecording
            icon         = paused ? ThemeIcons.Play : ThemeIcons.Pause
            evt.hidden   = not recorder or recorder.videoMode or prepared
            evt.disabled = not recorder or recorder.pausedForTarget or (recorder.state != .Recording and not paused)

        case .Stop:
            evt.name   = texts.act_StopRecording
            icon       = ThemeIcons.Stop
            evt.hidden = not recorder or prepared

        case .ScreenMenu, .SelectScreen:
            evt.name = texts.act_RecordingScreenChoice
            icon     = .OpenFile
            if cxt.id == SelectScreen
            {
                evt.argumentType = #typeof(RecordingScreenOptions)
            }

            evt.hidden = not recorder or not prepared or not recorder.screenSelection

        case ActionCapture.CancelRecording:
            evt.name          = texts.act_CancelRecording
            icon              = .WndClose
            evt.hidden        = not recorder
            evt.renderingHint |= .Critical
            evt.updatedFields.add(.RenderingHint)
        }

        evt.icon          = cxt.wnd!.theme().icon(icon)
        evt.disabled      = evt.disabled or evt.hidden
        evt.updatedFields |= .Name | .Icon | .Hidden | .Disabled
        return true
    }

    mtd impl execute(cxt: ActionContext)->bool
    {
        let recorder = commandRecorder(cxt)
        if cxt.id == Configure
        {
            if cxt.wnd is InPlaceEditWnd as editor where g_CaptureMedia != .Picture
            {
                editor.applyRecordingOptions(cxt.arguments)
            }
            else if recorder and recorder.state == .Preparing
            {
                let mode = recorder.videoMode ? CaptureMedia.Video : .Animation
                discard applyRecordingOptions(ref recorder.main.captureOptions, mode, cxt.arguments)
                if cxt.wnd is RecordHud as hud
                {
                    hud.syncRecordingOptions()
                }
                else
                {
                    recorder.hud?.syncRecordingOptions()
                }
            }

            return true
        }

        if not recorder
        {
            return true
        }

        switch cxt.id
        {
        case .Start where recorder.state == .Preparing:
            recorder.recordRequested = true

        case .Pause where not recorder.pausedForTarget:
            if recorder.state == .Paused
            {
                recorder.resume()
            }
            else
            {
                recorder.pause()
            }

        case .Stop where recorder.state != .Preparing:
            recorder.stop()

        case .ScreenMenu where recorder.state == .Preparing:
            recorder.hud?.chooseScreen()

        case .SelectScreen:
            var options: RecordingScreenOptions
            let parsed = catch Commands.parse(ref options, cxt.arguments) { return true; }
            if options.all and not parsed.isSet(ref options.screen)
            {
                recorder.selectScreen(Swag.U64.Max)
            }
            else if options.screen and not options.all
            {
                recorder.selectScreen(options.screen - 1)
            }

        case ActionCapture.CancelRecording:
            recorder.cancel()
        }

        return true
    }
}

func describeRecordingScreens(results: *Lens.Results, target: *Wnd, recorder: *const Recorder)
    where ends results.sections
{
    if not recorder.screenSelection
    {
        return
    }

    let texts   = appStrings()
    let section = results.addSection(texts.act_RecordingScreenChoice)
    for index in recorder.main.monitors.count
    {
        let title  = Format.toString(texts.ui_AimScreen, index + 1)
        let option = Format.toString("screen: %", index + 1)
        addRecordingScreenChoice(results, section, target, title, option, recorder.screenIndex == index)
    }

    addRecordingScreenChoice(results, section, target, texts.ui_AimAllScreens, "all: true", recorder.screenIndex == Swag.U64.Max)
}

private func addRecordingScreenChoice(results: *Lens.Results, section: *Lens.Section, target: *Wnd, title, option: string, checked: bool)
{
    var match = Lens.match(results.folded, title)
    if match.matched
    {
        with let row = section.addEntry(title, #move match)
        {
            .id      = ActionRecording.SelectScreen
            .target  = target
            .glyph   = target.theme().icon(.FitView, target.themeMetrics().menuPopup_IconSize)
            .checked = checked
            .arguments.add(option)
        }
    }
}
