// Distance, in capture pixels, between a duplicated form and its original.
const DuplicateOffset = 16_s32

impl Capture
{
    mtd copyAll() fail
    {
        if .isPrivate()
        {
            return
        }

        Cursor.activateWait()
        if .media == .Video
        {
            try .copyVideo()
        }
        else if .isTimed()
        {
            try .copyAnimation()
        }
        else
        {
            Clipboard.addImage(.toImage())
        }
    }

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
