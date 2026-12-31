#global #[Swag.StrictSafety]
#global private

using Core, Pixel, Gui, Video, Audio, Viewers

// The timeline carries the chapter marks, the veil names the chapter played, the tip names the one
// under the pointer, and the list shows the nested chapters of the edition with their times.
#[Swag.TestTag("golden")]
#test
{
    let savedHints = Film.g_PlaybackHintUses
    defer Film.g_PlaybackHintUses = savedHints
    Film.g_PlaybackHintUses = 3
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("chapters/chapter-editions.mkv"), false)
    let view   = assume cast(*Film.Panel, window.currentView)
    view.veilsHeld = true
    pinVideoFrame(view, 35)
    view.timeline.setBuffered(6)
    host.moveMouse(view.timeline.surfaceRect().center() + {40, 0})
    waitForPreview(view)
    Swag.require(view.preview != null and view.preview.texture.isValid())

    host.finishAnimations()
    var hover = host.renderSettled(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref hover, "chapters.video.hover")
    host.moveMouse({})
    assertScopeAnchoredMenuWith(ref host, window, "chapters.video.list", func|view, host = ref host|() { openVideoLensChoice(host, view, Film.texts().cmd_Chapters) })
}
