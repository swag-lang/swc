#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

// Work is released after decoding. The temporary file keeps its storage until retirement.
#test
{
    var pool: Archive.PreviewPool
    let retained = Testing.tempFilePath("scope-reserved-", ".bin")
    let next     = Testing.tempFilePath("scope-reserved-", ".bin")
    expect pool.reserve(retained, Archive.PreviewPool.StorageLimit, Archive.PreviewPool.WorkLimit)

    var failure: Swag.Error
    catch pool.reserve(next, 0, 1) into failure
    Swag.require(Archive.previewFailureText(failure.value()) == Archive.texts().ui_PreviewSharedWork)
    pool.finish(retained, written: true, needsCleanup: false)

    catch pool.reserve(next, 1, 0) into failure
    Swag.require(Archive.previewFailureText(failure.value()) == Archive.texts().ui_PreviewSharedStorage)
    pool.remove(retained)
    expect pool.reserve(next, 1, 1)
    pool.finish(next, written: false, needsCleanup: false)
    expect pool.reserve(next, 1, 1)
    pool.finish(next, written: false, needsCleanup: false)
}

func openPooledMember(host: *Testing.HeadlessHost, explorer: *Explorer, name: string)
{
    for ref entry, index in explorer.entries where entry.name == name
    {
        explorer.grid.select(index)
        explorer.activate(index)
        for 16
        {
            var pending = explorer.pendingOpen != Swag.U64.Max
            for preview in explorer.previews where preview.started and
                                                 (preview.opening or preview.generation != explorer.generation)
            {
                preview.task.wait()
                pending = true
            }

            if not pending
            {
                return
            }

            host.pump()
        }

        Swag.require(false, Format.toString("archive member opening did not settle: %", name))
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
    for Archive.PreviewPool.FileLimit - 1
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
