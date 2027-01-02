#global private

using Core, Gui, Viewers

func openPooledMember(host: *Testing.HeadlessHost, explorer: *Explorer, name: string)
{
    for ref entry, index in explorer.entries where entry.name == name
    {
        openArchiveMember(host, explorer, index)
        return
    }

    Swag.require(false, name)
}

// Back keeps a child archive available to Forward. A new history branch releases the old child's slot.
#test
{
    var inner: [1] ZipFixtureEntry
    inner[0].name = "readme.txt"
    inner[0].plain.add("Nested report.\n")
    inner[0].packed = inner[0].plain
    let child = buildZipEntries(inner[0 until inner.count])

    var outer: [3] ZipFixtureEntry
    outer[0]      = {name: "first.zip", plain: child, packed: child}
    outer[1]      = {name: "second.zip", plain: child, packed: child}
    outer[2].name = "docs/readme.txt"
    outer[2].plain.add("Outer report.\n")
    outer[2].packed = outer[2].plain
    let root = Testing.tempFilePath("scope-pooled-archive-", ".zip")
    discard expect File.writeAllBytes(root, buildZipEntries(outer[0 until outer.count]).toSlice())
    defer discard catch File.delete(root)

    var host: Testing.HeadlessHost
    host.setup(900, 600)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let pool   = ref window.archivePreviews
    let bytes  = expect Archive.Zip.load(root)
    let report = unwrap bytes.tryFindEntry("docs/readme.txt")
    for _ in Archive.PreviewPool.FileLimit - 1
    {
        let target = Testing.tempFilePath("scope-pooled-member-", ".txt")
        discard expect Archive.Zip.extractEntry(root, report, target, pool: pool)
    }

    window.openExplorer(root)
    let explorer = unwrap window.explorer
    explorer.setMode(.Details)
    completeExplorer(ref host, explorer)
    openPooledMember(ref host, explorer, "first.zip")
    completeQueuedViewerFile(ref host, window)
    completeExplorer(ref host, explorer)
    let first = String.from(explorer.listing.path)
    Swag.require(first != root and File.exists(first))

    explorer.goBack()
    completeExplorer(ref host, explorer)
    openPooledMember(ref host, explorer, "second.zip")
    Swag.require(window.pendingFile.isEmpty() and File.exists(first))
    Swag.require(explorer.status.text() == Archive.texts().ui_PreviewSharedStorage)

    explorer.goForward()
    completeExplorer(ref host, explorer)
    Swag.require(explorer.listing.path == first)
    explorer.goBack()
    completeExplorer(ref host, explorer)
    explorer.navigate(root, "docs/")
    completeExplorer(ref host, explorer)
    Swag.require(not File.exists(first))

    explorer.goBack()
    completeExplorer(ref host, explorer)
    openPooledMember(ref host, explorer, "second.zip")
    completeQueuedViewerFile(ref host, window)
    completeExplorer(ref host, explorer)
    Swag.require(explorer.listing.path != root and explorer.listing.path != first)
    Swag.require(explorer.entries.count == 1 and explorer.entries[0].name == "readme.txt")
}

// A thumbnail that a busy pool refuses is asked for again, whether another preview or a child
// viewer held the work.
#test
{
    var members: [2] ZipFixtureEntry
    for ref member, index in members
    {
        member.name = index ? "second.txt" : "first.txt"
        member.plain.add("Quarterly report.\n")
        member.packed = member.plain
    }

    let root = Testing.tempFilePath("scope-busy-thumbnail-", ".zip")
    discard expect File.writeAllBytes(root, buildZipEntries(members[0 until members.count]).toSlice())
    defer discard catch File.delete(root)

    var host: Testing.HeadlessHost
    host.setup(900, 600)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let pool   = ref window.archivePreviews
    let busy   = Testing.tempFilePath("scope-busy-work-", "")
    expect pool.reserve(busy, 0, Archive.PreviewPool.workLimit())

    window.openExplorer(root)
    let explorer = unwrap window.explorer
    explorer.setMode(.Medium)
    completeExplorer(ref host, explorer)
    let page = ref host
    Threading.waitUntil("the pool to refuse both thumbnails", func|page, window, explorer|()->bool
    {
        Swag.drainWork()
        page.pump()
        discard page.render(window)
        return explorer.entries[0].awaitingPool and explorer.entries[1].awaitingPool
    })

    for ref entry in explorer.entries
    {
        Swag.require(entry.previewFailure == .None and not entry.texture.isValid())
    }

    pool.finish(busy, written: false, needsCleanup: false)
    Threading.waitUntil("both thumbnails to arrive", func|page, window, explorer|()->bool
    {
        page.fireTimers()
        Swag.drainWork()
        page.pump()
        discard page.render(window)
        return explorer.entries[0].texture.isValid() and explorer.entries[1].texture.isValid()
    })
}
