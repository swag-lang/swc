#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

func soundAction(window: *ViewerWindow, id: string)->maybe *const Lens.Entry
{
    for section in window.lens.results.sections where section
    {
        for ref entry in section.entries where entry.bindId == id
        {
            return entry
        }
    }

    return null
}

// Volume commands expose the default arrows, clamp at the same limits and move the live slider.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestDataPath("pacman_beginning.wav"), false)
    let sound  = expect cast(*Sound.Panel, window.currentView)
    waitForSoundOpen(ref host, sound)
    expect host.app.setLanguage(ReferenceLanguage)
    sound.setVolume(0.5)

    const Commands = [
        {title: ">Increase Volume", id: "scope.sound.volumeUp",   defaultKey: Input.Key.Up,   undoKey: Input.Key.Down, delta: Viewer.VolumeStep},
        {title: ">Decrease Volume", id: "scope.sound.volumeDown", defaultKey: Input.Key.Down, undoKey: Input.Key.Up,   delta: -Viewer.VolumeStep}]
    for command in Commands
    {
        window.lens.open(command.title)
        let entry = unwrap window.lens.chosenEntry()
        Swag.require(entry.bindId == command.id and not entry.disabled)
        Swag.require(entry.defaultKey.key == command.defaultKey and entry.defaultKey.modifiers == .None)
        window.lens.runChosen()
        Swag.require(Math.isEqualEpsilon(sound.volume, 0.5 + command.delta, 0.001))
        Swag.require(Math.isEqualEpsilon(sound.volumeSlider.value(), sound.volume, 0.001))

        window.viewerFocusTarget()?.setFocus()
        host.keyPress(command.undoKey)
        Swag.require(Math.isEqualEpsilon(sound.volume, 0.5, 0.001))
    }

    sound.setVolume(1)
    window.lens.open(">Increase Volume")
    Swag.require(soundAction(window, "scope.sound.volumeUp")!.disabled)
    window.lens.close()
    window.viewerFocusTarget()?.setFocus()
    host.keyPress(.Up)
    Swag.require(sound.volume == 1)

    sound.setVolume(0)
    window.lens.open(">Decrease Volume")
    Swag.require(soundAction(window, "scope.sound.volumeDown")!.disabled)
    window.lens.close()
    window.viewerFocusTarget()?.setFocus()
    host.keyPress(.Down)
    Swag.require(sound.volume == 0)
}

// Home and the localized lens action seek to the beginning without starting paused playback.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestDataPath("pacman_beginning.wav"), true)
    let sound  = expect cast(*Sound.Panel, window.currentView)
    waitForSoundOpen(ref host, sound)
    expect host.app.setLanguage(ReferenceLanguage)
    sound.jumpTo(0)

    window.lens.open(">Go to Beginning")
    Swag.require(soundAction(window, "scope.sound.goToBeginning")!.disabled)
    window.lens.close()

    sound.jumpTo(2)
    window.viewerFocusTarget()?.setFocus()
    host.keyPress(.Home)
    Swag.require(sound.playbackPosition() == 0 and not sound.playing)

    defer expect host.app.setLanguage(ReferenceLanguage)
    expect host.app.setLanguage("fr")
    sound.jumpTo(2)
    window.lens.open(">Revenir au début")
    let entry = unwrap window.lens.chosenEntry()
    Swag.require(entry.bindId == "scope.sound.goToBeginning" and not entry.disabled)
    Swag.require(entry.defaultKey.key == .Home and entry.defaultKey.modifiers == .None)
    window.lens.runChosen()
    Swag.require(sound.playbackPosition() == 0 and not sound.playing)
}
