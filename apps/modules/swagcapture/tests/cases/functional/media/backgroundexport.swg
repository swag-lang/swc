#global private

using Swag, Core, Gui, Pixel, Video

// Adds a shape that shows from `timeStart` until the end of the recording.
func addShape(capture: *Capture, timeStart: u64)->*FormShape
{
    let shape = testAddShape(capture, 6, 6, 20, 20)
    shape.timeStart = timeStart
    return shape
}

// Waits until the export thread asked the interface for a frame, without answering it.
func waitFrameRequest(f: *HeadlessFixture)
{
    let deadline = Time.monotonicMicroseconds() + 60_000_000
    while not f.main.mediaExportJob!.frames.isWaiting()
    {
        Swag.require(Time.monotonicMicroseconds() < deadline)
        Thread.sleep(1_ms)
    }
}

func hasTemporaryExport(folder: string)->bool
{
    for ref info in expect Directory.enumerateFiles(folder) where Utf8.startsWith(Path.fileName(info.fullName), ".swag-export-")
    {
        return true
    }

    return false
}

// An annotated animation exported in the background holds the document as it was requested, frame
// for frame, while the editor keeps its playhead and accepts edits.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()

    let capture = testRecordedCapture()
    let file    = String.from(capture.file)
    defer catch Capture.deleteFiles(file)
    defer capture.closeMedia()
    f.editView.setCapture(capture)
    f.capture       = capture
    capture.changed = true
    let shape = addShape(capture, 100_000)
    expect capture.showFrame(1)

    let reference  = Gui.Testing.tempFilePath("reference-", ".gif")
    let background = Gui.Testing.tempFilePath("background-", ".gif")
    defer discard catch File.delete(reference)
    defer discard catch File.delete(background)
    expect capture.exportAnimation(reference)

    f.main.doSaveAsImage(background)
    Swag.require(f.main.mediaExportJob != null and f.main.exportBusy())
    shape.x = 40
    capture.setTrim(100_000, 0)
    f.waitMediaExport()

    Swag.require(capture.playhead == 1 and capture.isTrimmed() and not f.main.exportBusy())
    let left  = expect File.readAllBytes(reference)
    let right = expect File.readAllBytes(background)
    Swag.require(Slice.equals(left.toSlice(), right.toSlice()))
    Swag.require(f.main.savedPaths.count == 1 and Path.equals(f.main.savedPaths[0], background))
}

// An annotated video exported in the background shows the pictures a direct export shows.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()

    let document = testTempCapturePath()
    defer
    {
        f.capture.closeMedia()
        discard catch Capture.deleteFiles(document)
    }

    let picture   = testFramePicture(10, 0)
    var recording = expect Mp4.SoftwareRecording.createVideoOnly(Capture.mediaPathOf(document, .Video), 64, 48, 1_000_000)
    for frame in 4_u64
    {
        expect recording.addFrame(ref picture, FrameSlot{frame, frame * 100_000, 100_000, 0})
    }

    expect recording.end()
    f.capture.file = String.from(document)
    expect f.capture.adoptVideo()
    f.capture.changed = true
    discard addShape(f.capture, 200_000)

    let reference  = Gui.Testing.tempFilePath("reference-", ".mp4")
    let background = Gui.Testing.tempFilePath("background-", ".mp4")
    defer discard catch File.delete(reference)
    defer discard catch File.delete(background)
    for width in [64_s32, 62]
    {
        // Another width than the recording's converts every frame instead of keeping passages.
        f.capture.width = width
        expect f.capture.exportVideo(reference)
        f.main.doSaveAsImage(background)
        f.waitMediaExport()

        var left  = expect Mp4.openReader(reference)
        var right = expect Mp4.openReader(background)
        defer left.close()
        defer right.close()
        Swag.require(left.frameCount() == 4 and right.frameCount() == 4)
        for frame in 4_u64
        {
            let a = expect left.decodeFrame(frame)
            let b = expect right.decodeFrame(frame)
            Swag.require(testSamePixels(ref a, ref b))
        }
    }
}

// An opaque frame without annotations is exported with its exact recorded pixels, which sampling
// them again in the renderer can only round by one level. A transparent one still shows the white
// canvas.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()

    let capture = testRecordedCapture()
    let file    = String.from(capture.file)
    defer catch Capture.deleteFiles(file)
    defer capture.closeMedia()
    f.editView.setCapture(capture)
    f.capture = capture

    var composed: Image
    let transparent = expect capture.exportedFrame(ref composed)
    Swag.require(transparent == ref composed)

    let pixels = capture.backImg.pixels.storage()
    for i in capture.backImg.byteCount / 4
    {
        pixels[i * 4 + 3] = 255
    }

    capture.backgroundChanged()
    let opaque = expect capture.exportedFrame(ref composed)
    Swag.require(opaque == ref capture.backImg)
    let rendered = capture.toImage()
    for i in rendered.byteCount
    {
        Swag.require(Math.abs(cast(s32, opaque.pixels[i]) - rendered.pixels[i]) <= 1)
    }

    discard addShape(capture, 0)
    let annotated = expect capture.exportedFrame(ref composed)
    Swag.require(annotated == ref composed and not testSamePixels(annotated, ref rendered))
}

// Cancelling, or closing the window, while the export thread waits for a frame ends the export
// without a result and leaves the earlier destination.
#test
{
    for closing in [false, true]
    {
        var f: HeadlessFixture
        f.setup(registerHeadlessCommands: true)
        testRegisterIoActions(f.main)

        let capture = testRecordedCapture()
        let file    = String.from(capture.file)
        capture.changed = true
        f.editView.setCapture(capture)
        f.capture = capture
        discard addShape(capture, 0)

        let folder = Gui.Testing.tempFilePath("cancelled-export-", "")
        expect Directory.create(folder)
        let target = Path.combine(folder, "animation.gif")
        discard expect File.writeAllText(target, "previous")
        f.main.doSaveAsImage(target)
        waitFrameRequest(ref f)
        Swag.require(hasTemporaryExport(folder))
        if not closing
        {
            f.main.sendCommandEvent(ActionFile.CancelCutExport)
            f.waitMediaExport()
        }

        capture.closeMedia()
        f.shutdown()
        Swag.require(expect File.readAllText(target) == "previous")
        Swag.require(not hasTemporaryExport(folder))
        discard catch Directory.delete(folder, recurse: true)
        discard catch Capture.deleteFiles(file)
    }
}

// Updating a linked animation brings the capture in step with it, except when the capture was
// edited while the export ran.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    testRegisterIoActions(f.main)
    f.main.editorOptions.confirmLinkedOverwrite = false

    let capture = testRecordedCapture()
    let file    = String.from(capture.file)
    defer catch Capture.deleteFiles(file)
    defer capture.closeMedia()
    f.editView.setCapture(capture)
    f.capture = capture
    let linked = Gui.Testing.tempFilePath("linked-", ".gif")
    defer discard catch File.delete(linked)
    capture.linkedImage    = linked
    capture.linkedUpToDate = false
    capture.changed        = true
    expect capture.save()

    f.main.sendCommandEvent(ActionFile.UpdateLinkedImage)
    f.waitMediaExport()
    Swag.require(File.exists(linked) and capture.linkedUpToDate)

    f.main.sendCommandEvent(ActionFile.UpdateLinkedImage)
    capture.setTrim(100_000, 0)
    f.waitMediaExport()
    Swag.require(not capture.linkedUpToDate)
    let saved = expect Capture.load(file)
    defer Memory.delete(saved)
    Swag.require(saved.isTrimmed() and not saved.linkedUpToDate and Path.equals(saved.linkedImage, linked))
}

// A linked animation updated from the library is recorded in the document, which no editor holds.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    testRegisterIoActions(f.main)
    testPrepareRecentLibrary(f.main)
    let library = f.setupLibraryWnd()
    f.main.editorOptions.confirmLinkedOverwrite = false

    let capture = testRecordedCapture()
    let file    = String.from(capture.file)
    defer catch Capture.deleteFiles(file)
    let linked = Gui.Testing.tempFilePath("linked-", ".gif")
    defer discard catch File.delete(linked)
    capture.linkedImage    = linked
    capture.linkedUpToDate = false
    capture.changed        = true
    expect capture.save()
    Memory.delete(capture)

    let item = testAddLibraryItem(library.view, file, 1, 1)
    Memory.delete(item.capture)
    item.capture           = expect Capture.load(file, preview: true)
    library.view.focusItem = 0
    f.main.libraryMode     = true
    f.main.sendCommandEvent(ActionFile.UpdateLinkedImage)
    f.main.exportJob!.task.wait()
    f.gui.pump()
    f.waitMediaExport()
    Swag.require(g_CaptureSaves.flush().isEmpty())

    Swag.require(File.exists(linked) and item.capture.linkedUpToDate)
    let saved = expect Capture.load(file)
    defer Memory.delete(saved)
    Swag.require(saved.linkedUpToDate and
                 Path.equals(saved.linkedImage, linked) and
                 saved.timeline.frameCount == 3)
}

// Copying a recording offers its file once the background export has landed, and an earlier copy
// stays on the clipboard until then.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    testRegisterIoActions(f.main)

    let capture = testRecordedCapture()
    let file    = String.from(capture.file)
    defer catch Capture.deleteFiles(file)
    defer capture.closeMedia()
    f.editView.setCapture(capture)
    f.capture = capture
    discard addShape(capture, 0)

    Clipboard.setString("earlier")
    f.main.copyCaptureToClipboard(capture)
    Swag.require(Clipboard.getString() == "earlier" and Clipboard.getFiles().isEmpty())
    Swag.require(f.main.sendComputeCommandStateEvent(ActionFile.CopyImage).disabled)
    Swag.require(f.main.sendComputeCommandStateEvent(ActionCopyPaste.CopyAsImage).disabled)
    f.waitMediaExport()
    let copied = Clipboard.getFiles()
    Swag.require(copied.count == 1 and Path.hasExtension(copied[0], ".gif"))
    defer
    {
        Clipboard.clear()
        discard catch File.delete(copied[0])
    }

    let bytes  = expect File.readAllBytes(copied[0])
    var reader = expect ImageReader.decode("copied.gif", bytes.toSlice())
    Swag.require(reader.info.frames.count == 3)
}

// A library export goes through its annotated recordings and its pictures in order, and a
// cancelled item stops it.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    testRegisterIoActions(f.main)
    let library = f.setupLibraryWnd()

    var files: Array!{String}
    let animation = testRecordedCapture()
    files.add(animation.file)
    discard addShape(animation, 0)
    animation.changed = true
    expect animation.save()
    Memory.delete(animation)

    let picture = Memory.new!{Capture}()
    picture.width, picture.widthOrg   = 16
    picture.height, picture.heightOrg = 10
    picture.backImg                   = Gui.Testing.indexedImage(16, 10)
    picture.file                      = testTempCapturePath()
    picture.changed                   = true
    expect picture.save()
    files.add(picture.file)
    Memory.delete(picture)

    let folder = Gui.Testing.tempFilePath("library-export-", "")
    expect Directory.create(folder)
    defer
    {
        discard catch Directory.delete(folder, recurse: true)
        for file in files
        {
            discard catch Capture.deleteFiles(deref file)
        }
    }

    let gif = Path.combine(folder, Format.toString("%.gif", Path.fileNameWithoutExtension(files[0]) orelse ""))
    let png = Path.combine(folder, Format.toString("%.png", Path.fileNameWithoutExtension(files[1]) orelse ""))
    library.beginExport(files, folder)
    library.exportJob!.task.wait()
    f.gui.pump()
    Swag.require(f.main.mediaExportJob != null and library.exporting)
    f.main.sendCommandEvent(ActionFile.CancelCutExport)
    f.waitMediaExport()
    Swag.require(not library.exporting and not File.exists(gif) and not File.exists(png))

    f.exportLibraryFiles(library, files, folder)
    let bytes  = expect File.readAllBytes(gif)
    var reader = expect ImageReader.decode("library.gif", bytes.toSlice())
    Swag.require(reader.info.frames.count == 3)
    let exported = expect Image.load(png)
    Swag.require(exported.width == 16 and exported.height == 10 and exported.metadata.isEmpty())
}

// Pictures saved one after the other are all written when the window closes at once, and the one
// saved as the linked image is recorded in its document.
#test
{
    var f: HeadlessFixture
    f.setup()
    f.capture.width, f.capture.widthOrg   = 32
    f.capture.height, f.capture.heightOrg = 20
    f.capture.backImg = Gui.Testing.indexedImage(32, 20)
    let document = testTempCapturePath()
    f.capture.file    = String.from(document)
    f.capture.changed = true
    expect f.capture.save()

    let first  = Gui.Testing.tempFilePath("closing-", ".png")
    let linked = Gui.Testing.tempFilePath("closing-", ".png")
    defer
    {
        discard catch File.delete(first)
        discard catch File.delete(linked)
        discard catch Capture.deleteFiles(document)
    }

    f.main.startImageWrite(f.capture, first)
    f.main.startImageWrite(f.capture, linked, linked: true)
    Swag.require(f.main.imageWritesWaiting.count == 1)
    f.shutdown()

    Swag.require((expect Image.load(first)).width == 32 and (expect Image.load(linked)).width == 32)
    let saved = expect Capture.load(document)
    defer Memory.delete(saved)
    Swag.require(Path.equals(saved.linkedImage, linked) and saved.linkedUpToDate)
}
