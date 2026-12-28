#global internal

using Core, Gui, Pixel

enum RecordingJourneyEnd
{
    Stop
    Cancel
    CancelCountdown
    PauseThenStop
}

// Keep each journey on the native desktop, with the same startup wiring and private library
// that the shipped application uses. The fixture owns every file it creates.
// Journeys wait for what the application publishes, however long the machine takes. This bound
// only reports a stage that stopped making progress: it never decides whether one passed.
const CaptureHangGuardMs = 600_000_u64

struct CaptureJourney
{
    late app:                *Application
    root:                    String
    late surface:            *Surface
    late main:               *MainWnd
    watch:                   Time.Stopwatch
    savedKeepRatio:          bool
    savedResizeMode:         u64
    savedWidth, savedHeight: s32
    started:                 bool
}

impl CaptureJourney
{
    mtd setup()
    {
        // A headless fixture may have lent its renderer and style to the global app.
        Swag.drop(ref g_App, 1)
        Swag.init(ref g_App, 1)
        .app             = ref g_App
        .savedKeepRatio  = g_KeepRatio
        .savedResizeMode = g_ResizeMode
        .savedWidth      = g_Width
        .savedHeight     = g_Height
        testUseScratchLibrary()
        .root = Testing.tempFilePath("capture-journey-", "")
        expect Directory.create(.root)
        g_Library.defaultFolder = .root
        expect g_Library.setFolder(.root)

        .app.setStatePath(Library.getStatePath())
        .app.setAppIcon(expect Image.decode(".png", AppIcon))
        registerAppStrings(ref .app.resources)
        .surface = expect .app.createSurface(40, 40, 1100, 760, surfaceId: "capture-testJourney")
        Swag.require(.app.vulkanDevice() != null and .app.renderer is Pixel.RenderGpu)
        .surface.setTitle(ProductName)
        .main    = MainWnd.create(.surface.wnd)
        .started = true
        .surface.show()

        // Application.run sends this startup event before its first frame.
        var firstFrame = FrameEvent{firstFrame: true}
        .surface.wnd.view.sendEvent(ref firstFrame)
        .watch.start()
        let main = .main
        .waitFor("startup", func|main|()->bool => main.recentWnd.loadDone and
                                                  not main.quickWnd.qsHighlight.forms.isEmpty())
    }

    mtd opDrop()
    {
        if not .started
        {
            return
        }

        discard g_CaptureSaves.flush()
        .main.libWnd.requestClose()
        .surface.destroy()
        Swag.drop(ref g_Library, 1)
        Swag.init(ref g_Library, 1)
        discard catch Directory.delete(.root, recurse: true)
        g_KeepRatio  = .savedKeepRatio
        g_ResizeMode = .savedResizeMode
        g_Width      = .savedWidth
        g_Height     = .savedHeight
        g_Main       = null
        Swag.drop(ref g_App, 1)
        Swag.init(ref g_App, 1)
    }

    // The native event loop yields on idle turns; readiness comes from the task's visible state.
    mtd requireProgress(what: string)
    {
        Swag.require(.watch.elapsedMilliseconds() < CaptureHangGuardMs, Format.toString("Swag Capture journey hung at %", what))
    }

    mtd waitFor(stage: string, ready: func||()->bool)
    {
        .watch.restart()
        Console.println("Swag Capture journey: ", stage)
        while true
        {
            .app.runFrame()
            Swag.require(.surface.renderFailure.isEmpty(), .surface.renderFailure.toString())
            if ready()
            {
                return
            }

            if .watch.elapsedMilliseconds() > CaptureHangGuardMs
            {
                Console.println("ready=", ready(), " animations=", .app.animator.activeCount(), " renderFailure=", .surface.renderFailure)
                Console.println("libraryMode=",
                                .main.libraryMode,
                                " items=",
                                .main.libWnd.view.allItems.count,
                                " updating=",
                                g_UpdatingLib.load() != 0)
                for item in .main.libWnd.view.allItems
                {
                    Console.println("item=", item!.fi.fullName, " loaded=", item.loaded)
                }

                Swag.require(false, Format.toString("Swag Capture journey timed out at %", stage))
            }
        }
    }

    // The last window is gone: the application must leave its loop by itself.
    mtd runUntilQuit()
    {
        .watch.restart()
        defer .app.sigFrame.clear()
        .app.sigFrame += func|journey = me|(_)
        {
            journey.requireProgress("quitting")
        }

        Swag.require(.app.run() == 0)
    }

    mtd openLibrary(count: u64)
    {
        .main.sendCommandEvent(ActionGlobal.ShowLibrary)
        let main  = .main
        let ready = func|main, count|()->bool
        {
            let view = main.libWnd.view
            if not main.libraryMode or view.allItems.count != count or g_UpdatingLib.load() != 0
            {
                return false
            }

            for item in view.allItems where not item!.loaded
            {
                return false
            }

            return true
        }

        .waitFor("library loaded", ready)
    }

    mtd newCapture(width = 96, height = 64)->String
    {
        .main.newCapture(Testing.indexedImage(width, height), sourceKind: .Clipboard)
        let capture = unwrap .main.editWnd.getCapture()
        var path    = String.from(capture.file)
        .waitFor("new capture saved", func|ref path|()->bool => File.exists(path))
        return path
    }

    mtd selectScreenArea(overlay: *CaptureRectWnd)
    {
        var pointer = MouseEvent{kind: .Pressed, button: .Left, surfacePos: {24, 24}}
        overlay.sendEvent(ref pointer)
        pointer.kind       = .Move
        pointer.surfacePos = {120, 88}
        overlay.sendEvent(ref pointer)
        pointer.kind = .Released
        overlay.sendEvent(ref pointer)
    }

    // Finish a picture through the in-place bar, optionally starting from an open hub.
    mtd finishInPlacePicture(hub: maybe *ResidentPanel, cancel = false, command = ActionCapture.Area)
    {
        .watch.restart()
        let app = .app
        var finished: bool
        expect Clipboard.resetFake()
        defer app.sigFrame.clear()
        app.sigFrame += func|journey = me, cancel, command, ref finished|(_)
        {
            journey.requireProgress("the in-place picture")
            if finished
            {
                return
            }

            for surface in journey.app.surfaces
            {
                if surface.view() is CaptureRectWnd as overlay
                {
                    Swag.require(command == ActionCapture.Area, "a fixed capture opened the area selector")
                    journey.selectScreenArea(overlay)
                    return
                }

                if surface.view() is InPlaceEditWnd as editor
                {
                    Swag.require(editor.bar.childById("capture.inPlace.outputMenuButton") != null)
                    let quit = editor.sendComputeCommandStateEvent(ActionInPlace.CopyAndQuit)
                    Swag.require(quit.hidden == (not ClipboardSurvivesExit or journey.main.workspace == .Resident))
                    if cancel
                    {
                        var key = KeyEvent{kind: .Pressed, key: .Escape}
                        editor.sendEvent(ref key)
                        Swag.require(key.accepted)
                        finished = true
                        return
                    }

                    for item in editor.bar.items
                    {
                        if item.wnd is PushButton as button where button.text() == appStrings().act_InpCopy
                        {
                            var pointer = MouseEvent{kind: .Pressed, button: .Left, surfacePos: button.surfaceRect().center()}
                            button.sendEvent(ref pointer)
                            pointer.kind = .Released
                            button.sendEvent(ref pointer)
                            finished = true
                            return
                        }
                    }

                    Swag.require(false, "the in-place bar did not offer Copy")
                }
            }
        }

        if hub
        {
            hub.choose(command)
        }
        else
        {
            .main.postCommandEvent(command)
        }

        app.runFrame()

        Swag.require(finished, "the in-place editor did not handle the action")
        Swag.require(Clipboard.hasImage() != cancel, "the clipboard did not match the capture action")
        Swag.require(.surface.isHidden, "the area capture unexpectedly opened the editor")
    }

    // Take an area picture through the native selector and open it in the editor.
    mtd captureScreenPicture()
    {
        let app  = .app
        let main = .main
        .watch.restart()
        var selected: bool
        main.captureOptions.pictureDestination = .Editor
        defer app.sigFrame.clear()
        app.sigFrame += func|journey = me, selected = ref selected|(_)
        {
            if deref selected
            {
                return
            }

            journey.requireProgress("the picture selector")
            for surface in journey.app.surfaces
            {
                if surface.view() is CaptureRectWnd as overlay
                {
                    journey.selectScreenArea(overlay)
                    deref selected = true
                    return
                }
            }
        }

        main.sendCommandEvent(ActionCapture.Area)
        app.runFrame()
        Swag.require(selected)
        Swag.require(main.editWnd.getCapture() != null)
    }

    // Cancel a selected picture from the in-place editor before it becomes a capture.
    mtd cancelInPlacePicture()
    {
        let app  = .app
        let main = .main
        .watch.restart()
        var stage: u32
        main.captureOptions.pictureDestination = .InPlace
        defer app.sigFrame.clear()
        app.sigFrame += func|journey = me, stage = ref stage|(_)
        {
            journey.requireProgress("the cancelled in-place picture")
            if deref stage == 0
            {
                for surface in journey.app.surfaces
                {
                    if surface.view() is CaptureRectWnd as overlay
                    {
                        journey.selectScreenArea(overlay)
                        deref stage = 1
                        return
                    }
                }
            }
            else if deref stage == 1
            {
                for surface in journey.app.surfaces
                {
                    if surface.view() is InPlaceEditWnd as editor
                    {
                        var key = KeyEvent{kind: .Pressed, key: .Escape, modifiers: .None}
                        editor.sendEvent(ref key)
                        Swag.require(key.accepted)
                        deref stage = 2
                        return
                    }
                }
            }
        }

        main.sendCommandEvent(ActionCapture.Area)
        app.runFrame()
        Swag.require(stage == 2 and app.surfaces.count == 1)
    }

    // Select a small screen area, start recording from the in-place editor, then use the
    // recording pill. Wait for written frames before ending it.
    mtd recordAnimation(ending: RecordingJourneyEnd)
    {
        var stage:       u32
        var pausedCount: u64
        let main = .main
        let app  = .app
        .watch.restart()
        defer app.sigFrame.clear()

        // A countdown to cancel must still be running when the pill appears, however late.
        let countdown = g_RecordCountdownUs
        defer g_RecordCountdownUs = countdown
        if ending == .CancelCountdown
        {
            g_RecordCountdownUs = Swag.U32.Max
        }

        main.captureOptions.recordCountdown = ending == .CancelCountdown
        main.captureOptions.captureCursor   = false
        app.sigFrame += func|journey = me, ending, stage = ref stage, pausedCount = ref pausedCount|(_)
        {
            journey.requireProgress("the recording")

            if deref stage == 0
            {
                for surface in g_App.surfaces
                {
                    if surface.view() is CaptureRectWnd as overlay
                    {
                        journey.selectScreenArea(overlay)
                        deref stage = 1
                        return
                    }
                }
            }

            if deref stage == 1
            {
                for surface in g_App.surfaces
                {
                    if surface.view() is InPlaceEditWnd as editor
                    {
                        var key = KeyEvent{kind: .Pressed, key: .Return, modifiers: .None}
                        editor.sendEvent(ref key)
                        Swag.require(key.accepted)
                        deref stage = 2
                        return
                    }
                }
            }

            if deref stage == 2 and g_Recorder
            {
                let recorder = unwrap g_Recorder
                let hud      = unwrap recorder.hud
                let count    = recorder.writer.frameCount()
                if ending == .CancelCountdown and recorder.state == .Counting
                {
                    deref stage = 5
                    hud.cancelButton.sigPressed.call(hud.cancelButton)
                    return
                }
                else if ending == .PauseThenStop and count >= 1
                {
                    deref pausedCount = count
                    deref stage       = 3
                    hud.pauseButton.sigPressed.call(hud.pauseButton)
                    return
                }
                else if ending != .PauseThenStop and ending != .CancelCountdown and count >= 2
                {
                    deref stage = 5
                    let button = ending == .Cancel ? hud.cancelButton : hud.stopButton
                    button.sigPressed.call(button)
                    return
                }
            }

            if deref stage == 3 and g_Recorder
            {
                let recorder = unwrap g_Recorder
                Swag.require(recorder.state == .Paused)
                let hud = unwrap recorder.hud
                deref stage = 4
                hud.pauseButton.sigPressed.call(hud.pauseButton)
                return
            }

            if deref stage == 4 and g_Recorder and g_Recorder!.writer.frameCount() > deref pausedCount
            {
                let hud = unwrap g_Recorder!.hud
                deref stage = 5
                hud.stopButton.sigPressed.call(hud.stopButton)
            }
        }

        main.sendCommandEvent(ActionCapture.Record)
        app.runFrame()
        Swag.require(stage == 5)
        Swag.require(g_Recorder == null)
        Swag.require(app.surfaces.count == 1)

        // A worker writes the document of the new capture.
        if ending == .Stop or ending == .PauseThenStop
        {
            let capture = unwrap main.editWnd.getCapture()
            var path    = String.from(capture.file)
            .waitFor("recording saved", func|ref path|()->bool => File.exists(path))
        }
    }

    // Send the same tool command and editor pointer events as a drag on the visible image.
    mtd drawForm(command: WndId, mode: EditMode, start, end: Math.Point)
    {
        .main.sendCommandEvent(command)
        Swag.require(.main.editMode == mode)

        let view    = .main.editWnd.editView
        let capture = unwrap view.capture
        let count   = capture.forms.count
        .dragSurfacePoints(.surfacePoint(start), .surfacePoint(end), hover: false)
        .waitFor("annotation drawn", func|capture, count|()->bool => capture.forms.count == count + 1)
    }

    mtd dragImage(start, end: Math.Point)
    {
        .dragSurfacePoints(.surfacePoint(start), .surfacePoint(end))
    }

    mtd dragSelection(start, end: Math.Point)
    {
        .dragSurfacePoints(.surfacePoint(start), .surfacePoint(end), hover: false)
    }

    mtd dragSurfacePoints(first, last: Math.Point, hover = true)
    {
        let view         = .main.editWnd.editView
        let target: IWnd = view
        var pointer      = MouseEvent{kind: .Move, button: .Left, surfacePos: first}
        if hover
        {
            target.onMouseEvent(ref pointer)
        }

        pointer.kind = .Pressed
        target.onMouseEvent(ref pointer)
        pointer.kind       = .Move
        pointer.surfacePos = last
        target.onMouseEvent(ref pointer)
        pointer.kind = .Released
        target.onMouseEvent(ref pointer)
    }

    mtd surfacePoint(point: Math.Point)->Math.Point
    {
        let view   = .main.editWnd.editView
        let rect   = view.getCaptureRect()
        let origin = Math.Point{rect.x - view.scrollPos.x, rect.y - view.scrollPos.y}
        return view.localToSurface(origin + point * view.zoom)
    }

    // Answer a size sheet through its labelled edit boxes during the modal event loop.
    mtd changeImageSize(command: WndId, width, height: s32)
    {
        var answered: bool
        let app = .app
        g_KeepRatio = false
        defer app.sigFrame.clear()
        app.sigFrame += func|app, width, height, answered = ref answered|(_)
        {
            if deref answered or app.surfaces.count < 2
            {
                return
            }

            let dialog = assume cast(*FormDlg, app.surfaces.back().view())
            var foundWidth, foundHeight: bool
            for row in dialog.form.rows
            {
                if row.field is EditBox as edit
                {
                    if row.label.name.text == appStrings().ui_Width
                    {
                        edit.setText(Format.toString("%", width))
                        foundWidth = true
                    }
                    else if row.label.name.text == appStrings().ui_Height
                    {
                        edit.setText(Format.toString("%", height))
                        foundHeight = true
                    }
                }
            }

            Swag.require(foundWidth and foundHeight)
            deref answered = true
            Swag.require(dialog.closeWithResult(Dialog.BtnOk))
        }

        .main.sendCommandEvent(command)
        Swag.require(answered)
    }

    mtd confirmCommand(command, answer: WndId)
    {
        var answered: bool
        let app = .app
        defer app.sigFrame.clear()
        app.sigFrame += func|app, answer, answered = ref answered|(_)
        {
            if deref answered or app.surfaces.count < 2
            {
                return
            }

            let dialog = assume cast(*Dialog, app.surfaces.back().view())
            deref answered = true
            Swag.require(dialog.closeWithResult(answer))
        }

        .main.sendCommandEvent(command)
        Swag.require(answered)
    }

    mtd drawPolygon(first, second, third, fourth: Math.Point)
    {
        .main.sendCommandEvent(ActionToolMode.Poly)
        Swag.require(.main.editMode == .Polygon)
        let view         = .main.editWnd.editView
        let capture      = unwrap view.capture
        let count        = capture.forms.count
        let target: IWnd = view
        var pointer      = MouseEvent{kind: .Pressed, button: .Left, surfacePos: .surfacePoint(first)}
        target.onMouseEvent(ref pointer)
        pointer.kind       = .Move
        pointer.surfacePos = .surfacePoint(second)
        target.onMouseEvent(ref pointer)
        pointer.kind = .Released
        target.onMouseEvent(ref pointer)

        pointer.kind       = .Pressed
        pointer.surfacePos = .surfacePoint(third)
        target.onMouseEvent(ref pointer)
        pointer.kind = .Released
        target.onMouseEvent(ref pointer)

        pointer.kind       = .DoubleClick
        pointer.surfacePos = .surfacePoint(fourth)
        target.onMouseEvent(ref pointer)
        .waitFor("polygon drawn", func|capture, count|()->bool => capture.forms.count == count + 1)
    }
}
