#global private

using Core, Gui

// Idle preparation follows the same sequence as the controls. A different revision is a miss.
#test
{
    let folder = fileStepTestFolder()
    defer discard catch Directory.delete(folder, recurse: true)
    let first  = fileStepFixture(folder, "1.jpg", "jpg/icc-profile.jpg")
    let next   = fileStepFixture(folder, "2.png", "png/sample.png")
    let last   = fileStepText(folder, "3.txt", "end")
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, first, false)
    defer host.shutdown()

    let slot = ref window.nextPicture
    Swag.require(slot.armedAt != 0)
    window.prepareNextPicture(slot.armedAt + 5_000)
    Swag.require(not slot.started)
    window.prepareNextPicture(slot.armedAt + 250_000)
    Swag.require(slot.started and slot.path == next)
    slot.task.wait()
    Swag.require(slot.content.image.isValid())
    var content: Viewers.Picture.ViewerContent
    Swag.require(not slot.take(next, expect File.version(first), ref content))
    Swag.require(not slot.started and not slot.content.image.isValid())

    slot.start(first)
    slot.task.wait()
    Swag.require(slot.take(first, expect File.version(first), ref content))
    Swag.require(content.image.isValid() and not slot.content.image.isValid())
    Swag.require(not slot.take(first, expect File.version(first), ref content))

    slot.start(next)
    slot.task.wait()
    host.click(window.readingLine.fileSteps.next.surfaceRect().center())
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.currentFile == next and window.currentView is Viewers.Picture.Panel)
    window.prepareNextPicture(slot.armedAt + 250_000)
    Swag.require(not slot.started)
    slot.start(last)
    Swag.require(not slot.started)
}

// A speculative failure neither publishes a failure page nor blocks the next real load.
#test
{
    let folder = fileStepTestFolder()
    defer discard catch Directory.delete(folder, recurse: true)
    let broken = fileStepText(folder, "broken.jpg", "truncated")
    var slot: NextPicture
    slot.start(broken)
    slot.task.wait()
    var content: Viewers.Picture.ViewerContent
    Swag.require(not slot.take(broken, expect File.version(broken), ref content))
    slot.start(broken)
    slot.discardPicture()
    Swag.require(not slot.take(broken, expect File.version(broken), ref content))
}

// A valid prefix cannot opt an oversized file into speculative work. The original revision
// also stops being usable after an edit at the same path.
#test
{
    let folder = fileStepTestFolder()
    defer discard catch Directory.delete(folder, recurse: true)
    let path = fileStepFixture(folder, "photo.jpg", "jpg/icc-profile.jpg")
    var slot: NextPicture
    slot.start(path)
    slot.task.wait()
    Swag.require(slot.content.image.isValid())
    scope
    {
        var file = expect File.open(path, .Open, .Write, .Zero)
        expect file.resize(4 * 1024 * 1024_u64 + 1)
    }

    var content: Viewers.Picture.ViewerContent
    Swag.require(not slot.take(path, expect File.version(path), ref content))
    slot.start(path)
    slot.task.wait()
    Swag.require(not slot.content.image.isValid())
    slot.start("//server/share/photo.jpg")
    Swag.require(not slot.started)
}

// A rename of the selected item follows its new sort position without changing folders.
#test
{
    let folder = fileStepTestFolder()
    defer discard catch Directory.delete(folder, recurse: true)
    let first = fileStepText(folder, "a.txt", "first")
    discard fileStepText(folder, "b.txt", "other")
    let renamed = Path.combine(folder, "z.txt")
    var host: Testing.HeadlessHost
    let window = openSearchFolder(ref host, folder)
    defer host.shutdown()
    let explorer = unwrap window.explorer
    explorer.setMode(.Details)
    explorer.selected = 0
    expect File.move(renamed, first)
    Threading.waitUntil("the renamed file to appear", func|ref host, explorer|()->bool
    {
        host.tickTimer(explorer.watchTimer)
        completeExplorer(ref host, explorer)
        return explorer.entries.count == 2 and explorer.entries[1].name == "z.txt"
    })
    Swag.require(explorer.selected == 1 and explorer.toast!.isLocallyVisible())
    Swag.require(explorer.toast!.detail == "a.txt")
}

// A failed listing can be retried in place. The command keeps the reader in their folder.
#test
{
    let folder = fileStepTestFolder()
    defer discard catch Directory.delete(folder, recurse: true)
    var host: Testing.HeadlessHost
    let window = openSearchFolder(ref host, folder)
    defer host.shutdown()
    let explorer = unwrap window.explorer
    Swag.require(explorer.emptyListingMessage() == appStrings().explore_Empty)
    explorer.showListingFailure("Read failed")
    let failure = explorer.failure
    Swag.require(failure.actions.isLocallyVisible() and failure.actions.children.count == 1)
    host.finishAnimations()
    host.click(failure.actions.children[0].surfaceRect().center())
    completeExplorer(ref host, explorer)
    Swag.require(not failure.isLocallyVisible() and explorer.listing.path == folder)
}
