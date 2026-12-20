#global private

using Core, Pixel, Gui, Audio, Viewers

// The recording in the window, against `scope.sound`: the cover, the name and who made it, the
// wave as bars played in Arc up to the play head, and the transport under it.
#[Swag.TestTag("golden")]
#test
{
    let fileName = goldenTempFile("viewer.sound.preview.wav")
    let folder   = unwrap Path.directoryName(fileName)
    defer discard catch Directory.delete(folder, recurse: true)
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
