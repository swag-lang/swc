#global if #os == Swag.TargetOs.Linux
#global private

using Core, Pixel, Gui, Screen

func paintCaptureWindow(window: *Env.Window, pixel: u32)
{
    let drawable = expect window.xcbDrawable()
    let library  = Linux.dlopen("libxcb.so.1".buffer, Linux.RTLD_NOW | Linux.RTLD_LOCAL)
    Swag.require(library != null)
    defer discard Linux.dlclose(unwrap library)
    let attributes = expect X11Capture.symbol!{Linux.xcb_change_window_attributes_checked_fn}(library, "xcb_change_window_attributes_checked")
    let clear      = expect X11Capture.symbol!{Linux.xcb_clear_area_checked_fn}(library, "xcb_clear_area_checked")
    let check      = expect X11Capture.symbol!{Linux.xcb_request_check_fn}(library, "xcb_request_check")
    let connection = unwrap drawable.connection
    let changed    = check(connection, attributes(connection, drawable.window, 2, ref pixel))
    defer Linux.free(changed)
    Swag.require(changed == null)
    let cleared = check(connection, clear(connection, 0, drawable.window, 0, 0, 0, 0))
    defer Linux.free(cleared)
    Swag.require(cleared == null)
}

func openCaptureDescriptorCount()->u64
{
    let directory = unwrap Linux.opendir("/proc/self/fd".buffer)
    defer discard Linux.closedir(directory)
    var count = 0_u64
    while Linux.readdir(directory)
    {
        count += 1
    }

    return count
}

// An isolated X server has no window manager; publish the EWMH active-window property it owns.
func setActiveCaptureWindow(capture: *X11Capture, window: u32)
{
    let library    = unwrap capture.nativeLibrary()
    let check      = expect X11Capture.symbol!{Linux.xcb_request_check_fn}(library, "xcb_request_check")
    let connection = unwrap capture.nativeConnection()
    let property   = capture.atom("_NET_ACTIVE_WINDOW", create: true)
    Swag.require(property != 0)
    var request: Linux.xcb_void_cookie_t
    if window
    {
        let change = expect X11Capture.symbol!{Linux.xcb_change_property_checked_fn}(library, "xcb_change_property_checked")
        let kind   = capture.atom("WINDOW", create: true)
        Swag.require(kind != 0)
        request = change(connection, 0, capture.rootWindow(), property, kind, 32, 1, ref window)
    }
    else
    {
        let remove = expect X11Capture.symbol!{Linux.xcb_delete_property_checked_fn}(library, "xcb_delete_property_checked")
        request = remove(connection, capture.rootWindow(), property)
    }

    let error = check(connection, request)
    defer Linux.free(error)
    Swag.require(error == null)
}

// Run on an isolated X11 display: this exercises actual root pixels, never the test image fake.
#[Swag.TestTag("integration.capture.x11")]
#test
{
    var first  = expect Env.createWindow({identifier: "capture-red", title: "Red capture fixture", width: 64, height: 48, stopLoopOnClose: false})
    var second = expect Env.createWindow({identifier: "capture-blue", title: "Blue capture fixture", width: 32, height: 32, stopLoopOnClose: false})
    expect first.setPosition(10, 20)
    expect second.setPosition(90, 20)
    expect first.show()
    expect second.show()
    paintCaptureWindow(ref first, 0xFF0000)
    paintCaptureWindow(ref second, 0x0000FF)
    var capture = expect X11Capture.create()
    let actual  = expect capture.image(false, 10, 20, 112, 48)
    Swag.require(actual.width == 112 and actual.height == 48)
    Swag.require(actual.pixelColor(4, 5).argb == Argb.Red)
    Swag.require(actual.pixelColor(84, 5).argb == Argb.Blue)
    Swag.require(actual.pixelColor(4, 42).argb == Argb.Red)
    let firstId  = (expect first.xcbDrawable()).window
    let secondId = (expect second.xcbDrawable()).window
    Swag.require(capture.windowAt(0, 15, 25) == firstId)
    Swag.require(capture.windowAt(firstId, 15, 25) == 0)
    Swag.require(capture.windowAt(0, 95, 25) == secondId)
    let info = capture.windowInfo(firstId)
    Swag.require(info.title == "Red capture fixture")
    let bounds = capture.windowRect(secondId)
    Swag.require(bounds.x == 90 and bounds.y == 20 and bounds.width == 32 and bounds.height == 32)
    var outcome: Swag.Error
    discard catch capture.image(false, -1, 0, 8, 8) into outcome
    Swag.require(outcome.value() is Errors.BadParameterError)
    discard catch capture.image(false, 0, 0, 0, 8) into outcome
    Swag.require(outcome.value() is Errors.BadParameterError)
    discard catch capture.image(false, 0, 0, cast(s32, capture.desktopWidth()) + 1, 8) into outcome
    Swag.require(outcome.value() is Errors.BadParameterError)
}

#[Swag.TestTag("integration.capture.x11")]
#test
{
    var window = expect Env.createWindow({identifier: "capture-cursor", title: "Cursor capture fixture", width: 64, height: 64, stopLoopOnClose: false})
    expect window.setPosition(10, 20)
    expect window.show()
    paintCaptureWindow(ref window, 0xFF0000)
    var capture    = expect X11Capture.create()
    let warp       = expect X11Capture.symbol!{Linux.xcb_warp_pointer_checked_fn}(unwrap capture.nativeLibrary(), "xcb_warp_pointer_checked")
    let check      = expect X11Capture.symbol!{Linux.xcb_request_check_fn}(unwrap capture.nativeLibrary(), "xcb_request_check")
    let connection = unwrap capture.nativeConnection()
    let error      = check(connection, warp(connection, 0, capture.rootWindow(), 0, 0, 0, 0, 40, 50))
    defer Linux.free(error)
    Swag.require(error == null)
    let plain  = expect capture.image(false, 10, 20, 64, 64)
    var source = expect ScreenFrameSource.create(true, 10, 20, 64, 64)
    var cursor: Image
    expect source.grabInto(ref cursor)
    discard expect capture.image(true, 10, 20, 64, 64)
    Swag.require(capture.cursorExtensionReady())
    var repeated: Image
    expect source.grabInto(ref repeated)
    Swag.require(Slice.equals(cursor.pixels.toSlice(), repeated.pixels.toSlice()))
    var changed = false
    for index in plain.pixels.count where plain.pixels[index] != cursor.pixels[index]
    {
        changed = true
        break
    }

    Swag.require(changed)
    Swag.require(cursor.pixelColor(0, 0).argb == Argb.Red)
}

// A persistent source reuses BGRA8 storage, recovers after a rejected grab and reconnects.
#[Swag.TestTag("integration.capture.x11")]
#test
{
    var window = expect Env.createWindow({identifier: "capture-source", title: "Frame source fixture", width: 64, height: 48, stopLoopOnClose: false})
    expect window.setPosition(10, 20)
    expect window.show()
    paintCaptureWindow(ref window, 0xFF0000)

    var source = expect ScreenFrameSource.create(false, 10, 20, 64, 48)
    var image: Image
    expect source.grabInto(ref image)
    Swag.require(image.width == 64 and image.height == 48 and image.pixelFormat == .BGRA8)
    Swag.require(image.pixelColor(4, 5).argb == Argb.Red)
    let storage = image.pixels.storage()

    paintCaptureWindow(ref window, 0x0000FF)
    expect source.grabInto(ref image)
    Swag.require(image.pixels.storage() == storage)
    Swag.require(image.pixelColor(4, 5).argb == Argb.Blue)

    source.x = -1
    var rejected: Swag.Error
    discard catch source.grabInto(ref image) into rejected
    Swag.require(rejected.value() is Errors.BadParameterError)
    Swag.require(image.pixels.storage() == storage and image.pixelColor(4, 5).argb == Argb.Blue)
    source.x = 10
    expect source.reopen()
    expect source.grabInto(ref image)
    Swag.require(image.pixels.storage() == storage and image.pixelColor(4, 5).argb == Argb.Blue)
    Swag.require(source.fresh)

    Memory.set(image.pixels.storage(), 0x5A, image.byteCount)
    expect source.grabInto(ref image, copyUnchanged: false)
    Swag.require(not source.fresh)
    for byte in image.pixels
    {
        Swag.require(byte == 0x5A, "an unchanged frame should leave a reusable target untouched")
    }

    expect source.grabInto(ref image)
    Swag.require(not source.fresh and image.pixelColor(4, 5).argb == Argb.Blue)
}

// Opening and reconnecting a source must release its X11 sockets when it leaves scope.
#[Swag.TestTag("integration.capture.x11")]
#test
{
    let before = openCaptureDescriptorCount()
    for _ in 3
    {
        scope
        {
            var source = expect ScreenFrameSource.create(false, 0, 0, 8, 8)
            expect source.reopen()
        }
    }

    Swag.require(openCaptureDescriptorCount() == before)
}

// The application command must carry real X11 pixels into the editor and its saved document.
#[Swag.TestTag("integration.capture.x11")]
#test
{
    var window = expect Env.createWindow({identifier: "capture-app-red", title: "Capture application fixture", width: 64, height: 48, stopLoopOnClose: false})
    expect window.setPosition(10, 20)
    expect window.show()
    paintCaptureWindow(ref window, 0xFF0000)

    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    testRegisterIoActions(f.main)
    testPrepareRecentLibrary(f.main)

    f.main.captureOptions.hideEditorBefore   = false
    f.main.captureOptions.captureCursor      = false
    f.main.captureOptions.pictureDestination = .Editor
    f.main.captureOptions.delay              = 0

    g_StartGrabX = 10
    g_StartGrabY = 20
    g_EndGrabX   = 74
    g_EndGrabY   = 68

    Swag.require(Gui.Testing.actionExecute!{ActionCapture}(f.main, ActionCapture.LastArea))
    f.gui.pump()

    let capture = unwrap f.main.getCapture()
    let path    = capture.file
    defer
    {
        discard catch File.delete(path)
        g_Library.files.clear()
    }

    Swag.require(capture.sourceKind == .Screen)
    Swag.require(capture.width == 64 and capture.height == 48)
    Swag.require(capture.backImg.pixelColor(4, 5).argb == Argb.Red)

    // The first save runs on a worker.
    Swag.require(g_CaptureSaves.flush().isEmpty())
    Swag.require(File.exists(path))

    let loaded = expect Capture.load(path)
    defer Memory.delete(loaded)
    Swag.require(loaded.width == 64 and loaded.height == 48)
    Swag.require(loaded.sourceKind == .Screen)
    Swag.require(loaded.backImg.pixelColor(4, 5).argb == Argb.Red)
}

// A later monitor command must select its own bounds and publish the acquired pixels.
#[Swag.TestTag("integration.capture.x11")]
#test
{
    var window = expect Env.createWindow({identifier: "capture-app-blue", title: "Capture monitor fixture", width: 64, height: 48, stopLoopOnClose: false})
    expect window.setPosition(10, 20)
    expect window.show()
    paintCaptureWindow(ref window, 0x0000FF)

    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    testRegisterIoActions(f.main)

    f.main.captureOptions.hideEditorBefore   = false
    f.main.captureOptions.captureCursor      = false
    f.main.captureOptions.pictureDestination = .Clipboard
    f.main.captureOptions.delay              = 0

    f.main.monitors.clear()
    for _ in 4
    {
        testAddMonitorAt(f.main, {0, 0, 8, 8})
    }

    testAddMonitorAt(f.main, {10, 20, 64, 48})

    Swag.require(Gui.Testing.actionExecute!{ActionCapture}(f.main, ActionCapture.screenId(4)))
    let image = Clipboard.getImage()
    Swag.require(image.isValid())
    Swag.require(image.width == 64 and image.height == 48)
    Swag.require(image.pixelColor(4, 5).argb == Argb.Blue)
}

// The active-window command reads WM metadata and captures that window's exact X11 bounds.
#[Swag.TestTag("integration.capture.x11")]
#test
{
    var window = expect Env.createWindow({identifier: "capture-active", title: "Active capture fixture", width: 64, height: 48, stopLoopOnClose: false})
    expect window.setPosition(10, 20)
    expect window.show()
    paintCaptureWindow(ref window, 0xFF0000)
    let windowId = (expect window.xcbDrawable()).window
    var x11      = expect X11Capture.create()
    setActiveCaptureWindow(ref x11, windowId)
    defer setActiveCaptureWindow(ref x11, 0)

    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    testRegisterIoActions(f.main)
    testPrepareRecentLibrary(f.main)
    f.main.captureOptions.hideEditorBefore   = false
    f.main.captureOptions.captureCursor      = false
    f.main.captureOptions.pictureDestination = .Editor
    f.main.captureOptions.delay              = 0

    Swag.require(Gui.Testing.actionExecute!{ActionCapture}(f.main, ActionCapture.ActiveWnd))
    f.gui.pump()
    let capture = unwrap f.main.getCapture()
    defer
    {
        discard catch File.delete(capture.file)
        g_Library.files.clear()
    }

    Swag.require(capture.width == 64 and capture.height == 48)
    Swag.require(capture.sourceWindowTitle == "Active capture fixture")
    Swag.require(capture.backImg.pixelColor(4, 5).argb == Argb.Red)
}

// A native application surface must keep presenting after its capture command opens the image.
#[Swag.TestTag("integration.capture.application")]
#test
{
    Swag.require(Env.variable("SWAG_TEST_ISOLATED_X11") == "1")

    // Earlier headless fixtures bind their renderer to this global application.
    // Reset it before creating a native surface and after retiring that surface.
    Swag.drop(ref g_App, 1)
    Swag.init(ref g_App, 1)
    defer
    {
        Swag.drop(ref g_App, 1)
        Swag.init(ref g_App, 1)
        g_Main = null
    }

    testUseScratchLibrary()
    expect Library.init()
    g_Library.loaded = true

    let stateFile = Gui.Testing.tempFilePath("capture-app-state-", ".scc")
    defer discard catch File.delete(stateFile)
    g_App.setStatePath(stateFile)
    registerAppStrings(ref g_App.resources)
    let surface = expect g_App.createSurface(100, 100, 1100, 700, surfaceId: "capture-linux-app-journey")
    let main    = MainWnd.create(surface.wnd)
    surface.show()
    for _ in 12
    {
        g_App.runFrame()
    }

    Swag.require(expect Gui.Testing.verifyNativePresentation(surface))

    var window = expect Env.createWindow({identifier: "capture-gui-target", title: "Capture GUI fixture", width: 64, height: 48, stopLoopOnClose: false})
    expect window.setPosition(10, 20)
    expect window.show()
    paintCaptureWindow(ref window, 0xFF0000)

    main.captureOptions.hideEditorBefore   = false
    main.captureOptions.captureCursor      = false
    main.captureOptions.pictureDestination = .Editor
    main.captureOptions.delay              = 0
    g_StartGrabX                           = 10
    g_StartGrabY                           = 20
    g_EndGrabX                             = 74
    g_EndGrabY                             = 68

    main.sendCommandEvent(ActionCapture.LastArea)
    let capture = unwrap main.editWnd.getCapture()
    let path    = capture.file
    defer discard catch File.delete(path)
    Swag.require(capture.sourceKind == .Screen)
    Swag.require(capture.backImg.pixelColor(4, 5).argb == Argb.Red)

    // The first save runs on a worker.
    Swag.require(g_CaptureSaves.flush().isEmpty())
    Swag.require(File.exists(path))

    var presented = false
    for _ in 40
    {
        g_App.runFrame()
        if expect Gui.Testing.verifyNativePresentation(surface)
        {
            presented = true
            break
        }
    }

    Swag.require(presented, "the capture editor never reached its native X11 surface")

    // Drive the full-screen area overlay through its real window tree. A bounded frame
    // budget prevents a broken selector from leaving the test inside its modal loop.
    var areaDriven = false
    var areaFrames: u32
    g_App.sigFrame += func|areaDriven = ref areaDriven, areaFrames = ref areaFrames|(_)
    {
        deref areaFrames += 1
        for candidate in g_App.surfaces
        {
            if candidate.view() is CaptureRectWnd as overlay
            {
                var evt = Gui.MouseEvent{kind: .Pressed, button: .Left, surfacePos: {15, 25}}
                overlay.sendEvent(ref evt)
                evt.kind       = .Move
                evt.surfacePos = {48, 52}
                overlay.sendEvent(ref evt)
                evt.kind = .Released
                overlay.sendEvent(ref evt)
                deref areaDriven = true
                return
            }
        }

        if deref areaFrames > 100
        {
            g_Exit = true
        }
    }

    main.sendCommandEvent(ActionCapture.Area)
    g_App.sigFrame.clear()
    Swag.require(areaDriven, "the area selector did not open")
    let area     = unwrap main.editWnd.getCapture()
    let areaPath = area.file
    defer discard catch File.delete(areaPath)
    Swag.require(area.width == 33 and area.height == 27)
    Swag.require(area.sourceWindowTitle == "Capture GUI fixture")
    Swag.require(area.backImg.pixelColor(4, 5).argb == Argb.Red)
    var areaPresented = false
    for _ in 40
    {
        g_App.runFrame()
        if expect Gui.Testing.verifyNativePresentation(surface)
        {
            areaPresented = true
            break
        }
    }

    Swag.require(areaPresented, "the selected area never reached the native editor surface")

    // Cancelling the next overlay must return to the existing capture and release its surface.
    var cancelled = false
    var cancelFrames: u32
    g_App.sigFrame += func|cancelled = ref cancelled, cancelFrames = ref cancelFrames|(_)
    {
        deref cancelFrames += 1
        for candidate in g_App.surfaces
        {
            if candidate.view() is CaptureRectWnd as overlay
            {
                var key = Gui.KeyEvent{kind: .Pressed, key: .Escape, modifiers: .None}
                overlay.sendEvent(ref key)
                deref cancelled = true
                return
            }
        }

        if deref cancelFrames > 100
        {
            g_Exit = true
        }
    }

    main.sendCommandEvent(ActionCapture.Area)
    g_App.sigFrame.clear()
    Swag.require(cancelled and main.editWnd.getCapture() == area)
    for _ in 8
    {
        g_App.runFrame()
    }

    Swag.require(g_App.surfaces.count == 1)
    Swag.require(expect Gui.Testing.verifyNativePresentation(surface))

    // The next selection uses XTEST motion and button events through the Linux input backend.
    let script = Path.combine(testSourceRoot(), "fixtures/py/capture-area-x11.peer.py")
    var peer   = expect Env.startProcess(Env.StartInfo{fileName: "python3", arguments: [script.toString()],
                                                       standardError: .Pipe})
    defer { discard catch peer.kill()
        discard catch peer.waitForExit() }

    // The selection ends the command. The application is stopped only when the peer failed, or
    // when nothing at all happened for so long that the run is hung.
    var guard: Time.Stopwatch
    guard.start()
    g_App.sigFrame += func|ref peer, ref guard|(_)
    {
        if (not peer.isRunning() and peer.exitCode() != 0) or guard.elapsedMilliseconds() > 600_000
        {
            g_Exit = true
        }
    }

    main.sendCommandEvent(ActionCapture.Area)
    g_App.sigFrame.clear()
    discard expect peer.waitForExit()
    Swag.require(peer.exitCode() == 0, peer.standardError())
    let physical     = unwrap main.editWnd.getCapture()
    let physicalPath = physical.file
    defer discard catch File.delete(physicalPath)
    Swag.require(physical.width == 32 and physical.height == 27)
    Swag.require(physical.backImg.pixelColor(4, 5).argb == Argb.Red)
}
