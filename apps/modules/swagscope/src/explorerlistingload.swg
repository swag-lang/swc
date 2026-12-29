#global internal

using Core, Gui

// Enumerates, projects archive children and sorts on a worker; publication only transfers ownership.
struct ExplorerListingLoad
{
    using operation: Viewer.BackgroundOperation
    path:            String
    folder:          String
    result:          ExplorerListing
    error:           String
    sortColumn:      u32
    descending:      bool
    watcher:         Directory.Watcher
    restartWatch:    bool
    ignoredChange:   String     // The path of the last change the page did not have to reload for.
    renameFrom:      String     // Follow only the selected entry across a debounced batch.
    renameTo:        String
    openWrites:      Array!{String}
    catalogRoot:     String
    catalog:         FileStore.Catalog
    hasCatalog:      bool
}

// Gives back the memory of the listing a new one has replaced. A folder of 100,000 files holds a
// million strings, which take longer to release than a frame lasts.
struct ExplorerReplacedListing
{
    using operation: Viewer.BackgroundOperation
    entries:         Array!{ExplorerEntry}
    archive:         Viewers.Archive.Zip
}

impl ExplorerReplacedListing
{
    // Takes `entries`, which no longer hold a texture, and leaves an empty list in their place.
    mtd release(entries: *Array!{ExplorerEntry})
        where .entries keeps entries
        where entries keeps me
    {
        .wait()
        swap(ref .entries, entries)
        let replaced = me
        .submit(func|replaced|()
        {
            replaced.entries = {}
            replaced.archive = {}
        })
    }

    mtd opDrop() { .wait() }
}

impl ExplorerListingLoad
{
    // `plugins` lets the worker read what each name says of its file, which the page needs of every row.
    mtd start(path, folder: string, sortColumn: u32, descending: bool, owner: *Wnd, pool: maybe *Viewers.Archive.PreviewPool = null, plugins: maybe *const ViewerPluginRegistry = null)
        where .owner keeps owner
        where .task keeps owner
        where .task keeps plugins
        where .task keeps pool
    {
        let replaceWatch = .restartWatch or .path != path or not .watcher.isOpen()
        if replaceWatch
        {
            .renameFrom.clear()
            .renameTo.clear()
        }

        .path         = path
        .folder       = folder
        .sortColumn   = sortColumn
        .descending   = descending
        .restartWatch = false
        .error.clear()
        let operation = me
        .submit(func|operation, replaceWatch, pool, plugins|()
        {
            let storeRoot = catch findFileStoreRoot(operation.path) orelse ""

            // Subscribe before enumerating so changes during the scan can trigger another one.
            if replaceWatch
            {
                operation.watcher.close()
                operation.openWrites.clear()
                let watchPath = storeRoot.count ? storeRoot.toString() : operation.path.toString()
                if Directory.exists(watchPath)
                {
                    operation.watcher = catch Directory.watch(watchPath, {
                        writeTransitions: true,
                        recurse: storeRoot.count != 0}) orelse {}
                }
            }

            catch
            {
                if storeRoot.count
                {
                    if not operation.hasCatalog or operation.catalogRoot.toString() != storeRoot.toString()
                    {
                        operation.catalog     = #move try FileStore.Catalog.open(storeRoot.toString())
                        operation.catalogRoot = storeRoot
                        operation.hasCatalog  = true
                    }

                    operation.result = try ExplorerListing.load(storeRoot.toString(), pool, ref operation.catalog, operation.folder.toString())
                }
                else
                {
                    operation.result = try ExplorerListing.load(operation.path.toString(), pool)
                }

                if operation.result.isArchive
                {
                    operation.result.entries = operation.result.children(operation.folder)
                }

                if plugins
                {
                    for ref entry in operation.result.entries where not entry.directory
                    {
                        discard entry.readName(plugins)
                    }
                }

                operation.sortEntries()
            } as e
            {
                operation.error = Viewers.Archive.previewFailureText(e)
            }
        },
                owner)
    }

    // Polled only while the listing worker is idle, so the stream has one owner at a time.
    mtd pollChanges(selected: string = "")->bool
    {
        if .restartWatch
        {
            return false
        }

        let batch = catch .watcher.next(0)
        {
            .restartWatch = true
            return true
        }

        .restartWatch = batch.status == .Overflow or batch.status == .Cancelled
        var changed = .restartWatch
        for ref change in batch.changes
        {
            if explorerTemporaryPeer(change.path) and (change.oldPath.isEmpty() or explorerTemporaryPeer(change.oldPath))
            {
                .ignoredChange = change.path
                continue
            }

            if change.kind == .Renamed and selected.count and not explorerTemporaryPeer(change.path) and
               not explorerTemporaryPeer(change.oldPath) and
               (change.oldPath == selected or (.renameFrom == selected and change.oldPath == .renameTo))
            {
                .renameFrom = selected
                .renameTo = change.path
            }

            #static if WINDOWS
            {
                if writeStillOpen(change.path)
                {
                    .trackOpenWrite(change.path)
                    continue
                }
            }
            else
            {
                if change.kind == .Writing
                {
                    .trackOpenWrite(change.path)
                    continue
                }

                if change.kind == .Renamed and .releaseOpenWrite(change.oldPath)
                {
                    .trackOpenWrite(change.path)
                    continue
                }

                if change.kind == .Modified or change.kind == .Removed
                {
                    discard .releaseOpenWrite(change.path)
                }
            }

            changed = true

            if .hasCatalog
            {
                let database = Path.combine(.catalogRoot.toString(), FileStore.DatabaseFileName)
                if Path.equals(change.path, database) or Path.equals(change.oldPath, database)
                {
                    .hasCatalog = false
                }
                else if Path.hasExtension(change.path, FileStore.ItemExtension)
                {
                    discard catch .catalog.refreshPath(change.path)
                }
            }
        }

        #static if WINDOWS
        {
            for index in reversed(.openWrites.count) where not writeStillOpen(.openWrites[index])
            {
                .openWrites.removeAtOrdered(index)
                changed = true
            }
        }

        return changed
    }

    mtd const hasOpenWrite(path: string)->bool
    {
        for tracked in .openWrites where Path.equals(tracked.toString(), path)
        {
            return true
        }

        return false
    }

    mtd trackOpenWrite(path: string)
        where ends .openWrites
    {
        if not .hasOpenWrite(path)
        {
            .openWrites.add(path)
        }
    }

    private mtd releaseOpenWrite(path: string)->bool
    {
        for tracked, index in .openWrites where Path.equals(tracked.toString(), path)
        {
            .openWrites.removeAtOrdered(index)
            return true
        }

        return false
    }

    mtd sortEntries() => sortExplorerEntries(.result.entries.toSlice(), .sortColumn, .descending, ref .result.archive)

    mtd finish(result: *ExplorerListing)->String
        where result.path keeps me
    {
        .wait()
        deref result = #move .result
        return #move .error
    }

    mtd opDrop() { .wait() }
}

// The Windows watcher can signal size and timestamp changes while the producer still owns a
// write handle. A read handle that denies shared writes can probe that state without reading the
// file. Linux requests the native close-write event for modifications instead.
func writeStillOpen(path: string)->bool
{
    #static if WINDOWS
    {
        catch
        {
            var probe = try File.open(path, .Open, .Read, .Read | .Delete)
            probe.close()
        } as error
        {
            if error is Swag.SystemError as native
            {
                const SharingViolation = 32
                return native.errorID == SharingViolation
            }
        }
    }
    else
    {
        discard path
    }

    return false
}
