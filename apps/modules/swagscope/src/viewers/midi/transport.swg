#global internal
#global namespace Viewers.Midi

using Core, Gui, Audio

const MuteTrack = "scope.midi.muteTrack"
const SoloTrack = "scope.midi.soloTrack"

private
{
    const CommandWidth = 480.0     // Holds every part, the slider and the tempo included.
    const TimeWidth    = 116.0
    const TempoWidth   = 76.0
    const SeekStep     = 10.0_f64
}

private struct TrackOptions
{
    track:   u32
    enabled: bool
}

// The controls of playback, in the floating bar of the viewer.
struct Transport
{
    late
    {
        commands:       *Wnd
        playButton:     *IconButton
        stopButton:     *IconButton
        timeLabel:      *Label
        tempoLabel:     *Label
        volumeControl:  *Viewer.VolumeControl
        playModeButton: *Viewer.PlaybackButton
    }

    timer: maybe *Timer     // Runs while the score plays.
}

// Returns the command a key gives playback, or an empty string. The plain arrows and Home already
// move through the roll, so the ones of playback take Control.
func transportCommand(evt: *const KeyEvent)->string
{
    if evt.modifiers == .None
    {
        switch evt.key
        {
        case .Space, .MediaPlayPause: return "scope.midi.playPause"
        case .MediaStop:              return "scope.midi.stop"
        case .M, .VolumeMute:         return "scope.midi.mute"
        default:                      break
        }
    }
    else if evt.modifiers == .Control
    {
        switch evt.key
        {
        case .Left:  return "scope.midi.seekBackward"
        case .Right: return "scope.midi.seekForward"
        case .Up:    return "scope.midi.volumeUp"
        case .Down:  return "scope.midi.volumeDown"
        case .Home:  return "scope.midi.goToBeginning"
        case .G:     return "scope.midi.goToTime"
        default:     break
        }
    }

    return ""
}

impl Panel
{
    // Reports whether the score can be played, aloud or silently.
    mtd canPlay()->bool => .hasRoll() and .playback.isReady

    mtd togglePlayback()
    {
        if not .canPlay()
        {
            return
        }

        if .playback.isPlaying
        {
            .playback.pause()
        }
        else
        {
            .playback.play()
            if .roll.playhead.isFollowed
            {
                .showPosition(reveal: true)
            }
        }

        .refreshTransport()
    }

    mtd stopPlayback()
        where ends any Voice
    {
        if .canPlay()
        {
            .playback.stop()
            .refreshTransport()
        }
    }

    // Moves playback to `seconds`, within the score, and shows the place in the roll.
    mtd jumpTo(seconds: f64)
    {
        if .canPlay()
        {
            .playback.seek(seconds)
            .showPosition(reveal: true)
            .refreshTransport()
        }
    }

    mtd canGoToBeginning()->bool => .canPlay() and .playback.position() > 0

    mtd stepVolume(direction: s32)
    {
        if .transport.volumeControl.canStep(direction)
        {
            .setVolume(.playback.volume + cast(f32, direction) * Viewer.VolumeStep)
        }
    }

    // Sets the playback volume, from 0 to 1.
    mtd setVolume(volume: f32)
    {
        .playback.setVolume(volume)
        .transport.volumeControl.showVolume(.playback.volume)
    }

    mtd setMuted(muted: bool)
    {
        .playback.setMuted(muted)
        .refreshTransport()
    }

    // Turns the page of the roll with the play head, or leaves the view where it is; the choice is
    // remembered.
    mtd setFollowed(isFollowed: bool)
    {
        g_ViewerSettings.followPlayback = isFollowed
        if .hasRoll()
        {
            .roll.playhead.isFollowed = isFollowed
            .showPosition(reveal: isFollowed and .playback.isPlaying)
        }
    }

    // Applies what the play mode of the window calls for once the score has been played through.
    mtd finishPlayback()
        where ends any Voice
    {
        let continuation = .services.finished(me)
        .stopPlayback()
        if continuation == .Replay
        {
            .togglePlayback()
        }
    }

    // Lets the timer move the play head, the clock and the tempo.
    mtd tickPlayback()
    {
        if .playback.hasEnded()
        {
            .finishPlayback()
            return
        }

        .showPosition()
    }

    // Shows a state of playback that a command has changed.
    mtd refreshTransport()
    {
        let isPlaying = .playback.isPlaying
        let icon      = isPlaying ? ThemeIcons.Pause : ThemeIcons.Play
        let iconSize  = themeActionIconSize(.themeMetrics())
        let strings   = appStrings()
        with .transport
        {
            if .playButton.icon.index != cast(s32, icon)
            {
                .playButton.setIcon(me.theme().icon(icon, iconSize))
            }

            .playButton.enable(me.canPlay())
            .playButton.toolTip = isPlaying ? strings.cmd_Pause : strings.cmd_Play
            if isPlaying and not me.playback.voice
            {
                .playButton.toolTip = texts().ui_SilentPlayback
            }
            else if me.hasRoll() and not me.playback.isReady
            {
                .playButton.toolTip = texts().ui_NotPlayable
            }

            .stopButton.enable(isPlaying or me.canGoToBeginning())
            .stopButton.toolTip = strings.cmd_Stop
            .volumeControl.setReady(me.canPlay())
            .volumeControl.showMuted(me.playback.isMuted)

            if isPlaying and not .timer
            {
                .timer = me.addTimer(33_ms)
            }
            else if not isPlaying
            {
                me.stopTimer(ref .timer)
            }
        }

        .showPosition()
    }

    // Shows where playback stands: the play head, the clock and the tempo in force. It runs thirty
    // times a second, so each part changes only when it reads differently.
    mtd showPosition(reveal = false)
    {
        if not .canPlay()
        {
            return
        }

        let seconds = .playback.position()
        if not .roll.playhead.isScrubbing
        {
            let isAtRest = not .playback.isPlaying and seconds == 0
            .roll.setPlayhead(isAtRest ? -1 : .roll.document.tickAtSeconds(seconds), reveal)
        }

        let time = Viewer.timeRangeText(seconds, .playback.duration)
        if .transport.timeLabel.text() != time
        {
            .transport.timeLabel.setText(time)
        }

        let bpm   = Math.round(.roll.document.beatsPerMinuteAt(seconds))
        let tempo = bpm > 0 ? Format.toString(texts().ui_BeatsPerMinute, cast(u64, bpm)) : String{}
        if .transport.tempoLabel.text() != tempo
        {
            .transport.tempoLabel.setText(tempo)
        }
    }

    // Builds the bar. Its buttons wait for a score that can be played.
    mtd createTransport(host: Viewer.Host)
    {
        with .transport
        {
            .commands      = host.createCommandGroup(CommandWidth)
            .volumeControl = Viewer.VolumeControl.create(.commands,
                                                         func|view = me|() { view.sendCommandEvent("scope.midi.mute") },
                                                         func|view = me|(volume) { view.setVolume(volume) },
                                                         func|view = me|(step) { view.sendCommandEvent(step > 0 ? "scope.midi.volumeUp" : "scope.midi.volumeDown") })
            .volumeControl.dockStyle  = .Right
            .volumeControl.margin.x   = me.themeMetrics().action_Gap
            .playModeButton           = Viewer.PlaybackButton.create(.commands, me, me.services.playback)
            .playModeButton.dockStyle = .Right

            .playButton = Viewer.createActionButton(.commands, .Play)
            .playButton.dockStyle  = .Left
            .playButton.sigPressed += func|view = me|(_) { view.sendCommandEvent("scope.midi.playPause") }

            .stopButton = Viewer.createActionButton(.commands, .Stop)
            .stopButton.dockStyle  = .Left
            .stopButton.sigPressed += func|view = me|(_) { view.sendCommandEvent("scope.midi.stop") }

            .timeLabel  = me.createReading(.commands, TimeWidth)
            .tempoLabel = me.createReading(.commands, TempoWidth)
            .commands.hookOnEvent = func|view = me|(_, evt)->bool
            {
                if evt is ResizeEvent
                {
                    view.fitTransport()
                }

                return false
            }
        }

        .refreshTransport()
    }

    private mtd createReading(parent: *Wnd, width: f32)->*Label
    {
        with let result = Label.create(parent, "", {0, 0, width, 36}, null, .SecondaryText)
        {
            .dockStyle = .Left
            .margin.x  = 12
            .style.setFont(me.theme().createDefaultFontFs(12), .Regular)
            .setTextAlignment(.Left, .OpticalCenter)
        }

        return result
    }

    // Gives up the tempo, then the volume slider, then the clock, in a bar too narrow for them.
    private mtd fitTransport()
    {
        let metrics = .themeMetrics()
        let width   = .transport.commands.position.width
        let action  = themeActionButtonSize(metrics)
        let buttons = 4 * action + 2 * metrics.action_Gap
        let clock   = buttons + TimeWidth + .transport.timeLabel.margin.x
        let slider  = clock + Viewer.VolumeControl.fullWidth(metrics) - action
        .transport.timeLabel.show(width >= clock)
        .transport.tempoLabel.show(width >= slider + TempoWidth + .transport.tempoLabel.margin.x)
        .transport.volumeControl.fitRow()
    }

    // Opens the prompt for a time, without a change to whether the score plays.
    mtd promptGoToTime()
        where ends any Surface
    {
        if .surface and .canPlay()
        {
            discard .createTimeDialog().doModal()
        }
    }

    mtd createTimeDialog()->*EditDlg
        where ends any Surface
    {
        let strings = Sound.texts()
        return Viewer.createTimeDialog(me, .playback.position(), .playback.duration, strings.cmd_GoToTime, strings.ui_TimeHelp, texts().ui_TimeError, strings.ui_Go, func(view, target) { view.jumpTo(target) })
    }

    mtd describeTransportCommands(entries: *Viewer.LensEntries)
        where entries.invoke keeps me
        where entries.positionInvoke keeps me
    {
        let strings = appStrings()
        let sounds  = Sound.texts()
        let ready   = .canPlay()
        let seconds = .playback.position()

        entries.addPositionCommand("scope.midi.goToTime",
                                   sounds.cmd_GoToTime,
                                   .GoTo,
                                   func|view = me|(position)
                                   {
                                       if not position.count
                                       {
                                           view.promptGoToTime()
                                           return
                                       }

                                       let target = Viewer.parseTimeAddress(position, view.playback.position(), view.playback.duration)
                                       if target >= 0
                                       {
                                           view.jumpTo(target)
                                       }
                                   },
                                   disabled: not ready,
                                   defaultKey: {.Control, .G})

        // `:` and an instant, or a displacement in seconds, go there.
        if entries.prefix == .Line
        {
            let target = ready ? Viewer.parseTimeAddress(entries.query.toString(), seconds, .playback.duration) : -1
            if target >= 0
            {
                entries.addOptionInvocation("scope.midi.goToTime", "position", entries.query, Viewer.timeJumpText(target, entries.query), .GoTo)
                return
            }
        }

        let isPlaying = .playback.isPlaying
        entries.add(isPlaying ? strings.cmd_Pause : strings.cmd_Play, isPlaying ? .Pause : .Play, func|view = me|() { view.togglePlayback() }, disabled: not ready, defaultKey: {.None, .Space}, bindId: "scope.midi.playPause")
        entries.add(strings.cmd_Stop, .Stop, func|view = me|() { view.stopPlayback() }, disabled: not isPlaying and not .canGoToBeginning(), bindId: "scope.midi.stop")
        entries.add(strings.cmd_SeekBackward, .SeekBackward, func|view = me|() { view.jumpTo(view.playback.position() - SeekStep) }, disabled: not ready, defaultKey: {.Control, .Left}, bindId: "scope.midi.seekBackward")
        entries.add(strings.cmd_SeekForward, .SeekForward, func|view = me|() { view.jumpTo(view.playback.position() + SeekStep) }, disabled: not ready, defaultKey: {.Control, .Right}, bindId: "scope.midi.seekForward")
        entries.add(sounds.cmd_GoToBeginning, .GoTo, func|view = me|() { view.jumpTo(0) }, disabled: not .canGoToBeginning(), defaultKey: {.Control, .Home}, bindId: "scope.midi.goToBeginning")
        entries.add(strings.cmd_Mute, .VolumeMute, func|view = me|() { view.setMuted(not view.playback.isMuted) }, checked: .playback.isMuted, disabled: not ready, defaultKey: {.None, .M}, bindId: "scope.midi.mute")
        entries.add(sounds.cmd_VolumeUp, .Volume, func|view = me|() { view.stepVolume(1) }, disabled: not .transport.volumeControl.canStep(1), defaultKey: {.Control, .Up}, bindId: "scope.midi.volumeUp")
        entries.add(sounds.cmd_VolumeDown, .Volume, func|view = me|() { view.stepVolume(-1) }, disabled: not .transport.volumeControl.canStep(-1), defaultKey: {.Control, .Down}, bindId: "scope.midi.volumeDown")
        entries.add(texts().cmd_FollowPlayback, .GoTo, func|view = me|() { view.setFollowed(not g_ViewerSettings.followPlayback) }, checked: g_ViewerSettings.followPlayback, bindId: "scope.midi.follow")
        entries.add(strings.cmd_PlayMode, .RepeatAll, func|view = me|() { view.transport.playModeButton.showOptions() }, bindId: "scope.midi.playMode")
        .describeMixCommands(entries)
    }

    private mtd describeMixCommands(entries: *Viewer.LensEntries)
    {
        const TrackHelp = "Use track: with a one-based number, and optionally enabled: true or false. Without enabled: the state is toggled."
        let ready = .canPlay()
        entries.addArgumentCommand(MuteTrack, texts().cmd_MuteTrack, .VolumeMute, func|view = me|(args) { view.changeMix(args, isSolo: false) }, disabled: not ready, list: false, argumentHelp: TrackHelp, argumentType: TrackOptions)
        entries.addArgumentCommand(SoloTrack, texts().cmd_SoloTrack, .Volume, func|view = me|(args) { view.changeMix(args, isSolo: true) }, disabled: not ready, list: false, argumentHelp: TrackHelp, argumentType: TrackOptions)
        entries.add(texts().cmd_HearAllTracks, .AudioTracks, func|view = me|() { view.resetMix() }, disabled: not ready or not .roll.mix.isChanged(), bindId: "scope.midi.hearAllTracks")
        if not ready or (entries.query.isEmpty() and entries.prefix == .None)
        {
            return
        }

        for ref lane in .roll.lanes
        {
            let name   = .roll.trackName(lane.track)
            let number = Format.toString("%", lane.track + 1)
            entries.addOptionInvocation(MuteTrack, "track", number, Format.toString("% · %", texts().cmd_MuteTrack, name), .VolumeMute, checked: .roll.mix.isMuted(lane.track))
            entries.addOptionInvocation(SoloTrack, "track", number, Format.toString("% · %", texts().cmd_SoloTrack, name), .Volume, checked: .roll.mix.isSoloed(lane.track))
        }
    }

    // Mutes or soloes the track `arguments` name, as they say or else the other way round.
    private mtd changeMix(arguments: [..] const string, isSolo: bool)
    {
        var options: TrackOptions
        let parsed = catch Commands.parse(ref options, arguments)
        {
            return
        }
        if not .canPlay() or not options.track or options.track > .roll.document.tracks.count
        {
            return
        }

        let state = isSolo ? ref .roll.mix.soloed[options.track - 1] : ref .roll.mix.muted[options.track - 1]
        deref state = parsed.isSet(ref options.enabled) ? options.enabled : not deref state
        .applyMix()
    }

    private mtd resetMix()
    {
        if .canPlay()
        {
            .roll.mix.reset()
            .applyMix()
        }
    }

    private mtd applyMix()
    {
        let audible = .roll.mix.audibleTracks()
        .playback.player.setAudibleGroups(audible.toSlice())
        .roll.invalidate()
    }

    // Offers what is heard and how the view follows it.
    mtd describePlaybackOptions(page: *OptionSheet.Page)
    {
        if not .canPlay()
        {
            return
        }

        let strings = texts()
        let size    = themeRowIconSize(.themeMetrics())
        page.addLink(strings.ui_MutedTracks,
                     trackStateText(.roll.mix.muted.toSlice()),
                     func|view = me|(tracks) { view.describeMix(tracks, isSolo: false) },
                     icon: .theme().icon(.VolumeMute, size))
        page.addLink(strings.ui_SoloedTracks,
                     trackStateText(.roll.mix.soloed.toSlice()),
                     func|view = me|(tracks) { view.describeMix(tracks, isSolo: true) },
                     icon: .theme().icon(.Volume, size))
        .transport.volumeControl.addOptionRows(page)
        page.addToggle(strings.cmd_FollowPlayback,
                       g_ViewerSettings.followPlayback,
                       func|view = me|(_) { view.sendCommandEvent("scope.midi.follow") },
                       icon: .theme().icon(.GoTo, size))
    }

    private mtd describeMix(page: *OptionSheet.Page, isSolo: bool)
    {
        for ref lane in .roll.lanes
        {
            let track = lane.track
            page.addToggle(.roll.trackName(track), isSolo ? .roll.mix.isSoloed(track) : .roll.mix.isMuted(track), func|view = me, track, isSolo|(isOn)
            {
                view.sendCommand!{TrackOptions}(isSolo ? SoloTrack : MuteTrack, {track: track + 1, enabled: isOn})
            })
        }
    }
}

// Says how many tracks are in a state, or that none is.
private func trackStateText(states: [..] const bool)->String
{
    var count = 0_u64
    for state in states where state
    {
        count += 1
    }

    return count ? trackCountText(count) : String.from(texts().ui_None)
}
