#global private

using Swag, Core, Pixel, Video

// Shows both removed passages and the output choices after marking a video cut in Encre.
#[Swag.TestTag("golden")]
#test
{
    let root = Gui.Testing.tempFilePath("capture-video-cut-", "")
    expect Directory.create(root)
    defer discard catch Directory.delete(root, recurse: true)
    let source      = Path.combine(root, "Recording.mp4")
    var picture     = Image.create(320, 180, .BGRA8)
    let blue: Color = 0xFFB7CFE2
    picture.fill(blue)
    var writer = expect Mp4.SoftwareRecording.createVideoOnly(source, 320, 180, 1_000_000)
    for frame in 9_u64
    {
        expect writer.addFrame(ref picture, FrameSlot{frame, frame * 1_000_000, 1_000_000, 0})
    }

    expect writer.end()
    var host: Gui.Testing.HeadlessHost
    let main = testSetupSurfaceMain(ref host, caption: true)
    defer host.shutdown()
    host.theme.setDark()
    host.theme.metrics.surfaceWnd_ShadowSize   = 0
    host.theme.metrics.surfaceWnd_CornerRadius = 0
    host.notify(.ThemeChanged)
    main.loadExternalMedia(source)
    let capture  = unwrap main.getCapture()
    let timeline = unwrap main.timeline
    let document = String.from(capture.file)
    defer
    {
        main.releaseCaptureMedia(document)
        discard catch Capture.deleteFiles(document)
    }

    Swag.require(timeline.cutButton.isVisible() and not timeline.trimMarks.isLocallyVisible())
    Swag.require(timeline.panel.position.height == TimelineHeight)
    expect capture.showFrame(2)
    main.sendCommandEvent(ActionTimeline.TrimStart)
    Swag.require(timeline.trimMarks.isVisible() and not timeline.cutButton.isLocallyVisible())
    expect capture.showFrame(6)
    timeline.layoutTrimControls()
    host.clickWnd(timeline.trimEndButton)
    Swag.require(capture.trimStart() == 2_000_000 and capture.trimEnd() == 6_000_000)
    Swag.require(timeline.exportButton.isVisible() and timeline.replaceButton.isVisible())
    main.applyLayout()
    var image = host.renderSettled(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref image, "edit.timeline.video.cut.encre")

    main.confirm(appStrings().msg_Saved)
    let toast = main.toast.surfaceRect()
    let panel = timeline.panel.surfaceRect()
    Swag.require(Math.abs(toast.horzCenter() - panel.horzCenter()) <= 1)
    Swag.require(toast.bottom() <= panel.y - main.themeMetrics().floating_Inset + 1)
    main.toast.dismiss()

    let rail = timeline.trackRect().vertCenter()
    host.mouseDown(timeline.localToSurface(Math.Point{timeline.trackX(2_000_000), rail}))
    let first = timeline.localToSurface(Math.Point{timeline.trackX(3_500_000), rail})
    host.moveMouse(first)
    Threading.waitUntil("the dragged frame to be presented", func|host = ref host, timeline, capture|()->bool
    {
        Swag.require(not timeline.decoder.hasFailed())
        if timeline.seekTimer
        {
            host.tickTimer(timeline.seekTimer)
        }

        return capture.playhead == 3
    })

    Swag.require(capture.playhead == 3 and capture.trimStart() == 2_000_000)
    host.mouseUp(first)
    Swag.require(capture.trimStart() == 3_000_000)
    host.drag(timeline.localToSurface(Math.Point{timeline.trackX(6_000_000), rail}),
              timeline.localToSurface(Math.Point{timeline.trackX(7_500_000), rail}))
    Swag.require(capture.trimEnd() == 7_000_000)
    capture.undo()
    Swag.require(capture.trimStart() == 3_000_000 and capture.trimEnd() == 6_000_000)
    capture.undo()
    Swag.require(capture.trimStart() == 2_000_000)

    capture.setTrim(8_000_000, 0)
    host.drag(timeline.localToSurface(Math.Point{timeline.trackX(9_000_000) - 1, rail}),
              timeline.localToSurface(Math.Point{timeline.trackX(8_300_000), rail}))
    Swag.require(capture.trimStart() == 8_000_000 and capture.trimEnd() == 9_000_000)
}

// An animation in the editor: the timeline floats under the canvas on a panel of its own, clear of
// the dock and of the inspector, above the hint line, and the recent strip marks its length.
#[Swag.TestTag("golden")]
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark: true, text: false)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    var pictures: [3] Image
    pictures[0] = testFramePicture(10, 0)
    pictures[1] = testFramePicture(40, 8)
    pictures[2] = testFramePicture(70, 16)

    let capture = Memory.new!{Capture}()
    capture.file = testTempCapturePath()
    let file = String.from(capture.file)
    defer catch Capture.deleteFiles(file)
    defer capture.closeMedia()
    expect testWriteFrames(Capture.mediaPathOf(file), pictures, 400_000)
    expect capture.adoptRecording()
    expect capture.showFrame(1)

    main.editWnd.editView.setCapture(capture)

    // A selected arrow and a shortened recording share the track with their time spans.
    let arrow = testAddArrow(capture, 8, 40, 30, 14)
    arrow.timeStart = 50_000
    arrow.timeEnd   = 300_000
    capture.selection.add(0)
    capture.setTrim(100_000, 300_000)

    // The recent strip marks the animation with its length; a picture beside it has no mark.
    var picture = Image.create(320, 200, .BGRA8)
    picture.fill(Color.fromArgb(0xFF3A6EA5))
    capture.computePreview()
    main.recentWnd.addRecent(file, capture.preview, front: false, duration: capture.timeline.duration)
    main.recentWnd.addRecent("picture.scc", picture, front: false)
    main.recentWnd.recentView.selected = 0
    main.showRecentBar(true)

    main.applyLayout()
    main.updateState()
    host.finishAnimations()

    // The panel stands between the dock and the inspector, with the air of the floating parts.
    let metrics = main.themeMetrics()
    let panel   = (unwrap main.timeline).panel
    Swag.require(panel.isLocallyVisible())
    Swag.require(panel.surfaceRect().x >= main.dock.surfaceRect().right() + metrics.floating_Inset)
    Swag.require(panel.surfaceRect().right() <= main.inspector.surfaceRect().x - metrics.floating_Inset)

    var image = host.render(main)
    Pixel.Testing.assertImageGolden(ref image, "edit.timeline")
}

// The timeline's additional commands are anchored at the far end of the bar and group its edits.
#[Swag.TestTag("golden")]
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark: false, text: false)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    var pictures: [3] Image
    pictures[0] = testFramePicture(10, 0)
    pictures[1] = testFramePicture(40, 8)
    pictures[2] = testFramePicture(70, 16)

    let capture = Memory.new!{Capture}()
    capture.file = testTempCapturePath()
    let file = String.from(capture.file)
    defer catch Capture.deleteFiles(file)
    defer capture.closeMedia()
    expect testWriteFrames(Capture.mediaPathOf(file), pictures, 400_000)
    expect capture.adoptRecording()
    expect capture.showFrame(1)
    main.editWnd.editView.setCapture(capture)

    let arrow = testAddArrow(capture, 8, 40, 30, 14)
    arrow.timeStart = 50_000
    arrow.timeEnd   = 300_000
    capture.selection.add(0)
    capture.setTrim(100_000, 300_000)
    main.applyLayout()
    main.updateState()
    host.finishAnimations()

    let bar = unwrap main.timeline
    var captured: bool
    host.app.sigFrame += func|host = ref host, main, captured = ref captured|(_)
    {
        if deref captured
        {
            return
        }

        let menu = unwrap host.capturedPopupMenu()
        Swag.require(menu.items[3]!.separator and menu.items[7]!.separator)
        host.finishAnimations()
        var image = host.render(main)
        Pixel.Testing.assertImageGolden(ref image, "edit.timeline.actions.papier")
        Swag.require(host.dismissPopupMenu())
        deref captured = true
    }

    host.click(bar.localToSurface(bar.trackRect().center()), button: .Right)
    host.app.sigFrame.clear()
    Swag.require(captured)
    host.pump()
}
