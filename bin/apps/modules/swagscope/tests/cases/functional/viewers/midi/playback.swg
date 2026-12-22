#global private

using Core, Gui, Viewers

private func midiFile(format, division: u16, first: [..] const u8, second: maybe [..] const u8 = null, third: maybe [..] const u8 = null)->String
{
    let trackCount = 1 + (second ? 1 : 0) + (third ? 1 : 0)
    var bytes: Array!{u8}
    bytes.add(cast([..] const u8, "MThd"))
    bytes.add([0_u8, 0, 0, 6, 0, cast(u8, format), 0, cast(u8, trackCount), cast(u8, division >> 8), cast(u8, division & 0xFF)])
    for track in trackCount
    {
        let events = track == 0 ? first : (track == 1 ? second : third) orelse first
        bytes.add(cast([..] const u8, "MTrk"))
        bytes.add([0_u8, 0, cast(u8, events.count >> 8), cast(u8, events.count & 0xFF)])
        bytes.add(events)
    }

    let fileName = Testing.tempFilePath("scope-midi-playback-", ".mid")
    expect File.writeAllBytes(fileName, bytes.toSlice())
    return fileName
}

// 120 beats per minute for two beats of 100 ticks, then 60: the second beat pair takes two seconds.
// A flute plays A4 over the first half and its octave over the second one.
const TempoTrack: [19] u8 = [0x00_u8, 0xFF, 0x51, 0x03, 0x07, 0xA1, 0x20, 0x81, 0x48, 0xFF, 0x51, 0x03, 0x0F, 0x42, 0x40, 0x00,
                             0xFF, 0x2F, 0x00]
const FluteTrack: [25] u8 = [0x00_u8, 0xC0, 0x49, 0x00, 0x90, 0x45, 0x64, 0x81, 0x48, 0x80, 0x45, 0x00, 0x00, 0x90, 0x51, 0x64,
                             0x81, 0x48, 0x80, 0x51, 0x00, 0x00, 0xFF, 0x2F, 0x00]
const SecondTrack: [16] u8 = [0x00_u8, 0xC1, 0x10, 0x00, 0x91, 0x30, 0x64, 0x83, 0x10, 0x81, 0x30, 0x00, 0x00, 0xFF, 0x2F, 0x00]

func openScore(host: *Testing.HeadlessHost, fileName: string)->{window: *ViewerWindow, view: *Midi.Panel}
{
    let window = framedViewerWindow(host, fileName, false)
    let view   = assume cast(*Midi.Panel, window.currentView)
    completeViewerBackgroundLoad(host, ref view.load)
    host.finishAnimations()
    view.roll.refreshLayout()
    return {window, view}
}

// Returns the pitch of the left channel from the times it crosses zero upward.
func renderedHertz(player: *Audio.Midi.SequencePlayer, seconds: f64)->f64
{
    var samples: [2 * 8820] s16
    let source:  Audio.ISampleSource = player
    source.readFrames(cast(u64, seconds * 44_100), samples)
    var first, last, count: u64
    for frame in 1 until samples.count / 2 where samples[frame * 2 - 2] < 0 and samples[frame * 2] >= 0
    {
        first = count ? first : frame
        last  = frame
        count += 1
    }

    return count > 1 ? cast(f64, count - 1) * 44_100 / cast(f64, last - first) : 0
}

// Ticks and seconds are one map through a tempo change, and the messages carry their time on it.
#test
{
    let fileName = midiFile(1, 100, TempoTrack, FluteTrack)
    defer discard catch File.delete(fileName)
    let score = expect Midi.loadDocument(fileName)
    Swag.require(score.isPlayable and score.durationSeconds == 3)
    for pair in [{tick: 0.0_f64, seconds: 0.0_f64}, {tick: 100, seconds: 0.5}, {tick: 200, seconds: 1}, {tick: 250, seconds: 1.5}, {tick: 400, seconds: 3}]
    {
        Swag.require(Math.isEqualEpsilon(score.secondsAtTick(pair.tick), pair.seconds, 1e-9))
        Swag.require(Math.isEqualEpsilon(score.tickAtSeconds(pair.seconds), pair.tick, 1e-6))
    }

    Swag.require(Math.isEqualEpsilon(score.beatsPerMinuteAt(0.9), 120, 1e-6) and
                 Math.isEqualEpsilon(score.beatsPerMinuteAt(1.1), 60, 1e-6))
    Swag.require(score.performance.count == 5)
    let times = [0.0_f64, 0, 1, 1, 3]
    for event, index in score.performance
    {
        Swag.require(Math.isEqualEpsilon(event.seconds, times[index], 1e-9) and event.group == 1)
    }

    Swag.require((expect Midi.readDocument(fileName, keepsPerformance: false)).performance.isEmpty())
}

// The tracks of a format 2 file are independent pieces, so only a single one can be played; a score
// on film frames has a time and no tempo.
#test
{
    for count in [1_u64, 2]
    {
        let fileName = count == 1 ? midiFile(2, 100, FluteTrack) : midiFile(2, 100, FluteTrack, SecondTrack)
        defer discard catch File.delete(fileName)
        Swag.require((expect Midi.loadDocument(fileName)).isPlayable == (count == 1))
    }

    let fileName = midiFile(1, 0xE728, FluteTrack)
    defer discard catch File.delete(fileName)
    let film = expect Midi.loadDocument(fileName)
    Swag.require(film.isPlayable and film.beatsPerMinuteAt(0) == 0)
    Swag.require(Math.isEqualEpsilon(film.tickAtSeconds(0.2), 200, 1e-6))
}

#test
{
    var mix: Midi.TrackMix
    mix.resize(3)
    Swag.require(mix.isAudible(0) and not mix.isChanged())
    mix.muted[0] = true
    Swag.require(not mix.isAudible(0) and mix.isAudible(1) and mix.isChanged())
    mix.soloed[1] = true
    let audible = mix.audibleTracks()
    Swag.require(not audible[0] and audible[1] and not audible[2])
    Swag.require(not mix.isAudible(2))
    mix.muted[1] = true
    Swag.require(not mix.isAudible(1))
    mix.reset()
    Swag.require(mix.muted.count == 3 and mix.isAudible(2) and not mix.isChanged())
}

// The score reaches the synthesizer at its tempo, and an output voice keeps the position.
#test
{
    expect Audio.createNoSoundEngine()
    defer Audio.destroyEngine()
    let fileName = midiFile(1, 100, TempoTrack, FluteTrack)
    defer discard catch File.delete(fileName)
    var score = expect Midi.loadDocument(fileName)
    var playback: Midi.ScorePlayback
    defer playback.disconnect()
    playback.load(ref score)
    Swag.require(playback.isReady and score.performance.isEmpty())
    Swag.require(Math.abs(renderedHertz(ref playback.player, 0.5) - 440) < 5)
    Swag.require(Math.abs(renderedHertz(ref playback.player, 2.5) - 880) < 9)

    playback.seek(1.5)
    playback.setVolume(0.25)
    playback.connect(acceptsNoSound: true)
    let voice = unwrap playback.voice
    Swag.require(voice.playbackPositionSeconds() == 1.5 and expect voice.volume() == 0.25)
    playback.play()
    Swag.require(playback.isPlaying and voice.isPlaying() and playback.position() == 1.5)
    playback.setMuted(true)
    Swag.require(expect voice.volume() == 0)
    playback.pause()
    Swag.require(not voice.isPlaying() and playback.position() == 1.5)

    // The last notes ring past the end of the score, where the position stays.
    playback.play()
    playback.seek(3)
    Swag.require(playback.position() == 3 and not playback.hasEnded())
    expect voice.seekSampleFrame(playback.sound.sampleFrameCount())
    Swag.require(playback.hasEnded() and playback.position() == 3)
    playback.stop()
    Swag.require(playback.position() == 0 and not playback.isPlaying and voice.playbackSampleFrame() == 0)
}

// Without an output the score plays against a clock: every transport command, its key and the play
// head work the same.
#test
{
    let fileName = midiFile(1, 100, TempoTrack, FluteTrack)
    defer discard catch File.delete(fileName)
    var host: Testing.HeadlessHost
    let opened = openScore(ref host, fileName)
    let view   = opened.view
    let roll   = view.roll
    let bar    = ref view.transport
    Swag.require(bar.playButton.isEnabled() and
                 not bar.stopButton.isEnabled() and
                 bar.volumeControl.muteButton.isEnabled())
    Swag.require(bar.timeLabel.text() == "0:00 / 0:03" and bar.tempoLabel.text() == "120 BPM", bar.timeLabel.text())
    Swag.require(roll.playheadRect().isEmpty())

    opened.window.viewerFocusTarget()?.setFocus()
    host.keyPress(.Space)
    Swag.require(view.playback.isPlaying and view.playback.voice == null and bar.timer != null)
    Swag.require(bar.playButton.icon.index == cast(s32, ThemeIcons.Pause) and bar.stopButton.isEnabled())
    Swag.require(bar.playButton.toolTip == Midi.texts().ui_SilentPlayback)

    // Two seconds later, the clock, the tempo and the play head have moved.
    view.playback.origin = 2
    view.tickPlayback()
    Swag.require(bar.timeLabel.text() == "0:02 / 0:03" and bar.tempoLabel.text() == "60 BPM")
    let line = roll.playheadRect()
    Swag.require(roll.playhead.tick >= 300 and roll.playhead.tick < 400)
    Swag.require(Math.abs(cast(f64, line.x) - (roll.xAtTick(roll.playhead.tick) - roll.scrollPos.x)) <= 1)

    host.keyPress(.Space)
    Swag.require(not view.playback.isPlaying and bar.timer == null and view.playback.position() >= 2)
    host.keyPress(.Home, .Control)
    Swag.require(view.playback.position() == 0 and roll.playheadRect().isEmpty())
    host.keyPress(.Right, .Control)
    Swag.require(view.playback.position() == 3)
    host.keyPress(.Left, .Control)
    Swag.require(view.playback.position() == 0)
    view.sendCommandEvent("scope.midi.goToTime", ["--position=0:01"])
    Swag.require(view.playback.position() == 1 and roll.playhead.tick == 200)
    scope
    {
        let dialog = view.createTimeDialog()
        defer dialog.surface!.destroy()
        dialog.setText("0:09")
        Swag.require(not dialog.validateResult!(dialog, Dialog.BtnOk) and view.playback.position() == 1)
        dialog.setText("+1")
        Swag.require(dialog.validateResult(dialog, Dialog.BtnOk) and view.playback.position() == 2)
    }

    opened.window.viewerFocusTarget()?.setFocus()
    host.keyPress(.M)
    Swag.require(view.playback.isMuted and bar.volumeControl.muteButton.isChecked)
    host.clickWnd(bar.volumeControl.muteButton)
    Swag.require(not view.playback.isMuted and not bar.volumeControl.muteButton.isChecked)
    host.keyPress(.Down, .Control)
    Swag.require(Math.isEqualEpsilon(view.playback.volume, 1 - Viewer.VolumeStep, 0.001))
    host.keyPress(.Up, .Control)
    Swag.require(view.playback.volume == 1 and not bar.volumeControl.canStep(1))

    host.clickWnd(bar.playButton)
    Swag.require(view.playback.isPlaying)
    host.clickWnd(bar.stopButton)
    Swag.require(not view.playback.isPlaying and view.playback.position() == 0 and not bar.stopButton.isEnabled())
}

// The end of the score stops and rewinds it, or plays it again as the play mode asks; a hidden
// score pauses.
#test
{
    let fileName = midiFile(1, 100, TempoTrack, FluteTrack)
    defer discard catch File.delete(fileName)
    var host: Testing.HeadlessHost
    let view  = openScore(ref host, fileName).view
    let api   = view.services.playback
    let saved = api.settings(view)
    defer api.writeSettings!(view, saved)
    for mode in [Viewer.PlayMode.Once, .Repeat]
    {
        api.writeSettings!(view, {mode: mode})
        view.togglePlayback()
        view.playback.origin = 3
        view.tickPlayback()
        Swag.require(view.playback.isPlaying == (mode == .Repeat) and view.playback.position() < 1)
    }

    view.hide()
    Swag.require(not view.playback.isPlaying and view.transport.timer == null)
}

// A press on the time moves the play head with the pointer, and the release moves playback there.
// A press on a note still selects it.
#test
{
    let fileName = midiFile(1, 100, TempoTrack, FluteTrack)
    defer discard catch File.delete(fileName)
    var host: Testing.HeadlessHost
    let view = openScore(ref host, fileName).view
    let roll = view.roll

    func pointAt(roll: *Midi.RollView, tick: f64, y: f32)->Math.Point
    {
        return roll.localToSurface(Math.Point{cast(f32, roll.xAtTick(tick)) - roll.scrollPos.x, y})
    }

    let laneY = roll.laneRect(0).y + 3
    host.mouseDown(pointAt(roll, 100, laneY))
    Swag.require(roll.playhead.isScrubbing and Math.isEqualEpsilon(roll.playhead.tick, 100, 1))
    Swag.require(view.playback.position() == 0)
    host.moveMouse(pointAt(roll, 300, laneY))
    Swag.require(Math.isEqualEpsilon(roll.playhead.tick, 300, 1))
    host.mouseUp(pointAt(roll, 300, laneY))
    Swag.require(not roll.playhead.isScrubbing and Math.isEqualEpsilon(view.playback.position(), 2, 0.02))
    Swag.require(not view.playback.isPlaying)

    // The names of the tracks are not a time.
    host.click(roll.localToSurface(Math.Point{40, laneY}))
    Swag.require(Math.isEqualEpsilon(view.playback.position(), 2, 0.02))

    roll.setMode(.Pitches)
    let bounds = roll.noteBounds(ref roll.document.notes[0])
    host.click(roll.localToSurface(Math.Point{bounds.x + 4 - roll.scrollPos.x, bounds.y + bounds.height * 0.5 - roll.scrollPos.y}))
    Swag.require(roll.selectedNote == 0 and Math.isEqualEpsilon(view.playback.position(), 2, 0.02))
    host.click(pointAt(roll, 200, roll.plotTop - 10))
    Swag.require(Math.isEqualEpsilon(view.playback.position(), 1, 0.02))
}

// The view turns its page with a followed play head, and leaves a reader who scrolled away alone.
#test
{
    let saved = Midi.g_ViewerSettings
    defer Midi.g_ViewerSettings = saved
    let fileName = midiFile(1, 100, TempoTrack, FluteTrack)
    defer discard catch File.delete(fileName)
    var host: Testing.HeadlessHost
    let view = openScore(ref host, fileName).view
    let roll = view.roll
    view.setFollowed(true)
    roll.applyZoom(16)
    host.root.applyLayout()
    roll.scroll.setScrollPos(0, 0)
    Swag.require(roll.timelineWidth > 3 * roll.clientRect().width)

    roll.setPlayhead(1)
    let page = roll.clientRect().width - roll.plotLeft()
    let next = cast(f64, page + 20) / cast(f64, roll.pixelsPerTick)
    roll.setPlayhead(next)
    Swag.require(roll.scrollPos.x > page * 0.5 and not roll.playheadRect().isEmpty())

    roll.scroll.setScrollPos(0, 0)
    roll.setPlayhead(next + 1)
    Swag.require(roll.scrollPos.x == 0)
    roll.setPlayhead(next + 1, reveal: true)
    Swag.require(roll.scrollPos.x > 0)

    view.sendCommandEvent("scope.midi.follow")
    Swag.require(not Midi.g_ViewerSettings.followPlayback and not roll.playhead.isFollowed)
    let resting = roll.scrollPos.x
    roll.setPlayhead(next + 2 * next)
    Swag.require(roll.scrollPos.x == resting)
}

// Mute and solo are commands that say which track they change; the player, the lanes and the lens
// all follow them.
#test
{
    let fileName = midiFile(1, 100, TempoTrack, FluteTrack, SecondTrack)
    defer discard catch File.delete(fileName)
    var host: Testing.HeadlessHost
    let opened = openScore(ref host, fileName)
    let view   = opened.view
    let roll   = view.roll
    let mix    = ref roll.mix
    Swag.require(roll.lanes.count == 2 and roll.laneCaption(ref roll.lanes[0]) == "channel 1")

    view.sendCommandEvent("scope.midi.muteTrack", ["--track=2"])
    Swag.require(mix.isMuted(1) and roll.isTrackFaint(1) and not roll.isTrackFaint(2))
    Swag.require(roll.laneCaption(ref roll.lanes[0]) == Midi.texts().ui_Muted)

    view.sendCommandEvent("scope.midi.muteTrack", ["--track=2", "--enabled=true"])
    Swag.require(mix.isMuted(1))
    view.sendCommandEvent("scope.midi.muteTrack", ["--track=2"])
    Swag.require(not mix.isMuted(1))

    view.sendCommandEvent("scope.midi.soloTrack", ["--track=2"])
    Swag.require(mix.isAudible(1) and not mix.isAudible(2))
    Swag.require(Math.abs(renderedHertz(ref view.playback.player, 0.5) - 440) < 5)
    Swag.require(roll.laneCaption(ref roll.lanes[0]) == Midi.texts().ui_Solo)
    for arguments in [["--track=0"], ["--track=9"], ["--track=x"]]
    {
        view.sendCommandEvent("scope.midi.soloTrack", arguments)
        Swag.require(mix.isSoloed(1) and not mix.isSoloed(0) and not mix.isSoloed(2))
    }

    // A muted track stays silent when it is soloed too.
    view.sendCommandEvent("scope.midi.muteTrack", ["--track=2"])
    discard renderedHertz(ref view.playback.player, 0.2)
    Swag.require(renderedHertz(ref view.playback.player, 0.6) == 0)

    opened.window.lens.open(">Hear All Tracks")
    let reset = unwrap opened.window.lens.chosenEntry()
    Swag.require(reset.bindId == "scope.midi.hearAllTracks" and not reset.disabled)
    opened.window.lens.runChosen()
    Swag.require(not mix.isChanged() and renderedHertz(ref view.playback.player, 0.5) > 0)
}

// Every command of the window keeps a handle of its own while a score is open.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("mid/groove.mid"), true)
    let names  = window.lens.commandNames()
    for report in Lens.HandleReport.audit(CommandLine.argumentViews(names.toSlice()).toSlice()) where Utf8.startsWith(report.name, "scope.midi.")
    {
        Swag.require(report.hasShort and report.shared.isEmpty(), report.name)
    }
}

// A score whose tracks cannot be played together opens as before, with its transport unavailable.
#test
{
    let fileName = midiFile(2, 100, FluteTrack, SecondTrack)
    defer discard catch File.delete(fileName)
    var host: Testing.HeadlessHost
    let view = openScore(ref host, fileName).view
    Swag.require(not view.transport.playButton.isEnabled() and not view.transport.volumeControl.muteButton.isEnabled())
    Swag.require(view.transport.playButton.toolTip == Midi.texts().ui_NotPlayable)
    view.togglePlayback()
    Swag.require(not view.playback.isPlaying)
    host.click(view.roll.localToSurface(Math.Point{view.roll.plotLeft() + 40, view.roll.laneRect(0).y + 3}))
    Swag.require(view.roll.playhead.tick < 0 and view.roll.mode == .Tracks)
}
