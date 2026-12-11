#global if #command == Swag.CompilerCommand.Test
#global if #os == Swag.TargetOs.Linux
#global private

using Core, Gui

// A metadata query can still succeed while the current user cannot open the content.
#[Swag.TestTag("integration.filesystem")]
#test
{
    if Linux.geteuid() == 0
    {
        return
    }

    let fileName = Testing.tempFilePath("scope-watch-access-", ".txt")
    let hidden   = Testing.tempFilePath("scope-watch-hidden-", ".txt")
    writeReloadFile(fileName, "A line in the original document.\n")
    defer discard catch File.delete(fileName)
    defer discard catch File.delete(hidden)

    var host: Testing.HeadlessHost
    host.setup(960, 680)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openFile(fileName, remember: false)
    completeQueuedViewerFile(ref host, window)
    let original = unwrap window.currentView

    Swag.require(Linux.chmod(fileName.storage(), 0) == 0)
    Swag.require(ViewerFileWatch.observe(fileName).availability == .Present)
    pollFileWatch(ref host, window)
    Swag.require(window.fileWatch.availability == .Present and window.pendingFile.isEmpty())
    for 8 where window.fileWatch.availability == .Present
    {
        pollFileWatch(ref host, window)
    }

    Swag.require(window.fileWatch.availability == .Unavailable)
    Swag.require(window.currentView == original and window.pendingFile.isEmpty())

    expect File.move(hidden, fileName)
    for 8 where window.fileWatch.availability == .Unavailable
    {
        pollFileWatch(ref host, window)
    }

    Swag.require(window.fileWatch.availability == .Missing)
    Swag.require(window.currentView == original and window.pendingFile.isEmpty())

    expect File.move(fileName, hidden)
    for 8 where window.fileWatch.availability == .Missing
    {
        pollFileWatch(ref host, window)
    }

    Swag.require(window.fileWatch.availability == .Unavailable)
    Swag.require(window.currentView == original and window.pendingFile.isEmpty())

    Swag.require(Linux.chmod(fileName.storage(), 0x180) == 0)     // Owner read and write.
    for 8 where window.pendingFile.isEmpty()
    {
        pollFileWatch(ref host, window)
    }

    Swag.require(not window.pendingFile.isEmpty())
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.fileWatch.availability == .Present)
    Swag.require(window.instances[window.activeChoiceIndex].view != original)
}
