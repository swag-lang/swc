#global private

using Swag, Core, Gui, File

struct ScenarioFixture
{
    gui:        Gui.Testing.HeadlessHost
    late main:  *MainWnd
    rootFolder: String
}

impl ScenarioFixture
{
    mtd setup()
    {
        testUseScratchLibrary()
        .gui.setup(1024, 640)
        .gui.bindApplication(ref g_App)
        registerAppStrings(ref g_App.resources)
        registerAppStrings(ref .gui.app.resources)

        .rootFolder = Gui.Testing.tempFilePath("capture-scenario-", "")
        expect Directory.create(.rootFolder)
        expect g_Library.setFolder(.rootFolder)

        .main = MainWnd.create(ref .gui.surfaceWnd)
        .main.setPosition({0, 0, 1024, 640})
        .main.applyLayout()

        // Production registers the history observer from the initial-load timer. Run that
        // boundary synchronously so every scenario starts after the application is ready.
        .main.recentWnd.loadRecent()
    }

    mtd shutdown()
    {
        .main.libWnd.requestClose()
        Swag.drop(ref g_Library, 1)
        Swag.init(ref g_Library, 1)
        .gui.shutdown()
        discard catch Directory.delete(.rootFolder, recurse: true)
        g_Main = null
    }

    mtd settleLibrary()
    {
        if .main.libWnd.view.thread.isValid()
        {
            .main.libWnd.view.thread.wait()
        }

        .gui.pump()
        .main.applyLayout()
        var rendered = .gui.renderSettled(.main)
        Swag.require(rendered.isValid())
    }

    mtd toggleLibrary()
    {
        discard Gui.Testing.actionExecute!{ActionGlobal}(.main, ActionGlobal.ShowLibrary)
        .gui.pump()
        if .main.libraryMode
        {
            .settleLibrary()
        }
    }

    mtd finishRecentSelection()
    {
        if .main.recentWnd.loadJob
        {
            .main.recentWnd.loadJob.task.wait()
        }

        .gui.pump()
    }
}

func scenarioNewCapture(main: *MainWnd, application: string)->String
{
    main.newCapture(Gui.Testing.indexedImage(96, 64), sourceKind: .Screen)
    with let capture = unwrap main.editWnd.getCapture()
    {
        .sourceApplication = application
        .sourceExecutable  = "scenario.exe"
        .sourceWindowTitle = "Scenario window"
        .changed = true
        .computePreview()
    }

    main.saveCapture(capture)
    return capture.file
}

// An edit waits for the automatic save. A capture taken before it runs must not lose the edit.
#test
{
    var f: ScenarioFixture
    f.setup()
    defer f.shutdown()

    let path = scenarioNewCapture(f.main, "Edited before the next one")
    defer scenarioDeleteCaptureFiles(path)
    let edited = unwrap f.main.editWnd.getCapture()
    discard testAddShape(edited, 8, 10, 30, 20)
    edited.hasChanged()
    Swag.require(edited.changed)

    f.main.newCapture(Gui.Testing.indexedImage(80, 60), sourceKind: .Screen)
    let next = String.from(f.main.editWnd.getCapture()!.file)
    defer scenarioDeleteCaptureFiles(next)
    Swag.require(g_CaptureSaves.flush().isEmpty())

    let saved = expect Capture.load(path)
    defer Memory.delete(saved)
    Swag.require(saved.forms.count == 1)
}

// A capture enters the library without holding the window while its picture is compressed: a
// worker writes the file. What acts on the file meanwhile waits for it.
#test
{
    var f: ScenarioFixture
    f.setup()
    defer f.shutdown()

    f.main.newCapture(Gui.Testing.indexedImage(96, 64), sourceKind: .Screen)
    let first = String.from(f.main.editWnd.getCapture()!.file)
    defer scenarioDeleteCaptureFiles(first)
    Swag.require(g_CaptureSaves.writing(first))
    Swag.require(not f.main.editWnd.getCapture()!.changed)
    Swag.require(f.main.recentWnd.recentView.items.count == 1 and f.main.recentWnd.timer != null)

    // The page of the library lists it at once.
    f.toggleLibrary()
    Swag.require(not g_CaptureSaves.writing(first) and File.exists(first))
    Swag.require(f.main.libWnd.view.allItems.count == 1)
    f.toggleLibrary()

    // So does a deletion from the recent strip find it.
    f.main.newCapture(Gui.Testing.indexedImage(80, 60), sourceKind: .Screen)
    let second = String.from(f.main.editWnd.getCapture()!.file)
    defer scenarioDeleteCaptureFiles(second)
    Swag.require(g_CaptureSaves.writing(second))
    f.main.recentWnd.removeRecent()
    Swag.require(not File.exists(second) and g_Library.files.count == 1)
    Swag.require(f.main.recentWnd.recentView.items.count == 1)

    // The strip collects the save by itself.
    f.main.newCapture(Gui.Testing.indexedImage(70, 50), sourceKind: .Screen)
    let third = String.from(f.main.editWnd.getCapture()!.file)
    defer scenarioDeleteCaptureFiles(third)
    g_CaptureSaves.pending!.task.wait()
    f.gui.fireTimer(f.main.recentWnd.timer)
    Swag.require(g_CaptureSaves.pending == null and g_Library.files.count == 2)
}

func scenarioDeleteCaptureFiles(path: String)
{
    discard catch File.delete(path)
    discard catch File.delete(Path.combine(Library.getTrashFolder(), Path.fileName(path)))
}

// Pressing Enter on the default No in Delete confirmation leaves keyboard focus in the library.
#test
{
    var f: ScenarioFixture
    f.setup()
    defer f.shutdown()

    let path = scenarioNewCapture(f.main, "Scenario Delete Cancel")
    defer scenarioDeleteCaptureFiles(path)
    f.toggleLibrary()
    f.main.libWnd.view.focusItem = 0
    f.main.libWnd.view.selModel.select(0)
    f.main.libWnd.view.setFocus()
    Swag.require(f.main.libWnd.view.hasFocus())

    var answered = false
    f.gui.app.sigFrame += func|host = ref f.gui, answered = ref answered|(_)
    {
        if deref answered
        {
            return
        }

        deref answered = true
        host.keyPress(.Return)
    }

    f.gui.keyPress(.Delete)
    f.gui.pump()
    Swag.require(answered and f.main.libraryMode)
    Swag.require(f.main.libWnd.view.hasFocus())
    Swag.require(File.exists(path) and g_Library.files.count == 1)
}

// A captured image crosses the complete editor/history/library boundary. Loading and painting
// the populated library is essential: automatic filters are refreshed from the loaded capture
// during paint, which a component-only library fixture never exercises.
#test
{
    var f: ScenarioFixture
    f.setup()
    defer f.shutdown()

    let path = scenarioNewCapture(f.main, "Scenario Editor")
    defer scenarioDeleteCaptureFiles(path)

    Swag.require(File.exists(path))
    Swag.require(f.main.editWnd.getCapture()!.file == path)
    Swag.require(f.main.recentWnd.recentView.items.count == 1)
    Swag.require(g_Library.files.count == 1)

    f.toggleLibrary()

    Swag.require(f.main.libraryMode)
    Swag.require(f.main.libWnd.view.allItems.count == 1)
    Swag.require(f.main.libWnd.view.items.count == 1)
    Swag.require(f.main.libWnd.view.items[0].loaded)
    Swag.require(f.main.libWnd.sidebarApplications.count == 1)
    Swag.require(f.main.libWnd.sidebarApplications[0].name == "Scenario Editor")

    f.toggleLibrary()

    Swag.require(not f.main.libraryMode)
    Swag.require(f.main.editWnd.getCapture()!.file == path)
}

// Repeated page switches and inline edits keep one library index and retire each text editor.
#test
{
    func countWindows(wnd: *Wnd)->u64
    {
        var count = 1_u64
        for child in wnd.children
        {
            count += countWindows(child)
        }

        return count
    }

    var f: ScenarioFixture
    f.setup()
    defer f.shutdown()
    let path = scenarioNewCapture(f.main, "Repeated editing")
    defer scenarioDeleteCaptureFiles(path)
    let capture = unwrap f.main.editWnd.getCapture()
    let text    = testAddText(capture, 8, 8, 80, 40)
    text.text     = "Before"
    text.fontSize = 14
    capture.selection.add(0)
    capture.selectionHasChanged()
    f.toggleLibrary()
    f.toggleLibrary()
    f.gui.finishAnimations()
    f.gui.pump()

    let baseline  = countWindows(f.main)
    let observers = g_Library.onDeleteFile.count()
    let item      = f.main.libWnd.view.items[0]
    let view      = f.main.editWnd.editView
    for i in 20_u32
    {
        view.beginTextEdit(text)
        view.textLines[0].setText(i % 2 == 0 ? "After" : "Before")

        // Hiding the editor commits its focused field, just as switching pages by hand does.
        f.toggleLibrary()
        Swag.require(not view.isEditingText())
        Swag.require(f.main.libWnd.view.items.count == 1)
        Swag.require(f.main.libWnd.view.items[0] == item)
        f.toggleLibrary()
        f.gui.finishAnimations()
        f.gui.pump()
        Swag.require(countWindows(f.main) == baseline)
        Swag.require(g_Library.onDeleteFile.count() == observers)
        Swag.require(f.gui.app.animator.activeCount() == 0)
        Swag.require(capture.undoMgr.count() == i + 1)
    }
}

// Editing a capture schedules the real history timer, which saves it. Opening the same item
// from the populated library must load that persisted document back into the editor.
#test
{
    var f: ScenarioFixture
    f.setup()
    defer f.shutdown()

    let path = scenarioNewCapture(f.main, "Scenario Save")
    defer scenarioDeleteCaptureFiles(path)

    let capture = unwrap f.main.editWnd.getCapture()
    capture.title = "Persisted scenario"
    discard testAddShape(capture, 8, 10, 30, 20)
    capture.changed = true
    f.main.captureHasChanged()
    Swag.require(f.main.recentWnd.timer != null)
    f.gui.fireTimer(f.main.recentWnd.timer)

    // The timer schedules the save on a job worker; wait for the atomic replace
    // before reading the file back.
    let failedSave = g_CaptureSaves.flush()
    Swag.require(failedSave.isEmpty())

    let saved = expect Capture.load(path)
    Swag.require(saved.title == "Persisted scenario")
    Swag.require(saved.forms.count == 1)
    Memory.delete(saved)

    f.toggleLibrary()
    let item = f.main.libWnd.view.items[0]
    f.main.libWnd.view.openItem(item)
    f.finishRecentSelection()

    Swag.require(not f.main.libraryMode)
    Swag.require(f.main.editWnd.getCapture()!.file == path)
    Swag.require(f.main.editWnd.getCapture()!.title == "Persisted scenario")
    Swag.require(f.main.editWnd.getCapture()!.forms.count == 1)
}

// The history popup deletes through every production observer after the library has been
// populated. The source file moves to the recycle bin and both views lose their owned item.
#test
{
    var f: ScenarioFixture
    f.setup()
    defer f.shutdown()

    let path = scenarioNewCapture(f.main, "Scenario Delete")
    defer scenarioDeleteCaptureFiles(path)
    let trashPath = Path.combine(Library.getTrashFolder(), Path.fileName(path))

    f.toggleLibrary()
    f.toggleLibrary()
    Swag.require(f.main.recentWnd.recentView.selected == 0)

    f.gui.clickModalButtonWhenShown(Dialog.BtnYes)
    let actionExecuted = Gui.Testing.actionExecute!{ActionFile}(f.main, ActionFile.DeleteCapture)
    Swag.require(actionExecuted)
    f.gui.pump()

    Swag.require(f.gui.autoHandled)
    Swag.require(not File.exists(path))
    Swag.require(File.exists(trashPath))
    Swag.require(g_Library.files.count == 0)
    Swag.require(f.main.recentWnd.recentView.items.count == 0)
    Swag.require(f.main.libWnd.view.items.count == 0)
}

// A library deletion remains recoverable through the recycle-bin page. Restoring it repopulates
// the root library, and opening the restored capture returns to the editor.
#test
{
    var f: ScenarioFixture
    f.setup()
    defer f.shutdown()

    let path = scenarioNewCapture(f.main, "Scenario Restore")
    defer scenarioDeleteCaptureFiles(path)
    let trashPath = Path.combine(Library.getTrashFolder(), Path.fileName(path))

    f.toggleLibrary()
    f.main.libWnd.view.focusItem = 0
    f.main.libWnd.view.selModel.select(0)
    f.gui.clickModalButtonWhenShown(Dialog.BtnYes)
    var actionExecuted = Gui.Testing.actionExecute!{ActionFile}(f.main, ActionFile.DeleteCapture)
    Swag.require(actionExecuted)
    f.gui.pump()

    Swag.require(not File.exists(path))
    Swag.require(File.exists(trashPath))

    f.main.libWnd.setTrashMode(true)
    f.settleLibrary()
    Swag.require(f.main.libWnd.view.items.count == 1)
    f.main.libWnd.view.focusItem = 0
    f.main.libWnd.view.selModel.select(0)
    actionExecuted = Gui.Testing.actionExecute!{ActionLibTrash}(f.main.libWnd, ActionLibTrash.Restore)
    Swag.require(actionExecuted)

    Swag.require(File.exists(path))
    Swag.require(not File.exists(trashPath))
    Swag.require(g_Library.files.count == 1)

    f.main.libWnd.setTrashMode(false)
    f.settleLibrary()
    Swag.require(f.main.libWnd.view.items.count == 1)
    f.main.libWnd.view.openItem(f.main.libWnd.view.items[0])
    f.finishRecentSelection()

    Swag.require(not f.main.libraryMode)
    Swag.require(f.main.editWnd.getCapture()!.file == path)
}

// Opening another library capture keeps the library visible until its document is ready.
#test
{
    var f: ScenarioFixture
    f.setup()
    defer f.shutdown()

    let firstPath = scenarioNewCapture(f.main, "Scenario First")
    defer scenarioDeleteCaptureFiles(firstPath)
    let secondPath = scenarioNewCapture(f.main, "Scenario Second")
    defer scenarioDeleteCaptureFiles(secondPath)

    f.toggleLibrary()
    var firstItem: maybe *LibraryItem
    for item in f.main.libWnd.view.items where item.fi.fullName == firstPath
    {
        firstItem = item
    }

    Swag.require(firstItem != null)
    f.main.libWnd.view.openItem(firstItem)
    Swag.require(f.main.libraryMode)
    Swag.require(f.main.libWnd.view.imgSpin.isLocallyVisible())
    Swag.require(f.main.editWnd.getCapture()!.file == secondPath)

    f.finishRecentSelection()
    Swag.require(not f.main.libraryMode)
    Swag.require(not f.main.libWnd.view.imgSpin.isLocallyVisible())
    Swag.require(f.main.editWnd.getCapture()!.file == firstPath)
}

// Removing the last item in history selects its surviving neighbour. This protects the editor,
// recent selection and deleted file from becoming three different notions of the current item.
#test
{
    var f: ScenarioFixture
    f.setup()
    defer f.shutdown()

    let firstPath = scenarioNewCapture(f.main, "Scenario First")
    defer scenarioDeleteCaptureFiles(firstPath)
    let secondPath = scenarioNewCapture(f.main, "Scenario Second")
    defer scenarioDeleteCaptureFiles(secondPath)

    f.toggleLibrary()
    f.toggleLibrary()
    Swag.require(f.main.recentWnd.recentView.items.count == 2)
    f.main.recentWnd.recentView.requestSelect(1)
    f.finishRecentSelection()
    Swag.require(f.main.editWnd.getCapture()!.file == firstPath)

    f.gui.clickModalButtonWhenShown(Dialog.BtnYes)
    let actionExecuted = Gui.Testing.actionExecute!{ActionFile}(f.main, ActionFile.DeleteCapture)
    Swag.require(actionExecuted)
    f.finishRecentSelection()

    Swag.require(f.main.recentWnd.recentView.items.count == 1)
    Swag.require(f.main.recentWnd.recentView.selected == 0)
    Swag.require(f.main.editWnd.getCapture()!.file == secondPath)
    Swag.require(not File.exists(firstPath))
    Swag.require(File.exists(secondPath))
}
