#global private

using Swag, Core, Gui, Pixel, File

func testPrepareSavedCapture(capture: *Capture)->String
{
    let path = testTempCapturePath()
    capture.file    = path
    capture.changed = true

    expect capture.save()
    Swag.require(File.exists(path))
    return path
}

func testSamePath(left: String, right: String)->bool
{
    var l = String.from(left)
    var r = String.from(right)
    Path.normalize(ref l)
    Path.normalize(ref r)
    return Path.equals(l, r)
}

func testHasCaptureFileMetadata(img: Image, captureFile: String)->bool
{
    for md in img.metadata
    {
        if md.isTag(CaptureFileMetadataTag)
        {
            if testSamePath(cast(string, md.toSlice()), captureFile)
            {
                return true
            }
        }
    }

    return false
}

// The automatic save snapshots on the interface thread and lands on a job worker:
// scheduling clears the dirty flag immediately, an edit made after scheduling must
// not leak into the file being written, and the flush waits for the atomic replace.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()

    f.capture.title = "Scheduled title"
    let path = testPrepareSavedCapture(f.capture)

    f.capture.changed = true
    expect f.capture.scheduleSave()
    Swag.require(not f.capture.changed)

    // The scheduled write only reads its snapshot, never the live capture.
    f.capture.title = "Mutated after scheduling"

    let failedSave = g_CaptureSaves.flush()
    Swag.require(failedSave.isEmpty())
    Swag.require(g_CaptureSaves.pending == null)

    let saved = expect Capture.load(path)
    defer Memory.delete(saved)
    Swag.require(saved.title == "Scheduled title")
}

// The decoded-picture budget evicts the oldest capture when another one would exceed it.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()

    let firstPath = testPrepareSavedCapture(f.capture)
    defer discard catch File.delete(firstPath)
    let second = expect Capture.load(firstPath)
    defer Memory.delete(second)
    let secondPath = testTempCapturePath()
    defer discard catch File.delete(secondPath)
    second.file    = secondPath
    second.changed = true
    expect second.save()

    let firstCached  = expect Capture.load(firstPath)
    let secondCached = expect Capture.load(secondPath)
    var cache: RecentCaptureCache
    cache.put(firstCached, expect File.info(firstPath))
    Swag.require(cache.entries.count == 1 and cache.bytes > 0)
    cache.maxBytes = cache.bytes
    cache.put(secondCached, expect File.info(secondPath))
    Swag.require(cache.bytes <= cache.maxBytes)
    Swag.require(cache.entries.count == 1 and cache.entries[0]!.capture == secondCached)
}

// New Image uses its real modal dialog, then creates and persists a new capture.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    testRegisterIoActions(f.main)
    testPrepareRecentLibrary(f.main)

    f.gui.clickModalButtonWhenShown(Dialog.BtnOk)
    f.gui.withModalEdit("Width", "48")
    f.gui.withModalEdit("Height", "32")

    let actionExecuted = Gui.Testing.actionExecute!{ActionFile}(f.main, ActionFile.NewImage)
    Swag.require(actionExecuted)
    f.gui.pump()

    Swag.require(f.gui.autoHandled)
    Swag.require(f.gui.openedSurfaceCount() == 0)

    let capture       = unwrap f.main.getCapture()
    let generatedPath = capture.file
    defer
    {
        discard catch File.delete(generatedPath)
        g_Library.files.clear()
    }

    Swag.require(capture.width == 48)
    Swag.require(capture.height == 32)
    Swag.require(capture.backImg.isValid())
    Swag.require(capture.backImg.width == 48)
    Swag.require(capture.backImg.height == 32)
    Swag.require(g_CaptureSaves.flush().isEmpty())
    Swag.require(File.exists(generatedPath))
    Swag.require(f.main.recentWnd.recentView.items.count == 1)
    Swag.require(f.main.recentWnd.recentView.selected == 0)
}

// New From Clipboard consumes the real image clipboard and creates a persisted capture.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    testRegisterIoActions(f.main)
    testPrepareRecentLibrary(f.main)

    Clipboard.addImage(Gui.Testing.indexedImage(19, 11))

    let actionExecuted = Gui.Testing.actionExecute!{ActionFile}(f.main, ActionFile.NewFromClipboard)
    Swag.require(actionExecuted)
    f.gui.pump()

    let capture       = unwrap f.main.getCapture()
    let generatedPath = capture.file
    defer
    {
        discard catch File.delete(generatedPath)
        g_Library.files.clear()
    }

    Swag.require(capture.width == 19)
    Swag.require(capture.height == 11)
    Swag.require(capture.backImg.isValid())
    Swag.require(capture.linkedImage == null)
    Swag.require(g_CaptureSaves.flush().isEmpty())
    Swag.require(File.exists(generatedPath))
    Swag.require(f.main.recentWnd.recentView.items.count == 1)
    Swag.require(f.main.recentWnd.recentView.selected == 0)
}

// Open Image drives the real file dialog, loads a real PNG, then persists a capture.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    testRegisterIoActions(f.main)
    testPrepareRecentLibrary(f.main)

    let sourcePath = Gui.Testing.tempFilePath("capture-", ".png")
    defer discard catch File.delete(sourcePath)
    var source = Gui.Testing.indexedImage(21, 13)
    expect source.save(sourcePath)
    f.gui.acceptModalFileDialog(sourcePath)

    let actionExecuted = Gui.Testing.actionExecute!{ActionFile}(f.main, ActionFile.OpenImage)
    Swag.require(actionExecuted)
    f.gui.pump()

    Swag.require(f.gui.autoHandled)
    Swag.require(f.gui.openedSurfaceCount() == 0)

    let capture       = unwrap f.main.getCapture()
    let generatedPath = capture.file
    defer
    {
        discard catch File.delete(generatedPath)
        g_Library.files.clear()
    }

    Swag.require(capture.width == 21)
    Swag.require(capture.height == 13)
    Swag.require(capture.backImg.isValid())
    Swag.require(testSamePath(capture.linkedImage, sourcePath))
    Swag.require(g_CaptureSaves.flush().isEmpty())
    Swag.require(File.exists(generatedPath))
    Swag.require(f.main.recentWnd.recentView.items.count == 1)
    Swag.require(f.main.recentWnd.recentView.selected == 0)
}

// A picture dropped on the editor opens it, exactly as the Open command does.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    testRegisterIoActions(f.main)
    testPrepareRecentLibrary(f.main)

    let sourcePath = Gui.Testing.tempFilePath("capture-drop-", ".png")
    defer discard catch File.delete(sourcePath)
    var source = Gui.Testing.indexedImage(23, 17)
    expect source.save(sourcePath)

    Swag.require(f.gui.dropFilesOnWnd(f.editView, [sourcePath.toString()]) == Gui.DropEffect.Copy)

    let capture       = unwrap f.main.getCapture()
    let generatedPath = capture.file
    defer
    {
        discard catch File.delete(generatedPath)
        g_Library.files.clear()
    }

    Swag.require(capture.width == 23)
    Swag.require(capture.height == 17)
    Swag.require(testSamePath(capture.linkedImage, sourcePath))
    Swag.require(g_CaptureSaves.flush().isEmpty())
    Swag.require(File.exists(generatedPath))
    Swag.require(f.main.recentWnd.recentView.items.count == 1)
}

// Several pictures dropped at once open one capture each, in the order they were listed.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    testRegisterIoActions(f.main)
    testPrepareRecentLibrary(f.main)

    let firstPath = Gui.Testing.tempFilePath("capture-drop-a-", ".png")
    let lastPath  = Gui.Testing.tempFilePath("capture-drop-b-", ".png")
    defer discard catch File.delete(firstPath)
    defer discard catch File.delete(lastPath)
    var first = Gui.Testing.indexedImage(12, 9)
    var last  = Gui.Testing.indexedImage(31, 7)
    expect first.save(firstPath)
    expect last.save(lastPath)

    Swag.require(f.gui.dropFilesOnWnd(f.editView, [firstPath, lastPath.toString()]) == Gui.DropEffect.Copy)

    defer g_Library.files.clear()
    Swag.require(f.main.recentWnd.recentView.items.count == 2)

    // The last one dropped is the one left on the easel.
    let capture = unwrap f.main.getCapture()
    defer discard catch File.delete(capture.file)
    Swag.require(capture.width == 31)
    Swag.require(capture.height == 7)
    Swag.require(testSamePath(capture.linkedImage, lastPath))
}

// A file no decoder claims is refused, and leaves the editor on what it was showing.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    testRegisterIoActions(f.main)
    testPrepareRecentLibrary(f.main)

    let before = f.main.getCapture()
    Swag.require(f.gui.dropFilesOnWnd(f.editView, ["c:/notes/readme.txt"]) == Gui.DropEffect.None)
    Swag.require(f.main.getCapture() == before)
    Swag.require(f.main.recentWnd.recentView.items.count == 0)
}

// The file actions recognize common aliases without inheriting scientific image formats.
#test
{
    let path   = Gui.Testing.tempFilePath("capture-format-", ".JFIF")
    let target = Gui.Testing.tempFilePath("capture-format-", ".fits")
    let pngWithJpegName = Gui.Testing.tempFilePath("capture-format-", ".jpg")
    defer discard catch File.delete(path)
    defer discard catch File.delete(target)
    defer discard catch File.delete(pngWithJpegName)

    var image = Gui.Testing.indexedImage(17, 13)
    expect saveCaptureImageFile(ref image, "source.scc", path)
    let opened = expect CaptureImages.load(path)
    Swag.require(opened.width == image.width and opened.height == image.height)
    Swag.require(CaptureImages.canLoad(path) and CaptureImages.canSave(path))
    Swag.require(not CaptureImages.canLoad(target) and not CaptureImages.canSave(target))

    let png = expect Png.encodeToBytes(image)
    expect File.writeAllBytes(pngWithJpegName, png.toSlice())
    let decoded = expect CaptureImages.load(pngWithJpegName)
    Swag.require(decoded.pixelColor(4, 4) == image.pixelColor(4, 4))

    var failure: Swag.Error
    catch saveCaptureImageFile(ref image, "source.scc", target) into failure
    Swag.require(failure.value() is Errors.UnsupportedFormatError)
    Swag.require(not File.exists(target))
}

// Save As Image writes a real PNG that can be loaded back with Swag Capture metadata.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    testRegisterIoActions(f.main)

    f.capture.width   = 32
    f.capture.height  = 20
    f.capture.backImg = Gui.Testing.indexedImage(32, 20)

    let capturePath = testPrepareSavedCapture(f.capture)
    defer discard catch File.delete(capturePath)
    let pngPath = Gui.Testing.tempFilePath("capture-", ".png")
    defer discard catch File.delete(pngPath)
    f.main.doSaveAsImage(pngPath)
    Swag.require(f.main.imageWriteJob != null)
    f.waitImageWrite()
    Swag.require(f.main.imageWriteJob == null)

    Swag.require(File.exists(pngPath))

    let saved = expect Image.load(pngPath)
    Swag.require(saved.isValid())
    Swag.require(saved.width == 32)
    Swag.require(saved.height == 20)
    Swag.require(saved.metadata.count > 0)
    Swag.require(testHasCaptureFileMetadata(saved, capturePath))
}

// Saving the picture to another file leaves a stale linked image stale; saving it over the linked
// image brings the capture back in step.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    testRegisterIoActions(f.main)

    f.capture.width   = 32
    f.capture.height  = 20
    f.capture.backImg = Gui.Testing.indexedImage(32, 20)
    let capturePath = testPrepareSavedCapture(f.capture)
    defer discard catch File.delete(capturePath)
    let linkedPath = Gui.Testing.tempFilePath("linked-", ".png")
    defer discard catch File.delete(linkedPath)
    let otherPath = Gui.Testing.tempFilePath("other-", ".png")
    defer discard catch File.delete(otherPath)

    f.capture.linkedImage    = linkedPath
    f.capture.linkedUpToDate = false
    f.main.doSaveAsImage(otherPath)
    f.waitImageWrite()
    Swag.require(File.exists(otherPath))
    Swag.require(not f.capture.linkedUpToDate)

    f.main.doSaveAsImage(linkedPath)
    f.waitImageWrite()
    Swag.require(File.exists(linkedPath))
    Swag.require(f.capture.linkedUpToDate)
}

// The Save As Image command drives the real file dialog before writing the PNG.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    testRegisterIoActions(f.main)

    f.capture.width   = 34
    f.capture.height  = 22
    f.capture.backImg = Gui.Testing.indexedImage(34, 22)

    let capturePath = testPrepareSavedCapture(f.capture)
    defer discard catch File.delete(capturePath)
    let pngPath = Gui.Testing.tempFilePath("capture-", ".png")
    defer discard catch File.delete(pngPath)
    f.gui.acceptModalFileDialog(pngPath)

    f.main.sendCommandEvent(ActionFile.SaveAsImage)
    f.waitImageWrite()

    Swag.require(f.gui.autoHandled)
    Swag.require(f.gui.openedSurfaceCount() == 0)
    Swag.require(File.exists(pngPath))

    let saved = expect Image.load(pngPath)
    Swag.require(saved.isValid())
    Swag.require(saved.width == 34)
    Swag.require(saved.height == 22)
    Swag.require(testHasCaptureFileMetadata(saved, capturePath))
}

// Existing file targets exercise the nested overwrite confirmation from FileDlg.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    testRegisterIoActions(f.main)

    f.capture.width   = 40
    f.capture.height  = 30
    f.capture.backImg = Gui.Testing.indexedImage(40, 30)

    let capturePath = testPrepareSavedCapture(f.capture)
    defer discard catch File.delete(capturePath)
    let pngPath = Gui.Testing.tempFilePath("capture-", ".png")
    defer discard catch File.delete(pngPath)
    var oldImage = Image.create(3, 2, .BGRA8)
    oldImage.fill(ColorRed)
    expect oldImage.save(pngPath)
    f.gui.acceptModalFileDialog(pngPath)
    f.gui.thenClickModalButton(Dialog.BtnYes)

    f.main.sendCommandEvent(ActionFile.SaveAsImage)
    f.waitImageWrite()

    Swag.require(f.gui.autoHandled)
    Swag.require(f.gui.openedSurfaceCount() == 0)

    let saved = expect Image.load(pngPath)
    Swag.require(saved.isValid())
    Swag.require(saved.width == 40)
    Swag.require(saved.height == 30)
    Swag.require(testHasCaptureFileMetadata(saved, capturePath))
}

// Save As Linked Image persists the linked file association into the capture file.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    testRegisterIoActions(f.main)

    f.capture.width   = 28
    f.capture.height  = 18
    f.capture.backImg = Gui.Testing.indexedImage(28, 18)

    let capturePath = testPrepareSavedCapture(f.capture)
    defer discard catch File.delete(capturePath)
    let linkedPath = Gui.Testing.tempFilePath("capture-", ".png")
    defer discard catch File.delete(linkedPath)
    f.main.doSaveAsImage(linkedPath, linked: true)
    f.waitImageWrite()

    Swag.require(File.exists(linkedPath))
    Swag.require(f.capture.linkedImage == linkedPath)
    Swag.require(f.capture.linkedUpToDate)

    let loaded = expect Capture.load(capturePath)
    defer Memory.delete(loaded)
    Swag.require(loaded.linkedImage == linkedPath)
    Swag.require(loaded.linkedUpToDate)
}

// The linked-image variant uses the same real file dialog and persists the chosen path.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    testRegisterIoActions(f.main)

    f.capture.width   = 36
    f.capture.height  = 24
    f.capture.backImg = Gui.Testing.indexedImage(36, 24)

    let capturePath = testPrepareSavedCapture(f.capture)
    defer discard catch File.delete(capturePath)
    let linkedPath = Gui.Testing.tempFilePath("capture-", ".png")
    defer discard catch File.delete(linkedPath)
    f.gui.acceptModalFileDialog(linkedPath)

    f.main.sendCommandEvent(ActionFile.SaveAsLinkedImage)
    f.waitImageWrite()

    Swag.require(f.gui.autoHandled)
    Swag.require(f.gui.openedSurfaceCount() == 0)
    Swag.require(File.exists(linkedPath))
    Swag.require(testSamePath(f.capture.linkedImage, linkedPath))
    Swag.require(f.capture.linkedUpToDate)

    let loaded = expect Capture.load(capturePath)
    defer Memory.delete(loaded)
    Swag.require(testSamePath(loaded.linkedImage, linkedPath))
    Swag.require(loaded.linkedUpToDate)
}

// Updating an existing linked image avoids the file dialog and still exercises
// real PNG output plus capture-file persistence.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    testRegisterIoActions(f.main)

    f.capture.width   = 26
    f.capture.height  = 16
    f.capture.backImg = Gui.Testing.indexedImage(26, 16)

    let capturePath = testPrepareSavedCapture(f.capture)
    defer discard catch File.delete(capturePath)
    let linkedPath = Gui.Testing.tempFilePath("capture-", ".png")
    defer discard catch File.delete(linkedPath)
    f.capture.linkedImage    = linkedPath
    f.capture.linkedUpToDate = false
    f.main.editorOptions.confirmLinkedOverwrite = false

    f.main.sendCommandEvent(ActionFile.UpdateLinkedImage)
    f.waitImageWrite()

    Swag.require(File.exists(linkedPath))
    Swag.require(f.capture.linkedUpToDate)

    let linked = expect Image.load(linkedPath)
    Swag.require(linked.isValid())
    Swag.require(linked.width == 26)
    Swag.require(linked.height == 16)
    Swag.require(testHasCaptureFileMetadata(linked, capturePath))

    let loaded = expect Capture.load(capturePath)
    defer Memory.delete(loaded)
    Swag.require(loaded.linkedImage == linkedPath)
    Swag.require(loaded.linkedUpToDate)
}

// Updating a linked image also works through the real overwrite confirmation dialog.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    testRegisterIoActions(f.main)

    f.capture.width   = 38
    f.capture.height  = 26
    f.capture.backImg = Gui.Testing.indexedImage(38, 26)

    let capturePath = testPrepareSavedCapture(f.capture)
    defer discard catch File.delete(capturePath)
    let linkedPath = Gui.Testing.tempFilePath("capture-", ".png")
    defer discard catch File.delete(linkedPath)
    f.capture.linkedImage    = linkedPath
    f.capture.linkedUpToDate = false
    f.main.editorOptions.confirmLinkedOverwrite = true

    f.gui.clickModalButtonWhenShown(Dialog.BtnYes)

    f.main.sendCommandEvent(ActionFile.UpdateLinkedImage)
    f.waitImageWrite()

    Swag.require(f.gui.autoHandled)
    Swag.require(f.gui.openedSurfaceCount() == 0)
    Swag.require(File.exists(linkedPath))
    Swag.require(f.capture.linkedUpToDate)

    let linked = expect Image.load(linkedPath)
    Swag.require(linked.isValid())
    Swag.require(linked.width == 38)
    Swag.require(linked.height == 26)
    Swag.require(testHasCaptureFileMetadata(linked, capturePath))

    let loaded = expect Capture.load(capturePath)
    defer Memory.delete(loaded)
    Swag.require(testSamePath(loaded.linkedImage, linkedPath))
    Swag.require(loaded.linkedUpToDate)
}

// Unlinking an image goes through the confirmation dialog and persists the capture.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    testRegisterIoActions(f.main)
    f.main.recentWnd = RecentWnd.create(f.main, f.main)

    f.capture.width   = 24
    f.capture.height  = 18
    f.capture.backImg = Gui.Testing.indexedImage(24, 18)

    let capturePath = testPrepareSavedCapture(f.capture)
    defer discard catch File.delete(capturePath)
    let linkedPath = Gui.Testing.tempFilePath("capture-", ".png")
    f.capture.linkedImage    = linkedPath
    f.capture.linkedUpToDate = true
    f.capture.changed        = true
    expect f.capture.save()
    f.gui.clickModalButtonWhenShown(Dialog.BtnYes)

    f.main.sendCommandEvent(ActionFile.UnlinkImage)
    f.gui.pump()

    Swag.require(f.gui.autoHandled)
    Swag.require(f.gui.openedSurfaceCount() == 0)
    Swag.require(f.capture.linkedImage.isEmpty())
    Swag.require(not f.capture.linkedUpToDate)

    let loaded = expect Capture.load(capturePath)
    defer Memory.delete(loaded)
    Swag.require(loaded.linkedImage.isEmpty())
    Swag.require(not loaded.linkedUpToDate)
}

// Duplicate Capture creates an independent capture file and recent entry.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    testRegisterIoActions(f.main)
    testPrepareRecentLibrary(f.main)

    discard testAddShape(f.capture, 4, 5, 12, 13)
    let originalPath = testPrepareSavedCapture(f.capture)
    defer discard catch File.delete(originalPath)
    let actionExecuted = Gui.Testing.actionExecute!{ActionFile}(f.main, ActionFile.DupCapture)
    Swag.require(actionExecuted)
    Swag.require(f.main.duplicateJob != null)
    f.main.duplicateJob.task.wait()
    f.gui.pump()

    Swag.require(f.main.recentWnd.recentView.items.count == 1)
    Swag.require(f.main.recentWnd.recentView.selected == Swag.U64.Max)
    f.main.recentWnd.loadJob!.task.wait()
    f.gui.pump()
    Swag.require(f.main.recentWnd.recentView.selected == 0)

    let duplicatedPath = f.main.recentWnd.recentView.items[0]!.file
    defer
    {
        discard catch File.delete(duplicatedPath)
        g_Library.files.clear()
    }

    Swag.require(not testSamePath(duplicatedPath, originalPath))
    Swag.require(File.exists(duplicatedPath))

    let duplicated = expect Capture.load(duplicatedPath)
    defer Memory.delete(duplicated)
    Swag.require(duplicated.forms.count == 1)
    Swag.require(duplicated.linkedImage == null)
}

// Delete Capture confirms through the real modal and removes the selected capture file.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    testRegisterIoActions(f.main)
    testPrepareRecentLibrary(f.main)
    g_Library.onDeleteFile += func|recent = f.main.recentWnd|(file) { recent.onLibraryFileDeleted(file) }

    let capturePath = testPrepareSavedCapture(f.capture)
    g_Library.addFile(capturePath)

    let loaded = expect f.main.recentWnd.addRecent(capturePath, true, true)
    Memory.delete(loaded)
    f.main.recentWnd.loadJob!.task.wait()
    f.gui.pump()
    Swag.require(f.main.recentWnd.recentView.selected == 0)

    // The library observer is registered after the history observer, as it is when the user
    // opens the library after editing a new capture. Both observers must receive a stable path
    // even though the first one destroys the history item that supplied it.
    f.main.libWnd = LibraryWnd.create(f.main)
    f.main.libWnd.fill()
    f.main.libWnd.view.stopLoading()

    f.gui.clickModalButtonWhenShown(Dialog.BtnYes)

    let actionExecuted = Gui.Testing.actionExecute!{ActionFile}(f.main, ActionFile.DeleteCapture)
    Swag.require(actionExecuted)
    f.gui.pump()

    Swag.require(f.gui.autoHandled)
    Swag.require(f.gui.openedSurfaceCount() == 0)
    Swag.require(not File.exists(capturePath))
    Swag.require(g_Library.files.count == 0)
    Swag.require(f.main.recentWnd.recentView.items.count == 0)
    Swag.require(f.main.libWnd.view.items.count == 0)
}

// File Details opens a real modal dialog after reading the saved capture size
// from disk; the headless modal helper closes it through its one Close button.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    testRegisterIoActions(f.main)

    let capturePath = testPrepareSavedCapture(f.capture)
    defer discard catch File.delete(capturePath)
    f.gui.clickModalButtonWhenShown(Dialog.BtnCancel)

    f.main.sendCommandEvent(ActionFile.FileDetails)
    f.gui.pump()

    Swag.require(f.gui.autoHandled)
    Swag.require(f.gui.openedSurfaceCount() == 0)
}

// Opening a library item replaces the editor document only after saving that editor document.
// Library mode exposes a lightweight preview through MainWnd.getCapture(); it must never stand in
// for the independently owned capture that EditView is about to release.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    testPrepareRecentLibrary(f.main)
    let lib = f.setupLibraryWnd()

    let editorPath = testPrepareSavedCapture(f.capture)
    defer discard catch File.delete(editorPath)
    f.capture.title   = "Unsaved editor title"
    f.capture.changed = true

    let other = Memory.new!{Capture}()
    other.width, other.widthOrg   = 37
    other.height, other.heightOrg = 23
    other.backImg                 = Gui.Testing.indexedImage(37, 23)
    other.preview                 = Gui.Testing.indexedImage(32, 20)
    let otherPath = testPrepareSavedCapture(other)
    defer
    {
        discard catch File.delete(otherPath)
        Memory.delete(other)
    }

    f.main.recentWnd.addRecent(otherPath, other.preview, front: true)
    discard testAddLibraryItem(lib.view, otherPath, 1, 1)
    lib.view.focusItem = 0
    f.main.libraryMode = true

    f.main.recentWnd.recentView.requestSelect(0)
    f.main.recentWnd.loadJob!.task.wait()
    f.gui.pump()
    Swag.require(g_CaptureSaves.flush().isEmpty())

    let saved = expect Capture.load(editorPath)
    defer Memory.delete(saved)
    Swag.require(saved.title == "Unsaved editor title")
    Swag.require(f.main.editWnd.getCapture()!.file == otherPath)
}

// Revisiting an unchanged picture reuses its decoded document; replacing an inactive file
// forces a new decode instead of reopening stale pixels or metadata.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    testPrepareRecentLibrary(f.main)

    let first = Memory.new!{Capture}()
    first.width, first.widthOrg   = 41
    first.height, first.heightOrg = 29
    first.backImg                 = Gui.Testing.indexedImage(41, 29)
    first.preview                 = Gui.Testing.indexedImage(32, 20)
    let firstPath = testPrepareSavedCapture(first)
    defer
    {
        discard catch File.delete(firstPath)
        Memory.delete(first)
    }

    let second = Memory.new!{Capture}()
    second.width, second.widthOrg   = 43
    second.height, second.heightOrg = 31
    second.backImg                  = Gui.Testing.indexedImage(43, 31)
    second.preview                  = Gui.Testing.indexedImage(32, 20)
    let secondPath = testPrepareSavedCapture(second)
    defer
    {
        discard catch File.delete(secondPath)
        Memory.delete(second)
    }

    let recent = f.main.recentWnd
    recent.addRecent(firstPath, first.preview, front: false)
    recent.addRecent(secondPath, second.preview, front: false)
    recent.recentView.requestSelect(0)
    recent.loadJob!.task.wait()
    f.gui.pump()
    let firstOpened = unwrap f.main.editWnd.getCapture()

    recent.recentView.requestSelect(1)
    recent.loadJob.task.wait()
    f.gui.pump()
    Swag.require(recent.captureCache.entries.count == 1)
    Swag.require(recent.captureCache.entries[0]!.capture == firstOpened)
    Swag.require(firstOpened.editView == null and not firstOpened.backTexture.isValid())

    // A revisit transfers the same decoded document back without scheduling a decode.
    recent.recentView.requestSelect(0)
    Swag.require(recent.loadJob == null)
    Swag.require(f.main.editWnd.getCapture() == firstOpened)
    Swag.require(recent.captureCache.entries.count == 1)

    // A replacement of the inactive file invalidates its cached document.
    second.title   = "A replacement with a longer title"
    second.changed = true
    expect second.save()
    recent.recentView.requestSelect(1)
    Swag.require(recent.loadJob != null)
    recent.loadJob.task.wait()
    f.gui.pump()
    Swag.require(f.main.editWnd.getCapture()!.title == second.title)

    // An outgoing edit is written from its snapshot and never cached as the old revision.
    let edited = unwrap f.main.editWnd.getCapture()
    edited.title   = "Edited again"
    edited.changed = true
    recent.recentView.requestSelect(0)
    Swag.require(f.main.editWnd.getCapture() == firstOpened)
    Swag.require(recent.captureCache.entries.isEmpty())
    Swag.require(g_CaptureSaves.flush().isEmpty())
    let saved = expect Capture.load(secondPath)
    defer Memory.delete(saved)
    Swag.require(saved.title == "Edited again")
}

// A later recent selection wins while the first file is still decoding, and the editor keeps
// its current capture until the requested file is ready.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    testPrepareRecentLibrary(f.main)

    let first = Memory.new!{Capture}()
    first.width, first.widthOrg   = 41
    first.height, first.heightOrg = 29
    first.backImg                 = Gui.Testing.indexedImage(41, 29)
    first.preview                 = Gui.Testing.indexedImage(32, 20)
    let firstPath = testPrepareSavedCapture(first)
    defer
    {
        discard catch File.delete(firstPath)
        Memory.delete(first)
    }

    let second = Memory.new!{Capture}()
    second.width, second.widthOrg   = 43
    second.height, second.heightOrg = 31
    second.backImg                  = Gui.Testing.indexedImage(43, 31)
    second.preview                  = Gui.Testing.indexedImage(32, 20)
    let secondPath = testPrepareSavedCapture(second)
    defer
    {
        discard catch File.delete(secondPath)
        Memory.delete(second)
    }

    let recent = f.main.recentWnd
    recent.addRecent(firstPath, first.preview, front: false)
    recent.addRecent(secondPath, second.preview, front: false)
    recent.recentView.requestSelect(0)
    recent.recentView.requestSelect(1)

    // The first decode may finish, but only the last requested file may enter the editor.
    Swag.require(recent.recentView.selected == Swag.U64.Max)
    Swag.require(f.main.editWnd.getCapture() == f.capture)
    recent.loadJob!.task.wait()
    f.gui.pump()
    Swag.require(recent.loadJob and recent.loadJob.file == secondPath)
    recent.loadJob.task.wait()
    f.gui.pump()
    Swag.require(recent.loadJob == null)
    Swag.require(recent.recentView.selected == 1)
    Swag.require(f.main.editWnd.getCapture()!.file == secondPath)

    // Canceling a submitted decode leaves the active document intact.
    recent.recentView.requestSelect(0)
    recent.cancelRequestedSelection()
    recent.loadJob.task.wait()
    f.gui.pump()
    Swag.require(recent.recentView.selected == 1)
    Swag.require(f.main.editWnd.getCapture()!.file == secondPath)
}

// Switching after a second edit preserves that final version even when an earlier background
// save is still using the one writer slot.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    testPrepareRecentLibrary(f.main)

    let previousPath = testPrepareSavedCapture(f.capture)
    defer discard catch File.delete(previousPath)
    f.capture.title   = "Earlier edit"
    f.capture.changed = true
    expect f.capture.scheduleSave()
    f.capture.title   = "Final edit"
    f.capture.changed = true

    let next = Memory.new!{Capture}()
    next.width, next.widthOrg   = 43
    next.height, next.heightOrg = 31
    next.backImg                = Gui.Testing.indexedImage(43, 31)
    next.preview                = Gui.Testing.indexedImage(32, 20)
    let nextPath = testPrepareSavedCapture(next)
    defer
    {
        discard catch File.delete(nextPath)
        Memory.delete(next)
    }

    let recent = f.main.recentWnd
    recent.addRecent(nextPath, next.preview)
    recent.recentView.requestSelect(0)
    recent.loadJob!.task.wait()
    f.gui.pump()

    // The first save may still own the slot when decode finishes. Let it complete, then
    // publish the new document after the final outgoing edit has been snapshotted.
    if recent.selectionTimer
    {
        g_CaptureSaves.pending!.task.wait()
        f.gui.fireTimer(recent.selectionTimer)
    }

    Swag.require(recent.recentView.selected == 0)
    Swag.require(f.main.editWnd.getCapture()!.file == nextPath)
    Swag.require(g_CaptureSaves.flush().isEmpty())

    let saved = expect Capture.load(previousPath)
    defer Memory.delete(saved)
    Swag.require(saved.title == "Final edit")
}

// A failed background open leaves the existing editor and the recent preview available, and
// reports the file that could not be opened.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    testPrepareRecentLibrary(f.main)

    let capture = Memory.new!{Capture}()
    capture.width, capture.widthOrg   = 41
    capture.height, capture.heightOrg = 29
    capture.backImg                   = Gui.Testing.indexedImage(41, 29)
    capture.preview                   = Gui.Testing.indexedImage(32, 20)
    let path = testPrepareSavedCapture(capture)
    defer Memory.delete(capture)

    let recent = f.main.recentWnd
    recent.addRecent(path, capture.preview)
    expect File.delete(path)

    f.gui.clickModalButtonWhenShown(Dialog.BtnOk)
    recent.recentView.requestSelect(0)
    recent.loadJob!.task.wait()
    f.gui.pump()

    Swag.require(f.gui.autoHandled)
    Swag.require(recent.recentView.selected == Swag.U64.Max)
    Swag.require(f.main.editWnd.getCapture() == f.capture)
    Swag.require(recent.recentView.items.count == 1)
}

// Moving an existing recent item to the front keeps the old selected item identified while its
// zoom is saved. The selection index follows the pointer relocation before the new item is opened.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    testPrepareRecentLibrary(f.main)

    let first = Memory.new!{Capture}()
    first.width, first.widthOrg   = 41
    first.height, first.heightOrg = 29
    first.backImg                 = Gui.Testing.indexedImage(41, 29)
    first.preview                 = Gui.Testing.indexedImage(32, 20)
    let firstPath = testPrepareSavedCapture(first)
    defer
    {
        discard catch File.delete(firstPath)
        Memory.delete(first)
    }

    let second = Memory.new!{Capture}()
    second.width, second.widthOrg   = 43
    second.height, second.heightOrg = 31
    second.backImg                  = Gui.Testing.indexedImage(43, 31)
    second.preview                  = Gui.Testing.indexedImage(32, 20)
    let secondPath = testPrepareSavedCapture(second)
    defer
    {
        discard catch File.delete(secondPath)
        Memory.delete(second)
    }

    f.main.recentWnd.addRecent(firstPath, first.preview, front: false)
    f.main.recentWnd.addRecent(secondPath, second.preview, front: false)
    f.main.recentWnd.recentView.requestSelect(0)
    f.main.recentWnd.loadJob!.task.wait()
    f.gui.pump()
    f.main.editWnd.editView.setZoom(1.75)

    f.main.recentWnd.addRecent(secondPath, second.preview, front: true, sel: true)
    f.main.recentWnd.loadJob.task.wait()
    f.gui.pump()

    Swag.require(f.main.recentWnd.recentView.items[0]!.file == secondPath)
    Swag.require(f.main.recentWnd.recentView.items[1]!.file == firstPath)
    Swag.require(Math.isEqualEpsilon(f.main.recentWnd.recentView.items[1]!.zoom, 1.75, 0.001))
    Swag.require(f.main.recentWnd.recentView.selected == 0)
}

// Startup displays the first preview before decoding its full image, while the complete library
// index stays lazy until the user opens the library surface.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()

    let root = Gui.Testing.tempFilePath("capture-startup-", "")
    expect Directory.create(root)
    defer discard catch Directory.delete(root, recurse: true)
    let previousDefault = g_Library.defaultFolder
    defer g_Library.defaultFolder = previousDefault
    g_Library.defaultFolder = root
    expect g_Library.setFolder(root)

    // State shares the file extension but must never consume a recent-document load turn.
    discard expect File.writeAllText(Library.getStatePath(), "application state")

    f.capture.preview = Gui.Testing.indexedImage(32, 20)
    f.capture.file    = Path.combine(root, "newest.scc")
    f.capture.changed = true
    expect f.capture.save()
    let capturePath = String.from(f.capture.file)

    f.editView.capture = null
    Memory.delete(f.capture)
    f.main.recentWnd = RecentWnd.create(f.main, f.main)
    f.main.recentWnd.scheduleLoadRecent()
    Swag.require(not f.main.recentWnd.loadDone)

    // The tick does not drain the posted events, as `fireTimer` would: the full decode it starts
    // runs on a worker, and a worker done before that drain would land in the editor before the
    // test could see it still empty.
    f.gui.tickTimer(f.main.recentWnd.loadTimer)
    Swag.require(f.main.recentWnd.loadDone)
    Swag.require(f.main.recentWnd.pendingRecentFiles.count == 1)
    Swag.require(f.main.editWnd.getCapture() == null)
    Swag.require(f.main.recentWnd.recentView.items.count == 1)
    Swag.require(f.main.recentWnd.loadJob != null)
    Swag.require(not f.main.recentWnd.loadTimer)
    Swag.require((expect Library.enumerateSupportedFiles(root)).count == 1)

    f.main.recentWnd.loadJob.task.wait()
    f.gui.pump()
    Swag.require(f.main.editWnd.getCapture()!.file == capturePath)

    // The same basename remains an ordinary capture outside the reserved state path.
    let elsewhere = Path.combine(root, "elsewhere")
    expect Directory.create(elsewhere)
    let captureBytes = expect File.readAllBytes(capturePath)
    discard expect File.writeAllBytes(Path.combine(elsewhere, "settings.scc"), captureBytes.toSlice())
    Swag.require((expect Library.enumerateSupportedFiles(elsewhere)).count == 1)

    Swag.require(not g_Library.loaded)
    while f.main.recentWnd.loadTimer
    {
        let timer = f.main.recentWnd.loadTimer
        f.gui.fireTimer(timer)
    }

    Swag.require(not g_Library.loaded)
    Swag.require(f.main.recentWnd.recentView.items.count == 1)
    Swag.require(f.main.recentWnd.recentView.selected == 0)
    Swag.require(f.main.editWnd.getCapture()!.file == capturePath)
    Swag.require(g_Library.files.count == 1)
}

// Captures created from an in-memory image use the preview overload directly. Keep that path
// bounded too, otherwise each new capture retains another thumbnail texture indefinitely.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    testPrepareRecentLibrary(f.main)

    let preview = Gui.Testing.indexedImage(32, 20)
    for i in 16
    {
        f.main.recentWnd.addRecent(Format.toString("capture-%", i), preview, front: true)
    }

    Swag.require(f.main.recentWnd.recentView.items.count == 15)
    Swag.require(f.main.recentWnd.recentView.items[0]!.file == "capture-15")
    Swag.require(f.main.recentWnd.recentView.items.back()!.file == "capture-1")

    f.main.recentWnd.recentView.selected = 14
    f.main.recentWnd.addRecent("one-more", preview, front: true)
    Swag.require(f.main.recentWnd.recentView.selected == Swag.U64.Max)
}

// A picture opened from a file is known by its own name, not by the generated name of the
// library file that stores it; a title or a source application still comes first.
#test
{
    var capture: Capture
    capture.file        = Path.combine(Env.sandboxRoot(), "11_15_2026_22_22_15.scc")
    capture.linkedImage = Path.combine(Env.sandboxRoot(), "pictures", "release notes.png")
    Swag.require(capture.displayName() == "release notes")

    capture.sourceApplication = "Swag Scope"
    Swag.require(capture.displayName() == "Swag Scope")
    capture.title = "Toolbar"
    Swag.require(capture.displayName() == "Toolbar")

    capture.title.clear()
    capture.sourceApplication.clear()
    capture.linkedImage.clear()
    Swag.require(capture.displayName() == "11_15_2026_22_22_15")

    // A rename starts from the name shown, but not from a generated library file name.
    Swag.require(capture.editableName().isEmpty())
    capture.linkedImage = Path.combine(Env.sandboxRoot(), "pictures", "release notes.png")
    Swag.require(capture.editableName() == "release notes")
}

// The chunk identifiers stored in a capture file. A copied chunk keeps its identifier and an
// encoded one gets a new one, so two saves share exactly the chunks the second one copied.
func testStoredChunkIds(path: String)->Array!{Guid128}
{
    var reader: Scc.Reader
    expect reader.initialize(path)
    defer reader.close()
    var result: #returntype
    for chunk in reader.chunks()
    {
        result.add(chunk.id)
    }

    return result
}

func testSharedChunks(first, second: Array!{Guid128})->u32
{
    var result: u32
    for id in first where second.contains(id)
    {
        result += 1
    }

    return result
}

// An automatic save after an edit that leaves the background alone copies the stored
// background and original descriptors and their pixel blocks instead of encoding them again.
#test
{
    let capture = Memory.new!{Capture}()
    defer Memory.delete(capture)
    capture.width, capture.widthOrg   = 40
    capture.height, capture.heightOrg = 30
    capture.backImg                   = Gui.Testing.indexedImage(40, 30)
    capture.backImgOriginal           = Gui.Testing.indexedImage(40, 30)
    let path = testPrepareSavedCapture(capture)
    defer discard catch File.delete(path)
    let first = testStoredChunkIds(path)

    capture.title   = "Renamed"
    capture.changed = true
    expect capture.scheduleSave()
    Swag.require(g_CaptureSaves.flush().isEmpty())

    Swag.require(testSharedChunks(first, testStoredChunkIds(path)) == 4)
    let loaded = expect Capture.load(path)
    defer Memory.delete(loaded)
    Swag.require(loaded.title == "Renamed")
    Swag.require(testSamePixels(ref loaded.backImg, ref capture.backImg))
    Swag.require(testSamePixels(ref loaded.backImgOriginal, ref capture.backImgOriginal))
}

// A background command after a save is written by the next save, and so is its undo.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    f.capture.width   = 30
    f.capture.height  = 20
    f.capture.backImg = Gui.Testing.indexedImage(30, 20)
    let path = testPrepareSavedCapture(f.capture)
    defer discard catch File.delete(path)
    let first = testStoredChunkIds(path)

    f.main.sendCommandEvent(ActionImage.RotateImageRight)
    f.capture.changed = true
    expect f.capture.save()
    Swag.require(testSharedChunks(first, testStoredChunkIds(path)) == 0)
    let rotated = expect Capture.load(path)
    defer Memory.delete(rotated)
    Swag.require(rotated.backImg.width == 20)
    Swag.require(testSamePixels(ref rotated.backImg, ref f.capture.backImg))
    Swag.require(testSamePixels(ref rotated.backImgOriginal, ref f.capture.backImgOriginal))

    f.capture.undo()
    f.capture.changed = true
    expect f.capture.save()
    let restored = expect Capture.load(path)
    defer Memory.delete(restored)
    Swag.require(restored.backImg.width == 30)
    Swag.require(testSamePixels(ref restored.backImg, ref f.capture.backImg))
}

// A file replaced outside the editor no longer holds the chunks of the last save, so the next
// save encodes the live background instead of copying someone else's.
#test
{
    let capture = Memory.new!{Capture}()
    defer Memory.delete(capture)
    capture.width, capture.widthOrg   = 36
    capture.height, capture.heightOrg = 24
    capture.backImg = Gui.Testing.indexedImage(36, 24)
    let path = testPrepareSavedCapture(capture)
    defer discard catch File.delete(path)

    let other = Memory.new!{Capture}()
    defer Memory.delete(other)
    other.width, other.widthOrg   = 24
    other.height, other.heightOrg = 36
    other.backImg = Gui.Testing.indexedImage(24, 36)
    let otherPath = testPrepareSavedCapture(other)
    defer discard catch File.delete(otherPath)
    expect File.delete(path)
    expect File.duplicate(path, otherPath)

    capture.title   = "Kept"
    capture.changed = true
    expect capture.save()
    let loaded = expect Capture.load(path)
    defer Memory.delete(loaded)
    Swag.require(testSamePixels(ref loaded.backImg, ref capture.backImg))
}

// A reopened capture copies the stored background descriptor and pixels on its first save.
#test
{
    let capture = Memory.new!{Capture}()
    defer Memory.delete(capture)
    capture.width, capture.widthOrg   = 28
    capture.height, capture.heightOrg = 18
    capture.backImg = Gui.Testing.indexedImage(28, 18)
    let path = testPrepareSavedCapture(capture)
    defer discard catch File.delete(path)
    let first = testStoredChunkIds(path)

    let opened = expect Capture.load(path)
    defer Memory.delete(opened)
    opened.title   = "Opened"
    opened.changed = true
    expect opened.save()
    Swag.require(testSharedChunks(first, testStoredChunkIds(path)) == 2)
    let loaded = expect Capture.load(path)
    defer Memory.delete(loaded)
    Swag.require(testSamePixels(ref loaded.backImg, ref capture.backImg))
}

// Whether `path` opens as a capture.
func testOpensCapture(path: String)->bool
{
    var loaded:  maybe *Capture = null
    var outcome: Swag.Error
    catch { loaded = try Capture.load(path) } into outcome
    if loaded
    {
        Memory.delete(loaded)
    }

    return outcome.value() == null
}

// A capture file cut short fails to open, wherever the cut falls, instead of opening with a
// missing or wrong picture.
#test
{
    let capture = Memory.new!{Capture}()
    defer Memory.delete(capture)
    capture.width, capture.widthOrg   = 40
    capture.height, capture.heightOrg = 30
    capture.backImg = Gui.Testing.indexedImage(40, 30)
    let path = testPrepareSavedCapture(capture)
    defer discard catch File.delete(path)
    Swag.require(testOpensCapture(path))

    let bytes   = expect File.readAllBytes(path)
    let damaged = testTempCapturePath()
    defer discard catch File.delete(damaged)
    for cut in [0_u64, 16, bytes.count / 4, bytes.count / 2, bytes.count - 1]
    {
        discard expect File.writeAllBytes(damaged, Swag.makeSlice(bytes.buffer, cut))
        Swag.require(not testOpensCapture(damaged))
    }
}

// One byte changed inside the stored background makes the capture fail to open instead of
// showing a wrong picture.
#test
{
    let capture = Memory.new!{Capture}()
    defer Memory.delete(capture)
    capture.width, capture.widthOrg   = 40
    capture.height, capture.heightOrg = 30
    capture.backImg = Gui.Testing.indexedImage(40, 30)
    let path = testPrepareSavedCapture(capture)
    defer discard catch File.delete(path)

    // The background is the largest chunk of a capture without an original.
    var offset, size: u64
    var reader:       Scc.Reader
    expect reader.initialize(path)
    for chunk in reader.chunks() where chunk.storedSize > size
    {
        offset = chunk.offset
        size   = chunk.storedSize
    }

    reader.close()

    var bytes = expect File.readAllBytes(path)
    bytes[offset + size / 2] ^= 0x5A
    let damaged = testTempCapturePath()
    defer discard catch File.delete(damaged)
    discard expect File.writeAllBytes(damaged, bytes.toSlice())
    Swag.require(not testOpensCapture(damaged))
}

// Choosing a damaged capture in the recent strip says it could not be opened, and the editor
// keeps the capture it shows.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    testPrepareRecentLibrary(f.main)

    let capture = Memory.new!{Capture}()
    capture.width, capture.widthOrg   = 41
    capture.height, capture.heightOrg = 29
    capture.backImg                   = Gui.Testing.indexedImage(41, 29)
    capture.preview                   = Gui.Testing.indexedImage(32, 20)
    let path = testPrepareSavedCapture(capture)
    defer
    {
        discard catch File.delete(path)
        Memory.delete(capture)
    }

    let bytes = expect File.readAllBytes(path)
    discard expect File.writeAllBytes(path, Swag.makeSlice(bytes.buffer, bytes.count / 2))

    let recent = f.main.recentWnd
    recent.addRecent(path, capture.preview)
    f.gui.clickModalButtonWhenShown(Dialog.BtnOk)
    recent.recentView.requestSelect(0)
    recent.loadJob!.task.wait()
    f.gui.pump()

    Swag.require(f.gui.autoHandled)
    Swag.require(recent.recentView.selected == Swag.U64.Max)
    Swag.require(f.main.editWnd.getCapture() == f.capture)
}

// In the library, the chosen capture holds only its metadata and its preview. Unlinking its image
// changes the link in its file and keeps the picture.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    testRegisterIoActions(f.main)
    testPrepareRecentLibrary(f.main)
    let lib = f.setupLibraryWnd()

    let capture = Memory.new!{Capture}()
    defer Memory.delete(capture)
    capture.width, capture.widthOrg   = 40
    capture.height, capture.heightOrg = 30
    capture.backImg                   = Gui.Testing.indexedImage(40, 30)
    capture.preview                   = Gui.Testing.indexedImage(32, 24)
    capture.linkedImage               = Gui.Testing.tempFilePath("linked-", ".png")
    let path = testPrepareSavedCapture(capture)
    defer discard catch File.delete(path)

    let item = testAddLibraryItem(lib.view, path, 1, 1)
    Memory.delete(item.capture)
    item.capture       = expect Capture.load(path, preview: true)
    lib.view.focusItem = 0
    f.main.libraryMode = true

    f.gui.clickModalButtonWhenShown(Dialog.BtnYes)
    f.main.sendCommandEvent(ActionFile.UnlinkImage)
    f.gui.pump()
    Swag.require(g_CaptureSaves.flush().isEmpty())

    let saved = expect Capture.load(path)
    defer Memory.delete(saved)
    Swag.require(saved.linkedImage.isEmpty())
    Swag.require(testSamePixels(ref saved.backImg, ref capture.backImg))
}

// Updating the linked image of a capture chosen in the library writes the whole picture, read
// from its file, and the file keeps its picture.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    testRegisterIoActions(f.main)
    testPrepareRecentLibrary(f.main)
    let lib = f.setupLibraryWnd()

    let capture = Memory.new!{Capture}()
    defer Memory.delete(capture)
    capture.width, capture.widthOrg   = 40
    capture.height, capture.heightOrg = 30
    capture.backImg                   = Gui.Testing.indexedImage(40, 30)
    capture.preview                   = Gui.Testing.indexedImage(32, 24)
    capture.linkedImage               = Gui.Testing.tempFilePath("linked-", ".png")
    capture.linkedUpToDate            = false
    let path = testPrepareSavedCapture(capture)
    defer discard catch File.delete(path)
    defer discard catch File.delete(capture.linkedImage)

    let item = testAddLibraryItem(lib.view, path, 1, 1)
    Memory.delete(item.capture)
    item.capture       = expect Capture.load(path, preview: true)
    lib.view.focusItem = 0
    f.main.libraryMode = true

    let confirm = f.main.editorOptions.confirmLinkedOverwrite
    defer f.main.editorOptions.confirmLinkedOverwrite = confirm
    f.main.editorOptions.confirmLinkedOverwrite = false
    f.main.sendCommandEvent(ActionFile.UpdateLinkedImage)
    Swag.require(f.main.exportJob != null)
    f.main.exportJob.task.wait()
    f.gui.pump()
    f.waitImageWrite()
    Swag.require(f.main.exportJob == null)
    Swag.require(g_CaptureSaves.flush().isEmpty())

    let written = expect Image.load(capture.linkedImage)
    Swag.require(written.width == 40 and written.height == 30)
    let saved = expect Capture.load(path)
    defer Memory.delete(saved)
    Swag.require(saved.linkedUpToDate)
    Swag.require(testSamePixels(ref saved.backImg, ref capture.backImg))
}

// Saving a capture as a linked image from the library, while the editor holds the same capture,
// gives the editor's copy the link, and the editor's next save keeps it.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    testRegisterIoActions(f.main)
    testPrepareRecentLibrary(f.main)
    let lib = f.setupLibraryWnd()

    f.capture.width, f.capture.widthOrg   = 40
    f.capture.height, f.capture.heightOrg = 30
    f.capture.backImg = Gui.Testing.indexedImage(40, 30)
    let path = testPrepareSavedCapture(f.capture)
    defer discard catch File.delete(path)
    let linked = Gui.Testing.tempFilePath("linked-", ".png")
    defer discard catch File.delete(linked)

    let item = testAddLibraryItem(lib.view, path, 1, 1)
    Memory.delete(item.capture)
    item.capture       = expect Capture.load(path, preview: true)
    lib.view.focusItem = 0
    f.main.libraryMode = true

    f.main.doSaveAsImage(linked, linked: true)
    Swag.require(f.main.exportJob != null)
    f.main.exportJob.task.wait()
    f.gui.pump()
    f.waitImageWrite()
    Swag.require(File.exists(linked))
    Swag.require(f.capture.linkedImage == linked and f.capture.linkedUpToDate)

    f.capture.title   = "Edited"
    f.capture.changed = true
    expect f.capture.save()
    let saved = expect Capture.load(path)
    defer Memory.delete(saved)
    Swag.require(saved.linkedImage == linked)
}
