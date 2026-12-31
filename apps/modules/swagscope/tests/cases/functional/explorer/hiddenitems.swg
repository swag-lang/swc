#global #[Swag.StrictSafety]
#global private

using Core, Gui

// Hidden items stay out of the rows and of their count until they are asked for, in every mode.
#test
{
    let root = searchFixture()
    defer discard catch Directory.delete(root, recurse: true)
    var host: Testing.HeadlessHost
    let window   = openSearchFolder(ref host, root)
    let explorer = unwrap window.explorer
    defer host.shutdown()
    for mode in [ExplorerMode.Names, .Details, .Small, .Medium, .Large]
    {
        explorer.setMode(mode)
        Swag.require(explorer.entries.count == 7 and explorer.shown.count == 5)
        window.sendCommandEvent(ViewerCommands.HiddenItems)
        Swag.require(explorer.shown.count == 7)
        window.sendCommandEvent(ViewerCommands.HiddenItems)
    }

    // A filter counts against the rows the folder offers.
    explorer.filter.setText("alpha")
    Swag.require(Utf8.startsWith(explorer.footLabel.text(), Format.toString(appStrings().explore_OfItems, 2, 5)))

    // A search asks its question again: the hidden folder is entered and its place no longer skipped.
    explorer.setSearchBelow(true)
    completeSearch(ref host, explorer)
    Swag.require(explorer.shown.count == 5 and explorer.search.skipped.count == 1)
    window.sendCommandEvent(ViewerCommands.HiddenItems)
    completeSearch(ref host, explorer)
    Swag.require(explorer.shown.count == 7 and explorer.search.skipped.isEmpty())
}

// The choice is kept with the window, and a folder that only holds hidden items says so.
#test
{
    let root = searchFixture()
    defer discard catch Directory.delete(root, recurse: true)
    let only = Path.combine(root, "only")
    expect Directory.create(only)
    discard expect File.writeAllText(Path.combine(only, ".profile"), "hidden")
    var host: Testing.HeadlessHost
    let window   = openSearchFolder(ref host, only)
    let explorer = unwrap window.explorer
    defer host.shutdown()
    Swag.require(explorer.shown.isEmpty() and explorer.emptyListingMessage() == appStrings().explore_OnlyHidden)
    Swag.require(not explorer.emptyClear.isLocallyVisible())

    Swag.require(explorer.emptyReveal.isLocallyVisible())
    host.click(explorer.emptyReveal.surfaceRect().center())
    Swag.require(explorer.shown.count == 1 and not explorer.emptyReveal.isLocallyVisible())
    let saved = saveViewerState(window)
    window.applyHiddenItems(false)
    loadViewerState(window, saved.toSlice())
    Swag.require(window.showHiddenItems)
}

// The hidden members of an archive follow the same choice.
#test
{
    let root = searchFixture()
    defer discard catch Directory.delete(root, recurse: true)
    let archive = Path.combine(root, "bundle.zip")
    var members: [2] ZipFixtureEntry
    for name, index in ["visible.txt", ".hidden.txt"]
    {
        members[index].name = name
        members[index].plain.add("Text")
        members[index].packed = members[index].plain
    }

    expect File.writeAllBytes(archive, buildZipEntries(members).toSlice())
    var host: Testing.HeadlessHost
    let window   = openSearchFolder(ref host, archive)
    let explorer = unwrap window.explorer
    defer host.shutdown()
    Swag.require(explorer.listing.isArchive and explorer.shown.count == 1)
    window.applyHiddenItems(true)
    Swag.require(explorer.shown.count == 2)
}

// An empty filter result offers to look below the folder and to lift the filter. Where nothing can
// be walked, or once the search has been below, only the second remains.
#test
{
    let root = searchFixture()
    defer discard catch Directory.delete(root, recurse: true)
    var host: Testing.HeadlessHost
    let window   = openSearchFolder(ref host, root)
    let explorer = unwrap window.explorer
    defer host.shutdown()
    for mode in [ExplorerMode.Details, .Medium]
    {
        explorer.setMode(mode)
        explorer.filter.setText("zebra")
        Swag.require(explorer.shown.isEmpty())
        Swag.require(explorer.emptyBelow.isLocallyVisible() and explorer.emptyClear.isLocallyVisible())
        window.sendCommandEvent(ViewerCommands.SearchBelow)
        completeSearch(ref host, explorer)
        Swag.require(explorer.shown.count == 1 and not explorer.emptyClear.isLocallyVisible())

        explorer.setSearchBelow(true, "nowhere")
        completeSearch(ref host, explorer)
        Swag.require(explorer.emptyListingMessage() == appStrings().explore_NoMatchesBelow)
        Swag.require(not explorer.emptyBelow.isLocallyVisible() and explorer.emptyClear.isLocallyVisible())

        explorer.setKindFilter(.Images)
        window.sendCommandEvent(ViewerCommands.ClearFilter)
        Swag.require(explorer.shown.count == 5 and
                     not explorer.hasKindFilter() and
                     explorer.filter.text().count == 0)
        Swag.require(not explorer.emptyBelow.isLocallyVisible() and not explorer.emptyClear.isLocallyVisible())
    }
}
