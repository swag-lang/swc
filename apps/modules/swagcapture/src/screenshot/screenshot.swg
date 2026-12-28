using Core, Pixel, Gui

// What a screenshot covers.
enum CaptureMode
{
    Area             // Interactive rectangle, drawn by the user over the frozen desktop.
    LastArea         // The rectangle of the previous area capture.
    FullScreen       // The whole virtual desktop, every monitor at once.
    Monitor          // One monitor, named by its index in `MainWnd.monitors`.
    ActiveWindow     // The window that was in the foreground before the capture.
}

// Best-effort identity of the window represented by a capture rectangle.
struct CaptureWindowInfo
{
    application:  String
    executable:   String
    title:        String
    className:    String
    nativeWindow: u64     // Live platform window, never stored with the capture.
}

// A screen rectangle and, when attached, its position inside a live window.
struct CaptureTarget
{
    area:   Math.Rectangle     // Initial physical screen rectangle.
    window: u64                // Zero means the rectangle stays on the desktop.
    offset: Math.Point         // Area origin relative to the window frame.
}

impl CaptureTarget
{
    // Anchors `area` to the window if it still has a frame; otherwise keeps the screen area.
    func create(area: Math.Rectangle, window: u64)->CaptureTarget
    {
        var result: #returntype
        result.area = area
        if window
        {
            let bounds = getCaptureWindowBounds(window)
            if bounds.exists
            {
                result.window = window
                result.offset = {area.x - bounds.rect.x, area.y - bounds.rect.y}
            }
        }

        return result
    }

    // Returns the current area and whether an attached window is visible or gone.
    mtd const resolve()->struct {area: Math.Rectangle, visible: bool, exists: bool}
    {
        if not .window
        {
            return {area: .area, visible: true, exists: true}
        }

        let bounds = getCaptureWindowBounds(.window)
        if not bounds.exists
        {
            return {area: .area, visible: false, exists: false}
        }

        return {area: {bounds.rect.x + .offset.x, bounds.rect.y + .offset.y,
                       .area.width, .area.height}, visible: bounds.visible, exists: true}
    }
}

var g_StartGrabX:      f32
var g_StartGrabY:      f32
var g_EndGrabX:        f32
var g_EndGrabY:        f32
var g_DesktopX:        s32
var g_DesktopY:        s32
var g_ScreenWidth:     s32
var g_ScreenHeight:    s32
var g_Exit:            bool
var g_GrabDone:        bool
var g_DesktopTexture:  Texture
var g_CaptureWindow:   CaptureWindowInfo
var g_CaptureAnchored: bool

// Names the application the selected zone follows, with its window title as fallback.
func captureTargetLabel()->String
{
    if not g_CaptureAnchored
    {
        return String.from(appStrings().ui_AimDetached)
    }

    let name   = g_CaptureWindow.title.isEmpty() ? g_CaptureWindow.application : g_CaptureWindow.title
    let font   = g_App.theme.createDefaultFontFs(g_App.theme.metrics.defaultFontSize - 1)
    let fitted = Painter.elideString(name, font, 180)
    return Format.toString(appStrings().ui_AimAnchored, fitted)
}

// The cursor as it stood when the desktop was grabbed: a patch of the desktop with the cursor
// drawn in, laid over the grabbed picture when the capture keeps the cursor, and the same pixels
// without it, which take it out again. The overlay shows it or not as the option changes.
const CursorPatchSide = 192_s32     // Side of the patch, in physical pixels.
const CursorPatchLead = 64_s32      // Part of the patch above and left of the pointer.

var g_CursorPatch:     Image
var g_CursorPatchRect: Math.Rectangle     // In physical virtual-desktop pixels.
var g_CursorBare:      Image     // The desktop under the patch, without the cursor.
var g_CursorBareRect:  Math.Rectangle     // The part of the patch inside the desktop.
var g_CursorTexture:   Texture

// What the next capture keeps of the aimed area, chosen by the command opening the overlay.
var g_CaptureMedia: CaptureMedia

// Each interactive selection starts empty; the previous coordinates remain available until
// this point so the Last Area command can reuse them without opening the overlay.
func beginAreaSelection()
{
    g_StartGrabX, g_EndGrabX = 0
    g_StartGrabY, g_EndGrabY = 0
    g_CaptureWindow          = {}
    g_CaptureAnchored        = false
}

func getGrabRect()->Math.Rectangle
{
    var result: #returntype
    result.x      = Math.min(g_StartGrabX, g_EndGrabX)
    result.y      = Math.min(g_StartGrabY, g_EndGrabY)
    result.width  = Math.max(g_StartGrabX, g_EndGrabX) - result.x
    result.height = Math.max(g_StartGrabY, g_EndGrabY) - result.y
    return result
}

// Returns `rect`, in physical pixels relative to the virtual desktop, in absolute screen pixels.
func desktopToScreenRect(rect: Math.Rectangle)->Math.Rectangle => {g_DesktopX + rect.x, g_DesktopY + rect.y, rect.width, rect.height}

func screenToDesktopRect(rect: Math.Rectangle)->Math.Rectangle
{
    var result = rect
    result.x -= g_DesktopX
    result.y -= g_DesktopY
    return result
}

// Grabs the cursor patch around the pointer over `desktop`, the grab of the whole virtual desktop
// without the cursor; no patch when it cannot be read.
func grabCursorPatch(desktop: Image)
{
    clearCursorPatch()
    let pos = Input.mousePosition()
    let x   = cast(s32, pos.x) - CursorPatchLead
    let y   = cast(s32, pos.y) - CursorPatchLead
    g_CursorPatch = catch getScreenRectImage(true, x, y, CursorPatchSide, CursorPatchSide)
    {
        g_CursorPatch = {}
        return
    }

    g_CursorPatchRect = {cast(f32, x - g_DesktopX), cast(f32, y - g_DesktopY), cast(f32, CursorPatchSide), cast(f32, CursorPatchSide)}

    var bare = Math.Rectangle.intersect(g_CursorPatchRect, {0, 0, cast(f32, desktop.width), cast(f32, desktop.height)})
    if bare.isEmpty()
    {
        clearCursorPatch()
        return
    }

    g_CursorBareRect = bare
    g_CursorBare     = desktop.cropped(bare)
}

// Forgets the cursor patch.
func clearCursorPatch()
{
    g_CursorPatch     = {}
    g_CursorPatchRect = {}
    g_CursorBare      = {}
    g_CursorBareRect  = {}
}

// Puts the cursor in `img`, a grab of the whole virtual desktop, or takes it out again.
func setCursorIn(img: *Image, shown: bool)
{
    if not g_CursorPatch.width or not g_CursorBare.width
    {
        return
    }

    // An image counts its rows from the bottom.
    if shown
    {
        let x = cast(s32, g_CursorPatchRect.x)
        let y = img.height - cast(s32, g_CursorPatchRect.y) - g_CursorPatch.height
        img.mix(g_CursorPatch, x, y, .Copy)
    }
    else
    {
        let x = cast(s32, g_CursorBareRect.x)
        let y = img.height - cast(s32, g_CursorBareRect.y) - g_CursorBare.height
        img.mix(g_CursorBare, x, y, .Copy)
    }
}

func waitForCapture()->bool
{
    g_Exit     = false
    g_GrabDone = false
    while not g_Exit
    {
        g_App.runModalFrame()
    }

    return g_GrabDone
}

// Overlay coordinates are physical virtual-desktop pixels. The creation size is logical.
func createCaptureOverlay()->*Surface fail
{
    let surface = try g_App.createSurface(g_DesktopX, g_DesktopY, 16, 16, .ToolWindow | .TopMost | .NoShadow)
    surface.setPosition({cast(f32, g_DesktopX), cast(f32, g_DesktopY), cast(f32, g_ScreenWidth), cast(f32, g_ScreenHeight)})
    return surface
}

// Grabs the desktop and covers it with the overlay where the reader picks the area to capture.
// Returns the grabbed image, the selected target and the overlay; a null overlay means cancel.
func performScreenCapture(main: *MainWnd)->struct { img: Image, sf: maybe *Surface, target: CaptureTarget } fail
    where ends any LinePathList
    where ends main
{
    g_App.setGlobalHotKeysEnabled(false)
    defer g_App.setGlobalHotKeysEnabled()

    let previousArea = getGrabRect()
    beginAreaSelection()

    var result: #returntype

    // The desktop is grabbed without the cursor, and the cursor apart, so the overlay can still
    // put it in or leave it out.
    result.img = try getDesktopImage(false)
    grabCursorPatch(result.img)
    g_DesktopTexture = g_App.renderer.addImage(result.img)
    defer g_App.renderer.removeTexture(ref g_DesktopTexture)
    if g_CursorPatch.width
    {
        g_CursorTexture = g_App.renderer.addImage(g_CursorPatch)
    }

    defer
    {
        if g_CursorTexture.isValid()
        {
            g_App.renderer.removeTexture(ref g_CursorTexture)
        }
    }

    result.sf = try createCaptureOverlay()
    let sf = result.sf

    with let captureWnd = Wnd.create!{CaptureRectWnd}(sf.wnd)
    {
        .main        = main
        .cursor      = Cursor.from(CursorShape.Cross)
        .focusPolicy = .Click

        // It covers every monitor and shows no focus: gaining it must not paint them again.
        .wndFlags |= .NoFocusPaint
        .setPosition(0, 0, sf.size().x, sf.size().y)
    }

    captureWnd.createHints()

    sf.setView(captureWnd)
    captureWnd.setFocus()
    sf.show()
    sf.bringToFront()
    captureWnd.captureMouse()

    if not waitForCapture()
    {
        // An abandoned new selection does not erase the Last Area shortcut.
        g_StartGrabX = previousArea.x
        g_StartGrabY = previousArea.y
        g_EndGrabX   = previousArea.right()
        g_EndGrabY   = previousArea.bottom()
        sf.destroy()
        result.sf = null
    }
    else
    {
        result.target = CaptureTarget.create(desktopToScreenRect(getGrabRect()),
                                             g_CaptureAnchored ? g_CaptureWindow.nativeWindow : 0)
    }

    return result
}

// Windows owns the published image after exit. X11 can lose the selection with its owner.
const ClipboardSurvivesExit = #os == Swag.TargetOs.Windows

enum CaptureClipboardResult
{
    None
    Copied
    CopiedAndQuit
}

// A completed capture goes into the editor, can be copied, or may leave neither result.
struct CaptureResult
{
    capture:     maybe *Capture
    clipboard:   CaptureClipboardResult
    fromInPlace: bool
}

// The in-place editor positions the capture over the frozen virtual desktop.
func createCaptureDraft(img: Image, grabRect: Math.Rectangle)->*Capture
{
    with let capture = Memory.new!{Capture}()
    {
        .width          = cast(s32, grabRect.width)
        .height         = cast(s32, grabRect.height)
        .backImg        = img
        .backImagePos.x = -grabRect.x
        .backImagePos.y = -grabRect.y
        .inPlaceEdit    = true
        .setScreenSource(g_CaptureWindow)
    }

    return capture
}

func performInPlaceEdit(capture: *Capture, surface: *Surface, main: *MainWnd, target: CaptureTarget)->CaptureResult fail
{
    let inPlaceWnd = InPlaceEditWnd.create(capture, main, surface.wnd)
    surface.setView(inPlaceWnd)
    inPlaceWnd.createInPlaceLens()
    if surface.isHidden
    {
        surface.show()
        surface.bringToFront()
    }

    inPlaceWnd.newMain.fileDlgState = main.fileDlgStateInPlace

    var accepted: bool
    scope
    {
        g_App.setGlobalHotKeysEnabled(false)
        defer g_App.setGlobalHotKeysEnabled()
        accepted = waitForCapture()
    }

    // The overlay closes here, and stays in memory until the command returns.
    main.fileDlgStateInPlace = inPlaceWnd.newMain.fileDlgState
    let clipboard = inPlaceWnd.clipboard
    inPlaceWnd.editWnd.editView.capture = null
    if capture.backTexture.isValid()
    {
        inPlaceWnd.app().renderer.removeTexture(ref capture.backTexture)
    }

    // The hidden window the overlay belongs to stands beside the main one: it goes after it.
    let owner = inPlaceWnd.newMain
    surface.destroy()
    owner.destroy()
    if not accepted
    {
        Memory.delete(capture)
        return {clipboard: clipboard}
    }

    if g_CaptureMedia != .Picture
    {
        return {capture: try recordZone(main, capture, target)}
    }

    return {capture: capture, fromInPlace: true}
}

// Records the zone `zone` was taken from, where it now stands, and returns the new timed
// capture, or null when nothing was kept. Picture annotations do not enter the recording.
// `zone` is freed.
func recordZone(main: *MainWnd, zone: *Capture, chosen: CaptureTarget)->maybe *Capture fail
    where result from nothing
    where ends zone
{
    defer Memory.delete(zone)

    let area       = Math.Rectangle{-zone.backImagePos.x, -zone.backImagePos.y, cast(f32, zone.width), cast(f32, zone.height)}
    var target     = chosen
    let screenArea = desktopToScreenRect(area)
    target.offset.x += screenArea.x - target.area.x
    target.offset.y += screenArea.y - target.area.y
    target.area     = screenArea

    // The preparation bar can change the attachment after the rectangle was selected.
    if g_CaptureWindow.nativeWindow
    {
        target = CaptureTarget.create(screenArea, g_CaptureAnchored ? g_CaptureWindow.nativeWindow : 0)
    }

    // The picture of the desktop does not wait for the end of the recording.
    zone.backImg.release()

    var result: maybe *Capture
    if g_CaptureMedia == .Video
    {
        result = try Recorder.recordVideo(main, target, prepare: true)
    }
    else
    {
        result = try Recorder.record(main, target)
    }

    if not result
    {
        return null
    }

    // The picture draft stays intact while choosing a medium, but its annotations are not
    // part of a screen recording. The zone owns and releases them after recording ends.
    return result
}

func captureRect(main: *MainWnd, destination: PictureDestination)->CaptureResult fail
    where ends any LinePathList
    where ends main
{
    defer clearCursorPatch()
    var {img, sf, target} = try performScreenCapture(main)
    if not sf
    {
        return {}
    }

    if g_CaptureMedia == .Video
    {
        // A recording can last for hours: the picture of the desktop does not wait for its end.
        sf.destroy()
        img.release()
        return {capture: try Recorder.recordVideo(main, target, prepare: true)}
    }

    let capture = createCaptureDraft(img, getGrabRect())
    if main.captureOptions.captureCursor
    {
        setCursorIn(ref capture.backImg, true)
    }

    if g_CaptureMedia == .Picture and destination != .InPlace
    {
        capture.cropToGrab()
        sf.destroy()
        return {capture: capture}
    }

    return try performInPlaceEdit(capture, sf, main, target)
}

func captureFixedPicture(main: *MainWnd, target: CaptureTarget, destination: PictureDestination)->CaptureResult fail
    where ends any LinePathList
    where ends main
{
    let desktopBounds = Math.Rectangle{g_DesktopX, g_DesktopY, g_ScreenWidth, g_ScreenHeight}
    let area = Math.Rectangle.intersect(target.resolve().area, desktopBounds)
    if area.isEmpty()
    {
        return try captureRect(main, destination)
    }

    let drawCursor = main.captureOptions.captureCursor
    if destination == .InPlace
    {
        let desktop = try getDesktopImage(drawCursor)
        let surface = try createCaptureOverlay()
        let draft   = createCaptureDraft(desktop, screenToDesktopRect(area))
        return try performInPlaceEdit(draft, surface, main, target)
    }

    // Direct destinations only need the requested pixels. The in-place view above keeps the
    // surrounding desktop visible to put the capture in context.
    let img = try getScreenRectImage(drawCursor, cast(s32, area.x), cast(s32, area.y), cast(s32, area.width), cast(s32, area.height))
    with let capture = Memory.new!{Capture}()
    {
        .width, .widthOrg   = img.width
        .height, .heightOrg = img.height
        .backImg = img
        .setScreenSource(g_CaptureWindow)
    }

    return {capture: capture}
}

// Sets the grab rectangle for a non-interactive capture mode.
//
// Returns false when the mode has no fixed rectangle, or when `monitorIndex` names no
// connected monitor: the caller then falls back to the interactive selector.
func setGrabBounds(main: *MainWnd, captureMode: CaptureMode, monitorIndex: u64)->bool
{
    switch captureMode
    {
    case .FullScreen:
        g_StartGrabX, g_StartGrabY = 0
        g_EndGrabX = g_ScreenWidth
        g_EndGrabY = g_ScreenHeight

    case .ActiveWindow:
        let window = getBackgroundWindow()
        let r      = screenToDesktopRect(window.rect)
        if r.isEmpty()
        {
            return false
        }

        g_CaptureWindow   = window.info
        g_CaptureAnchored = window.info.nativeWindow != 0
        g_StartGrabX      = r.x
        g_StartGrabY      = r.y
        g_EndGrabX        = r.right()
        g_EndGrabY        = r.bottom()

    case .Monitor:
        if monitorIndex >= main.monitors.count
        {
            return false
        }

        let rect = screenToDesktopRect(main.monitors[monitorIndex].physicalBounds)
        g_StartGrabX = rect.x
        g_StartGrabY = rect.y
        g_EndGrabX   = rect.x + rect.width
        g_EndGrabY   = rect.y + rect.height

    case .LastArea:
        if g_EndGrabX == g_StartGrabX or g_EndGrabY == g_StartGrabY
        {
            return false
        }

        let rect       = getGrabRect()
        let screenRect = Math.Rectangle{g_DesktopX + rect.x, g_DesktopY + rect.y, rect.width, rect.height}
        g_CaptureWindow   = getCaptureWindowForRect(unwrap main.surface, screenRect)
        g_CaptureAnchored = g_CaptureWindow.nativeWindow != 0

    case .Area:
        return false
    }

    return true
}

// Runs one capture in `captureMode`, `monitorIndex` naming the monitor of `.Monitor`.
func screenShot(main: *MainWnd, captureMode: CaptureMode, monitorIndex: u64 = 0, quitAfterCopy = false) fail
{
    var platformScope = beginCapturePlatformScope()
    defer platformScope.close()

    // Capture overlays temporarily hide the workspace; they never change its mode.
    main.closeResidentNotice()
    main.residentPanel?.close()

    // Keep the editor out of the desktop pixels unless the option says otherwise.
    let surface       = unwrap main.surface
    let restoreEditor = main.captureOptions.hideEditorBefore and not surface.isHidden and not surface.isMinimized
    if restoreEditor
    {
        surface.hide()
    }

    defer #fail
    {
        restoreCaptureWorkspace(main, restoreEditor)
    }

    // Let the configured capture delay elapse before reading the desktop.
    if main.captureOptions.delay
    {
        Threading.Thread.sleep(Time.Duration.fromSeconds(main.captureOptions.delay))
    }

    g_DesktopX        = Env.getSystemMetric(.DesktopX)
    g_DesktopY        = Env.getSystemMetric(.DesktopY)
    g_ScreenWidth     = Env.getSystemMetric(.DesktopWidth)
    g_ScreenHeight    = Env.getSystemMetric(.DesktopHeight)
    g_CaptureWindow   = {}
    g_CaptureAnchored = false

    let picture     = g_CaptureMedia == .Picture
    let destination = quitAfterCopy ? PictureDestination.Clipboard : main.captureOptions.pictureDestination
    var result: CaptureResult
    let interactiveSelection = not setGrabBounds(main, captureMode, monitorIndex)
    if interactiveSelection
    {
        result = try captureRect(main, destination)
    }
    else
    {
        let grabRect = getGrabRect()
        let wGrab    = Math.max(grabRect.width, 8)
        let hGrab    = Math.max(grabRect.height, 8)
        let target   = CaptureTarget.create(desktopToScreenRect({grabRect.x, grabRect.y, wGrab, hGrab}),
                                            g_CaptureAnchored ? g_CaptureWindow.nativeWindow : 0)

        if g_CaptureMedia == .Video
        {
            let screenSelection = captureMode == .Monitor or captureMode == .FullScreen
            let screenIndex     = captureMode == .FullScreen ? Swag.U64.Max : monitorIndex
            result.capture = try Recorder.recordVideo(main, target, prepare: true, screenSelection: screenSelection, screenIndex: screenIndex)
        }
        else if g_CaptureMedia == .Animation
        {
            result.capture = try Recorder.record(main, target)
        }
        else
        {
            result = try captureFixedPicture(main, target, destination)
        }
    }

    if let image = result.capture where picture and destination == .Clipboard
    {
        let copied = main.copyScreenshot(image.backImg)
        Memory.delete(image)
        result.capture = null
        if not copied
        {
            restoreCaptureWorkspace(main, restoreEditor)
            MessageDlg.error(main.workspaceSurface(), appStrings().msg_FailedCopyCapture)
            return
        }

        result.clipboard = quitAfterCopy ? .CopiedAndQuit : .Copied
    }

    let capture = result.capture
    if capture
    {
        main.showWindow()
        main.newCapture(capture.backImg, "", capture)
        if result.fromInPlace and main.editWnd.getCapture() == capture
        {
            main.rememberInPlaceOutput(ActionInPlace.Editor)
        }

        return
    }

    if result.clipboard == .CopiedAndQuit
    {
        main.postCommandEvent(ActionGlobal.Exit)
        return
    }

    restoreCaptureWorkspace(main, restoreEditor)
    if result.clipboard == .Copied
    {
        let texts = appStrings()
        if main.workspace == .Resident
        {
            main.showResidentNotice(texts.msg_Copied, "", preview: main.clipboardPreview)
        }
        else if main.workspace == .Editor
        {
            main.confirm(texts.msg_Copied)
        }
    }
}

func restoreCaptureWorkspace(main: *MainWnd, restoreEditor: bool)
    where ends any Application
    where ends any TrayNotice.sigDismissed
{
    if main.workspace == .Hub
    {
        main.showHub()
    }
    else if main.workspace == .Editor and restoreEditor
    {
        main.surface?.show()
    }
}
