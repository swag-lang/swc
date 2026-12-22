#global private

using Core, Gui, Viewers

// What the three players say about their sound, read the same way.
struct Player
{
    late control: *Viewer.VolumeControl
    volume:       f32
    muted:        bool
}

func playerOf(view: *Wnd)->Player
{
    switch view
    {
    case Sound.Panel as sound: return {sound.volumeControl, sound.volume, sound.muted}
    case Midi.Panel as midi:   return {midi.transport.volumeControl, midi.playback.volume, midi.playback.isMuted}
    case Film.Panel as film:   return {film.volumeControl, film.volume, film.muted}
    default: break
    }

    Swag.require(false, "not a player")
    unreachable
}

func openPlayer(host: *Testing.HeadlessHost, fileName: string)->*Wnd
{
    let window = framedViewerWindow(host, fileName, false)
    let view   = unwrap window.currentView
    switch view
    {
    case Sound.Panel as sound:
        waitForSoundOpen(host, sound)

    case Midi.Panel as midi:
        completeViewerBackgroundLoad(host, ref midi.load)

    case Film.Panel as film:
        waitForVideoFrame(film)
        waitForVideoAudio(film, 1)
        film.stopTimer(ref film.timer)
    }

    window.revealViewerBar()
    host.settleAnimations(window, 4)
    return view
}

// Gives the transport a width of its own, as a narrower window would.
func resizeTransport(view: *Wnd, width: f32)
{
    func resize(commands: *Wnd, width: f32)
    {
        commands.resize(width, commands.position.height)
        commands.applyLayout()
    }

    switch view
    {
    case Sound.Panel as sound: resize(sound.commands, width)
    case Midi.Panel as midi:   resize(midi.transport.commands, width)
    case Film.Panel as film:   resize(film.commands, width)
    }
}

func describeOptions(view: *Wnd, page: *OptionSheet.Page)
{
    switch view
    {
    case Sound.Panel as sound: sound.describeOptions(page)
    case Midi.Panel as midi:   midi.describeOptions(page)
    case Film.Panel as film:   film.describeOptions(page)
    }
}

func offersVolume(view: *Wnd)->bool
{
    var page: OptionSheet.Page
    describeOptions(view, ref page)
    var mute, volume: bool
    for ref row in page.rows
    {
        mute   = mute or row.label == appStrings().cmd_Mute
        volume = volume or row.label == appStrings().ui_Volume
    }

    Swag.require(mute == volume)
    return mute
}

const PlayerFiles: [3] string = ["wav/pacman-beginning.wav", "mid/groove.mid", "mp4/glint-aac-mjpeg.mp4"]

// The pointer sets the level in every player, and a drag while muted lets the sound be heard again
// at the level it reaches. The level shown follows the player.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    for fixture in PlayerFiles
    {
        var host: Testing.HeadlessHost
        let view    = openPlayer(ref host, scopeTestFixturePath(fixture))
        let control = playerOf(view).control
        let slider  = control.slider
        Swag.require(control.showsSlider() and slider.isEnabled() and control.muteButton.isEnabled(), fixture)
        Swag.require(control.muteButton.toolTip == appStrings().ui_TipMute and slider.toolTip == appStrings().ui_Volume)

        let track = slider.surfaceRect()
        host.click(track.center())
        Swag.require(Math.isEqualEpsilon(playerOf(view).volume, 0.5, 0.001), fixture)
        host.clickWnd(control.muteButton)
        Swag.require(playerOf(view).muted and playerOf(view).volume == 0.5 and slider.isEnabled(), fixture)

        host.mouseDown(track.center())
        host.moveMouse(Math.Point{track.x + track.width * 0.25, track.vertCenter()})
        host.mouseUp(Math.Point{track.x + track.width * 0.25, track.vertCenter()})
        let dragged = playerOf(view)
        Swag.require(not dragged.muted and not control.muteButton.isChecked, fixture)
        Swag.require(dragged.volume > 0.1 and dragged.volume < 0.4 and dragged.volume == control.volume, fixture)
        Swag.require(Math.isEqualEpsilon(slider.value(), dragged.volume, 0.001))
    }
}

// A level the player sets by itself, such as a restored one, leaves a muted sound muted.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    var host: Testing.HeadlessHost
    let sound = expect cast(*Sound.Panel, openPlayer(ref host, scopeTestFixturePath("wav/pacman-beginning.wav")))
    sound.togglePlayback()
    let voice = unwrap sound.voice
    sound.setMuted(true)
    sound.setVolume(0.3)
    Swag.require(sound.muted and
                 sound.volume == 0.3 and
                 Math.isEqualEpsilon(sound.volumeControl.slider.value(), 0.3, 0.001))

    // A scene that owns the sound keeps this player silent whatever its own control says.
    sound.setSceneSilent(true)
    sound.volumeControl.slider.setValue(0.6)
    Swag.require(not sound.muted and Math.isEqualEpsilon(sound.volume, 0.6, 0.001))
    Swag.require(expect voice.volume() == 0)
    sound.setSceneSilent(false)
    Swag.require(Math.isEqualEpsilon(expect voice.volume(), 0.6, 0.001))
}

// The slider stands wherever the other parts leave it room, never over them, and the options offer
// what the bar cannot hold.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    for fixture in PlayerFiles
    {
        var host: Testing.HeadlessHost
        let view    = openPlayer(ref host, scopeTestFixturePath(fixture))
        let control = playerOf(view).control
        for width in [720_f32, 580, 480, 420, 300, 240, 180]
        {
            resizeTransport(view, width)
            let place = Format.toString("% at %", fixture, width)
            Swag.require(control.showsSlider() or width < 420, place)
            Swag.require(offersVolume(view) == not control.showsSlider(), place)
            if not control.isLocallyVisible()
            {
                continue
            }

            // The parts of the control's own line stand clear of it, and take the room a missing
            // slider would need, up to the air between them.
            let row   = unwrap control.parent
            let mine  = control.position
            var taken = Viewer.VolumeControl.fullWidth(control.themeMetrics())
            Swag.require(mine.x >= 0 and mine.right() <= row.position.width, place)
            for child in row.children where child != cast(*Wnd, control) and child.isLocallyVisible()
            {
                let other = child.position
                if other.bottom() <= mine.y or other.y >= mine.bottom()
                {
                    continue
                }

                Swag.require(other.right() <= mine.x, place)
                taken += other.width
            }

            Swag.require(control.showsSlider() or taken > width - 48, place)
        }
    }
}

// The one-row bar of a short tiled cell leaves the volume to the options.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    for fixture in PlayerFiles
    {
        var host: Testing.HeadlessHost
        let view = openPlayer(ref host, scopeTestFixturePath(fixture))
        switch view
        {
        case Sound.Panel as sound:
            sound.setCompactTransport(true)
            sound.fitTransport()

        case Film.Panel as film:
            film.bottomVeil.compact = true
            film.bottomVeil.arrange()

        default:
            continue
        }

        Swag.require(not playerOf(view).control.isLocallyVisible() and offersVolume(view), fixture)
        view.sendCommandEvent(view is Film.Panel ? "scope.video.mute" : "scope.sound.mute")
        Swag.require(playerOf(view).muted, fixture)
    }
}

// A score taken up again keeps its place, its level and its silence, as the other players do.
#test
{
    let fileName = scopeTestFixturePath("mid/groove.mid")
    var saved: String
    scope
    {
        var host: Testing.HeadlessHost
        host.setup(960, 600)
        let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
        window.systemPlaces.clear()
        window.openFile(fileName)
        completeQueuedViewerFile(ref host, window)
        let view = expect cast(*Midi.Panel, window.currentView)
        view.jumpTo(5)
        view.setVolume(0.4)
        view.setMuted(true)
        window.captureResume()
        let point = unwrap window.resumePoint(fileName)
        Swag.require(point.seconds == 5 and point.length == view.playback.duration)
        saved = saveViewerState(window)
    }

    var host: Testing.HeadlessHost
    host.setup(960, 600)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    loadViewerState(window, saved.toSlice())
    window.resumeFile(fileName)
    completeQueuedViewerFile(ref host, window)
    let view    = expect cast(*Midi.Panel, window.currentView)
    let control = view.transport.volumeControl
    Swag.require(view.playback.position() == 5 and not view.playback.isPlaying)
    Swag.require(Math.isEqualEpsilon(view.playback.volume, 0.4, 0.001) and view.playback.isMuted)
    Swag.require(Math.isEqualEpsilon(control.slider.value(), 0.4, 0.001) and control.muteButton.isChecked)
}
