#global internal
#global namespace Viewers.Film

using Core, Gui

namespace FilmCommands
{
    const Speed    = "scope.video.setSpeed"
    const Audio    = "scope.video.selectAudioTrack"
    const Subtitle = "scope.video.selectSubtitle"
}

private struct SpeedOptions { rate: f64 }
private struct AudioOptions { track: u32 }
private struct SubtitleOptions { source: SubtitleSource; track: u32 }

impl Panel
{
    mtd setNamedSpeed(arguments: [..] const string)
    {
        var options: SpeedOptions
        discard catch CommandLine.parse(ref options, arguments) { return; }
        if Slice.contains(Viewer.PlaybackRates, options.rate)
        {
            .setPlaybackRate(options.rate)
        }
    }

    mtd selectNamedAudioTrack(arguments: [..] const string)
    {
        var options: AudioOptions
        discard catch CommandLine.parse(ref options, arguments) { return; }
        if options.track and options.track <= .video.audioTrackCount()
        {
            catch .selectAudioTrack(options.track - 1) as error { .services.failed(me, Viewer.failureText(error)) }
        }
    }

    mtd selectNamedSubtitle(arguments: [..] const string)
    {
        var options: SubtitleOptions
        let parsed = catch CommandLine.parse(ref options, arguments) { return; }
        if not parsed.isSet.source
        {
            return
        }

        let index = options.track - (options.track ? 1 : 0)
        switch #complete options.source
        {
        case .Off:
            .selectSubtitle(.Off)

        case .Embedded:
            if options.track and index < .video.subtitleTrackCount()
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

    mtd describeTrackCommands(entries: *Viewer.LensEntries)
    {
        let local = texts()
        let ready = .playButton.isEnabled()
        entries.addArgumentCommand(FilmCommands.Speed, local.cmd_Speed, .PlaybackSpeed, func|view = me|(args) { view.setNamedSpeed(args) }, disabled: not ready, list: false)
        entries.addArgumentCommand(FilmCommands.Audio, local.cmd_AudioTrack, .AudioTracks, func|view = me|(args) { view.selectNamedAudioTrack(args) }, disabled: not ready, list: false)
        entries.addArgumentCommand(FilmCommands.Subtitle, local.cmd_Subtitles, .Wrap, func|view = me|(args) { view.selectNamedSubtitle(args) }, disabled: not ready, list: false)
        if not ready or entries.prefix == .Line or (entries.prefix == .None and entries.query.isEmpty())
        {
            return
        }

        for rate in Viewer.PlaybackRates
        {
            let title = Format.toString("% · %", local.ui_OptionSpeed, Viewer.playbackRateText(rate))
            entries.addOptionInvocation(FilmCommands.Speed, "rate", Format.toString("%{f2}", rate), title, .PlaybackSpeed, checked: rate == .playbackRate)
        }

        for index in .video.audioTrackCount()
        {
            let track = unwrap .video.audioTrack(index)
            let title = Format.toString("% · %", local.ui_OptionAudio, audioTrackTitle(index, track))
            entries.addOptionInvocation(FilmCommands.Audio, "track", Format.toString("%", index + 1), title, .AudioTracks, checked: index == .audioTrackIndex)
        }

        entries.addInvocation(FilmCommands.Subtitle, ["--source=Off"], Format.toString("% · %", local.ui_OptionSubtitles, local.ui_SubtitleOff), .Wrap, checked: .subtitleSource == .Off)
        for index in .video.subtitleTrackCount()
        {
            let track = unwrap .video.subtitleTrack(index)
            let token = Format.toString("--track=%", index + 1)
            let title = Format.toString("% · %", local.ui_OptionSubtitles, subtitleTrackTitle(index, track))
            entries.addInvocation(FilmCommands.Subtitle, ["--source=Embedded", token.toString()], title, .Wrap,
                                  checked: .subtitleSource == .Embedded and index == .subtitleTrackIndex)
        }

        for track, index in .subtitleOverlay.sidecars
        {
            let token = Format.toString("--track=%", index + 1)
            let title = Format.toString("% · %", local.ui_OptionSubtitles, subtitleTrackTitle(cast(u32, index), track))
            entries.addInvocation(FilmCommands.Subtitle, ["--source=Sidecar", token.toString()], title, .Wrap,
                                  checked: .subtitleSource == .Sidecar and index == .subtitleTrackIndex)
        }
    }
}
