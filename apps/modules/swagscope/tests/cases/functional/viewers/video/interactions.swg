#global private

using Core, Pixel, Gui, Video, Viewers, Audio

// Collects the subtitle file the viewer is loading, however busy the machine is.
//
// Waiting runs the load on this thread when no worker has taken it yet, so it never depends on
// how long the workers take. The timer that starts a dropped file may also have collected it
// already, when the load ended before the timer did; there is nothing left to wait for then.
func finishManualSubtitle(view: *Film.Panel)
{
    view.subtitleLoad.task.wait()
    view.finishSubtitleLoad()
    Swag.require(not view.subtitleLoad.started)
}

func videoCopyFrameLensDisabled(view: *Film.Panel, theme: *Theme)->bool
{
    var results = Testing.lensResults("copy")
    var entries = Viewer.LensEntries.create(ref results, "Video", theme)
    view.describeLens(ref entries)
    for ref entry in results.sections[0]!.entries where entry.title == Film.texts().cmd_CopyFrame
    {
        return entry.disabled
    }

    return false
}

func videoInspectFrameLensDisabled(view: *Film.Panel, theme: *Theme)->bool
{
    var results = Testing.lensResults("inspect")
    var entries = Viewer.LensEntries.create(ref results, "Video", theme)
    view.describeLens(ref entries)
    for ref entry in results.sections[0]!.entries where entry.title == Film.texts().cmd_InspectFrame
    {
        return entry.disabled
    }

    return false
}

// Absolute timestamps and relative seconds reject malformed, overflowing and out-of-range input.
#test
{
    Swag.require(Viewer.parseTimeAddress("12:34", 100, 10_000) == 754)
    Swag.require(Viewer.parseTimeAddress("1:02:30", 100, 10_000) == 3_750)
    Swag.require(Viewer.parseTimeAddress(" +30 ", 100, 200) == 130)
    Swag.require(Viewer.parseTimeAddress("-10", 100, 200) == 90)
    Swag.require(Viewer.parseTimeAddress("0:00.25", 0, 1) == 0.25)
    for input in ["", "+", "1:60", "1:60:00", "1::2", "1:2:3:4", "nan", "inf", "1e3", "-101", "+101", "9999999999999999999999999999999999999999"]
    {
        Swag.require(Viewer.parseTimeAddress(input, 100, 200) < 0, input)
    }
}

// The time control opens a validated dialog; jumping and undo keep a paused or playing transport.
#test
{
    let savedHints = Film.g_PlaybackHintUses
    defer Film.g_PlaybackHintUses = savedHints
    Film.g_PlaybackHintUses = 3
    let file = expect videoPreviewFile("scope-time-interactions-", ".y4m", 16)
    defer catch File.delete(file)
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, file, false)
    let view   = assume cast(*Film.Panel, window.currentView)
    waitForVideoFrame(view)
    if view.playing
    {
        view.togglePlayback()
    }

    view.seekSeconds(0.5)
    waitForVideoFrame(view)

    let dialog = view.createTimeDialog()
    dialog.setText("5:00")
    Swag.require(dialog.edit!.revalidate() == .InvalidVisible)
    Swag.require(not dialog.validateResult!(dialog, Dialog.BtnOk))
    Swag.require(view.elapsed == 0.5 and not view.playing)
    dialog.setText("+1")
    Swag.require(dialog.edit.revalidate() == .Valid)
    Swag.require(dialog.validateResult(dialog, Dialog.BtnOk))
    waitForVideoFrame(view)
    Swag.require(view.elapsed == 1.5 and not view.playing)
    Swag.require(view.seekHistory.backVisits.back() == 0.5)
    dialog.surface!.destroy()
    view.undoSeek()
    waitForVideoFrame(view)
    Swag.require(view.elapsed == 0.5 and not view.seekHistory.canGoBack() and not view.playing)
    view.redoSeek()
    waitForVideoFrame(view)
    Swag.require(view.elapsed == 1.5 and view.seekHistory.canGoBack() and not view.seekHistory.canGoForward())
    view.undoSeek()
    waitForVideoFrame(view)
    Swag.require(view.elapsed == 0.5)

    view.togglePlayback()
    view.jumpTo(2)
    waitForVideoFrame(view)
    Swag.require(view.playing and view.elapsed == 2)
    host.clickModalButtonWhenShown(Dialog.BtnCancel)
    view.bottomVeil.timeButton.sigPressed.call(view.bottomVeil.timeButton)
    Swag.require(host.autoHandled and view.playing)
    host.clickModalButtonWhenShown(Dialog.BtnCancel)
    var goTo = KeyEvent{kind: .Pressed, key: .G, modifiers: .Control}
    Swag.require(window.routePlaybackKey(ref goTo))
    Swag.require(host.autoHandled and view.playing)
}

// Frame addresses read the visible picture, reject invalid ranks and jump without changing playback state.
#test
{
    let file = expect videoPreviewFile("scope-frame-interactions-", ".y4m", 16)
    defer catch File.delete(file)
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, file, false)
    let view   = assume cast(*Film.Panel, window.currentView)
    waitForVideoFrame(view)
    if view.playing
    {
        view.togglePlayback()
    }

    view.seekSeconds(0.5)
    waitForVideoFrame(view)

    let dialog = view.createFrameDialog()
    Swag.require(dialog.text() == "3" and view.frameIndex == 2)
    for input in ["", "+1", "-1", "0", "17", "2.5", "00:02", "18446744073709551616"]
    {
        dialog.setText(input)
        Swag.require(dialog.edit!.revalidate() == .InvalidVisible)
        Swag.require(not dialog.validateResult!(dialog, Dialog.BtnOk))
        Swag.require(view.frameIndex == 2 and not view.seekHistory.canGoBack() and not view.playing)
    }

    dialog.setText(" 16 ")
    Swag.require(dialog.edit!.revalidate() == .Valid)
    Swag.require(dialog.validateResult!(dialog, Dialog.BtnOk))
    waitForVideoFrame(view)
    Swag.require(view.frameIndex == 15 and view.elapsed == 3.75 and not view.playing)
    Swag.require(view.seekHistory.backVisits.back() == 0.5)
    dialog.surface!.destroy()

    view.undoSeek()
    waitForVideoFrame(view)
    Swag.require(view.frameIndex == 2 and not view.seekHistory.canGoBack() and not view.playing)

    window.lens.open(">Go to Frame")
    host.finishAnimations()
    let command = unwrap window.lens.chosenEntry()
    Swag.require(command.bindId == "scope.video.goToFrame" and not command.disabled)
    window.lens.close()
    host.finishAnimations()

    view.togglePlayback()
    let playing = view.createFrameDialog()
    playing.setText("1")
    Swag.require(playing.validateResult!(playing, Dialog.BtnOk))
    waitForVideoFrame(view)
    Swag.require(view.frameIndex == 0 and view.playing)
    playing.surface!.destroy()
}

// The frame inspector follows the picture published by ordinary frame stepping.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("mp4/ffmpeg-h264-baseline.mp4"), false)
    let view   = assume cast(*Film.Panel, window.currentView)
    waitForVideoFrame(view)
    if view.playing
    {
        view.togglePlayback()
    }

    view.seekFrame(0)
    waitForVideoFrame(view)
    Swag.require(view.frameIndex == 0 and not view.playing)
    Swag.require(Utf8.contains(view.displayedFrameDetails(), "Frame 1 in presentation order"))
    Swag.require(Utf8.contains(view.displayedFrameDetails(), "Container sync sample · Yes"))

    Swag.require(view.stepFrame(true))
    waitForVideoFrame(view)
    let details = view.displayedFrameDetails()
    Swag.require(view.frameIndex == 1 and not view.playing)
    Swag.require(Utf8.contains(details, "Frame 2 in presentation order"))
    Swag.require(Utf8.contains(details, "Playback PTS · 0.040000 s · 512 ticks at 1/12800 s"))
    Swag.require(Utf8.contains(details, "Media PTS · 0.040000 s · 512 ticks at 1/12800 s"))
    Swag.require(Utf8.contains(details, "Container sync sample · No"))

    window.lens.open(">Inspect Displayed Frame")
    host.finishAnimations()
    let command = unwrap window.lens.chosenEntry()
    Swag.require(command.bindId == "scope.video.inspectFrame" and not command.disabled)
    window.lens.close()
}

// A subtitle dropped over the picture is attached to the movie; a bad replacement leaves it intact.
#test
{
    let file      = expect videoPreviewFile("scope-subtitle-drop-", ".y4m", 16)
    let subtitles = Testing.tempFilePath("scope-unrelated-caption-", ".srt")
    let broken    = Testing.tempFilePath("scope-broken-caption-", ".srt")
    defer
    {
        catch File.delete(file)
        catch File.delete(subtitles)
        catch File.delete(broken)
    }

    expect File.writeAllBytes(subtitles, "1\n00:00:00,000 --> 00:00:03,000\nA manually loaded caption\n")
    expect File.writeAllBytes(broken, "No timed cues")
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, file, false)
    let view   = assume cast(*Film.Panel, window.currentView)
    waitForVideoFrame(view)
    view.togglePlayback()
    view.seekSeconds(0)
    waitForVideoFrame(view)
    Swag.require(not view.subtitleReady and view.tracksButton.isEnabled())
    var point = view.imageView.surfaceRect().center()
    window.surface!.surfaceToScreen(ref point)
    Swag.require(host.dropFiles(point, [subtitles.toString()]) == DropEffect.Copy)
    Swag.require(window.pendingFile.isEmpty() and view.pendingSubtitle == subtitles)
    host.fireTimer(view.timer)
    finishManualSubtitle(view)
    Swag.require(view.subtitleReady and view.subtitleSource == .Sidecar)
    Swag.require(view.subtitleOverlay.text == "A manually loaded caption")
    Swag.require(window.currentFile == file and not view.playing)
    let activeTrack = view.subtitleTrack()
    view.loadSubtitle(broken)
    finishManualSubtitle(view)
    Swag.require(view.subtitleTrack() == activeTrack and view.subtitleToast != null)
    Swag.require(view.subtitleOverlay.text == "A manually loaded caption")
    host.acceptModalFileDialog(subtitles)
    view.promptSubtitle()
    Swag.require(host.autoHandled)
    finishManualSubtitle(view)
    Swag.require(view.subtitleOverlay.sidecars.count == 1)
    Swag.require(window.currentFile == file and not view.playing)
    view.subtitleDelay = 0.3
    var reading: ViewerReadingState
    reading.capture(ref window.instances[window.activeChoiceIndex], "video", "")
    Swag.require(reading.subtitleDelay == 0.3)
}

// Copy Frame shares its availability and guard across the popup, lens action and export path.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, videoMatroskaFixturePath(), true)
    let view   = assume cast(*Film.Panel, window.currentView)
    pinVideoFrame(view, 5)

    Swag.require(view.canCopyFrame())
    var menu = view.createFrameMenu(Viewer.timeText(view.currentSeconds()))
    Swag.require(not menu.items[0]!.disabled)
    Swag.require(not menu.items[3]!.disabled)
    menu.destroy()
    Swag.require(not videoInspectFrameLensDisabled(view, host.theme))

    var results = Testing.lensResults("copy")
    var entries = Viewer.LensEntries.create(ref results, "Video", host.theme)
    view.describeLens(ref entries)
    var found = false
    for ref entry in results.sections[0]!.entries where entry.title == Film.texts().cmd_CopyFrame
    {
        Swag.require(not entry.disabled)
        found = true
    }

    Swag.require(found)

    view.copyFrame()
    Swag.require(view.frameExporting and not view.canCopyFrame())
    Swag.require(videoCopyFrameLensDisabled(view, host.theme))
    menu = view.createFrameMenu(Viewer.timeText(view.currentSeconds()))
    Swag.require(menu.items[0]!.disabled)
    menu.destroy()
    view.frameExport.wait()
    view.finishFrameExport()
    Swag.require(not view.frameExporting)

    view.hasFrame = false
    Swag.require(not view.canCopyFrame())
    Swag.require(videoCopyFrameLensDisabled(view, host.theme))
    menu = view.createFrameMenu(Viewer.timeText(view.currentSeconds()))
    Swag.require(menu.items[0]!.disabled)
    Swag.require(menu.items[3]!.disabled)
    menu.destroy()
    Swag.require(videoInspectFrameLensDisabled(view, host.theme))
    view.copyFrame()
    Swag.require(not view.frameExporting)
}

// The Save Frame popup row follows the same paused-frame state as the named action.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, videoMatroskaFixturePath(), true)
    let view   = assume cast(*Film.Panel, window.currentView)
    pinVideoFrame(view, 5)

    Swag.require(view.canSaveFrame())
    let pausedMenu = view.createFrameMenu(Viewer.timeText(view.currentSeconds()))
    defer pausedMenu.destroy()
    Swag.require(not pausedMenu.items[1]!.disabled)

    view.playing = true
    Swag.require(not view.canSaveFrame())
    let playingMenu = view.createFrameMenu(Viewer.timeText(view.currentSeconds()))
    defer playingMenu.destroy()
    Swag.require(playingMenu.items[1]!.disabled)
}

// Opening a video starts playback and transport actions remain icon-only as state changes.
#test
{
    let file = expect videoPreviewFile("scope-transport-icons-", ".y4m", 16)
    defer catch File.delete(file)
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, file, false)
    let view   = assume cast(*Film.Panel, window.currentView)
    waitForVideoFrame(view)
    Swag.require(view.playing)
    for _ in 2
    {
        Swag.require(view.bottomVeil.playButton.flags.has(.IconOnly))
        Swag.require(view.bottomVeil.volumeControl.muteButton.flags.has(.IconOnly))
        Swag.require(view.bottomVeil.optionsButton.flags.has(.IconOnly))
        Swag.require(view.bottomVeil.tracksButton.flags.has(.IconOnly))
        view.togglePlayback()
    }
}

// A video opened beside a document starts playing in its own pane.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let document = expect Path.absolute(scopeTestFixturePath("cpp/sample.cpp"))
    let video    = scopeTestFixturePath("avi/sample.avi")
    workspace.openScene([document, video], .SideBySide)
    openViews(ref host, workspace)
    let scene = unwrap workspace.scene()
    let film  = assume cast(*Film.Panel, scene.views[1].document!.currentView)
    waitForVideoFrame(film)
    Swag.require(film.playing)
}
