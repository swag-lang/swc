#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Pixel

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
