#global if #command == Swag.CompilerCommand.Test
#global private

using Gui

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
    host.fireTimer(workspace.retireTimer)
    Swag.require(workspace.retiring.isEmpty())
    Swag.require(document.isPendingDestroy and lens.isPendingDestroy)
    host.pump()
}
