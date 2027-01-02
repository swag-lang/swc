#global internal
#global namespace Viewers.Film

using Core, Gui, Video

namespace FilmCommands
{
    const Speed           = "scope.video.setSpeed"
    const Volume          = "scope.video.setVolume"
    const Audio           = "scope.video.selectAudioTrack"
    const Program         = "scope.video.selectProgram"
    const Subtitle        = "scope.video.selectSubtitle"
    const SubtitleStyle   = "scope.video.subtitleStyle"
    const Chapters        = "scope.video.chapters"
    const Chapter         = "scope.video.goToChapter"
    const Edition         = "scope.video.selectEdition"
    const PreviousChapter = "scope.video.previousChapter"
    const NextChapter     = "scope.video.nextChapter"
    const RedoSeek        = "scope.video.redoSeek"
}

struct VolumeOptions
{
    #[CommandLine.ArgParams(help: "Volume, from 0 to 100.")]
    percent: u32

    #[CommandLine.ArgParams(help: "Raise the volume with 1, or lower it with -1.")]
    step: s32
}

struct SpeedOptions
{
    #[CommandLine.ArgParams(help: "Playback speed, such as 1.5.")]
    rate: f64
}

struct AudioOptions
{
    #[CommandLine.ArgParams(help: "Number of the audio track, from 1.")]
    track: u32
}

struct ProgramOptions
{
    #[CommandLine.ArgParams(help: "Number of the program, as the stream lists it.")]
    program: u32
}

struct SubtitleOptions
{
    #[CommandLine.ArgParams(help: "Where the subtitles come from.")]
    source: SubtitleSource

    #[CommandLine.ArgParams(help: "Number of the subtitle track, from 1.")]
    track: u32
}

struct SubtitleStyleOptions
{
    #[CommandLine.ArgParams(help: "Font of the subtitles.")]
    font: SubtitleFont

    #[CommandLine.ArgParams(help: "Size of the subtitles.")]
    size: SubtitleSize

    #[CommandLine.ArgParams(help: "Effect around the letters.")]
    effect: SubtitleEffect

    #[CommandLine.ArgParams(help: "Place of the subtitles in the picture.")]
    position: SubtitlePosition

    #[CommandLine.ArgParams(help: "Color of the subtitles.")]
    color: SubtitleColor

    #[CommandLine.ArgParams(help: "Delay of the subtitles, in seconds.")]
    delay: f64
}

// Program chosen for each multiplexed stream, kept for the session.
private struct ProgramChoice
{
    fileName: String
    program:  u32
}

private var g_ProgramChoices: Array!{ProgramChoice}

// Returns the program the reader chose for `fileName`, or zero for the default one.
func chosenProgram(fileName: string)->u32
{
    for ref choice in g_ProgramChoices where Path.equals(choice.fileName, fileName)
    {
        return choice.program
    }

    return 0
}

private func rememberProgram(fileName: string, program: u32)
{
    for ref choice in g_ProgramChoices where Path.equals(choice.fileName, fileName)
    {
        choice.program = program
        return
    }

    g_ProgramChoices.add({String.from(fileName), program})
}

impl Panel
{
    // Lists the programs that declare pictures, in the order of the stream.
    mtd const playablePrograms()->Array!{ProgramInfo}
    {
        var result: #returntype
        for index in .video.programCount()
        {
            let program = .video.program(index)
            if program.hasPictures
            {
                result.add(program)
            }
        }

        return result
    }

    // Reopens the file on another program, through the reload that keeps the reading session.
    mtd selectNamedProgram(arguments: [..] const string)
    {
        var options: ProgramOptions
        discard catch Commands.parse(ref options, arguments)
        {
            return
        }

        if options.program == .video.programNumber()
        {
            return
        }

        for program in .playablePrograms() where program.number == options.program
        {
            rememberProgram(.openFileName, program.number)
            .sendCommandEvent("scope.reload")
            return
        }
    }

    mtd setNamedVolume(arguments: [..] const string)
    {
        var options: VolumeOptions
        let parsed = catch Commands.parse(ref options, arguments)
        {
            return
        }
        if parsed.isSet(ref options.percent) and
           not parsed.isSet(ref options.step) and
           options.percent <= 100
        {
            .setVolume(cast(f32, options.percent) / 100)
        }
        else if not parsed.isSet(ref options.percent) and (options.step == -1 or options.step == 1)
        {
            .setVolume(.volume + options.step * Viewer.VolumeStep)
        }
    }

    mtd setNamedSpeed(arguments: [..] const string)
    {
        var options: SpeedOptions
        discard catch Commands.parse(ref options, arguments)
        {
            return
        }
        if Slice.contains(Viewer.PlaybackRates, options.rate)
        {
            .setPlaybackRate(options.rate)
        }
    }

    mtd selectNamedAudioTrack(arguments: [..] const string)
    {
        var options: AudioOptions
        discard catch Commands.parse(ref options, arguments)
        {
            return
        }
        if options.track and options.track <= .video.audioTrackCount()
        {
            catch .selectAudioTrack(options.track - 1) as error { .services.failed(me, Viewer.failureText(error)) }
        }
    }

    mtd selectNamedSubtitle(arguments: [..] const string)
    {
        var options: SubtitleOptions
        let parsed = catch Commands.parse(ref options, arguments)
        {
            return
        }
        if not parsed.isSet(ref options.source)
        {
            return
        }

        let index = options.track - (options.track ? 1 : 0)
        switch #complete options.source
        {
        case .Off:
            .selectSubtitle(.Off)

        case .Embedded:
            if options.track and index < .embeddedSubtitleCount()
            {
                .selectSubtitle(.Embedded, index)
            }

        case .Sidecar:
            if options.track and index < .subtitleOverlay.sidecars.count
            {
                .selectSubtitle(.Sidecar, index)
            }
        }
    }

    mtd setNamedSubtitleStyle(arguments: [..] const string)
    {
        var options: SubtitleStyleOptions
        let parsed = catch Commands.parse(ref options, arguments)
        {
            return
        }
        if parsed.isSet(ref options.delay) and (not Math.isFinite(options.delay) or Math.abs(options.delay) > MaxSubtitleDelay)
        {
            return
        }

        let style = ref g_SubtitleSettings
        if parsed.isSet(ref options.font)
        {
            style.font = options.font
        }

        if parsed.isSet(ref options.size)
        {
            style.size = options.size
        }

        if parsed.isSet(ref options.effect)
        {
            style.effect = options.effect
        }

        if parsed.isSet(ref options.position)
        {
            style.position = options.position
        }

        if parsed.isSet(ref options.color)
        {
            style.color = options.color
        }

        if parsed.isSet(ref options.delay)
        {
            .subtitleDelay       = options.delay
            .subtitleLastSeconds = -1
        }

        .subtitleSettingsChanged()
        .refreshSubtitle()
    }

    mtd describeSubtitleStyleCommands(entries: *Viewer.LensEntries)
        where entries.invoke keeps me
    {
        let local = texts()
        entries.addArgumentCommand(FilmCommands.SubtitleStyle, local.ui_SubtitleAppearance, .Appearance, func|view = me|(args) { view.setNamedSubtitleStyle(args) }, list: false, argumentHelp: "Use font, size, effect, position or color: with a style name, or delay: with a number of seconds.", argumentType: SubtitleStyleOptions)
        if entries.prefix == .Line or (entries.prefix == .None and entries.query.isEmpty())
        {
            return
        }

        let style = ref g_SubtitleSettings
        for value in [SubtitleFont.Sans, .Monospace]
        {
            let option = Viewer.enumOption("font", value)
            let title  = Format.toString("% · %", local.ui_SubtitleFont, subtitleFontText(value))
            entries.addInvocation(FilmCommands.SubtitleStyle, [option.toString()], title, .Edit, checked: style.font == value)
        }

        for value in [SubtitleSize.Small, .Normal, .Large, .VeryLarge]
        {
            let option = Viewer.enumOption("size", value)
            let title  = Format.toString("% · %", local.ui_SubtitleSize, subtitleSizeText(value))
            entries.addInvocation(FilmCommands.SubtitleStyle, [option.toString()], title, .ZoomIn, checked: style.size == value)
        }

        for value in [SubtitleEffect.Outline, .Shadow, .Background, .None]
        {
            let option = Viewer.enumOption("effect", value)
            let title  = Format.toString("% · %", local.ui_SubtitleEffect, subtitleEffectText(value))
            entries.addInvocation(FilmCommands.SubtitleStyle, [option.toString()], title, .Appearance, checked: style.effect == value)
        }

        for value in [SubtitlePosition.Bottom, .Center, .Top]
        {
            let option = Viewer.enumOption("position", value)
            let title  = Format.toString("% · %", local.ui_SubtitlePosition, subtitlePositionText(value))
            entries.addInvocation(FilmCommands.SubtitleStyle, [option.toString()], title, .GoTo, checked: style.position == value)
        }

        for value in [SubtitleColor.White, .Yellow]
        {
            let option = Viewer.enumOption("color", value)
            let title  = Format.toString("% · %", local.ui_SubtitleColor, subtitleColorText(value))
            entries.addInvocation(FilmCommands.SubtitleStyle, [option.toString()], title, .Picker, checked: style.color == value)
        }

        if .subtitleDelay != 0
        {
            entries.addInvocation(FilmCommands.SubtitleStyle, ["delay: 0"], local.ui_SubtitleDelayReset, .Update)
        }
    }

    mtd describeTrackCommands(entries: *Viewer.LensEntries)
        where entries.invoke keeps me
    {
        let local = texts()
        let ready = .playButton.isEnabled()
        entries.addArgumentCommand(FilmCommands.Speed,
                                   local.cmd_Speed,
                                   .PlaybackSpeed,
                                   func|view = me|(args) { view.setNamedSpeed(args) },
                                   disabled: not ready,
                                   list: false,
                                   argumentHelp: "Use rate: with a supported playback multiplier, for example rate: 1.5.",
                                   argumentType: SpeedOptions)
        entries.addArgumentCommand(FilmCommands.Audio,
                                   local.cmd_AudioTrack,
                                   .AudioTracks,
                                   func|view = me|(args) { view.selectNamedAudioTrack(args) },
                                   disabled: not ready,
                                   list: false,
                                   argumentHelp: "Use track: with a one-based audio track number.",
                                   argumentType: AudioOptions)
        entries.addArgumentCommand(FilmCommands.Program,
                                   local.cmd_Program,
                                   .Rows,
                                   func|view = me|(args) { view.selectNamedProgram(args) },
                                   disabled: not ready,
                                   list: false,
                                   argumentHelp: "Use program: with a program number of the stream.",
                                   argumentType: ProgramOptions)
        entries.addArgumentCommand(FilmCommands.Subtitle,
                                   local.cmd_Subtitles,
                                   .Wrap,
                                   func|view = me|(args) { view.selectNamedSubtitle(args) },
                                   disabled: not ready,
                                   list: false,
                                   argumentHelp: "Use source: with Off, Embedded, or Sidecar and supply a one-based track: for Embedded or Sidecar.",
                                   argumentType: SubtitleOptions)
        entries.addArgumentCommand(FilmCommands.Volume, appStrings().ui_Volume, .Volume, func|view = me|(args) { view.setNamedVolume(args) }, disabled: not ready, list: false, argumentHelp: "Use percent: with a volume from 0 to 100, or step: 1 or step: -1 to raise or lower it.", argumentType: VolumeOptions)
        if not ready or entries.prefix == .Line or (entries.prefix == .None and entries.query.isEmpty())
        {
            return
        }

        for rate in Viewer.PlaybackRates
        {
            let title = Format.toString("% · %", local.ui_OptionSpeed, Viewer.playbackRateText(rate))
            entries.addOptionInvocation(FilmCommands.Speed, "rate", Format.toString("%{f2}", rate), title, .PlaybackSpeed, checked: rate == .playbackRate)
        }

        for percent in [0_u32, 25, 50, 75, 100]
        {
            let title = Format.toString("% · %", appStrings().ui_Volume, Viewer.zoomText(percent))
            entries.addOptionInvocation(FilmCommands.Volume,
                                        "percent",
                                        Format.toString("%", percent),
                                        title,
                                        .Volume,
                                        checked: cast(u32, Math.round(.volume * 100)) == percent)
        }

        for index in .video.audioTrackCount()
        {
            let track = unwrap .video.audioTrack(index)
            let title = Format.toString("% · %", local.ui_OptionAudio, audioTrackTitle(index, track))
            entries.addOptionInvocation(FilmCommands.Audio, "track", Format.toString("%", index + 1), title, .AudioTracks, checked: index == .audioTrackIndex)
        }

        let programs = .playablePrograms()
        if programs.count > 1
        {
            for program in programs
            {
                entries.addOptionInvocation(FilmCommands.Program, "program", Format.toString("%", program.number), programTitle(program.number), .Rows, checked: program.number == .video.programNumber())
            }
        }

        entries.addInvocation(FilmCommands.Subtitle, ["source: Off"], Format.toString("% · %", local.ui_OptionSubtitles, local.ui_SubtitleOff), .Wrap, checked: .subtitleSource == .Off)
        for index in .embeddedSubtitleCount()
        {
            let token = Format.toString("track: %", index + 1)
            let title = Format.toString("% · %", local.ui_OptionSubtitles, subtitleTrackTitle(index, .embeddedSubtitleTags(index).name))
            entries.addInvocation(FilmCommands.Subtitle,
                                  ["source: Embedded", token.toString()],
                                  title,
                                  .Wrap,
                                  checked: .subtitleSource == .Embedded and index == .subtitleTrackIndex)
        }

        for track, index in .subtitleOverlay.sidecars
        {
            let token = Format.toString("track: %", index + 1)
            let title = Format.toString("% · %", local.ui_OptionSubtitles, subtitleTrackTitle(cast(u32, index), track.displayName()))
            entries.addInvocation(FilmCommands.Subtitle,
                                  ["source: Sidecar", token.toString()],
                                  title,
                                  .Wrap,
                                  checked: .subtitleSource == .Sidecar and index == .subtitleTrackIndex)
        }
    }
}
