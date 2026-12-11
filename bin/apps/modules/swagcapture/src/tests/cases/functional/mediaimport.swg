#global if #command == Swag.CompilerCommand.Test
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
    Swag.require(capture.timeline.frameCount == 3 and File.exists(document))
    capture.setTrim(100_000, 0)
    f.main.editorOptions.confirmLinkedOverwrite = false
    f.main.sendCommandEvent(ActionFile.UpdateLinkedImage)
    f.gui.pump()

    var output = expect Mp4.openReader(path)
    defer output.close()
    Swag.require(output.frameCount() == 2 and capture.linkedUpToDate)
    Swag.require(capture.frames!.frameCount() == 3 and capture.trimStart() == 100_000)
    let saved = expect Capture.load(document)
    defer Memory.delete(saved)
    Swag.require(Path.equals(saved.linkedFile(), path) and saved.linkedUpToDate)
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

    let image = Path.combine(root, "picture.png")
    var picture = Testing.indexedImage(18, 12)
    expect picture.save(image)
    Swag.require(f.gui.dropFilesOnWnd(f.editView, [image.toString()]) == .Copy)
    let capture = unwrap f.main.getCapture()
    Swag.require(capture.isPrivate() and capture.file.isEmpty() and not capture.preview.isValid())
    Swag.require(f.main.privacyIndicator.isLocallyVisible())
    Swag.require(f.main.privacyIndicator.iconColor == f.gui.theme.colors.critical)
    Swag.require(f.main.recentWnd.recentView.items.isEmpty() and g_Library.files.isEmpty())
    Swag.require(f.main.sendComputeCommandStateEvent(ActionFile.SaveAsImage).disabled)
    f.main.editorOptions.confirmLinkedOverwrite = false
    f.main.sendCommandEvent(ActionFile.UpdateLinkedImage)
    f.gui.pump()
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
    Swag.require(timed.file.isEmpty() and f.main.recentWnd.recentView.items.isEmpty() and g_Library.files.isEmpty())
    Swag.require(f.main.fileDlgState.currentFolder.isEmpty() and f.main.fileDlgState.recentFolders.isEmpty())

    timed.setTrim(100_000, 0)
    f.main.sendCommandEvent(ActionFile.UpdateLinkedImage)
    f.gui.pump()
    let updated = unwrap f.main.getCapture()
    Swag.require(updated.isPrivate() and updated.timeline.frameCount == 2)
    Swag.require(f.main.recentWnd.recentView.items.isEmpty() and g_Library.files.isEmpty())
    let libraryAfter = expect Library.enumerateSupportedFiles(Library.getFolder())
    Swag.require(libraryAfter.count == libraryBefore.count)

    publisher.close()
    f.gui.fireTimer(f.main.privacyTimer)
    Swag.require(f.main.getCapture() == null and not f.main.privacyIndicator.isLocallyVisible())
}

// An animated picture from a private mount seeks by the source's frame durations without a sidecar.
#test
{
    let root = Testing.tempFilePath("capture-private-animation-", "")
    expect Directory.create(root)
    defer discard catch Directory.delete(root, recurse: true)
    var publisher: File.MountPrivacyPublisher
    expect publisher.open(root, true)
    let path = Path.combine(root, "animation.gif")
    var gif = expect Gif.AnimationWriter.create(path, 16, 8)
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
