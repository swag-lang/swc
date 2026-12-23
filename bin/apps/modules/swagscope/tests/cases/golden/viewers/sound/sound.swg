#global private

using Core, Pixel, Gui, Audio, Viewers

// The recording in the window, against `scope.sound`: the cover, the name and who made it, the
// wave as bars played in Arc up to the play head, and the transport under it.
#[Swag.TestTag("golden")]
#test
{
    let fileName = goldenTempFile("viewer.sound.preview.wav")
    let folder   = unwrap Path.directoryName(fileName)
    defer discardIsolatedScopeFixture(fileName)
    let wav = previewWav()
    expect File.writeAllBytes(Path.combine(folder, "earlier.wav"), wav.toSlice())
    expect File.writeAllBytes(fileName, wav.toSlice())

    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, fileName.toString(), false)
    let view   = assume cast(*Sound.Panel, window.instances[window.activeChoiceIndex].view)
    waitForSoundOpen(ref host, view)
    finishWaveform(view)

    // Photographed mid-playback, with the tags a recording carries.
    view.tags.title  = "Harbour Lights"
    view.tags.artist = "The Quiet Pier"
    view.tags.album  = "Night Ferries"
    view.tags.year   = "2026"
    view.elapsed     = view.duration * 0.38
    view.refreshTransport()
    view.invalidate()
    host.settleAnimations(window, 4)

    var image = host.render(ref host.surfaceWnd)
    assertScopeImageGolden(ref image, "viewer.sound.ink")
}

// The markers of a recording stand across its bars with their names under them, and its loops as
// lines between the two, the one that plays in Arc.
#[Swag.TestTag("golden")]
#test
{
    let fileName = goldenTempFile("viewer.sound.markers.wav")
    defer discardIsolatedScopeFixture(fileName)
    const Marks: [7] TestMarker = [{1_200, "Intro"}, {6_400, "First Verse"}, {8_100, "A chorus whose name is too long for its place"},
                                   {13_000, ""}, {17_500, "Bridge"}, {17_560, "Hidden"}, {26_900, "Coda"}]
    const Loops: [3] TestLoop = [{6_400, 12_999, 0}, {8_100, 9_000, 0}, {17_500, 22_000, 1}]
    let wav = markedWav(previewWav(), Marks, Loops)
    expect File.writeAllBytes(fileName, wav.toSlice())

    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, fileName.toString(), true)
    let view   = assume cast(*Sound.Panel, window.currentView)
    waitForSoundOpen(ref host, view)
    finishWaveform(view)
    view.sendCommandEvent(Sound.SoundCommands.PlayLoop, "--loop=1")
    view.togglePlayback()
    Swag.require(view.goToSampleFrame(10_000))
    host.settleAnimations(window, 4)

    var image = host.render(ref host.surfaceWnd)
    assertScopeImageGolden(ref image, "viewer.sound.markers.paper")
}
