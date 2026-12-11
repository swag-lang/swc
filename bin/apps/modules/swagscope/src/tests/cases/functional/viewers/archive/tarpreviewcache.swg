#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

func openTarPreview(host: *Testing.HeadlessHost, window: *ViewerWindow, archive, folder, name: string)
{
    let explorer = unwrap window.explorer
    explorer.navigate(archive, folder)
    completeExplorer(host, explorer)
    for ref entry, index in explorer.entries where entry.name == name
    {
        explorer.grid.select(index)
        explorer.activate(index)
        for preview in explorer.previews where preview.started and preview.opening
        {
            preview.task.wait()
        }

        host.pump()
        completeQueuedViewerFile(host, window)
        return
    }

    Swag.require(false, name)
}

// Explorer keeps a decoded revision while navigating the archive and opening different members.
// The occupied work budget leaves room for copies but rules out another GZIP decode.
#test
{
    var host: Testing.HeadlessHost
    host.setup(900, 600)
    defer host.shutdown()
    let window  = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let archive = scopeTestDataPath("viewer.field-kit.tar.gz")
    window.openExplorer(archive)
    let explorer = unwrap window.explorer
    explorer.setMode(.Names)
    completeExplorer(ref host, explorer)

    let pool = ref window.archivePreviews
    let busy = Testing.tempFilePath("scope-archive-busy-", "")
    expect pool.reserve(busy, 0, Archive.PreviewPool.WorkLimit - 1024)
    defer pool.finish(busy, written: false, needsCleanup: false)
    openTarPreview(ref host, window, archive, "notes/", "README.txt")
    Swag.require(window.isArchivePreview())
    Swag.require((expect File.readAllText(window.currentFile)) == "Generated field kit archive.\n")
    let child = unwrap explorer.tryFindArchiveChild(window.currentFile)
    Swag.require(Path.equals(child.parentPath, archive) and child.parentVersion.sameVersion(expect File.version(archive)))
    Swag.require(child.path == Format.toString("%/notes/README.txt", child.parentPath))
    Swag.require(child.member.isTar and child.member.isGzip and child.member.dataOffset == 1536)
    Swag.require(child.member.uncompressedSize == 29 and not child.packedRange.known)
    window.closeFile()
    host.pump()

    openTarPreview(ref host, window, archive, "data/", "observations.csv")
    Swag.require(window.isArchivePreview())
    let text = expect File.readAllText(window.currentFile)
    Swag.require(Utf8.contains(text, "north-marsh,2026-05-18,42"))
}

// Replacing the source invalidates old member offsets. A child that needs the budget can
// evict the cache and still open through the real decoder.
#test
{
    let source      = Testing.tempFilePath("scope-targz-source-", ".tar.gz")
    let replacement = Testing.tempFilePath("scope-targz-replacement-", ".tar.gz")
    let output      = Testing.tempFilePath("scope-targz-cached-member-", ".txt")
    let other       = Testing.tempFilePath("scope-targz-reservation-", "")
    defer discard catch File.delete(source)
    defer discard catch File.delete(replacement)
    defer discard catch File.delete(output)
    expect File.duplicate(source, scopeTestDataPath("viewer.field-kit.tar.gz"))

    var pool: Archive.PreviewPool
    let first = expect Archive.Zip.loadForPreview(source, ref pool)
    let old   = unwrap first.tryFindEntry("notes/README.txt")
    let tar   = scopeTestDataPath("viewer.field-kit.tar")
    let plain = expect Archive.Zip.load(tar)
    let note  = unwrap plain.tryFindEntry("notes/README.txt")
    var bytes = expect File.readAllBytes(tar)
    bytes[note.dataOffset] = 'R'
    var encoder: Compress.Gzip
    let revised = expect encoder.compress(bytes.toSlice())
    discard expect File.writeAllBytes(replacement, revised.toSlice())
    expect File.move(source, replacement)

    var failure: Swag.Error
    catch Archive.Zip.extractEntry(source, old, output, pool: ref pool) into failure
    Swag.require(failure.value() is Errors.InvalidFormatError and not File.exists(output))
    Swag.require(Utf8.contains(Viewer.failureText(failure.value()), Archive.texts().err_GzipEntryChanged))

    let next    = expect Archive.Zip.loadForPreview(source, ref pool)
    let entry   = unwrap next.tryFindEntry("notes/README.txt")
    var indexed: Archive.Zip
    let version = expect File.version(source)
    Swag.require(pool.loadTarListing(version, ref indexed))
    expect pool.reserve(other, Archive.PreviewPool.StorageLimit - entry.uncompressedSize, 0)
    defer pool.finish(other, written: false, needsCleanup: false)
    Swag.require(not pool.loadTarListing(version, ref indexed))
    expect Archive.Zip.extractEntry(source, entry, output, pool: ref pool)
    Swag.require((expect File.readAllText(output)) == "Renerated field kit archive.\n")
    pool.remove(output)
    Swag.require(not File.exists(output))
}

// Clearing the pool discards the old snapshot and prevents an in-flight decode from restoring it.
#test
{
    let source     = scopeTestDataPath("viewer.field-kit.tar.gz")
    let tar        = scopeTestDataPath("viewer.field-kit.tar")
    var pool: Archive.PreviewPool
    let archive    = expect Archive.Zip.loadForPreview(source, ref pool)
    let version    = expect File.version(source)
    let generation = expect pool.reserveListingWork(1)
    defer pool.releaseListingWork(1)
    var cached: Archive.Zip
    Swag.require(pool.loadTarListing(version, ref cached))

    pool.clearTar()
    var bytes = expect File.readAllBytes(tar)
    pool.storeTar(generation, version, ref bytes, ref archive)
    Swag.require(not pool.loadTarListing(version, ref cached))

    let refreshed = expect pool.reserveListingWork(1)
    defer pool.releaseListingWork(1)
    pool.storeTar(refreshed, version, ref bytes, ref archive)
    Swag.require(pool.loadTarListing(version, ref cached))
}

// A retired request keeps its destination and reservation free while the cache is populated.
#test
{
    let source      = scopeTestDataPath("viewer.field-kit.tar.gz")
    let destination = Testing.tempFilePath("scope-targz-cancelled-", ".txt")
    defer discard catch File.delete(destination)
    var pool:        Archive.PreviewPool
    let archive             = expect Archive.Zip.loadForPreview(source, ref pool)
    let note                = unwrap archive.tryFindEntry("notes/README.txt")
    var task:        Swag.Task!{bool}
    let request             = ref task
    let owner               = ref pool
    let archiveName: string = source
    let target:      string = destination
    task.submit(func|request, owner, note, archiveName, target|()->bool
    {
        request.cancel()
        catch Archive.Zip.extractEntry(archiveName, note, target, pool: owner) as err
        {
            return err is File.SnapshotCopyCancelledError
        }

        return false
    })
    Swag.require((expect task.take()) and not File.exists(destination))
    expect pool.reserve(destination, Archive.PreviewPool.StorageLimit, Archive.PreviewPool.WorkLimit)
    pool.finish(destination, written: false, needsCleanup: false)
}
