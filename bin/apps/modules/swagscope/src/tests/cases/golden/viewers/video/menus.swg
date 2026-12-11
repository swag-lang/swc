#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Pixel, Gui, Video, Audio, Viewers

// Playback options and track settings each open above their own control; direct lens commands
// still reach the sound and subtitle choices without a duplicate readout on the veil.
#[Swag.TestTag("golden")]
#test
{
    let savedHints = Film.g_PlaybackHintUses
    defer Film.g_PlaybackHintUses = savedHints
    Film.g_PlaybackHintUses = 3
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, videoMatroskaFixturePath(), false)
    let view   = assume cast(*Film.Panel, window.currentView)
    waitForVideoFrame(view)
    waitForVideoAudio(view, 2)
    view.veilsHeld = true
    pinVideoFrame(view, 5)

    // Keep the transport still while the menus run their modal event loops.
    view.stopTimer(ref view.timer)
    view.timeline.setBuffered(cast(f32, view.frameSeconds(19)))
    view.timeline.setValueWithoutGesture(cast(f32, view.elapsed))
    host.moveMouse(view.timeline.surfaceRect().center())
    host.finishAnimations()
    assertScopeAnchoredMenu(ref host, window, view.optionsButton, "menus.video.options")
    view.subtitleOverlay.sidecars.add(expect Video.Subtitle.Track.loadOwned(scopeTestFixturePath("srt/sample.srt")))
    view.finishSubtitles()
    assertScopeAnchoredMenu(ref host, window, view.tracksButton, "menus.video.tracks")
    assertScopeAnchoredMenuWith(ref host, window, "menus.video.audio", func|view, host = ref host|() { openVideoLensChoice(host, view, Film.texts().cmd_AudioTrack) })
    assertScopeAnchoredMenuWith(ref host, window, "menus.video.subtitles", func|view, host = ref host|() { openVideoLensChoice(host, view, Film.texts().cmd_Subtitles) })
}

#[Swag.TestTag("golden")]
#test
{
    let savedHints = Film.g_PlaybackHintUses
    defer Film.g_PlaybackHintUses = savedHints
    Film.g_PlaybackHintUses = 3
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, videoMatroskaFixturePath(), true)
    let view   = assume cast(*Film.Panel, window.currentView)
    waitForVideoAudio(view, 2)
    pinVideoFrame(view, 5)

    assertScopeAnchoredMenuWith(ref host, window, "menus.video.frame.paper", func|view, host = ref host|()
    {
        var point = view.imageView.surfaceRect().center()
        host.surface.surfaceToScreen(ref point)
        host.click(point, .Right)
    })
}
