#global private

using Core, Gui, Pixel, Video

func writeImportVideo(path: string)
{
    var picture = Image.create(32, 24, .BGRA8)
    picture.fill(Argb.White)
    var recording = expect Mp4.SoftwareRecording.createVideoOnly(path, 32, 24, 1_000_000)
    for frame in 3_u64
    {
        expect recording.addFrame(ref picture, FrameSlot{frame, frame * 100_000, 100_000, 0})
    }

    expect recording.end()
}

// Updating a dropped video renders the edits to its original path and keeps the editor's source intact.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    testRegisterIoActions(f.main)
    testPrepareRecentLibrary(f.main)
    let path = Testing.tempFilePath("capture-linked-video-", ".mp4")
    defer discard catch File.delete(path)
    writeImportVideo(path)
    var viewer = expect Reader.open(path)
    defer viewer.close()

    let highlight = FileDropHighlight.create(f.main, "")
    f.main.dropHighlight = highlight
    let point = f.main.surfaceRect().center()
    Swag.require(f.gui.dragFilesOver(point, [path.toString()]) == .Copy and highlight.isLocallyVisible())
    Swag.require(f.gui.dragFilesOver(point, [path.toString()], allowed: .Move) == .None and not highlight.isLocallyVisible())
    f.gui.cancelDrag()
    Swag.require(f.gui.dropFilesOnWnd(f.editView, [path.toString()]) == .Copy)
    let capture  = unwrap f.main.getCapture()
    let document = String.from(capture.file)
    defer discard catch Capture.deleteFiles(document)
    Swag.require(capture.media == .Video and Path.equals(capture.linkedFile(), path))
    Swag.require(g_CaptureSaves.flush().isEmpty())
    Swag.require(capture.timeline.frameCount == 3 and File.exists(document))
    capture.setTrim(100_000, 0)
    f.main.editorOptions.confirmLinkedOverwrite = false
    f.main.sendCommandEvent(ActionFile.UpdateLinkedImage)
    let update = unwrap f.main.mediaExportJob
    update.task.wait()
    f.gui.pump()
    Swag.require(f.main.mediaExportJob == null)

    var output = expect Mp4.openReader(path)
    defer output.close()
    Swag.require(output.frameCount() == 2 and capture.linkedUpToDate)
    Swag.require(viewer.frameCount() == 3 and (expect viewer.decodeFrame(2)).isValid())
    Swag.require(capture.frames!.frameCount() == 3 and capture.trimStart() == 100_000)
    let saved = expect Capture.load(document)
    defer Memory.delete(saved)
    Swag.require(Path.equals(saved.linkedFile(), path) and saved.linkedUpToDate)

    let destination = Testing.tempFilePath("capture-cancel-cut-", ".mp4")
    defer discard catch File.delete(destination)
    discard expect File.writeAllText(destination, "previous destination")
    f.main.doSaveAsImage(destination)
    let cancelled = f.main.mediaExportJob
    Swag.require(cancelled != null)
    f.main.sendCommandEvent(ActionFile.CancelCutExport)
    cancelled.task.wait()
    f.gui.pump()
    Swag.require(f.main.mediaExportJob == null)
    Swag.require(expect File.readAllText(destination) == "previous destination")
}

// The same editor opens a private picture and video without producing a library entry or cache.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    testRegisterIoActions(f.main)
    testPrepareRecentLibrary(f.main)
    f.main.privacyIndicator = CaptionButton.createLeading(ref f.gui.surface, .Lock)
    let libraryBefore = expect Library.enumerateSupportedFiles(Library.getFolder())

    let root = Testing.tempFilePath("capture-private-media-", "")
    expect Directory.create(root)
    defer discard catch Directory.delete(root, recurse: true)
    var publisher: File.MountPrivacyPublisher
    expect publisher.open(root, true)

    let image   = Path.combine(root, "picture.png")
    var picture = Testing.indexedImage(18, 12)
    expect picture.save(image)
    Swag.require(f.gui.dropFilesOnWnd(f.editView, [image.toString()]) == .Copy)
    let capture = unwrap f.main.getCapture()
    Swag.require(capture.isPrivate() and capture.file.isEmpty() and not capture.preview.isValid())
    Swag.require(f.main.privacyIndicator.isLocallyVisible())
    Swag.require(f.main.privacyIndicator.iconColor == f.gui.theme.colors.critical)
    Swag.require(f.main.recentWnd.recentView.items.isEmpty() and g_Library.files.isEmpty())
    Swag.require(not f.main.sendComputeCommandStateEvent(ActionFile.SaveAsImage).disabled)
    Swag.require(not f.main.sendComputeCommandStateEvent(ActionFile.CopyImage).disabled)
    let outputPicture = Testing.tempFilePath("capture-private-export-", ".png")
    defer discard catch File.delete(outputPicture)
    f.main.doSaveAsImage(outputPicture)
    f.waitImageWrite()
    Swag.require((expect Image.load(outputPicture)).isValid())
    f.main.sendCommandEvent(ActionFile.CopyImage)
    Swag.require(Clipboard.getImage().isValid())
    f.main.editorOptions.confirmLinkedOverwrite = false
    f.main.sendCommandEvent(ActionFile.UpdateLinkedImage)
    f.waitImageWrite()
    Swag.require(capture.linkedUpToDate)
    let savedImage = expect Image.load(image)
    for metadata in savedImage.metadata
    {
        Swag.require(not metadata.isTag(CaptureFileMetadataTag))
    }

    let video = Path.combine(root, "movie.mp4")
    writeImportVideo(video)
    f.gui.acceptModalFileDialog(video)
    f.main.sendCommandEvent(ActionFile.OpenImage)
    f.gui.pump()
    let timed = unwrap f.main.getCapture()
    Swag.require(timed.media == .Video and timed.isPrivate() and Path.equals(timed.mediaFile(), video))
    Swag.require(timed.file.isEmpty() and
                 f.main.recentWnd.recentView.items.isEmpty() and
                 g_Library.files.isEmpty())
    Swag.require(f.main.fileDlgState.currentFolder.isEmpty() and f.main.fileDlgState.recentFolders.isEmpty())

    timed.setTrim(100_000, 0)
    let outputVideo = Testing.tempFilePath("capture-private-export-", ".mp4")
    defer discard catch File.delete(outputVideo)
    f.main.doSaveAsImage(outputVideo)
    let videoExport = unwrap f.main.mediaExportJob
    videoExport.task.wait()
    f.gui.pump()
    Swag.require(f.main.mediaExportJob == null)
    scope
    {
        var export = expect Mp4.openReader(outputVideo)
        Swag.require(export.frameCount() == 2)
    }

    Swag.require(not f.main.sendComputeCommandStateEvent(ActionCopyPaste.CopyAsImage).disabled)
    f.main.sendCommandEvent(ActionCopyPaste.CopyAsImage)
    f.waitMediaExport()
    let payload = Clipboard.getFiles()
    Swag.require(payload.count == 1 and Path.equals(Path.directoryName(payload[0]) orelse "", root))
    Swag.require(isCaptureVideoFile(payload[0]))
    scope
    {
        var copy = expect Mp4.openReader(payload[0])
        Swag.require(copy.frameCount() == 2)
    }

    Clipboard.clear()
    f.gui.fireTimer(f.main.privacyTimer)
    Swag.require(not File.exists(payload[0]) and f.main.savedPaths.isEmpty())
    f.main.sendCommandEvent(ActionFile.UpdateLinkedImage)
    Swag.require(f.main.mediaExportJob != null and f.main.getCapture() == timed)
    f.waitMediaExport()
    let updated = unwrap f.main.getCapture()
    Swag.require(updated.isPrivate() and updated.timeline.frameCount == 2)
    Swag.require(f.main.recentWnd.recentView.items.isEmpty() and g_Library.files.isEmpty())
    let libraryAfter = expect Library.enumerateSupportedFiles(Library.getFolder())
    Swag.require(libraryAfter.count == libraryBefore.count)

    f.main.sendCommandEvent(ActionFile.CopyImage)
    let original = Clipboard.getFiles()
    Swag.require(original.count == 1 and Path.equals(original[0], video))
    publisher.close()
    f.gui.fireTimer(f.main.privacyTimer)
    Swag.require(f.main.getCapture() == null and not f.main.privacyIndicator.isLocallyVisible())
    Swag.require(Clipboard.getFiles().isEmpty())
}

// An animated picture from a private mount seeks by the source's frame durations without a sidecar.
#test
{
    let root = Testing.tempFilePath("capture-private-animation-", "")
    expect Directory.create(root)
    defer discard catch Directory.delete(root, recurse: true)
    var publisher: File.MountPrivacyPublisher
    expect publisher.open(root, true)
    let path    = Path.combine(root, "animation.gif")
    var gif     = expect Gif.AnimationWriter.create(path, 16, 8)
    var picture = Image.create(16, 8, .BGRA8)
    picture.fill(Argb.Black)
    expect gif.addFrame(picture, 100_000)
    picture.fill(Argb.White)
    expect gif.addFrame(picture, 200_000)
    expect gif.end()

    let capture = unwrap expect Capture.importAnimation(path, File.MountPrivacy.query(path))
    defer Memory.delete(capture)
    Swag.require(capture.isPrivate() and capture.file.isEmpty() and capture.media == .Animation)
    let frames = unwrap capture.frames
    Swag.require(frames.frameCount() == 2 and frames.endTime == 300_000)
    Swag.require(frames.frameAt(99_999) == 0 and frames.frameAt(100_000) == 1)
    expect capture.showFrame(1)
    Swag.require(capture.backImg.pixelColor(4, 4) == Argb.White)
}
