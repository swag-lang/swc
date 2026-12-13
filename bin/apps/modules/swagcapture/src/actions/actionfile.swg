using Gui

// The commands on capture files: saving and linking images, duplicating, renaming, deleting,
// and showing where a file lives.
struct ActionFile {}

func isCaptureVideoFile(path: string)->bool => Path.hasExtension(path, ".mp4")

func canOpenCaptureMedia(path: string)->bool => isCaptureVideoFile(path) or CaptureImages.canLoad(path)

impl ActionFile
{
    const CommandPrefix = "capture.file."

    const SaveAsImage         = "capture.file.saveAsImage"
    const Print               = "capture.file.print"
    const SaveAsLinkedImage   = "capture.file.saveAsLinkedImage"
    const OpenImage           = "capture.file.openImage"
    const OpenRecent          = "capture.file.openRecent"
    const UpdateLinkedImage   = "capture.file.updateLinkedImage"
    const CancelCutExport     = "capture.file.cancelCutExport"
    const UnlinkImage         = "capture.file.unlinkImage"
    const DupCapture          = "capture.file.dupCapture"
    const RenameCapture       = "capture.file.renameCapture"
    const CopyImage           = "capture.file.copyImage"
    const DeleteCapture       = "capture.file.deleteCapture"
    const CaptureFileLocation = "capture.file.captureFileLocation"
    const LinkedFileLocation  = "capture.file.linkedFileLocation"
    const NewImage            = "capture.file.newImage"
    const NewFromClipboard    = "capture.file.newFromClipboard"
    const FileDetails         = "capture.file.fileDetails"
}

// Saves a rendered image using the same options for editor and background library exports.
internal func saveCaptureImageFile(img: *Image, source: String, target: String) fail
{
    let ext = Path.lowercaseExtension(target)
    var optImg: maybe any = null
    var optPng: Png.EncodeOptions
    var optJpg: Jpg.EncodeOptions

    if ext == ".png"
    {
        optPng.compressionLevel = Core.Compress.Deflate.CompressionLevel.BestSpeed
        optPng.filtering        = false
        optImg = optPng
    }
    else if ext == ".jpg" or ext == ".jpeg"
    {
        optJpg.quality = 95
        optImg         = optJpg
    }

    if not source.isEmpty()
    {
        var md: ImageMetadata
        md.tag   = CaptureFileMetadataTag
        md.value = source.toSlice()
        img.metadata.add(md)
    }

    // The previous destination remains complete if encoding or writing fails.
    let temporary = captureExportTemporaryPath(target)
    defer discard catch File.delete(temporary)
    var encoded = try CaptureImages.encode(img, target, optImg)
    try File.writeAllBytes(temporary, encoded)
    try File.move(target, temporary)
}

impl IActionUI for ActionFile
{
    acceptOwnCmdIds()

    mtd impl update(cxt: ActionContext, evt: *CommandStateEvent)->bool
    {
        if cxt.id == .DeleteCapture
        {
            evt.updatedFields |= .RenderingHint
            evt.renderingHint |= .Critical
        }

        let main        = mainWndOf(cxt)
        let capture     = main.getCapture()
        let privateMode = capture and capture.isPrivate()

        switch cxt.id
        {
        case .NewImage:
            evt.updatedFields |= .Icon
            evt.icon          = cxt.wnd!.theme().icon(.Plus)
            evt.updatedFields |= .Name
            evt.name          = appStrings().act_NewImage

        case .NewFromClipboard:
            evt.updatedFields |= .Icon
            evt.icon          = cxt.wnd!.theme().icon(.Paste)
            evt.updatedFields |= .Name | .Disabled
            evt.name          = appStrings().act_NewFromClipboard
            evt.disabled      = not Clipboard.hasImage()
            if evt.disabled
            {
                evt.reason = appStrings().act_NoImageInClipboard
                evt.updatedFields.add(.Reason)
            }

        case .SaveAsImage:
            evt.updatedFields |= .Name | .LongName | .Disabled | .Icon
            if capture and capture.media == .Video
            {
                evt.name     = capture.isTrimmed() ? appStrings().act_ExportCut : appStrings().act_SaveVideo
                evt.longName = capture.isTrimmed() ? appStrings().act_ExportCut : appStrings().act_SaveAsVideo
            }
            else
            {
                evt.name     = appStrings().act_SaveImage
                evt.longName = appStrings().act_SaveAsImage
            }

            evt.disabled = not capture or
                           (privateMode and capture.privateSourceLost) or
                           (capture.media == .Video and capture.mediaMissing) or
                           main.videoTrimJob != null or
                           main.exportJob != null or
                           not main.exportSource.isEmpty() or
                           main.imageWriteJob != null
            evt.icon = main.theme().icon(.SaveAs)

        case .Print:
            evt.updatedFields |= .Name | .Disabled | .Icon
            evt.name          = Gui.strings().print_Command
            evt.disabled      = not capture or privateMode or capture.isTimed() or main.libraryMode
            evt.icon          = main.theme().icon(.File)

        case .SaveAsLinkedImage:
            evt.updatedFields |= .Name | .Disabled | .Icon
            evt.name          = appStrings().act_SaveAsLinkedImage
            evt.disabled      = not capture or
                                privateMode or
                                capture.isTimed() or
                                main.exportJob != null or
                                not main.exportSource.isEmpty() or
                                main.imageWriteJob != null
            evt.icon = main.theme().icon(.Export)

        case .OpenImage:
            evt.updatedFields |= .Name | .Icon
            evt.name = appStrings().act_OpenImage
            evt.icon = main.theme().icon(.OpenFile)

        case .OpenRecent:
            evt.help             = "Open a file from the recent list."
            evt.argumentHelp     = "The absolute path of a recent file."
            evt.argumentRequired = true
            evt.updatedFields    |= .Name | .Icon | .Disabled
            evt.name             = appStrings().lens_Recent
            evt.icon             = main.theme().icon(.OpenFile)
            evt.disabled         = main.recentWnd == null or main.recentWnd.recentView.items.isEmpty()

        case .UpdateLinkedImage:
            evt.updatedFields |= .Name | .LongName | .Disabled | .Icon
            evt.name          = appStrings().act_UpdateLinkedImage
            evt.longName      = evt.name
            if capture and capture.media == .Video
            {
                evt.name     = capture.isTrimmed() ? appStrings().act_ReplaceVideo : appStrings().act_UpdateLinkedVideo
                evt.longName = capture.isTrimmed() ? appStrings().act_ReplaceLinkedVideo : evt.name
            }

            evt.disabled = not capture or not capture.canUpdateLinkedMedia() or main.videoTrimJob != null
            evt.icon     = main.theme().icon(.Update)

        case .CancelCutExport:
            evt.updatedFields |= .Name | .Disabled | .Hidden | .Icon
            evt.name          = appStrings().act_CancelCutExport
            evt.disabled      = not main.videoTrimJob or main.videoTrimJob.task.isCancelled()
            evt.hidden        = not main.videoTrimJob
            evt.icon          = main.theme().icon(.WndClose)

        case .UnlinkImage:
            evt.updatedFields |= .Icon
            evt.icon          = cxt.wnd!.theme().icon(.Link)
            evt.updatedFields |= .Name | .Disabled
            evt.name          = appStrings().act_UnlinkImage
            evt.disabled      = not capture or privateMode or capture.linkedImage.isEmpty()

        case .DeleteCapture:
            evt.updatedFields |= .Name | .Disabled | .Icon
            if main.libraryMode
            {
                evt.updatedFields |= .Shortcut
                evt.shortcut      = main.libWnd.keyShortcutName(ActionLibSel.Delete)
            }

            evt.updatedFields |= .LongName
            evt.name          = appStrings().act_Delete
            evt.longName      = appStrings().act_DeleteCapture
            evt.disabled      = not capture or privateMode or (main.libraryMode and not main.libWnd.hasSelected())
            evt.icon          = main.theme().icon(.Remove)

        case .DupCapture:
            evt.updatedFields |= .Name | .LongName | .Disabled | .Icon
            evt.name          = appStrings().act_Duplicate
            evt.longName      = appStrings().act_DuplicateCapture
            evt.disabled      = not capture or
                                privateMode or
                                main.duplicateJob != null or
                                not main.duplicateSource.isEmpty()
            evt.icon = main.theme().icon(.Duplicate)

        case .RenameCapture:
            evt.updatedFields |= .Icon
            evt.icon          = cxt.wnd!.theme().icon(.Edit)
            evt.updatedFields |= .Name | .Disabled
            evt.name          = appStrings().act_Rename
            evt.disabled      = not capture or privateMode

        case .CopyImage:
            evt.updatedFields |= .Name | .Disabled | .Icon
            if capture and capture.media == .Video
            {
                evt.name = appStrings().act_CopyVideoToClipboard
            }
            else if capture and capture.media == .Animation
            {
                evt.name = appStrings().act_CopyAnimationToClipboard
            }
            else
            {
                evt.name = appStrings().act_CopyImageToClipboard
            }

            evt.disabled = not capture or
                           (privateMode and capture.privateSourceLost) or
                           (capture.isTimed() and capture.mediaMissing)
            evt.icon = main.theme().icon(.Copy)

        case .CaptureFileLocation:
            evt.updatedFields |= .Name | .Disabled | .Icon
            evt.name          = appStrings().act_LocateCaptureFile
            evt.disabled      = not capture or privateMode
            evt.icon          = main.theme().icon(.OpenFile)

        case .LinkedFileLocation:
            evt.updatedFields |= .Name | .Disabled | .Icon
            evt.name          = capture and capture.media == .Video ? appStrings().act_LocateLinkedVideo : appStrings().act_LocateLinkedImage
            evt.disabled      = not capture or capture.linkedFile().isEmpty()
            evt.icon          = main.theme().icon(.Link)

        case .FileDetails:
            evt.updatedFields |= .Icon
            evt.icon          = cxt.wnd!.theme().icon(.Information)
            evt.updatedFields |= .Name | .Disabled
            evt.name          = appStrings().act_FileDetails
            evt.disabled      = not capture
        }

        return true
    }

    mtd impl execute(cxt: ActionContext)->bool
    {
        let main     = mainWndOf(cxt)
        let argument = cxt.arguments.count == 1 ? cxt.arguments[0] : ""
        switch cxt.id
        {
        case .NewImage:
            main.newImage()
            return true

        case .NewFromClipboard:
            main.newCapture(Clipboard.getImage())
            return true

        case .OpenImage:
            main.openImage()
            return true

        case .OpenRecent:
            main.openRecentFile(argument)
            return true

        case .CancelCutExport:
            if let job = main.videoTrimJob
            {
                job.task.cancel()
                main.timeline?.layoutTrimControls()
            }

            return true
        }

        let capture = main.getCapture()
        if not capture
        {
            return true
        }

        if capture.isPrivate() and
           (not capture.privateSourceAvailable() or
            (cxt.id != .SaveAsImage and
             cxt.id != .CopyImage and
             cxt.id != .UpdateLinkedImage and
             cxt.id != .LinkedFileLocation and
             cxt.id != .FileDetails))
        {
            return true
        }

        switch cxt.id
        {
        case .SaveAsImage:
            main.saveAsImage()

        case .Print:
            if not main.libraryMode and not capture.isTimed()
            {
                let image = capture.toImage()
                let title = capture.displayName()
                PrintDlg.printImage(unwrap main.surface, image, title)
            }

        case .SaveAsLinkedImage:
            main.saveAsImage(linked: true)

        case .OpenImage:
            main.openImage()

        case .UnlinkImage:
            if MessageDlg.confirm(unwrap main.surface, appStrings().msg_RemoveAssociation) == Dialog.BtnYes
            {
                main.unlinkImage(capture)
            }

        case .UpdateLinkedImage:
            updateLinkedImage(main, capture)

        case .DeleteCapture:
            if MessageDlg.confirm(unwrap main.surface, appStrings().msg_DeleteCaptures) == Dialog.BtnYes
            {
                if main.libraryMode
                {
                    main.libWnd.removeSelected()
                }
                else
                {
                    main.recentWnd.removeRecent()
                }
            }

        case .DupCapture:
            if main.libraryMode
            {
                main.requestDuplicateCapture(capture.file)
            }
            else
            {
                main.requestDuplicateActiveCapture(capture)
            }

        case .RenameCapture:

            // Snapshot the values now: `capture` may be a library preview that the modal
            // loop could invalidate, but the file path and current title stay valid.
            let file = capture.file.toString()
            let name = capture.editableName()

            var editOptions: EditDlgOptions
            editOptions.title   = appStrings().dlg_TitleRenameCapture
            editOptions.message = appStrings().ui_CaptureName
            editOptions.text    = name
            let dialog = EditDlg.createSingleLine(unwrap main.surface, editOptions)
            if dialog.doModal() == Dialog.BtnOk
            {
                main.setCaptureTitle(file, dialog.text())
            }

        case .CopyImage:
            if main.libraryMode
            {
                main.copyLibraryImage(capture.file)
            }
            else
            {
                main.copyCaptureToClipboard(capture)
            }

        case .CaptureFileLocation:
            if not Env.showInFileExplorer(capture.file)
            {
                MessageDlg.error(unwrap main.surface, appStrings().msg_FailedLocateCapture)
            }

        case .LinkedFileLocation:
            if not Env.showInFileExplorer(capture.linkedFile())
            {
                MessageDlg.error(unwrap main.surface, capture.media == .Video ? appStrings().msg_FailedLocateLinkedVideo : appStrings().msg_FailedLocateLinked)
            }

        case .FileDetails:
            showFileDetails(main, capture)
        }

        return true
    }
}

// Writes the capture over its linked image, first asking for one when it has none.
//
// The overwrite is confirmed unless the reader turned that question off.
private func updateLinkedImage(main: *MainWnd, capture: *Capture)
{
    if not capture.canUpdateLinkedMedia() or (capture.isPrivate() and not capture.privateSourceAvailable())
    {
        return
    }

    let target = String.from(capture.linkedImage)
    if capture.linkedImage.isEmpty()
    {
        main.saveAsImage(linked: true)

        // `saveAsImage` returns silently when the user cancels the dialog, leaving
        // `linkedImage` empty; only mark up-to-date and persist when a linked path
        // was actually set, otherwise we'd record a linked image that doesn't exist.
        if not capture.linkedImage.isEmpty()
        {
            capture.linkedUpToDate = true
            main.saveCapture(capture)
            main.updateRecent()
        }

        return
    }

    if main.editorOptions.confirmLinkedOverwrite
    {
        // The path is outside text, escaped into the sentence that sets it in italic.
        let message = Format.toString("%\n<i>%</i>", RichString.escape(appStrings().msg_OverwriteLinked), RichString.escape(target))

        var options: MessageDlgOptions
        options.markupMessage = true
        options.onCreated     = func|main|(dialog)
        {
            let askAgain = CheckButton.create(dialog.surface!.view(), appStrings().ui_DoNotAskAgain, {0, 0, 100, 40})
            askAgain.sigChanged += func|main|(button)
            {
                main.editorOptions.confirmLinkedOverwrite = not button.isChecked()
            }

            dialog.setExtension(askAgain)
        }

        if MessageDlg.confirm(unwrap main.surface, message, options: options) != Dialog.BtnYes
        {
            return
        }
    }

    if capture.isPrivate() and not capture.privateSourceAvailable()
    {
        return
    }

    if capture.isTimed() and not capture.previewOnly
    {
        main.updateLinkedTimedMedia(capture, target)
        return
    }

    // The library holds only the preview of the capture: the export loads the whole capture first.
    if capture.previewOnly
    {
        main.doSaveAsImage(target, linked: true)
        return
    }

    Cursor.activateWait()
    var image = capture.toImage()
    main.doSaveImage(capture, ref image, target)
}

// Shows what is known of `capture` in a modal box: its files, its size, and what it was taken from.
private func showFileDetails(main: *MainWnd, capture: *Capture)
{
    let texts  = appStrings()
    let dialog = Dialog.create(unwrap main.surface, 600, 400, title: texts.dlg_TitleDetails, flags: .Resizable)
    dialog.addButton(Gui.strings().dlg_Close, Dialog.BtnCancel, true)

    // A reading per line: the name in the soft ink on the left, the value beside it, on the
    // body's own ground and inside its inset.
    with var formOptions: FormLayoutOptions
    {
        .labelPlacement = .Left
        .labelWidth     = 130
        .fieldHeight    = 20
        .rowSpacing     = 8
        .labelFlags     = .SecondaryText
    }

    with let rows = FormLayoutCtrl.create(dialog.createContentView(), formOptions)
    {
        .dockStyle = .Center
    }

    addDetail(rows, texts.ui_DetailFile, capture.file)
    let linked = capture.linkedFile()
    if not linked.isEmpty()
    {
        addDetail(rows, capture.media == .Video ? texts.ui_DetailLinkedVideo : texts.ui_DetailLinkedImage, linked)
    }

    addDetail(rows, texts.ui_DetailImageSize, Format.toString("% × %", capture.width, capture.height))
    if capture.capturedAt.isValid()
    {
        addDetail(rows, texts.ui_DetailCapturedAt, Format.toString("%", capture.capturedAt))
    }

    if not capture.sourceApplication.isEmpty()
    {
        addDetail(rows, texts.ui_DetailApplication, capture.sourceApplication)
    }

    if not capture.sourceWindowTitle.isEmpty()
    {
        addDetail(rows, texts.ui_DetailWindowTitle, capture.sourceWindowTitle)
    }

    if not capture.sourceExecutable.isEmpty()
    {
        addDetail(rows, texts.ui_DetailExecutable, capture.sourceExecutable)
    }

    if not capture.sourceWindowClass.isEmpty()
    {
        addDetail(rows, texts.ui_DetailWindowClass, capture.sourceWindowClass)
    }

    if not capture.tags.isEmpty()
    {
        var tags: String
        for tag in capture.tags
        {
            if not tags.isEmpty()
            {
                tags += ", "
            }

            tags += deref tag
        }

        addDetail(rows, texts.ui_DetailTags, tags)
    }

    if capture.rating
    {
        addDetail(rows, texts.ui_DetailRating, ratingLabel(capture.rating))
    }

    addDetail(rows, texts.ui_DetailFileSize, StrConv.toDisplaySize(catch File.info(capture.file).size orelse 0))
    rows.computeLayout()
    dialog.applyLayout()
    dialog.fitHeightToContent(rows.measure(Math.Point{rows.position.width, 0}).preferred.y)
    discard dialog.doModal()
}

// Adds one reading to the details box: its name and its value, the value cut rather than wrapped.
private func addDetail(rows: *FormLayoutCtrl, title, value: string)
{
    let label = Label.create(rows, value, flags: .Ellipsis)
    label.setTextHorizontalAlignment(.Left)

    // The name of a detail is a bold run; its wording carries no styling of its own.
    var name: RichString
    name.set(title, {bold: true})
    rows.rows[rows.addField(title, label)].label.setRichText(name)
}

// The dialog preselects the first filter and appends its first extension to a bare name.
private func addImageFilters!{T}(opt: *FileDlgOptions, codecs: [..] const T, preferred = ".png")
{
    for ref codec in codecs where codec.format.matches(preferred)
    {
        opt.filters.add({name: codec.format.name, extensions: codec.format.extensions})
    }

    for ref codec in codecs where not codec.format.matches(preferred)
    {
        opt.filters.add({name: codec.format.name, extensions: codec.format.extensions})
    }
}

impl MainWnd
{
    // Asks for an image file and opens it as a new capture.
    mtd openImage()
    {
        with var opt: FileDlgOptions
        {
            .state = ref me.fileDlgState
            .mode  = .SelectFile
            .title = appStrings().dlg_TitleLoadMedia
            .confirmButtonText = appStrings().dlg_BtnLoad
            .shortcuts.add({type: Env.SpecialDirectory.Desktop, name: appStrings().ui_Desktop})
            .shortcuts.add({type: Env.SpecialDirectory.UserPictures, name: appStrings().ui_MyImages})
            .shortcuts.add({type: Env.SpecialDirectory.CommonPictures, name: appStrings().ui_CommonImages})
        }

        opt.filters.add({name: Gui.strings().browser_AllFiles, extensions: ""})
        addImageFilters(ref opt, CaptureImages.Decoders)
        opt.filters.add({name: appStrings().ui_Mp4Video, extensions: ".mp4"})

        let dialog   = FileDlg.create(unwrap .surface, opt)
        let accepted = dialog.doModal() == Dialog.BtnOk
        .forgetPrivateDialogFolders()
        if not accepted
        {
            return
        }

        .loadExternalMedia(dialog.selectedPath())
    }

    // Checks file types without decoding them during hover. A standalone bitmap also counts.
    mtd hasDroppableMedia(data: *DragData)->bool
    {
        for ref f in data.files
        {
            if canOpenCaptureMedia(f.toString())
            {
                return true
            }
        }

        return not data.hasFiles() and data.hasImage()
    }

    // Keeps the provenance and privacy policy of file-backed payloads even when a bitmap is offered.
    mtd openDroppedMedia(data: *DragData)
    {
        if data.hasFiles()
        {
            for ref f in data.files where canOpenCaptureMedia(f.toString())
            {
                .loadExternalMedia(f)
            }

            return
        }

        let image = data.image()
        if image
        {
            .newCapture(deref image)
        }
    }

    // Writes `img` to `nameFile` in the format its extension names, tuning the PNG and JPEG
    // encoders, then offers to show the file, or reports why it could not be written.
    mtd doSaveImage(capture: *Capture, img: *Image, nameFile: String)
    {
        if capture.isPrivate() and not capture.privateSourceAvailable()
        {
            return
        }

        catch saveCaptureImageFile(img, capture.file, nameFile) as e
        {
            MessageDlg.error(unwrap .surface, appStrings().msg_FailedSaveFile, e)
            return
        }

        // Writing the linked image brings the capture in step with it. An export to another file
        // leaves a stale linked image stale.
        if Path.equals(nameFile, capture.linkedImage)
        {
            capture.changed        = true
            capture.linkedUpToDate = true

            // The library writes from its own copy of the capture. The editor's copy of the same
            // file takes the link, or its next save would drop it; edits it has not saved yet are
            // not in the image.
            let editCapture = .editWnd.getCapture()
            if editCapture and editCapture != capture and editCapture.file == capture.file
            {
                editCapture.linkedImage    = capture.linkedImage
                editCapture.linkedUpToDate = not editCapture.changed
            }
        }

        if capture.isPrivate()
        {
            .confirm(appStrings().msg_Saved)
            return
        }

        .saveCapture(capture)
        if .recentWnd != null
        {
            .recentWnd.updateRecent()
        }

        .confirmSaved(nameFile)
    }

    // Removes the link of `capture` to its image. The editor's copy of the same file takes the
    // change when it holds one. A capture the library shows is only its preview, so otherwise the
    // link leaves the model of its file and the stored pictures stay as they are.
    mtd unlinkImage(capture: *Capture)
    {
        capture.linkedImage.clear()
        let editCapture = .editWnd.getCapture()
        if editCapture and editCapture.file == capture.file
        {
            editCapture.linkedImage.clear()
            editCapture.changed        = true
            editCapture.linkedUpToDate = false
            .saveCapture(editCapture)
        }
        else
        {
            capture.linkedUpToDate = true
            .queueCaptureMetadata(capture.file, unlink: true)
        }

        if .recentWnd != null
        {
            .recentWnd.updateRecent()
        }

        if .libraryMode
        {
            .libWnd.view.invalidate()
        }
    }

    // Says that `nameFile` was saved, with a way to show it in the file explorer.
    mtd confirmSaved(nameFile: String)
    {
        // The window that saved may be the in-place editor, which closes: the main window says it.
        let main = g_Main orelse me
        main.savedPaths.add(nameFile)
        let index = main.savedPaths.count - 1
        main.confirm(appStrings().msg_Saved, Path.fileName(nameFile) orelse "", appStrings().act_Show, func|main, index|()
        {
            discard Env.showInFileExplorer(main.savedPaths[index])
        })
    }

    mtd saveAsImage(linked = false)
    {
        let fileName = .getSaveAsImageName()
        if fileName.isEmpty()
        {
            return
        }

        .doSaveAsImage(fileName, linked)
    }

    // Asks where to save the capture as an image, offering the image folders and the formats that
    // can be written; empty when the reader cancels.
    mtd getSaveAsImageName()->String
    {
        let capture     = unwrap .getCapture()
        let sourceName  = capture.isPrivate() ? capture.linkedImage : capture.file
        var initialName = String.from(Path.fileNameWithoutExtension(sourceName) orelse "")
        var title       = appStrings().dlg_TitleSaveAsImage
        if capture.media == .Video
        {
            let linkedName = Path.fileNameWithoutExtension(capture.linkedImage)
            if linkedName
            {
                initialName = linkedName
            }

            initialName += capture.isTrimmed() ? "-trimmed" : "-export"
            title       = capture.isTrimmed() ? appStrings().dlg_TitleExportCut : appStrings().dlg_TitleSaveAsVideo
        }

        with var opt: FileDlgOptions
        {
            .state = capture.isPrivate() ? null : ref me.fileDlgState
            .mode  = .CreateFile
            .title = title
            .confirmButtonText = appStrings().dlg_BtnSave
            .shortcuts.add({type: Env.SpecialDirectory.Desktop, name: appStrings().ui_Desktop})
            .initialName = initialName
        }

        if capture.media == .Video
        {
            opt.shortcuts.add({type: Env.SpecialDirectory.UserVideos, name: appStrings().ui_MyVideos})
            opt.shortcuts.add({type: Env.SpecialDirectory.CommonVideos, name: appStrings().ui_CommonVideos})
        }
        else
        {
            opt.shortcuts.add({type: Env.SpecialDirectory.UserPictures, name: appStrings().ui_MyImages})
            opt.shortcuts.add({type: Env.SpecialDirectory.CommonPictures, name: appStrings().ui_CommonImages})
        }

        // A capture already linked to an image keeps that format preselected, so saving
        // it again does not silently change the format. PNG otherwise: it is lossless,
        // and a capture is text and flat color far more often than it is a photograph.
        var preferred = capture.linkedImage.toString()
        if not CaptureImages.canSave(preferred)
        {
            preferred = ".png"
        }

        // An animation is written as an animated picture. A video is written as an MP4.
        if capture.media == .Video
        {
            opt.filters.add({name: appStrings().ui_Mp4Video, extensions: ".mp4"})
            let dialog = FileDlg.create(unwrap .surface, opt)
            if .inPlaceEdit
            {
                dialog.surface?.setTopMost()
            }

            if dialog.doModal() != Dialog.BtnOk
            {
                return ""
            }

            return dialog.selectedPath()
        }

        if capture.media == .Animation
        {
            let format = ImageCodecs.gifEncoder().format
            opt.filters.add({name: format.name, extensions: format.extensions})
        }
        else
        {
            addImageFilters(ref opt, CaptureImages.Encoders, preferred)
        }

        let dialog = FileDlg.create(unwrap .surface, opt)
        if .inPlaceEdit
        {
            dialog.surface?.setTopMost()
        }

        if dialog.doModal() != Dialog.BtnOk
        {
            return ""
        }

        return dialog.selectedPath()
    }

    mtd doSaveAsImage(fileName: String, linked = false)
    {
        let capture = unwrap .getCapture()
        if capture.isPrivate() and (linked or not capture.privateSourceAvailable())
        {
            return
        }

        if .libraryMode
        {
            .requestLibraryExport(capture.file, fileName, linked)
            return
        }

        .saveLoadedAsImage(capture, fileName, linked)
    }

    // Composes and writes an already-loaded document on the interface thread, where its forms
    // can use the editor renderer. Library documents reach this point after background decode.
    mtd saveLoadedAsImage(capture: *Capture, fileName: String, linked: bool)
    {
        if capture.media == .Video and
           not capture.isPrivate() and
           Path.equals(fileName, capture.mediaFile())
        {
            MessageDlg.error(unwrap .surface, appStrings().msg_VideoExportDifferentFile)
            return
        }

        if capture.isTimed() and
           (capture.isPrivate() or linked or (capture.media == .Video and capture.isTrimmed())) and
           Path.equals(fileName, capture.linkedImage)
        {
            .updateLinkedTimedMedia(capture, fileName)
            return
        }

        if capture.canExportVideoOnWorker()
        {
            .startVideoTrim(capture, fileName)
            return
        }

        Cursor.activateWait()
        if capture.media == .Video
        {
            catch capture.exportVideo(fileName) as e
            {
                MessageDlg.error(unwrap .surface, appStrings().msg_FailedSaveFile, e)
                return
            }

            .confirmMediaExport(capture, fileName)
            return
        }

        if capture.isTimed()
        {
            catch capture.exportAnimation(fileName) as e
            {
                MessageDlg.error(unwrap .surface, appStrings().msg_FailedSaveFile, e)
                return
            }

            .confirmMediaExport(capture, fileName)
            return
        }

        // An export to another file than the linked image changes nothing the capture records:
        // its picture is encoded and written on a worker. The in-place editor closes once it has
        // saved, and keeps the write with it.
        if not capture.isPrivate() and
           not linked and
           not .inPlaceEdit and
           not Path.equals(fileName, capture.linkedImage)
        {
            .saveCapture(capture)
            .startImageWrite(capture, fileName)
            return
        }

        if not capture.isPrivate() and
           not .libraryMode and
           not .inPlaceEdit and
           not capture.linkedImage.isEmpty() and
           Path.equals(fileName, capture.linkedImage)
        {
            capture.linkedUpToDate = false
            capture.changed        = true
            .saveCapture(capture)
            .startImageWrite(capture, fileName, linked: true)
            return
        }

        var image = capture.toImage()
        if linked
        {
            capture.linkedImage = fileName
        }

        .doSaveImage(capture, ref image, fileName)
    }

    private mtd confirmMediaExport(capture: *const Capture, path: String)
    {
        if capture.isPrivate()
        {
            .confirm(appStrings().msg_Saved)
        }
        else
        {
            .confirmSaved(path)
        }
    }

    mtd updateLinkedTimedMedia(capture: *Capture, target: String)
    {
        if capture.isPrivate() and (not Path.equals(target, capture.linkedImage) or not capture.privateSourceAvailable())
        {
            return
        }

        if not capture.isPrivate() and capture.canExportVideoOnWorker()
        {
            .startVideoTrim(capture, target, replace: true)
            return
        }

        Cursor.activateWait()
        let temporary = captureExportTemporaryPath(target)
        defer discard catch File.delete(temporary)
        catch
        {
            if capture.media == .Video
            {
                try capture.exportVideo(temporary)
            }
            else
            {
                try capture.exportAnimation(temporary)
            }

            // A transient document reads the original. Release its readers before replacing it.
            if capture.isPrivate()
            {
                if not capture.privateSourceAvailable()
                {
                    return
                }

                .timeline?.forgetPrivateCapture()
                capture.closeMedia()
            }

            try File.move(target, temporary)
        } as e
        {
            if capture.isPrivate() and not capture.frames
            {
                capture.openMedia()
            }

            MessageDlg.error(unwrap .surface, appStrings().msg_FailedSaveFile, e)
            return
        }

        if capture.isPrivate()
        {
            .loadExternalMedia(target)
            .confirm(appStrings().msg_Saved)
            return
        }

        capture.linkedUpToDate = true
        capture.changed        = true
        let editor = .editWnd.getCapture()
        if editor and editor != capture and editor.isStoredIn(capture.file)
        {
            editor.linkedUpToDate = not editor.changed
        }

        .saveCapture(capture)
        .updateRecent()
        .confirmSaved(target)
    }

    // Asks for a size and creates a blank capture of it.
    mtd newImage()
    {
        with var options: FormDlgOptions
        {
            .title = appStrings().act_NewImage
            .confirmButtonText = appStrings().dlg_BtnCreate
            .width = 360
        }

        let dialog = FormDlg.create(unwrap .surface, options)
        let edit0  = dialog.form.addTextField(appStrings().ui_Width, "512")
        let edit1  = dialog.form.addTextField(appStrings().ui_Height, "512")
        edit0.setUnsignedIntegerRange(16, 4096)
        edit1.setUnsignedIntegerRange(16, 4096)
        dialog.form.computeLayout()
        if dialog.doModal() != Dialog.BtnOk
        {
            return
        }

        let w     = catch StrConv.parseS32(edit0.text()).value orelse 512
        let h     = catch StrConv.parseS32(edit1.text()).value orelse 512
        var image = Image.create(w != 0 ? w : 512, h != 0 ? h : 512, .RGB8)
        image.fill(Argb.White)
        .newCapture(image, sourceKind: .BlankCanvas)
    }
}
