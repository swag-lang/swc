using Core, Gui

struct RecordingArguments
{
    cursor:      bool
    countdown:   bool
    microphone:  bool
    systemSound: bool
    rate:        AnimationRate
    quality:     VideoQuality
}

// Applies options shared by the aiming overlay and the live recording controls.
func applyRecordingOptions(options: *CaptureOptions, mode: CaptureMedia, arguments: [..] const string)->bool
{
    var values: RecordingArguments
    let parsed = catch Commands.parse(ref values, arguments) { return false; }
    if parsed.isSet(ref values.cursor)
    {
        options.captureCursor = values.cursor
    }

    if parsed.isSet(ref values.countdown)
    {
        options.recordCountdown = values.countdown
    }

    if mode == .Animation and parsed.isSet(ref values.rate)
    {
        options.recordRate = values.rate
    }

    if mode == .Video
    {
        if parsed.isSet(ref values.quality)
        {
            options.recordVideoQuality = values.quality
        }

        #static if #os == Swag.TargetOs.Windows
        {
            if parsed.isSet(ref values.microphone)
            {
                options.recordMicrophone = values.microphone
            }

            if parsed.isSet(ref values.systemSound)
            {
                options.recordSystemSound = values.systemSound
            }
        }
    }

    return true
}

struct RecordingControls
{
    cursor:      maybe *IconButton
    countdown:   maybe *IconButton
    microphone:  maybe *IconButton
    systemSound: maybe *IconButton
    rate:        maybe *IconButton
    quality:     maybe *IconButton
}

impl RecordingControls
{
    mtd sync(options: *const CaptureOptions)
    {
        .cursor?.setChecked(options.captureCursor)
        .countdown?.setChecked(options.recordCountdown)
        .microphone?.setChecked(options.recordMicrophone)
        .systemSound?.setChecked(options.recordSystemSound)
        .rate?.setText(Format.toString(appStrings().ui_AimRate, options.recordRate.framesPerSecond()))
        .quality?.setText(Format.toString(appStrings().ui_AimQuality, options.recordVideoQuality.label()))
    }
}

func bindRecordingToggle(button: *IconButton, target: *Wnd, name: string)
    where ends button.sigCheckedChanged
{
    button.sigCheckedChanged += func|target, name|(changed)
    {
        let option = Format.toString("%: %", name, changed.isChecked ? "true" : "false")
        target.sendCommandEvent(ActionRecording.Configure, [option.toString()])
    }
}

func recordingOption!{T}(name: string, value: T)->String
{
    return Format.toString("%: %", name, Reflection.enumName(T, ref value, fullyQualified: false))
}

func describeRecordingOptions(results: *Lens.Results, target: *Wnd, mode: CaptureMedia, options: *const CaptureOptions)
    where ends results.sections
{
    let texts   = appStrings()
    let section = results.addSection(texts.ui_MenuCaptureSetup)
    addRecordingChoice(results, section, target, texts.ui_AimCursor, .Eye, options.captureCursor ? "cursor: false" : "cursor: true", options.captureCursor)
    addRecordingChoice(results, section, target, texts.ui_AimCountdown, .HourGlass, options.recordCountdown ? "countdown: false" : "countdown: true", options.recordCountdown)
    if mode == .Animation
    {
        for rate in [AnimationRate.Fps10, .Fps15, .Fps20]
        {
            let option = recordingOption("rate", rate)
            let title  = Format.toString(texts.ui_AimRate, rate.framesPerSecond())
            addRecordingChoice(results, section, target, title, .PlaybackSpeed, option, options.recordRate == rate)
        }
    }
    else if mode == .Video
    {
        for quality in [VideoQuality.Maximum, .Balanced, .Compact]
        {
            let option = recordingOption("quality", quality)
            let title  = Format.toString(texts.ui_AimQuality, quality.label())
            addRecordingChoice(results, section, target, title, .Options, option, options.recordVideoQuality == quality)
        }

        #static if #os == Swag.TargetOs.Windows
        {
            addRecordingChoice(results, section, target, texts.ui_AimMicrophone, .AudioTracks, options.recordMicrophone ? "microphone: false" : "microphone: true", options.recordMicrophone)
            addRecordingChoice(results, section, target, texts.ui_AimSystemSound, .Volume, options.recordSystemSound ? "systemSound: false" : "systemSound: true", options.recordSystemSound)
        }
    }
}

private func addRecordingChoice(results: *Lens.Results, section: *Lens.Section, target: *Wnd, title: string, icon: ThemeIcons, option: string, checked: bool)
{
    var match = Lens.match(results.folded, title)
    if match.matched
    {
        with let row = section.addEntry(title, #move match)
        {
            .id      = ActionRecording.Configure
            .target  = target
            .checked = checked
            .glyph   = target.theme().icon(icon, target.themeMetrics().menuPopup_IconSize)
            .arguments.add(option)
        }
    }
}
