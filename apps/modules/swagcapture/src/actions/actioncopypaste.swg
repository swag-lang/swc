using Gui, Core

// The clipboard commands on forms and on the image inside a form.
struct ActionCopyPaste {}

impl ActionCopyPaste
{
    const CommandPrefix = "capture.clipboard."

    const Copy             = "capture.clipboard.copy"
    const Paste            = "capture.clipboard.paste"
    const Cut              = "capture.clipboard.cut"
    const PasteImageInside = "capture.clipboard.pasteImageInside"
    const CopyAsImage      = "capture.clipboard.copyAsImage"
    const Duplicate        = "capture.clipboard.duplicate"
}

impl IActionUI for ActionCopyPaste
{
    acceptOwnCmdIds()

    mtd impl update(cxt: ActionContext, evt: *CommandStateEvent)->bool
    {
        let main    = mainWndOf(cxt)
        let capture = main.getCapture()
        let hasSel  = not main.libraryMode and capture and capture.selection.count

        switch cxt.id
        {
        case .Copy:
            evt.updatedFields |= .Disabled | .Name | .Icon
            evt.disabled      = not hasSel or capture!.isPrivate()
            evt.name          = appStrings().act_Copy
            evt.icon          = main.theme().icon(.Copy)

        case .Cut:
            evt.updatedFields |= .Disabled | .Name | .Icon
            evt.disabled      = not hasSel or capture!.isPrivate()
            evt.name          = appStrings().act_Cut
            evt.icon          = main.theme().icon(.Cut)

        case .Paste:
            evt.updatedFields |= .Disabled | .Name | .Icon

            // The library shows captures, not one to paste into.
            if not capture or main.libraryMode
            {
                evt.disabled = true
            }
            else if not Clipboard.hasTypedValue(#typeof(CaptureClipboardForms)) and not Clipboard.hasImage()
            {
                evt.disabled = true
                evt.reason   = appStrings().act_NothingToPaste
                evt.updatedFields.add(.Reason)
            }

            evt.name = appStrings().act_Paste
            evt.icon = main.theme().icon(.Paste)

        case .PasteImageInside:
            evt.updatedFields        |= .Icon | .Disabled | .Name | .Hidden
            evt.icon                 = cxt.wnd!.theme().icon(.Paste)
            evt.disabled, evt.hidden = true
            evt.name                 = appStrings().act_PasteInsideImage

            let hasImg = Clipboard.hasImage()
            if capture and hasSel
            {
                for it in capture.selection
                {
                    if capture.forms[it] is FormImage as image where image.kind == .Image
                    {
                        evt.hidden = false
                        if hasImg
                        {
                            evt.disabled = false
                            break
                        }
                    }
                }
            }

        case .CopyAsImage:
            evt.updatedFields |= .Disabled | .Name | .LongName | .Icon | .Hidden
            evt.hidden        = main.libraryMode
            evt.disabled      = not capture or
                                (capture.isPrivate() and capture.privateSourceLost) or
                                (capture.isTimed() and (capture.mediaMissing or main.exportBusy()))
            if capture and capture.media == .Video
            {
                evt.name     = appStrings().act_CopyVideo
                evt.longName = appStrings().act_CopyVideoToClipboard
            }
            else if capture and capture.media == .Animation
            {
                evt.name     = appStrings().act_CopyAnimation
                evt.longName = appStrings().act_CopyAnimationToClipboard
            }
            else
            {
                evt.name     = appStrings().act_CopyImage
                evt.longName = appStrings().act_CopyImageToClipboard
            }

            evt.icon = main.theme().icon(.Copy)

        case .Duplicate:
            evt.updatedFields |= .Disabled | .Name | .Icon
            evt.disabled      = not hasSel
            evt.name          = appStrings().act_Duplicate
            evt.icon          = main.theme().icon(.Duplicate)
        }

        return true
    }

    mtd impl execute(cxt: ActionContext)->bool
    {
        let main    = mainWndOf(cxt)
        let capture = unwrap main.getCapture()

        if capture.isPrivate() and (cxt.id == .Copy or cxt.id == .Cut)
        {
            return true
        }

        switch cxt.id
        {
        case .Copy:  capture.copy()
        case .Cut:   capture.cut()
        case .Paste: capture.paste()
        case .PasteImageInside: capture.pasteImageInside()

        // The library holds only the preview of a capture: its copy reads the whole capture first.
        case .CopyAsImage where main.libraryMode: main.copyLibraryImage(capture.file)
        case .CopyAsImage: main.copyCaptureToClipboard(capture)
        case .Duplicate:   capture.duplicate()
        }

        return true
    }
}
