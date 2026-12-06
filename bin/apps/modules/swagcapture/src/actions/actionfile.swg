using Gui

// The commands on capture files: saving and linking images, duplicating, renaming, deleting,
// and showing where a file lives.
struct ActionFile {}

impl ActionFile
{
    newCmdId("SaveAsImage")
    newCmdId("Print")
    newCmdId("SaveAsLinkedImage")
    newCmdId("OpenImage")
    newCmdId("UpdateLinkedImage")
    newCmdId("UnlinkImage")
    newCmdId("DupCapture")
    newCmdId("RenameCapture")
    newCmdId("CopyImage")
    newCmdId("DeleteCapture")
    newCmdId("CaptureFileLocation")
    newCmdId("LinkedFileLocation")
    newCmdId("NewImage")
    newCmdId("NewFromClipboard")
    newCmdId("FileDetails")
}

// Saves a rendered image using the same options for editor and background library exports.
internal func saveCaptureImageFile(img: *Image, source: String, target: String) fail
{
    // Which encoder runs is the registry's decision, taken from the extension.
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

    var md: ImageMetadata
    md.tag   = CaptureFileMetadataTag
    md.value = source.toSlice()
    img.metadata.add(md)

    // The previous destination remains complete if encoding or writing fails.
    let temporary = Format.toString("%.swag-export-%.tmp", target, Guid128.random())
    defer discard catch File.delete(temporary)
    var encoded = try img.encode(target, optImg)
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

        let main    = mainWndOf(cxt)
        let capture = main.getCapture()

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
            evt.name          = capture and capture.media == .Video ? appStrings().act_SaveVideo : appStrings().act_SaveImage
            evt.longName      = capture and capture.media == .Video ? appStrings().act_SaveAsVideo : appStrings().act_SaveAsImage
            evt.disabled      = not capture or
                                (capture.media == .Video and capture.mediaMissing) or
                                main.exportJob != null or
                                not main.exportSource.isEmpty() or
                                main.imageWriteJob != null
            evt.icon = main.theme().icon(.SaveAs)

        case .Print:
            evt.updatedFields |= .Name | .Disabled | .Icon
            evt.name          = Gui.strings().print_Command
            evt.disabled      = not capture or capture.isTimed() or main.libraryMode
            evt.icon          = main.theme().icon(.File)

        case .SaveAsLinkedImage:
            evt.updatedFields |= .Name | .Disabled | .Icon
            evt.name          = appStrings().act_SaveAsLinkedImage
            evt.disabled      = not capture or
                                capture.isTimed() or
                                main.exportJob != null or
                                not main.exportSource.isEmpty() or
                                main.imageWriteJob != null
            evt.icon = main.theme().icon(.Export)

        case .OpenImage:
            evt.updatedFields |= .Name | .Icon
            evt.name = appStrings().act_OpenImage
            evt.icon = main.theme().icon(.OpenFile)

        case .UpdateLinkedImage:
            evt.updatedFields |= .Name | .Disabled | .Icon
            evt.name          = appStrings().act_UpdateLinkedImage
            evt.disabled      = not capture
            evt.icon          = main.theme().icon(.Update)

        case .UnlinkImage:
            evt.updatedFields |= .Icon
            evt.icon          = cxt.wnd!.theme().icon(.Link)
            evt.updatedFields |= .Name | .Disabled
            evt.name          = appStrings().act_UnlinkImage
            evt.disabled      = not capture or capture.linkedImage.isEmpty()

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
            evt.disabled      = not capture or (main.libraryMode and not main.libWnd.hasSelected())
            evt.icon          = main.theme().icon(.Remove)

        case .DupCapture:
            evt.updatedFields |= .Name | .LongName | .Disabled | .Icon
            evt.name          = appStrings().act_Duplicate
            evt.longName      = appStrings().act_DuplicateCapture
            evt.disabled      = not capture or main.duplicateJob != null or not main.duplicateSource.isEmpty()
            evt.icon          = main.theme().icon(.Duplicate)

        case .RenameCapture:
            evt.updatedFields |= .Icon
            evt.icon          = cxt.wnd!.theme().icon(.Edit)
            evt.updatedFields |= .Name | .Disabled
            evt.name          = appStrings().act_Rename
            evt.disabled      = not capture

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

            evt.disabled = not capture or (capture.media == .Video and capture.mediaMissing)
            evt.icon     = main.theme().icon(.Copy)

        case .CaptureFileLocation:
            evt.updatedFields |= .Name | .Disabled | .Icon
            evt.name          = appStrings().act_LocateCaptureFile
            evt.disabled      = not capture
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
        let main = mainWndOf(cxt)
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
        }

        let capture = main.getCapture()
        if not capture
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
                catch capture.copyAll() as e
                {
                    MessageDlg.error(unwrap main.surface, appStrings().msg_FailedCopyCapture, e)
                    return true
                }

                main.confirm(appStrings().msg_Copied)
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
            main.recentWnd.updateRecent()
        }

        return
    }

    if main.editorOptions.confirmLinkedOverwrite
    {
        // The path is outside text, escaped into the sentence that sets it in italic.
        let message = Format.toString("%\n<i>%</i>", RichString.escape(appStrings().msg_OverwriteLinked), RichString.escape(capture.linkedImage))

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

    // The library holds only the preview of the capture: the export loads the whole capture first.
    if capture.previewOnly
    {
        main.doSaveAsImage(capture.linkedImage, linked: true)
        return
    }

    Cursor.activateWait()
    var image = capture.toImage()
    main.doSaveImage(capture, ref image, capture.linkedImage)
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

// Offers exactly the image formats the pixel codec registry supports, so a codec added
// to `bin/std` appears in both file dialogs without a change here. The format spelling
// `preferred` names is listed first, because the dialog preselects the first filter and
// appends its first extension to a name typed without one.
private func addImageFilters(opt: *FileDlgOptions, formats: [..] const ImageFormat, preferred = ".png")
{
    for ref format in formats where format.matches(preferred)
    {
        opt.filters.add({name: format.name, extensions: format.extensions})
    }

    for ref format in formats where not format.matches(preferred)
    {
        opt.filters.add({name: format.name, extensions: format.extensions})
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
            .title = appStrings().dlg_TitleLoadImage
            .confirmButtonText = appStrings().dlg_BtnLoad
            .shortcuts.add({type: Env.SpecialDirectory.Desktop, name: appStrings().ui_Desktop})
            .shortcuts.add({type: Env.SpecialDirectory.UserPictures, name: appStrings().ui_MyImages})
            .shortcuts.add({type: Env.SpecialDirectory.CommonPictures, name: appStrings().ui_CommonImages})
        }

        let formats = Image.decodableFormats()
        addImageFilters(ref opt, formats.toSlice())

        let dialog = FileDlg.create(unwrap .surface, opt)
        if dialog.doModal() != Dialog.BtnOk
        {
            return
        }

        .loadExternalImage(dialog.selectedPath())
    }

    // Whether a dragged payload holds anything this editor can open.
    //
    // A file counts when one of the registered decoders claims its name, which is the same
    // question [[Pixel.Image.load]] asks; a payload with no such file counts when the source
    // offers a bitmap of its own. Reading it is deliberately cheap: this runs on every mouse
    // move of a drag hovering the window, and the image itself is only decoded on the drop.
    mtd hasDroppableImage(data: *DragData)->bool
    {
        for ref f in data.files
        {
            if Image.canLoad(f.toString())
            {
                return true
            }
        }

        return data.hasImage()
    }

    // Opens everything a dropped payload holds, one capture per image.
    //
    // Files win over the bitmap when both are offered: a file keeps the capture linked to what
    // it came from, and the bitmap beside it is the same picture with that link thrown away.
    mtd openDroppedImages(data: *DragData)
    {
        var opened = false
        for ref f in data.files where Image.canLoad(f.toString())
        {
            .loadExternalImage(f)
            opened = true
        }

        if opened
        {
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
        var initialName = String.from(Path.fileNameWithoutExtension(capture.file) orelse "")
        if capture.media == .Video
        {
            initialName += "-export"
        }

        with var opt: FileDlgOptions
        {
            .state = ref me.fileDlgState
            .mode  = .CreateFile
            .title = capture.media == .Video ? appStrings().dlg_TitleSaveAsVideo : appStrings().dlg_TitleSaveAsImage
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
        if not Image.canSave(preferred)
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

        var formats = Image.encodableFormats()
        if capture.media == .Animation
        {
            preferred = ".gif"
            for i in reversed(formats.count) where not formats[i].matches(preferred)
            {
                formats.removeAtOrdered(i)
            }
        }

        addImageFilters(ref opt, formats.toSlice(), preferred)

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
        if capture.media == .Video and Path.equals(fileName, Capture.mediaPathOf(capture.file, .Video))
        {
            MessageDlg.error(unwrap .surface, appStrings().msg_VideoExportDifferentFile)
            return
        }

        if capture.canCopyOriginalVideo()
        {
            .startVideoCopy(Capture.mediaPathOf(capture.file, .Video), fileName)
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

            .confirmSaved(fileName)
            return
        }

        if capture.isTimed()
        {
            catch capture.exportAnimation(fileName) as e
            {
                MessageDlg.error(unwrap .surface, appStrings().msg_FailedSaveFile, e)
                return
            }

            .confirmSaved(fileName)
            return
        }

        // An export to another file than the linked image changes nothing the capture records:
        // its picture is encoded and written on a worker. The in-place editor closes once it has
        // saved, and keeps the write with it.
        if not linked and not .inPlaceEdit and not Path.equals(fileName, capture.linkedImage)
        {
            .saveCapture(capture)
            .startImageWrite(capture, fileName)
            return
        }

        var image = capture.toImage()
        if linked
        {
            capture.linkedImage = fileName
        }

        .doSaveImage(capture, ref image, fileName)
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
