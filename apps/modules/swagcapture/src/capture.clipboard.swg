using Core, Core.Errors, Gui

// Distance, in capture pixels, between a duplicated form and its original.
const DuplicateOffset = 16_s32

impl MainWnd
{
    mtd copyCaptureToClipboard(capture: *Capture)
        where ends any Application
        where .privateClipboardPolicy.root keeps capture
    {
        catch
        {
            if capture.isPrivate()
            {
                if not capture.privateSourceAvailable()
                {
                    return
                }

                try .copyPrivateCapture(capture)
            }
            else
            {
                try .copyMedia(capture)
            }
        } as e
        {
            MessageDlg.error(unwrap .surface, appStrings().msg_FailedCopyCapture, e)
        }
    }

    // Copies the whole picture at once, or exports the recording in the background to a file the
    // clipboard then offers. The caller keeps `capture`.
    internal mtd copyMedia(capture: *Capture) fail
        where ends any Application
    {
        if not capture.isTimed()
        {
            Cursor.activateWait()
            Clipboard.addImage(capture.toImage())
            .confirm(appStrings().msg_Copied)
            return
        }

        if .mediaExportJob
        {
            fail InvalidFormatError{"another recording is being exported"}
        }

        // Every copy has its own file: an earlier one may still be pasted, or open in a player.
        let folder = Path.combine(Env.getSpecialDirectory(.Temp).toString(), "Swag Capture")
        try Directory.create(folder, recurse: true)
        let source = capture.media == .Video ? capture.file : capture.displayName()
        var name   = Format.toString("%-%", Path.fileNameWithoutExtension(source) orelse "recording", Guid128.random())
        name += capture.media == .Video ? ".mp4" : ".gif"
        .reportProgress(appStrings().msg_CopyingRecording)
        .startMediaExport(capture, Path.combine(folder, name), .Clipboard)
    }

    private mtd copyPrivateCapture(capture: *Capture) fail
    {
        if not capture.isTimed()
        {
            Cursor.activateWait()
            if not Clipboard.addImage(capture.toImage(), remember: false)
            {
                fail InvalidFormatError{}
            }

            .checkPrivateClipboard()
            .confirm(appStrings().msg_Copied)
            return
        }

        let source = capture.mediaFile()
        if capture.canCopyOriginalVideo()
        {
            try .offerPrivateFile(source, source, capture.privateSource, temporary: false)
            return
        }

        if .mediaExportJob
        {
            fail InvalidFormatError{"another recording is being exported"}
        }

        // The file clipboard needs a path that survives until paste. Keep the payload on
        // the same protected mount and retire it when the clipboard is replaced.
        var name = Format.toString(".swag-clipboard-%", Guid128.random())
        name += capture.media == .Video ? ".mp4" : ".gif"
        .reportProgress(appStrings().msg_CopyingRecording)
        .startMediaExport(capture, Path.combine(Path.directoryName(source), name), .Clipboard)
    }

    // Puts `path` on the clipboard for as long as the mount of `source` stays there. A `temporary`
    // file is deleted when another copy replaces it, and when it cannot be offered.
    internal mtd offerPrivateFile(source, path: String, policy: File.MountPrivacy, temporary: bool) fail
    {
        defer #fail if temporary
        {
            discard catch File.delete(path)
        }

        if not Clipboard.setFiles([path], remember: false)
        {
            fail InvalidFormatError{}
        }

        .checkPrivateClipboard()
        .privateClipboardSource    = source
        .privateClipboardPath      = path
        .privateClipboardPolicy    = policy
        .privateClipboardVersion   = temporary ? (catch File.version(path) orelse File.Version{}) : {}
        .privateClipboardTemporary = temporary

        // The capture may be closed by now: the payload is watched all the same.
        .refreshPrivacyIndicator(.editWnd.getCapture())
        .confirm(appStrings().msg_Copied)
    }

    mtd checkPrivateClipboard(closing = false)
    {
        if .privateClipboardPath.isEmpty()
        {
            return
        }

        let paths   = Clipboard.getFiles()
        let current = paths.count == 1 and Path.equals(paths[0], .privateClipboardPath)
        let policy  = File.MountPrivacy.query(.privateClipboardSource)
        let mounted = policy.channel == .privateClipboardPolicy.channel and policy.instance == .privateClipboardPolicy.instance
        if current and mounted and not closing
        {
            return
        }

        if current
        {
            Clipboard.clear()
        }

        if .privateClipboardTemporary
        {
            let version = catch File.version(.privateClipboardPath) orelse File.Version{}
            if mounted or version.sameFile(.privateClipboardVersion)
            {
                discard catch File.delete(.privateClipboardPath)
            }
        }

        .privateClipboardPath.clear()
        .privateClipboardSource.clear()
        .privateClipboardPolicy    = {}
        .privateClipboardVersion   = {}
        .privateClipboardTemporary = false
    }
}

impl Capture
{
    // Puts the selected forms on the clipboard as Swag Capture forms; the first plain picture
    // among them also goes as a bitmap for other applications.
    mtd copy()
    {
        if .isPrivate()
        {
            return
        }

        var payload: CaptureClipboardForms

        var imgDone = false
        for s in .selection
        {
            let itf = .forms[s]

            // The first plain picture also travels as a bitmap, for the applications that
            // cannot read forms.
            if itf is FormImage as fimg where not imgDone and fimg.kind == .Image and fimg.image.isValid()
            {
                imgDone = true
                Clipboard.addImage(fimg.image)
            }

            payload.add(itf)
        }

        Clipboard.addTypedValue(ref payload, #typeof(payload))
    }

    mtd cut()
    {
        if .isPrivate()
        {
            return
        }

        .copy()
        .pushUndo(.newUndo(.DeleteSelection))
    }

    mtd pasteImageInside()
    {
        let image = Clipboard.getImage()
        if not image.isValid()
        {
            return
        }

        let undo = .newUndo(.SetImageInside)
        undo.newImg = image
        .pushUndo(undo)
        .selectionHasChanged()
    }

    mtd clearImageInside()
    {
        .pushUndo(.newUndo(.SetImageInside))
        .selectionHasChanged()
    }

    // Pastes the clipboard as one undoable step: Swag Capture forms when it holds some, otherwise
    // an image as a new image form. The pasted forms are centered on the mouse and selected.
    mtd paste()
        where ends .selection
    {
        var result:  Array!{IForm}
        var payload: CaptureClipboardForms
        if Clipboard.getTypedValue(ref payload, #typeof(payload))
        {
            result = payload.toForms(me)
        }
        else
        {
            let image = Clipboard.getImage()
            if image.isValid()
            {
                with let formImg = Memory.new!{FormImage}()
                {
                    .w             = image.width
                    .h             = image.height
                    .image         = image
                    .borderColor.a = 0
                    .backColor.a   = 0
                }

                result.add(formImg)
            }
            else
            {
                return
            }
        }

        // Pasted copies keep their internal grouping but must not re-join the originals
        // (or collide with groups from another capture file), so mint fresh ids.
        .remapGroups(result)

        var boundRect: Math.Rectangle

        for itf, idx in result
        {
            itf.setup(me)
            let bound = itf.boundRect()
            if idx == 0
            {
                boundRect = bound
            }
            else
            {
                boundRect.combine(bound)
            }
        }

        // Center the pasted forms on the mouse.
        let editView = unwrap .editView
        var pt       = editView.app().mouse.position()
        pt   = editView.screenToSurface(pt)
        pt   = editView.surfaceToLocal(pt)
        pt   += editView.scrollPos
        pt.x -= .paintRect.x
        pt.y -= .paintRect.y
        let zoom = .paintRect.width / .width
        pt.x /= zoom
        pt.y /= zoom

        let dx = -boundRect.x + pt.x - (boundRect.width * 0.5)
        let dy = -boundRect.y + pt.y - (boundRect.height * 0.5)
        for itf in result
        {
            itf.moveForm(cast(s32, dx), cast(s32, dy))
        }

        .addNewForms(result)
    }

    // Duplicates the selected forms as one undoable step. The copies stand a little below and to
    // the right of their originals and become the selection; the clipboard is left alone.
    mtd duplicate()
        where ends .selection
    {
        var payload: CaptureClipboardForms
        for s in .selection
        {
            payload.add(.forms[s])
        }

        var result = payload.toForms(me)
        .remapGroups(result)
        for itf in result
        {
            itf.setup(me)
            itf.moveForm(DuplicateOffset, DuplicateOffset)
        }

        .addNewForms(result)
    }

    // Adds `forms` on top of the capture as one undoable step and makes them the selection.
    private mtd addNewForms(forms: Array!{IForm})
    {
        let undo = .newUndo(.CreateForm)
        undo.oldForms = forms

        let countBefore = .forms.count
        .pushUndo(undo)

        .selection.clear()
        for i in undo.oldForms.count
        {
            .selection.add(countBefore + i)
        }

        .selectionHasChanged()
    }
}
