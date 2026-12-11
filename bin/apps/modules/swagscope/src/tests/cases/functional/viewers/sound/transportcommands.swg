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
    let window = framedViewerWindow(ref host, scopeTestFixturePath("wav/pacman-beginning.wav"), false)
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
    let window = framedViewerWindow(ref host, scopeTestFixturePath("wav/pacman-beginning.wav"), true)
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

// A sample-frame address uses the decoded integer and preserves ordinary playback state.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("wav/pacman-beginning.wav"), true)
    let sound  = expect cast(*Sound.Panel, window.currentView)
    waitForSoundOpen(ref host, sound)
    expect host.app.setLanguage(ReferenceLanguage)
    let rate  = sound.sound.sampleRateHz()
    let count = sound.sound.sampleFrameCount()
    let frame = cast(u64, rate) + 37

    window.lens.open(">Go to Sample Frame")
    host.finishAnimations()
    let command = unwrap soundAction(window, "scope.sound.goToSampleFrame")
    Swag.require(not command.disabled)
    window.lens.close()

    let dialog = sound.createSampleFrameDialog()
    defer dialog.surface!.destroy()
    Swag.require(dialog.text() == "0")
    let pastEnd = Format.toString("%", count)
    for input in ["", "+1", "-1", "0x10", "1.3", "00:01", "18446744073709551616", pastEnd.toString()]
    {
        dialog.setText(input)
        Swag.require(dialog.edit!.revalidate() == .InvalidVisible)
        Swag.require(not dialog.validateResult!(dialog, Dialog.BtnOk))
        Swag.require(sound.playbackPosition() == 0 and not sound.playing)
    }

    dialog.setText(Format.toString(" % ", frame))
    Swag.require(dialog.edit!.revalidate() == .Valid)
    Swag.require(dialog.validateResult!(dialog, Dialog.BtnOk))
    let voice = unwrap sound.voice
    Swag.require(voice.playbackSampleFrame() == frame and not sound.playing)
    Swag.require(sound.backHistory.count == 1 and sound.backHistory[0] == 0)

    let positioned = sound.createSampleFrameDialog()
    defer positioned.surface!.destroy()
    Swag.require(positioned.text() == Format.toString("%", frame))
    Swag.require(sound.goToSampleFrame(count - 1) and voice.playbackSampleFrame() == count - 1)
    Swag.require(not sound.goToSampleFrame(count) and voice.playbackSampleFrame() == count - 1)
    sound.stopPlayback()
    Swag.require(voice.playbackSampleFrame() == 0 and sound.elapsed == 0 and not sound.playing)

    sound.setSceneSilent(true)
    Swag.require(not sound.canGoToSampleFrame() and not sound.goToSampleFrame(0))
}
