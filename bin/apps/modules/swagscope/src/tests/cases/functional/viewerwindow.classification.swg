#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

func assertClassificationFolder(result: *const ViewerClassifiedFile, names: [..] const String)
{
    Swag.require(result.folderFiles.count == names.count)
    for name, index in names
    {
        Swag.require(result.folderFiles[index] == deref name)
    }
}

// Reusing the asynchronous classifier replaces its previous folder snapshot. It must never append
// a second scan when the reader selects another file from the same folder.
#test
{
    let tempDirectory = Env.getSpecialDirectory(.Temp)
    let folder        = Path.combine(tempDirectory, Format.toString("scope_classification_%", Guid64.random()))
    expect Directory.create(folder)
    defer discard catch Directory.delete(folder, recurse: true)

    var host: Testing.HeadlessHost
    host.setup(64, 64)

    var names: Array!{String}
    for name in ["file02.txt", "File2.txt", "file10.txt", "Été2.txt", "été10.txt"]
    {
        let fileName = Path.combine(folder, name)
        discard expect File.writeAllText(fileName, "a readable line\n")
        names.add(fileName)
    }

    expect Directory.create(Path.combine(folder, "File1.txt"))

    var index = createViewerPluginRegistry()
    var load: ViewerChoiceLoad

    load.start(ref index, names[0])
    load.task.wait()
    var first = load.finish()
    assertClassificationFolder(ref first, names.toSlice())

    load.start(ref index, names[2])
    load.task.wait()
    var second = load.finish()
    assertClassificationFolder(ref second, names.toSlice())

    load.start(ref index, names[1], includeNeighbors: false)
    load.task.wait()
    let thumbnail = load.finish()
    Swag.require(thumbnail.exists and not thumbnail.choices.isEmpty())
    Swag.require(thumbnail.folderFiles.isEmpty())
}

struct ClassificationRetirementGate
{
    entered:  Sync.Event
    release:  Sync.Event
    finished: u32
}

// Holds a statistics count behind `gate` until the test releases it.
func holdClassificationStatistics(gate: *ClassificationRetirementGate)->TextStatistics
{
    gate.entered.signal()
    gate.release.wait()
    Atomic.exchange(ref gate.finished, 1)
    return {}
}

// A readable text document can still own native statistics work. Classification may finish
// before that work retires, so the window keeps its old presentation until retirement completes.
#test
{
    // The held statistics task needs a native worker; JIT execution runs it inline and blocks at the gate.
    if Swag.jit()
    {
        return
    }

    let folder = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("scope_retirement_%", Guid64.random()))
    expect Directory.create(folder)
    defer discard catch Directory.delete(folder, recurse: true)
    let first = Path.combine(folder, "first.txt")
    let next  = Path.combine(folder, "next.txt")
    discard expect File.writeAllText(first, "The first document.\n")
    discard expect File.writeAllText(next, "The next document.\n")

    // The gate outlives the GUI owner, including cleanup after an assertion failure.
    var gate: ClassificationRetirementGate
    gate.entered.init(manual: true)
    gate.release.init(manual: true)
    var host: Testing.HeadlessHost
    host.setup(960, 680)
    with let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    {
        .resize(960, 680)
        .openFile(first, remember: false)
    }

    completeQueuedViewerFile(ref host, window)
    Swag.require(window.choices[window.activeChoiceIndex].key == PlainText.ViewerKey)
    let previousView = unwrap window.currentView
    let previous     = assume cast(*PlainText.Panel, previousView)
    Swag.require(not previous.isStreaming())

    // Replace completed statistics with a count whose lifetime is controlled by this test. Like
    // every viewer task, it tells its view when it ends.
    completeTextStatistics(ref host, previous)
    let held = ref gate
    previous.statisticsTask.submit(func|held|()->TextStatistics => holdClassificationStatistics(held), previous.taskNotifier(ref previous.statisticsTask))
    defer gate.release.signal()
    gate.entered.wait()
    Swag.require(previous.statisticsTask.isPending())

    window.openFile(next, remember: false)
    Swag.require(window.startupTimer != null)
    host.fireTimer(window.startupTimer)
    Swag.require(window.choiceLoad.started)
    window.choiceLoad.task.wait()
    Swag.require(window.choiceLoad.isDone())

    // Delivering the end of the classification must return while the statistics count remains
    // behind the gate. It is the production retirement path, not the test helper, that asks the
    // count to stop.
    host.pump()
    Swag.require(previous.statisticsTask.isCancelled())
    Swag.require(previous.statisticsTask.isPending())
    Swag.require(window.currentView == previousView and window.currentFile == first)
    Swag.require(window.pendingFile == next and window.choiceLoad.isDone())

    // Nothing asks again before the count ends: the window keeps the old document, without
    // consuming or publishing the completed classification result.
    Swag.require(window.awaitingRetirement and window.startupTimer == null)
    host.pump()
    Swag.require(Atomic.get(ref gate.finished) == 0)
    Swag.require(window.currentView == previousView and window.pendingFile == next)
    Swag.require(window.choiceLoad.started and window.choiceLoad.isDone())

    gate.release.signal()
    completeViewerWindowClassification(ref host, window)
    Swag.require(Atomic.get(ref gate.finished) == 1)
    Swag.require(window.pendingFile.isEmpty() and not window.choiceLoad.started)
    Swag.require(window.currentFile == next and window.currentView != previousView)
}
