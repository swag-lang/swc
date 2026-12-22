#global private

using Core, Gui, Pixel

// A private mount that holds one animation of three frames, opened in the editor.
#[Swag.NoCopy]
struct PrivateRecording
{
    f:         HeadlessFixture
    root:      String
    path:      String
    publisher: File.MountPrivacyPublisher
}

impl PrivateRecording
{
    mtd setup()
    {
        .f.setup(registerHeadlessCommands: true)
        testRegisterIoActions(.f.main)
        testPrepareRecentLibrary(.f.main)
        .f.main.editorOptions.confirmLinkedOverwrite = false

        .root = Testing.tempFilePath("capture-private-export-", "")
        expect Directory.create(.root)
        expect .publisher.open(.root, true)
        .path = Path.combine(.root, "animation.gif")
        var gif = expect Gif.AnimationWriter.create(.path, 64, 48)
        for i in 3
        {
            expect gif.addFrame(testFramePicture(cast(u8, 10 + i * 30), cast(s32, i * 8)), 100_000)
        }

        expect gif.end()
        .f.main.loadExternalMedia(.path)
        .f.gui.pump()
        Swag.require(.capture().isPrivate() and .capture().timeline.frameCount == 3)
    }

    mtd shutdown()
    {
        .f.shutdown()
        .publisher.close()
        Clipboard.clear()
        Swag.require(.fileCount() == 1)
        discard catch Directory.delete(.root, recurse: true)
    }

    mtd capture()->*Capture => unwrap .f.main.getCapture()

    // Waits until the export thread asked for its first annotated frame, without answering it.
    mtd waitFrameRequest()
    {
        let deadline = Time.monotonicMicroseconds() + 60_000_000
        while not .f.main.mediaExportJob!.frames.isWaiting()
        {
            Swag.require(Time.monotonicMicroseconds() < deadline)
            Thread.sleep(1_ms)
        }
    }

    // Returns how many files the mount holds: an export must leave none of its own behind.
    mtd fileCount()->u64 => (expect Directory.enumerateFiles(.root)).count
}

// Replacing a private recording runs in the background and opens the result. An edit made
// meanwhile is kept, and the file with it.
#test
{
    var r: PrivateRecording
    r.setup()
    defer r.shutdown()

    let original = expect File.version(r.path)
    let edited   = r.capture()
    discard testAddShape(edited, 6, 6, 20, 20)
    r.f.main.sendCommandEvent(ActionFile.UpdateLinkedImage)
    r.waitFrameRequest()
    edited.setTrim(100_000, 0)
    r.f.waitMediaExport()
    Swag.require(r.capture() == edited and edited.isTrimmed() and edited.forms.count == 1)
    let untouched = expect File.version(r.path)
    Swag.require(untouched == original and r.fileCount() == 1)
    expect edited.showFrame(2)

    r.f.main.sendCommandEvent(ActionFile.UpdateLinkedImage)
    r.f.waitMediaExport()
    let opened = r.capture()
    Swag.require(opened.isPrivate() and opened.forms.isEmpty() and opened.timeline.frameCount == 2)
    Swag.require(r.fileCount() == 1 and r.f.main.savedPaths.isEmpty() and g_Library.files.isEmpty())
}

// A modal command may hold the document: its replacement waits until the command returned.
#test
{
    var r: PrivateRecording
    r.setup()
    defer r.shutdown()

    let before = r.capture()
    before.setTrim(100_000, 0)
    r.f.main.sendCommandEvent(ActionFile.UpdateLinkedImage)
    let main = r.f.main
    discard main.app().doModalLoop(null, func|main|(app)
    {
        Thread.sleep(1_ms)
        if main.mediaExportJob!.landed
        {
            app.exitModal()
        }
    })

    Swag.require(r.capture() == before and before.timeline.frameCount == 3)
    r.f.gui.fireTimer(main.mediaExportTimer)
    Swag.require(main.mediaExportJob == null and main.mediaExportTimer == null)
    Swag.require(r.capture().timeline.frameCount == 2)
}

// A mount that leaves stops every export of its recording, and nothing is published.
#test
{
    for copying in [false, true]
    {
        var r: PrivateRecording
        r.setup()
        defer r.shutdown()

        discard testAddShape(r.capture(), 6, 6, 20, 20)
        Clipboard.setString("earlier")
        r.f.main.sendCommandEvent(copying ? ActionFile.CopyImage : ActionFile.UpdateLinkedImage)
        r.waitFrameRequest()
        let original = expect File.version(r.path)
        r.publisher.close()
        r.f.gui.tickTimer(r.f.main.mediaExportTimer)
        Swag.require(r.f.main.mediaExportJob!.task.isCancelled())
        r.f.waitMediaExport()

        let after = expect File.version(r.path)
        Swag.require(after == original and r.fileCount() == 1)
        Swag.require(Clipboard.getString() == "earlier" and Clipboard.getFiles().isEmpty())
    }
}

// A private copy still lands on its mount after its document closed, and is watched from there:
// the file goes away with the clipboard.
#test
{
    var r: PrivateRecording
    r.setup()
    defer r.shutdown()

    discard testAddShape(r.capture(), 6, 6, 20, 20)
    r.f.main.sendCommandEvent(ActionFile.CopyImage)
    r.waitFrameRequest()
    r.f.editView.setCapture(null)
    r.f.waitMediaExport()

    let copied = Clipboard.getFiles()
    Swag.require(copied.count == 1 and Path.hasExtension(copied[0], ".gif"))
    Swag.require(Path.equals(Path.directoryName(copied[0]) orelse "", r.root) and r.fileCount() == 2)
    Swag.require(r.f.main.privacyTimer != null)
    Clipboard.clear()
    r.f.gui.fireTimer(r.f.main.privacyTimer)
    Swag.require(r.fileCount() == 1)
}

// Closing the window stops a private export: `shutdown` finds only the original on the mount.
#test
{
    for copying in [false, true]
    {
        var r: PrivateRecording
        r.setup()
        discard testAddShape(r.capture(), 6, 6, 20, 20)
        r.f.main.sendCommandEvent(copying ? ActionFile.CopyImage : ActionFile.UpdateLinkedImage)
        r.waitFrameRequest()
        r.shutdown()
    }
}

// The picture of a private capture is not published once its mount left, whatever its target.
#test
{
    var r: PrivateRecording
    r.setup()
    defer r.shutdown()

    let capture = r.capture()
    let origin  = CapturePrivateOrigin{capture.linkedImage, capture.privateSource}
    let target  = Testing.tempFilePath("capture-private-picture-", ".png")
    defer discard catch File.delete(target)
    var image = Testing.indexedImage(17, 13)
    expect saveCaptureImageFile(ref image, "", target, origin)
    Swag.require((expect Image.load(target)).metadata.isEmpty())
    expect File.delete(target)

    r.publisher.close()
    var failure: Swag.Error
    catch saveCaptureImageFile(ref image, "", target, origin) into failure
    Swag.require(failure.value() != null and not File.exists(target))
}

// The progress timer of an export repeats by itself: its ticks add no other one.
#test
{
    var r: PrivateRecording
    r.setup()
    defer r.shutdown()

    discard testAddShape(r.capture(), 6, 6, 20, 20)
    r.f.main.sendCommandEvent(ActionFile.CopyImage)
    r.waitFrameRequest()
    let timer = r.f.main.mediaExportTimer
    for 3
    {
        r.f.gui.tickTimer(timer)
        Swag.require(r.f.main.mediaExportTimer == timer)
    }

    r.f.waitMediaExport()
    Swag.require(r.f.main.mediaExportTimer == null)
}
