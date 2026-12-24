#global private

using Core, Gui

// Looks at the closed documents again until each one has ended its background work. It does not
// pump, so the caller can still read a document that waits to be destroyed.
func completeRetirement(host: *Testing.HeadlessHost, workspace: *ViewerWorkspace)
{
    let deadline = Time.monotonicMilliseconds() + 5_000
    while not workspace.retiring.isEmpty() and Time.monotonicMilliseconds() < deadline
    {
        host.fireTimer(workspace.retireTimer)
        Threading.Thread.sleep(1_ms)
    }

    Swag.require(workspace.retiring.isEmpty())
}

// A closed tab still needs its lens while the viewer finishes retiring.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()

    workspace.openDocument(scopeTestFixturePath("txt/comprehensive.txt"))
    openViews(ref host, workspace)
    workspace.openDocument(scopeTestFixturePath("cpp/sample.cpp"), newTab: true)
    openViews(ref host, workspace)
    let document = workspace.activeDocument()
    let lens     = document.lens
    lens.open()

    let session = ref document.instances[document.activeChoiceIndex]
    let retire  = session.retire
    session.retire = func()->bool => false
    let closed = document.runCommand(TabCommands.Close)
    Swag.require(closed and workspace.activeDocument() != document)
    Swag.require(workspace.isRetiring(document) and not document.pendingEmpty.isEmpty())
    Swag.require(not lens.isPendingDestroy, "The lens must outlive the asynchronous viewer retirement")

    host.pump()
    session.retire = retire
    completeRetirement(ref host, workspace)
    Swag.require(document.isPendingDestroy and lens.isPendingDestroy)
    host.pump()
}

// The retired document can still own an offline path probe when the workspace shows the home.
#test
{
    if Swag.jit()
    {
        return
    }

    var entered, gate: Sync.Event
    entered.init(manual: true)
    gate.init(manual: true)
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    defer gate.signal()

    workspace.openDocument(scopeTestFixturePath("txt/comprehensive.txt"))
    openViews(ref host, workspace)
    workspace.openDocument(scopeTestFixturePath("cpp/sample.cpp"), newTab: true)
    openViews(ref host, workspace)
    workspace.closeScene(0)
    let document = workspace.activeDocument()
    Swag.require(document != workspace.primary)
    let home = document.home
    completeHomeFolders(ref host, home)
    if not home.folders.executor.isStarted()
    {
        home.folders.executor.start()
    }

    let blockProbe = func|running = ref entered, release = ref gate|()
    {
        running.signal()
        release.wait()
    }

    home.folders.submit(blockProbe, executor: ref home.folders.executor)
    entered.wait()
    Swag.require(document.runCommand(TabCommands.Close))
    Swag.require(workspace.activeDocument() == workspace.primary and workspace.primary.home.isVisible())
    host.fireTimer(workspace.retireTimer)
    Swag.require(workspace.isRetiring(document) and not document.isPendingDestroy)

    gate.signal()
    home.folders.task.wait()
    completeRetirement(ref host, workspace)
}
