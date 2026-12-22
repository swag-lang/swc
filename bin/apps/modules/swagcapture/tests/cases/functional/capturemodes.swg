#global private

using Swag, Core, Gui, Pixel

// Timed preparation cannot annotate, even outside the zone or through editor commands.
// Returning to Picture restores the draft without deleting its forms.
#test
{
    var host: Gui.Testing.HeadlessHost
    let editor = testSetupInPlace(ref host, dark: true)
    defer
    {
        g_CaptureMedia = .Picture
        g_Main?.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    let view    = editor.editWnd.editView
    let capture = unwrap editor.capture
    let count   = capture.forms.count
    Swag.require(count > 0)

    for media in [CaptureMedia.Video, CaptureMedia.Animation]
    {
        editor.setMedia(media)
        host.runFrames(1)
        let zone    = view.getCaptureRect()
        let outside = Math.Point{zone.x - 80, zone.y - 80}
        let width   = capture.width
        let height  = capture.height
        editor.newMain.editMode = .Draw
        host.drag(view.localToSurface(outside), view.localToSurface(outside + Math.Point{40, 30}))
        Swag.require(capture.width == width and capture.height == height)
        host.drag(view.localToSurface(Math.Point{zone.x + 40, zone.y + 40}), view.localToSurface(Math.Point{zone.x + 100, zone.y + 100}))
        host.doubleClick(view.localToSurface(Math.Point{zone.x + 50, zone.y + 50}))
        capture.selection.add(0)
        editor.newMain.sendCommandEvent(ActionSelection.DeleteSelection)
        editor.newMain.sendCommandEvent(ActionUndo.DoUndo)
        Swag.require(capture.forms.count == count and not view.isEditingText())
        for form in capture.forms
        {
            Swag.require(not capture.isFormShown(form))
        }

        // The bottom-right zone handle remains available while form editing is blocked.
        capture.selection.clear()
        host.runFrames(1)
        var preview = host.render(editor)
        Swag.require(preview.isValid())
        let current = view.getCaptureRect()
        host.moveMouse(view.localToSurface(Math.Point{current.right(), current.bottom()}))
        host.runFrames(1)
        Swag.require(capture.gizmo.hotAnchor != Swag.U32.Max)
        host.drag(view.localToSurface(Math.Point{current.right(), current.bottom()}),
                  view.localToSurface(Math.Point{current.right() + 20, current.bottom() + 20}))
        Swag.require(capture.width > width and capture.height > height)

        var chosen: bool
        host.app.sigFrame += func|host = ref host, chosen = ref chosen|(_)
        {
            if deref chosen
            {
                return
            }

            Swag.require(host.clickPopupMenuItem(ActionInPlace.Kind))
            deref chosen = true
        }

        host.clickWnd(unwrap editor.kindButton)
        host.app.sigFrame.clear()
        host.pumpPostedEvents()
        Swag.require(chosen and g_CaptureMedia == .Picture)
        Swag.require(capture.forms.count == count)
        for form in capture.forms
        {
            Swag.require(capture.isFormShown(form))
        }
    }
}

// Both save shortcuts of the in-place editor write the zone alone, from the main window's worker,
// and close the editor. The document commands of a linked picture have nothing to act on there.
#test
{
    for modifiers in [Input.KeyModifiers.Control, Input.KeyModifiers.CtrlShift]
    {
        var host: Gui.Testing.HeadlessHost
        let editor = testSetupInPlace(ref host, dark: true)
        defer
        {
            g_Main?.libWnd.requestClose()
            host.shutdown()
            g_Main = null
        }

        Swag.require(editor.newMain.sendComputeCommandStateEvent(ActionFile.UpdateLinkedImage).disabled)
        Swag.require(editor.newMain.sendComputeCommandStateEvent(ActionFile.SaveAsLinkedImage).disabled)

        let target = Testing.tempFilePath("capture-in-place-", ".png")
        defer discard catch File.delete(target)
        g_Exit = false
        host.acceptModalFileDialog(target)
        host.shortcut(.S, modifiers)
        Swag.require(host.autoHandled and g_Exit and not g_GrabDone)
        Swag.require(editor.newMain.imageWriteJob == null)
        if let job = editor.source.imageWriteJob
        {
            job.task.wait()
        }

        host.pump()
        let saved = expect Image.load(target)
        Swag.require(saved.width == 440 and saved.height == 240)
    }
}

// The shortcuts of the main window that open, create or bake a document leave the zone alone:
// they reached a recent strip the in-place editor does not have. Quitting only leaves the editor.
#test
{
    var host: Gui.Testing.HeadlessHost
    let editor = testSetupInPlace(ref host, dark: true)
    defer
    {
        g_Main?.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    let capture = unwrap editor.capture
    let count   = capture.forms.count
    let ids     = [
        ActionFile.NewImage, ActionFile.NewFromClipboard, ActionFile.OpenImage,
        ActionFile.DupCapture, ActionFile.Print, ActionFile.UpdateLinkedImage,
        ActionFile.DeleteCapture, ActionFlatten.Flatten, ActionFlatten.FlattenAll,
        ActionImage.RotateImageLeft, ActionOptions.Options, ActionGlobal.ShowLibrary,
        ActionCapture.Area]
    for id in ids
    {
        Swag.require(editor.sendComputeCommandStateEvent(id).disabled, id)
    }

    // The buttons of the bar answer to identifiers of their own.
    editor.updateCommandState()
    for id in ["capture.inPlace.saveButton", "capture.inPlace.outputButton", "capture.inPlace.outputMenuButton"]
    {
        let button = unwrap editor.bar.childById(id)
        Swag.require(button.isEnabled(), id)
    }

    g_Exit = false
    discard Clipboard.addImage(Image.create(18, 12, .BGRA8))
    for key in [Input.Key.N, .O, .P]
    {
        host.shortcut(key, .Control)
    }

    for key in [Input.Key.N, .D, .T]
    {
        host.shortcut(key, .CtrlShift)
    }

    host.shortcut(.O, .CtrlAlt)
    Swag.require(not g_Exit and editor.newMain.getCapture() == capture and capture.forms.count == count)
    Swag.require(capture.width == 440 and capture.height == 240)

    // The commands that annotate the zone, and its copy, still answer.
    host.shortcut(.A, .Control)
    Swag.require(capture.selection.count == count)
    host.shortcut(.D, .Control)
    Swag.require(capture.forms.count == 2 * count)
    host.shortcut(.Z, .Control)
    Swag.require(capture.forms.count == count)
    host.shortcut(.A, .CtrlShift)
    let copied = Clipboard.getImage()
    Swag.require(copied.width == 440 and copied.height == 240)

    // So does the context menu, whose submenus carry icons of the application.
    let view = editor.editWnd.editView
    let zone = view.getCaptureRect()
    host.shortcut(.A, .Control)
    host.clickPopupMenuItemWhenShown(ActionCopyPaste.Duplicate)
    host.click(view.localToSurface(Math.Point{zone.x + 20, zone.y + 20}), .Right)
    Swag.require(host.autoHandled and capture.forms.count == 2 * count)

    Swag.require(not g_Exit)
    host.shortcut(.F4, .Alt)
    Swag.require(g_Exit and not g_GrabDone)
}
