using Gui, Core, Pixel

// The commands that take a screenshot: the capture modes, the per-monitor captures, and where
// the result goes.
struct ActionCapture {}

impl ActionCapture
{
    const CommandPrefix = "capture.screen."

    const DoIt               = "capture.screen.doIt"
    const Repeat             = "capture.screen.repeat"
    const Area               = "capture.screen.area"
    const CopyAreaAndQuit    = "capture.screen.copyAreaAndQuit"
    const Record             = "capture.screen.record"
    const RecordVideo        = "capture.screen.recordVideo"
    const RecordScreen       = "capture.screen.recordScreen"
    const RecordActiveWindow = "capture.screen.recordActiveWindow"
    const CancelRecording    = "capture.screen.cancelRecording"
    const LastArea           = "capture.screen.lastArea"
    const FullScreen         = "capture.screen.fullScreen"
    const ActiveWnd          = "capture.screen.activeWnd"
    const HideEditor         = "capture.screen.hideEditor"
    const CaptureCursor      = "capture.screen.captureCursor"
    const ToInPlace          = "capture.screen.toInPlace"
    const ToEditor           = "capture.screen.toEditor"
    const ToClipboard        = "capture.screen.toClipboard"

    // The same still-image commands run from the hub, the editor and global shortcuts.
    func pictureTarget(id: WndId)->struct {found: bool, mode: CaptureMode, monitor: u64}
    {
        switch id
        {
        case ActionCapture.Area, ActionCapture.DoIt: return {found: true, mode: .Area, monitor: 0}
        case ActionCapture.LastArea:   return {found: true, mode: .LastArea, monitor: 0}
        case ActionCapture.FullScreen: return {found: true, mode: .FullScreen, monitor: 0}
        case ActionCapture.ActiveWnd:  return {found: true, mode: .ActiveWindow, monitor: 0}
        }

        let monitor = screenIndex(id)
        return {found: monitor != Swag.U64.Max, mode: .Monitor, monitor: monitor}
    }

    func destination(id: WndId)->struct {found: bool, value: PictureDestination}
    {
        switch id
        {
        case ActionCapture.ToClipboard: return {found: true, value: .Clipboard}
        case ActionCapture.ToInPlace:   return {found: true, value: .InPlace}
        case ActionCapture.ToEditor:    return {found: true, value: .Editor}
        }

        return {found: false, value: .InPlace}
    }

    // The per-monitor commands are minted from the live monitor list rather than
    // declared one by one, so the fifth monitor of a machine is as addressable as the
    // first. A `WndId` is a borrowed string that a menu item and a queued command event
    // both outlive, so the ids are cached here and kept for the process lifetime; there
    // is one per monitor, so the cache stays a handful of entries.
    private var screenIds:       Array!{String}
    private var recordScreenIds: Array!{String}

    // Returns the command id capturing the monitor at `index` in `MainWnd.monitors`.
    func screenId(index: u64)->WndId
    {
        if screenIds.count <= index
        {
            screenIds.reserve(index + 1)
            while screenIds.count <= index
            {
                screenIds.add(Format.toString("%screen%", CommandPrefix, screenIds.count))
            }
        }

        return screenIds[index]
    }

    // Returns the monitor `id` captures, or `Swag.U64.Max` when it captures no monitor.
    func screenIndex(id: WndId)->u64
    {
        for ref minted, index in screenIds where deref minted == id
        {
            return index
        }

        return Swag.U64.Max
    }

    // Returns the command that records monitor `index` as a video.
    func recordScreenId(index: u64)->WndId
    {
        if recordScreenIds.count <= index
        {
            recordScreenIds.reserve(index + 1)
            while recordScreenIds.count <= index
            {
                recordScreenIds.add(Format.toString("%recordScreen%", CommandPrefix, recordScreenIds.count))
            }
        }

        return recordScreenIds[index]
    }

    // Returns the recorded monitor, or `Swag.U64.Max` for another command.
    func recordScreenIndex(id: WndId)->u64
    {
        for ref minted, index in recordScreenIds where deref minted == id
        {
            return index
        }

        return Swag.U64.Max
    }
}

impl IActionUI for ActionCapture
{
    acceptOwnCmdIds()

    mtd impl update(cxt: ActionContext, evt: *CommandStateEvent)->bool
    {
        let main = mainWndOf(cxt)

        // A per-monitor command names its monitor by index. The entry stays visible but
        // disabled when that monitor was disconnected after the menu was built.
        let monitor = ActionCapture.screenIndex(cxt.id)
        if monitor != Swag.U64.Max
        {
            evt.updatedFields |= .Name | .Icon | .Disabled
            evt.disabled      = monitor >= main.monitors.count
            evt.name          = evt.disabled
                                ? Format.toString(appStrings().act_CaptureMonitor, monitor + 1)
                                : Format.toString(appStrings().act_CaptureMonitorSize,
                                                  monitor + 1,
                                                  main.monitors[monitor].bounds.width,
                                                  main.monitors[monitor].bounds.height)
            evt.icon = main.monitorGlyph(monitor, recording: false)
            return true
        }

        let recordedMonitor = ActionCapture.recordScreenIndex(cxt.id)
        if recordedMonitor != Swag.U64.Max
        {
            evt.updatedFields |= .Name | .Icon | .Disabled
            evt.disabled      = not g_Recorder and recordedMonitor >= main.monitors.count
            evt.name          = g_Recorder ? appStrings().act_StopRecording : evt.disabled
                                ? Format.toString(appStrings().act_RecordMonitor, recordedMonitor + 1)
                                : Format.toString(appStrings().act_RecordMonitorSize,
                                                  recordedMonitor + 1,
                                                  main.monitors[recordedMonitor].bounds.width,
                                                  main.monitors[recordedMonitor].bounds.height)
            evt.icon = g_Recorder ? main.theme().icon(.Stop) : main.monitorGlyph(recordedMonitor, recording: true)
            return true
        }

        switch cxt.id
        {
        case .DoIt:
            evt.updatedFields |= .Name | .Icon
            evt.name = appStrings().ui_MenuCapture
            evt.icon = main.icon(.Capture)

        // The capture control of the top strip names the last capture taken, and takes it again.
        case .Repeat:
            let last = main.sendComputeCommandStateEvent(main.lastCaptureCommand())
            evt.updatedFields |= .Name | .Icon | .Disabled
            evt.name          = last.name
            evt.icon          = last.icon
            evt.disabled      = last.disabled

        case .Area:
            evt.updatedFields |= .Name | .Icon
            evt.name = appStrings().act_CaptureArea
            evt.icon = main.icon(.CaptureArea)

        case .CopyAreaAndQuit:
            evt.updatedFields |= .Name | .Icon | .Disabled | .Hidden
            evt.name          = appStrings().act_CopyAreaAndQuit
            evt.icon          = main.theme().icon(.Copy)
            evt.hidden        = not ClipboardSurvivesExit
            evt.disabled      = evt.hidden or g_Recorder != null

        case .Record:
            evt.updatedFields |= .Name | .Icon
            evt.name = g_Recorder ? appStrings().act_StopRecording : appStrings().act_RecordAnimation
            evt.icon = g_Recorder ? main.theme().icon(.Stop) : kindIcon(main, main.theme(), .Animation)

        case .RecordVideo:
            evt.updatedFields |= .Name | .Icon
            evt.name = g_Recorder ? appStrings().act_StopRecording : appStrings().act_RecordVideo
            evt.icon = g_Recorder ? main.theme().icon(.Stop) : kindIcon(main, main.theme(), .Video)

        case .RecordScreen:
            evt.updatedFields |= .Name | .Icon
            evt.name = g_Recorder ? appStrings().act_StopRecording : appStrings().act_RecordScreen
            evt.icon = g_Recorder ? main.theme().icon(.Stop) : main.icon(.RecordScreen)

        case .RecordActiveWindow:
            evt.updatedFields |= .Name | .Icon
            evt.name = g_Recorder ? appStrings().act_StopRecording : appStrings().act_RecordActiveWindow
            evt.icon = g_Recorder ? main.theme().icon(.Stop) : main.icon(.RecordWindow)

        case .CancelRecording:
            evt.updatedFields |= .Name | .Icon | .Disabled | .Hidden | .RenderingHint
            evt.name          = appStrings().act_CancelRecording
            evt.icon          = main.theme().icon(.WndClose)
            evt.disabled      = g_Recorder == null
            evt.hidden        = evt.disabled
            evt.renderingHint |= .Critical

        case .LastArea:
            evt.updatedFields |= .Name | .Icon
            evt.name = appStrings().act_CaptureLastArea
            evt.icon = main.icon(.LastArea)

        case .FullScreen:
            evt.updatedFields |= .Name | .Icon
            evt.name = appStrings().act_CaptureFullScreen
            evt.icon = main.icon(.FullScreen)

        case .ActiveWnd:
            evt.updatedFields |= .Name | .Icon
            evt.name = appStrings().act_CaptureActiveWindow
            evt.icon = main.icon(.ActiveWindow)

        case .HideEditor:
            evt.updatedFields |= .Name | .Checked | .Icon
            evt.icon          = main.theme().icon(.Minimize)
            evt.name          = appStrings().act_HideEditorBefore
            evt.checked       = main.captureOptions.hideEditorBefore
            evt.accepted      = true

        case .CaptureCursor:
            evt.updatedFields |= .Name | .Checked | .Icon
            evt.icon          = main.icon(.Select)
            evt.name          = appStrings().act_CaptureCursor
            evt.checked       = main.captureOptions.captureCursor
            evt.accepted      = true

        case .ToInPlace:
            evt.updatedFields |= .Name | .Checked | .Icon
            evt.icon          = main.icon(.Draw)
            evt.name          = appStrings().act_EditInPlace
            evt.checked       = main.captureOptions.pictureDestination == .InPlace
            evt.accepted      = true

        case .ToEditor:
            evt.updatedFields |= .Name | .Checked | .Icon
            evt.icon          = main.theme().icon(.OpenExternal)
            evt.name          = appStrings().act_SendToEditor
            evt.checked       = main.captureOptions.pictureDestination == .Editor
            evt.accepted      = true

        case .ToClipboard:
            evt.updatedFields |= .Name | .Checked | .Icon
            evt.icon          = main.theme().icon(.Copy)
            evt.name          = appStrings().act_SendToClipboard
            evt.checked       = main.captureOptions.pictureDestination == .Clipboard
            evt.accepted      = true
        }

        return true
    }

    mtd impl execute(cxt: ActionContext)->bool
    {
        let main = mainWndOf(cxt)

        let target = ActionCapture.pictureTarget(cxt.id)
        if target.found
        {
            if cxt.id != .DoIt and (target.mode == .Monitor or not g_Recorder)
            {
                main.lastCapture = cxt.id
            }

            main.captureScreen(target.mode, target.monitor)
            return true
        }

        let destination = ActionCapture.destination(cxt.id)
        if destination.found
        {
            if main.captureOptions.pictureDestination != destination.value
            {
                main.captureOptions.pictureDestination = destination.value
                main.residentPanel?.updatePictureChoices()
                main.saveAppState()
            }

            return true
        }

        let recordedMonitor = ActionCapture.recordScreenIndex(cxt.id)
        if recordedMonitor != Swag.U64.Max
        {
            if not g_Recorder
            {
                main.lastCapture = cxt.id
            }

            main.recordVideoScreen(.Monitor, recordedMonitor)
            return true
        }

        // The capture control of the top strip follows the last capture taken.
        switch cxt.id
        {
        case .CopyAreaAndQuit:
            if ClipboardSurvivesExit and not g_Recorder
            {
                main.captureScreen(.Area, quitAfterCopy: true)
            }

            return true

        case .Repeat:
            main.sendCommandEvent(main.lastCaptureCommand())
            return true

        case .Record, .RecordVideo, .RecordScreen, .RecordActiveWindow:
            if not g_Recorder
            {
                main.lastCapture = cxt.id
            }
        }

        switch cxt.id
        {
        case .Record:
            main.recordScreen()

        case .RecordVideo:
            main.recordVideoScreen()

        case .RecordScreen:
            main.recordVideoScreen(.Monitor, main.pointedMonitorIndex())

        case .RecordActiveWindow:
            main.recordVideoScreen(.ActiveWindow)

        case .CancelRecording:
            if g_Recorder
            {
                g_Recorder!.cancel()
            }

        case .HideEditor:
            main.captureOptions.hideEditorBefore = not main.captureOptions.hideEditorBefore

        case .CaptureCursor:
            main.captureOptions.captureCursor = not main.captureOptions.captureCursor
        }

        return true
    }
}

impl MainWnd
{
    // Opens `img` in the editor as a new capture, or as `from` when given, gives it a
    // library file, saves it, and adds it to the recent strip. `linked` names the
    // image file the capture came from.
    mtd newCapture(img: Image, linked: string = "", from: maybe *Capture = null, sourceKind = CaptureSourceKind.Unknown, privateSource: File.MountPrivacy = {})
    {
        if not img.isValid()
        {
            return
        }

        // An edit waits for the automatic save, which only writes the capture being edited.
        if let edited = .editWnd.getCapture() where edited != from and edited.changed
        {
            .flushCaptureSave()
            discard .recentWnd.saveEdited(edited)
        }

        var capture = from
        if not capture
        {
            var resolvedSourceKind = sourceKind
            if resolvedSourceKind == .Unknown
            {
                resolvedSourceKind = linked.count == 0 ? .Clipboard : .ImageFile
            }

            with capture = Memory.new!{Capture}()
            {
                .width, .widthOrg   = img.width
                .height, .heightOrg = img.height
                .backImg            = img
                .sourceKind         = resolvedSourceKind
                .capturedAt         = Time.DateTime.now()
                .privateSource      = privateSource
            }
        }

        // A recording already has its file, named like the frame file written beside it.
        with capture
        {
            .changed     = true
            .linkedImage = linked
            if not .isTimed() and not .isPrivate()
            {
                .file = Library.newFileName()
            }
        }

        .recentWnd.cancelRequestedSelection()
        .recentWnd.recentView.selected = Swag.U64.Max
        .editWnd.editView.setCapture(capture)
        .editWnd.show()
        .editWnd.editView.zoomToFit(false)

        if not capture.isPrivate()
        {
            capture.computePreview()
            .recentWnd.addRecent(capture.file, capture.preview, linked: linked, duration: capture.keptDuration())
            .recentWnd.recentView.selected = 0

            // Compressing a large picture takes long enough to be felt: a worker does it. The save
            // lane holds one document, so an unfinished save lands first.
            .flushCaptureSave()
            catch capture.scheduleSave(newFile: true)
            {
                MessageDlg.error(unwrap .surface, Format.toString(appStrings().msg_FailedSaveCapture, capture.file))
            }

            .recentWnd.updateRecent()
        }

        // Force edition mode
        if .libraryMode
        {
            .swapLibraryMode()
            .updateState()
        }
    }

    // Returns the command of the last capture taken, the area capture before the first; a monitor
    // that is no longer connected falls back to it too.
    mtd lastCaptureCommand()->WndId
    {
        if .lastCapture.isEmpty()
        {
            return ActionCapture.Area
        }

        // The per-monitor commands are minted from the monitor list; mint them before matching.
        for index in .monitors.count
        {
            discard ActionCapture.screenId(index)
            discard ActionCapture.recordScreenId(index)
        }

        let monitor = ActionCapture.screenIndex(.lastCapture)
        if monitor < .monitors.count
        {
            return ActionCapture.screenId(monitor)
        }

        let recordedMonitor = ActionCapture.recordScreenIndex(.lastCapture)
        if recordedMonitor < .monitors.count
        {
            return ActionCapture.recordScreenId(recordedMonitor)
        }

        for id in [ActionCapture.Area, ActionCapture.Record, ActionCapture.RecordVideo, ActionCapture.RecordScreen, ActionCapture.RecordActiveWindow, ActionCapture.LastArea, ActionCapture.FullScreen, ActionCapture.ActiveWnd] where .lastCapture == id
        {
            return id
        }

        return ActionCapture.Area
    }

    // Takes a picture of the screen in `mode`, `monitorIndex` naming the monitor of `.Monitor`.
    mtd captureScreen(mode: CaptureMode, monitorIndex: u64 = 0, quitAfterCopy = false)
    {
        g_CaptureMedia = .Picture
        catch screenShot(me, mode, monitorIndex, quitAfterCopy) as e { MessageDlg.error(.workspaceSurface(), appStrings().msg_FailedCaptureScreen, e) }
    }

    // Records an animation of an area chosen on the screen, or ends the recording in progress:
    // the command that starts a recording stops it.
    mtd recordScreen()
    {
        if g_Recorder
        {
            g_Recorder!.stop()
            return
        }

        g_CaptureMedia = .Animation
        catch screenShot(me, .Area) as e { MessageDlg.error(.workspaceSurface(), appStrings().msg_FailedRecordScreen, e) }
    }

    // Starts a screen recording with the selected video sound tracks.
    mtd recordVideoScreen(mode = CaptureMode.Area, monitorIndex: u64 = 0)
    {
        if g_Recorder
        {
            g_Recorder!.stop()
            return
        }

        g_CaptureMedia = .Video
        catch screenShot(me, mode, monitorIndex) as e { MessageDlg.error(.workspaceSurface(), appStrings().msg_FailedRecordScreen, e) }
    }

    // Starts a screen recording on the monitor under the pointer.
    mtd pointedMonitorIndex()->u64
    {
        let pointer = Input.mousePosition()
        for monitor, index in .monitors where monitor.physicalBounds.contains(pointer)
        {
            return index
        }

        return 0
    }
}
