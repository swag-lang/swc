#global internal
#global namespace Viewers.DiskUsage

using Core

struct FolderToggle
{
    id:       u32
    filtered: bool
}

struct WorkRequest
{
    query:           Query
    reset:           bool
    scan:            bool
    live:            bool
    project:         bool
    exportPath:      String
    revealPath:      String
    revealDirectory: bool
    toggles:         Array!{FolderToggle}
}

struct WorkResult
{
    projection: Projection
    hasMore:    bool
    resultsPending: bool
    exported:   bool
    revealed:   bool
    path:       String
    failure:    Viewer.FailureDiagnostic
    cached:     bool
    volumeMetadata: bool
    folderScan: bool
    live:       LiveState
    liveMore:   bool
    liveWatching: bool
    selectionRemoved: bool
    restoring: bool
    preview: FileIndex.SnapshotInfo
}

struct Worker
{
    model:           Model
    paths:           Array!{String}
    expanded:        HashSet!{u32}
    collapsedMatches: HashSet!{u32}
    duplicates:      DuplicateScan
    largest:         LargestScan
    live:            LiveScan
    liveProject:     bool
    currentLive:     bool
    restoreUntil:    u64
    restored:        bool
    preview:         FileIndex.SnapshotInfo
    previewed:      bool
    nextProjection:  u64
    breakdown:       BreakdownCache
    index:           FileIndex.Index
    entryMap:        Array!{u32}
    rootPath:        String
    initialized:     bool
    allowCache:      bool
    cached:          bool
    pendingSave:     bool
    usedVolume: bool
    usedFolders: bool
    disableCache:    bool
    cursor:          u64
}

impl Worker
{
    mtd run(request: *const WorkRequest)->WorkResult fail
    {
        var result: #returntype
        .restored = false
        if request.reset
        {
            .reset()
        }

        let follow = request.live and not fileIndexPaused()
        if request.scan or (follow and .scanPending())
        {
            .advance()
        }
        if follow and not .scanPending()
        {
            result.liveMore = .live.poll(ref .model) or .scanPending()
        }
        else
        {
            result.liveMore = follow and .scanPending() and not request.scan
        }

        if .live.dirty
        {
            .live.dirty = false
            .liveProject = true
            .cached = false
            .largest = {}
            .breakdown = {}
        }
        for id in .live.changed
        {
            .duplicates.invalidate(ref .model, id)
        }
        .live.changed.clear()

        result.hasMore = .scanPending()
        result.cached = .cached
        result.volumeMetadata = .usedVolume
        result.folderScan = .usedFolders
        result.live = .live.state()
        result.liveWatching = .live.watching()
        result.restoring = .restoreUntil != 0 or (.preview.hasTotals and .scanPending())
        result.preview = .preview
        if Swag.isCancelled() or result.restoring
        {
            return result
        }

        var query = request.query
        if query.visibleRoot >= .model.entries.count or .model.entries[query.visibleRoot].removed
        {
            query.visibleRoot = 0
        }
        result.selectionRemoved = query.selected < .model.entries.count and .model.entries[query.selected].removed
        if result.selectionRemoved
        {
            query.selected = NoEntry
        }
        var resultsChanged: bool
        switch #complete query.mode
        {
        case .Tree:
            break
        case .Duplicates:
            resultsChanged = .duplicates.hasMore(ref .model)
            if resultsChanged
            {
                .duplicates.advance(ref .model)
                result.resultsPending = .duplicates.hasMore(ref .model)
            }
        case .Largest:
            let before = .largest.cursor
            .largest.advance(ref .model, ref query)
            result.resultsPending = .largest.cursor < .model.entries.count
            resultsChanged = before != .largest.cursor
        }

        if not request.exportPath.isEmpty() and not Swag.isCancelled()
        {
            var report = createReport(ref .model, .paths.toSlice(), result.hasMore)
            var error: Swag.Error
            catch { try saveReport(ref report, request.exportPath) } into error
            result.failure  = Viewer.FailureDiagnostic.fromError(error.value())
            result.exported = result.failure.kind == .None and not Swag.isCancelled()
        }

        if not request.revealPath.isEmpty() and not Swag.isCancelled()
        {
            result.revealed = request.revealDirectory ? Env.openFile(request.revealPath) : Env.showInFileExplorer(request.revealPath)
        }

        for toggle in request.toggles
        {
            let toggles = toggle.filtered ? ref .collapsedMatches : ref .expanded
            if toggles.contains(toggle.id)
            {
                toggles.remove(toggle.id)
            }
            else
            {
                toggles.add(toggle.id)
            }
        }

        if query.reveal and query.selected < .model.entries.count
        {
            var id = .model.entries[query.selected].parent
            while id != NoEntry
            {
                .expanded.add(id)
                .collapsedMatches.remove(id)
                id = .model.entries[id].parent
            }
        }

        if result.hasMore
        {
            result.path = .index.scanning() or .cursor < .index.count() or .pendingSave ? .rootPath : .model.pending.back().path
        }

        let now = Time.monotonicMicroseconds()
        let scanningUpdate = request.scan and (not result.hasMore or now >= .nextProjection)
        let resultsUpdate = resultsChanged and (now >= .nextProjection or (not request.scan and not result.resultsPending))
        if not Swag.isCancelled() and (.restored or request.project or resultsUpdate or scanningUpdate or (.liveProject and now >= .nextProjection))
        {
            var builder = ProjectionBuilder{model: ref .model,
                                            query: ref query,
                                            result: ref result.projection,
                                            expanded: ref .expanded,
                                            collapsedMatches: ref .collapsedMatches}
            builder.build(ref .duplicates, query.mode == .Duplicates and not result.resultsPending,
                          ref .largest, ref .breakdown)
            let finish = Time.monotonicMicroseconds()
            .nextProjection = finish + Math.max(280_000, (finish - now) * 2)
            .liveProject = not result.projection.ready
        }

        return result
    }

    private mtd const scanPending()->bool
        => .index.scanning() or .cursor < .index.count() or .pendingSave or not .model.pending.isEmpty()

    mtd const saveProgress()
    {
        if .pendingSave and not .disableCache and not .currentLive and .index.count() > 1
        {
            catch FileIndexCache.saveDiskProgress(ref .index, .rootPath) {}
        }
    }

    private mtd advance()
    {
        const EntriesPerTurn = 512_u64
        let untilTime = Time.monotonicMicroseconds() + 40_000
        let budget = .restoreUntil or .index.usesVolumeMetadata() ? 16_384_u64 : EntriesPerTurn
        for budget
        {
            if Swag.isCancelled() or Time.monotonicMicroseconds() >= untilTime
            {
                break
            }

            if .cursor == .index.count()
            {
                if .index.scanning()
                {
                    let visit = func|self = me|(path: string) => not self.model.mountPoints.contains(String.from(path))
                    let failed = func|self = me|(id: u32, message: string)
                    {
                        if id < self.entryMap.count
                        {
                            self.model.publishFolder(self.entryMap[id], false, {}, message)
                        }
                    }
                    if .index.advanceBatch(visit, failed)
                    {
                        continue
                    }
                    if Swag.isCancelled()
                    {
                        break
                    }
                }

                if .pendingSave and not .index.scanning() and not Swag.isCancelled()
                {
                    catch
                    {
                        try FileIndexCache.save(ref .index, .rootPath)
                        FileIndexCache.clearDiskProgress(.rootPath)
                    }
                    .pendingSave = false
                }

                if .model.pending.isEmpty()
                {
                    break
                }

                var folder = .model.pending.popBack()
                if folder.live
                {
                    if .model.entries[folder.entry].removed
                    {
                        continue
                    }
                    folder.path = .model.entries[folder.entry].path
                }
                if .allowCache and not folder.live and .paths.count == 1 and not .previewed
                {
                    .previewed = true
                    .preview = .readCachedSummary(folder.path)
                    if .preview.hasTotals
                    {
                        .model.pending.add(#move folder)
                        return
                    }
                }
                .index = {}
                .entryMap.clear()
                .cursor   = 0
                .rootPath = folder.path
                .currentLive = folder.live
                if not folder.live
                {
                    .live.watch(ref .model, folder.entry)
                }
                var legacy: bool
                let loaded = .allowCache and not folder.live and .loadDiskIndex(folder.path, ref legacy)
                if loaded
                {
                    .cached = true
                    .restoreUntil = .index.count()
                    .live.resume(ref .model, folder.entry, .index.journalStamp())
                    .pendingSave = .index.scanning() or legacy
                    if not .index.includesAllocations()
                    {
                        let allocated = .index.readAllocations()
                        .pendingSave = .pendingSave or allocated
                    }
                }
                else
                {
                    if folder.live or (not .index.count() and
                       not (.allowCache and readIndexedVolumeMetadata(ref .index, folder.path)) and
                       not .tryVolume(folder.path))
                    {
                        .preview = {}
                        catch .index.begin(folder.path, allocations: true) as error
                        {
                            .model.publishFolder(folder.entry, false, {}, Errors.message(error))
                            continue
                        }
                    }
                    else if .preview.hasTotals
                    {
                        .restoreUntil = .index.count()
                    }
                    .pendingSave = not folder.live and not .disableCache
                }

                if loaded or .index.usesVolumeMetadata()
                {
                    .model.failures += .index.failures()
                }
                if .index.usesVolumeMetadata()
                {
                    .usedVolume = true
                }
                else if not folder.live
                {
                    .usedFolders = true
                }

                .entryMap.add(folder.entry)
                .cursor = 1
                if folder.readCapacity
                {
                    let space = catch Directory.volumeSpace(folder.path) orelse {}
                    .model.publishFolder(folder.entry, true, space, "")
                }
                if .restoreUntil == .cursor
                {
                    .restoreUntil = 0
                    .preview = {}
                    .restored = true
                    break
                }
                continue
            }

            let item = .index.entry(cast(u32, .cursor))
            let id = cast(u32, .cursor)
            let parent = .entryMap[item.parent]
            let path = Path.combine(.model.entries[parent].path, .index.name(id))
            var info = File.FileInfo{fullName: path, attributes: item.attributes, size: item.size}
            let next = cast(u32, .model.entries.count)
            .model.publishEntry(parent, ref info, ref item)
            .live.track(ref .model, next, resolveDirectory: not .restoreUntil)
            .live.dirty = .live.dirty or .currentLive
            .entryMap.add(next)
            .cursor += 1
            if .restoreUntil == .cursor
            {
                .restoreUntil = 0
                .preview = {}
                .restored = true
                break
            }
        }
    }

    private func cachePaths(root: string)->[2] String
    {
        let progress = catch FileIndexCache.diskProgressPath(root) orelse String{}
        let snapshot = catch FileIndexCache.path(root) orelse String{}
        return [progress, snapshot]
    }

    private func readCachedSummary(root: string)->FileIndex.SnapshotInfo
    {
        for path in cachePaths(root) where path.count
        {
            catch { return try FileIndex.snapshotInfo(path.toString()) }
        }
        return {}
    }

    private mtd loadDiskIndex(root: string, legacy: *bool)->bool
    {
        if not Directory.exists(root)
        {
            return false
        }
        var triedVolume: bool
        for path in cachePaths(root) where path.count
        {
            catch
            {
                let info = try FileIndex.snapshotInfo(path.toString())
                if not info.volumeMetadata and not triedVolume
                {
                    triedVolume = true
                    if readIndexedVolumeMetadata(ref .index, root) or .tryVolume(root)
                    {
                        return false
                    }
                }
                try FileIndexCache.load(ref .index, path.toString(), func()->bool => not Swag.isCancelled())
                if not .index.isNamesOnly() and .index.count() and Path.equals(.index.path(0), root)
                {
                    deref legacy = not info.hasTotals
                    return true
                }
            }
        }
        .index = {}
        return false
    }

    private mtd tryVolume(root: string)->bool
    {
        var progress: String
        if not .disableCache
        {
            catch
            {
                let path = try FileIndexCache.diskProgressPath(root, mft: true)
                if path.count
                {
                    try Directory.create(Path.directoryName(path) orelse "", recurse: true)
                    progress = path
                }
            }
        }
        return .index.tryVolumeMetadata(root, progress)
    }

    private mtd reset()
    {
        .allowCache = not .initialized and not .disableCache
        .initialized = true
        .cached = false
        .usedVolume = false
        .usedFolders = false
        .pendingSave = false
        .index          = {}
        .entryMap.clear()
        .rootPath       = {}
        .cursor         = 0
        .nextProjection = 0
        .breakdown      = {}
        .live           = {}
        .liveProject    = false
        .currentLive    = false
        .restoreUntil   = 0
        .preview        = {}
        .previewed      = false
        .model.reset(.paths.toSlice())
        .expanded.clear()
        .collapsedMatches.clear()
        if .model.entries[0].children.count == 1
        {
            .expanded.add(.model.entries[0].children[0])
        }

        .duplicates = {}
        .largest    = {}
    }
}
